import Foundation
import Testing
@testable import ElisCore

@MainActor
struct AppStoreViewTests {
    private final class Events {
        var kinds: [ControlEventKind] = []
        var treeChanges: Int { kinds.filter { $0 == .treeChanged }.count }
    }

    @MainActor private struct Fixture {
        let store: AppStore
        let session: Session
        let events: Events
        var left: UUID { session.paneIdentity }
        var right: UUID { session.splitPaneIdentity! }

        func sample(_ agents: [StatusPane: SessionLauncher?], focused: StatusPane = .right) {
            let samples = agents.map { AgentPaneSample(pane: $0.key, agent: $0.value, claudeSessionJSON: nil) }
            store.applyAgentSamples(samples, focused: focused, forSession: session.id)
        }

        func view(_ request: CanvasViewRequest, level: CanvasLevel? = nil, pane: StatusPane? = nil)
            -> Result<SessionCanvas?, CanvasViewFailure> {
            store.applyView(request, level: level, pane: pane, forSession: session.id)
        }
    }

    private func makeFixture() throws -> Fixture {
        let events = Events()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("elis-tests-\(UUID().uuidString)")
        let store = AppStore(persistence: PersistenceStore(directory: dir),
                             controlEventSink: { events.kinds.append($0.kind) }, paneFinalizer: nil)
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/tmp"))
        session.surface = SpySurface(paneToken: "primary")
        session.splitSurface = SpySurface(paneToken: "split")
        session.splitPaneIdentity = UUID()
        session.isSplit = true
        session.hasSplit = true
        session.splitFocused = true
        return Fixture(store: store, session: session, events: events)
    }

    @Test func togglingOnStoresTheAgentPaneIdentityAtTurnLevel() throws {
        let fixture = try makeFixture()
        fixture.sample([.right: .claude])
        fixture.view(.terminal)

        let result = fixture.view(.toggle)

        let expected = SessionCanvas(pane: fixture.right, level: .detail, awaitingAgent: false)
        #expect(fixture.session.canvas == expected)
        #expect(result == .success(expected))
        #expect(fixture.session.canvasPane == .right)
    }

    @Test func aSessionWithoutClaudeAnswersNoAdapter() throws {
        let fixture = try makeFixture()
        #expect(fixture.view(.canvas) == .failure(.noAdapter))

        fixture.sample([.right: .antigravity])

        #expect(fixture.view(.toggle) == .failure(.noAdapter))
        #expect(fixture.session.canvas == nil)
        #expect(CanvasViewFailure.noAdapter.message == "no adapter")
    }

    @Test func aPaneOtherThanTheAgentPaneIsRefusedByName() throws {
        let fixture = try makeFixture()
        fixture.sample([.right: .claude])
        fixture.view(.terminal)

        let refusal = fixture.view(.canvas, pane: .left)

        #expect(refusal == .failure(.notAgentPane(.right)))
        #expect(CanvasViewFailure.notAgentPane(.right).message == "the agent canvas shows on the agent pane: right")
        #expect(fixture.view(.toggle, pane: .scratch) == .failure(.notAgentPane(.right)))
        #expect(fixture.session.canvas == nil)
        #expect(fixture.view(.canvas, pane: .right) == .success(SessionCanvas(pane: fixture.right)))
    }

    @Test func toggleWithALevelShowsTheCanvasAtThatLevel() throws {
        let fixture = try makeFixture()
        fixture.sample([.right: .claude])
        fixture.view(.canvas)

        fixture.view(.toggle, level: .overview)

        #expect(fixture.session.canvas?.level == .overview)
    }

    @Test func terminalWithALevelIsRefused() throws {
        let fixture = try makeFixture()
        fixture.sample([.right: .claude])
        fixture.view(.canvas)

        #expect(fixture.view(.terminal, level: .overview) == .failure(.levelOnTerminal))
        #expect(CanvasViewFailure.levelOnTerminal.message == "session.view terminal takes no --level")
        #expect(fixture.session.canvas != nil)
    }

