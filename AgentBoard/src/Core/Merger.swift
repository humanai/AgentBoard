import Foundation

struct AgentEvent: Sendable {
    enum Kind: Sendable {
        case turnStarted
        case turnEnded
        case promptSubmitted
        case workBuddyStopped
        case codexInterrupted
        case permissionRequested
        case toolExecutionFinished
        case stateObserved(TaskState)
        case requestResolved(PendingRequestKind)

        fileprivate var isTurnStart: Bool {
            switch self {
            case .turnStarted, .promptSubmitted: return true
            default: return false
            }
        }
    }

    enum Origin: Sendable {
        case startupSnapshot
        case realtime
    }

    let key: TaskKey
    let kind: Kind
    let observedAt: Date
    var origin: Origin = .realtime
    var sourceTimestamp: Date?
    var turnID: String?
    var requestID: String?
    var eventID: String?
    var toolName: String? = nil
    var displayTitle: String?
    var projectLabel: String?
    var deepLinkTarget: URL?
}

@MainActor
final class Merger {
    private struct EventKey: Hashable {
        let task: TaskKey
        let eventID: String
    }

    private struct HookTurn: Hashable {
        let sessionID: String
        let id: String
    }

    private static let earlyEndLimit = 128
    private static let earlyEndLifetime: TimeInterval = 30

    private let store: StateStore
    private var sessions: [TaskKey: Session] = [:]
    private var seenEvents: Set<EventKey> = []
    private var earlyHookEnds: [AgentProvider: [HookTurn: AgentEvent]] = [:]

    init(store: StateStore) {
        self.store = store
    }

    func apply(_ event: AgentEvent) {
        guard !event.key.providerSessionID.isEmpty else { return }
        var session = sessions[event.key] ?? Session()
        if event.origin == .startupSnapshot {
            guard session.canApplyStartupSnapshot(event) else { return }
            if case let .stateObserved(state) = event.kind, state.isTerminal { return }
            if case .requestResolved = event.kind { return }
        }
        if let eventID = event.eventID, !eventID.isEmpty {
            guard seenEvents.insert(EventKey(task: event.key, eventID: eventID)).inserted else { return }
        }

        switch (event.key.provider, event.kind) {
        case (_, .promptSubmitted), (.workBuddy, .workBuddyStopped),
             (.codex, .turnEnded), (.codex, .codexInterrupted):
            guard event.origin == .realtime,
                  let turnID = event.turnID, !turnID.isEmpty else { return }
            let provider = event.key.provider
            let hookTurn = HookTurn(sessionID: event.key.providerSessionID, id: turnID)
            earlyHookEnds[provider] = earlyHookEnds[provider, default: [:]].filter {
                event.observedAt.timeIntervalSince($0.value.observedAt) < Self.earlyEndLifetime
            }
            if !event.kind.isTurnStart, !session.matchesTurn(turnID) {
                if !session.hasRetiredTurn(turnID) {
                    rememberEarlyHookEnd(event, for: hookTurn)
                }
                return
            }
            let earlyEnd = event.kind.isTurnStart ? earlyHookEnds[provider]?.removeValue(forKey: hookTurn) : nil
            if let earlyEnd, !session.matchesTurn(turnID),
               let currentStart = session.promptObservedAt,
               earlyEnd.observedAt < currentStart {
                session.retire(turnID)
                sessions[event.key] = session
                return
            }
            guard session.apply(event) else { return }
            if let earlyEnd { _ = session.apply(earlyEnd) }
        case (.codex, .workBuddyStopped), (.workBuddy, .codexInterrupted):
            return
        default:
            guard session.apply(event) else { return }
        }
        publish(session, for: event.key)
    }

    func reconcileWorkBuddySessions(
        observations: [String: WorkBuddySessionObservation]?, ignoring: Set<TaskKey>,
        observedAt: Date, clientIsRunning: Bool = true
    ) {
        guard observations != nil || !clientIsRunning else { return }
        let observations = observations ?? [:]
        let observedKeys = observations.compactMap { sessionID, observation in
            switch observation.state {
            case .working, .waiting:
                return TaskKey(provider: .workBuddy, providerSessionID: sessionID)
            case .idle, .pending:
                return nil
            }
        }
        let trackedKeys = sessions.keys.filter { $0.provider == .workBuddy }
        for key in Set(observedKeys).union(trackedKeys).subtracting(ignoring) {
            var session = sessions[key] ?? Session()
            if clientIsRunning {
                session.reconcileWorkBuddy(
                    observations[key.providerSessionID],
                    key: key,
                    observedAt: observedAt
                )
            } else {
                session.workBuddyClientExited()
            }
            publish(session, for: key)
        }
    }

