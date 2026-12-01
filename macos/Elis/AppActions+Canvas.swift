import AppKit
import ElisCore

extension AppActions {
    /// toggleCanvas shows the active session's agent canvas or its terminal again: the menu, palette, title-bar
    /// button and `toggle_canvas` chord share it.
    func toggleCanvas() {
        guard uiActionsEnabled, let store, let session = store.activeSession else { return }
        guard case .success = store.applyView(.toggle, level: nil, pane: nil, forSession: session.id) else { return NSSound.beep() }
        canvasViewChanged(session)
    }

    /// stepCanvasLevel moves the shown canvas toward `detail` for a positive step, toward `overview` for a negative one.
    func stepCanvasLevel(_ step: Int) {
        guard uiActionsEnabled, let store, let session = store.activeSession else { return }
        store.stepCanvasLevel(step, forSession: session.id)
    }

    /// canvasViewChanged follows every view change: a selected session in the key window hands the keyboard to
    /// the canvas or back to the terminal; any other session only changes state.
    func canvasViewChanged(_ session: Session) {
        if session.canvas == nil { CanvasRegistry.shared.release(session: session.id) }
        // a search bar on the terminal the canvas now hides would outlive what it searches
        if session.searchActive, let pane = session.canvasPane, session.paneCanvasVisible(pane),
           let searched = session.searchSurface as? GhosttySurfaceView,
           searched === (pane == .left ? session.surface : session.splitSurface) as? GhosttySurfaceView {
            searched.endSearch()
        }
        guard library.windowID(forSession: session.id) == library.activeWindowID,
              library.store(forSession: session.id)?.selectedSessionID == session.id else { return }
        HtmlOverlayRegistry.shared.refocus(session)
    }
}
