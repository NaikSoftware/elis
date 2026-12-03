import AppKit
import ElisCore
import SwiftUI

/// CanvasPalette colours canvas rows from the theme's ANSI slots and the status tints, so one
/// table serves light and dark themes alike.
@MainActor enum CanvasPalette {
    /// sender colours a teammate or subagent by its Claude Code colour name, or a hex colour; nil when it has none.
    static func sender(_ name: String?) -> Color? {
        switch name?.lowercased() {
        case nil: nil
        case "red": slot(1, .red)
        case "green": slot(2, .green)
        case "yellow": slot(3, .yellow)
        case "blue": slot(4, .blue)
        case "purple": slot(5, .purple)
        case "cyan": slot(6, .cyan)
        case "orange": .orange
        case "pink": .pink
        default: NSColor(elisHex: name).map { Color(nsColor: $0) }
        }
    }

    static var success: Color { status(.completed) }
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
