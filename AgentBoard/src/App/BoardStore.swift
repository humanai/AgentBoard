import Combine
import Foundation

@MainActor
final class BoardStore: @MainActor ObservableObject {
    struct Presentation: Equatable {
        var scene: SimulationScene?
        var items: [TaskItem] = []
        var isPlaying = false
        var selectedItem: TaskItem?
        var sessionJumpFailure: SessionJumper.Failure?
    }

    let objectWillChange = ObservableObjectPublisher()
    private(set) var presentation = Presentation() {
        willSet { objectWillChange.send() }
    }

    private let liveStore = StateStore()
    private lazy var liveMerger = Merger(store: liveStore)
    private let sessionJumper: SessionJumper
    private let terminalLifetime: Duration
    private(set) var startupSnapshotLoad: Task<Void, Never>?
    private var startupSnapshotIsComplete: Bool?
    private var codexAnswerRefresh: Task<Void, Never>?
    private var codexEventsDuringRead: Set<TaskKey>?
    private var workBuddyLiveSynchronized = false
    private var workBuddySnapshotSynchronized = false
    private var workBuddyRequestsIncomplete = false
    private var workBuddyRefresh: Task<Void, Never>?
    private var workBuddyEventsDuringRead: Set<TaskKey>?
    private var terminalRemovals: [TaskKey: Task<Void, Never>] = [:]
    private var simulation: BoardSimulation?
    private var observation: Task<Void, Never>?
    private var playback: Task<Void, Never>?