    func reconcileCodexAnswers(
        _ answersBySession: [String: [AgentEvent]], visibleSessions: Set<String>,
        canRemoveMissing: Bool, ignoring: Set<TaskKey>
    ) -> Set<TaskKey> {
        let observedKeys = answersBySession.compactMap { sessionID, answers in
            answers.isEmpty ? nil : TaskKey(provider: .codex, providerSessionID: sessionID)
        }
        let trackedKeys = sessions.compactMap { key, session in
            key.provider == .codex && session.hasPolledAnswers ? key : nil
        }
        var changed: Set<TaskKey> = []
        for key in Set(observedKeys).union(trackedKeys).subtracting(ignoring) {
            let sessionID = key.providerSessionID
            var session = sessions[key] ?? Session()
            if let answers = answersBySession[sessionID] {
                guard session.reconcileCodexAnswers(answers, canRemoveMissing: canRemoveMissing) else { continue }
            } else if !visibleSessions.contains(sessionID) {
                guard session.reconcileCodexAnswers([], canRemoveMissing: true) else { continue }
            } else {
                // An unreadable or ambiguous transcript is not evidence of a reply.
                continue
            }
            publish(session, for: key)
            changed.insert(key)
        }
        return changed
    }

    func reconcileCodexTerminations(_ eventsBySession: [String: [AgentEvent]], ignoring: Set<TaskKey>) -> Set<TaskKey> {
        var changed: Set<TaskKey> = []
        for events in eventsBySession.values {
            for event in events where !ignoring.contains(event.key) {
                guard event.key.provider == .codex, var session = sessions[event.key],
                      session.reconcileCodexTermination(event) else { continue }
                publish(session, for: event.key)
                changed.insert(event.key)
            }
        }
        return changed
    }

    func dismissTerminalItem(_ item: TaskItem) {
        guard item.state.isTerminal, store.item(for: item.id) == item,
              var session = sessions[item.id] else { return }
        session.hideTerminalStatus()
        publish(session, for: item.id)
    }

    var codexApprovalTargets: [CodexApprovalTarget] {
        sessions.compactMap { key, session in
            guard key.provider == .codex, let target = session.codexApprovalTarget(for: key) else { return nil }
            return target
        }
    }

    func reconcileCodexApprovals(_ decisions: [CodexApprovalDecision], ignoring: Set<TaskKey>) {
        for decision in decisions.sorted(by: { $0.decidedAt < $1.decidedAt }) where !ignoring.contains(decision.key) {
            guard decision.key.provider == .codex, var session = sessions[decision.key],
                  session.resolveCodexApproval(decision) else { continue }
            publish(session, for: decision.key)
        }
    }

    private func publish(_ session: Session, for key: TaskKey) {
        sessions[key] = session
        if let item = session.item(for: key) {
            store.upsert(item)
        } else {
            store.remove(key)
        }
    }

    private func rememberEarlyHookEnd(_ event: AgentEvent, for turn: HookTurn) {
        let provider = event.key.provider
        var ends = earlyHookEnds[provider, default: [:]]
        guard ends[turn] == nil else { return }
        if ends.count >= Self.earlyEndLimit,
           let oldest = ends.min(by: { $0.value.observedAt < $1.value.observedAt }) {
            ends.removeValue(forKey: oldest.key)
        }
        ends[turn] = event
        earlyHookEnds[provider] = ends
    }
}

private struct EventTime: Equatable {
    let observed: Date
    let source: Date?

    init(_ event: AgentEvent) {
        observed = event.observedAt
        source = event.sourceTimestamp
    }

    var displayTime: Date { source ?? observed }

    func isEarlier(than other: Self) -> Bool {
        if let source, let otherSource = other.source {
            return source < otherSource
        }
        return observed < other.observed
    }

    func provesLater(than other: Self) -> Bool {
        guard let source, let otherSource = other.source else { return false }
        return source > otherSource
    }
}

private struct Session {
    private struct Request: Hashable {
        let kind: PendingRequestKind
        let id: String
    }

    private struct Status {
        let state: TaskState
        let time: EventTime
        var endedWithoutOutcome = false
        var endedByCodexStop = false
    }

    private struct Turn {
        struct CodexApprovalRequest: Equatable {
            let toolName: String
            let time: EventTime
        }

