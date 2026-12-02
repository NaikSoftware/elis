import AppKit
import ElisCore
import Observation

extension Notification.Name {
    /// Posted with the session as its object when the canvas should take the keyboard.
    static let elisFocusCanvasComposer = Notification.Name("elisFocusCanvasComposer")
}

/// CanvasReplay re-plays the transcript from turn `from`; the clock is `PaneCanvasModel.replayClock`, observed apart so
/// only the views that show time update with it.
struct CanvasReplay: Equatable {
    var from: Int
    /// 1, 3 or 10 times real time.
    var speed: Int
}

/// A block on the header shelf; `title` outlives the block leaving the model during a replay.
struct CanvasPin: Equatable, Identifiable {
    var id: String
    var title: String
}

/// One MCP call flying from its block to its server's planet and back, started when the call settles in view.
struct CanvasFlight: Equatable {
    var server: String
    var blockID: String
    var start: Date
    var duration: Double
    var failed: Bool

    init(server: String, blockID: String, durationMs: Int, failed: Bool, start: Date) {
        self.server = server
        self.blockID = blockID
        self.start = start
        duration = min(1.8, max(0.25, Double(durationMs) / 1000))
        self.failed = failed
    }
}

/// What the canvas offers for an open prompt: buttons only for a dialog matched on a coloured grid.
enum CanvasPrompt: Equatable {
    case none
    /// The call (when known) and the dialog (when on screen), answered in the terminal.
    case readOnly(ControlTranscriptPending?, PromptDialog?)
    case card(PromptMatch)
}

/// PaneCanvasModel is one session's canvas state: the feed, the model built from it and its layout.
@MainActor @Observable final class PaneCanvasModel {
    let sessionID: UUID
    /// The pane identity the feed reads; a canvas that moves to another pane gets a new model.
    let paneIdentity: UUID?
    let feed: CanvasFeed
    /// Whether the row's panes run on another host, so a file card's click is forwarded there.
    let remoteHost: Bool
    /// Whether the row's panes run on another Mac or a server, so screen reads and answers are slower.
    let remote: Bool
    private(set) var model = CanvasModel()
    private(set) var layout = CanvasLayout(model: CanvasModel(), level: .detail, width: 0, expanded: [], lanes: [])
    var expanded: Set<String> = []
    private(set) var lanes: [String] = []
    private(set) var pins: [CanvasPin] = []
    private(set) var replay: CanvasReplay?
    /// What the canvas shows had started by this time while a replay runs.
    private(set) var replayClock: Date?
    private(set) var flights: [CanvasFlight] = []
    /// True while a host shows this canvas in a visible window; every ticker pauses without it.
    private(set) var onScreen = false
    /// Bumped by every rebuild and expansion; the scroller re-reads its mounted blocks on a change.
    private(set) var revision = 0
    @ObservationIgnored private(set) var level = CanvasLevel.detail
    /// The metrics of the last rebuild, scaled by the page zoom.
    @ObservationIgnored private(set) var metrics = CanvasMetrics()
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
    /// The scroller's width in layout points, rounded down to 20 so a live resize relayouts in steps.
    @ObservationIgnored private var viewportWidth = 0.0
    @ObservationIgnored var previews = CanvasPreviewCache()
    @ObservationIgnored private var hosts = 0
    @ObservationIgnored weak var keySink: NSView?
    @ObservationIgnored weak var store: AppStore?
    /// The layout y a level change keeps in place (a pinch's pointer, a clicked overview row); nil keeps the viewport centre.
    @ObservationIgnored private var levelAnchorY: Double?
    /// The turn a level change keeps at its viewport offset; the scroller applies it once.
    @ObservationIgnored private var levelAnchor: (turn: Int, offset: Double)?
    /// A pinned block the scroller shows once the rebuild a reveal asked for is laid out.
    @ObservationIgnored private var pendingScroll: String?
    /// Blocks that arrived at a lane's tail in the last rebuild; the scroller fades each in once.
    @ObservationIgnored var arrived: Set<String> = []
    @ObservationIgnored private var tails: [CanvasLane: Int] = [:]
    @ObservationIgnored private var runningCalls: Set<String> = []
    @ObservationIgnored private var replayTimes: [String: (start: Date?, done: Date?)] = [:]
    @ObservationIgnored private var replayMarks: [Date] = []
    @ObservationIgnored private var replayTick: Date?
    /// Set when focus was asked before the key sink reached a window; the sink takes it on arrival.
    @ObservationIgnored var focusPending = false
    @ObservationIgnored var screen: (any CanvasScreenSource)?
    @ObservationIgnored weak var typing: (any SessionTyping)?
    @ObservationIgnored var composerMayFocus: (AppStore) -> Bool = { _ in true }
    @ObservationIgnored private var ledger = PromptLedger()
    @ObservationIgnored private var localPrompts = CanvasLocalPrompts()
    @ObservationIgnored private var localExpiry: Task<Void, Never>?
    @ObservationIgnored private var lastGrid: ScreenGrid?
    @ObservationIgnored private var lastDialog = false
    @ObservationIgnored private var switches = 0
    @ObservationIgnored private var screenLoop: Task<Void, Never>?
    @ObservationIgnored private var screenPolled = Date.distantPast
    @ObservationIgnored private var answerTask: Task<Void, Never>?
    /// The call `promptReason` is about.
    @ObservationIgnored private var reasonCall: String?
    private(set) var prompt = CanvasPrompt.none
    /// The agent's own limit banner and status rows, from the last screen read.
    private(set) var limit: String?
    private(set) var statusLine: String?
    /// Why the last answer stopped; it gives way to another call's card or the next send.
    private(set) var promptReason: String?
    /// Why the last composer send was refused, under the composer until the next send.
    private(set) var composerNote: String?
    private(set) var answering = false
    private(set) var sending = false

