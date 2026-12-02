import Foundation
import Testing
@testable import ElisCore

@MainActor
struct SessionCanvasPersistenceTests {
    private func makeStore() -> AppStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("elis-tests-\(UUID().uuidString)")
        return AppStore(persistence: PersistenceStore(directory: dir), paneFinalizer: nil)
    }

    private func restored(_ snapshot: SessionSnapshot) -> (AppStore, Session) {
        let store = makeStore()
        store.restore(from: Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "work", sessions: [snapshot])]))
        return (store, store.workspaces[0].sessions[0])
    }

    @Test func aCanvasRoundTripsThroughTheSessionSnapshot() throws {
        let store = makeStore()
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/tmp"))
        store.setCanvas(SessionCanvas(pane: session.paneIdentity, level: .detail), of: session)

        let data = try JSONEncoder().encode(store.snapshot())
        let (_, copy) = restored(try JSONDecoder().decode(Snapshot.self, from: data).workspaces[0].sessions[0])

        #expect(copy.canvas == SessionCanvas(pane: session.paneIdentity, level: .detail, awaitingAgent: true))
    }

    @Test func aSnapshotWithoutCanvasDecodesAsTerminal() throws {
        let json = #"{"id":"00000000-0000-0000-0000-000000000001","cwd":"/tmp"}"#
        let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.canvas == nil)
        #expect(!String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self).contains("canvas"))
        #expect(restored(snapshot).1.canvas == nil)
    }

    @Test func aCanvasForAPaneTheRowNoLongerHasIsIgnored() {
        let snapshot = SessionSnapshot(id: UUID(), paneIdentity: UUID(), customName: nil, cwd: "/tmp",
                                       canvas: CanvasSnapshot(pane: UUID(), level: .detail))
        #expect(restored(snapshot).1.canvas == nil)
    }

    @Test func aRemoteWindowKeepsTheCanvasByPaneIdentity() {
        let source = Session(id: UUID(), initialCwd: "/tmp", paneIdentity: UUID(), splitPaneIdentity: UUID())
        source.hasSplit = true
        source.canvas = SessionCanvas(pane: source.paneIdentity, level: .overview)
        let view = RemoteWindowViewState.SessionView(of: source)
        let row = Session(id: source.id, initialCwd: "/tmp", paneIdentity: source.splitPaneIdentity!,
                          splitPaneIdentity: source.paneIdentity)
        row.hasSplit = true

        view.apply(to: row)

        #expect(row.canvas == SessionCanvas(pane: source.paneIdentity, level: .overview, awaitingAgent: true))
        #expect(row.canvasPane == .right)
    }

    @Test func anEmptyRemoteViewStaysEmptyWithoutACanvas() {
        let terminal = Session(id: UUID(), initialCwd: "/tmp")
        #expect(RemoteWindowViewState.SessionView(canvas: nil).isEmpty)
        #expect(!RemoteWindowViewState.SessionView(canvas: CanvasSnapshot(pane: UUID(), level: .detail)).isEmpty)
        #expect(RemoteWindowViewState.SessionView(of: terminal).canvas == nil)
        terminal.canvas = SessionCanvas(pane: terminal.paneIdentity)
        RemoteWindowViewState.SessionView(of: Session(id: UUID(), initialCwd: "/tmp")).apply(to: terminal)
        #expect(terminal.canvas == nil)
    }

    @Test func anAttachedRowKeepsItsCanvasAcrossARelaunch() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let row = try addAttachedRow(to: store, workspace: work.id)
        store.setCanvas(SessionCanvas(pane: row.paneIdentity, level: .overview), of: row)

        let restored = makeStore()
        restored.restore(from: store.snapshot(), launchRestore: true)

        let back = try #require(restored.session(withID: row.id))
        #expect(back.canvas == SessionCanvas(pane: row.paneIdentity, level: .overview, awaitingAgent: true))
    }

    @Test func aMalformedCanvasDecodesAsTerminal() throws {
        let json = #"{"id":"00000000-0000-0000-0000-000000000001","cwd":"/tmp","canvas":{"pane":"x","level":"bogus"}}"#
        let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.canvas == nil)
    }

    @Test func aSavedTurnLevelRestoresAsDetail() throws {
        let json = #"{"id":"00000000-0000-0000-0000-000000000001","cwd":"/tmp","canvas":{"pane":"00000000-0000-0000-0000-000000000002","level":"turn"}}"#
        let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.canvas?.level == .detail)
    }

    @Test func aSavedEventLevelRestoresAsDetail() throws {
        let json = #"{"fontSize":14,"canvas":{"pane":"00000000-0000-0000-0000-000000000001","level":"event"}}"#
        let view = try JSONDecoder().decode(RemoteWindowViewState.SessionView.self, from: Data(json.utf8))
        #expect(view.canvas?.level == .detail)
    }

    @Test func aMalformedRemoteCanvasKeepsTheRestOfTheViewState() throws {
        let json = #"{"fontSize":14,"canvas":{"pane":"00000000-0000-0000-0000-000000000001","level":"bogus"}}"#
        let view = try JSONDecoder().decode(RemoteWindowViewState.SessionView.self, from: Data(json.utf8))
        #expect(view.canvas == nil)
        #expect(view.fontSize == 14)
    }

    @Test func aRestoredCanvasKeepsItsPaneOnceTheFirstSampleFindsClaude() {
        let id = UUID()
        let pane = UUID()
        let (store, session) = restored(SessionSnapshot(id: id, paneIdentity: pane, customName: nil, cwd: "/tmp",
                                                        canvas: CanvasSnapshot(pane: pane, level: .detail)))

        store.applyAgentSamples([AgentPaneSample(pane: .left, agent: .claude, claudeSessionJSON: nil)],
                                focused: .left, forSession: id)

        #expect(session.canvas == SessionCanvas(pane: pane, level: .detail, awaitingAgent: false))
    }
}
