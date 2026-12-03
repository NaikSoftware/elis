import Foundation

/// SessionCanvas is a session's agent canvas shown in place of one pane's terminal.
public struct SessionCanvas: Equatable, Sendable {
    /// The pane's identity, so the canvas follows a swap or promotion as `hudPaneIdentity` does.
    public var pane: UUID
    /// True on a restored value or after a lost remote link, until the next agent sample or report settles it.
    public var awaitingAgent: Bool

    public init(pane: UUID, awaitingAgent: Bool = false) {
        self.pane = pane
        self.awaitingAgent = awaitingAgent
    }
}

/// CanvasSnapshot is the saved part of a canvas; `awaitingAgent` is never saved, a restore always sets it.
public struct CanvasSnapshot: Codable, Equatable, Sendable {
    public var pane: UUID

    public init(pane: UUID) {
        self.pane = pane
    }

    public init(_ canvas: SessionCanvas) {
        self.init(pane: canvas.pane)
    }
}

/// CanvasViewRequest is what `session.view` asks for.
public enum CanvasViewRequest: String, Sendable {
    case terminal, canvas, toggle
}

/// CanvasViewFailure is why `session.view` refused.
public enum CanvasViewFailure: Error, Equatable, Sendable {
    case unknownSession, noAdapter, notAgentPane(StatusPane)

    public var message: String {
        switch self {
        case .unknownSession: "no such session"
        case .noAdapter: "no adapter"
        case .notAgentPane(let pane): "the agent canvas shows on the agent pane: \(pane.rawValue)"
        }
    }
}

extension SessionLauncher {
    /// hasCanvas says the agent canvas can read this agent's transcript.
    public var hasCanvas: Bool { self == .claude }
}
