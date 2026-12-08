import Combine
import SwiftUI

@MainActor
private final class QueuePosition: @MainActor ObservableObject {
    @Published private(set) var rowTopOffsets: [TaskKey: CGFloat] = [:]

    func update(_ offsets: [TaskKey: CGFloat]) {
        guard offsets.count == rowTopOffsets.count,
              offsets.allSatisfy({ key, offset in
                  guard let previous = rowTopOffsets[key] else { return false }
                  return abs(previous - offset) <= 0.5
              }) else {
            rowTopOffsets = offsets
            return
        }
    }
}

private enum QueueRowsPosition: PreferenceKey {
    static let defaultValue: [TaskKey: CGFloat] = [:]

    static func reduce(value: inout [TaskKey: CGFloat], nextValue: () -> [TaskKey: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

struct BoardView: View {
    @ObservedObject var store: BoardStore
    @StateObject private var queuePosition = QueuePosition()
    @Environment(\.colorScheme) private var colorScheme

    private var palette: BoardPalette { BoardPalette(dark: colorScheme == .dark) }

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < Layout.compactWidth
            let inset = compact ? CGFloat(12) : Layout.horizontalInset
            let queueRoom = geometry.size.height - 2 * Layout.verticalInset
                - Layout.headerHeight - Layout.footerHeight - 2 * Layout.sectionSpacing
            let capacity = Layout.rowCapacity(in: queueRoom)

            ScrollViewReader { reader in
                let tasks = store.presentation.items
                let pending = tasks.filter { $0.state.pendingKind != nil }
                let running = tasks.count { $0.state == .running }
                let ended = tasks.filter { $0.state.isTerminal }
                let endedCount = Layout.retainedEndedCount(
                    ended.count, activeCount: pending.count + running, rowCapacity: capacity
                )
                let queue = tasks.filter { !$0.state.isTerminal } + ended.prefix(endedCount)
                let visibleRows = min(queue.count, capacity)
                let rowHeight = Layout.rowHeight(in: queueRoom, visibleRows: visibleRows)
                let queueHeight = queue.isEmpty
                    ? max(0, queueRoom)
                    : min(
                        max(0, queueRoom),
                        rowHeight * CGFloat(visibleRows) + Layout.rowSpacing * CGFloat(max(0, visibleRows - 1))
                    )
                let offscreen = hiddenPending(
                    queue, pending: pending, viewportHeight: queueHeight
                )

                VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                    header(
                        pending: pending.count, running: running, ended: endedCount,
                        offscreen: offscreen, compact: compact
                    ) { reader.scrollTo($0.id, anchor: .top) }
                    boardContent(queue, height: queueHeight,
                                 rowHeight: rowHeight, compact: compact)
                    footer(hasTasks: !tasks.isEmpty, compact: compact)
                }
                .frame(maxWidth: Layout.maximumWidth, alignment: .topLeading)
                .padding(.horizontal, inset)
                .padding(.vertical, Layout.verticalInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(palette.background)
                .onChange(of: store.presentation.scene) { _, _ in
                    queuePosition.update([:])
                    if let first = store.presentation.items.first {
                        reader.scrollTo(first.id, anchor: .top)
                    }
                }
            }
        }
        .alert("无法打开原会话", isPresented: showingSessionJumpFailure,
               presenting: store.presentation.sessionJumpFailure) { _ in
            Button("返回看板", role: .cancel) {}
        } message: { failure in
            Text(failure.message)
        }
    }

    private var showingSessionJumpFailure: Binding<Bool> {
        Binding(
            get: { store.presentation.sessionJumpFailure != nil },
            set: { if !$0 { store.dismissSessionJumpFailure() } }
        )
    }

    private func header(
        pending: Int, running: Int, ended: Int, offscreen: [TaskItem], compact: Bool,
        jump: @escaping (TaskItem) -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(pending)")
                    .font(.system(size: compact ? 30 : 36, weight: .bold, design: .monospaced))
                    .foregroundStyle(pending > 0 ? palette.attentionInk : palette.text)
                Text("待处理")
                    .font(.system(size: compact ? 23 : 27, weight: .semibold))
                    .foregroundStyle(palette.text)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if let lastOffscreen = offscreen.last, store.presentation.selectedItem == nil {
                Button("\(offscreen.count) 项未显示") { jump(lastOffscreen) }
                    .font(.system(size: 13, weight: .semibold))
                    .help("跳到最后一条未显示的待处理任务")
                    .accessibilityHint("跳到最后一条未显示的待处理任务")
                    .accessibilityIdentifier("jump-hidden")
            }

            Spacer(minLength: 0)

            HStack(spacing: compact ? 9 : 18) {
                metric("运行中", count: running, icon: "play.circle", color: palette.runningInk)
                metric("已结束", count: ended, icon: "checkmark.circle", color: palette.successInk)
            }
        }
        .frame(height: Layout.headerHeight)
    }

