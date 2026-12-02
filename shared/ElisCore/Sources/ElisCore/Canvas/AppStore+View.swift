import Foundation

extension AppStore {
    /// applyView shows the agent canvas on the agent pane or the terminal again; the result is the canvas now shown.
    /// `toggle` with a `level` shows the canvas at that level. A canvas already shown keeps its level when none is given.
    @discardableResult
    public func applyView(_ request: CanvasViewRequest, level: CanvasLevel?, pane: StatusPane?,
                          forSession id: UUID) -> Result<SessionCanvas?, CanvasViewFailure> {
        guard let session = session(withID: id) else { return .failure(.unknownSession) }
        let shows: Bool
        switch request {
        case .terminal:
            guard level == nil else { return .failure(.levelOnTerminal) }
            shows = false
        case .canvas: shows = true
        case .toggle: shows = level != nil || session.canvas == nil
        }
        guard shows else {
            if session.canvas != nil || session.canvasAvailable { session.canvasHeld = true }
            setCanvas(nil, of: session)
            return .success(nil)
        }
        // a shown canvas stays on its pane, whose own agent keeps it alive whatever pane has focus
        if var canvas = session.canvas, pane == nil || pane?.rawValue == session.canvasPane?.rawValue {
            canvas.level = level ?? canvas.level
            setCanvas(canvas, of: session)
            return .success(canvas)
        }
        guard session.canvasAvailable, let agentPane = session.agentPane, let identity = session.identity(of: agentPane)
        else { return .failure(.noAdapter) }
        if let pane, pane != agentPane { return .failure(.notAgentPane(agentPane)) }
        let canvas = SessionCanvas(pane: identity, level: level ?? .detail)
        setCanvas(canvas, of: session)
        return .success(canvas)
    }

    /// setCanvasLevel changes the shown canvas's level; nothing without a canvas.
    public func setCanvasLevel(_ level: CanvasLevel, forSession id: UUID) {
        guard let session = session(withID: id), var canvas = session.canvas else { return }
        canvas.level = level
        setCanvas(canvas, of: session)
    }

    /// stepCanvasLevel moves the level `step` places toward `detail`, a negative step toward `overview`, clamped.
    public func stepCanvasLevel(_ step: Int, forSession id: UUID) {
        guard let level = session(withID: id)?.canvas?.level, let index = CanvasLevel.allCases.firstIndex(of: level)
        else { return }
        let levels = CanvasLevel.allCases
        setCanvasLevel(levels[min(levels.count - 1, max(0, index + step))], forSession: id)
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

    /// followAgentStart shows the canvas on `started`, the pane a canvas-capable agent just started in, unless one is
    /// shown or the user switched to the terminal during this run; `ended` says no such agent runs any more.
    func followAgentStart(_ session: Session, started: StatusPane?, ended: Bool) {
        if ended { session.canvasHeld = false }
        guard let started, session.canvas == nil, !session.canvasHeld, let identity = session.identity(of: started) else { return }
        setCanvas(SessionCanvas(pane: identity), of: session)
    }

    /// dropCanvasIfPaneGone clears a canvas whose pane left the session.
    func dropCanvasIfPaneGone(_ session: Session) {
        if session.canvas != nil, session.canvasPane == nil { setCanvas(nil, of: session) }
    }

    /// canvasNode is the tree's `canvas`, nil while the session shows its terminals; `zoom` is omitted at 1.
    func canvasNode(_ session: Session, zoom: Double? = nil) -> ControlCanvasNode? {
        guard let canvas = session.canvas, let pane = session.canvasPane else { return nil }
        return ControlCanvasNode(pane: pane.rawValue, level: canvas.level.rawValue, zoom: zoom == 1 ? nil : zoom)
    }

    func setCanvas(_ canvas: SessionCanvas?, of session: Session) {
        guard session.canvas != canvas else { return }
        session.canvas = canvas
        save()
        scheduleTreeChanged()
    }
}
