import Darwin
import Foundation

@MainActor
final class SocketServer {
    private let socketPath: String
    private let receiveEvent: @MainActor (AgentEvent) -> Void
    private let queue = DispatchQueue(label: "local.agentboard.socket", qos: .utility)
    private var source: DispatchSourceRead?
    private var generation: UUID?

    init(socketPath: String = IPCEvent.socketPath, receiveEvent: @escaping @MainActor (AgentEvent) -> Void) {
        self.socketPath = socketPath
        self.receiveEvent = receiveEvent
    }

    func start() throws {
        guard source == nil else { return }
        guard var address = IPCEvent.address(for: socketPath) else { throw SocketError.invalidPath }
        try Self.removeStaleEndpoint(at: socketPath)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw SocketError.system("socket", errno) }

        let length = socklen_t(address.sun_len)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, length) }
        }
        guard bound == 0 else {
            let error = errno
            close(descriptor)
            throw SocketError.system("bind", error)
        }
        guard fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0,
              chmod(socketPath, S_IRUSR | S_IWUSR) == 0,
              listen(descriptor, 64) == 0 else {
            let error = errno
            close(descriptor)
            unlink(socketPath)
            throw SocketError.system("prepare listener", error)
        }

        let generation = UUID()
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        let deliver: @Sendable (AgentEvent, Int32) -> Void = { [weak self] event, client in
            Task { @MainActor [weak self] in
                defer { close(client) }
                guard let self, self.generation == generation else { return }
                self.receiveEvent(event)

                var acknowledgement: UInt8 = 1
                var noSignal: Int32 = 1
                if setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
                              socklen_t(MemoryLayout<Int32>.size)) == 0 {
                    _ = send(client, &acknowledgement, 1, 0)
                }
            }
        }
        source.setEventHandler { @Sendable in
            Self.acceptConnections(on: descriptor, receiveEvent: deliver)
        }
        source.setCancelHandler { close(descriptor) }
        self.generation = generation
        self.source = source
        source.resume()
    }

    func stop() {
        guard let source else { return }
        generation = nil
        source.cancel()
        self.source = nil
        unlink(socketPath)
    }

    nonisolated private static func removeStaleEndpoint(at path: String) throws {
        var original = stat()
        guard lstat(path, &original) == 0 else {
            if errno == ENOENT { return }
            throw SocketError.system("inspect socket endpoint", errno)
        }
        guard original.st_uid == geteuid(),
              original.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK) else {
            throw SocketError.unsafeExistingEndpoint
        }

        guard let address = IPCEvent.address(for: path) else { throw SocketError.invalidPath }
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else { throw SocketError.system("probe socket endpoint", errno) }
        defer { close(probe) }
        guard fcntl(probe, F_SETFL, O_NONBLOCK) == 0 else {
            throw SocketError.system("configure socket probe", errno)
        }

        var mutableAddress = address
        let length = socklen_t(mutableAddress.sun_len)
        let connected = withUnsafePointer(to: &mutableAddress) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(probe, $0, length)
            }
        }
        if connected == 0 {
            throw SocketError.endpointAlreadyActive
        }

        let connectError = errno
        guard connectError == ECONNREFUSED else {
            throw SocketError.system("probe socket endpoint", connectError)
        }

        var current = stat()
        guard lstat(path, &current) == 0 else {
            if errno == ENOENT { return }
            throw SocketError.system("recheck socket endpoint", errno)
        }
        guard current.st_dev == original.st_dev, current.st_ino == original.st_ino,
              current.st_uid == geteuid(),
              current.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK) else {
            throw SocketError.endpointChanged
        }
        guard unlink(path) == 0 || errno == ENOENT else {
            throw SocketError.system("remove stale socket endpoint", errno)
        }
    }

    nonisolated private static func acceptConnections(
        on descriptor: Int32, receiveEvent: @escaping @Sendable (AgentEvent, Int32) -> Void
    ) {
        while true {
            let client = accept(descriptor, nil, nil)
            guard client >= 0 else {
                if errno == EINTR { continue }
                return
            }
            DispatchQueue.global(qos: .utility).async {
                guard IPCEvent.isOwnUser(client),
                      let data = readMessage(from: client),
                      let fields = IPCEvent.fields(from: data),
                      let event = decodeEvent(fields) else {
                    close(client)
                    return
                }
                receiveEvent(event, client)
            }
        }
    }

    nonisolated private static func readMessage(from descriptor: Int32) -> Data? {
        guard fcntl(descriptor, F_SETFL, 0) == 0 else { return nil }
        var timeout = timeval(tv_sec: 0, tv_usec: 300_000)
        guard setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout,
                         socklen_t(MemoryLayout<timeval>.size)) == 0 else { return nil }

        let deadline = DispatchTime.now().uptimeNanoseconds + 500_000_000
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while DispatchTime.now().uptimeNanoseconds < deadline {
            let count = recv(descriptor, &buffer, buffer.count, 0)
            if count == 0 { return data.isEmpty ? nil : data }
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            data.append(contentsOf: buffer.prefix(count))
            guard data.count <= IPCEvent.maximumBytes else { return nil }
        }
        return nil
    }

    nonisolated private static func decodeEvent(_ fields: [String: Any]) -> AgentEvent? {
        guard let providerName = fields["provider"] as? String,
              let provider = AgentProvider(rawValue: providerName),
              let sessionID = fields["providerSessionID"] as? String,
              let eventKind = fields["eventKind"] as? String else { return nil }

        let kind: AgentEvent.Kind
        switch eventKind {
        case "turnStarted":
            kind = .turnStarted
        case "turnEnded":
            kind = .turnEnded
        case "promptSubmitted":
            kind = .promptSubmitted
        case "workBuddyStopped":
            kind = .workBuddyStopped
        case "codexInterrupted":
            kind = .codexInterrupted
        case "permissionRequested":
            kind = .permissionRequested
        case "toolExecutionFinished":
            kind = .toolExecutionFinished
        case "stateObserved":
            guard let name = fields["normalizedState"] as? String,
                  let state = TaskState(rawValue: name) else { return nil }
            kind = .stateObserved(state)
        case "requestResolved":
            guard let requestKind = fields["requestKind"] as? String else { return nil }
            kind = .requestResolved(requestKind == "approval" ? .approval : .answer)
        default:
            return nil
        }

        let observedAt = IPCEvent.date(fields["observedAt"]) ?? Date()
        let url = (fields["deepLinkTarget"] as? String).flatMap { URL(string: $0) }
        let deepLink = url?.scheme?.lowercased() == providerName.lowercased() ? url : nil
        let suppliedTitle = fields["displayTitle"] as? String
        let displayTitle: String?
        if let suppliedTitle,
           !suppliedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            displayTitle = suppliedTitle
        } else if provider == .codex, eventKind == "permissionRequested" || eventKind == "promptSubmitted" {
            displayTitle = CodexStartupSnapshotReader().title(
                for: sessionID,
                homeDirectory: FileManager.default.homeDirectoryForCurrentUser
            )
        } else {
            displayTitle = nil
        }
        return AgentEvent(
            key: TaskKey(provider: provider, providerSessionID: sessionID),
            kind: kind,
            observedAt: observedAt,
            sourceTimestamp: IPCEvent.date(fields["sourceTimestamp"]),
            turnID: fields["turnID"] as? String,
            requestID: fields["requestID"] as? String,
            eventID: fields["eventID"] as? String,
            toolName: fields["toolName"] as? String,
            displayTitle: displayTitle,
            projectLabel: fields["projectLabel"] as? String,
            deepLinkTarget: deepLink
        )
    }
}

private enum SocketError: Error, CustomStringConvertible {
    case invalidPath
    case unsafeExistingEndpoint
    case endpointAlreadyActive
    case endpointChanged
    case system(String, Int32)

    var description: String {
        switch self {
        case .invalidPath: "Invalid Unix socket path"
        case .unsafeExistingEndpoint: "Existing endpoint is not a socket owned by this user"
        case .endpointAlreadyActive: "Another AgentBoard socket listener is already active"
        case .endpointChanged: "Socket endpoint changed during stale-endpoint recovery"
        case let .system(operation, code): "\(operation) failed (errno \(code))"
        }
    }
}