    init(sessionID: UUID, paneIdentity: UUID?, remote: Bool, remoteHost: Bool = false, perform: @escaping CanvasFeed.Perform) {
        self.sessionID = sessionID
        self.paneIdentity = paneIdentity
        self.remoteHost = remoteHost
        self.remote = remote
        feed = CanvasFeed(session: sessionID, paneID: paneIdentity, remote: remote, perform: perform)
    }

    /// appeared and disappeared count the hosts on screen; the feed polls while there is one.
    func appeared() {
        hosts += 1
        if hosts == 1 {
            // what arrived while off screen is history: the catch-up reads as a first load, with no fades or flights
            (tails, runningCalls) = ([:], [])
            feed.start()
            startScreen()
        }
        onScreen = true
    }

    func disappeared() {
        hosts = max(0, hosts - 1)
        if hosts == 0 {
            feed.stop()
            cancelAnswer()
            screenLoop?.cancel()
            screenLoop = nil
        }
        onScreen = hosts > 0
    }

    /// rebuild folds the feed into the model; `animates` false shows what changed without arrival motion.
    func rebuild(level: CanvasLevel, animates: Bool = true) {
        let state = feed.state
        if level != self.level { anchorLevelChange() }
        metrics = CanvasMetrics(scale: HtmlOverlayRegistry.shared.zoom)
        feedChanged()
        if let clock = replayClock {
            model = CanvasBuilder.build(items: cut(state.items, at: clock), pending: [], meta: state.meta,
                                        agentItems: feed.agentItems.mapValues { cut($0, at: clock) })
        } else {
            model = CanvasBuilder.build(items: state.items, pending: state.pending, meta: state.meta, agentItems: feed.agentItems,
                                        screenPrompt: prompt != .none)
            localPrompts.update(held: state.held, items: state.items, queued: state.meta?.queued, now: Date())
            localPrompts.append(to: &model)
            scheduleLocalExpiry()
        }
        followLanes()
        self.level = level
        toggled = nil
        index(state.items)
        invalidatePreviews()
        noteArrivals(animates: animates)
        relayout()
    }

    private func relayout() {
        var layout = CanvasLayout(model: model, level: level, width: viewportWidth, expanded: expanded, lanes: lanes, metrics: metrics)
        if level != .overview {
            for block in model.blocks {
                let width = block.lane == .lead ? layout.leadWidth : metrics.agentWidth
                if let height = measured[measureKey(block.id, width: width)] { layout.setMeasuredHeight(height, of: block.id) }
            }
        }
        self.layout = layout
        revision += 1
    }

