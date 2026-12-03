import AppKit
import ElisCore
import Observation

extension Notification.Name {
    /// Posted with the session as its object when the canvas should take the keyboard.
    static let elisFocusCanvasComposer = Notification.Name("elisFocusCanvasComposer")
}

/// What the canvas offers for an open prompt: buttons only for a dialog matched on a coloured grid.
enum CanvasPrompt: Equatable {
    case none
    /// The call (when known) and the dialog (when on screen), answered in the terminal.
    case readOnly(ControlTranscriptPending?, PromptDialog?)
    case card(PromptMatch)
}

/// PaneCanvasModel is one session's canvas state: the feed, the chat rows built from it and their layout.
@MainActor @Observable final class PaneCanvasModel {
    let sessionID: UUID
    /// The pane identity the feed reads; a canvas that moves to another pane gets a new model.
    let paneIdentity: UUID?
    let feed: CanvasFeed
    /// Whether the row's panes run on another host, so a file card's click is forwarded there.
    let remoteHost: Bool
    /// Whether the row's panes run on another Mac or a server, so screen reads and answers are slower.
    let remote: Bool
    private(set) var rows: [CanvasChatRow] = []
    private(set) var layout = CanvasChatLayout(rows: [], width: 0, expanded: [], scale: 1)
    /// Row ids, and the uuids of calls opened inside a run.
    var expanded: Set<String> = []
    /// True while a host shows this canvas in a visible window; every ticker pauses without it.
    private(set) var onScreen = false
    /// Bumped by every rebuild and expansion; the scroller re-reads its mounted rows on a change.
    private(set) var revision = 0
    /// The text scale of the last rebuild, the page zoom.
    @ObservationIgnored private var scale = 1.0
    @ObservationIgnored private var rowIndex: [String: Int] = [:]
    /// Rows with paths seen by the last rebuild, and those with a call running, so a new or settled row refreshes its previews.
    @ObservationIgnored private var knownRows: Set<String> = []
    @ObservationIgnored private var runningRows: Set<String> = []
    /// The row the last toggle changed; the scroller keeps it in place instead of following the bottom.
    @ObservationIgnored private(set) var toggled: String?
    @ObservationIgnored var markdown = CanvasMarkdownCache()
    /// Measured row heights by width, scale and row id; a rebuild re-applies them over the estimates.
    @ObservationIgnored private var measured: [String: Double] = [:]
    /// The scroller's width in layout points, rounded down to 20 so a live resize relayouts in steps.
    @ObservationIgnored private var viewportWidth = 0.0
    @ObservationIgnored var previews = CanvasPreviewCache()
    @ObservationIgnored private var hosts = 0
    @ObservationIgnored weak var keySink: NSView?
    @ObservationIgnored weak var store: AppStore?
    /// Rows that arrived at the tail in the last rebuild; the scroller fades each in once.
    @ObservationIgnored var arrived: Set<String> = []
    @ObservationIgnored private var tail: Int?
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
    /// The feed's transcript switches the last rebuild had seen; the scroller lands a new transcript at the bottom.
    @ObservationIgnored private(set) var switches = 0
    @ObservationIgnored private var screenLoop: Task<Void, Never>?
    @ObservationIgnored private var screenPolled = Date.distantPast
    /// The transcript moved since the last screen read, so the agent may have started or stopped working.
    @ObservationIgnored private var screenDirty = false
    @ObservationIgnored private var chatMemo = CanvasChatMemo()
    @ObservationIgnored private var answerTask: Task<Void, Never>?
    /// The call `promptReason` is about.
    @ObservationIgnored private var reasonCall: String?
    private(set) var prompt = CanvasPrompt.none
    /// The agent's own limit banner and status rows, from the last screen read.
    private(set) var limit: String?
    private(set) var statusLine: String?
    /// The agent's spinner line while it works, `Working…` when its screen shows none; nil while idle.
    private(set) var working: String?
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
            // what arrived while off screen is history: the catch-up reads as a first load, with no fades
            tail = nil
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

