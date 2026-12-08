import Foundation

struct WorkBuddySessionObservation: Sendable {
    enum State: Sendable {
        case working(title: String)
        case waiting(title: String, answers: [String: Date], approvals: [String: Date])
        case pending(transcriptIsReadable: Bool)
        case idle
    }

    let state: State
    let updatedAt: Date
    var unverifiedApprovalCalls: Set<String> = []
}
