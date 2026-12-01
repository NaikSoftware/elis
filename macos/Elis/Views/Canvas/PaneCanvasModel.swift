import AppKit
import ElisCore
import Observation

extension Notification.Name {
    /// Posted with the session as its object when the canvas should take the keyboard.
    static let elisFocusCanvasComposer = Notification.Name("elisFocusCanvasComposer")
}

/// PaneCanvasModel is one session's canvas state: the feed, the model built from it and its layout.
@MainActor @Observable final class PaneCanvasModel {
    let sessionID: UUID
    /// The pane identity the feed reads; a canvas that moves to another pane gets a new model.
    let paneIdentity: UUID?
    let feed: CanvasFeed
    private(set) var model = CanvasModel()
    private(set) var layout = CanvasLayout(model: CanvasModel(), level: .turn, width: 0, expanded: [], lanes: [])
    var expanded: Set<String> = []
    var lanes: [String] = []
    @ObservationIgnored private var hosts = 0
    @ObservationIgnored weak var keySink: NSView?
    /// Set when focus was asked before the key sink reached a window; the sink takes it on arrival.
    @ObservationIgnored var focusPending = false

    init(sessionID: UUID, paneIdentity: UUID?, remote: Bool, perform: @escaping CanvasFeed.Perform) {
        self.sessionID = sessionID
        self.paneIdentity = paneIdentity
        feed = CanvasFeed(session: sessionID, paneID: paneIdentity, remote: remote, perform: perform)
    }

    /// appeared and disappeared count the hosts on screen; the feed polls while there is one.
    func appeared() {
        hosts += 1
        if hosts == 1 { feed.start() }
    }

    func disappeared() {
        hosts = max(0, hosts - 1)
        if hosts == 0 { feed.stop() }
    }

    func rebuild(level: CanvasLevel) {
        let state = feed.state
        model = CanvasBuilder.build(items: state.items, pending: state.pending, meta: state.meta, agentItems: feed.agentItems)
        layout = CanvasLayout(model: model, level: level, width: 0, expanded: expanded, lanes: lanes)
    }
}

/// CanvasRegistry keeps one `PaneCanvasModel` per session, so the deck and the zoom host share it.
@MainActor final class CanvasRegistry {
    static let shared = CanvasRegistry()
    /// The app's own dispatch, so an attached or server row reads its transcript through the remote routing.
    var perform: CanvasFeed.Perform = { request in
        await HtmlOverlayRegistry.shared.dispatch?(request) ?? ControlResponse(ok: false, error: "control is unavailable")
    }
    private var models: [UUID: PaneCanvasModel] = [:]

    /// model returns the session's model, replacing one for another pane; never call it from a view body.
    func model(for session: Session) -> PaneCanvasModel {
        let pane = session.canvas?.pane
        if let model = models[session.id], model.paneIdentity == pane { return model }
        models[session.id]?.feed.stop()
        let model = PaneCanvasModel(sessionID: session.id, paneIdentity: pane,
                                    remote: session.remoteHost != nil || session.remoteSessionID != nil,
                                    perform: { [unowned self] in await perform($0) })
        models[session.id] = model
        return model
    }

    func release(session: UUID) {
        models.removeValue(forKey: session)?.feed.stop()
    }

    /// focus gives the keyboard to `session`'s canvas; false when no canvas host is in a window yet.
    @discardableResult func focus(_ session: Session) -> Bool {
        NotificationCenter.default.post(name: .elisFocusCanvasComposer, object: session)
        guard session.canvas != nil else { return false }
        let model = model(for: session)
        guard let sink = model.keySink, let window = sink.window else {
            model.focusPending = true
            return false
        }
        if window.firstResponder !== sink { window.makeFirstResponder(sink) }
        return true
    }
}