        var id: String?
        var promptObservedAt: Date?
        var firstRealtimeEvidenceAt: Date?
        var isWorkBuddySnapshot = false
        var workBuddyWorkingUpdatedAt: Date?
        var sourceStartedAt: Date?
        var latestSourceTimestamp: Date?
        var status: Status?
        var hidesTerminalStatus = false
        var pending: [Request: EventTime] = [:]
        var polledAnswers: [Request: EventTime] = [:]
        var resolved: [Request: EventTime] = [:]
        var unidentifiedApprovalAt: EventTime?
        var codexApprovalRequests: [CodexApprovalRequest] = []
        var codexApprovalDecisions: Set<String> = []
        var hasUnidentifiedRequest = false
    }

    private enum Association {
        case current
        case new
        case older
        case retired(String)
        case uncertain
    }

    private var turn: Turn?
    private var retiredTurnIDs: Set<String> = []
    private var deferredByTurnID: [String: [AgentEvent]] = [:]
    private var unconfirmedObservations: [String?: EventTime] = [:]
    private var lastObservedAt: Date?
    private var metadataTime: EventTime?
    private var displayTitle: String?
    private var projectLabel: String?
    private var deepLinkTarget: URL?
    private var hasRealtimeEvidence = false
    private var workBuddyNeedsIdleAfterStop = false

    var promptObservedAt: Date? { turn?.promptObservedAt }
    var hasPolledAnswers: Bool { turn?.polledAnswers.isEmpty == false }

    func matchesTurn(_ id: String) -> Bool {
        turn?.id == id
    }

    func hasRetiredTurn(_ id: String) -> Bool {
        retiredTurnIDs.contains(id)
    }

    func codexApprovalTarget(for key: TaskKey) -> CodexApprovalTarget? {
        guard let turn, turn.status?.state.isTerminal != true,
              let turnID = turn.id,
              let first = turn.codexApprovalRequests.min(by: { $0.time.observed < $1.time.observed })
        else { return nil }
        return CodexApprovalTarget(key: key, turnID: turnID, requestedAt: first.time.observed)
    }

    mutating func resolveCodexApproval(_ decision: CodexApprovalDecision) -> Bool {
        guard var turn, turn.id == decision.turnID, turn.status?.state.isTerminal != true,
              turn.codexApprovalDecisions.insert(decision.executionID).inserted else { return false }
        // The Hook supplies no execution ID. A decision can consume one already
        // observed approval, and can never consume a request received later.
        if let index = turn.codexApprovalRequests.firstIndex(where: { $0.time.observed <= decision.decidedAt }) {
            turn.codexApprovalRequests.remove(at: index)
            turn.unidentifiedApprovalAt = turn.codexApprovalRequests.min { $0.time.observed < $1.time.observed }?.time
            let time = EventTime(AgentEvent(key: decision.key, kind: .stateObserved(.running),
                observedAt: decision.decidedAt, sourceTimestamp: decision.decidedAt, turnID: decision.turnID))
            if turn.status.map({ !time.isEarlier(than: $0.time) }) ?? true {
                turn.status = Status(state: .running, time: time)
            }
            lastObservedAt = max(lastObservedAt ?? decision.decidedAt, decision.decidedAt)
        }
        self.turn = turn
        return true
    }

    mutating func reconcileCodexAnswers(_ events: [AgentEvent], canRemoveMissing: Bool) -> Bool {
        if let first = events.first, turn == nil || turn?.id != first.turnID {
            if let nextID = first.turnID, hasRetiredTurn(nextID) { return false }
            if let current = turn {
                // Compare starts when known. A delayed terminal event can arrive after
                // the next question and says nothing about when its own turn began.
                let currentStart = current.sourceStartedAt ?? current.firstRealtimeEvidenceAt
                    ?? current.latestSourceTimestamp
                guard first.turnID != nil, let source = events.compactMap(\.sourceTimestamp).min(),
                      currentStart.map({ source > $0 }) ?? true else { return false }
                if let previousID = current.id { retire(previousID) }
            }
            turn = Turn(id: first.turnID)
            unconfirmedObservations.removeAll()
        }
        guard var turn, turn.status?.state.isTerminal != true || turn.status?.endedByCodexStop == true else {
            return false
        }
        var answers = canRemoveMissing ? [:] : turn.polledAnswers
        for event in events {
            guard let requestID = event.requestID, event.turnID == turn.id else { continue }
            let request = Request(kind: .answer, id: requestID)
            let time = EventTime(event)
            if let resolution = turn.resolved[request], !time.provesLater(than: resolution) { continue }
            answers[request] = turn.polledAnswers[request] ?? time
        }

        let answersChanged = answers != turn.polledAnswers
        let titleChanged = events.first?.displayTitle.map { $0 != displayTitle } ?? false
        guard answersChanged || titleChanged else { return false }
        if answers.isEmpty, !turn.polledAnswers.isEmpty, turn.status?.endedByCodexStop == true {
            // Answering a question must not replay the Stop that preceded it.
            turn.hidesTerminalStatus = true
        }
        turn.polledAnswers = answers
        if let event = events.first, !answers.isEmpty {
            if let source = events.compactMap(\.sourceTimestamp).max(),
               turn.latestSourceTimestamp.map({ source > $0 }) ?? true {
                turn.latestSourceTimestamp = source
            }
            recordObservation(event)
            // The catalog title identifies the session, independent of the turn's age.
            if let title = event.displayTitle { displayTitle = title }
        }
        self.turn = turn
        return true
    }

