import Foundation

@main
@MainActor
private struct SocketIntegration {
    static func main() async {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--hold-server" {
            do {
                try holdServer(at: CommandLine.arguments[2])
            } catch {
                FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
                exit(EXIT_FAILURE)
            }
        }
        do {
            try await test()
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func test() async throws {
        guard CommandLine.arguments.count == 5 else {
            throw TestFailure.message("pass the compiled helper, runtime directory, and Hook dispatch paths")
        }
        let helper = URL(fileURLWithPath: CommandLine.arguments[1])
        let runtime = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let dispatch = URL(fileURLWithPath: CommandLine.arguments[3])
        let socketPath = runtime.appendingPathComponent("listener.sock").path
        let store = StateStore()
        let merger = Merger(store: store)
        var lastReceivedToolName: String?
        let server = SocketServer(socketPath: socketPath) { event in
            lastReceivedToolName = event.toolName
            merger.apply(event)
        }
        try server.start()
        defer { server.stop() }

        let elapsed = try await withThrowingTaskGroup(of: Duration.self) { group in
            for index in 0..<50 {
                group.addTask {
                    let result = await runHelper(helper, input: [
                        "provider": "codex", "providerSessionID": "session-\(index)",
                        "turnID": "turn-\(index)", "eventID": "stress-\(index)",
                        "eventKind": "stateObserved", "normalizedState": "running",
                        "displayTitle": "Stress task \(index)",
                        "unapprovedTranscript": "must be discarded"
                    ], socketPath: socketPath, runtime: runtime)
                    guard result.success else {
                        throw TestFailure.message("helper failed for event \(index)")
                    }
                    return result.elapsed
                }
            }
            var longest: Duration = .zero
            for try await elapsed in group {
                longest = max(longest, elapsed)
            }
            return longest
        }

        guard store.orderedItems.count == 50, elapsed < .milliseconds(500) else {
            throw TestFailure.message("expected 50 tasks in <500 ms per process, got \(store.orderedItems.count) and \(elapsed)")
        }
        print("PASS 50 concurrent events, longest helper invocation \(elapsed)")

        let unrelatedStopPayload: [String: Any] = [
            "hook_event_name": "Stop",
            "session_id": "unrelated-session",
            "turn_id": "unrelated-turn"
        ]
        guard let unrelatedStopData = try? JSONSerialization.data(withJSONObject: unrelatedStopPayload),
              let unrelatedStopFields = IPCEvent.fields(from: unrelatedStopData),
              Set(unrelatedStopFields.keys) == ["provider", "providerSessionID", "turnID", "eventKind"],
              unrelatedStopFields["eventKind"] as? String == "turnEnded",
              await runHelper(helper, input: unrelatedStopPayload, socketPath: socketPath, runtime: runtime).success,
              store.orderedItems.count == 50,
              store.item(for: TaskKey(provider: .codex, providerSessionID: "unrelated-session")) == nil else {
            throw TestFailure.message("unrelated Stop created a task or did not map to turnEnded")
        }
        print("PASS unrelated Stop is ignored without creating a task")

        let permissionPayload: [String: Any] = [
            "hook_event_name": "PermissionRequest",
            "session_id": "permission-session",
            "turn_id": "permission-turn",
            "tool_name": "Bash",
            "permission_mode": "default",
            "tool_input": ["command": "private command", "description": "private description"],
            "cwd": "/private/workspace",
            "transcript_path": "/private/transcript",
            "decision": "allow"
        ]
        let permissionKey = TaskKey(provider: .codex, providerSessionID: "permission-session")
        merger.apply(AgentEvent(
            key: permissionKey,
            kind: .stateObserved(.waitingAnswer),
            observedAt: Date(timeIntervalSince1970: 1),
            origin: .startupSnapshot,
            sourceTimestamp: Date(timeIntervalSince1970: 1),
            turnID: "snapshot-turn",
            requestID: "snapshot-question"
        ))
        guard let permissionData = try? JSONSerialization.data(withJSONObject: permissionPayload),
              let permissionFields = IPCEvent.fields(from: permissionData),
              Set(permissionFields.keys) == [
                "provider", "providerSessionID", "turnID", "eventKind", "toolName"
              ],
              permissionFields["provider"] as? String == "codex",
              permissionFields["providerSessionID"] as? String == "permission-session",
              permissionFields["turnID"] as? String == "permission-turn",
              permissionFields["eventKind"] as? String == "permissionRequested",
              permissionFields["toolName"] as? String == "Bash" else {
            throw TestFailure.message("PermissionRequest did not produce the expected allowlisted event")
        }
        try await runAlongsideObserver(
            dispatch, helper: helper, input: permissionData, socketPath: socketPath, runtime: runtime
        )
        guard store.item(for: permissionKey)?.state == .waitingApproval,
              store.item(for: permissionKey)?.turnID == "permission-turn",
              store.item(for: permissionKey)?.requestID == nil,
              lastReceivedToolName == "Bash" else {
            throw TestFailure.message("PermissionRequest did not reach the board as an unidentified approval")
        }
        let originalWaitingSince = store.item(for: permissionKey)?.waitingSince
        guard await runHelper(helper, input: permissionPayload, socketPath: socketPath, runtime: runtime).success,
              store.item(for: permissionKey)?.state == .waitingApproval,
              store.item(for: permissionKey)?.waitingSince == originalWaitingSince else {
            throw TestFailure.message("repeated PermissionRequest changed the pending approval state")
        }
        print("PASS PermissionRequest allowlist and waitingApproval delivery without a request ID")

        for (exitCode, outcome) in [(0, "success"), (1, "failure")] {
            let hookName = "PostToolUse"
            let sessionID = "tool-finish-\(outcome)"
            let turnID = "tool-turn-\(outcome)"
            let testKey = TaskKey(provider: .codex, providerSessionID: sessionID)
            let permission = [
                "hook_event_name": "PermissionRequest",
                "session_id": sessionID,
                "turn_id": turnID,
                "tool_name": "Bash"
            ]
            guard await runHelper(helper, input: permission, socketPath: socketPath, runtime: runtime).success,
                  store.item(for: testKey)?.state == .waitingApproval else {
                throw TestFailure.message("\(hookName) fixture did not begin in waitingApproval")
            }
            let completion: [String: Any] = [
                "hook_event_name": hookName,
                "session_id": sessionID,
                "turn_id": turnID,
                "tool_name": "Bash",
                "exit_code": exitCode,
                "tool_use_id": "private-tool-id",
                "tool_response": "private tool output"
            ]
            guard let completionData = try? JSONSerialization.data(withJSONObject: completion),
                  let completionFields = IPCEvent.fields(from: completionData),
                  Set(completionFields.keys) == [
                    "provider", "providerSessionID", "turnID", "eventKind", "toolName"
                  ],
                  completionFields["eventKind"] as? String == "toolExecutionFinished",
                  completionFields["toolName"] as? String == "Bash",
                  await runHelper(helper, input: completion, socketPath: socketPath, runtime: runtime).success,
                  store.item(for: testKey)?.state == .running else {
                throw TestFailure.message("\(hookName) did not clear its matching approval using allowlisted data")
            }
        }
        print("PASS PostToolUse clears a uniquely matching approval after successful and failed tool executions without forwarding tool output")

        let unsupportedHook: [String: Any] = [
            "hook_event_name": "PostToolUseFailure",
            "session_id": "unsupported-session",
            "turn_id": "unsupported-turn",
            "tool_name": "Bash"
        ]
        guard let unsupportedHookData = try? JSONSerialization.data(withJSONObject: unsupportedHook),
              IPCEvent.fields(from: unsupportedHookData) == nil else {
            throw TestFailure.message("unsupported PostToolUseFailure was accepted as a Codex Hook event")
        }
        print("PASS unsupported PostToolUseFailure is ignored")

        let stopPayload: [String: Any] = [
            "hook_event_name": "Stop",
            "session_id": "permission-session",
            "turn_id": "permission-turn",
            "last_assistant_message": "private assistant content"
        ]
        try await runAlongsideObserver(
            dispatch, helper: helper, input: JSONSerialization.data(withJSONObject: stopPayload),
            socketPath: socketPath, runtime: runtime
        )
        guard store.item(for: permissionKey)?.state == .completed else {
            throw TestFailure.message("same-turn Stop did not clear the pending approval state")
        }
        guard await runHelper(helper, input: permissionPayload, socketPath: socketPath, runtime: runtime).success,
              store.item(for: permissionKey)?.state == .completed else {
            throw TestFailure.message("late same-turn PermissionRequest reopened a completed turn")
        }
        print("PASS same-turn Stop clears approval and a late event cannot reopen the turn")
        print("PASS Codex Hook dispatch delivers PermissionRequest and Stop while a companion Hook is still running")

        let competing = SocketServer(socketPath: socketPath) { _ in }
        var competingStartFailed = false
        do {
            try competing.start()
        } catch {
            competingStartFailed = true
        }
        guard competingStartFailed, FileManager.default.fileExists(atPath: socketPath) else {
            throw TestFailure.message("second listener removed or replaced the active endpoint")
        }
        print("PASS active endpoint is preserved")

        let task = TaskKey(provider: .codex, providerSessionID: "session-0")
        var update = [
            "provider": "codex", "providerSessionID": "session-0", "turnID": "turn-0",
            "eventID": "stress-0", "eventKind": "stateObserved", "normalizedState": "failed",
            "displayTitle": "Duplicate title"
        ]
        for _ in 0..<3 {
            guard await runHelper(helper, input: update, socketPath: socketPath, runtime: runtime).success else {
                throw TestFailure.message("duplicate helper delivery failed")
            }
        }
        guard store.orderedItems.count == 53, store.item(for: task)?.state == .running,
              store.item(for: task)?.displayTitle == "Stress task 0" else {
            throw TestFailure.message(
                "duplicate event changed existing state or display title " +
                "(count: \(store.orderedItems.count), state: \(String(describing: store.item(for: task)?.state)), " +
                "title: \(String(describing: store.item(for: task)?.displayTitle)))"
            )
        }
        print("PASS repeated eventID cannot alter existing state or title")

        update["eventID"] = "stop-0"
        update["normalizedState"] = "completed"
        update["sourceTimestamp"] = "2026-12-05T08:06:00.100Z"
        guard await runHelper(helper, input: update, socketPath: socketPath, runtime: runtime).success else {
            throw TestFailure.message("completion event delivery failed")
        }
        update["eventID"] = "delayed-0"
        update["normalizedState"] = "running"
        update["sourceTimestamp"] = "2026-12-05T08:05:00.100Z"
        guard await runHelper(helper, input: update, socketPath: socketPath, runtime: runtime).success,
              store.item(for: task)?.state == .completed else {
            throw TestFailure.message("late running event changed completed state")
        }
        print("PASS late running event leaves completed state intact")

        let malformed = ["provider": "codex", "eventKind": "unknown"]
        guard await !runHelper(helper, input: malformed, socketPath: socketPath, runtime: runtime).success,
              store.orderedItems.count == 53 else {
            throw TestFailure.message("malformed helper input affected the receiver")
        }
        print("PASS malformed helper event exits without affecting the receiver")

        try await testCodexLifecycle(dispatch: dispatch, helper: helper, socketPath: socketPath,
                                     runtime: runtime, store: store)
        try await testWorkBuddy(
            dispatch: CommandLine.arguments[4], helper: helper, socketPath: socketPath,
            runtime: runtime, store: store
        )

        server.stop()
        guard !FileManager.default.fileExists(atPath: socketPath) else {
            throw TestFailure.message("socket endpoint remained after server shutdown")
        }
        print("PASS socket endpoint removed after server shutdown")

        let regularPath = runtime.appendingPathComponent("regular.sock")
        try Data("preserve this regular file".utf8).write(to: regularPath)
        let regularServer = SocketServer(socketPath: regularPath.path) { _ in }
        var regularStartFailed = false
        do {
            try regularServer.start()
        } catch {
            regularStartFailed = true
        }
        guard regularStartFailed,
              try String(contentsOf: regularPath, encoding: .utf8) == "preserve this regular file" else {
            throw TestFailure.message("stale recovery modified a non-socket file")
        }
        try FileManager.default.removeItem(at: regularPath)
        print("PASS non-socket endpoint candidate is preserved")

        let crashPath = runtime.appendingPathComponent("crashed.sock")
        let childOutput = Pipe()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--hold-server", crashPath.path]
        child.standardOutput = childOutput
        child.standardError = FileHandle.standardError
        try child.run()
        let ready = childOutput.fileHandleForReading.readData(ofLength: 6)
        guard String(data: ready, encoding: .utf8) == "READY\n" else {
            _ = kill(child.processIdentifier, SIGKILL)
            child.waitUntilExit()
            throw TestFailure.message("child socket server did not start")
        }
        guard kill(child.processIdentifier, SIGKILL) == 0 else {
            child.waitUntilExit()
            throw TestFailure.message("could not SIGKILL child server")
        }
        child.waitUntilExit()
        guard FileManager.default.fileExists(atPath: crashPath.path) else {
            throw TestFailure.message("SIGKILL did not leave a stale socket for recovery test")
        }

        let recoveredStore = StateStore()
        let recoveredMerger = Merger(store: recoveredStore)
        let recoveredServer = SocketServer(socketPath: crashPath.path) { event in
            recoveredMerger.apply(event)
        }
        try recoveredServer.start()
        let afterCrash = await runHelper(helper, input: [
            "provider": "codex", "providerSessionID": "after-crash",
            "turnID": "after-crash-turn", "eventID": "after-crash-event",
            "eventKind": "stateObserved", "normalizedState": "running"
        ], socketPath: crashPath.path, runtime: runtime)
        guard afterCrash.success, recoveredStore.orderedItems.count == 1 else {
            throw TestFailure.message("restarted server did not receive event after SIGKILL")
        }
        recoveredServer.stop()
        guard !FileManager.default.fileExists(atPath: crashPath.path) else {
            throw TestFailure.message("recovered socket remained after shutdown")
        }
        print("PASS SIGKILL stale socket recovery and event delivery")

        let offline = await runHelper(helper, input: update, socketPath: socketPath, runtime: runtime)
        let remainder = try FileManager.default.contentsOfDirectory(atPath: runtime.path)
        guard !offline.success, offline.elapsed < .milliseconds(500), remainder.isEmpty else {
            throw TestFailure.message("offline helper took \(offline.elapsed) or wrote runtime files: \(remainder)")
        }
        print("PASS offline helper exits in \(offline.elapsed), runtime directory stays empty")
    }

    private static func testCodexLifecycle(
        dispatch: URL, helper: URL, socketPath: String, runtime: URL, store: StateStore
    ) async throws {
        let key = TaskKey(provider: .codex, providerSessionID: "codex-lifecycle")
        let firstTurn = "first-codex-turn"
        let secondTurn = "second-codex-turn"
        let privateFields = ["prompt": "private prompt", "last_assistant_message": "private reply",
                             "cwd": "/private/project", "transcript_path": "/private/transcript"]
        let kinds = ["UserPromptSubmit": "promptSubmitted", "Stop": "turnEnded",
                     "Interrupt": "codexInterrupted"]

        func deliver(_ event: String, turnID: String) async throws {
            var payload = privateFields
            payload["hook_event_name"] = event
            payload["session_id"] = key.providerSessionID
            payload["turn_id"] = turnID
            let data = try JSONSerialization.data(withJSONObject: payload)
            guard let fields = IPCEvent.fields(from: data),
                  Set(fields.keys) == ["provider", "providerSessionID", "turnID", "eventKind"],
                  fields["provider"] as? String == key.provider.rawValue,
                  fields["providerSessionID"] as? String == key.providerSessionID,
                  fields["turnID"] as? String == turnID,
                  fields["eventKind"] as? String == kinds[event] else {
                throw TestFailure.message("Codex lifecycle Hook allowlist failed for \(event)")
            }
            let result = await runCommand(dispatch, arguments: [helper.path], input: data,
                                          socketPath: socketPath, runtime: runtime)
            guard result.success else {
                throw TestFailure.message("Codex lifecycle dispatcher emitted output or failed for \(event)")
            }
        }

        for event in ["UserPromptSubmit", "Interrupt"] {
            let malformed = ["hook_event_name": event, "session_id": key.providerSessionID]
            guard await !runHelper(helper, input: malformed, socketPath: socketPath, runtime: runtime).success else {
                throw TestFailure.message("Codex lifecycle helper accepted \(event) without a turn ID")
            }
        }
        try await deliver("UserPromptSubmit", turnID: firstTurn)
        guard store.item(for: key)?.state == .running,
              store.item(for: key)?.turnID == firstTurn else {
            throw TestFailure.message("Codex submission did not start the first turn")
        }
        try await deliver("Stop", turnID: firstTurn)
        guard store.item(for: key)?.state == .completed,
              store.item(for: key)?.endedWithoutOutcome == true else {
            throw TestFailure.message("Codex Stop did not show the end of the first turn")
        }
        try await deliver("UserPromptSubmit", turnID: secondTurn)
        try await deliver("Stop", turnID: firstTurn)
        try await deliver("Interrupt", turnID: firstTurn)
        guard store.item(for: key)?.turnID == secondTurn,
              store.item(for: key)?.state == .running else {
            throw TestFailure.message("a late terminal Hook changed the newer running turn")
        }
        try await deliver("Interrupt", turnID: secondTurn)
        let cancelled = store.item(for: key)
        try await deliver("UserPromptSubmit", turnID: secondTurn)
        try await deliver("Interrupt", turnID: secondTurn)
        guard cancelled?.state == .cancelled, store.item(for: key) == cancelled else {
            throw TestFailure.message("Codex Interrupt did not cancel or a duplicate changed its terminal state")
        }
        print("PASS Codex lifecycle Hook allowlist, real dispatcher, running, Stop, Interrupt and late events")
    }

    private static func testWorkBuddy(
        dispatch: String, helper: URL, socketPath: String, runtime: URL, store: StateStore
    ) async throws {
        let key = TaskKey(provider: .workBuddy, providerSessionID: "permission-session")
        let codexKey = TaskKey(provider: .codex, providerSessionID: key.providerSessionID)
        let originalCodexItem = store.item(for: codexKey)
        let firstTurn = "generation-first"
        let secondTurn = "generation-second"

        func deliver(_ event: String, generation: String?) async throws {
            var payload: [String: Any] = [
                "hook_event_name": event,
                "session_id": key.providerSessionID,
                "turn_id": "do-not-use-codex-field",
                "prompt": "private WorkBuddy prompt",
                "last_assistant_message": "private WorkBuddy response",
                "permission_mode": "default",
                "cwd": "/private/project",
                "displayTitle": "private supplied title",
                "sourceTimestamp": 1,
            ]
            payload["generation_id"] = generation
            let data = try JSONSerialization.data(withJSONObject: payload)
            let fields = IPCEvent.fields(from: data, format: .workBuddyHook)
            if let generation, event == "UserPromptSubmit" || event == "Stop" {
                guard let fields,
                      Set(fields.keys) == ["provider", "providerSessionID", "turnID", "eventKind"],
                      fields["provider"] as? String == key.provider.rawValue,
                      fields["providerSessionID"] as? String == key.providerSessionID,
                      fields["turnID"] as? String == generation,
                      fields["eventKind"] as? String == (event == "Stop" ? "workBuddyStopped" : "promptSubmitted") else {
                    throw TestFailure.message("WorkBuddy Hook did not produce the expected allowlisted event")
                }
            } else if fields != nil {
                throw TestFailure.message("WorkBuddy accepted an unsupported event or an absent generation identifier")
            }

            let result = await runCommand(
                URL(fileURLWithPath: "/bin/bash"), arguments: [dispatch, helper.path],
                input: data, socketPath: socketPath, runtime: runtime
            )
            guard result.success else { throw TestFailure.message("WorkBuddy Hook dispatch was not silent") }
        }

        let earlyTurn = "generation-early"
        try await deliver("Stop", generation: earlyTurn)
        try await deliver("UserPromptSubmit", generation: nil)
        try await deliver("PermissionRequest", generation: firstTurn)
        guard store.item(for: key) == nil else {
            throw TestFailure.message("unmatched Stop or unsupported WorkBuddy input created a task")
        }
        try await deliver("UserPromptSubmit", generation: earlyTurn)
        guard let ended = store.item(for: key), ended.turnID == earlyTurn,
              ended.state.isTerminal, ended.endedWithoutOutcome else {
            throw TestFailure.message("a WorkBuddy Stop received before its submission did not end the matched generation")
        }

        try await deliver("UserPromptSubmit", generation: firstTurn)
        guard let item = store.item(for: key), item.state == .running, item.turnID == firstTurn,
              item.displayTitle == nil, item.projectLabel == nil, item.deepLinkTarget == nil else {
            throw TestFailure.message("WorkBuddy submission did not deliver an allowlisted running row")
        }
        try await deliver("Stop", generation: firstTurn)
        guard store.item(for: key)?.endedWithoutOutcome == true else {
            throw TestFailure.message("WorkBuddy Stop did not end its matching generation")
        }

        let unobservedOldTurn = "generation-older"
        try await deliver("Stop", generation: unobservedOldTurn)
        try await deliver("UserPromptSubmit", generation: secondTurn)
        try await deliver("Stop", generation: firstTurn)
        try await deliver("UserPromptSubmit", generation: firstTurn)
        try await deliver("UserPromptSubmit", generation: unobservedOldTurn)
        try await deliver("UserPromptSubmit", generation: unobservedOldTurn)
        guard store.item(for: key)?.state == .running, store.item(for: key)?.turnID == secondTurn else {
            throw TestFailure.message("retired WorkBuddy generation changed a newer running row")
        }

        try await deliver("Stop", generation: secondTurn)
        let completed = store.item(for: key)
        try await deliver("Stop", generation: secondTurn)
        try await deliver("UserPromptSubmit", generation: secondTurn)
        guard completed?.state == .completed, completed == store.item(for: key),
              store.item(for: codexKey) == originalCodexItem else {
            throw TestFailure.message("duplicate WorkBuddy events changed a terminal row or crossed into Codex")
        }
        print("PASS WorkBuddy Hook allowlist, early Stop, stale and duplicate events, and Codex isolation")
    }

    private static func holdServer(at path: String) throws -> Never {
        let server = SocketServer(socketPath: path) { _ in }
        try server.start()
        FileHandle.standardOutput.write(Data("READY\n".utf8))
        while true {
            Thread.sleep(forTimeInterval: 1)
        }
    }

    nonisolated private static func runHelper(
        _ helper: URL, input: [String: Any], socketPath: String, runtime: URL
    ) async -> (success: Bool, elapsed: Duration) {
        guard let data = try? JSONSerialization.data(withJSONObject: input) else { return (false, .zero) }
        return await runCommand(helper, arguments: [], input: data, socketPath: socketPath, runtime: runtime)
    }

    private static func runAlongsideObserver(
        _ dispatch: URL, helper: URL, input: Data, socketPath: String, runtime: URL
    ) async throws {
        let observer = Process()
        let observerInput = Pipe()
        let observerOutput = Pipe()
        observer.executableURL = URL(fileURLWithPath: "/bin/cat")
        observer.standardInput = observerInput
        observer.standardOutput = observerOutput
        try observer.run()
        let writer = observerInput.fileHandleForWriting
        defer { try? writer.close() }

        // Both commands receive the same bytes on independent stdin streams.
        // Hold the observer's stream open so AgentBoard has to finish before the observer exits.
        try writer.write(contentsOf: input)
        let dispatchResult = await runCommand(
            dispatch, arguments: [helper.path], input: input, socketPath: socketPath, runtime: runtime
        )
        let observerWasRunning = observer.isRunning
        try writer.close()
        let received = observerOutput.fileHandleForReading.readDataToEndOfFile()
        observer.waitUntilExit()

        guard dispatchResult.success, observerWasRunning,
              observer.terminationStatus == 0, received == input else {
            throw TestFailure.message("parallel Hook dispatch was not silent or did not preserve the companion Hook input")
        }
    }

    nonisolated private static func runCommand(
        _ command: URL, arguments: [String], input: Data, socketPath: String, runtime: URL
    ) async -> (success: Bool, elapsed: Duration) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let start = ContinuousClock.now
                let success = launchCommand(
                    command, arguments: arguments, input: input, socketPath: socketPath, runtime: runtime
                )
                continuation.resume(returning: (success, ContinuousClock.now - start))
            }
        }
    }

    nonisolated private static func launchCommand(
        _ command: URL, arguments: [String], input: Data, socketPath: String, runtime: URL
    ) -> Bool {
        let process = Process()
        process.executableURL = command
        process.arguments = arguments
        process.currentDirectoryURL = runtime
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["AGENTBOARD_SOCKET_PATH": socketPath, "TMPDIR": runtime.path], uniquingKeysWith: { _, new in new }
        )
        let stdin = Pipe()
        let output = Pipe()
        process.standardInput = stdin
        process.standardOutput = output
        process.standardError = output
        do {
            try process.run()
            try stdin.fileHandleForWriting.write(contentsOf: input)
            try stdin.fileHandleForWriting.close()
        } catch {
            return false
        }
        let received = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationReason == .exit && process.terminationStatus == 0 && received.isEmpty
    }
}

private enum TestFailure: Error {
    case message(String)
}
