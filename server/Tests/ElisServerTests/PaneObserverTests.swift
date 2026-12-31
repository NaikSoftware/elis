import Foundation
import Testing
@testable import ElisServerKit
import ElisCore

@MainActor
struct PaneObserverTests {
    private let harness: ServerHarness
    private let observer: PaneObserver
    private let directories = DirectoryBox()
    private let probes = ProbeBox()
    private let claudeDirectory: String

    init() throws {
        harness = try ServerHarness()
        let (directories, probes) = (directories, probes)
        observer = PaneObserver(store: harness.store, panes: harness.panes, cwd: { directories.value[$0] },
                                agentProbe: { probes.value[$0] })
        claudeDirectory = (harness.scratch.root as NSString).appendingPathComponent("claude")
        observer.claudeDirectory = claudeDirectory
    }

    final class DirectoryBox: @unchecked Sendable {
        var value: [Int32: String] = [:]
    }

    final class ProbeBox: @unchecked Sendable {
        var value: [Int32: AgentPaneProbe] = [:]
    }

    private func session(split: Bool = false) throws -> Session {
        let reply = harness.actions.createSession(ControlSessionCreateOptions(window: nil, cwd: "/tmp", workspace: nil,
                                                                              workspaceName: nil, createWorkspace: nil,
                                                                              command: nil, wait: nil, name: nil, after: nil,
                                                                              before: nil, noSelect: false))
        let session = try harness.session(reply)
        if split { _ = harness.actions.splitSession(session.id.uuidString, window: nil, mode: "on") }
        return session
    }

    private func record(_ identity: UUID, pid: Int32 = 100) -> ZmxSessionRecord {
        ZmxSessionRecord(name: ZmxSupport.daemonName(for: identity), clients: 0, leaderPID: pid)
    }

    private func exited(_ identity: UUID) {
        FileManager.default.createFile(atPath: harness.panes.exitRecord(identity), contents: Data("exited\n".utf8))
    }

    private var later: Date { Date().addingTimeInterval(1) }

