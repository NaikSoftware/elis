import ElisCore
import Foundation

/// CanvasScreenSource reads the screen of the pane a canvas stands in for; tests inject grids.
@MainActor protocol CanvasScreenSource {
    func grid(session: Session, pane: StatusPane) async -> ScreenGrid?
}

/// PaneScreenSource reads the pane's daemon with styles, here or on its origin, else a colourless viewport grid.
@MainActor struct PaneScreenSource: CanvasScreenSource {
    weak var server: ControlServer?

    init(server: ControlServer) {
        self.server = server
    }

    func grid(session: Session, pane: StatusPane) async -> ScreenGrid? {
        if let screen = await server?.styledScreen(session, pane: pane) { return screen.grid }
        let slot = pane == .right ? session.splitSurface : session.surface
        return (slot as? GhosttySurfaceView)?.readScreenText(all: false, lines: nil).map(ScreenGrid.init(text:))
    }
}