    /// setViewportWidth lays the canvas out again for a new scroller width; true when it did.
    func setViewportWidth(_ width: Double) -> Bool {
        let quantized = max(0, (width / 20).rounded(.down) * 20)
        guard quantized != viewportWidth else { return false }
        viewportWidth = quantized
        guard level != .overview else { return false }
        relayout()
        return true
    }

    /// setLevel asks the store for `level`, keeping the turn at layout y `anchor`, else the one at the viewport centre, in place.
    func setLevel(_ level: CanvasLevel, anchor: Double?) {
        guard level != self.level else { return }
        levelAnchorY = anchor
        store?.setCanvasLevel(level, forSession: sessionID)
    }

    /// openTurn shows an overview row's turn at detail level where the row was.
    func openTurn(_ id: Int) {
        setLevel(.detail, anchor: layout.y(ofTurn: id))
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
        // a long turn's strip can sit far above the viewport; its row must still land on screen
        let offset = min(max(0, top - Double(viewport.minY)), max(0, Double(viewport.height) - metrics.overviewRow))
        levelAnchor = (turn, offset)
    }

    /// expandLane opens an agent's rail as a lane and pages its transcript; a host too old to name an agent keeps its notice.
    func expandLane(_ agentID: String) {
        guard feed.state.detailed, !lanes.contains(agentID) else { return }
        lanes.append(agentID)
        rebuild(level: level)
        Task { await feed.loadAgent(agentID) }
    }

    /// The feed re-reads the open lanes of running agents; a lane whose agent stopped reads its last page once.
    private func followLanes() {
        let running = Set(lanes.filter { id in model.rails.contains { $0.id == id && $0.state == "running" } })
        for stopped in feed.lanes.subtracting(running) { Task { await feed.loadAgent(stopped) } }
        feed.lanes = running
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
        pins.append(CanvasPin(id: blockID, title: line ?? block.chips.first.map { CanvasPile.label([$0]) } ?? "\(block.kind)"))
    }

    /// shows says a pinned block is in the model now; during a replay one that has not happened yet is not.
    func shows(_ blockID: String) -> Bool { blockIndex[blockID] != nil }

    /// reveal scrolls to a pinned block, first opening its lane, or the detail level from the overview, where it is laid out.
    func reveal(_ blockID: String) {
        guard let index = blockIndex[blockID] else { return }
        let block = model.blocks[index]
        var rebuilt = false
        if case .agent(let agent) = block.lane, !lanes.contains(agent) {
            expandLane(agent)
            rebuilt = true
        }
        if level == .overview {
            pendingScroll = blockID
            setLevel(.detail, anchor: layout.y(ofTurn: block.turn))
        } else if rebuilt {
            pendingScroll = blockID
        } else {
            scroll(toBlock: blockID)
        }
    }

    func takePendingScroll() -> String? {
        defer { pendingScroll = nil }
        return pendingScroll
    }

    // MARK: - Replay

    func startReplay(turn: Int, speed: Int) {
        guard let start = model.turns.first(where: { $0.id == turn })?.start else { return }
        (replay, replayMarks) = (nil, [])
        for item in feed.state.items + feed.agentItems.values.joined() {
            let times = times(of: item)
            replayMarks += [times.start, times.done].compactMap { $0 }
        }
        replayMarks.sort()
        replayTick = Date()
        replay = CanvasReplay(from: turn, speed: speed)
        replayClock = start
        rebuild(level: level)
    }

    func setReplaySpeed(_ speed: Int) { replay?.speed = speed }

    func stopReplay() {
        guard replay != nil else { return }
        (replay, replayClock, replayMarks) = (nil, nil, [])
        rebuild(level: level, animates: false)
    }

