import Foundation

extension AppStore {
    /// applyView shows the agent canvas on the agent pane or the terminal again; the result is the canvas now shown.
    @discardableResult
    public func applyView(_ request: CanvasViewRequest, pane: StatusPane?,
                          forSession id: UUID) -> Result<SessionCanvas?, CanvasViewFailure> {
        guard let session = session(withID: id) else { return .failure(.unknownSession) }
        let shows: Bool
        switch request {
        case .terminal: shows = false
        case .canvas: shows = true
        case .toggle: shows = session.canvas == nil
        }
        guard shows else {
            setCanvas(nil, of: session)
            return .success(nil)
        }
        // a shown canvas stays on its pane, whose own agent keeps it alive whatever pane has focus
        if let canvas = session.canvas, pane == nil || pane?.rawValue == session.canvasPane?.rawValue {
            return .success(canvas)
        }
        guard session.canvasAvailable, let agentPane = session.agentPane, let identity = session.identity(of: agentPane)
        else { return .failure(.noAdapter) }
        if let pane, pane != agentPane { return .failure(.notAgentPane(agentPane)) }
        let canvas = SessionCanvas(pane: identity)
        setCanvas(canvas, of: session)
        return .success(canvas)
    }

    /// settleCanvas follows a sample: the canvas stays while its own pane `keeps` a canvas-capable agent, a restored
    /// one moves to the picked agent's pane, and anything else returns to the terminal.
    /// A focus change never moves a shown canvas, so keys stay where the user put them.
    func settleCanvas(_ session: Session, keeps: Bool, agent: SessionLauncher?, pane: StatusPane?) {
        guard var canvas = session.canvas else { return }
        if !keeps {
            guard canvas.awaitingAgent, agent?.hasCanvas == true, let identity = pane.flatMap(session.identity(of:)) else {
                return setCanvas(nil, of: session)
            }
            canvas.pane = identity
        }
        canvas.awaitingAgent = false
        setCanvas(canvas, of: session)
    }

    /// openCanvas shows the canvas on `started`, the pane a canvas-capable agent just started in, unless one is shown.
    /// A switch to the terminal therefore holds until the next start, since nothing else opens it.
    func openCanvas(_ session: Session, onAgentStartIn started: StatusPane?) {
        guard let started, session.canvas == nil, let identity = session.identity(of: started) else { return }
        setCanvas(SessionCanvas(pane: identity), of: session)
    }

    /// dropCanvasIfPaneGone clears a canvas whose pane left the session.
    func dropCanvasIfPaneGone(_ session: Session) {
        if session.canvas != nil, session.canvasPane == nil { setCanvas(nil, of: session) }
    }

    /// canvasNode is the tree's `canvas`, nil while the session shows its terminals; `zoom` is omitted at 1.
    func canvasNode(_ session: Session, zoom: Double? = nil) -> ControlCanvasNode? {
        guard session.canvas != nil, let pane = session.canvasPane else { return nil }
        return ControlCanvasNode(pane: pane.rawValue, zoom: zoom == 1 ? nil : zoom)
    }

    func setCanvas(_ canvas: SessionCanvas?, of session: Session) {
        guard session.canvas != canvas else { return }
        session.canvas = canvas
        save()
        scheduleTreeChanged()
    }
}
