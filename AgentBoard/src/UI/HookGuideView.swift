import AppKit
import SwiftUI

struct HookGuideView: View {
    let provider: AgentProvider
    let configuration: HookConfiguration?
    let close: () -> Void

    private var name: String { provider == .codex ? "Codex" : "WorkBuddy" }

    private var configurationLocation: String {
        switch provider {
        case .codex:
            "如果直接编辑 ~/.codex/hooks.json，请把完整的 Hook 分组对象加入对应事件的数组。"
        case .workBuddy:
            "在 ~/.workbuddy/settings.json 中，把同一个 Hook 分组对象分别追加到 hooks.UserPromptSubmit 和 hooks.Stop 的数组中。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("\(name) Hook 配置说明")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("关闭", action: close)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    section("追加 AgentBoard 的 Hook") {
                        if provider == .codex {
                            Text("在 Codex 的「设置 → Hooks」中，为 UserPromptSubmit、Interrupt、PermissionRequest、PostToolUse 和 Stop 配置 AgentBoard 的命令。")
                            Text("已有的 AgentBoard UserPromptSubmit、Interrupt、PermissionRequest 和 Stop 命令可以沿用。给 PostToolUse 添加同一分发命令。")
                            Text("如果此前添加了运行状态的临时诊断命令，可在完成采样后移除这些诊断条目。")
                        }
                        Text(configurationLocation)
                        Text("缺少的数组可以手动创建。保留其他工具的条目。每个事件只需一个 AgentBoard 分发命令。")
                    }

                    if let configuration {
                        VStack(alignment: .leading, spacing: 8) {
                            Button("复制命令") { copy(configuration.command) }
                            Text(configuration.command)
                                .font(.system(.body, design: .monospaced))
                                .textSelection(.enabled)
                            Button("复制 Hook 分组 JSON") { copy(configuration.groupJSON) }
                        }
                    } else {
                        Text("此构建缺少 Hook 分发脚本或辅助程序。请重新构建 AgentBoard 后再复制配置。")
                    }

                    if provider == .codex {
                        section("审查并信任") {
                            Text("保存后，在 Codex 的「设置 → Hooks」或输入框旁的「审查 Hooks」（Review hooks）中核对并信任新增或修改的 AgentBoard 命令。")
                        }
                    }

                    section("检查显示") {
                        Text("保持 AgentBoard 开启，在右下角菜单选择「实际来源」。")
                        if provider == .codex {
                            Text("在 Codex 提交一个便于观察的任务，查看「运行中」。等它自然结束后查看「已结束」。再提交一次并手动停止，查看「已取消」。结束提示会自动收起。")
                            Text("审批提示出现时，查看对应会话是否显示「待审批」。处理提示并等回合结束后查看「已完成」。")
                        } else {
                            Text("保存配置后重开 WorkBuddy，提交一项便于观察的纯文本任务。查看任务行是否随本轮从「运行中」切换到「已结束」。")
                        }
                    }

                    section("移动或停用接入") {
                        if provider == .codex {
                            Text("移动 App 后，从新位置打开 AgentBoard，更新指向原位置的 Hook 命令，再分别信任。")
                        } else {
                            Text("移动 App 后，从新位置打开 AgentBoard，复制新配置，更新这两项 Hook，再重开 WorkBuddy。")
                        }
                        Text("停用时，在 \(name) 中移除 AgentBoard 的 Hook，保留其他工具的条目。")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
