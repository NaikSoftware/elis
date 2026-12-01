import AppKit
import ElisCore
import Observation

extension Notification.Name {
    /// Posted with the session as its object when the canvas should take the keyboard.
    static let elisFocusCanvasComposer = Notification.Name("elisFocusCanvasComposer")
}

/// CanvasReplay re-plays the transcript from turn `from`: the canvas shows only what had started by `clock`.
struct CanvasReplay: Equatable {
    var from: Int
    /// 1, 3 or 10 times real time.
    var speed: Int
    var clock: Date
}

/// A block on the header shelf; `title` outlives the block leaving the model during a replay.
struct CanvasPin: Equatable, Identifiable {
    var id: String
    var title: String
}

/// One MCP call flying to its server's planet and back, started when the call settles in view.
struct CanvasFlight: Equatable {
    var server: String
    var start: Date
    var duration: Double
    var failed: Bool

    init(server: String, durationMs: Int, failed: Bool, start: Date) {
        self.server = server
        self.start = start
        duration = min(1.8, max(0.25, Double(durationMs) / 1000))
        self.failed = failed
    }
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
    private(set) var lanes: [String] = []
    private(set) var pins: [CanvasPin] = []
    private(set) var replay: CanvasReplay?
    private(set) var flights: [CanvasFlight] = []
    /// True while a host shows this canvas in a visible window; every ticker pauses without it.
    private(set) var onScreen = false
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
    @ObservationIgnored weak var store: AppStore?
    /// The layout y a level change keeps in place (a pinch's pointer, a clicked overview row); nil keeps the viewport centre.
    @ObservationIgnored private var levelAnchorY: Double?
    /// The turn a level change keeps at its viewport offset; the scroller applies it once.
    @ObservationIgnored private var levelAnchor: (turn: Int, offset: Double)?
    /// Blocks that arrived at a lane's tail in the last rebuild; the scroller fades each in once.
    @ObservationIgnored var arrived: Set<String> = []
    @ObservationIgnored private var tails: [CanvasLane: Int] = [:]
    @ObservationIgnored private var runningCalls: Set<String> = []
    @ObservationIgnored private var replayTimes: [String: (start: Date?, done: Date?)] = [:]
    @ObservationIgnored private var replayMarks: [Date] = []
    @ObservationIgnored private var replayTick: Date?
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
        onScreen = true
    }

    func disappeared() {
        hosts = max(0, hosts - 1)
        if hosts == 0 { feed.stop() }
        onScreen = hosts > 0
    }

    /// rebuild folds the feed into the model; `animates` false shows what changed without arrival motion.
    func rebuild(level: CanvasLevel, animates: Bool = true) {
        let state = feed.state
        if level != self.level { anchorLevelChange() }
        if let clock = replay?.clock {
            model = CanvasBuilder.build(items: cut(state.items, at: clock), pending: [], meta: state.meta,
                                        agentItems: feed.agentItems.mapValues { cut($0, at: clock) })
        } else {
            model = CanvasBuilder.build(items: state.items, pending: state.pending, meta: state.meta, agentItems: feed.agentItems)
        }
        self.level = level
        toggled = nil
        index(state.items)
        invalidatePreviews()
        noteArrivals(animates: animates)
        var layout = CanvasLayout(model: model, level: level, width: 0, expanded: expanded, lanes: lanes)
        if level != .overview {
            for block in model.blocks {
                if let height = measured[Self.measureKey(block.id, width: laneWidth(block.lane))] { layout.setMeasuredHeight(height, of: block.id) }
            }
        }
        self.layout = layout
        revision += 1
    }

    /// setLevel asks the store for `level`, keeping the turn at layout y `anchor`, else the one at the viewport centre, in place.
    func setLevel(_ level: CanvasLevel, anchor: Double?) {
        guard level != self.level else { return }
        levelAnchorY = anchor
        store?.setCanvasLevel(level, forSession: sessionID)
    }

    /// openTurn shows an overview row's turn at turn level where the row was.
    func openTurn(_ id: Int) {
        setLevel(.turn, anchor: layout.y(ofTurn: id))
    }

    func takeLevelAnchor() -> (turn: Int, offset: Double)? {
        defer { levelAnchor = nil }
        return levelAnchor
    }

    /// Runs before the new layout replaces the old one, which is the one that knows what the viewport shows.
    private func anchorLevelChange() {
        defer { levelAnchorY = nil }
        levelAnchor = nil
        guard let viewport = document?.viewport,
              let turn = layout.turn(atY: levelAnchorY ?? Double(viewport.midY)), let top = layout.y(ofTurn: turn) else { return }
        levelAnchor = (turn, top - Double(viewport.minY))
    }

    /// expandLane opens an agent's rail as a lane and pages its transcript; a host too old to name an agent keeps its notice.
    func expandLane(_ agentID: String) {
        guard feed.state.detailed, !lanes.contains(agentID) else { return }
        lanes.append(agentID)
        rebuild(level: level)
        Task { await feed.loadAgent(agentID) }
    }

    func collapseLane(_ agentID: String) {
        lanes.removeAll { $0 == agentID }
        rebuild(level: level)
    }

    /// pin puts a block on the header shelf, or takes a pinned one off it.
    func pin(_ blockID: String) {
        if pins.contains(where: { $0.id == blockID }) { return pins.removeAll { $0.id == blockID } }
        guard let index = blockIndex[blockID] else { return }
        let block = model.blocks[index]
        let line = block.text?.split(whereSeparator: \.isNewline).first.map(String.init)
        pins.append(CanvasPin(id: blockID, title: line ?? block.chips.first.map { CanvasPileView.summary([$0]) } ?? "\(block.kind)"))
    }

    // MARK: - Replay

    func startReplay(turn: Int, speed: Int) {
        guard let start = model.turns.first(where: { $0.id == turn })?.start else { return }
        var marks: [Date] = []
        for item in feed.state.items + feed.agentItems.values.joined() {
            let times = times(of: item)
            marks += [times.start, times.done].compactMap { $0 }
        }
        replayMarks = marks.sorted()
        replayTick = nil
        replay = CanvasReplay(from: turn, speed: speed, clock: start)
        rebuild(level: level)
    }

    func setReplaySpeed(_ speed: Int) { replay?.speed = speed }

    func stopReplay() {
        guard replay != nil else { return }
        replay = nil
        replayMarks = []
        rebuild(level: level, animates: false)
    }

    /// tick moves the replay clock to `now`, or under Reduce Motion one turn a second; it rebuilds only when the clock
    /// crosses an item's start or end.
    func tick(_ now: Date, reduceMotion: Bool) {
        guard var replay else { return }
        let last = replayTick ?? now
        if reduceMotion {
            guard replayTick == nil || now.timeIntervalSince(last) >= 1 else { return }
            replay.clock = model.turns.first { ($0.start ?? .distantPast) > replay.clock }?.start ?? .distantFuture
        } else {
            replay.clock += now.timeIntervalSince(last) * Double(replay.speed)
        }
        replayTick = now
        guard let end = replayMarks.last, replay.clock < end else { return stopReplay() }
        let crossed = marks(upTo: replay.clock) != marks(upTo: self.replay?.clock ?? replay.clock)
        self.replay = replay
        if crossed { rebuild(level: level) }
    }

    private func marks(upTo clock: Date) -> Int {
        var (low, high) = (0, replayMarks.count)
        while low < high {
            let mid = (low + high) / 2
            if replayMarks[mid] <= clock { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private func times(of item: ControlTranscriptItem) -> (start: Date?, done: Date?) {
        if let known = replayTimes[item.uuid] { return known }
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let times = (start: item.time.flatMap { try? format.parse($0) }, done: item.doneTime.flatMap { try? format.parse($0) })
        replayTimes[item.uuid] = times
        return times
    }

    /// cut keeps what had started by `clock`; a call that ends later is still running, with no result yet.
    private func cut(_ items: [ControlTranscriptItem], at clock: Date) -> [ControlTranscriptItem] {
        var kept: [ControlTranscriptItem] = [], lastAt = Int.min
        for item in items {
            let times = times(of: item)
            guard let start = times.start else {
                if item.at <= lastAt { kept.append(item) }
                continue
            }
            guard start <= clock else { continue }
            lastAt = max(lastAt, item.at)
            var item = item
            if let done = times.done, done > clock {
                (item.running, item.durationMs, item.doneTime, item.isError) = (true, nil, nil, nil)
                (item.output, item.mark, item.exitCode, item.status) = (nil, nil, nil, nil)
            }
            kept.append(item)
        }
        return kept
    }

    // MARK: - Arrivals

    /// A block past its lane's previous tail arrived live; one present at the first load or paged in backward did not.
    /// An MCP call that settled since the last rebuild flies to its planet.
    private func noteArrivals(animates: Bool) {
        var tails: [CanvasLane: Int] = [:], running: Set<String> = [], arrived: Set<String> = [], flights: [CanvasFlight] = []
        let now = Date()
        for block in model.blocks {
            let fresh = self.tails[block.lane].map { block.at > $0 } ?? false
            tails[block.lane] = max(tails[block.lane] ?? .min, block.at)
            if fresh { arrived.insert(block.id) }
            for chip in block.chips where chip.server != nil {
                if chip.running {
                    running.insert(chip.id)
                } else if animates, fresh || runningCalls.contains(chip.id), let server = chip.server {
                    flights.append(CanvasFlight(server: server, durationMs: chip.durationMs ?? 0, failed: chip.failed, start: now))
                }
            }
        }
        (self.tails, runningCalls, self.arrived) = (tails, running, animates ? arrived : [])
        let flying = self.flights.filter { now.timeIntervalSince($0.start) < 2 * $0.duration } + flights
        if flying != self.flights { self.flights = flying }
        guard !flights.isEmpty else { return }
        // the orbit's ticker runs while a flight is listed, so a finished one must leave the list
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.7))
            guard let self else { return }
            let now = Date()
            let flying = flights.filter { now.timeIntervalSince($0.start) < 2 * $0.duration }
            if flying != flights { flights = flying }
        }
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
@MainActor @Observable final class CanvasRegistry {
    static let shared = CanvasRegistry()
    /// The canvas's text scale: the HTML page zoom, which the tree's `canvas.zoom` reports; `SettingsModel` pushes it.
    var zoom = 1.0
    /// The app's own dispatch, so an attached or server row reads its transcript through the remote routing.
    @ObservationIgnored var perform: CanvasFeed.Perform = { request in
        await HtmlOverlayRegistry.shared.dispatch?(request) ?? ControlResponse(ok: false, error: "control is unavailable")
    }
    @ObservationIgnored private var models: [UUID: PaneCanvasModel] = [:]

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
