import SwiftUI

struct TaskRowView: View {
    let item: TaskItem
    let palette: BoardPalette
    let compact: Bool
    let rowHeight: CGFloat
    let sessionLabel: String?
    let select: () -> Void
    let dismiss: (() -> Void)?

    var body: some View {
        let emphasized = item.state.pendingKind != nil
        let appearance = item.boardAppearance
        let subtitle = sessionLabel.map { "\($0) · \(item.boardSubtitle)" } ?? item.boardSubtitle

        HStack(spacing: compact ? 6 : 10) {
            openButton(appearance: appearance, emphasized: emphasized, subtitle: subtitle)
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.secondary)
                        .frame(width: 30, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("收起\(item.boardTitle)")
                .help("收起已结束任务")
            }
        }
        .padding(.trailing, compact ? 12 : 17)
        .frame(maxWidth: .infinity)
        .frame(height: rowHeight)
        .background(
            emphasized ? palette.attentionSurface : palette.surface,
            in: RoundedRectangle(cornerRadius: 11)
        )
        .overlay(alignment: .leading) {
            if emphasized {
                Rectangle()
                    .fill(palette.attentionInk)
                    .frame(width: 3)
                    .clipShape(RoundedRectangle(cornerRadius: 11))
                    .accessibilityHidden(true)
            }
        }
    }

    private func openButton(
        appearance: (label: String, icon: String), emphasized: Bool, subtitle: String
    ) -> some View {
        Button(action: select) {
            HStack(spacing: compact ? 12 : 16) {
                sourceIcon

                VStack(alignment: .leading, spacing: 5) {
                    Text(item.boardTitle)
                        .font(.system(size: compact ? 18 : 21, weight: .semibold))
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(subtitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(emphasized ? palette.attentionText : palette.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)

                Label(appearance.label, systemImage: appearance.icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(item.endedWithoutOutcome ? palette.secondary : palette.ink(for: item.state))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.leading, compact ? 12 : 17)
            .frame(height: rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .frame(height: rowHeight)
        .contentShape(Rectangle())
        .onKeyPress(.return) {
            select()
            return .handled
        }
        .accessibilityLabel("\(item.boardTitle)，\(subtitle)，\(appearance.label)")
        .accessibilityIdentifier("task-\(item.providerSessionID)")
        .help(sessionLabel != nil
              ? "\(item.boardTitle)\n\(item.boardSubtitle) · \(item.providerSessionID)"
              : item.boardTitle)
    }

    private var sourceIcon: some View {
        Group {
            if let icon = AgentAppIcons.image(for: item.provider, dark: palette.dark) {
                Image(nsImage: icon)
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: item.provider == .codex ? "terminal" : "person.crop.square")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(palette.sourceInk(item.provider))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(palette.sourceSurface(item.provider), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .frame(width: 38, height: 38)
        .accessibilityHidden(true)
    }
}

extension TaskItem {
    var boardAppearance: (label: String, icon: String) {
        if endedWithoutOutcome { return ("已结束", "stop.circle") }
        return state.boardAppearance
    }

    var boardTitle: String {
        if let displayTitle, !displayTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return displayTitle
        }
        if let projectLabel, !projectLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return projectLabel
        }
        return String(providerSessionID.prefix(6))
    }

    var boardSubtitle: String {
        if let projectLabel,
           !projectLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           projectLabel != boardTitle {
            return "\(provider.boardName) · \(projectLabel)"
        }
        return provider.boardName
    }
}

extension AgentProvider {
    var boardName: String {
        switch self {
        case .codex: "Codex"
        case .workBuddy: "WorkBuddy"
        }
    }
}

extension TaskState {
    var boardAppearance: (label: String, icon: String) {
        switch self {
        case .running: ("运行中", "play.circle")
        case .waitingApproval: ("待审批", "exclamationmark.circle")
        case .waitingAnswer: ("待回答", "questionmark.circle")
        case .completed: ("已完成", "checkmark.circle")
        case .failed: ("失败", "xmark.circle")
        case .cancelled: ("已取消", "minus.circle")
        case .unknown: ("状态待确认", "circle.dotted")
        }
    }
}
