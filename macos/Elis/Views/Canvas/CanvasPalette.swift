import AppKit
import ElisCore
import SwiftUI

/// CanvasPalette colours canvas blocks and chips from the theme's ANSI slots and the status tints, so one
/// table serves light and dark themes alike.
@MainActor enum CanvasPalette {
    static func chip(_ cls: CanvasChipClass) -> Color {
        switch cls {
        case .test: slot(2, .green)
        case .build: slot(3, .yellow)
        case .lint: slot(5, .purple)
        case .gitWrite: slot(4, .blue)
        case .gitRead: slot(12, .blue)
        case .search: slot(6, .cyan)
        case .read: slot(14, .cyan)
        case .edit: .appAccent
        case .mcp: slot(13, .purple)
        case .agent: status(.active)
        case .workflow: slot(11, .yellow)
        case .skill: slot(10, .green)
        case .web: slot(12, .blue)
        case .run, .other: slot(8, .gray)
        }
    }

    static func block(_ kind: CanvasBlockKind) -> Color {
        switch kind {
        case .prompt: .appAccent
        case .error: failure
        case .question, .permission: status(.blocked)
        case .taskEnd: status(.completed)
        case .agent: status(.active)
        case .workflow: slot(11, .yellow)
        case .edit: slot(4, .blue)
        case .reply, .pile, .badge, .message, .recap, .compactBand, .command: slot(8, .gray)
        }
    }

    static var failure: Color { slot(1, .red) }
    static var denial: Color { status(.blocked) }

    private static func slot(_ index: Int, _ fallback: Color) -> Color {
        let palette = GhosttyApp.shared.terminalPalette
        guard palette.indices.contains(index), let color = NSColor(elisHex: palette[index]) else { return fallback }
        return Color(nsColor: color)
    }

    private static func status(_ status: AgentStatus) -> Color {
        Color(nsColor: GhosttyApp.shared.statusColor(for: status))
    }
}