    /// tick moves the replay clock to `now`, or under Reduce Motion one turn a second, the first a second after the
    /// start; it rebuilds only when the clock crosses an item's start or end.
    func tick(_ now: Date, reduceMotion: Bool) {
        guard let replay, let clock = replayClock else { return }
        let last = replayTick ?? now
        let next: Date
        if reduceMotion {
            guard now.timeIntervalSince(last) >= 1 else { return }
            next = model.turns.first { ($0.start ?? .distantPast) > clock }?.start ?? .distantFuture
        } else {
            next = clock + now.timeIntervalSince(last) * Double(replay.speed)
        }
        replayTick = now
        guard let end = replayMarks.last, next < end else { return stopReplay() }
        let crossed = marks(upTo: next) != marks(upTo: clock)
        replayClock = next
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

    /// times parses an item's start and end once; an item first seen during a replay, as an agent lane loaded then,
    /// adds its marks.
    private func times(of item: ControlTranscriptItem) -> (start: Date?, done: Date?) {
        if let known = replayTimes[item.uuid] { return known }
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let times = (start: item.time.flatMap { try? format.parse($0) }, done: item.doneTime.flatMap { try? format.parse($0) })
        replayTimes[item.uuid] = times
        if replay != nil {
            for mark in [times.start, times.done].compactMap({ $0 }) { replayMarks.insert(mark, at: marks(upTo: mark)) }
        }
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
                    flights.append(CanvasFlight(server: server, blockID: block.id, durationMs: chip.durationMs ?? 0, failed: chip.failed, start: now))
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
            let flying = self.flights.filter { now.timeIntervalSince($0.start) < 2 * $0.duration }
            if flying != self.flights { self.flights = flying }
        }
    }

    func dismissLocalPrompt(_ blockID: String) {
        localPrompts.dismiss(block: blockID)
        rebuild(level: level, animates: false)
    }