    /// rebuild folds the feed into the rows; `animates` false shows what changed without arrival motion.
    func rebuild(animates: Bool = true) {
        let state = feed.state
        scale = HtmlOverlayRegistry.shared.zoom
        feedChanged()
        localPrompts.update(held: state.held, items: state.items, queued: state.meta?.queued, now: Date())
        rows = CanvasChat.rows(state.items, pending: Set(state.pending.map(\.id)), memo: &chatMemo) + localPrompts.rows
        scheduleLocalExpiry()
        toggled = nil
        rowIndex = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        invalidatePreviews()
        noteArrivals(animates: animates)
        relayout()
    }

    private func relayout() {
        // a run that backfill renamed is open under a member's key, which the layout does not know
        var layout = CanvasChatLayout(rows: rows, width: viewportWidth, expanded: Set(rows.filter(isExpanded).map(\.id)), scale: scale)
        for row in rows {
            if let height = measured[measureKey(row.id)] { layout.setMeasuredHeight(height, of: row.id) }
        }
        self.layout = layout
        revision += 1
    }

    /// setViewportWidth lays the canvas out again for a new scroller width; true when it did.
    func setViewportWidth(_ width: Double) -> Bool {
        let quantized = max(0, (width / 20).rounded(.down) * 20)
        guard quantized != viewportWidth else { return false }
        viewportWidth = quantized
        relayout()
        return true
    }

    func row(_ id: String) -> CanvasChatRow? { rowIndex[id].map { rows[$0] } }

    /// A row arrived when it ends past the previous tail; one present at the first load or paged in backward did not.
    private func noteArrivals(animates: Bool) {
        var arrived: Set<String> = [], newest = tail ?? .min
        for row in rows {
            guard let at = row.item?.at ?? row.group.last?.at, row.local == nil else { continue }
            if let tail, at > tail { arrived.insert(row.id) }
            newest = max(newest, at)
        }
        (tail, self.arrived) = (newest, animates ? arrived : [])
    }

    func dismissLocalPrompt(_ rowID: String) {
        localPrompts.dismiss(row: rowID)
        rebuild(animates: false)
    }

