import AppKit
import XCTest
@testable import Elis
import ElisCore
import os

@MainActor
final class CanvasScreenSourceTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var invocations: [ZmxClient.Invocation] = []
    private var panes: [UUID] = []

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("elis-canvas-screen-tests-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
    }

    override func tearDown() async throws {
        panes.forEach(ZmxLeadBook.shared.forget)
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    private func makeServer() -> ControlServer {
        let client = ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir") { [unowned self] in
            invocations.append($0)
            return ""
        }
        return ControlServer(library: library, actions: AppActions(library: library),
                             settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                             identity: AppIdentity(version: "test", commit: "test"), zmxClient: client,
                             socketPath: stateDir.appendingPathComponent("control.sock").path)
    }

    /// A row whose left pane another client leads: attached from "mini", or local with its own daemon.
    private func coveredRow(remote: Bool) throws -> (AppStore, Session, String) {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.addSession(toWorkspace: try XCTUnwrap(store.currentWorkspaceID), cwd: NSHomeDirectory()))
        let daemon = ZmxSupport.daemonName(for: session.paneIdentity)
        if remote {
            store.bindRemote(RemoteBinding(remoteSessionID: "r", daemonsByLocalPane: [session.paneIdentity: daemon], presentationVersion: 1,
                                           origin: .init(host: "mini", endpoint: ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/run/z"),
                                                         sessionName: "r")),
                             forSession: session.id)
        }
        session.surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                             env: ["ELIS_PANE_ID": session.paneIdentity.uuidString], backedByZmx: !remote)
        panes.append(session.paneIdentity)
        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n", claim: true), pane: session.paneIdentity)
        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:follower:1")), pane: session.paneIdentity)
        return (store, session, daemon)
    }

    func testARemoteRowReadsAStyledGridOnItsOrigin() async throws {
        let server = makeServer()
        let (_, session, daemon) = try coveredRow(remote: true)
        let argvs = OSAllocatedUnfairLock(initialState: [[String]]())
        server.remoteScreenRead = { argv, _ in
            argvs.withLock { $0.append(argv) }
            return "7 20 2 0 0 0 1\n\u{1B}[31mred\u{1B}[0m\nplain\n"
        }

        let read = await PaneScreenSource(server: server).grid(session: session, pane: .left)
        let grid = try XCTUnwrap(read)

        XCTAssertTrue(grid.colours)
        XCTAssertEqual(grid.text(0), "red")
        XCTAssertNotNil(grid.rows[0].first?.fg)
        let remote = try XCTUnwrap(argvs.withLock { $0 }.first?.last)
        XCTAssertTrue(remote.contains(daemon) && remote.contains("mini") && remote.contains("--vt"), remote)
    }

    func testAZmxWithoutVtGivesNoStyledScreen() async throws {
        let server = makeServer()
        let (_, session, _) = try coveredRow(remote: true)
        server.remoteScreenRead = { _, _ in "7 20 2 0 0 0\nred\nplain\n" }

        let screen = await server.styledScreen(session, pane: .left)

        XCTAssertNil(screen)
    }

    func testADaemonPaneTakesKeysAndPastesAsBytes() async throws {
        let server = makeServer()
        let (store, session, _) = try coveredRow(remote: false)

        let escape = await server.write(.key(.escape), into: session.id, pane: .left, store: store)
        let paste = await server.write(.paste("note"), into: session.id, pane: .left, store: store)
        let escaped = await server.write(.paste("a\u{1B}[201~b"), into: session.id, pane: .left, store: store)

        XCTAssertEqual([escape, paste, escaped], [true, true, false])
        XCTAssertEqual(invocations.map(\.input), [Data([0x1B]), Data("\u{1B}[200~note\u{1B}[201~".utf8)])
        XCTAssertNil(server.inputRefusal(for: session.id, pane: .left, store: store))
    }

    func testACoveredRemotePaneRefusesInput() async throws {
        let server = makeServer()
        let (store, session, _) = try coveredRow(remote: true)

        let wrote = await server.write(.key(.enter), into: session.id, pane: .left, store: store)

        XCTAssertFalse(wrote)
        XCTAssertEqual(server.inputRefusal(for: session.id, pane: .left, store: store), ControlServer.remotePaneRefusal)
        XCTAssertTrue(invocations.isEmpty)
    }
}
