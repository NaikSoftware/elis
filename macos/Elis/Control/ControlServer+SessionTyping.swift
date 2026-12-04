import ElisCore
import Foundation

extension ControlServer: SessionTyping {
    func typeLine(_ line: String, into sessionID: UUID, store: AppStore) async -> Bool {
        await injectText(line + "\n", into: sessionID, store: store, select: false, pane: .left).ok
    }

    func typeAgentRename(_ input: AgentRenameInput, into sessionID: UUID, store: AppStore) {
        guard let session = store.session(withID: sessionID) else { return }
        let slot = input.pane == .right ? session.splitSurface : session.surface
        guard let surface = slot as? GhosttySurfaceView else { return }
        if coveredType(input.text, into: surface, session: sessionID, clearStatus: false) != nil { return }
        _ = surface.inject(text: input.text)
    }
}