    /// A paste that never sent changes nothing in the feed, so the timeout rebuilds on its own.
    private func scheduleLocalExpiry() {
        localExpiry?.cancel()
        guard let expiry = localPrompts.expiry else { return }
        localExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            rebuild()
        }
    }

    /// A run stays open under any member's `group-` key, so a backfilled first call does not close it.
    func isExpanded(_ row: CanvasChatRow) -> Bool {
        expanded.contains(row.id) || row.group.contains { expanded.contains("group-" + $0.uuid) }
    }

    func toggleExpanded(_ row: CanvasChatRow) {
        if isExpanded(row) {
            expanded.subtract([row.id] + row.group.map { "group-" + $0.uuid })
        } else {
            expanded.insert(row.id)
        }
        toggled = row.id
        revision += 1
    }

    /// Opens or closes one call inside the expanded run `rowID`.
    func toggleCall(_ uuid: String, in rowID: String) {
        if expanded.remove(uuid) == nil { expanded.insert(uuid) }
        toggled = rowID
        revision += 1
    }

    func setMeasuredHeight(_ height: Double, of rowID: String) {
        measured[measureKey(rowID)] = height
        layout.setMeasuredHeight(height, of: rowID)
    }

    /// A height holds for one width at one text scale.
    private func measureKey(_ id: String) -> String { "\(Int(viewportWidth))|\(scale)|\(id)" }

    /// A path a new row names, or a row whose calls just settled, may name a file written since it was read.
    private func invalidatePreviews() {
        var known: Set<String> = [], running: Set<String> = []
        for row in rows where !row.paths.isEmpty {
            known.insert(row.id)
            let runs = row.item?.running == true || row.group.contains { $0.running == true }
            if runs { running.insert(row.id) }
            if !knownRows.contains(row.id) || (runningRows.contains(row.id) && !runs) {
                for path in row.paths { previews.remove(path) }
            }
        }
        (knownRows, runningRows) = (known, running)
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
        rebuild()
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
            rebuild()
            showTerminal()
        }
        if result.ok { return true }
        // the paste landed, so the field must not offer the text a second time
        guard result.step == 2 else {
            localPrompts.remove(local)
            rebuild()
            return refuse(result.reason)
        }
        composerNote = "the message is in Claude's input box but was not sent"
        return true
    }

    /// Shows the session's terminal again, as `session.view terminal` does; false when it cannot.
    @discardableResult
    func showTerminal() -> Bool {
        guard let store, let session = store.session(withID: sessionID),
              case .success = store.applyView(.terminal, pane: nil, forSession: sessionID) else { return false }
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
    var blocked: Bool { store?.session(withID: sessionID)?.canvasAvailable != true }

    func startScreen() {
        guard screenLoop == nil else { return }
        screenLoop = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.pollScreen() else { return }
                try? await Task.sleep(for: wait)
            }
        }
    }

    /// One read while a call is pending, the agent works, the transcript moved or the last grid held a dialog, else every
    /// 5 s (15 s remote) so the status rows and the limit banner stay current; the gate reads for itself while it runs.
    func pollScreen(now: Date = Date()) async -> Duration {
        let wait: Duration = remote ? .seconds(2) : .milliseconds(700)
        let stale = now.timeIntervalSince(screenPolled) >= (remote ? 15 : 5)
        guard !answering, !sending, !feed.state.pending.isEmpty || lastDialog || working != nil || screenDirty || stale,
              let screen, let session = store?.session(withID: sessionID), let pane = role(in: session) else { return wait }
        (screenPolled, screenDirty) = (now, false)
        let grid = await screen.grid(session: session, pane: pane)
        if !Task.isCancelled, !answering, !sending { apply(grid) }
        return wait
    }

    func apply(_ grid: ScreenGrid?) {
        lastGrid = grid
        var limit: String?, status: String?, working: String?
        if let grid {
            ledger.read(grid, pending: feed.state.pending, blocked: blocked)
            let screen = ClaudeScreen.read(grid)
            lastDialog = PromptDialog.read(grid) != nil
            let rows = screen.statusRows.map { grid.text($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            (limit, status) = (screen.limit, rows.isEmpty ? nil : rows.joined(separator: " · "))
            if screen.busy || screen.working != nil { working = screen.working ?? "Working…" }
        } else {
            lastDialog = false
        }
        if self.limit != limit { self.limit = limit }
        if statusLine != status { statusLine = status }
        if self.working != working { self.working = working }
        refreshPrompt()
    }

    /// Folds a feed change into the ledger; `rebuild` calls it before building the model.
    private func feedChanged() {
        let switched = feed.switches != switches
        switches = feed.switches
        screenDirty = true
        if switched {
            (lastGrid, lastDialog, limit, statusLine, working) = (nil, false, nil, nil, nil)
            (expanded, measured) = ([], [:])
        }
        ledger.feed(pending: feed.state.pending, switched: switched, blocked: blocked)
        refreshPrompt(rebuilds: false)
    }

    /// `promptCardBuilder`, read-only for other dialogs, closed marks and an unread Ask/Plan; frozen while answering.
    private func refreshPrompt(rebuilds: Bool = true) {
        guard !answering else { return }
        var next = CanvasPrompt.none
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
        guard next != prompt else { return }
        // a stop reason outlives its prompt and gives way to the next call's card or the next send
        if case .card(let match) = next, match.call.id != reasonCall { promptReason = nil }
        let waiting = (next != .none) != (prompt != .none)
        prompt = next
        if rebuilds, waiting { rebuild() }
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