    @Test func aNoOpEmitsNoTreeChange() throws {
        let fixture = try makeFixture()
        fixture.sample([.right: .claude])
        fixture.view(.terminal)
        let before = fixture.events.treeChanges

        #expect(fixture.view(.terminal) == .success(nil))
        #expect(fixture.events.treeChanges == before)

        fixture.view(.canvas, level: .overview)
        #expect(fixture.events.treeChanges == before + 1)
        fixture.view(.canvas, level: .overview)
        #expect(fixture.events.treeChanges == before + 1)
    }

    @Test func steppingTheLevelClampsAtBothEnds() throws {
        let fixture = try makeFixture()
        fixture.sample([.right: .claude])
        fixture.view(.canvas)

        fixture.store.stepCanvasLevel(1, forSession: fixture.session.id)
        #expect(fixture.session.canvas?.level == .detail)
        fixture.store.stepCanvasLevel(-5, forSession: fixture.session.id)
        #expect(fixture.session.canvas?.level == .overview)
        fixture.store.stepCanvasLevel(5, forSession: fixture.session.id)
        #expect(fixture.session.canvas?.level == .detail)
    }

    @Test func aClaudeStartOpensTheCanvas() throws {
        let fixture = try makeFixture()
        fixture.sample([.left: nil, .right: nil])
        #expect(fixture.session.canvas == nil)

        fixture.sample([.left: .codex, .right: .claude], focused: .left)

        #expect(fixture.session.canvas == SessionCanvas(pane: fixture.right, level: .detail))
    }

    @Test func aManualTerminalSwitchHoldsUntilTheNextStart() throws {
        let fixture = try makeFixture()
        fixture.sample([.left: nil, .right: nil])
        fixture.sample([.left: nil, .right: .claude])
        #expect(fixture.view(.terminal) == .success(nil))

        fixture.sample([.left: nil, .right: .claude])
        fixture.sample([.left: nil, .right: .claude], focused: .left)
        #expect(fixture.session.canvas == nil)

        fixture.sample([.left: .claude, .right: .claude], focused: .left)
        #expect(fixture.session.canvas == SessionCanvas(pane: fixture.left))
    }

    @Test func aNewSessionStartedWithClaudeOpensTheCanvas() throws {
        let fixture = try makeFixture()

        fixture.sample([.right: .claude])

        #expect(fixture.session.canvas == SessionCanvas(pane: fixture.right))
    }

    @Test func aSampleThatMayNotOpenTheCanvasOpensNothing() throws {
        let fixture = try makeFixture()

        fixture.store.applyAgentSamples([AgentPaneSample(pane: .right, agent: .claude, claudeSessionJSON: nil)], focused: .right,
                                        forSession: fixture.session.id, opensCanvas: false)

        #expect(fixture.session.canvas == nil)
        #expect(fixture.session.runningAgent == .claude)
    }