    mutating func reconcileCodexTermination(_ event: AgentEvent) -> Bool {
        guard event.origin == .startupSnapshot,
              event.key.provider == .codex,
              let turnID = event.turnID, turn?.id == turnID,
              let terminalTime = event.sourceTimestamp else { return false }
        if let latestSourceTimestamp = turn?.latestSourceTimestamp,
           terminalTime < latestSourceTimestamp { return false }
        switch event.kind {
        case .turnEnded, .codexInterrupted:
            break
        default:
            return false
        }

        // A rollout terminal record can settle only uncertainty that is explicitly
        // tied to this same turn and predates its terminal timestamp.
        let deferred = deferredByTurnID[turnID] ?? []
        guard !unconfirmedObservations.keys.contains(where: { $0 == nil }),
              unconfirmedObservations[turnID].map({
                  guard let source = $0.source else { return false }
                  return source <= terminalTime
              }) ?? true,
              deferred.allSatisfy({
                  guard let source = $0.sourceTimestamp else { return false }
                  return source <= terminalTime
              }) else { return false }

        unconfirmedObservations.removeValue(forKey: turnID)
        deferredByTurnID.removeValue(forKey: turnID)
        return apply(event)
    }

    mutating func reconcileWorkBuddy(
        _ observation: WorkBuddySessionObservation?, key: TaskKey, observedAt: Date
    ) {
        switch observation?.state {
        case let .working(title):
            guard let observation else { return }
            observeWorkBuddyActive(
                observation, title: title, observedAt: observedAt, key: key
            )
            return
        case let .waiting(title, answers, approvals):
            guard let observation else { return }
            observeWorkBuddyActive(
                observation, title: title, requests: [.answer: answers, .approval: approvals],
                observedAt: observedAt, key: key
            )
            return
        case let .pending(transcriptIsReadable):
            if transcriptIsReadable, let observation, var current = turn {
                current.polledAnswers = current.polledAnswers.filter { request, _ in
                    request.kind == .approval && observation.unverifiedApprovalCalls.contains(request.id)
                }
                turn = current
            }
            return
        case .idle, nil:
            break
        }

        if observation != nil { workBuddyNeedsIdleAfterStop = false }
        guard var turn, turn.status?.state == .running else { return }
        guard let observation else {
            if turn.isWorkBuddySnapshot || !turn.polledAnswers.isEmpty { workBuddyClientExited() }
            return
        }
        // For Hook work, a working revision newer than this submission must precede
        // the idle revision. An idle row from before the submission cannot end it.
        if let pendingAt = turn.polledAnswers.values.compactMap(\.source).max(),
           observation.updatedAt < pendingAt { return }
        if !turn.isWorkBuddySnapshot {
            guard let working = turn.workBuddyWorkingUpdatedAt, observation.updatedAt > working else { return }
        }
        let event = AgentEvent(
            key: key, kind: .workBuddyStopped, observedAt: observedAt, origin: .startupSnapshot
        )
        _ = updateStatus(.completed, at: EventTime(event), in: &turn, endedWithoutOutcome: true)
        self.turn = turn
        recordObservation(event)
    }

