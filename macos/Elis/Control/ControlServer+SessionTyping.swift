import ElisCore
import Foundation

extension ControlServer: SessionTyping {
    /// Gives every canvas this server's screen reads and typing, and the composer's focus gate.
    func installCanvas() {
        let registry = CanvasRegistry.shared
        registry.screen = PaneScreenSource(server: self)
        registry.typing = self
        registry.composerMayFocus = { [weak self] store in self?.actions.composerMayTakeFocus(in: store) ?? true }
        registry.viewChanged = { [weak self] session in self?.actions.canvasViewChanged(session) }
    }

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

    func write(_ write: PromptWrite, into sessionID: UUID, pane: StatusPane, store: AppStore) async -> Bool {
        if case .text(let text) = write {
            return await injectText(text, into: sessionID, store: store, select: false, pane: pane).ok
        }
        guard pane != .scratch, let session = store.session(withID: sessionID),
              let surface = (pane == .right ? session.splitSurface : session.surface) as? GhosttySurfaceView else { return false }
        // an ESC inside a paste would end it early and type the rest as keys
        if case .paste(let text) = write, text.unicodeScalars.contains("\u{1B}") { return false }
        switch paneSource(surface, session: session) {
        case .surface:
            switch write {
            case .key(let key): return surface.sendKey(key)
            case .paste(let text):
                guard surface.isRealized else { return false }
                surface.insertPasted(text: text)
                return true
            case .text: return false
            }
        case .daemon(let name, let client):
            let bytes = switch write {
            case .key(let key): Array(key.xterm.utf8)
            // shortcut: these markers rely on mode 2004, which Claude Code always enables; check the mode before reuse
            case .paste(let text): Array("\u{1B}[200~\(text)\u{1B}[201~".utf8)
            case .text: [UInt8]()
            }
            return !bytes.isEmpty && client.type(name: name, bytes: bytes)
        case .remote, .refused:
            return false
        }
    }

    func inputRefusal(for sessionID: UUID, pane: StatusPane, store: AppStore) -> String? {
        guard let session = store.session(withID: sessionID),
              let surface = (pane == .right ? session.splitSurface : session.surface) as? GhosttySurfaceView else { return nil }
        switch paneSource(surface, session: session) {
        case .remote: return Self.remotePaneRefusal
        case .refused(let reason): return reason
        case .surface, .daemon: return nil
        }
    }

    /// The pane's daemon screen with styles, read off the main actor; nil without one or `--vt`. Use only `.grid`.
    func styledScreen(_ session: Session, pane: StatusPane) async -> ZmxScreen? {
        let split = pane == .right
        guard pane != .scratch, let identity = split ? session.splitPaneIdentity : session.paneIdentity,
              let source = liveSource(session, identity: identity, split: split) else { return nil }
        let argv = switch source {
        case let .local(endpoint, daemon): try? RemoteSession.zmxScreenArguments(endpoint: endpoint, daemon: daemon, vt: true)
        case let .remote(host, endpoint, daemon): try? RemoteSession.screenCommand(host: host, endpoint: endpoint, daemon: daemon, vt: true)
        }
        guard let argv, let output = await readRemoteScreen(argv) else { return nil }
        return ZmxScreen(styledOutput: output)
    }
}
