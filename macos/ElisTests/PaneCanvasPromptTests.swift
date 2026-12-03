import AppKit
import SwiftUI
import XCTest
@testable import Elis
import ElisCore

@MainActor
final class PaneCanvasPromptTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var window: NSWindow!
    private var store: AppStore!
    private var session: Session!
    private let pane = ScriptedPane()
    private var feedPage = CanvasWindowFixture.page([])
    private var models: [PaneCanvasModel] = []
    private var surfaces: [GhosttySurfaceView] = []

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory.appendingPathComponent("elis-canvas-view-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
        store = try XCTUnwrap(library.activeStore)
        session = try XCTUnwrap(store.addSession(toWorkspace: try XCTUnwrap(store.currentWorkspaceID), cwd: NSHomeDirectory()))
        store.setRunningAgent(.claude, pane: .left, forSession: session.id)
        session.canvas = SessionCanvas(pane: session.paneIdentity)
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }

    override func tearDown() async throws {
        models.forEach { $0.disappeared() }
        surfaces.forEach { $0.retireSurface() }
        ZmxLeadBook.shared.forget(pane: session.paneIdentity)
        window.contentView = nil
        window.orderOut(nil)
        (models, surfaces, window, session, store, library) = ([], [], nil, nil, nil, nil)
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    /// A canvas model over the scripted pane, its feed polling `feedPage`, with the feed's first page read.
    private func model() -> PaneCanvasModel {
        let model = PaneCanvasModel(sessionID: session.id, paneIdentity: session.paneIdentity, remote: false) { [unowned self] request in
            var page = feedPage
            if request.args?.transcript != nil { page.result?.reset = nil }
            return page
        }
        (model.store, model.screen, model.typing) = (store, pane, pane)
        model.appeared()
        models.append(model)
        wait("the first page") { model.feed.state.revision > 0 || model.feed.state.held != nil }
        return model
    }

    /// The prompt block and the composer under it, hosted in the window.
    private func show(_ model: PaneCanvasModel) -> NSView {
        let host = NSHostingView(rootView: VStack {
            CanvasPromptBlock(model: model, session: session, foreground: .white)
            CanvasComposer(model: model, session: session, store: store, foreground: .white)
        }.frame(width: 700, height: 500))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func wait(_ what: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    private func card(_ capture: String, pending name: String) throws -> PaneCanvasModel {
        let pending = try CanvasPromptModelTests.pending(name)
        feedPage = CanvasWindowFixture.page([], pending: pending)
        let model = model()
        wait("the pending call") { model.feed.state.pending == pending }
        // the view rebuilds on the first page, which drops any grid read before it
        model.rebuild()
        let grid = try CanvasPromptModelTests.capture(capture)
        pane.grid = grid
        model.apply(grid)
        return model
    }

    private func vectorLabels(_ grid: String) throws -> [String] {
        struct Vectors: Decodable {
            struct Grid: Decodable { var name: String; var dialog: Dialog? }
            struct Dialog: Decodable { var options: [Option] }
            struct Option: Decodable { var number: Int?; var label: String }
            var grids: [Grid]
        }
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("shared/fixtures/claude-screen-vectors.json")
        let vectors = try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
        let dialog = try XCTUnwrap(vectors.grids.first { $0.name == grid }?.dialog)
        return dialog.options.filter { $0.number != nil }.map(\.label)
    }

    private func terminal(_ command: String = "/bin/cat") -> GhosttySurfaceView {
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: command, env: [:], backedByZmx: false)
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        window.contentView = NSView(frame: window.contentRect(forFrameRect: window.frame))
        window.contentView?.addSubview(view)
        window.makeKeyAndOrderFront(nil)
        view.createSurface()
        surfaces.append(view)
        session.surface = view
        return view
    }

    private func server(zmx: ZmxClient? = nil) -> ControlServer {
        ControlServer(library: library, actions: AppActions(library: library),
                      settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                      identity: AppIdentity(version: "test", commit: "test"), zmxClient: zmx,
                      socketPath: stateDir.appendingPathComponent("control.sock").path)
    }

    /// The buttons a matched card draws: the row builder's labels, else the one that shows the terminal.
    private func buttons(_ match: PromptMatch) -> [String] {
        CanvasPromptCard.rows(match)?.map(\.label) ?? [CanvasPromptCard.terminal]
    }

    private func run<T>(_ body: @escaping @MainActor () async -> T) -> T? {
        var out: T?
        Task { out = await body() }
        wait("the task") { out != nil }
        return out
    }

    func testATextOnlyScreenShowsTheReadOnlyBlockAndNoButtons() throws {
        let colours = try CanvasPromptModelTests.capture("card-bash-45")
        let pending = try CanvasPromptModelTests.pending("card-bash")
        feedPage = CanvasWindowFixture.page([], pending: pending)
        let model = model()
        wait("the pending call") { model.feed.state.pending == pending }
        // the view rebuilds on the first page, which drops any grid read before it
        model.rebuild()

        model.apply(ScreenGrid(text: colours.rows.indices.map(colours.text).joined(separator: "\n")))
        _ = show(model)

        guard case .readOnly(let call, let dialog) = model.prompt else { return XCTFail("not read-only: \(model.prompt)") }
        XCTAssertEqual(call?.id, pending.first?.id)
        XCTAssertNotNil(dialog)
        XCTAssertNil(model.mark(try XCTUnwrap(call?.id)), "the block reads \"answer in the terminal\" only without a closed mark")
    }

    func testAPaneWithoutADaemonFallsBackToTheTextGrid() throws {
        let surface = terminal()
        wait("the surface to realize") { surface.isRealized }
        let server = server()

        let grid = run { await PaneScreenSource(server: server).grid(session: self.session, pane: .left) }

        let read = try XCTUnwrap(grid ?? nil)
        XCTAssertFalse(read.colours)
    }

    func testAMatchedPromptOffersThePhonesButtons() throws {
        let model = try card("card-bash-45", pending: "card-bash")
        _ = show(model)

        guard case .card(let match) = model.prompt else { return XCTFail("no card: \(model.prompt)") }
        let shown = buttons(match)
        for label in try vectorLabels("card-bash-45") {
            XCTAssertTrue(shown.contains(label) || PromptKeys.needsSecondTap(match.kind, label: label), "\(label) missing from \(shown)")
        }
        XCTAssertTrue(shown.contains("Yes with a note") && shown.contains("No with a reason"), "\(shown)")
    }

    func testAnUnprovenCaseIsAnsweredInTheTerminal() throws {
        let webFetch = try card("card-webfetch-45", pending: "card-webfetch")
        _ = show(webFetch)
        guard case .card(let fetch) = webFetch.prompt else { return XCTFail("no card: \(webFetch.prompt)") }
        XCTAssertEqual(buttons(fetch), [CanvasPromptCard.terminal])
        webFetch.disappeared()

        let ask = try card("card-ask-single-45", pending: "card-ask-single")
        _ = show(ask)
        guard case .card(let single) = ask.prompt else { return XCTFail("no card: \(ask.prompt)") }
        XCTAssertEqual(single.kind, .ask)
        // the ask card draws one button per input option, so the dialog's Other row gets none
        XCTAssertTrue(single.dialog.options.contains { $0.label == "Type something." })
        guard case .object(let input)? = single.call.input, case .array(let questions)? = input["questions"],
              case .object(let question)? = questions.first, case .array(let options)? = question["options"] else {
            return XCTFail("no options in \(String(describing: single.call.input))")
        }
        XCTAssertFalse(options.contains { if case .object(let o) = $0 { o["label"] == .string("Type something.") } else { false } })
    }

    func testARefusedPaneDisablesTheComposerWithItsReason() throws {
        let server = server(zmx: ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir") { _ in "" })
        let daemon = ZmxSupport.daemonName(for: session.paneIdentity)
        store.bindRemote(RemoteBinding(remoteSessionID: "r", daemonsByLocalPane: [session.paneIdentity: daemon], presentationVersion: 1,
                                       origin: .init(host: "mini", endpoint: ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/run/z"),
                                                     sessionName: "r")),
                         forSession: session.id)
        session.surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                             env: ["ELIS_PANE_ID": session.paneIdentity.uuidString], backedByZmx: false)
        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n", claim: true), pane: session.paneIdentity)
        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:follower:1")), pane: session.paneIdentity)
        let model = model()
        model.typing = server

        let host = show(model)

        XCTAssertEqual(model.inputRefusal, ControlServer.remotePaneRefusal)
        let composer = try XCTUnwrap(CanvasWindowFixture.find(AssistantComposerTextView.self, in: host))
        XCTAssertFalse(composer.isEditable)
        XCTAssertEqual(run { await model.send(prompt: "hello") }, false)
        XCTAssertEqual(model.composerNote, ControlServer.remotePaneRefusal)
    }

    func testAKeyGoesAsAKeyEventNeverAsInjectedText() throws {
        // kitty's disambiguate mode encodes a pressed Escape as CSI 27 u, while a typed ESC byte stays bare
        let surface = terminal(#"/bin/sh -c "printf '\033[>1uready\n'; exec /bin/cat""#)
        wait("the kitty mode") { surface.readScreenText(all: false, lines: nil)?.contains("ready") == true }
        let server = server()

        XCTAssertEqual(run { await server.write(.key(.escape), into: self.session.id, pane: .left, store: self.store) }, true)
        wait("the encoded escape") { surface.readScreenText(all: false, lines: nil)?.contains("^[[27u") == true }
    }

    func testAKeyOnADaemonPaneTypesItsBytes() throws {
        session.surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                             env: ["ELIS_PANE_ID": session.paneIdentity.uuidString], backedByZmx: true)
        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n", claim: true), pane: session.paneIdentity)
        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:leader:1")), pane: session.paneIdentity)
        var typed: [ZmxClient.Invocation] = []
        let server = server(zmx: ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir") { typed.append($0); return "" })

        XCTAssertEqual(run { await server.write(.key(.escape), into: self.session.id, pane: .left, store: self.store) }, true)
        XCTAssertEqual(typed.map(\.arguments), [["type", ZmxSupport.daemonName(for: session.paneIdentity)]])
        XCTAssertEqual(typed.first?.input, Data([0x1B]))
    }

    func testTheFirstSentPromptShowsBeforeTheTranscriptExists() throws {
        let model = model()
        pane.grid = try CanvasPromptModelTests.capture("idle-placeholder-45")
        pane.script = [(.paste("hello there"), try CanvasPromptModelTests.capture("idle-draft-45")),
                       (.key(.enter), try CanvasPromptModelTests.capture("idle-placeholder-45"))]
        let host = NSHostingView(rootView: PaneCanvasView(session: session, model: model, store: store, background: .black, foreground: .white)
            .frame(width: 700, height: 500))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        func scroller() -> CanvasDocumentView? {
            host.layoutSubtreeIfNeeded()
            return CanvasWindowFixture.find(CanvasDocumentView.self, in: host)
        }
        XCTAssertTrue(model.feed.state.items.isEmpty)
        XCTAssertNil(scroller(), "the empty state shows before any message")

        XCTAssertEqual(run { await model.send(prompt: "hello there") }, true, model.composerNote ?? "")
        XCTAssertEqual(model.rows.last?.local, .sending)
        wait("the scroller in place of the empty state") { scroller() != nil }
    }

    func testTheSlashMenuFiltersAndCompletes() throws {
        let commands = [ControlTranscriptCommand(name: "compact", description: "Compact", source: "builtin"),
                        ControlTranscriptCommand(name: "context", description: "Context", source: "builtin"),
                        ControlTranscriptCommand(name: "model", description: "Model", source: "builtin")]
        feedPage = CanvasWindowFixture.page([], commands: commands)
        let model = model()
        wait("the commands") { model.feed.state.commands == commands }
        let host = show(model)
        let composer = try XCTUnwrap(CanvasWindowFixture.find(AssistantComposerTextView.self, in: host))
        window.makeFirstResponder(composer)
        func press(_ key: String, _ code: UInt16) throws {
            composer.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)))
        }

        composer.insertText("/co", replacementRange: composer.selectedRange())
        XCTAssertEqual(composer.state.completion.map(\.tag), ["/compact", "/context"])
        try press("\t", 48)
        XCTAssertEqual(composer.string.trimmingCharacters(in: .whitespaces), "/compact")
        XCTAssertTrue(composer.state.completion.isEmpty)

        composer.string = ""
        composer.insertText("/mo", replacementRange: composer.selectedRange())
        XCTAssertEqual(composer.state.completion.map(\.tag), ["/model"])
        try press("\u{1b}", 53)
        XCTAssertTrue(composer.state.completion.isEmpty)
        XCTAssertEqual(composer.string, "/mo")
    }

    private func tool(_ at: Int, _ name: String = "Bash") -> ControlTranscriptItem {
        var tool = CanvasWindowFixture.item("tool", at)
        (tool.name, tool.id, tool.arg) = (name, "toolu_\(at)", "arg \(at)")
        return tool
    }

    func testARunRowExpandsOnClick() throws {
        let items = [CanvasWindowFixture.item("user", 0, text: "go"), tool(1), tool(2, "Read"), tool(3, "Grep"), tool(4)]
        feedPage = CanvasWindowFixture.page(items)
        let model = model()
        wait("the transcript") { model.feed.state.items.count == items.count }
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 700, height: 500))
        let document = CanvasDocumentView(model: model)
        scroll.documentView = document
        window.contentView = scroll
        window.makeKeyAndOrderFront(nil)
        model.rebuild()
        _ = model.setViewportWidth(700 - 2 * CanvasDocumentView.inset)
        document.update()
        let run = try XCTUnwrap(model.rows.first { !$0.group.isEmpty })
        XCTAssertEqual(run.id, "group-u1")
        XCTAssertEqual(CanvasChat.runLabel(run.group), "Bash, Read, Grep and 1 other call")
        let host = try XCTUnwrap(document.mounted[run.id] as? NSHostingView<CanvasRowHost>)
        XCTAssertFalse(host.rootView.content.expanded)
        func height() -> Double { model.layout.frame(of: run.id)?.height ?? 0 }
        wait("the folded run to be measured") { host.layoutSubtreeIfNeeded(); return height() < 30 }

        let point = host.convert(NSPoint(x: 40, y: host.isFlipped ? 8 : host.bounds.height - 8), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                              clickCount: 1, pressure: 1)))
        }

        wait("the click to expand the run") { model.isExpanded(run) }
        document.update()
        let content = try XCTUnwrap(document.mounted[run.id] as? NSHostingView<CanvasRowHost>).rootView.content
        XCTAssertTrue(content.expanded)
        XCTAssertEqual(content.row.group.map(\.arg), ["arg 1", "arg 2", "arg 3", "arg 4"])
        wait("the four calls to be laid out") { host.layoutSubtreeIfNeeded(); return height() > 60 }
    }

    func testARunStaysExpandedWhenBackfillPrependsACall() throws {
        var items = [CanvasWindowFixture.item("user", 0, text: "go"), tool(2), tool(3)]
        feedPage = CanvasWindowFixture.page(items)
        let model = model()
        wait("the transcript") { model.feed.state.items.count == items.count }
        model.rebuild()
        let run = try XCTUnwrap(model.rows.first { !$0.group.isEmpty })
        XCTAssertEqual(run.id, "group-u2")
        model.toggleExpanded(run)

        items.insert(tool(1), at: 1)
        feedPage = CanvasWindowFixture.page(items)
        wait("the earlier call") { model.feed.state.items.count == items.count }
        model.rebuild()

        let grown = try XCTUnwrap(model.rows.first { !$0.group.isEmpty })
        XCTAssertEqual(grown.id, "group-u1")
        XCTAssertTrue(model.isExpanded(grown))
        XCTAssertEqual(model.content(for: grown.id)?.expanded, true)
    }

}