    /// A paste that never sent changes nothing in the feed, so the timeout rebuilds on its own.
    private func scheduleLocalExpiry() {
        localExpiry?.cancel()
        guard let expiry = localPrompts.expiry else { return }
        localExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            rebuild(level: level)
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

    /// Where a flight from `blockID` leaves, in the scroller's visible coordinates; see `CanvasFlightPath`.
    func flightStart(_ blockID: String, planetY: Double) -> CGPoint {
        guard let viewport = document?.viewport else { return CGPoint(x: 0, y: planetY) }
        let visible = CanvasRect(x: viewport.minX, y: viewport.minY, width: viewport.width, height: viewport.height)
        let start = CanvasFlightPath.start(block: layout.frame(of: .block(blockID)), viewport: visible, planetY: planetY)
        return CGPoint(x: start.x, y: start.y)
    }

    func setMeasuredHeight(_ height: Double, of blockID: String, width: Double) {
        measured[measureKey(blockID, width: width)] = height
        layout.setMeasuredHeight(height, of: blockID)
    }

    /// A height holds for one lane width at one text scale.
    private func measureKey(_ id: String, width: Double) -> String { "\(Int(width))|\(metrics.scale)|\(id)" }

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

// MARK: - Screen, prompts and typing

extension PaneCanvasModel {
    /// Why the canvas pane takes no input from this Mac; the composer and every prompt button are off with it.
    var inputRefusal: String? {
        guard let store, let session = store.session(withID: sessionID), let pane = role(in: session) else { return nil }
        return typing?.inputRefusal(for: sessionID, pane: pane, store: store)
    }

    /// The `Closed on the computer` line for a call whose dialog left the screen unanswered.
    func mark(_ callID: String) -> String? { ledger.mark(callID, blocked: blocked) }

    /// Pastes `text` into Claude's empty input box, or types a one-line `/` command, and sends it through `PromptGate`;
    /// false keeps it in the field.
    func send(prompt text: String) async -> Bool {
        (composerNote, promptReason) = (nil, nil)
        guard !answering, !sending, let identity = paneIdentity else { return false }
        // a refused send counts only as the typing its key already was; a send the gate runs is a submit
        if prompt != .none { return refuse("answer the prompt first") }
        if let refusal = inputRefusal { return refuse(refusal) }
        if blocked { return refuse("Claude is not running in this pane") }
        sending = true
        defer { sending = false }
        // pending lags the screen, and a message's first digit would pick a dialog's row
        guard let grid = await gateRead(identity, coloured: false) else { return refuse("Claude's screen could not be read") }
        apply(grid)
        guard ClaudeScreen.read(grid).bottomStack, PromptDialog.read(grid) == nil else { return refuse("answer the prompt first") }
        let read: @Sendable () async -> ScreenGrid? = { [weak self] in await self?.gateRead(identity, coloured: false) }
        let write: @Sendable (PromptWrite) async -> Bool = { [weak self] in await self?.gateWrite($0, identity) ?? false }
        // shown before the gate runs, so an item that lands during the run still confirms it
        let local = localPrompts.append(text, now: Date())
        rebuild(level: level)
        let command = text.hasPrefix("/") && !text.contains(where: \.isNewline)
        let gate = PromptGate(timeout: remote ? .seconds(5) : .seconds(2))
        noteInput(.submit)
        let result = await gate.run(command ? PromptKeys.command(text) : PromptKeys.message(text), read: read, write: write,
                                    pasteSafe: { _ in true })
        // only a panel on screen moves to the terminal: `/model opus` sets the model without one, and Enter's
        // empty-draft frame can come before the panel is drawn
        let panel = result.ok && command && CanvasSlashMenu.opensPanel(text, in: feed.state.commands ?? [])
            ? await gate.wait(until: { ClaudeScreen.read($0).dialog }, read: read) : false
        apply(await gateRead(identity, coloured: false))
        if panel {
            // a panel may write no transcript item, and it is answered in the terminal
            localPrompts.remove(local)
            rebuild(level: level)
            showTerminal()
        }
        if result.ok { return true }
        // the paste landed, so the field must not offer the text a second time
        guard result.step == 2 else {
            localPrompts.remove(local)
            rebuild(level: level)
            return refuse(result.reason)
        }
        composerNote = "the message is in Claude's input box but was not sent"
        return true
    }

    /// Shows the session's terminal again, as `session.view terminal` does; false when it cannot.
    @discardableResult
    func showTerminal() -> Bool {
        guard let store, let session = store.session(withID: sessionID),
              case .success = store.applyView(.terminal, level: nil, pane: nil, forSession: sessionID) else { return false }
        CanvasRegistry.shared.viewChanged(session)
        return true
    }

    private func refuse(_ note: String) -> Bool {
        composerNote = note
        return false
    }

    /// Answers the card for `callID` on a run the model owns, so the canvas leaving the screen cancels it.
    func startAnswer(_ answer: PromptAnswer, for callID: String) {
        answerTask = Task { [weak self] in _ = await self?.answer(answer, for: callID) }
    }

    func cancelAnswer() {
        answerTask?.cancel()
        answerTask = nil
    }

    /// Sends nothing unless `callID` is the shown card; `PromptGate` re-reads the screen before every write.
    func answer(_ answer: PromptAnswer, for callID: String) async -> PromptGateResult {
        guard case .card(let match) = prompt, match.call.id == callID, !answering, !sending, let identity = paneIdentity else {
            return PromptGateResult(outcome: .mismatch, step: 0, total: 0, reason: "The prompt is no longer open")
        }
        if let refusal = inputRefusal {
            (promptReason, reasonCall) = (refusal, callID)
            return PromptGateResult(outcome: .mismatch, step: 0, total: 0, reason: refusal)
        }
        let steps: [PromptStep]
        do {
            steps = try PromptKeys.steps(match, answer: answer)
        } catch {
            stop(match.call.id, reason: error.reason)
            return PromptGateResult(outcome: .mismatch, step: 0, total: 0, reason: error.reason)
        }
        (answering, promptReason) = (true, nil)
        let read: @Sendable () async -> ScreenGrid? = { [weak self] in await self?.gateRead(identity, coloured: true) }
        let write: @Sendable (PromptWrite) async -> Bool = { [weak self] in await self?.gateWrite($0, identity) ?? false }
        let gate = PromptGate(timeout: remote ? .seconds(5) : .seconds(2))
        noteInput(.submit)
        let result = await gate.run(steps, read: read, write: write, pasteSafe: { !$0.contains { $0.isNewline } })
        answering = false
        switch result.outcome {
        case .done: ledger.answered(match.call.id)
        case .cancelled: break
        case .mismatch, .timeout, .writeFailed: stop(match.call.id, reason: result.reason)
        }
        if !Task.isCancelled { apply(await gateRead(identity, coloured: false)) }
        refreshPrompt()
        return result
    }

    /// noteInput counts a composer key, a send or an answer as a keystroke in the canvas pane's terminal.
    func noteInput(_ keystroke: StatusKeystroke) {
        guard let store, let session = store.session(withID: sessionID), let pane = role(in: session) else { return }
        elisApp.paneInput(keystroke, pane: pane, store: store, sessionID: sessionID)
    }

    private func stop(_ callID: String, reason: String) {
        (promptReason, reasonCall) = (reason, callID)
        ledger.stopped(callID)
        refreshPrompt()
    }

    /// The pane `identity` addresses while the canvas still shows on it; nil after a swap moved it or it closed.
    private func role(in session: Session, identity: UUID? = nil) -> StatusPane? {
        guard let identity = identity ?? paneIdentity, session.canvas?.pane == identity else { return nil }
        if identity == session.paneIdentity { return .left }
        return identity == session.splitPaneIdentity ? .right : nil
    }

    /// `coloured` answers nil for a text grid, so a button acts only where the dialog's styles were read.
    private func gateRead(_ identity: UUID, coloured: Bool) async -> ScreenGrid? {
        guard let session = store?.session(withID: sessionID), let pane = role(in: session, identity: identity),
              let grid = await screen?.grid(session: session, pane: pane) else { return nil }
        return !coloured || grid.colours ? grid : nil
    }

    private func gateWrite(_ write: PromptWrite, _ identity: UUID) async -> Bool {
        guard onScreen, let store, let session = store.session(withID: sessionID), let pane = role(in: session, identity: identity)
        else { return false }
        return await typing?.write(write, into: sessionID, pane: pane, store: store) ?? false
    }

    /// The agent is gone from the pane, or the pane is: every `Closed on the computer` mark clears.
    private var blocked: Bool { store?.session(withID: sessionID)?.canvasAvailable != true }

    func startScreen() {
        guard screenLoop == nil else { return }
        screenLoop = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.pollScreen() else { return }
                try? await Task.sleep(for: wait)
            }
        }
    }