    init(
        startupSnapshotHomeDirectory: URL? = nil,
        sessionJumper: SessionJumper? = nil,
        terminalLifetime: Duration = .seconds(15),
        codexAnswerRefreshInterval: Duration = .seconds(1),
        workBuddyRefreshInterval: Duration = .seconds(2),
        isWorkBuddyRunning: @escaping @MainActor () -> Bool = { true },
        workBuddyLaunchDate: @escaping @MainActor () -> Date? = { nil }
    ) {
        self.sessionJumper = sessionJumper ?? SessionJumper()
        self.terminalLifetime = terminalLifetime
        observe(liveStore)
        guard let startupSnapshotHomeDirectory else { return }
        let codexMonitor = CodexAnswerSnapshotMonitor()
        let initialLoad = Task(priority: .utility) { [weak self] in
            let snapshot = await codexMonitor.read(homeDirectory: startupSnapshotHomeDirectory)
            guard !Task.isCancelled else { return }
            self?.applyCodexAnswers(snapshot, ignoring: [])
        }
        startupSnapshotLoad = initialLoad
        codexAnswerRefresh = Task(priority: .utility) { [weak self] in
            await initialLoad.value
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: codexAnswerRefreshInterval)
                } catch {
                    return
                }
                self?.codexEventsDuringRead = []
                let snapshot = await codexMonitor.read(homeDirectory: startupSnapshotHomeDirectory)
                let targets = self?.liveMerger.codexApprovalTargets ?? []
                let decisions = await Task.detached(priority: .utility) {
                    CodexApprovalLogReader().decisions(for: targets, homeDirectory: startupSnapshotHomeDirectory)
                }.value
                guard !Task.isCancelled else { return }
                let ignored = self?.codexEventsDuringRead ?? []
                self?.codexEventsDuringRead = nil
                self?.applyCodexAnswers(snapshot, ignoring: ignored)
                if let decisions {
                    self?.liveMerger.reconcileCodexApprovals(decisions, ignoring: ignored)
                }
            }
        }
        workBuddyRefresh = Task { [weak self] in
            while !Task.isCancelled {
                self?.workBuddyEventsDuringRead = []
                let clientIsRunning = isWorkBuddyRunning()
                let clientLaunchedAt = workBuddyLaunchDate()
                let snapshot: [String: WorkBuddySessionObservation]?
                if clientIsRunning {
                    snapshot = await Task.detached(priority: .utility) {
                        WorkBuddyProvider.readSnapshot(
                            homeDirectory: startupSnapshotHomeDirectory, clientLaunchedAt: clientLaunchedAt
                        )
                    }.value
                } else {
                    snapshot = nil
                }
                guard !Task.isCancelled else { return }
                let stillRunning = clientIsRunning && isWorkBuddyRunning() && clientLaunchedAt == workBuddyLaunchDate()
                self?.applyWorkBuddySnapshot(stillRunning ? snapshot : nil, clientIsRunning: stillRunning)
                do {
                    try await Task.sleep(for: workBuddyRefreshInterval)
                } catch {
                    return
                }
            }
        }
    }

    deinit {
        observation?.cancel()
        playback?.cancel()
        startupSnapshotLoad?.cancel()
        codexAnswerRefresh?.cancel()
        workBuddyRefresh?.cancel()
        for task in terminalRemovals.values { task.cancel() }
    }

    func select(_ scene: SimulationScene?) {
        playback?.cancel()
        playback = nil
        simulation = scene.map { BoardSimulation(scene: $0) }
        let store = simulation?.store ?? liveStore
        presentation = Presentation(scene: scene, items: store.orderedItems)
        observe(store)
    }

    func startPlayback() {
        select(.parallel)
        presentation.isPlaying = true
        playback = Task { [weak self] in
            for _ in 0..<BoardSimulation.playbackStepCount {
                do {
                    try await Task.sleep(for: .seconds(3))
                } catch {
                    return
                }
                guard let self else { return }
                self.simulation?.advance()
            }
            self?.presentation.isPlaying = false
        }
    }

    func stopPlayback() {
        playback?.cancel()
        playback = nil
        presentation.isPlaying = false
    }

    func open(_ item: TaskItem) {
        if let simulation {
            presentation.selectedItem = item
            if item.state.isTerminal {
                simulation.store.remove(item.id)
            }
            return
        }
        switch sessionJumper.open(item.id) {
        case .handedOff:
            if presentation.sessionJumpFailure != nil {
                dismissSessionJumpFailure()
            }
        case let .failed(failure):
            presentation.sessionJumpFailure = failure
        }
    }

    func dismissTerminalItem(_ item: TaskItem) {
        guard simulation == nil, liveStore.item(for: item.id) == item, item.state.isTerminal else { return }
        liveMerger.dismissTerminalItem(item)
        terminalRemovals.removeValue(forKey: item.id)?.cancel()
    }

    func dismissSessionJumpFailure() {
        presentation.sessionJumpFailure = nil
    }

    func closeDetails() {
        presentation.selectedItem = nil
    }

    func receive(_ event: AgentEvent) {
        if event.key.provider == .codex {
            codexEventsDuringRead?.insert(event.key)
        }
        if event.key.provider == .workBuddy {
            workBuddyEventsDuringRead?.insert(event.key)
            if case .promptSubmitted = event.kind, !workBuddyLiveSynchronized {
                objectWillChange.send()
                workBuddyLiveSynchronized = true
            }
        }
        applyLive(event)
    }

    private func applyLive(_ event: AgentEvent) {
        let previous = liveStore.item(for: event.key)
        liveMerger.apply(event)
        updateTerminalRemoval(for: event.key, previous: previous)
    }

    private func applyCodexAnswers(_ snapshot: CodexAnswerSnapshot?, ignoring: Set<TaskKey>) {
        if let snapshot {
            let previous = Dictionary(uniqueKeysWithValues: liveStore.orderedItems.map { ($0.id, $0) })
            let changed = liveMerger.reconcileCodexAnswers(
                snapshot.answersBySession, visibleSessions: snapshot.visibleSessions,
                canRemoveMissing: snapshot.canRemoveMissingAnswers, ignoring: ignoring
            )
            for key in changed { updateTerminalRemoval(for: key, previous: previous[key]) }
            let terminated = liveMerger.reconcileCodexTerminations(
                snapshot.terminalEventsBySession, ignoring: ignoring
            )
            for key in terminated { updateTerminalRemoval(for: key, previous: previous[key]) }
        }
        let complete = snapshot.flatMap { $0.isReadable ? $0.isComplete : nil }
        if startupSnapshotIsComplete != complete {
            objectWillChange.send()
            startupSnapshotIsComplete = complete
        }
    }

    private func applyWorkBuddySnapshot(
        _ snapshot: [String: WorkBuddySessionObservation]?, clientIsRunning: Bool
    ) {
        let ignored = workBuddyEventsDuringRead ?? []
        workBuddyEventsDuringRead = nil
        let previous = liveStore.orderedItems.filter { $0.provider == .workBuddy }
        liveMerger.reconcileWorkBuddySessions(
            observations: snapshot,
            ignoring: ignored, observedAt: .now, clientIsRunning: clientIsRunning
        )
        // A snapshot can end only a session already shown on this board.
        for item in previous { updateTerminalRemoval(for: item.id, previous: item) }
        let requestsIncomplete = snapshot?.values.contains {
            if case .pending(transcriptIsReadable: false) = $0.state { return true }
            return !$0.unverifiedApprovalCalls.isEmpty
        } ?? false
        if workBuddySnapshotSynchronized != (snapshot != nil) || workBuddyRequestsIncomplete != requestsIncomplete
            || (!clientIsRunning && workBuddyLiveSynchronized) {
            objectWillChange.send()
            workBuddySnapshotSynchronized = snapshot != nil
            workBuddyRequestsIncomplete = requestsIncomplete
            if !clientIsRunning { workBuddyLiveSynchronized = false }
        }
    }

    private func updateTerminalRemoval(for key: TaskKey, previous: TaskItem?) {
        guard let item = liveStore.item(for: key), item.state.isTerminal else {
            terminalRemovals.removeValue(forKey: key)?.cancel()
            return
        }
        if terminalRemovals[key] != nil, previous?.state.isTerminal == true,
           previous?.turnID == item.turnID { return }
        terminalRemovals.removeValue(forKey: key)?.cancel()
        terminalRemovals[key] = Task { [weak self, terminalLifetime] in
            do {
                try await Task.sleep(for: terminalLifetime)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.terminalRemovals.removeValue(forKey: key)
            guard let current = self.liveStore.item(for: key),
                  current.state.isTerminal, current.turnID == item.turnID else { return }
            self.liveMerger.dismissTerminalItem(current)
        }
    }

    var showsCodexStartupSnapshot: Bool {
        simulation == nil && startupSnapshotLoad != nil
    }

    func sourcePresentation(for provider: AgentProvider) -> SourcePresentation {
        if simulation == nil, provider == .workBuddy {
            if workBuddyRequestsIncomplete { return .partiallySynchronized }
            let hasCurrentTasks = presentation.items.contains { $0.provider == provider && !$0.state.isTerminal }
            if !workBuddySnapshotSynchronized {
                let hasConfirmedRequest = presentation.items.contains {
                    $0.provider == provider && ($0.state == .waitingAnswer || $0.state == .waitingApproval)
                }
                if workBuddyLiveSynchronized || hasConfirmedRequest { return .partiallySynchronized }
            }
            return WorkBuddyProvider.capabilities.presentation(
                for: .startupSnapshot,
                isSynchronized: workBuddySnapshotSynchronized,
                hasCurrentTasks: hasCurrentTasks
            )
        }
        if provider == .codex, showsCodexStartupSnapshot {
            guard let startupSnapshotIsComplete else { return .sourceNotSynchronized }
            guard startupSnapshotIsComplete else { return .partiallySynchronized }
            return presentation.items.contains { $0.provider == provider && $0.state == .waitingAnswer }
                ? .tasks : .noTasks
        }
        let availability = simulation?.availability(for: provider) ?? (
            capability: CapabilityState.unverified, synchronized: false
        )
        let capabilities = ProviderCapabilities(startupSnapshot: availability.capability)
        return capabilities.presentation(
            for: .startupSnapshot,
            isSynchronized: availability.synchronized,
            hasCurrentTasks: presentation.items.contains { $0.provider == provider && !$0.state.isTerminal }
        )
    }

    func sourceCapabilitySummary(for provider: AgentProvider) -> String? {
        if provider == .codex, showsCodexStartupSnapshot {
            if startupSnapshotIsComplete == false {
                return "部分会话日志无法读取或回合无法确认。"
            }
            return "持续同步待回答。运行中和待审批的启动恢复尚未接入。"
        }
        guard simulation == nil, provider == .workBuddy else { return nil }
        if workBuddyRequestsIncomplete { return "部分 WorkBuddy 会话日志或审批记录暂时无法读取或确认。" }
        return workBuddySnapshotSynchronized
            ? "显示当前运行、待回答、命令待审批和短暂结束提示。"
            : "当前状态未同步，仍可接收新的运行和结束事件。"
    }

    private func observe(_ store: StateStore) {
        observation?.cancel()
        let snapshots = store.snapshots()
        observation = Task { [weak self] in
            for await items in snapshots {
                guard let self, !Task.isCancelled else { return }
                if self.presentation.items != items {
                    self.presentation.items = items
                }
            }
        }
    }
}
