import Darwin
import Foundation

private struct TestFailure: Error {
    let message: String
}

@main
@MainActor
struct StateTests {
    static func main() async throws {
        alarm(30)
        defer { alarm(0) }
        let scenarios: [(String, @MainActor () async throws -> Void)] = [
            ("S1-1 七种状态", stateCases),
            ("S1-2 等待优先、运行稳定、终态后置", sorting),
            ("B2 当前任务占满视口时最多显示一条结束提示", endedRowCapacity),
            ("S1-3 去重、元数据与来源隔离", deduplication),
            ("S1-4 拒绝迟到的旧轮次与旧快照", staleEvents),
            ("S1-4 缺失或不确定的轮次", uncertainTurns),
            ("Codex 新回合提交解除其他回合遗留的不确定状态", promptSubmissionResolvesOrphanedTurn),
            ("S1-4 实时审批 Hook 确认新轮次", permissionHookConfirmsNewTurn),
            ("S1-4 先到的待办按确认轮次和来源时间归并", deferredRequests),
            ("S1-4 旧轮确认清理待关联事件，换轮比较起点", retirementAndStartTimes),
            ("S1-4 同轮快照在状态待确认时保留独立待办", snapshotWhileUncertain),
            ("Codex 精确匹配的 rollout 终态可以解除状态待确认", codexTerminalSnapshot),
            ("S1-5 两次审批、待回答及解锁", independentRequests),
            ("S1-5 乱序请求解除与弱请求身份", requestReordering),
            ("S1-5 较早解除不会吞掉后来打开的待办", reopenedRequest),
            ("S1-6 终态抵抗延迟工具事件", terminalState),
            ("S1-6 先到的结束在确认轮次后仍是终态", deferredTerminal),
            ("Codex 同轮实时运行、审批与中断", codexRealtimeLifecycle),
            ("S6 WorkBuddy 先到的结束按会话配对且有容量和时限", workBuddyEarlyStopBounds),
            ("S1-7 能力及三种空状态", capabilityPresentation),
            ("S1 仓库更新、删除与订阅", subscriptions)
        ]
        var failures = 0
        for (name, run) in scenarios {
            do {
                try await run()
                print("PASS \(name)")
            } catch let failure as TestFailure {
                failures += 1
                print("FAIL \(name) \(failure.message)")
            } catch {
                failures += 1
                print("FAIL \(name) \(error)")
            }
        }
        guard failures == 0 else { exit(1) }
        print("PASS S1-9 已通过 \(scenarios.count) 个命令行测试")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw TestFailure(message: message) }
    }

    private static func key(_ id: String, provider: AgentProvider = .codex) -> TaskKey {
        TaskKey(provider: provider, providerSessionID: id)
    }

    private static func date(_ seconds: Int) -> Date {
        Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    private static func event(
        _ kind: AgentEvent.Kind, _ id: String, _ observed: Int,
        source: Int? = nil, turn: String? = "turn", request: String? = nil,
        eventID: String? = nil, provider: AgentProvider = .codex,
        origin: AgentEvent.Origin = .realtime
    ) -> AgentEvent {
        AgentEvent(
            key: key(id, provider: provider), kind: kind, observedAt: date(observed),
            origin: origin, sourceTimestamp: source.map(date), turnID: turn,
            requestID: request, eventID: eventID
        )
    }

    private static func stateCases() throws {
        try expect(Set(TaskState.allCases.map(\.rawValue)) == [
            "running", "waitingApproval", "waitingAnswer", "completed", "failed", "cancelled", "unknown"
        ], "状态集合错误")
    }

    private static func codexRealtimeLifecycle() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        let id = "lifecycle"
        func apply(_ kind: AgentEvent.Kind, _ observed: Int, turn: String) {
            merger.apply(event(kind, id, observed, turn: turn))
        }

        apply(.codexInterrupted, 1, turn: "end-first")
        try expect(store.item(for: key(id)) == nil, "未配对的 Interrupt 不应创建任务")
        apply(.promptSubmitted, 2, turn: "end-first")
        try expect(store.item(for: key(id))?.state == .cancelled &&
                   store.item(for: key(id))?.endedAt == date(1), "先到的 Interrupt 应配对同轮提交")
        apply(.turnEnded, 3, turn: "unseen-old")
        apply(.promptSubmitted, 4, turn: "approval")
        apply(.permissionRequested, 5, turn: "approval")
        apply(.promptSubmitted, 6, turn: "unseen-old")
        try expect(store.item(for: key(id))?.state == .waitingApproval &&
                   store.item(for: key(id))?.turnID == "approval", "旧轮不应覆盖当前审批")
        apply(.turnEnded, 7, turn: "approval")
        let endedApproval = store.item(for: key(id))
        try expect(endedApproval?.state == .completed && endedApproval?.endedWithoutOutcome == false,
                   "Stop 应以原有已完成提示结束当前审批")
        apply(.permissionRequested, 8, turn: "approval")
        try expect(store.item(for: key(id)) == endedApproval, "旧审批不能重开已结束回合")
        apply(.promptSubmitted, 9, turn: "cancel-approval")
        apply(.permissionRequested, 10, turn: "cancel-approval")
        apply(.codexInterrupted, 11, turn: "cancel-approval")
        try expect(store.item(for: key(id))?.state == .cancelled, "Interrupt 应清除同轮审批")
    }

    private static func workBuddyEarlyStopBounds() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        func apply(_ kind: AgentEvent.Kind, session: String, turn: String = "generation", at time: Int) {
            merger.apply(event(kind, session, time, turn: turn, provider: .workBuddy))
        }
        func item(_ session: String) -> TaskItem? {
            store.item(for: key(session, provider: .workBuddy))
        }

        apply(.workBuddyStopped, session: "match", at: 1)
        apply(.promptSubmitted, session: "other", at: 2)
        apply(.promptSubmitted, session: "match", at: 3)
        try expect(item("other")?.state == .running, "不同会话使用相同回合 ID 时错误配对")
        try expect(item("match")?.endedAt == date(1) && item("match")?.endedWithoutOutcome == true,
                   "先到的结束应保留实际接收时间")

        apply(.workBuddyStopped, session: "expired", at: 10)
        apply(.workBuddyStopped, session: "expired", at: 39)
        apply(.promptSubmitted, session: "expired", at: 40)
        try expect(item("expired")?.state == .running, "重复结束事件不应延长配对窗口")

        apply(.workBuddyStopped, session: "oldest", at: 50)
        for index in 1...128 {
            apply(.workBuddyStopped, session: "unpaired-\(index)", at: 51)
        }
        try expect(store.orderedItems.count == 3, "未配对结束事件生成了任务行")
        apply(.promptSubmitted, session: "oldest", at: 52)
        apply(.promptSubmitted, session: "unpaired-128", at: 53)
        try expect(item("oldest")?.state == .running && item("unpaired-128")?.endedWithoutOutcome == true,
                   "超过容量时应淘汰最早的未配对结束事件")
    }

    private static func sorting() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        merger.apply(event(.stateObserved(.completed), "finished", 1, source: 5))
        merger.apply(event(.turnStarted, "running-1", 2))
        merger.apply(event(.turnStarted, "running-2", 3))
        merger.apply(event(.stateObserved(.waitingApproval), "approval", 4, source: 20, request: "a"))
        merger.apply(event(.stateObserved(.waitingAnswer), "answer", 5, source: 10, request: "b"))
        merger.apply(event(.stateObserved(.failed), "failed", 6, source: 30))
        merger.apply(event(.stateObserved(.unknown), "unknown", 7))
        merger.apply(event(.stateObserved(.running), "running-1", 8))
        merger.apply(event(.stateObserved(.running), "running-2", 9))
        merger.apply(event(.stateObserved(.waitingAnswer), "answer", 10, source: 25, request: "b"))

        try expect(store.orderedItems.map(\.providerSessionID) == [
            "answer", "approval", "running-1", "running-2", "unknown", "failed", "finished"
        ], "排序或稳定性错误")
        try expect(store.item(for: key("answer"))?.waitingSince == date(10), "刷新改变了等待起点")
    }

    private static func endedRowCapacity() throws {
        let fourRowViewport = 4 * Layout.minimumRowHeight + 3 * Layout.rowSpacing
        let capacity = Layout.rowCapacity(in: fourRowViewport)
        try expect(capacity == 4, "测试视口应完整显示四行")
        try expect(Layout.retainedEndedCount(3, activeCount: 3, rowCapacity: capacity) == 3,
                   "当前任务未占满视口时，保留全部结束提示供滚动查看")
        try expect(Layout.retainedEndedCount(3, activeCount: 4, rowCapacity: capacity) == 1,
                   "当前任务正好占满视口时只保留一条结束提示")
        try expect(Layout.retainedEndedCount(3, activeCount: 5, rowCapacity: capacity) == 1,
                   "当前任务超出视口时只保留一条结束提示")
        try expect(Layout.retainedEndedCount(0, activeCount: 4, rowCapacity: capacity) == 0,
                   "无结束任务时不应显示结束提示")
    }

    private static func deduplication() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        var update = event(.turnStarted, "shared", 1, eventID: "id")
        update.displayTitle = "示例"
        update.projectLabel = "项目"
        update.deepLinkTarget = URL(string: "example://session/shared")
        merger.apply(update)
        merger.apply(event(.stateObserved(.completed), "shared", 2, eventID: "id"))
        merger.apply(event(.stateObserved(.failed), "shared", 3, eventID: "id"))
        let codexItem = store.item(for: key("shared"))
        try expect(store.orderedItems.count == 1 && codexItem?.state == .running, "事件重复后改变了状态")
        try expect(codexItem?.displayTitle == "示例" && codexItem?.projectLabel == "项目",
                   "显示元数据没有转交")
        try expect(codexItem?.deepLinkTarget == update.deepLinkTarget, "跳转元数据没有转交")
        merger.apply(event(.turnStarted, "shared", 4, eventID: "id", provider: .workBuddy))
        try expect(store.orderedItems.count == 2, "相同会话或事件 ID 混淆了不同来源")
    }

    private static func staleEvents() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        merger.apply(event(.turnStarted, "same", 10, source: 10, turn: "z-old"))
        merger.apply(event(.turnStarted, "same", 20, source: 20, turn: "a-new"))
        merger.apply(event(.stateObserved(.failed), "same", 30, source: 25, turn: "z-old"))
        merger.apply(event(.stateObserved(.completed), "same", 35, source: 12, turn: "unseen-old"))
        merger.apply(event(.stateObserved(.waitingApproval), "same", 40, source: 14, turn: "z-old",
                           request: "a", origin: .startupSnapshot))
        merger.apply(event(.stateObserved(.running), "snapshot-only", 42, source: 19, origin: .startupSnapshot))
        merger.apply(event(.stateObserved(.completed), "snapshot-ended", 43, source: 18,
                           origin: .startupSnapshot))
        try expect(store.item(for: key("same"))?.turnID == "a-new", "旧回合覆盖了新回合")
        try expect(store.item(for: key("same"))?.state == .running, "旧回合或快照改写了实时状态")
        try expect(store.item(for: key("snapshot-only"))?.state == .running, "忽略了有效的当前快照")
        try expect(store.item(for: key("snapshot-ended")) == nil, "快照恢复了历史完成项")

        merger.apply(event(.requestResolved(.approval), "same", 45, source: 24, turn: "a-new",
                           request: "resolved"))
        merger.apply(event(.stateObserved(.running), "same", 46, source: 25, turn: "a-new"))
        merger.apply(event(.stateObserved(.waitingApproval), "same", 47, source: 21, turn: "a-new",
                           request: "resolved", origin: .startupSnapshot))
        try expect(store.item(for: key("same"))?.state == .running, "快照恢复了实时解除的请求")
        merger.apply(event(.stateObserved(.waitingAnswer), "same", 48, source: 22, turn: "a-new",
                           request: "independent", origin: .startupSnapshot))
        try expect(store.item(for: key("same"))?.state == .waitingAnswer, "忽略了同轮快照的独立请求")
    }

    private static func uncertainTurns() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        merger.apply(event(.turnStarted, "same", 10, source: 10, turn: "current"))
        merger.apply(event(.stateObserved(.completed), "same", 11, source: 11, turn: nil))
        try expect(store.item(for: key("same"))?.turnID == "current", "无 ID 的信号改写了回合")
        try expect(store.item(for: key("same"))?.state == .unknown, "有歧义的轮次未显示待确认")
        merger.apply(event(.stateObserved(.running), "same", 12, source: 12, turn: "current"))
        try expect(store.item(for: key("same"))?.state == .running, "较新且可关联的信号未恢复状态")
        merger.apply(event(.turnStarted, "same", 13, turn: "unproven-new"))
        try expect(store.item(for: key("same"))?.state == .unknown, "用接收顺序推断了新轮次")
        merger.apply(event(.turnStarted, "same", 14, source: 14, turn: "proved-new"))
        try expect(store.item(for: key("same"))?.turnID == "proved-new", "明确较新的轮次未切换")
        merger.apply(event(.stateObserved(.running), "same", 16, source: 16, turn: "unseen-tool"))
        try expect(store.item(for: key("same"))?.turnID == "proved-new", "把工具事件的时间误当成新轮开始")
        try expect(store.item(for: key("same"))?.state == .unknown, "无法排序的工具信号未降级")
        merger.apply(event(.turnStarted, "same", 17, source: 15, turn: "unseen-tool"))
        try expect(store.item(for: key("same"))?.turnID == "unseen-tool", "没有用迟到但可排序的新轮起点")
        try expect(store.item(for: key("same"))?.state == .running, "有明确证据后未恢复运行")
        merger.apply(event(.stateObserved(.running), "same", 18, turn: nil))
        try expect(store.item(for: key("same"))?.state == .unknown, "无轮次和来源时间的更新隐去了歧义")
        merger.apply(event(.stateObserved(.running), "same", 20, source: 20, turn: "unseen-tool"))
        try expect(store.item(for: key("same"))?.state == .running, "明确同轮状态未解除缺身份造成的歧义")
        merger.apply(event(.stateObserved(.running), "same", 21, turn: nil))
        merger.apply(event(.stateObserved(.waitingApproval), "same", 22, source: 22,
                           turn: "unseen-tool", request: "confirmed"))
        try expect(store.item(for: key("same"))?.requestID == "confirmed", "弱身份信号一直隐藏已确认待办")
    }

    private static func promptSubmissionResolvesOrphanedTurn() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        merger.apply(event(.turnStarted, "same", 10, source: 10, turn: "current"))
        merger.apply(event(.stateObserved(.running), "same", 11, source: 12, turn: "unrelated"))
        try expect(store.item(for: key("same"))?.state == .unknown,
                   "无法归属到当前回合的实时事件应暂时显示待确认")

        merger.apply(event(.promptSubmitted, "same", 20, turn: "next"))
        try expect(store.item(for: key("same"))?.turnID == "next",
                   "新的 Codex 提交应确认当前回合")
        try expect(store.item(for: key("same"))?.state == .running,
                   "其他回合遗留的事件不应继续让新回合显示待确认")

        merger.apply(event(.stateObserved(.failed), "same", 21, source: 13, turn: "unrelated"))
        try expect(store.item(for: key("same"))?.turnID == "next"
                   && store.item(for: key("same"))?.state == .running,
                   "已清理的旧回合迟到事件不能重新引入待确认或覆盖新状态")
    }

    private static func permissionHookConfirmsNewTurn() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        merger.apply(event(.stateObserved(.waitingAnswer), "same", 10, source: 10,
                           turn: "snapshot-turn", request: "question", origin: .startupSnapshot))
        try expect(store.item(for: key("same"))?.state == .waitingAnswer,
                   "启动快照没有建立先前待回答状态")

        merger.apply(event(.permissionRequested, "same", 10, source: 9, turn: "old-live-turn"))
        try expect(store.item(for: key("same"))?.state == .waitingAnswer
                   && store.item(for: key("same"))?.turnID == "snapshot-turn",
                   "时间戳证明过期的实时审批取代了快照当前轮次")

        merger.apply(event(.permissionRequested, "same", 11, turn: "live-turn"))
        try expect(store.item(for: key("same"))?.state == .waitingApproval,
                   "实时 PermissionRequest 未确认不同于快照的当前轮次")
        try expect(store.item(for: key("same"))?.turnID == "live-turn",
                   "实时 PermissionRequest 未切换到其当前轮次")

        merger.apply(event(.permissionRequested, "same", 12, turn: "snapshot-turn"))
        try expect(store.item(for: key("same"))?.state == .waitingApproval
                   && store.item(for: key("same"))?.turnID == "live-turn",
                   "已退役快照轮次的迟到审批覆盖了当前轮次")

        merger.apply(event(.turnEnded, "same", 13, turn: "live-turn"))
        try expect(store.item(for: key("same"))?.state == .completed,
                   "同轮 Stop 未结束实时审批轮次")
        merger.apply(event(.permissionRequested, "same", 14, turn: "live-turn"))
        try expect(store.item(for: key("same"))?.state == .completed,
                   "同轮 Stop 后的迟到审批重新打开了终态")
    }

    private static func deferredRequests() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        merger.apply(event(.turnStarted, "same", 10, source: 10, turn: "A"))
        merger.apply(event(.stateObserved(.completed), "same", 20, source: 20, turn: "A"))
        merger.apply(event(.stateObserved(.waitingAnswer), "same", 41, source: 21, turn: "unrelated",
                           request: "unrelated-request"))
        merger.apply(event(.requestResolved(.approval), "same", 42, source: 39, turn: "B",
                           request: "already-resolved"))
        merger.apply(event(.stateObserved(.waitingApproval), "same", 43, source: 36, turn: "B",
                           request: "already-resolved"))
        merger.apply(event(.stateObserved(.waitingApproval), "same", 44, source: 40, turn: "B",
                           request: "active", eventID: "duplicate"))
        merger.apply(event(.stateObserved(.waitingApproval), "same", 45, source: 37, turn: "B",
                           request: "fake-copy", eventID: "duplicate"))
        merger.apply(event(.stateObserved(.waitingAnswer), "same", 46, source: 29, turn: "B",
                           request: "before-start"))
        merger.apply(event(.stateObserved(.waitingAnswer), "same", 47, turn: "B", request: "no-time"))
        merger.apply(event(.turnStarted, "same", 48, source: 30, turn: "B"))
        let current = store.item(for: key("same"))
        try expect(current?.turnID == "B" && current?.state == .waitingApproval, "新轮的先到审批丢失")
        try expect(current?.requestID == "active" && current?.waitingSince == date(40), "重放顺序或范围错误")
        merger.apply(event(.stateObserved(.failed), "same", 49, source: 50, turn: "A"))
        try expect(store.item(for: key("same"))?.requestID == "active", "退役轮次在重放后覆盖新轮")
        merger.apply(event(.requestResolved(.approval), "same", 50, source: 48, turn: "B", request: "active"))
        try expect(store.item(for: key("same"))?.requestID == "no-time", "已确认轮次的无来源时间请求丢失")
    }

    private static func retirementAndStartTimes() throws {
        for stopFirst in [true, false] {
            let store = StateStore()
            let merger = Merger(store: store)
            merger.apply(event(.turnStarted, "same", 10, source: 10, turn: "A"))
            merger.apply(event(.stateObserved(.running), "same", 27, source: 27, turn: "A"))
            merger.apply(event(.turnStarted, "same", 28, source: 20, turn: "B"))
            try expect(store.item(for: key("same"))?.turnID == "B", "旧轮工具时间阻挡明确的新轮开始")
            let stop = event(.stateObserved(.completed), "same", stopFirst ? 29 : 33, source: 26, turn: "B")
            if stopFirst { merger.apply(stop) }
            merger.apply(event(.stateObserved(.running), "same", 30, source: 29, turn: "D"))
            try expect(store.item(for: key("same"))?.state == .unknown, "身份未证实的陌生轮次没有显示歧义")
            merger.apply(event(.turnStarted, "same", 31, source: 8, turn: "D"))
            if !stopFirst { merger.apply(stop) }
            try expect(store.item(for: key("same"))?.state == .completed, "已证旧轮仍遮盖 B 的终态")
            merger.apply(event(.stateObserved(.running), "same", 34, source: 35, turn: "D"))
            try expect(store.item(for: key("same"))?.state == .completed, "退役轮次的后续事件重新遮盖终态")
        }
    }

    private static func snapshotWhileUncertain() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        merger.apply(event(.turnStarted, "same", 10, source: 10, turn: "A"))
        merger.apply(event(.stateObserved(.running), "same", 11, turn: nil))
        merger.apply(event(.stateObserved(.waitingApproval), "same", 12, source: 12, turn: "A",
                           request: "independent", origin: .startupSnapshot))
        try expect(store.item(for: key("same"))?.state == .unknown, "快照过早解除实时歧义")
        merger.apply(event(.stateObserved(.running), "same", 15, source: 15, turn: "A"))
        try expect(store.item(for: key("same"))?.requestID == "independent", "不确定期间丢失同轮快照待办")
    }

    private static func codexTerminalSnapshot() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        let key = TaskKey(provider: .codex, providerSessionID: "same")
        merger.apply(event(.turnStarted, "same", 10, source: 10, turn: "turn-A"))
        merger.apply(event(.stateObserved(.unknown), "same", 11, source: 11, turn: "turn-A"))
        let terminal = AgentEvent(
            key: key, kind: .turnEnded, observedAt: date(13), origin: .startupSnapshot,
            sourceTimestamp: date(12), turnID: "turn-A", eventID: "startup-terminal:turn-A:completed"
        )
        _ = merger.reconcileCodexTerminations(["same": [terminal]], ignoring: [])
        try expect(store.item(for: key)?.state == .completed,
                   "同会话、同回合且更晚的 rollout 终态未解除状态待确认")

        let interruptedStore = StateStore()
        let interruptedMerger = Merger(store: interruptedStore)
        interruptedMerger.apply(event(.turnStarted, "same", 14, source: 14, turn: "turn-interrupted"))
        interruptedMerger.apply(event(.stateObserved(.unknown), "same", 15, source: 15, turn: "turn-interrupted"))
        let interrupted = AgentEvent(
            key: key, kind: .codexInterrupted, observedAt: date(17), origin: .startupSnapshot,
            sourceTimestamp: date(16), turnID: "turn-interrupted",
            eventID: "startup-terminal:turn-interrupted:aborted"
        )
        _ = interruptedMerger.reconcileCodexTerminations(["same": [interrupted]], ignoring: [])
        try expect(interruptedStore.item(for: key)?.state == .cancelled,
                   "同会话同回合的 turn_aborted 证据应解除状态待确认并保留取消结果")

        let ambiguousStore = StateStore()
        let ambiguousMerger = Merger(store: ambiguousStore)
        ambiguousMerger.apply(event(.turnStarted, "same", 20, source: 20, turn: "turn-B"))
        ambiguousMerger.apply(event(.stateObserved(.running), "same", 21, turn: nil))
        let staleOrAmbiguous = AgentEvent(
            key: key, kind: .turnEnded, observedAt: date(23), origin: .startupSnapshot,
            sourceTimestamp: date(22), turnID: "turn-B", eventID: "startup-terminal:turn-B:completed"
        )
        _ = ambiguousMerger.reconcileCodexTerminations(["same": [staleOrAmbiguous]], ignoring: [])
        try expect(ambiguousStore.item(for: key)?.state == .unknown,
                   "精确终态错误清除了无法归属的实时不确定事件")

        let staleStore = StateStore()
        let staleMerger = Merger(store: staleStore)
        staleMerger.apply(event(.turnStarted, "same", 30, source: 30, turn: "turn-C"))
        staleMerger.apply(event(.stateObserved(.unknown), "same", 31, source: 40, turn: "turn-C"))
        let staleTerminal = AgentEvent(
            key: key, kind: .turnEnded, observedAt: date(42), origin: .startupSnapshot,
            sourceTimestamp: date(35), turnID: "turn-C", eventID: "startup-terminal:turn-C:completed"
        )
        _ = staleMerger.reconcileCodexTerminations(["same": [staleTerminal]], ignoring: [])
        try expect(staleStore.item(for: key)?.state == .unknown,
                   "较早的 rollout 终态覆盖了同回合较新的实时证据")
    }

    private static func independentRequests() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        merger.apply(event(.turnStarted, "busy", 1, source: 1))
        merger.apply(event(.stateObserved(.running), "other", 2))
        merger.apply(event(.stateObserved(.waitingApproval), "busy", 4, source: 3, request: "first"))
        merger.apply(event(.stateObserved(.waitingApproval), "busy", 5, source: 4, request: "second"))
        merger.apply(event(.stateObserved(.waitingAnswer), "busy", 6, source: 5, request: "first"))
        try expect(store.orderedItems.first?.requestID == "first", "没有选最早待处理请求")

        merger.apply(event(.requestResolved(.approval), "busy", 7, source: 6, request: "first"))
        try expect(store.orderedItems.first?.state == .waitingApproval, "第二个真实审批未保留")
        try expect(store.orderedItems.first?.requestID == "second", "解除了错误的审批项")
        try expect(store.orderedItems.first?.waitingSince == date(4), "未调整到下一请求的起点")
        merger.apply(event(.requestResolved(.approval), "busy", 8, source: 7, request: "second"))
        try expect(store.orderedItems.first?.state == .waitingAnswer, "审批解除误清了同 ID 的提问")
        merger.apply(event(.requestResolved(.answer), "busy", 9, source: 8, request: "first"))
        try expect(store.item(for: key("busy"))?.state == .unknown, "只收到解除就推断恢复运行")
        merger.apply(event(.stateObserved(.running), "busy", 10, source: 9))
        try expect(store.item(for: key("busy"))?.state == .running, "确认恢复执行后未回到运行中")
    }

    private static func requestReordering() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        merger.apply(event(.requestResolved(.approval), "same", 6, source: 5, request: "old"))
        merger.apply(event(.stateObserved(.waitingApproval), "same", 7, source: 4, request: "old"))
        try expect(store.item(for: key("same"))?.state == .unknown, "迟到的旧请求复活")
        merger.apply(event(.stateObserved(.waitingAnswer), "same", 8, source: 8, request: "active"))
        merger.apply(event(.requestResolved(.answer), "same", 9, source: 7, request: "active"))
        merger.apply(event(.requestResolved(.answer), "same", 10, source: 9))
        try expect(store.item(for: key("same"))?.state == .waitingAnswer, "旧或无身份的解除清空已关联请求")
        merger.apply(event(.requestResolved(.answer), "same", 11, source: 10, request: "active"))
        try expect(store.item(for: key("same"))?.state == .unknown, "身份不明时未降级到待确认")
    }

    private static func reopenedRequest() throws {
        for resolveFirst in [true, false] {
            let store = StateStore()
            let merger = Merger(store: store)
            merger.apply(event(.turnStarted, "same", 10, source: 10))
            let resolve = event(.requestResolved(.approval), "same", resolveFirst ? 11 : 13,
                                source: 11, request: "reused")
            if resolveFirst { merger.apply(resolve) }
            merger.apply(event(.stateObserved(.waitingApproval), "same", 12, source: 12, request: "reused"))
            if !resolveFirst { merger.apply(resolve) }
            try expect(store.item(for: key("same"))?.requestID == "reused", "较早解除吞掉新待办")
            merger.apply(event(.requestResolved(.approval), "same", 14, source: 14, request: "reused"))
            try expect(store.item(for: key("same"))?.requestID == nil, "较新解除未清理待办")
        }
    }

    private static func terminalState() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        merger.apply(event(.stateObserved(.completed), "same", 30, source: 20))
        merger.apply(event(.stateObserved(.running), "same", 40, source: 19))
        merger.apply(event(.stateObserved(.running), "same", 41, source: 21))
        merger.apply(event(.stateObserved(.waitingApproval), "same", 42, request: "late"))
        try expect(store.item(for: key("same"))?.state == .completed, "迟到的同轮事件复活了终态")
        try expect(store.item(for: key("same"))?.requestID == nil, "终态仍有未解决请求")
        merger.apply(event(.turnStarted, "same", 50, source: 25, turn: "new-turn"))
        try expect(store.item(for: key("same"))?.state == .running, "新轮次未复用会话行")
        try expect(store.orderedItems.count == 1, "重复添加了同一会话")
    }

    private static func deferredTerminal() throws {
        let store = StateStore()
        let merger = Merger(store: store)
        merger.apply(event(.turnStarted, "same", 10, source: 10, turn: "A"))
        merger.apply(event(.stateObserved(.completed), "same", 20, source: 20, turn: "A"))
        merger.apply(event(.stateObserved(.completed), "same", 42, source: 41, turn: "B"))
        merger.apply(event(.stateObserved(.waitingApproval), "same", 43, source: 40,
                           turn: "B", request: "closed-by-stop"))
        merger.apply(event(.turnStarted, "same", 44, source: 30, turn: "B"))
        let current = store.item(for: key("same"))
        try expect(current?.turnID == "B" && current?.state == .completed, "先到的结束被新轮开始覆盖")
        try expect(current?.endedAt == date(41) && current?.requestID == nil, "结束时间或待办状态错误")
        merger.apply(event(.stateObserved(.running), "same", 45, source: 44, turn: "B"))
        try expect(store.item(for: key("same"))?.state == .completed, "延迟工具事件复活终态")
    }

    private static func capabilityPresentation() throws {
        var capabilities = ProviderCapabilities()
        try expect(capabilities.presentation(for: .runningState, isSynchronized: true, hasCurrentTasks: false)
                   == .sourceNotSynchronized, "默认能力未经验证却报告无任务")
        capabilities.runningState = .verified
        try expect(capabilities.presentation(for: .runningState, isSynchronized: false, hasCurrentTasks: true)
                   == .sourceNotSynchronized, "同步失败仍呈现旧任务")
        try expect(capabilities.presentation(for: .runningState, isSynchronized: true, hasCurrentTasks: false)
                   == .noTasks, "已验证且同步成功的空结果错误")
        try expect(capabilities.presentation(for: .runningState, isSynchronized: true, hasCurrentTasks: true)
                   == .tasks, "已同步的真实任务状态错误")
        capabilities.approvalState = .unsupported
        try expect(capabilities.presentation(for: .approvalState, isSynchronized: false, hasCurrentTasks: false)
                   == .capabilityUnsupported, "真正不支持与未验证无法区分")
        try expect(capabilities[.answerState] == .unverified && capabilities[.startupSnapshot] == .unverified
                   && capabilities[.sessionDeepLink] == .unverified, "单项状态误影响其他能力")
    }

    private static func subscriptions() async throws {
        let store = StateStore()
        let merger = Merger(store: store)
        var subscription = store.snapshots().makeAsyncIterator()
        let initial = await subscription.next()
        try expect(initial?.isEmpty == true, "订阅未获初始快照")
        merger.apply(event(.turnStarted, "same", 1))
        let inserted = await subscription.next()
        try expect(inserted?.first?.state == .running, "新增任务未通知订阅者")
        merger.apply(event(.stateObserved(.cancelled), "same", 2))
        let updated = await subscription.next()
        try expect(updated?.first?.state == .cancelled, "任务更新未通知订阅者")
        store.remove(key("same"))
        let removed = await subscription.next()
        try expect(removed?.isEmpty == true && store.item(for: key("same")) == nil, "删除未生效")
    }
}
