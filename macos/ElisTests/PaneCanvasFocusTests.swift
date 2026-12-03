import AppKit
import SwiftUI
import XCTest
@testable import Elis
import ElisCore

/// A real window deck over one Claude session whose canvas reads a scripted transcript.
@MainActor
final class CanvasWindowFixture {
    let library: WindowLibrary
    let store: AppStore
    let actions: AppActions
    let server: ControlServer
    let windowID: UUID
    let window: SessionAskTestWindow
    let session: Session
    var items: [ControlTranscriptItem]
    var pending: [ControlTranscriptPending] = []
    var meta = ControlTranscriptMeta()
    var commands: [ControlTranscriptCommand]?
    private(set) var host: NSView?
    private(set) var surfaces: [GhosttySurfaceView] = []
    private let directory: URL
    private let previousPerform: CanvasFeed.Perform

    init(items: [ControlTranscriptItem]? = nil) throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("canvas-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: directory)
        store = try XCTUnwrap(library.activeStore)
        session = try XCTUnwrap(store.activeSession)
        windowID = try XCTUnwrap(library.activeWindowID)
        actions = AppActions(library: library)
        server = ControlServer(library: library, actions: actions,
                               settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: directory)),
                               identity: AppIdentity(version: "test", commit: "test"),
                               socketPath: directory.appendingPathComponent("c.sock").path)
        server.installAssistant()
        actions.settingsModel = SettingsModel(library: library, settingsStore: SettingsStore(directory: directory))
        self.items = items ?? Self.conversation(turns: 2)
        window = SessionAskTestWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 700),
                                      styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        WindowRegistry.shared.register(windowID, window: window)
        previousPerform = CanvasRegistry.shared.perform
        CanvasRegistry.shared.perform = { [weak self] request in
            self?.page(first: request.args?.transcript == nil) ?? ControlResponse(ok: false, error: "closed")
        }
        store.setRunningAgent(.claude, pane: .left, forSession: session.id)
    }

    static func item(_ kind: String, _ at: Int, text: String? = nil) -> ControlTranscriptItem {
        var item = ControlTranscriptItem(kind: kind, uuid: "u\(at)", at: at)
        item.text = text
        return item
    }

    static func conversation(turns: Int) -> [ControlTranscriptItem] {
        (0..<turns).flatMap { turn in
            [item("user", turn * 10, text: "question \(turn)"), item("text", turn * 10 + 1, text: "answer \(turn)")]
        }
    }

    /// The whole transcript every poll; only the first page resets, so a later one merges as a tail page does.
    func page(first: Bool = true) -> ControlResponse {
        Self.page(items, first: first, pending: pending, meta: meta, commands: commands)
    }

    static func page(_ items: [ControlTranscriptItem], first: Bool = true, pending: [ControlTranscriptPending] = [],
                     meta: ControlTranscriptMeta = ControlTranscriptMeta(), commands: [ControlTranscriptCommand]? = nil) -> ControlResponse {
        var result = ControlResult()
        (result.transcript, result.start, result.next, result.reset) = ("t1", 0, (items.last?.at ?? 0) + 1, first ? true : nil)
        (result.items, result.pending, result.meta, result.commands) = (items, pending, meta, commands)
        return ControlResponse(ok: true, result: result)
    }

    private func terminal(_ session: Session, split: Bool = false) -> GhosttySurfaceView {
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat", env: [:], backedByZmx: false)
        view.session = session
        view.isSplitPane = split
        surfaces.append(view)
        return view
    }

    func mount() {
        let content = WindowContentView(
            windowID: windowID, store: store, library: library,
            makeSurface: { [unowned self] in terminal($0) }, makeSplitSurface: { [unowned self] in terminal($0, split: true) },
            makeOverlaySurface: { [unowned self] session, _ in terminal(session) }, makeScratchSurface: { [unowned self] in terminal($0) },
            captureOnExit: nil, actions: actions, palette: PaletteController(),
            sessionSwitcher: SessionSwitcher(library: library, canSwitch: { false }))
        let host = NSHostingView(rootView: content)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        self.host = host
    }

    var surface: GhosttySurfaceView? { session.surface as? GhosttySurfaceView }

    var model: PaneCanvasModel? { session.canvas == nil ? nil : CanvasRegistry.shared.model(for: session) }

    /// The canvas composer's text view, once the canvas host built it.
    var composer: AssistantComposerTextView? { host.flatMap { Self.find(AssistantComposerTextView.self, in: $0) } }

    static func find<T: NSView>(_ type: T.Type, in view: NSView, where match: (T) -> Bool = { _ in true }) -> T? {
        if let view = view as? T, match(view) { return view }
        for child in view.subviews { if let found = find(type, in: child, where: match) { return found } }
        return nil
    }

    static func identified(_ id: String, in view: NSView) -> NSView? {
        find(NSView.self, in: view) { $0.accessibilityIdentifier() == id }
    }

    /// Polls the run loop until `condition` holds; tests calling it must be synchronous.
    @discardableResult
    func wait(_ what: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
              _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let held = condition()
        XCTAssertTrue(held, "timed out waiting for \(what); first responder \(String(describing: window.firstResponder))",
                      file: file, line: line)
        return held
    }

    /// Runs `body` as a main-actor task and polls the run loop until it answers.
    func run<T>(_ body: @escaping @MainActor () async -> T) -> T? {
        var out: T?
        Task { out = await body() }
        wait("the task to finish") { out != nil }
        return out
    }

    /// One agent monitor sample of `session`'s left pane, as `SessionAgentMonitor.sample` applies it.
    func sample(_ agent: SessionLauncher?, of session: Session? = nil) {
        let session = session ?? self.session
        let canvas = session.canvas
        store.applyAgentSamples([AgentPaneSample(pane: .left, agent: agent, claudeSessionJSON: nil)], focused: .left,
                                forSession: session.id)
        if session.canvas != canvas { CanvasRegistry.shared.viewChanged(session) }
    }

    var composerFocused: Bool {
        (window.firstResponder as? AssistantComposerTextView)?.driver.focusObject === session
    }

    func showCanvas() {
        actions.toggleCanvas()
        XCTAssertNotNil(session.canvas)
    }

    var responderIsSurface: Bool { window.firstResponder is GhosttySurfaceView }

    var responderInCanvas: Bool { CanvasRegistry.shared.keysFocused(session) }

    func close() {
        CanvasRegistry.shared.release(session: session.id)
        CanvasRegistry.shared.perform = previousPerform
        HtmlOverlayRegistry.shared.setZoom(1)
        TerminalZoomRegistry.shared.unregister(windowID)
        DashboardControllerRegistry.shared.unregister(windowID)
        PickRegistry.shared.unregister(windowID)
        WindowRegistry.shared.unregister(windowID)
        window.contentView = nil
        window.orderOut(nil)
        surfaces.forEach { $0.retireSurface() }
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
final class PaneCanvasFocusTests: XCTestCase {
    private var fixture: CanvasWindowFixture!

    override func setUp() async throws {
        try await super.setUp()
        fixture = try CanvasWindowFixture()
    }

    override func tearDown() async throws {
        fixture.close()
        fixture = nil
        try await super.tearDown()
    }

    private var session: Session { fixture.session }

    /// Mounts the deck, then shows the canvas once the terminal had the keys.
    private func canvasWithTheKeys() {
        fixture.mount()
        fixture.wait("the terminal to take focus") { fixture.responderIsSurface }
        fixture.showCanvas()
        fixture.wait("the composer to take the keys") { fixture.composerFocused }
    }

    private func paneOverlay() -> ControlSessionOverlayOpenOptions {
        ControlSessionOverlayOpenOptions(command: "/bin/cat", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                         follow: false, pane: .left, page: nil)
    }

    private var canvasScroll: NSScrollView? {
        fixture.window.contentView.flatMap { CanvasWindowFixture.find(CanvasDocumentView.self, in: $0) }?.enclosingScrollView
    }

    /// What the window hit-tests at the canvas scroller's centre.
    private func hitAtTheCanvas() -> NSView? {
        guard let scroll = canvasScroll, let frame = fixture.window.contentView?.superview else { return nil }
        let point = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
        return frame.hitTest(frame.convert(point, from: nil))
    }

    private func inCanvas(_ view: NSView?) -> Bool {
        guard let view, let sink = fixture.model?.keySink else { return false }
        let scroll = canvasScroll
        return view === sink || scroll.map(view.isDescendant(of:)) == true
    }

    func testTheHiddenTerminalLosesFirstResponderWhenTheCanvasShows() {
        canvasWithTheKeys()

        XCTAssertFalse(fixture.responderIsSurface)
        XCTAssertTrue(fixture.responderInCanvas)
    }

    func testAReopenedCanvasSendsAndKeepsTheDraft() throws {
        let pane = ScriptedPane()
        (CanvasRegistry.shared.screen, CanvasRegistry.shared.typing) = (pane, pane)
        pane.grid = try CanvasPromptModelTests.capture("idle-placeholder-45")
        pane.script = [(.paste("hello there"), try CanvasPromptModelTests.capture("idle-draft-45")),
                       (.key(.enter), try CanvasPromptModelTests.capture("idle-placeholder-45"))]
        canvasWithTheKeys()
        try XCTUnwrap(fixture.composer).insertText("hello there", replacementRange: NSRange(location: 0, length: 0))

        fixture.actions.toggleCanvas()
        fixture.wait("the canvas to leave") { fixture.composer == nil }
        fixture.actions.toggleCanvas()
        fixture.wait("the composer to take the keys again") { fixture.composerFocused }

        let composer = try XCTUnwrap(fixture.composer)
        XCTAssertEqual(composer.string, "hello there")
        composer.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                              windowNumber: fixture.window.windowNumber, context: nil, characters: "\r",
                                                              charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)))
        fixture.wait("the message to be sent") { pane.writes == [.paste("hello there"), .key(.enter)] }
        fixture.wait("the field to clear") { composer.string.isEmpty }
    }

    func testFocusReturnsToTheTerminalWhenTheCanvasHides() {
        canvasWithTheKeys()

        fixture.actions.toggleCanvas()

        XCTAssertNil(session.canvas)
        fixture.wait("the terminal to take focus back") { fixture.window.firstResponder === fixture.surface }
    }

    func testAScratchOverTheCanvasTakesFocusAndGivesItBackToTheCanvas() {
        canvasWithTheKeys()

        fixture.actions.toggleScratch()
        fixture.wait("the scratch to take focus") {
            session.scratchSurface != nil && fixture.window.firstResponder === session.scratchSurface as? NSView
        }
        fixture.actions.toggleScratch()

        fixture.wait("the composer to take the keys back") { fixture.composerFocused }
        XCTAssertFalse(fixture.window.firstResponder === fixture.surface)
    }

    func testAPaneOverlayDrawsAboveTheCanvasAndTheLeadCoverBelowIt() throws {
        canvasWithTheKeys()
        XCTAssertTrue(inCanvas(hitAtTheCanvas()))

        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n", claim: true), pane: session.paneIdentity)
        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:follower:1")), pane: session.paneIdentity)
        let identity = session.paneIdentity
        addTeardownBlock { ZmxLeadBook.shared.forget(pane: identity) }
        fixture.wait("the lead cover to take the canvas's clicks") { !inCanvas(hitAtTheCanvas()) }
        ZmxLeadBook.shared.forget(pane: identity)
        fixture.wait("the lead cover to leave") { inCanvas(hitAtTheCanvas()) }

        XCTAssertTrue(fixture.server.openSessionOverlay(session.id.uuidString, window: nil, options: paneOverlay()).ok)

        fixture.wait("the pane overlay to take the canvas's clicks") {
            guard let overlay = session.paneOverlaySurface(.left) as? GhosttySurfaceView, let hit = hitAtTheCanvas() else { return false }
            return hit.isDescendant(of: overlay)
        }
    }

    func testTheLeadCoverOverTheCanvasHandsTheKeysToTheTerminalAndBack() throws {
        canvasWithTheKeys()
        let identity = session.paneIdentity
        addTeardownBlock { ZmxLeadBook.shared.forget(pane: identity) }

        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n", claim: true), pane: identity)
        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:follower:1")), pane: identity)
        fixture.wait("the covered pane's terminal to take the keys") { fixture.window.firstResponder === fixture.surface }

        ZmxLeadBook.shared.forget(pane: identity)
        fixture.wait("the composer to take the keys back") { fixture.composerFocused }
    }

    func testAPaneOverlayClosingOverTheCanvasFocusesTheComposer() {
        canvasWithTheKeys()
        XCTAssertTrue(fixture.server.openSessionOverlay(session.id.uuidString, window: nil, options: paneOverlay()).ok)
        fixture.wait("the pane overlay to take focus") {
            session.paneOverlaySurface(.left) != nil && fixture.window.firstResponder === session.paneOverlaySurface(.left) as? NSView
        }
        XCTAssertEqual(session.visibleCover, .focusedPane)

        fixture.store.closePaneOverlay(session.id, pane: .left)

        XCTAssertEqual(session.visibleCover, .focusedPane)
        fixture.wait("the composer to take the keys") { fixture.composerFocused }
    }

    func testAnUnselectedSessionsCanvasTakesNoFocus() throws {
        let other = try XCTUnwrap(fixture.store.addSession(toWorkspace: try XCTUnwrap(fixture.store.currentWorkspaceID), cwd: "/tmp"))
        _ = fixture.store.selectSession(other.id)
        fixture.mount()
        fixture.wait("the selected session's terminal to take focus") {
            other.surface != nil && fixture.window.firstResponder === other.surface as? NSView
        }

        let view = fixture.server.setSessionView(session.id.uuidString, window: nil,
                                                 options: SessionViewOptions(mode: .canvas, pane: nil, paneID: nil))
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))

        XCTAssertTrue(view.ok, view.error ?? "")
        XCTAssertTrue(fixture.window.firstResponder === other.surface as? NSView)
        XCTAssertFalse(fixture.responderInCanvas)
    }

    func testSearchIsRefusedWhileTheCanvasCoversThePane() {
        canvasWithTheKeys()
        let (server, store, id) = (fixture.server, fixture.store, session.id)

        let response = fixture.run { await server.searchSession(id, store: store, text: "x", to: nil) }

        XCTAssertEqual(response, ControlResponse(ok: false, error: "the agent canvas covers this pane"))
        XCTAssertFalse(session.searchActive)
    }

    func testZoomHostsTheCanvasOfACanvasPane() throws {
        canvasWithTheKeys()
        let zoom = try XCTUnwrap(TerminalZoomRegistry.shared.controller(for: fixture.windowID))

        zoom.set(.on, target: .session(session.id, .primary))

        fixture.wait("the zoomed composer to take the keys") { fixture.composerFocused }
        XCTAssertTrue(fixture.surface?.window === fixture.window)
        XCTAssertFalse(fixture.responderIsSurface)
    }

    func testTheDashboardCellKeepsTheTerminal() throws {
        canvasWithTheKeys()
        let dashboard = try XCTUnwrap(DashboardControllerRegistry.shared.controller(for: fixture.windowID))

        dashboard.open(members: fixture.store.dashboardMembers(for: [session.id], limit: 9).members, fontMode: .auto)

        fixture.wait("the canvas to leave the window") { fixture.composer == nil }
        XCTAssertTrue(fixture.surface?.window === fixture.window)
        XCTAssertNotNil(session.canvas)
    }

    func testCommandPlusScalesTheCanvasNotTheHiddenTerminal() {
        canvasWithTheKeys()
        let server = fixture.server

        fixture.actions.increaseFontSize()

        let zoom = HtmlOverlayRegistry.shared.zoom
        XCTAssertGreaterThan(zoom, 1)
        XCTAssertNil(session.fontSize)
        let tree = fixture.run { await server.dispatch(ControlRequest(cmd: .tree)) }
        let node = tree?.result?.tree?.workspaces.flatMap(\.sessions).first { $0.id == self.session.id.uuidString }
        XCTAssertEqual(node?.canvas?.zoom, zoom)
    }

    func testAutoOpenMovesFocusToTheComposerAndAgentEndReturnsItToTheTerminal() throws {
        fixture.store.setRunningAgent(nil, pane: nil, forSession: session.id)
        let other = try XCTUnwrap(fixture.store.addSession(toWorkspace: try XCTUnwrap(fixture.store.currentWorkspaceID), cwd: "/tmp"))
        _ = fixture.store.selectSession(session.id)
        fixture.mount()
        fixture.wait("the terminal to take focus") { fixture.window.firstResponder === fixture.surface }

        fixture.sample(.claude)

        XCTAssertNotNil(session.canvas)
        fixture.wait("the composer to take the keys") { fixture.composerFocused }

        fixture.sample(nil)

        XCTAssertNil(session.canvas)
        fixture.wait("the terminal to take the keys back") { fixture.window.firstResponder === fixture.surface }

        fixture.sample(.claude, of: other)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertNotNil(other.canvas)
        XCTAssertTrue(fixture.window.firstResponder === fixture.surface)
    }

    func testComposerTypingClearsACompletedStatusOfItsPane() throws {
        canvasWithTheKeys()
        fixture.store.applyControlStatus(AgentIndicator(status: .completed, statusPane: .left), forSession: session.id)
        let composer = try XCTUnwrap(fixture.composer)
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                 windowNumber: fixture.window.windowNumber, context: nil, characters: "a",
                                                 charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))

        composer.keyDown(with: key)

        XCTAssertEqual(session.agentIndicator.status, .idle)
        XCTAssertEqual(composer.string, "a")
    }

    func testAnOSCNotificationIsSuppressedWhileTheCanvasOwnsTheKeys() {
        canvasWithTheKeys()
        XCTAssertTrue(CanvasRegistry.shared.keysFocused(session))

        fixture.window.keyEligible = false
        XCTAssertFalse(CanvasRegistry.shared.keysFocused(session))
        fixture.window.keyEligible = true
        fixture.actions.toggleCanvas()
        XCTAssertFalse(CanvasRegistry.shared.keysFocused(session))
    }
}
