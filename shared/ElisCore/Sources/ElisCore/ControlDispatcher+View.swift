/// `session.view`'s parsed arguments.
public struct SessionViewOptions: Sendable, Equatable {
    public var mode: CanvasViewRequest
    public var pane: StatusPane?
    public var paneID: String?

    public init(mode: CanvasViewRequest, pane: StatusPane? = nil, paneID: String? = nil) {
        self.mode = mode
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
        switch Self.parseSurfacePane(args?.pane) {
        case .rejected(let rejection): return rejection
        case .pane(.scratch): return ControlResponse(ok: false, error: "session.view takes --pane left or right")
        case .pane(let pane):
            return actions.setSessionView(request.target, window: args?.window,
                                          options: SessionViewOptions(mode: mode, pane: pane, paneID: args?.paneID))
        }
    }
}
