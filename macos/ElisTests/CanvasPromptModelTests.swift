import AppKit
import XCTest
@testable import Elis
import ElisCore

/// A screen whose next grid follows each write, and the writes it saw.
@MainActor
private final class ScriptedPane: CanvasScreenSource, SessionTyping {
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

    private static func capture(_ name: String) throws -> ScreenGrid {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: repo.appendingPathComponent("mobile/test/fixtures/grid/\(name).ansi"), encoding: .utf8)
        return try XCTUnwrap(ScreenGrid(vt: text, columns: .max, rows: .max))
    }

    private func model(onScreen: Bool = true) throws -> PaneCanvasModel {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.addSession(toWorkspace: try XCTUnwrap(store.currentWorkspaceID), cwd: NSHomeDirectory()))
        session.runningAgent = .claude
        session.canvas = SessionCanvas(pane: session.paneIdentity)
        let model = PaneCanvasModel(sessionID: session.id, paneIdentity: session.paneIdentity, remote: false) { _ in
            ControlResponse(ok: false, error: "no feed")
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
}
