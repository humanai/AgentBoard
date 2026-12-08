enum CapabilityState: Equatable, Sendable {
    case verified
    case unverified
    case unsupported
}

enum ProviderCapability: Sendable {
    case startupSnapshot
    case runningState
    case approvalState
    case answerState
    case sessionDeepLink
}

enum SourcePresentation: Equatable, Sendable {
    case tasks
    case noTasks
    case partiallySynchronized
    case sourceNotSynchronized
    case capabilityUnsupported
}

struct ProviderCapabilities: Equatable, Sendable {
    var startupSnapshot: CapabilityState = .unverified
    var runningState: CapabilityState = .unverified
    var approvalState: CapabilityState = .unverified
    var answerState: CapabilityState = .unverified
    var sessionDeepLink: CapabilityState = .unverified

    subscript(capability: ProviderCapability) -> CapabilityState {
        switch capability {
        case .startupSnapshot: startupSnapshot
        case .runningState: runningState
        case .approvalState: approvalState
        case .answerState: answerState
        case .sessionDeepLink: sessionDeepLink
        }
    }

    // Both arguments describe the selected capability in this run.
    func presentation(
        for capability: ProviderCapability,
        isSynchronized: Bool,
        hasCurrentTasks: Bool
    ) -> SourcePresentation {
        switch self[capability] {
        case .unsupported:
            return .capabilityUnsupported
        case .unverified:
            return .sourceNotSynchronized
        case .verified:
            guard isSynchronized else { return .sourceNotSynchronized }
            return hasCurrentTasks ? .tasks : .noTasks
        }
    }
}
