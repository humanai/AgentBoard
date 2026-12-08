import Foundation

enum SimulationScene: String, CaseIterable, Identifiable {
    case parallel = "四行示例"
    case overflow = "待处理溢出"
    case completed = "最近结束"
    case noTasks = "无任务"
    case unsynchronized = "来源未同步"
    case unsupported = "该能力不支持"

    var id: Self { self }
}

@MainActor
final class BoardSimulation {
    struct Example {
        let key: TaskKey
        let title: String
        let project: String

        init(_ provider: AgentProvider, _ session: String, _ title: String, _ project: String) {
            key = TaskKey(provider: provider, providerSessionID: session)
            self.title = title
            self.project = project
        }
    }

    private static let quote = Example(.workBuddy, "WB-108", "汇总供应商报价", "采购计划")
    private static let question = Example(
        .codex, "CX-042",
        "设计副屏任务看板：核对四行布局在长标题、中文标点和连续英文字符下的表现，并检查不同窗口尺寸中的截断、状态对齐和键盘访问",
        "副屏 App"
    )
    private static let guide = Example(.codex, "CX-037", "整理项目文档", "开发手册")
    private static let meeting = Example(.workBuddy, "WB-102", "汇总会议纪要", "周例会")
    private static let delivery = Example(.workBuddy, "WB-110", "整理项目文档", "客户交付")
    private static let links = Example(.codex, "CX-049", "检查会话跳转", "副屏 App")
    private static let budget = Example(.workBuddy, "WB-112", "更新预算表", "财务计划")
    private static let retest = Example(.codex, "CX-051", "重跑页面测试", "界面改版")

    static let playbackStepCount = 5

    let store: StateStore
    private let merger: Merger
    private let scene: SimulationScene
    private var step = 0
    private var time = Date.now.addingTimeInterval(-120)

    init(scene: SimulationScene) {
        let store = StateStore()
        self.store = store
        self.merger = Merger(store: store)
        self.scene = scene

        switch scene {
        case .parallel:
            record(Self.quote, .waitingApproval)
            record(Self.question, .waitingAnswer)
            record(Self.guide, .running)
            record(Self.meeting, .completed)
        case .overflow:
            record(Self.quote, .waitingApproval)
            record(Self.question, .waitingAnswer)
            record(Self.guide, .waitingApproval)
            record(Self.delivery, .waitingAnswer)
            record(Self.links, .waitingApproval)
            record(Self.budget, .waitingApproval)
            record(Self.retest, .running)
            record(Self.meeting, .completed)
        case .completed:
            record(Self.links, .running)
            record(Self.guide, .running)
            record(Self.budget, .running)
            record(Self.meeting, .completed)
            record(Self.delivery, .failed)
            record(Self.retest, .cancelled)
        case .noTasks, .unsynchronized, .unsupported:
            break
        }
    }

    func availability(for provider: AgentProvider) -> (capability: CapabilityState, synchronized: Bool) {
        switch scene {
        case .unsynchronized: (.verified, false)
        case .unsupported: provider == .workBuddy ? (.unsupported, false) : (.verified, true)
        default: (.verified, true)
        }
    }

    func advance() {
        time = Date.now
        switch step {
        case 0:
            record(Self.delivery, .running)
        case 1:
            // Update the existing runner after a newer runner has appeared.
            record(Self.guide, .running)
        case 2:
            resolve(Self.quote, .approval)
            record(Self.quote, .running)
        case 3:
            record(Self.guide, .completed)
        case 4:
            resolve(Self.question, .answer)
            record(Self.question, .running)
        default:
            break
        }
        step += 1
    }

    private func record(_ example: Example, _ state: TaskState) {
        apply(
            state == .running ? .stateObserved(.running) : .stateObserved(state),
            to: example,
            requestID: state.pendingKind == nil ? nil : "request"
        )
    }

    private func resolve(_ example: Example, _ kind: PendingRequestKind) {
        apply(.requestResolved(kind), to: example, requestID: "request")
    }

    private func apply(_ kind: AgentEvent.Kind, to example: Example, requestID: String?) {
        time = time.addingTimeInterval(0.1)
        merger.apply(
            AgentEvent(
                key: example.key, kind: kind, observedAt: time,
                sourceTimestamp: time, turnID: "turn", requestID: requestID,
                displayTitle: example.title, projectLabel: example.project
            )
        )
    }
}