    private func runClaude(in session: Session) throws {
        let sessions = (claudeDirectory as NSString).appendingPathComponent("sessions")
        try FileManager.default.createDirectory(atPath: sessions, withIntermediateDirectories: true)
        try Data(#"{"sessionId":"s1"}"#.utf8).write(to: URL(fileURLWithPath: (sessions as NSString).appendingPathComponent("42.json")))
        probes.value[100] = AgentPaneProbe(pid: 42, argv: ["claude"])
        observer.apply([record(session.paneIdentity)], listedAt: later)
    }

    @Test func observerRecordsClaudeAndItsSession() throws {
        let session = try session()

        try runClaude(in: session)

        #expect(session.runningAgent == .claude)
        #expect(session.agentPane == .left)
        #expect(session.agentSessionID == "s1")
    }

    @Test func observerBatchesCodexSessionsIndependently() throws {
        let first = try session()
        let second = try session()
        let third = try session()
        let id1 = "01a2c99e-a44b-7c22-8170-ac632bb994ff"
        let id2 = "01a2c9a1-ca67-7843-b761-965d055a64fe"
        observer.codexDirectory = (harness.scratch.root as NSString).appendingPathComponent("codex-empty")
        probes.value[101] = AgentPaneProbe(pid: 999901, argv: ["codex", "resume", id1])
        probes.value[102] = AgentPaneProbe(pid: 999902, argv: ["codex", "resume", id2])
        probes.value[103] = AgentPaneProbe(pid: 999903, argv: ["codex"])

        observer.apply([
            record(first.paneIdentity, pid: 101),
            record(second.paneIdentity, pid: 102),
            record(third.paneIdentity, pid: 103),
        ], listedAt: later)

        #expect(first.runningAgent == .codex)
        #expect(first.agentSessionID == id1)
        #expect(second.runningAgent == .codex)
        #expect(second.agentSessionID == id2)
        #expect(third.runningAgent == .codex)
        #expect(third.agentSessionID == nil)
    }

    @Test func observerClearsAgentWhenProbeShowsAShell() throws {
        let session = try session()
        try runClaude(in: session)

        probes.value[100] = AgentPaneProbe(pid: 100, argv: ["-bash"])
        observer.apply([record(session.paneIdentity)], listedAt: later)

        #expect(session.runningAgent == nil)
        #expect(session.agentPane == nil)
    }

    @Test func serverTreeCarriesAgentFields() throws {
        let session = try session()

        try runClaude(in: session)

        let tree = try #require(harness.actions.controlTree(window: nil).result?.tree)
        let node = try #require(tree.workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString })
        let json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(node)) as? [String: Any])
        #expect(json["agent"] as? String == "claude")
        #expect(json["agentSessionId"] as? String == "s1")
        #expect(json["agentPane"] as? String == "left")
    }

    private final class FrameSink: PresentationSink {
        var bodies: [PresentationFrame.Body] = []
        func offer(_ frame: PresentationFrame) -> Bool {
            bodies.append(frame.body)
            return true
        }
        func close(_: PresentationHub.CloseReason) {}
    }

    @Test func serverPublishesAgentToPresenters() throws {
        let session = try session()
        let sink = FrameSink()
        let hub = try #require(harness.store.presentationHub)
        _ = try hub.subscribe(session: session.id, hello: PresentationHello(version: PresentationCodec.version,
                                                                            kinds: PresentationHub.supportedKinds, mode: .mirror),
                              sink: sink) { harness.store.presentationSnapshot(forSession: session.id) }

        try runClaude(in: session)

        #expect(sink.bodies.contains(.agent(PresentationAgent(name: "claude", pane: "left"))))
        #expect(sink.bodies.contains(.agentSession("s1")))
    }

    @Test func aPageRowOutlivesListingsThatNameNoDaemonOfIt() async throws {
        let anchor = try session()
        var args = ControlArgs()
        args.url = "https://example.com/"
        let reply = await harness.actions.serve(ControlRequest(cmd: .sessionPage, target: anchor.id.uuidString, args: args))
        let row = try harness.session(reply)

        observer.apply([record(anchor.paneIdentity)], listedAt: later)
        observer.apply([], listedAt: later)

        #expect(harness.store.session(withID: row.id) === row)
        #expect(!row.ended)
        #expect(row.htmlOverlay != nil)
        #expect(row.daemonBackedPanes.isEmpty)
    }

    @Test func listedPanesAreAdoptedAfterARestart() throws {
        let session = try session(split: true)
        let split = try #require(session.splitPaneIdentity)
        session.daemonBackedPanes.removeAll()

        observer.apply([record(session.paneIdentity), record(split)], listedAt: later)

        #expect(session.daemonBackedPanes == [session.paneIdentity, split])
    }

    @Test func aRestartWithTheLeftPaneGoneAdoptsAndPromotesTheLiveSplit() throws {
        let session = try session(split: true)
        let split = try #require(session.splitPaneIdentity)
        session.daemonBackedPanes.removeAll()

        observer.apply([record(split)], listedAt: later)

        #expect(harness.store.session(withID: session.id) != nil)
        #expect(session.paneIdentity == split)
        #expect(!session.hasSplit)
        #expect(session.daemonBackedPanes == [split])
        #expect(!session.ended)
    }

    @Test func aPaneZmxCouldNotProbeStaysWhileAnAbsentOneSettles() throws {
        let busy = try session(), lost = try session()
        let listing = "name=\(ZmxSupport.daemonName(for: busy.paneIdentity))\terr=Timeout\tstatus=unreachable\n"

        observer.apply(try ZmxListParser.parse(listing), listedAt: later)

        #expect(!busy.ended)
        #expect(busy.daemonBackedPanes == [busy.paneIdentity])
        #expect(lost.ended)
    }

    @Test func aLostLastPaneLeavesTheSessionEnded() throws {
        let session = try session()

        observer.apply([], listedAt: later)

        #expect(harness.store.session(withID: session.id) != nil)
        #expect(session.ended)
        #expect(session.daemonBackedPanes.isEmpty)
        let node = harness.store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }
        #expect(node?.ended == true)
        #expect(harness.store.snapshot().workspaces.flatMap(\.sessions).first { $0.id == session.id }?.ended == true)
    }

    @Test func anExitedLastPaneClosesTheSessionAndUsesItsRecord() throws {
        let session = try session()
        exited(session.paneIdentity)

        observer.apply([], listedAt: later)

        #expect(harness.store.session(withID: session.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: harness.panes.exitRecord(session.paneIdentity)))
    }

    @Test func aParentWithCompanionsRespawnsItsExitedShell() async throws {
        let parent = try session()
        let companion = try harness.session(await harness.actions.createCompanion(parent.id.uuidString,
                                                                                 options: CompanionOptions(), window: nil))
        exited(parent.paneIdentity)
        let launches = harness.runner.launches.count

        observer.apply([record(companion.paneIdentity)], listedAt: later)

        #expect(harness.store.session(withID: parent.id) != nil)
        #expect(harness.runner.launches.count == launches + 1)
        #expect(harness.runner.launches.last?.name == ZmxSupport.daemonName(for: parent.paneIdentity))
        #expect(parent.daemonBackedPanes == [parent.paneIdentity])
    }

    @Test func aLostSplitCollapsesToTheLivePrimary() throws {
        let session = try session(split: true)
        let primary = session.paneIdentity

        observer.apply([record(primary)], listedAt: later)

        #expect(session.paneIdentity == primary)
        #expect(!session.hasSplit)
        #expect(session.daemonBackedPanes == [primary])
    }

    @Test func aMixedExitAndLossEndsTheSession() throws {
        let session = try session(split: true)
        exited(session.paneIdentity)

        observer.apply([], listedAt: later)

        #expect(session.ended)
    }

    @Test func aPaneStartedAfterTheListingBeganIsLeftAlone() throws {
        let listedAt = Date()
        let session = try session()

        observer.apply([], listedAt: listedAt)

        #expect(!session.ended)
        #expect(session.daemonBackedPanes == [session.paneIdentity])
    }

    @Test func aFailedListingChangesNothing() async throws {
        let session = try session()
        harness.runner.records = nil

        await observer.tick()

        #expect(!session.ended)
        #expect(session.daemonBackedPanes == [session.paneIdentity])
    }

    @Test func anEndedSessionIsSkippedAndCannotGrowASplit() throws {
        let session = try session()
        observer.apply([], listedAt: later)

        observer.apply([record(session.paneIdentity)], listedAt: later)

        #expect(session.daemonBackedPanes.isEmpty)
        #expect(harness.actions.splitSession(session.id.uuidString, window: nil, mode: "on")
            == ControlResponse(ok: false, error: "session has ended"))
        #expect(harness.actions.closeSession(session.id.uuidString, window: nil).ok)
        #expect(harness.store.session(withID: session.id) == nil)
    }

    @Test func eachPaneTakesTheDirectoryItsForegroundProcessIsIn() throws {
        let session = try session(split: true)
        let split = try #require(session.splitPaneIdentity)
        directories.value = [100: "/srv/app", 200: "/var/log"]

        observer.apply([record(session.paneIdentity, pid: 100), record(split, pid: 200)], listedAt: later)

        #expect(session.currentCwd == "/srv/app")
        #expect(session.splitCwd == "/var/log")
    }

    private func scratch(_ session: Session) throws -> UUID {
        _ = harness.actions.scratchSession(session.id.uuidString, window: nil, mode: "on", command: nil)
        return try #require(session.scratchDaemon?.identity)
    }

    private func scratchRecord(_ identity: UUID) -> ZmxSessionRecord {
        ZmxSessionRecord(name: ZmxSupport.scratchDaemonName(for: identity), clients: 0, leaderPID: 200)
    }

    @Test func aScratchTakesTheDirectoryItsForegroundProcessIsIn() throws {
        let session = try session()
        let identity = try scratch(session)
        directories.value = [100: "/srv/app", 200: "/srv/app/logs"]

        observer.apply([record(session.paneIdentity, pid: 100), scratchRecord(identity)], listedAt: later)

        #expect(session.cwd(for: .scratch) == "/srv/app/logs")
        #expect(session.currentCwd == "/srv/app")
    }

    @Test func aScratchWhoseDaemonIsGoneIsClearedAndItsPanesStay() throws {
        let session = try session()
        _ = try scratch(session)

        observer.apply([record(session.paneIdentity)], listedAt: later)

        #expect(session.scratchDaemon == nil)
        #expect(session.daemonBackedPanes == [session.paneIdentity])
        #expect(!session.ended)
    }

    @Test func aListedScratchStaysAndIsNeverAdoptedAsAPane() throws {
        let session = try session()
        let identity = try scratch(session)

        observer.apply([record(session.paneIdentity), scratchRecord(identity)], listedAt: later)

        #expect(session.scratchDaemon?.identity == identity)
        #expect(session.daemonBackedPanes == [session.paneIdentity])
    }

    @Test(arguments: [(StatusPane.scratch, AgentStatus.idle), (.right, .blocked)])
    func aGoneScratchClearsOnlyAStatusItOwned(owner: StatusPane, after: AgentStatus) throws {
        let session = try session(split: true)
        _ = try scratch(session)
        harness.store.setAgentIndicator(AgentIndicator(status: .blocked, statusPane: owner), forSession: session.id)
        let split = try #require(session.splitPaneIdentity)

        observer.apply([record(session.paneIdentity), record(split)], listedAt: later)

        #expect(session.scratchDaemon == nil)
        #expect(session.agentIndicator.status == after)
    }

    @Test func aScratchNoSessionOwnsIsEndedAtAnyListing() throws {
        let session = try session()
        let leftover = ZmxSupport.scratchDaemonName(for: UUID())
        let listing = [record(session.paneIdentity), ZmxSessionRecord(name: leftover, clients: 0, leaderPID: 300)]
        harness.runner.killFails = true

        observer.apply(listing, listedAt: later)
        harness.runner.killFails = false
        observer.apply(listing, listedAt: later)

        #expect(harness.runner.kills == [leftover, leftover])
        #expect(session.daemonBackedPanes == [session.paneIdentity])
    }

    @Test func theLastPaneLostLeavesTheSessionEndedWithItsScratchRunning() throws {
        let session = try session()
        let identity = try scratch(session)

        observer.apply([scratchRecord(identity)], listedAt: later)

        #expect(session.ended)
        #expect(session.scratchDaemon?.identity == identity)

        directories.value = [200: "/srv/app/logs"]
        observer.apply([scratchRecord(identity)], listedAt: later)

        #expect(harness.store.forwardedClickPane(session.id, pane: identity)?.cwd == "/srv/app/logs")

        observer.apply([], listedAt: later)

        #expect(session.scratchDaemon == nil)
    }

    @Test(arguments: [
        ("1234 (zsh) S 1 1234 1234 34816 5678 4194560", Int32(5678)),
        ("1234 (my prog) R 1 1234 1234 34816 99 0", Int32(99)),
        ("1234 (sh) S 1 1234 1234 0 -1 0", nil),
    ] as [(String, Int32?)])
    func theForegroundGroupIsReadPastTheCommandName(stat: String, group: Int32?) {
        #expect(ProcCwd.parseForegroundGroup(stat) == group)
    }

    @Test func aListingRecordsEachListedPanesLeader() throws {
        let session = try session(split: true)
        let split = try #require(session.splitPaneIdentity)

        observer.apply([record(session.paneIdentity, pid: 100), record(split, pid: 200)], listedAt: later)
        #expect(harness.panes.leaders == [session.paneIdentity: 100, split: 200])

        observer.apply([record(session.paneIdentity, pid: 300)], listedAt: Date().addingTimeInterval(-60))
        #expect(harness.panes.leaders == [session.paneIdentity: 300])
    }

    @Test func cmdlineSplitsOnNulAndDropsTheTrailingOne() {
        #expect(ProcForeground.parseCmdline(Data("vim\u{0}notes.md\u{0}".utf8)) == ["vim", "notes.md"])
        #expect(ProcForeground.parseCmdline(Data("-zsh\u{0}".utf8)) == ["-zsh"])
        #expect(ProcForeground.parseCmdline(Data("sh\u{0}\u{0}x\u{0}".utf8)) == ["sh", "", "x"])
        #expect(ProcForeground.parseCmdline(Data()) == nil)
    }

    @Test func aKilledStandalonePaneClosesItsSession() throws {
        let session = try session()

        observer.settleExited(session, identity: session.paneIdentity)

        #expect(harness.store.session(withID: session.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: harness.panes.exitRecord(session.paneIdentity)))
    }

    @Test func aKilledParentWithACompanionRespawns() async throws {
        let parent = try session()
        let reply = await harness.actions.createCompanion(parent.id.uuidString, options: CompanionOptions(), window: nil)
        let companion = try harness.session(reply)
        let launches = harness.runner.launches.count

        observer.settleExited(parent, identity: parent.paneIdentity)

        #expect(harness.store.session(withID: parent.id) === parent)
        #expect(!parent.ended)
        #expect(harness.runner.launches.count == launches + 1)
        #expect(harness.runner.launches.last?.name == ZmxSupport.daemonName(for: parent.paneIdentity))
        #expect(harness.store.session(withID: companion.id)?.parentID == parent.id)
    }

    @Test func aKilledCompanionCloses() async throws {
        let parent = try session()
        let companion = try harness.session(await harness.actions.createCompanion(parent.id.uuidString, options: CompanionOptions(),
                                                                                  window: nil))

        observer.settleExited(companion, identity: companion.paneIdentity)

        #expect(harness.store.session(withID: companion.id) == nil)
        #expect(harness.store.session(withID: parent.id) === parent)
    }

    @Test func aPaneBeingRestartedIsNotSettledByAListingWithoutIt() throws {
        let session = try session()
        harness.panes.restarting.insert(session.paneIdentity)

        observer.apply([], listedAt: later)

        #expect(!session.ended)
        #expect(session.daemonBackedPanes.contains(session.paneIdentity))
    }
}
