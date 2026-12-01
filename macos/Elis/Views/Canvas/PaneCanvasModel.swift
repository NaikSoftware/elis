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
    /// Whether the row's panes run on another host, so a file card's click is forwarded there.
    let remoteHost: Bool
    private(set) var model = CanvasModel()
    private(set) var layout = CanvasLayout(model: CanvasModel(), level: .turn, width: 0, expanded: [], lanes: [])
    var expanded: Set<String> = []
    var lanes: [String] = []
    /// Bumped by every rebuild and expansion; the scroller re-reads its mounted blocks on a change.
    private(set) var revision = 0
    @ObservationIgnored private(set) var level = CanvasLevel.turn
    @ObservationIgnored weak var document: CanvasDocumentView?
    @ObservationIgnored private(set) var items: [String: ControlTranscriptItem] = [:]
    @ObservationIgnored private(set) var blockIndex: [String: Int] = [:]
    /// Blocks seen by the last rebuild, and those with a call running, so a new or settled block refreshes its previews.
    @ObservationIgnored private var knownBlocks: Set<String> = []
    @ObservationIgnored private var runningBlocks: Set<String> = []
    /// The block the last `toggleExpanded` changed; the scroller keeps it in place instead of following the bottom.
    @ObservationIgnored private(set) var toggled: String?
    @ObservationIgnored var markdown = CanvasMarkdownCache()
    /// Measured block heights by lane width and block id; a rebuild re-applies them over the estimates.
    @ObservationIgnored private var measured: [String: Double] = [:]
    @ObservationIgnored var previews = CanvasPreviewCache()
    @ObservationIgnored private var hosts = 0
    @ObservationIgnored weak var keySink: NSView?
    /// Set when focus was asked before the key sink reached a window; the sink takes it on arrival.
    @ObservationIgnored var focusPending = false

    init(sessionID: UUID, paneIdentity: UUID?, remote: Bool, remoteHost: Bool = false, perform: @escaping CanvasFeed.Perform) {
        self.sessionID = sessionID
        self.paneIdentity = paneIdentity
        self.remoteHost = remoteHost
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
        self.level = level
        toggled = nil
        index(state.items)
        invalidatePreviews()
        var layout = CanvasLayout(model: model, level: level, width: 0, expanded: expanded, lanes: lanes)
        if level != .overview {
            for block in model.blocks {
                if let height = measured[Self.measureKey(block.id, width: laneWidth(block.lane))] { layout.setMeasuredHeight(height, of: block.id) }
            }
        }
        self.layout = layout
        revision += 1
    }

    func toggleExpanded(_ blockID: String) {
        if expanded.remove(blockID) == nil { expanded.insert(blockID) }
        toggled = blockID
        revision += 1
    }

    func scroll(toBlock id: String) {
        document?.scroll(toBlock: id)
    }

    func setMeasuredHeight(_ height: Double, of blockID: String, width: Double) {
        measured[Self.measureKey(blockID, width: width)] = height
        layout.setMeasuredHeight(height, of: blockID)
    }

    private static func measureKey(_ id: String, width: Double) -> String { "\(Int(width))|\(id)" }

    private func laneWidth(_ lane: CanvasLane) -> Double {
        let metrics = CanvasMetrics()
        guard lane == .lead else { return metrics.agentWidth }
        return level == .event ? metrics.eventWidth : metrics.leadWidth
    }

    private func index(_ lead: [ControlTranscriptItem]) {
        var items: [String: ControlTranscriptItem] = [:]
        for item in lead { items[item.uuid] = item }
        for lane in feed.agentItems.values { for item in lane { items[item.uuid] = item } }
        self.items = items
        blockIndex = Dictionary(model.blocks.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { _, last in last })
    }

    /// A path a new block names, or a block whose calls just settled, may name a file written since it was read.
    private func invalidatePreviews() {
        var known: Set<String> = [], running: Set<String> = []
        for block in model.blocks {
            known.insert(block.id)
            let runs = block.chips.contains(where: \.running)
            if runs { running.insert(block.id) }
            if !knownBlocks.contains(block.id) || (runningBlocks.contains(block.id) && !runs) {
                for path in block.paths { previews.remove(path) }
            }
        }
        (knownBlocks, runningBlocks) = (known, running)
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
                                    remoteHost: session.remoteHost != nil,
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