    /// One read while a call is pending or the last grid held a dialog, else every 5 s (15 s remote) so the status
    /// rows and the limit banner stay current; the gate reads for itself while it runs.
    func pollScreen(now: Date = Date()) async -> Duration {
        let wait: Duration = remote ? .seconds(2) : .milliseconds(700)
        let stale = now.timeIntervalSince(screenPolled) >= (remote ? 15 : 5)
        guard replay == nil, !answering, !sending, !feed.state.pending.isEmpty || lastDialog || stale,
              let screen, let session = store?.session(withID: sessionID), let pane = role(in: session) else { return wait }
        screenPolled = now
        let grid = await screen.grid(session: session, pane: pane)
        if !Task.isCancelled, !answering, !sending { apply(grid) }
        return wait
    }

    func apply(_ grid: ScreenGrid?) {
        lastGrid = grid
        var limit: String?, status: String?
        if let grid {
            ledger.read(grid, pending: feed.state.pending, blocked: blocked)
            let screen = ClaudeScreen.read(grid)
            lastDialog = PromptDialog.read(grid) != nil
            let rows = screen.statusRows.map { grid.text($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            (limit, status) = (screen.limit, rows.isEmpty ? nil : rows.joined(separator: " · "))
        } else {
            lastDialog = false
        }
        if self.limit != limit { self.limit = limit }
        if statusLine != status { statusLine = status }
        refreshPrompt()
    }

    /// Folds a feed change into the ledger; `rebuild` calls it before building the model.
    private func feedChanged() {
        let switched = feed.switches != switches
        switches = feed.switches
        if switched {
            (lastGrid, lastDialog, limit, statusLine) = (nil, false, nil, nil)
            // a pin's block is gone with the old transcript, and the block was its only remove control
            (lanes, pins, expanded, measured) = ([], [], [], [:])
        }
        ledger.feed(pending: feed.state.pending, switched: switched, blocked: blocked)
        refreshPrompt(rebuilds: false)
    }

    /// `promptCardBuilder`, read-only for other dialogs, closed marks and an unread Ask/Plan; frozen while answering.
    private func refreshPrompt(rebuilds: Bool = true) {
        guard !answering else { return }
        var next = CanvasPrompt.none
        if replay == nil {
            let open = feed.state.pending.filter { !ledger.spent($0.id) }
            let dialog = lastGrid.flatMap(PromptDialog.read)
            if let grid = lastGrid, grid.colours, let match = PromptMatch.match(dialog, pending: open), !ledger.suppressed(match.call.id) {
                ledger.shown(match.call.id)
                next = .card(match)
            } else if let dialog {
                next = .readOnly(open.first { PromptMatch.anchored(dialog, $0) }, dialog)
            } else if let call = open.first(where: { mark($0.id) != nil }) {
                next = .readOnly(call, nil)
            } else if lastGrid == nil, let call = open.first(where: { $0.name == "AskUserQuestion" || $0.name == "ExitPlanMode" }) {
                next = .readOnly(call, nil)
            }
        }
        guard next != prompt else { return }
        // a stop reason outlives its prompt and gives way to the next call's card or the next send
        if case .card(let match) = next, match.call.id != reasonCall { promptReason = nil }
        let waiting = (next != .none) != (prompt != .none)
        prompt = next
        if rebuilds, waiting { rebuild(level: level) }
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
    /// The composer's unsent text by session; it outlives the model, which a toggle or an agent exit releases.
    var drafts: [UUID: String] = [:]

    func existing(_ session: UUID) -> PaneCanvasModel? { models[session] }

    /// model returns the session's model, replacing one for another pane; never call it from a view body.
    func model(for session: Session) -> PaneCanvasModel {
        let pane = session.canvas?.pane
        if let model = models[session.id], model.paneIdentity == pane { return model }
        models[session.id]?.feed.stop()
        models[session.id]?.cancelAnswer()
        let model = PaneCanvasModel(sessionID: session.id, paneIdentity: pane,
                                    remote: session.remoteHost != nil || session.remoteSessionID != nil,
                                    remoteHost: session.remoteHost != nil,
                                    perform: { [unowned self] in await perform($0) })
        (model.screen, model.typing, model.composerMayFocus) = (screen, typing, composerMayFocus)
        models[session.id] = model
        return model
    }

    /// The app's screen reads and typing, set once by the control server; nil leaves the canvas read-only.
    var screen: (any CanvasScreenSource)?
    weak var typing: (any SessionTyping)?
    var composerMayFocus: (AppStore) -> Bool = { _ in true }
    /// `AppActions.canvasViewChanged`, so a canvas control that changes the view moves the keyboard as the menu does.
    var viewChanged: (Session) -> Void = { _ in }

    func release(session: UUID) {
        guard let model = models.removeValue(forKey: session) else { return }
        model.feed.stop()
        model.cancelAnswer()
    }

    /// keysFocused says the key window's first responder is inside the selected `session`'s canvas.
    func keysFocused(_ session: Session) -> Bool {
        guard session.canvasOwnsKeys, let model = models[session.id], model.store?.selectedSessionID == session.id,
              let sink = model.keySink, let window = sink.window, window.isKeyWindow,
              var view = window.firstResponder as? NSView, !(view is GhosttySurfaceView) else { return false }
        // a prompt field's editor is the window's shared field editor; the field is what sits in the canvas
        if let editor = view as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView { view = field }
        // SwiftUI hosts the canvas's fields beside the sink, not under it; the sink fills the canvas, so its frame bounds them
        return sink.convert(sink.bounds, to: nil).contains(view.convert(view.bounds, to: nil))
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
        // the composer took the notification; the sink holds the keyboard only when it could not
        if (window.firstResponder as? AssistantComposerTextView)?.driver.focusObject === session { return true }
        if window.firstResponder !== sink { window.makeFirstResponder(sink) }
        return true
    }
}
