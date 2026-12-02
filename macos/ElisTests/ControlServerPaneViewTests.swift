import XCTest
@testable import Elis
import ElisCore

@MainActor
final class ControlServerPaneViewTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("elis-pane-view-tests-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
    }

    override func tearDown() async throws {
        library.onControlEvent = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    private func makeServer() -> ControlServer {
        ControlServer(library: library, actions: AppActions(library: library),
                      settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                      identity: AppIdentity(version: "test", commit: "test"),
                      socketPath: stateDir.appendingPathComponent("control.sock").path)
    }

    private func session(agent: SessionLauncher? = .claude, remoteHost: String? = nil) throws -> (AppStore, Session) {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.addSession(toWorkspace: try XCTUnwrap(store.currentWorkspaceID), cwd: NSHomeDirectory(),
                                                     remoteHost: remoteHost))
        if let agent { store.setRunningAgent(agent, pane: .left, forSession: session.id) }
        return (store, session)
    }

    private func view(_ server: ControlServer, _ session: Session, _ mode: CanvasViewRequest = .toggle, level: CanvasLevel? = nil,
                      pane: StatusPane? = nil, paneID: String? = nil) -> ControlResponse {
        server.setSessionView(session.id.uuidString, window: nil, options: SessionViewOptions(mode: mode, level: level, pane: pane, paneID: paneID))
    }

    func testViewCanvasAnswersPaneTextAndLevel() throws {
        let server = makeServer()
        let (_, session) = try session()

        let response = view(server, session, .canvas)

        XCTAssertTrue(response.ok, response.error ?? "")
        XCTAssertEqual(response.result?.id, session.id.uuidString)
        XCTAssertEqual(response.result?.text, "canvas")
        XCTAssertEqual(response.result?.level, "detail")
        XCTAssertEqual(response.result?.pane, "left")
        XCTAssertEqual(session.canvasPane, .left)

        let back = view(server, session, .terminal)
        XCTAssertEqual(back.result?.text, "terminal")
        XCTAssertEqual(back.result?.pane, "left")
        XCTAssertNil(back.result?.level)
        XCTAssertNil(session.canvas)
    }

    func testViewOnAShellAnswersNoAdapter() throws {
        let (_, session) = try session(agent: nil)
        XCTAssertEqual(view(makeServer(), session, .canvas), ControlResponse(ok: false, error: "no adapter"))
    }

    func testViewNamingTheOtherPaneIsRefused() throws {
        let (_, session) = try session()
        XCTAssertEqual(view(makeServer(), session, .canvas, pane: .right),
                       ControlResponse(ok: false, error: "the agent canvas shows on the agent pane: left"))
    }

    func testViewTerminalWithALevelIsRefused() throws {
        let (_, session) = try session()
        XCTAssertEqual(view(makeServer(), session, .terminal, level: .detail),
                       ControlResponse(ok: false, error: "session.view terminal takes no --level"))
    }

    func testAnUnknownPaneIDIsRefused() throws {
        let (_, session) = try session()
        XCTAssertEqual(view(makeServer(), session, .canvas, paneID: "gone"), ControlResponse(ok: false, error: "unknown pane id: gone"))
        XCTAssertNil(session.canvas)
    }

    func testAScratchPaneIDIsRefusedLikeScratch() throws {
        let (_, session) = try session()
        let token = UUID().uuidString
        session.scratchSurface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), env: ["ELIS_PANE_ID": token], backedByZmx: false)
        XCTAssertEqual(session.paneRole(forToken: token), .scratch)

        XCTAssertEqual(view(makeServer(), session, .canvas, paneID: token),
                       ControlResponse(ok: false, error: "session.view takes --pane left or right"))
        XCTAssertNil(session.canvas)
    }

    func testAToggleEmitsOneTreeChanged() async throws {
        let server = makeServer()
        let setup = expectation(description: "setup tree change delivered")
        library.onControlEvent = { if $0.kind == .treeChanged { setup.fulfill() } }
        let (_, session) = try session()
        await fulfillment(of: [setup], timeout: 2)
        var changes = 0
        let changed = expectation(description: "toggle tree change delivered")
        library.onControlEvent = { event in
            guard event.kind == .treeChanged else { return }
            changes += 1
            changed.fulfill()
        }

        XCTAssertTrue(view(server, session).ok)

        await fulfillment(of: [changed], timeout: 2)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(changes, 1)
    }

    func testViewRunsLocallyOnAnAttachedRow() throws {
        let server = makeServer()
        let (store, row) = try session(remoteHost: "buildbox")
        let endpoint = ControlZmxEndpoint(executable: "/Applications/Elis.app/zmx", socketDirectory: "/tmp/elis-zmx-abc")
        store.bindRemote(RemoteBinding(remoteSessionID: "origin-1", daemonsByLocalPane: [row.paneIdentity: ZmxSupport.daemonName(for: UUID())],
                                       presentationVersion: 1,
                                       origin: RemoteBinding.Origin(host: "buildbox", endpoint: endpoint, sessionName: "c")),
                         forSession: row.id)
        XCTAssertNotNil(AttachedOrigin(row))
        let request = ControlRequest(cmd: .sessionView, target: row.id.uuidString, args: ControlArgs(mode: "canvas"))

        XCTAssertNil(server.remoteRoute(request))
        XCTAssertEqual(view(server, row, .canvas).result?.text, "canvas")
    }
}
