import SwiftUI

struct BoardPalette {
    let dark: Bool

    var background: Color { color(0xECF0F5, 0x111620) }
    var surface: Color { color(0xFBFCFF, 0x1B212D) }
    var text: Color { color(0x171C27, 0xF2F5FC) }
    var secondary: Color { color(0x505E73, 0xB1BDD1) }
    var attentionSurface: Color { color(0xFFF1DC, 0x33281D) }
    var attentionInk: Color { color(0x7E3E05, 0xFFD191) }
    var attentionText: Color { color(0x70491F, 0xE2B989) }
    var runningInk: Color { color(0x2455A4, 0x9CC6FF) }
    var successInk: Color { color(0x176446, 0xA0E3BA) }

    func sourceInk(_ provider: AgentProvider) -> Color {
        switch provider {
        case .codex: color(0x20447D, 0xBAD2FF)
        case .workBuddy: color(0x663B79, 0xE9C0F4)
        }
    }

    func sourceSurface(_ provider: AgentProvider) -> Color {
        switch provider {
        case .codex: color(0xE5EEFD, 0x253752)
        case .workBuddy: color(0xF2E8F7, 0x3E2A49)
        }
    }

    func ink(for state: TaskState) -> Color {
        switch state {
        case .waitingApproval, .waitingAnswer: attentionInk
        case .running: runningInk
        case .completed: successInk
        case .failed: color(0xA33133, 0xFFABA7)
        case .cancelled, .unknown: secondary
        }
    }

    private func color(_ light: UInt32, _ dark: UInt32) -> Color {
        let hex = self.dark ? dark : light
        return Color(
            red: Double((hex >> 16) & 255) / 255,
            green: Double((hex >> 8) & 255) / 255,
            blue: Double(hex & 255) / 255
        )
    }
}