    private func metric(_ label: String, count: Int, icon: String, color: Color) -> some View {
        Label {
            Text("\(label) \(count)")
                .monospacedDigit()
                .foregroundStyle(palette.secondary)
                .lineLimit(1)
                .fixedSize()
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(color)
                .accessibilityHidden(true)
        }
        .font(.system(size: 13, weight: .medium))
    }

    @ViewBuilder
    private func boardContent(
        _ items: [TaskItem], height: CGFloat, rowHeight: CGFloat, compact: Bool
    ) -> some View {
        if let item = store.presentation.selectedItem {
            taskDetails(item)
                .frame(height: height)
        } else if items.isEmpty {
            VStack(spacing: Layout.rowSpacing) {
                ForEach(AgentProvider.allCases, id: \.self) { provider in
                    sourceCard(provider, status: store.sourcePresentation(for: provider))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .frame(height: height)
        } else {
            let sessionLabels = store.presentation.scene == nil ? sameTitleSessionLabels() : [:]
            ScrollView(.vertical) {
                VStack(spacing: Layout.rowSpacing) {
                    ForEach(items) { item in
                        TaskRowView(
                            item: item, palette: palette, compact: compact, rowHeight: rowHeight,
                            sessionLabel: sessionLabels[item.id],
                            select: { store.open(item) },
                            dismiss: store.presentation.scene == nil && item.state.isTerminal
                                ? { store.dismissTerminalItem(item) }
                                : nil
                        )
                        .id(item.id)
                        .background {
                            GeometryReader { row in
                                Color.clear.preference(
                                    key: QueueRowsPosition.self,
                                    value: [item.id: row.frame(in: .named("board-queue")).minY]
                                )
                            }
                        }
                    }
                }
            }
            .coordinateSpace(name: "board-queue")
            .onPreferenceChange(QueueRowsPosition.self) { offsets in queuePosition.update(offsets) }
            .frame(height: height)
            .accessibilityIdentifier("task-queue")
        }
    }

    private func sameTitleSessionLabels() -> [TaskKey: String] {
        var labels: [TaskKey: String] = [:]
        let titleGroups = Dictionary(grouping: store.presentation.items, by: \.boardTitle)
        for group in titleGroups.values where group.count > 1 {
            let suffixGroups = Dictionary(grouping: group) { String($0.providerSessionID.suffix(8)) }
            for (suffix, matches) in suffixGroups {
                let ordered = matches.sorted { ($0.provider.rawValue, $0.providerSessionID)
                    < ($1.provider.rawValue, $1.providerSessionID) }
                for (index, item) in ordered.enumerated() {
                    labels[item.id] = ordered.count > 1 ? "尾号 \(suffix) #\(index + 1)" : "尾号 \(suffix)"
                }
            }
        }
        return labels
    }

    private func sourceCard(_ provider: AgentProvider, status: SourcePresentation) -> some View {
        let appearance = sourceAppearance(status, for: provider)
        return HStack(spacing: 15) {
            Image(systemName: appearance.icon)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(appearance.ink)
                .frame(width: 38, height: 38)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                Text(provider.boardName)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(palette.text)
                Text(appearance.label)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(appearance.ink)
                if let summary = store.sourceCapabilitySummary(for: provider) {
                    Text(summary)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 17)
        .frame(height: Layout.minimumRowHeight)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 11))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("source-\(provider.rawValue)")
    }

    private func taskDetails(_ item: TaskItem) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label(item.boardAppearance.label, systemImage: item.boardAppearance.icon)
                    .foregroundStyle(palette.ink(for: item.state))
                    .font(.system(size: 14, weight: .semibold))

                Spacer()

                Button("返回看板", action: store.closeDetails)
                    .keyboardShortcut(.cancelAction)
            }

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(item.boardTitle)
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(palette.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(item.boardSubtitle)
                        .font(.system(size: 14))
                        .foregroundStyle(palette.secondary)
                    Text("此会话来自模拟数据。")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 11))
    }

    private func footer(hasTasks: Bool, compact: Bool) -> some View {
        HStack(spacing: compact ? 10 : 18) {
            if hasTasks && (!compact || store.presentation.scene == nil) {
                ForEach(AgentProvider.allCases, id: \.self) { provider in
                    let appearance = sourceAppearance(store.sourcePresentation(for: provider), for: provider)
                    Label("\(provider.boardName) · \(appearance.label)", systemImage: appearance.icon)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(appearance.ink)
                        .lineLimit(1)
                        .help(store.sourceCapabilitySummary(for: provider) ?? appearance.label)
                        .accessibilityHint(store.sourceCapabilitySummary(for: provider) ?? "")
                }
            }

            Spacer(minLength: 0)

            if store.presentation.isPlaying {
                Button("停止播放", action: store.stopPlayback)
                    .font(.system(size: 12))
            }

            Picker(
                selection: Binding(
                    get: { store.presentation.scene },
                    set: { store.select($0) }
                )
            ) {
                Text("实际来源").tag(Optional<SimulationScene>.none)
                Divider()
                ForEach(SimulationScene.allCases) { scene in
                    Text(scene.rawValue).tag(Optional(scene))
                }
            } label: {
                let scene = store.presentation.scene
                Label(
                    scene.map { "模拟 · \($0.rawValue)" } ?? "实际来源",
                    systemImage: scene == nil ? "dot.radiowaves.left.and.right" : "rectangle.3.group"
                )
                .accessibilityIdentifier("source-selection-title")
            }
            .pickerStyle(.menu)
            .font(.system(size: 12, weight: .medium))
            .accessibilityLabel("数据来源")
            .accessibilityIdentifier("source-selection")

            if !store.presentation.isPlaying {
                Button("播放状态更新", action: store.startPlayback)
                    .font(.system(size: 12))
                    .help("播放模拟状态更新")
            }
        }
        .frame(height: Layout.footerHeight)
    }

    private func sourceAppearance(
        _ status: SourcePresentation, for provider: AgentProvider
    ) -> (label: String, icon: String, ink: Color) {
        let showsCodexStartupSnapshot = provider == .codex && store.showsCodexStartupSnapshot
        switch status {
        case .tasks:
            return (showsCodexStartupSnapshot ? "待回答已同步" : "已同步", "checkmark.circle", palette.successInk)
        case .noTasks:
            return (showsCodexStartupSnapshot ? "未发现待回答" : "无任务", "tray", palette.secondary)
        case .partiallySynchronized:
            let label = showsCodexStartupSnapshot ? "待回答未完全同步" : "当前状态未完全同步"
            return (label, "exclamationmark.circle", palette.attentionInk)
        case .sourceNotSynchronized: return ("来源未同步", "arrow.trianglehead.clockwise", palette.attentionInk)
        case .capabilityUnsupported: return ("该能力不支持", "minus.circle", palette.secondary)
        }
    }

    private func hiddenPending(
        _ queue: [TaskItem], pending: [TaskItem], viewportHeight: CGFloat
    ) -> [TaskItem] {
        let pendingKeys = Set(pending.map(\.id))
        return queue.filter { item in
            guard pendingKeys.contains(item.id) else { return false }
            guard let rowTop = queuePosition.rowTopOffsets[item.id] else { return false }
            return rowTop >= viewportHeight
        }
    }

}