    private mutating func observeWorkBuddyActive(
        _ observation: WorkBuddySessionObservation, title: String,
        requests: [PendingRequestKind: [String: Date]] = [:], observedAt: Date, key: TaskKey
    ) {
        if turn?.status?.state != .running {
            // An active row can outlive its Hook Stop until WorkBuddy commits the idle state.
            guard !workBuddyNeedsIdleAfterStop else { return }
            if let previousID = turn?.id { retire(previousID) }
            turn = Turn(isWorkBuddySnapshot: true)
            unconfirmedObservations.removeAll()
            let event = AgentEvent(
                key: key, kind: .stateObserved(.running), observedAt: observedAt,
                origin: .startupSnapshot, displayTitle: title.isEmpty ? nil : title
            )
            _ = applyAssociated(event, at: EventTime(event))
        }
        guard var current = turn else { return }
        // A title describes the session and has no generation semantics.
        if !title.isEmpty { displayTitle = title }
        if let prompt = current.promptObservedAt, observation.updatedAt > prompt {
            current.workBuddyWorkingUpdatedAt = max(
                current.workBuddyWorkingUpdatedAt ?? observation.updatedAt, observation.updatedAt
            )
        }
        if let pendingAt = current.polledAnswers.values.compactMap(\.source).max(),
           observation.updatedAt < pendingAt {
            turn = current
            return
        }
        var pending = current.polledAnswers.filter { request, _ in
            request.kind == .approval && observation.unverifiedApprovalCalls.contains(request.id)
        }
        for (kind, requestsByID) in requests {
            for (id, sourceTime) in requestsByID {
                if let prompt = current.promptObservedAt, sourceTime < prompt { continue }
                let request = Request(kind: kind, id: id)
                let event = AgentEvent(
                    key: key, kind: .stateObserved(kind.taskState), observedAt: observedAt,
                    origin: .startupSnapshot, sourceTimestamp: sourceTime, requestID: id
                )
                pending[request] = current.polledAnswers[request] ?? EventTime(event)
                if current.polledAnswers[request] == nil { recordObservation(event) }
            }
        }
        current.polledAnswers = pending
        turn = current
    }

    mutating func hideTerminalStatus() {
        turn?.hidesTerminalStatus = true
    }

    mutating func workBuddyClientExited() {
        guard turn?.status?.state == .running else { return }
        if let previousID = turn?.id { retire(previousID) }
        turn = nil
        unconfirmedObservations.removeAll()
    }

    func canApplyStartupSnapshot(_ event: AgentEvent) -> Bool {
        guard hasRealtimeEvidence else { return true }
        // A late snapshot can add an independent request to the confirmed turn.
        // It cannot change the active turn, reopen a resolved request, or replace live state.
        guard let turn, let turnID = turn.id, turnID == event.turnID,
              let requestID = event.requestID, !requestID.isEmpty,
              case let .stateObserved(state) = event.kind, let pendingKind = state.pendingKind else {
            return false
        }
        let request = Request(kind: pendingKind, id: requestID)
        return turn.pending[request] == nil && turn.resolved[request] == nil
    }

    mutating func apply(_ event: AgentEvent) -> Bool {
        let time = EventTime(event)
        let turnID = event.turnID?.isEmpty == false ? event.turnID : nil
        switch event.kind {
        case .toolExecutionFinished:
            // PostToolUse can resolve an observed approval in the current turn.
            guard event.key.provider == .codex, event.origin == .realtime,
                  let turnID, matchesTurn(turnID) else { return false }
            return applyAssociated(event, at: time)
        case .turnEnded, .workBuddyStopped, .codexInterrupted:
            guard let turnID, matchesTurn(turnID) else { return false }
        default:
            break
        }
        switch association(for: event, turnID: turnID) {
        case .older:
            return false
        case let .retired(id):
            retire(id)
            return true
        case .uncertain:
            if let turnID, !event.kind.isTurnStart {
                deferredByTurnID[turnID, default: []].append(event)
            }
            if turnID == nil || time.source == nil || event.kind.isTurnStart {
                if unconfirmedObservations[turnID].map({ !time.isEarlier(than: $0) }) ?? true {
                    unconfirmedObservations[turnID] = time
                }
            }
            recordObservation(event)
            return true
        case .new:
            if let priorID = turn?.id, priorID != turnID {
                retire(priorID)
            }
            if event.key.provider == .codex,
               event.origin == .realtime,
               case .promptSubmitted = event.kind,
               let turnID {
                for deferredTurnID in Array(deferredByTurnID.keys) where deferredTurnID != turnID {
                    retire(deferredTurnID)
                }
            }
            turn = Turn(id: turnID)
            unconfirmedObservations.removeAll()
            _ = applyAssociated(event, at: time)
            if let turnID, let source = time.source {
                replayDeferredEvents(for: turnID, from: source)
            }
            return true
        case .current:
            let applied = applyAssociated(event, at: time)
            guard turnID != nil, !unconfirmedObservations.isEmpty, event.origin == .realtime else {
                return applied
            }
            // Receive time can dismiss display uncertainty but cannot establish a new turn.
            let remaining = unconfirmedObservations.filter { !$0.value.isEarlier(than: time) }
            let resolvedUncertainty = remaining.count != unconfirmedObservations.count
            unconfirmedObservations = remaining
            if resolvedUncertainty { recordObservation(event) }
            return applied || resolvedUncertainty
        }
    }

