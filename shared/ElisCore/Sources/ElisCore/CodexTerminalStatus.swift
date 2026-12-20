import Foundation

/// The TUI writes to the pane displaying the conversation even when a shared daemon runs its hooks.
public enum CodexTerminalState: String, Sendable, Equatable {
    case working, blocked, ready, done, idle

    /// Only Codex's root OSC 7501 report describes this pane. A child task can finish before the turn.
    public init?(programStatus body: String) {
        guard body.utf8.count <= 4087 else { return nil }
        var app: Substring?
        var state: Substring?
        for field in body.split(separator: ":") {
            guard let equals = field.firstIndex(of: "=") else { return nil }
            let value = field[field.index(after: equals)...]
            switch field[..<equals] {
            case "app" where app == nil: app = value
            case "state" where state == nil: state = value
            case "app", "state": return nil
            case "id": return nil
            default: continue
            }
        }
        guard app == "codex" else { return nil }
        switch state {
        case "idle", "clear": self = .idle
        case "working": self = .working
        case "blocked", "error": self = .blocked
        case "done": self = .done
        default: return nil
        }
    }

    static let blockedMarkers = ["[ ! ] ", "[ . ] "]

    /// A Live reattach replays the screen but can miss the last OSC. Only seed an ongoing turn
    /// from a recognizable footer. An idle prompt says nothing about a previous completion.
    public init?(restoredScreen: String) {
        let rows = restoredScreen.split(separator: "\n", omittingEmptySubsequences: false).suffix(12)
        for row in rows.reversed() {
            // Codex's Command Center can occupy the left side of the same row.
            let content = row.lastIndex(of: "│").map { row[row.index(after: $0)...] } ?? row
            let line = content.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if line.hasPrefix("press enter to confirm") || line == "allow command?"
                || line.hasPrefix("enter to submit answer") || line.hasPrefix("enter to submit all")
                || line.contains("| enter to submit answer") || line.contains("| enter to submit all") {
                self = .blocked
                return
            }
            // Codex appends background terminal counts and command hints after the timer.
            if line.firstMatch(of: /^[•◦⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏]\s+.+\((?:\d+[dhms]\s*)+[•·]\s*esc to interrupt\)/) != nil {
                self = .working
                return
            }
        }
        return nil
    }

    public init(title: String) {
        let scalars = title.unicodeScalars
        if let first = scalars.first, (0x2800...0x28FF).contains(first.value) {
            self = .working
        } else if Self.blockedMarkers.contains(where: title.hasPrefix) {
            self = .blocked
        } else {
            self = .ready
        }
    }

    public var inProgress: Bool { self == .working || self == .blocked }

    /// A plain title only ends an observed turn. An explicit done can be the first report, since
    /// Konsole coalesces consecutive OSCs. A later idle leaves dismissal to the user's reset setting.
    public func status(after previous: CodexTerminalState?) -> AgentIndicator? {
        guard self != previous else { return nil }
        switch self {
        case .working: return AgentIndicator(status: .active, blink: true)
        case .blocked: return AgentIndicator(status: .blocked)
        case .done: return AgentIndicator(status: .completed, autoReset: true)
        case .ready: return previous?.inProgress == true ? AgentIndicator(status: .completed, autoReset: true) : nil
        case .idle: return previous?.inProgress == true ? AgentIndicator() : nil
        }
    }
}

/// A submit enables the title fallback. Codex also spins its title during startup.
struct CodexPaneStatus: Equatable {
    var state: CodexTerminalState?
    var armed = false
    var hooksReport = false
}
