import AppKit
import XCTest
@testable import Elis
import ElisCore

/// A screen whose next grid follows each write, and the writes it saw.
@MainActor
final class ScriptedPane: CanvasScreenSource, SessionTyping {
    var grid: ScreenGrid?
    var script: [(PromptWrite, ScreenGrid)] = []
    var writes: [PromptWrite] = []

    func grid(session _: Session, pane _: StatusPane) async -> ScreenGrid? { grid }

    func write(_ write: PromptWrite, into _: UUID, pane _: StatusPane, store _: AppStore) async -> Bool {
        writes.append(write)
        if let next = script.first, next.0 == write {
            script.removeFirst()
            grid = next.1
        }
        return true
    }

    func inputRefusal(for _: UUID, pane _: StatusPane, store _: AppStore) -> String? { nil }
    func typeLine(_: String, into _: UUID, store _: AppStore) async -> Bool { false }
    func typeAgentRename(_: AgentRenameInput, into _: UUID, store _: AppStore) {}
}

@MainActor
final class CanvasPromptModelTests: XCTestCase {
    private var library: WindowLibrary!
    private var stateDir: URL!
    private let pane = ScriptedPane()
    /// What the canvas feed reads on every poll.
    private var feedPage = ControlResponse(ok: false, error: "no feed")

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory.appendingPathComponent("elis-canvas-prompt-\(UUID().uuidString)")
        library = WindowLibrary(directory: stateDir)
    }

    override func tearDown() async throws {
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    private static let grids = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("mobile/test/fixtures/grid")

    static func capture(_ name: String) throws -> ScreenGrid {
        let text = try String(contentsOf: grids.appendingPathComponent("\(name).ansi"), encoding: .utf8)
        return try XCTUnwrap(ScreenGrid(vt: text, columns: .max, rows: .max))
    }

    /// The `pending` array a capture's transcript held.
    static func pending(_ name: String) throws -> [ControlTranscriptPending] {
        try JSONDecoder().decode([ControlTranscriptPending].self, from: Data(contentsOf: grids.appendingPathComponent("\(name).pending.json")))
    }

    /// Waits for the feed to have polled what `ready` asks for.
    private func feed(_ model: PaneCanvasModel, _ what: String, _ ready: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !ready(), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(ready(), "timed out waiting for \(what)")
    }

    /// A model whose feed holds `pending` and whose screen shows `grid` as of the last read.
    private func card(_ grid: ScreenGrid, pending: [ControlTranscriptPending]) async throws -> PaneCanvasModel {
        feedPage = CanvasWindowFixture.page([], pending: pending)
        let model = try model()
        try await feed(model, "the pending call") { model.feed.state.pending == pending }
        // the view rebuilds on the first page, which drops any grid read before it
        model.rebuild()
        pane.grid = grid
        model.apply(grid)
        return model
    }

    private func model(onScreen: Bool = true) throws -> PaneCanvasModel {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.addSession(toWorkspace: try XCTUnwrap(store.currentWorkspaceID), cwd: NSHomeDirectory()))
        session.runningAgent = .claude
        session.canvas = SessionCanvas(pane: session.paneIdentity)
        let model = PaneCanvasModel(sessionID: session.id, paneIdentity: session.paneIdentity, remote: false) { [unowned self] request in
            // only a page of another transcript resets, as the host's tail pages do not
            var page = feedPage
            if request.args?.transcript == page.result?.transcript { page.result?.reset = nil }
            return page
        }
        (model.store, model.screen, model.typing) = (store, pane, pane)
        if onScreen { model.appeared() }
        addTeardownBlock { model.disappeared() }
        return model
    }

    func testAMessageIsPastedThenSentOnceTheBoxShowsIt() async throws {
        let model = try model()
        pane.grid = try Self.capture("idle-placeholder-45")
        pane.script = [(.paste("hello there"), try Self.capture("idle-draft-45")),
                       (.key(.enter), try Self.capture("idle-placeholder-45"))]

        let sent = await model.send(prompt: "hello there")

        XCTAssertTrue(sent, model.composerNote ?? "")
        XCTAssertEqual(pane.writes, [.paste("hello there"), .key(.enter)])
    }

    func testATextGridShowingThePlaceholderStillSends() async throws {
        let model = try model()
        func text(_ name: String) throws -> ScreenGrid {
            let g = try Self.capture(name)
            return ScreenGrid(text: g.rows.indices.map(g.text).joined(separator: "\n"))
        }
        pane.grid = try text("idle-placeholder-45")
        pane.script = [(.paste("hello there"), try text("idle-draft-45")), (.key(.enter), try text("idle-placeholder-45"))]

        let sent = await model.send(prompt: "hello there")

        XCTAssertTrue(sent, model.composerNote ?? "")
        XCTAssertEqual(pane.writes, [.paste("hello there"), .key(.enter)])
        XCTAssertNil(model.composerNote)
    }

    func testAMessageIsNotSentOverADialog() async throws {
        let model = try model()
        pane.grid = try Self.capture("card-bash-45")

        let sent = await model.send(prompt: "1")

        XCTAssertFalse(sent)
        XCTAssertTrue(pane.writes.isEmpty)
        XCTAssertEqual(model.composerNote, "answer the prompt first")
    }

    func testAMessageIsNotSentIntoADraft() async throws {
        let model = try model()
        pane.grid = try Self.capture("idle-draft-45")

        let sent = await model.send(prompt: "more")

        XCTAssertFalse(sent)
        XCTAssertTrue(pane.writes.isEmpty)
        XCTAssertNotNil(model.composerNote)
    }

    func testACanvasOffScreenTypesNothing() async throws {
        let model = try model(onScreen: false)
        pane.grid = try Self.capture("idle-placeholder-45")

        let sent = await model.send(prompt: "hello there")

        XCTAssertFalse(sent)
        XCTAssertTrue(pane.writes.isEmpty)
    }

    func testASentMessageClearsTheCanvasPanesBlockedStatus() async throws {
        let model = try model()
        let store = try XCTUnwrap(model.store), session = try XCTUnwrap(store.session(withID: model.sessionID))
        store.applyControlStatus(AgentIndicator(status: .blocked, statusPane: .left), forSession: session.id)
        pane.grid = try Self.capture("idle-placeholder-45")
        pane.script = [(.paste("hello there"), try Self.capture("idle-draft-45")),
                       (.key(.enter), try Self.capture("idle-placeholder-45"))]

        _ = await model.send(prompt: "hello there")

        XCTAssertEqual(session.agentIndicator.status, .idle)
    }

    func testARefusedMessageLeavesTheBlockedStatus() async throws {
        let model = try model()
        let store = try XCTUnwrap(model.store), session = try XCTUnwrap(store.session(withID: model.sessionID))
        store.applyControlStatus(AgentIndicator(status: .blocked, statusPane: .left), forSession: session.id)
        pane.grid = try Self.capture("card-bash-45")

        _ = await model.send(prompt: "1")

        XCTAssertEqual(session.agentIndicator.status, .blocked)
    }

    func testAClickForAnotherCardSendsNothing() async throws {
        let model = try model()

        let result = await model.answer(.option("Yes"), for: "stale")

        XCTAssertEqual(result.outcome, .mismatch)
        XCTAssertTrue(pane.writes.isEmpty)
    }

    func testAnAnsweredCallDoesNotComeBackWhileThePendingListLags() async throws {
        let pending = try Self.pending("card-bash")
        let model = try await card(try Self.capture("card-bash-45"), pending: pending)
        guard case .card(let match) = model.prompt else { return XCTFail("no card: \(model.prompt)") }
        let idle = try Self.capture("idle-placeholder-45")
        pane.script = [(.text("1"), idle)]

        let result = await model.answer(.option("Yes"), for: match.call.id)
        model.apply(idle)

        XCTAssertEqual(result.outcome, .done, result.reason)
        XCTAssertEqual(model.feed.state.pending, pending)
        XCTAssertEqual(model.prompt, .none)
    }

    func testTheLimitBannerShowsOnlyWhileTheScreenHasIt() async throws {
        let model = try model()

        model.apply(try Self.capture("limit-45"))
        XCTAssertNotNil(model.limit)

        model.apply(try Self.capture("idle-placeholder-45"))
        XCTAssertNil(model.limit)
    }

    func testTheWorkingLineShowsWhileTheAgentIsBusyAndKeepsPollingFast() async throws {
        let model = try model(onScreen: false)
        let now = Date()
        pane.grid = try Self.capture("working-45")

        _ = await model.pollScreen(now: now)
        XCTAssertNotNil(model.working)

        pane.grid = try Self.capture("idle-placeholder-45")
        _ = await model.pollScreen(now: now.addingTimeInterval(1))
        XCTAssertNil(model.working, "a busy screen is read again before the 5 s refresh")
    }

    func testASlowScreenReadKeepsTheLimitBannerCurrent() async throws {
        let model = try model(onScreen: false)
        let now = Date()
        pane.grid = try Self.capture("limit-45")

        _ = await model.pollScreen(now: now)
        XCTAssertNotNil(model.limit)

        pane.grid = try Self.capture("idle-placeholder-45")
        _ = await model.pollScreen(now: now.addingTimeInterval(1))
        XCTAssertNotNil(model.limit)
        _ = await model.pollScreen(now: now.addingTimeInterval(5))
        XCTAssertNil(model.limit)
    }

    func testANewTranscriptClearsTheExpandedRows() async throws {
        let model = try model()
        feedPage = CanvasWindowFixture.page(CanvasWindowFixture.conversation(turns: 1))
        try await feed(model, "the first page") { !model.feed.state.items.isEmpty }
        model.rebuild()
        let row = try XCTUnwrap(model.rows.first)
        model.toggleExpanded(row)
        XCTAssertTrue(model.isExpanded(row))
        model.setMeasuredHeight(500, of: row.id)
        model.rebuild()
        XCTAssertEqual(model.layout.frame(of: row.id)?.height, 500)

        let switches = model.feed.switches
        var next = CanvasWindowFixture.page([CanvasWindowFixture.item("user", 0, text: "after clear")])
        next.result?.transcript = "t2"
        feedPage = next
        try await feed(model, "the new transcript") { model.feed.switches > switches }
        model.rebuild()

        XCTAssertTrue(model.expanded.isEmpty)
        let height = try XCTUnwrap(model.layout.frame(of: row.id)?.height, "the new transcript reuses the row id")
        XCTAssertNotEqual(height, 500)
    }

    func testOnlyANotFoundReadMarksAFileMissingAndOnlyItIsKept() async throws {
        let model = try model(onScreen: false)
        let previous = CanvasRegistry.shared.perform
        defer { CanvasRegistry.shared.perform = previous }
        var reads = 0
        var error = SessionFile.notFound
        CanvasRegistry.shared.perform = { _ in
            reads += 1
            return ControlResponse(ok: false, error: error)
        }

        let gone = await model.preview(for: "/tmp/gone")
        XCTAssertTrue(gone.isMissing)
        _ = await model.preview(for: "/tmp/gone")
        XCTAssertEqual(reads, 1)

        error = "mini did not answer"
        guard case .failed(let reason) = await model.preview(for: "/tmp/elsewhere") else { return XCTFail("not a failed read") }
        XCTAssertEqual(reason, error)
        _ = await model.preview(for: "/tmp/elsewhere")
        XCTAssertEqual(reads, 3)
    }

    func testAnOptionClickWritesThePhonesKeys() async throws {
        let labels = ["Yes": "1", "Yes, and always allow access to /tmp from this project": "2", "Yes, and switch to auto mode": "3", "No": "4"]
        for (label, digit) in labels {
            pane.writes = []
            let model = try await card(try Self.capture("card-bash-45"), pending: try Self.pending("card-bash"))
            guard case .card(let match) = model.prompt else { return XCTFail("no card for \(label)") }
            pane.script = [(.text(digit), try Self.capture("idle-placeholder-45"))]

            let result = await model.answer(.option(label), for: match.call.id)

            XCTAssertEqual(result.outcome, .done, "\(label): \(result.reason)")
            XCTAssertEqual(pane.writes, [.text(digit)], label)
            model.disappeared()
        }
    }

    func testAStalePromptClickSendsNoKeys() async throws {
        let model = try await card(try Self.capture("card-bash-45"), pending: try Self.pending("card-bash"))
        guard case .card(let match) = model.prompt else { return XCTFail("no card: \(model.prompt)") }
        pane.grid = try Self.capture("idle-placeholder-45")

        let result = await model.answer(.option("Yes"), for: match.call.id)

        XCTAssertEqual(result.outcome, .mismatch)
        XCTAssertTrue(pane.writes.isEmpty)
    }

    func testASentPromptShowsALocalBlockUntilItsTranscriptItemArrives() async throws {
        var items = CanvasWindowFixture.conversation(turns: 1)
        feedPage = CanvasWindowFixture.page(items)
        let model = try model()
        try await feed(model, "the first page") { model.feed.state.items.count == 2 }
        model.rebuild()
        pane.grid = try Self.capture("idle-placeholder-45")
        pane.script = [(.paste("hello there"), try Self.capture("idle-draft-45")), (.key(.enter), try Self.capture("idle-placeholder-45"))]

        let sent = await model.send(prompt: "hello there")

        XCTAssertTrue(sent, model.composerNote ?? "")
        XCTAssertEqual(model.rows.last?.local, .sending)

        var meta = ControlTranscriptMeta()
        meta.queued = ["hello there"]
        feedPage = CanvasWindowFixture.page(items, meta: meta)
        try await feed(model, "the queued meta") { model.feed.state.meta?.queued == ["hello there"] }
        model.rebuild()
        XCTAssertEqual(model.rows.last?.local, .queued)

        items.append(CanvasWindowFixture.item("user", 20, text: "hello there"))
        feedPage = CanvasWindowFixture.page(items)
        try await feed(model, "the prompt item") { model.feed.state.items.count == 3 }
        model.rebuild()
        XCTAssertFalse(model.rows.contains { $0.local != nil })
    }
}
