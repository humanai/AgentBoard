import Foundation

struct CodexApprovalTarget: Sendable {
    let key: TaskKey
    let turnID: String
    let requestedAt: Date
}

struct CodexApprovalDecision: Sendable {
    let key: TaskKey
    let turnID: String
    let executionID: String
    let decidedAt: Date
}