    @Test func aRelaunchIsNotAStart() throws {
        let store = makeStore()
        let (id, left, right) = (UUID(), UUID(), UUID())
        let saved = SessionSnapshot(id: id, paneIdentity: left, splitPaneIdentity: right, customName: nil, cwd: "/tmp",
                                    isSplit: true, hasSplit: true)
        store.restore(from: Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "work", sessions: [saved])]), launchRestore: true)
        let session = try #require(store.session(withID: id))
        let sample = { (agents: [StatusPane: SessionLauncher?]) in
            store.applyAgentSamples(agents.map { AgentPaneSample(pane: $0.key, agent: $0.value, claudeSessionJSON: nil) },
                                    focused: .left, forSession: id)
        }

        sample([.left: .claude])
        sample([.left: .claude, .right: .claude])
        #expect(session.canvas == nil)

        sample([.left: nil, .right: .claude])
        sample([.left: .claude, .right: .claude])
        #expect(session.canvas == SessionCanvas(pane: left))
    }

    @Test func aRemoteAgentReportOpensTheCanvas() throws {
        let (store, session) = try attached()
        let right = try #require(session.splitPaneIdentity)
        let claude = PresentationAgent(name: "claude", pane: "right", panes: ["right": "claude"])

        store.applyRemoteAgent(claude, forSession: session.id)
        #expect(session.canvas == SessionCanvas(pane: right))

        store.applyView(.terminal, level: nil, pane: nil, forSession: session.id)
        store.applyRemoteAgentLost(forSession: session.id)
        store.applyRemoteAgent(claude, forSession: session.id)
        #expect(session.canvas == nil)

        store.applyRemoteAgent(nil, forSession: session.id)
        store.applyRemoteAgent(claude, forSession: session.id)
        #expect(session.canvas == SessionCanvas(pane: right))
    }

    @Test func aRestoredCanvasIsNotChangedByAStart() throws {
        let fixture = try makeFixture()
        fixture.session.canvas = SessionCanvas(pane: fixture.left, level: .overview, awaitingAgent: true)

        fixture.sample([.left: .claude, .right: .claude], focused: .left)

        #expect(fixture.session.canvas == SessionCanvas(pane: fixture.left, level: .overview))
    }

    @Test func anAgentWithoutACanvasOpensNothing() throws {
        let fixture = try makeFixture()
        fixture.sample([.left: .codex, .right: .antigravity])
        #expect(fixture.session.canvas == nil)

        let (store, session) = try attached()
        store.applyRemoteAgent(PresentationAgent(name: "codex", pane: "right"), forSession: session.id)
        #expect(session.canvas == nil)
    }

    @Test func theAgentEndingShowsTheTerminal() throws {
        let fixture = try makeFixture()
        fixture.sample([.right: nil])
        fixture.sample([.right: .claude])
        #expect(fixture.session.canvas != nil)

        fixture.sample([.right: nil])

        #expect(fixture.session.canvas == nil)
    }

    @Test func aFocusChangeBetweenTwoClaudesKeepsTheCanvas() throws {
        let fixture = try makeFixture()
        fixture.sample([.left: .claude, .right: .claude])
        fixture.view(.canvas)
        #expect(fixture.session.canvasPane == .right)

        fixture.sample([.left: .claude, .right: .claude], focused: .left)

        #expect(fixture.session.canvasPane == .right)
        #expect(fixture.session.agentPane == .left)
        #expect(fixture.view(.canvas, level: .overview, pane: .right) == .success(SessionCanvas(pane: fixture.right, level: .overview)))
        #expect(fixture.view(.toggle, pane: .right) == .success(nil))
    }

    @Test func anEndedAttachedRowDropsItsCanvas() throws {
        let store = makeStore()
        let row = try addAttachedRow(to: store, workspace: store.addWorkspace(name: "work").id)
        row.canvas = SessionCanvas(pane: row.paneIdentity, awaitingAgent: true)

        store.endAttachedRow(row.id)

        #expect(row.canvas == nil)
    }

    @Test func aParentRespawnDropsACanvasOnItsSplit() throws {
        let store = makeStore()
        let parent = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/tmp"))
        _ = try store.addCompanion(to: parent.id).get()
        parent.surface = SpySurface()
        parent.splitPaneIdentity = UUID()
        parent.hasSplit = true
        parent.canvas = SessionCanvas(pane: try #require(parent.splitPaneIdentity))

        #expect(store.closePrimaryPane(parent.id) == .respawned)

        #expect(parent.canvas == nil)
    }

    @Test func aRestoredCanvasClearsWhenTheFirstSampleFindsNoAgent() throws {
        let fixture = try makeFixture()
        fixture.session.canvas = SessionCanvas(pane: fixture.left, awaitingAgent: true)
        #expect(fixture.session.runningAgent == nil)

        fixture.sample([.left: nil], focused: .left)

        #expect(fixture.session.canvas == nil)
    }

    @Test func aRestoredCanvasMovesToThePaneTheAgentIsSampledIn() throws {
        let fixture = try makeFixture()
        fixture.session.canvas = SessionCanvas(pane: fixture.left, level: .overview, awaitingAgent: true)

        fixture.sample([.left: nil, .right: .claude])

        #expect(fixture.session.canvas == SessionCanvas(pane: fixture.right, level: .overview, awaitingAgent: false))
    }

    @Test func theCanvasFollowsItsPaneThroughASwap() throws {
        let fixture = try makeFixture()
        fixture.sample([.right: .claude])
        fixture.view(.canvas)

        #expect(fixture.store.swapPanes(fixture.session.id) == nil)

        #expect(fixture.session.canvasPane == .left)
    }

    @Test func promotionKeepsTheSurvivorsCanvas() throws {
        let fixture = try makeFixture()
        fixture.sample([.right: .claude])
        fixture.view(.canvas)
        let survivor = fixture.right

        fixture.store.closePrimaryPane(fixture.session.id)

        #expect(fixture.session.canvas?.pane == survivor)
        #expect(fixture.session.canvasPane == .left)
    }

    @Test func closingTheCanvasPaneDropsTheCanvas() throws {
        let split = try makeFixture()
        split.sample([.right: .claude])
        split.view(.canvas)
        split.store.closeSplit(split.session.id)
        #expect(split.session.canvas == nil)

        let primary = try makeFixture()
        primary.sample([.left: .claude], focused: .left)
        primary.view(.canvas)
        primary.store.closePrimaryPane(primary.session.id)
        #expect(primary.session.canvas == nil)
    }

    @Test func theCanvasOwnsKeysOnlyWhenNothingCoversIt() throws {
        let fixture = try makeFixture()
        let session = fixture.session
        fixture.sample([.right: .claude])
        fixture.view(.canvas)
        #expect(session.canvasOwnsKeys)
        #expect(session.visibleCover == .focusedPane)

        session.scratchActive = true
        #expect(!session.canvasOwnsKeys)
        #expect(session.visibleCover == nil)
        session.scratchActive = false

        #expect(fixture.store.openOverlay(session.id, command: "less"))
        #expect(!session.canvasOwnsKeys)
        #expect(session.visibleCover == .session)
        fixture.store.closeOverlay(session.id)

        #expect(fixture.store.openPaneOverlay(session.id, pane: .right, command: "htop") == nil)
        #expect(!session.canvasOwnsKeys)
        #expect(session.visibleCover == .focusedPane)
        fixture.store.closePaneOverlay(session.id, pane: .right)

        session.splitFocused = false
        #expect(!session.canvasOwnsKeys)
        #expect(session.visibleCover == nil)
    }

    @Test func theLeadCoverKeepsTheKeysForThePanesTerminal() throws {
        let fixture = try makeFixture()
        let session = fixture.session
        fixture.sample([.right: .claude])
        fixture.view(.canvas)
        let pane = try #require(session.splitPaneIdentity)
        defer { ZmxLeadBook.shared.forget(pane: pane) }

        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n", claim: true), pane: pane)
        _ = ZmxLeadBook.shared.apply(try #require(ZmxLeadNotice(title: "zmx-role;n:follower:1")), pane: pane)
        #expect(!session.canvasOwnsKeys)
        #expect(session.focusTarget(wantSplit: true) === session.splitSurface)

        ZmxLeadBook.shared.forget(pane: pane)
        #expect(session.canvasOwnsKeys)
        #expect(session.focusTarget(wantSplit: true) == nil)
    }

    @Test func theHiddenTerminalIsNeverAFocusTarget() throws {
        let fixture = try makeFixture()
        let session = fixture.session
        fixture.sample([.right: .claude])
        fixture.view(.canvas)

        #expect(session.topmostSurface == nil)
        #expect(session.focusTarget(wantSplit: true) == nil)
        #expect(session.focusTarget(wantSplit: false) === session.surface)
        #expect(session.onScreenSurface === session.splitSurface)

        #expect(fixture.store.openPaneOverlay(session.id, pane: .right, command: "htop") == nil)
        session.rightOverlaySurface = SpySurface(paneToken: "overlay-right")
        #expect(session.topmostSurface === session.rightOverlaySurface)
        #expect(session.focusTarget(wantSplit: true) === session.rightOverlaySurface)
    }

    private func attached() throws -> (AppStore, Session) {
        let store = makeStore()
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/tmp",
                                                    remoteHost: "buildbox"))
        store.toggleSplit(session.id)
        store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: [:], presentationVersion: 1),
                         forSession: session.id)
        return (store, session)
    }

    @Test func aRemoteAgentFrameSettlesARestoredCanvas() throws {
        let (store, session) = try attached()
        let right = try #require(session.splitPaneIdentity)
        session.canvas = SessionCanvas(pane: session.paneIdentity, awaitingAgent: true)

        store.applyRemoteAgent(PresentationAgent(name: "claude", pane: "right"), forSession: session.id)
        #expect(session.canvas == SessionCanvas(pane: right))

        store.applyRemoteAgent(PresentationAgent(name: "claude", pane: "left"), forSession: session.id)
        #expect(session.canvas == SessionCanvas(pane: right))

        store.applyRemoteAgent(nil, forSession: session.id)
        #expect(session.canvas == nil)
    }

    @Test func aLostRemoteLinkKeepsTheCanvasWaiting() throws {
        let (store, session) = try attached()
        let claude = PresentationAgent(name: "claude", pane: "right")
        store.applyRemoteAgent(claude, forSession: session.id)
        let shown = try #require(try store.applyView(.canvas, level: .overview, pane: nil, forSession: session.id).get())

        store.applyRemoteAgentLost(forSession: session.id)
        #expect(session.canvas == SessionCanvas(pane: shown.pane, level: .overview, awaitingAgent: true))
        #expect(session.runningAgent == nil)

        store.applyRemoteAgent(claude, forSession: session.id)
        #expect(session.canvas == shown)

        store.applyRemoteAgentLost(forSession: session.id)
        store.applyRemoteAgent(nil, forSession: session.id)
        #expect(session.canvas == nil)
    }

    @Test func anOriginsPaneReportDecidesTheRemoteCanvas() throws {
        let (store, session) = try attached()
        let both = ["left": "claude", "right": "claude"]
        store.applyRemoteAgent(PresentationAgent(name: "claude", pane: "right", panes: both), forSession: session.id)
        store.applyView(.canvas, level: nil, pane: nil, forSession: session.id)

        store.applyRemoteAgent(PresentationAgent(name: "codex", pane: "left", panes: ["left": "codex", "right": "claude"]),
                               forSession: session.id)
        #expect(session.canvasPane == .right)

        store.applyRemoteAgent(PresentationAgent(name: "codex", pane: "left", panes: ["left": "codex"]), forSession: session.id)
        #expect(session.canvas == nil)
    }

    @Test func theOriginReportsEveryPanesAgentWhenOneChanges() throws {
        let fixture = try makeFixture()
        let hub = PresentationHub(staleTimeout: 30)
        fixture.store.presentationHub = hub
        let sink = AgentSink()
        try hub.subscribe(session: fixture.session.id, hello: PresentationHello(version: 1, kinds: [], mode: .mirror),
                          sink: sink) { fixture.store.presentationSnapshot(forSession: fixture.session.id) }
        fixture.sample([.left: .claude, .right: .claude], focused: .left)

        fixture.sample([.left: .claude, .right: nil], focused: .left)

        let leftOnly = PresentationAgent(name: "claude", pane: "left", panes: ["left": "claude"])
        #expect(sink.agents == [PresentationAgent(name: "claude", pane: "left", panes: ["left": "claude", "right": "claude"]), leftOnly])
        #expect(fixture.store.presentationSnapshot(forSession: fixture.session.id).agent == leftOnly)
    }

    @Test func aSwapMovesEachPanesReportedAgent() throws {
        let fixture = try makeFixture()
        fixture.sample([.left: .claude, .right: .codex], focused: .left)

        #expect(fixture.store.swapPanes(fixture.session.id) == nil)

        let panes = fixture.store.presentationSnapshot(forSession: fixture.session.id).agent?.panes
        #expect(panes == ["left": "codex", "right": "claude"])
    }

    private final class AgentSink: PresentationSink {
        var agents: [PresentationAgent?] = []
        func offer(_ frame: PresentationFrame) -> Bool {
            if case .agent(let agent) = frame.body { agents.append(agent) }
            return true
        }
        func close(_ reason: PresentationHub.CloseReason) {}
    }

    @Test func aSampleWithoutTheCanvasPaneSettlesNothing() throws {
        let fixture = try makeFixture()
        let restored = SessionCanvas(pane: fixture.right, awaitingAgent: true)
        fixture.session.canvas = restored

        fixture.sample([:])
        fixture.sample([.left: nil], focused: .left)

        #expect(fixture.session.canvas == restored)
    }
}
