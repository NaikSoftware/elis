import Foundation

/// CanvasLevel is how much of the agent's work the canvas shows, ordered from least to most detail.
public enum CanvasLevel: String, Codable, Sendable, CaseIterable {
    case overview, turn, event
}

/// SessionCanvas is a session's agent canvas shown in place of one pane's terminal.
public struct SessionCanvas: Equatable, Sendable {
    /// The pane's identity, so the canvas follows a swap or promotion as `hudPaneIdentity` does.
    public var pane: UUID
    public var level: CanvasLevel
    /// True on a restored value or after a lost remote link, until the next agent sample or report settles it.
    public var awaitingAgent: Bool

    public init(pane: UUID, level: CanvasLevel = .turn, awaitingAgent: Bool = false) {
        self.pane = pane
        self.level = level
        self.awaitingAgent = awaitingAgent
    }
}

/// CanvasSnapshot is the saved part of a canvas; `awaitingAgent` is never saved, a restore always sets it.
public struct CanvasSnapshot: Codable, Equatable, Sendable {
    public var pane: UUID
    public var level: CanvasLevel

    public init(pane: UUID, level: CanvasLevel) {
        self.pane = pane
        self.level = level
    }

    public init(_ canvas: SessionCanvas) {
        self.init(pane: canvas.pane, level: canvas.level)
    }
}

/// CanvasViewRequest is what `session.view` asks for.
public enum CanvasViewRequest: String, Sendable {
    case terminal, canvas, toggle
}

/// CanvasViewFailure is why `session.view` refused.
public enum CanvasViewFailure: Error, Equatable, Sendable {
    case unknownSession, noAdapter, notAgentPane(StatusPane), levelOnTerminal

    public var message: String {
        switch self {
        case .unknownSession: "no such session"
        case .noAdapter: "no adapter"
        case .notAgentPane(let pane): "the agent canvas shows on the agent pane: \(pane.rawValue)"
        case .levelOnTerminal: "session.view terminal takes no --level"
        }
    }
}

extension SessionLauncher {
    /// hasCanvas says the agent canvas can read this agent's transcript.
    public var hasCanvas: Bool { self == .claude }
}