    private mutating func applyAssociated(_ event: AgentEvent, at time: EventTime) -> Bool {
        guard var turn else { return false }
        let updated = update(&turn, with: event, at: time)
        let establishedStart = event.kind.isTurnStart && turn.sourceStartedAt == nil && time.source != nil
        if establishedStart { turn.sourceStartedAt = time.source }
        guard updated || establishedStart else { return false }
        if case .promptSubmitted = event.kind, turn.promptObservedAt == nil {
            turn.promptObservedAt = time.observed
        }
        if event.origin == .realtime, turn.firstRealtimeEvidenceAt == nil {
            switch event.kind {
            case .turnEnded, .workBuddyStopped, .codexInterrupted, .requestResolved:
                break
            default:
                turn.firstRealtimeEvidenceAt = time.source ?? time.observed
            }
        }
        if case .workBuddyStopped = event.kind {
            workBuddyNeedsIdleAfterStop = true
        }
        if let source = time.source, turn.latestSourceTimestamp.map({ source > $0 }) ?? true {
            turn.latestSourceTimestamp = source
        }
        self.turn = turn
        recordObservation(event)
        updateMetadata(with: event, at: time)
        return true
    }

    private mutating func replayDeferredEvents(for turnID: String, from start: Date) {
        let deferred = deferredByTurnID.removeValue(forKey: turnID) ?? []
        let dated = deferred.filter { $0.sourceTimestamp != nil }
        let ordered = dated.sorted { EventTime($0).isEarlier(than: EventTime($1)) }
        for event in ordered where (event.sourceTimestamp ?? start) >= start {
            _ = applyAssociated(event, at: EventTime(event))
        }
        for event in deferred where event.sourceTimestamp == nil {
            _ = applyAssociated(event, at: EventTime(event))
        }

        // Other buckets can still belong to later turns. Events before the confirmed start are obsolete.
        for otherID in Array(deferredByTurnID.keys) {
            let remaining = deferredByTurnID[otherID, default: []].filter {
                ($0.sourceTimestamp ?? start) >= start
            }
            deferredByTurnID[otherID] = remaining.isEmpty ? nil : remaining
        }
    }

    private var hasUncertainTurn: Bool {
        if !unconfirmedObservations.isEmpty { return true }
        guard let lastSource = turn?.latestSourceTimestamp else { return !deferredByTurnID.isEmpty }
        return deferredByTurnID.values.contains { events in
            events.contains { $0.sourceTimestamp.map { $0 >= lastSource } ?? false }
        }
    }

    mutating func retire(_ turnID: String) {
        retiredTurnIDs.insert(turnID)
        deferredByTurnID.removeValue(forKey: turnID)
        unconfirmedObservations.removeValue(forKey: turnID)
    }

    private func association(for event: AgentEvent, turnID: String?) -> Association {
        if let turnID, retiredTurnIDs.contains(turnID) { return .older }
        guard let turn else { return .new }
        if turn.id == turnID {
            if turnID == nil, turn.status?.state.isTerminal == true,
               case .turnStarted = event.kind,
               let last = turn.latestSourceTimestamp, let source = event.sourceTimestamp,
               source > last {
                return .new
            }
            return .current
        }

        if case .promptSubmitted = event.kind, event.origin == .realtime, let turnID {
            // A Hook submission identifies the active turn.
            // Submissions for previously observed generations were rejected above.
            if event.key.provider == .codex,
               let reference = turn.sourceStartedAt ?? turn.latestSourceTimestamp,
               let source = event.sourceTimestamp,
               source < reference {
                return .retired(turnID)
            }
            return .new
        }

        if case .permissionRequested = event.kind,
           event.origin == .realtime,
           event.key.provider == .codex,
           turnID != nil {
            // The live Hook identifies the active turn but has no source timestamp.
            // Retired turn IDs were rejected above, and dated stale events remain older.
            if let reference = turn.sourceStartedAt ?? turn.latestSourceTimestamp,
               let source = event.sourceTimestamp,
               source < reference {
                return .older
            }
            return .new
        }

        guard let reference = turn.sourceStartedAt ?? turn.latestSourceTimestamp,
              let source = event.sourceTimestamp else {
            return .uncertain
        }
        if source < reference {
            if let turnID, event.kind.isTurnStart, turn.sourceStartedAt != nil {
                return .retired(turnID)
            }
            return .older
        }
        // A later tool or completion event may still belong to an older turn.
        if event.kind.isTurnStart, turnID != nil, source > reference {
            return .new
        }
        return .uncertain
    }

