import Foundation

struct TaskKey: Hashable, Sendable {
    let provider: AgentProvider
    let providerSessionID: String
}

struct TaskItem: Identifiable, Equatable, Sendable {
    let id: TaskKey
    let turnID: String?
    let requestID: String?
    let displayTitle: String?
    let projectLabel: String?
    let deepLinkTarget: URL?
    let state: TaskState
    let observedAt: Date
    let waitingSince: Date?
    let endedAt: Date?
    var endedWithoutOutcome = false

    var provider: AgentProvider { id.provider }
    var providerSessionID: String { id.providerSessionID }
}
