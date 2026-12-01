import ElisCore
import Foundation

extension ControlServer {
    /// `session.view` runs on the Mac showing the row, whatever host runs its panes: the canvas is this Mac's view state.
    func setSessionView(_ target: String?, window: String?, options: SessionViewOptions) -> ControlResponse {
        resolver.resolveSession(target, window: window) { store, id in
            guard let session = store.session(withID: id) else { return ControlResponse(ok: false, error: "no such session") }
            let addressed: StatusPane?
            switch session.paneAddress(token: options.paneID, pane: options.pane) {
            case .unknownToken(let token): return Self.unknownPaneID(token)
            case .pane(.scratch): return ControlResponse(ok: false, error: "session.view takes --pane left or right")
            case .pane(let resolved): addressed = resolved
            }
            switch store.applyView(options.mode, level: options.level, pane: addressed, forSession: id) {
            case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
            case .success(let canvas):
                actions.canvasViewChanged(session)
                var result = ControlResult(id: id.uuidString, text: canvas == nil ? "terminal" : "canvas",
                                           pane: session.canvasPane?.rawValue ?? session.agentPane?.rawValue)
                result.level = canvas?.level.rawValue
                return ControlResponse(ok: true, result: result)
            }
        }
    }
}