    private func update(_ turn: inout Turn, with event: AgentEvent, at time: EventTime) -> Bool {
        switch event.kind {
        case .turnStarted, .promptSubmitted:
            return updateStatus(.running, at: time, in: &turn)
        case .turnEnded:
            if event.key.provider == .codex {
                return stopCodexTurn(at: time, in: &turn)
            }
            return updateStatus(.completed, at: time, in: &turn)
        case .workBuddyStopped:
            return updateStatus(.completed, at: time, in: &turn, endedWithoutOutcome: true)
        case .codexInterrupted:
            return updateStatus(.cancelled, at: time, in: &turn)
        case .permissionRequested:
            if event.key.provider == .codex, turn.status?.state.isTerminal != true {
                if let toolName = event.toolName {
                    turn.codexApprovalRequests.append(.init(toolName: toolName, time: time))
                }
            }
            return openRequest(.approval, id: nil, at: time, in: &turn)
        case .toolExecutionFinished:
            return resolveCodexApprovalFromToolCompletion(event.toolName, at: time, in: &turn)
        case let .stateObserved(state):
            if let pendingKind = state.pendingKind {
                if event.origin == .startupSnapshot, pendingKind == .answer, turn.status?.endedByCodexStop == true {
                    return openRequest(pendingKind, id: event.requestID, at: time, in: &turn, allowsAfterStop: true)
                }
                return openRequest(pendingKind, id: event.requestID, at: time, in: &turn)
            }
            return updateStatus(state, at: time, in: &turn)
        case let .requestResolved(pendingKind):
            return resolveRequest(pendingKind, id: event.requestID, at: time, in: &turn)
        }
    }

    private func stopCodexTurn(at time: EventTime, in turn: inout Turn) -> Bool {
        guard turn.status?.state.isTerminal != true else { return false }
        // A turn can end with an async question. Stop clears approvals but cannot
        // establish that a structured question was answered.
        let endedWithoutOutcome = turn.promptObservedAt != nil && turn.unidentifiedApprovalAt == nil
            && !turn.pending.keys.contains { $0.kind == .approval }
        turn.status = Status(state: .completed, time: time, endedWithoutOutcome: endedWithoutOutcome,
                             endedByCodexStop: true)
        turn.pending = turn.pending.filter { $0.key.kind == .answer }
        turn.resolved = turn.resolved.filter { $0.key.kind == .answer }
        turn.unidentifiedApprovalAt = nil
        turn.codexApprovalRequests.removeAll()
        turn.hasUnidentifiedRequest = false
        return true
    }

    private func resolveCodexApprovalFromToolCompletion(
        _ toolName: String?, at time: EventTime, in turn: inout Turn
    ) -> Bool {
        guard let toolName, turn.status?.state.isTerminal != true else { return false }
        let matching = turn.codexApprovalRequests.indices.filter {
            let request = turn.codexApprovalRequests[$0]
            return request.toolName == toolName && request.time.observed <= time.observed
        }
        // PermissionRequest has no tool-call identifier. Only resolve when the
        // tool name identifies exactly one observed approval in this turn.
        guard matching.count == 1, let index = matching.first else { return false }
        turn.codexApprovalRequests.remove(at: index)
        turn.unidentifiedApprovalAt = turn.codexApprovalRequests
            .min { $0.time.observed < $1.time.observed }?.time
        if turn.status.map({ !time.isEarlier(than: $0.time) }) ?? true {
            turn.status = Status(state: .running, time: time)
        }
        return true
    }

    private func updateStatus(
        _ state: TaskState, at time: EventTime, in turn: inout Turn, endedWithoutOutcome: Bool = false
    ) -> Bool {
        if let previous = turn.status {
            if previous.state.isTerminal {
                guard state.isTerminal, time.provesLater(than: previous.time) else { return false }
            } else if !state.isTerminal, time.isEarlier(than: previous.time) {
                return false
            }
        }

        turn.status = Status(state: state, time: time, endedWithoutOutcome: endedWithoutOutcome)
        if state.isTerminal {
            turn.pending.removeAll()
            turn.polledAnswers.removeAll()
            turn.resolved.removeAll()
            turn.unidentifiedApprovalAt = nil
            turn.codexApprovalRequests.removeAll()
            turn.hasUnidentifiedRequest = false
        }
        return true
    }

