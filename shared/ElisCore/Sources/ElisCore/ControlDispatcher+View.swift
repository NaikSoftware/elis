/// `session.view`'s parsed arguments.
public struct SessionViewOptions: Sendable, Equatable {
    public var mode: CanvasViewRequest
    public var level: CanvasLevel?
    public var pane: StatusPane?
    public var paneID: String?

    public init(mode: CanvasViewRequest, level: CanvasLevel? = nil, pane: StatusPane? = nil, paneID: String? = nil) {
        self.mode = mode
        self.level = level
        self.pane = pane
        self.paneID = paneID
    }
}

extension ControlDispatcher {
    func dispatchSessionView(_ request: ControlRequest) -> ControlResponse {
        let args = request.args
        guard let mode = CanvasViewRequest(rawValue: args?.mode ?? "toggle") else {
            return ControlResponse(ok: false, error: "invalid view mode")
        }
        var level: CanvasLevel?
        if let raw = args?.level {
            guard let parsed = CanvasLevel(rawValue: raw) else { return ControlResponse(ok: false, error: "invalid canvas level") }
            level = parsed
        }
        switch Self.parseSurfacePane(args?.pane) {
        case .rejected(let rejection): return rejection
        case .pane(.scratch): return ControlResponse(ok: false, error: "session.view takes --pane left or right")
        case .pane(let pane):
            return actions.setSessionView(request.target, window: args?.window,
                                          options: SessionViewOptions(mode: mode, level: level, pane: pane, paneID: args?.paneID))
        }
    }
}
