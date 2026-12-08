enum TaskState: String, CaseIterable, Sendable {
    case running
    case waitingApproval
    case waitingAnswer
    case completed
    case failed
    case cancelled
    case unknown

    var pendingKind: PendingRequestKind? {
        switch self {
        case .waitingApproval: .approval
        case .waitingAnswer: .answer
        default: nil
        }
    }

    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled: true
        default: false
        }
    }
}

enum PendingRequestKind: Hashable, Sendable {
    case approval
    case answer

    var taskState: TaskState {
        switch self {
        case .approval: .waitingApproval
        case .answer: .waitingAnswer
        }
    }
}
