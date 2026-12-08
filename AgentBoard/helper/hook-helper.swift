import Darwin
import Foundation

@main
private struct HookHelper {
    static func main() {
        let format: IPCEvent.InputFormat
        switch Array(CommandLine.arguments.dropFirst()) {
        case []: format = .standard
        case ["--workbuddy-hook"]: format = .workBuddyHook
        default: exit(EXIT_FAILURE)
        }
        exit(deliver(format: format) ? EXIT_SUCCESS : EXIT_FAILURE)
    }

    private static func deliver(format: IPCEvent.InputFormat) -> Bool {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }

        var noSignal: Int32 = 1
        guard setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
                         socklen_t(MemoryLayout<Int32>.size)) == 0,
              fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else { return false }

        let socketPath = ProcessInfo.processInfo.environment["AGENTBOARD_SOCKET_PATH"] ?? IPCEvent.socketPath
        guard var address = IPCEvent.address(for: socketPath) else { return false }
        let length = socklen_t(address.sun_len)
        let deadline = DispatchTime.now().uptimeNanoseconds + 250_000_000
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, length) }
        }
        if connected != 0 {
            guard errno == EINPROGRESS, waitFor(descriptor, events: POLLOUT, until: deadline) else {
                return false
            }
            var error: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &error, &size) == 0, error == 0 else {
                return false
            }
        }

        guard IPCEvent.isOwnUser(descriptor),
              let input = readStandardInput(until: deadline),
              let fields = IPCEvent.fields(from: input, format: format),
              let encoded = try? JSONSerialization.data(withJSONObject: fields),
              encoded.count <= IPCEvent.maximumBytes else { return false }

        let sent = encoded.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return false }
            var offset = 0
            while offset < bytes.count, waitFor(descriptor, events: POLLOUT, until: deadline) {
                let sent = send(descriptor, base.advanced(by: offset), bytes.count - offset, 0)
                if sent > 0 {
                    offset += sent
                } else if sent == 0 || (errno != EINTR && errno != EAGAIN) {
                    return false
                }
            }
            return offset == bytes.count
        }
        guard sent, shutdown(descriptor, SHUT_WR) == 0 else { return false }

        while waitFor(descriptor, events: POLLIN, until: deadline) {
            var acknowledgement: UInt8 = 0
            let count = recv(descriptor, &acknowledgement, 1, 0)
            if count >= 0 { return count == 1 && acknowledgement == 1 }
            if errno != EINTR && errno != EAGAIN { return false }
        }
        return false
    }

    private static func readStandardInput(until deadline: UInt64) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while waitFor(STDIN_FILENO, events: POLLIN, until: deadline) {
            let count = read(STDIN_FILENO, &buffer, buffer.count)
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR || errno == EAGAIN { continue }
                return nil
            }
            data.append(contentsOf: buffer.prefix(count))
            guard data.count <= IPCEvent.maximumInputBytes else { return nil }
        }
        return nil
    }

    private static func waitFor(_ descriptor: Int32, events: Int32, until deadline: UInt64) -> Bool {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return false }
            let remaining = Int32((deadline - now + 999_999) / 1_000_000)
            var request = pollfd(fd: descriptor, events: Int16(events), revents: 0)
            let status = poll(&request, 1, remaining)
            if status >= 0 { return status > 0 }
            if errno != EINTR { return false }
        }
    }
}