    private func openRequest(
        _ kind: PendingRequestKind, id: String?, at time: EventTime, in turn: inout Turn,
        allowsAfterStop: Bool = false
    ) -> Bool {
        guard allowsAfterStop || turn.status?.state.isTerminal != true else { return false }
        guard let id, !id.isEmpty else {
            if kind == .approval {
                if turn.unidentifiedApprovalAt.map({ time.isEarlier(than: $0) }) ?? true {
                    turn.unidentifiedApprovalAt = time
                }
            } else {
                turn.hasUnidentifiedRequest = true
            }
            return true
        }
        let request = Request(kind: kind, id: id)
        if let resolution = turn.resolved[request], !time.provesLater(than: resolution) {
            return false
        }
        if let previous = turn.pending[request], !time.isEarlier(than: previous) {
            return false
        }
        turn.pending[request] = time
        return true
    }

    private func resolveRequest(
        _ kind: PendingRequestKind, id: String?, at time: EventTime, in turn: inout Turn
    ) -> Bool {
        let isAnswerAfterStop = kind == .answer && turn.status?.endedByCodexStop == true
        guard isAnswerAfterStop || turn.status?.state.isTerminal != true else { return false }
        guard let id, !id.isEmpty else {
            turn.hasUnidentifiedRequest = true
            return true
        }
        let request = Request(kind: kind, id: id)
        if let openedAt = turn.pending[request], openedAt.provesLater(than: time) {
            return false
        }
        if let resolution = turn.resolved[request], !time.provesLater(than: resolution) {
            return false
        }
        turn.resolved[request] = time
        turn.pending.removeValue(forKey: request)
        turn.polledAnswers.removeValue(forKey: request)
        if isAnswerAfterStop { return true }
        if let prior = turn.status, time.isEarlier(than: prior.time) {
            return true
        }
        turn.status = Status(state: .unknown, time: time)
        return true
    }

    private mutating func recordObservation(_ event: AgentEvent) {
        if event.origin == .realtime {
            hasRealtimeEvidence = true
        }
        if lastObservedAt.map({ event.observedAt > $0 }) ?? true {
            lastObservedAt = event.observedAt
        }
    }

    private mutating func updateMetadata(with event: AgentEvent, at time: EventTime) {
        guard event.displayTitle != nil || event.projectLabel != nil || event.deepLinkTarget != nil else {
            return
        }
        if let metadataTime, time.isEarlier(than: metadataTime) { return }
        displayTitle = event.displayTitle ?? displayTitle
        projectLabel = event.projectLabel ?? projectLabel
        deepLinkTarget = event.deepLinkTarget ?? deepLinkTarget
        metadataTime = time
    }

    func item(for key: TaskKey) -> TaskItem? {
        guard let lastObservedAt, let turn else { return nil }
        let isUncertain = hasUncertainTurn
        let pending = isUncertain ? nil : oldestRequest(in: turn)
        let unidentifiedApprovalIsOldest: Bool
        if let approvalTime = turn.unidentifiedApprovalAt, let pending {
            unidentifiedApprovalIsOldest = approvalTime.isEarlier(than: pending.value)
        } else {
            unidentifiedApprovalIsOldest = turn.unidentifiedApprovalAt != nil
        }
        let status = turn.status
        let state: TaskState
        if isUncertain {
            state = .unknown
        } else if unidentifiedApprovalIsOldest {
            state = .waitingApproval
        } else if let pending {
            state = pending.key.kind.taskState
        } else if turn.hasUnidentifiedRequest {
            state = .unknown
        } else if let status {
            if status.state.isTerminal && turn.hidesTerminalStatus { return nil }
            state = status.state
        } else {
            return nil
        }
        return TaskItem(
            id: key,
            turnID: turn.id,
            requestID: unidentifiedApprovalIsOldest ? nil : pending?.key.id,
            displayTitle: displayTitle,
            projectLabel: projectLabel,
            deepLinkTarget: deepLinkTarget,
            state: state,
            observedAt: lastObservedAt,
            waitingSince: unidentifiedApprovalIsOldest
                ? turn.unidentifiedApprovalAt?.displayTime
                : pending?.value.displayTime,
            endedAt: state.isTerminal ? status?.time.displayTime : nil,
            endedWithoutOutcome: state.isTerminal && status?.endedWithoutOutcome == true
        )
    }

    private func oldestRequest(in turn: Turn) -> (key: Request, value: EventTime)? {
        turn.pending.merging(turn.polledAnswers) { left, right in
            left.isEarlier(than: right) ? left : right
        }.min { left, right in
            if left.value.displayTime != right.value.displayTime {
                return left.value.displayTime < right.value.displayTime
            }
            if left.key.kind != right.key.kind {
                return left.key.kind == .approval
            }
            return left.key.id < right.key.id
        }
    }
}
