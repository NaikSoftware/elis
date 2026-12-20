import Foundation
import Testing
@testable import ElisCore

@MainActor
struct CodexTerminalStatusTests {
    private let spinner = "\u{280B} Create x.txt file | work"
    private let otherFrame = "\u{2819} Create x.txt file | work"

    @Test(arguments: [
        ("\u{280B} work", CodexTerminalState.working),
        ("[ ! ] Action Required | Create x.txt file | work", .blocked),
        ("[ . ] Action Required | Create x.txt file | work", .blocked),
        ("Create x.txt file | work", .ready),
        ("\u{2733} Claude Code", .ready),
        ("", .ready),
    ])
    func titleState(title: String, state: CodexTerminalState) {
        #expect(CodexTerminalState(title: title) == state)
    }

    @Test(arguments: [
        ("state=idle:app=codex", CodexTerminalState.idle),
        ("state=working:app=codex", .working),
        ("state=blocked:app=codex:kind=permission", .blocked),
        ("app=codex:kind=question:state=blocked", .blocked),
        ("state=done:app=codex", .done),
        ("state=error:app=codex", .blocked),
        ("state=clear:app=codex", .idle),
    ])
    func programStatus(body: String, state: CodexTerminalState) {
        #expect(CodexTerminalState(programStatus: body) == state)
    }

    @Test(arguments: [
        "?", "state=working", "state=working:app=claude", "state=working:app=codex-cli",
        "state=done:app=codex:id=worker", "app=codex", "state=future:app=codex", "broken:state=working:app=codex",
        "state=done:state=working:app=codex", "app=other:app=codex:state=done",
    ])
    func ignoresOtherReports(_ body: String) {
        #expect(CodexTerminalState(programStatus: body) == nil)
    }

    @Test func nativeReportsHandleMissedStartsAndCancellation() {
        #expect(CodexTerminalState.done.status(after: nil) == AgentIndicator(status: .completed, autoReset: true))
        #expect(CodexTerminalState.idle.status(after: .working) == AgentIndicator())
        #expect(CodexTerminalState.idle.status(after: .blocked) == AgentIndicator())
        #expect(CodexTerminalState.idle.status(after: .done) == nil)
        #expect(CodexTerminalState.idle.status(after: nil) == nil)
        #expect(CodexTerminalState.done.status(after: .done) == nil)
    }

    private func codexSession(pane: StatusPane = .left) throws -> (AppStore, Session) {
        let store = makeStore()
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/repo"))
        if pane == .right { store.toggleSplit(session.id) }
        store.applyAgentSamples([AgentPaneSample(pane: pane, agent: .codex, claudeSessionJSON: nil)], focused: pane,
                                forSession: session.id)
        return (store, session)
    }

    private func submit(_ store: AppStore, _ session: Session, pane: StatusPane = .left) {
        store.clearStatus(by: .submit, pane: pane, reset: .firstKey, forSession: session.id)
    }

    @Test func aTurnReportsActiveBlockedThenCompleted() throws {
        let (store, session) = try codexSession()
        submit(store, session)

        store.applyTerminalTitle(spinner, pane: .left, forSession: session.id)
        #expect(session.agentIndicator == AgentIndicator(status: .active, blink: true, statusPane: .left))
        store.applyTerminalTitle("[ ! ] Action Required | Create x.txt file | work", pane: .left, forSession: session.id)
        #expect(session.agentIndicator.status == .blocked)
        store.applyTerminalTitle("Create x.txt file | work", pane: .left, forSession: session.id)
        #expect(session.agentIndicator == AgentIndicator(status: .completed, autoReset: true, statusPane: .left))
    }

    @Test func spinnerFramesWriteOnce() throws {
        let (store, session) = try codexSession()
        submit(store, session)
        store.applyTerminalTitle(spinner, pane: .left, forSession: session.id)
        let stamp = session.statusChangedAt

        store.applyTerminalTitle(otherFrame, pane: .left, forSession: session.id)

        #expect(session.statusChangedAt == stamp)
    }

    @Test func bootingBeforeTheFirstPromptReportsNothing() throws {
        let (store, session) = try codexSession()

        store.applyTerminalTitle("\u{280B} work", pane: .left, forSession: session.id)
        store.applyTerminalTitle("work", pane: .left, forSession: session.id)

        #expect(session.agentIndicator.status == .idle)
    }

    @Test func aPromptOnReattachNeedsNoLocalSubmit() throws {
        let (store, session) = try codexSession()
        store.applyTerminalTitle("[ . ] Action Required | work", pane: .left, forSession: session.id)
        #expect(session.agentIndicator.status == .blocked)
        store.applyTerminalTitle(spinner, pane: .left, forSession: session.id)
        #expect(session.agentIndicator.status == .active)
    }

    @Test func aLivePaneCanRejoinAnOngoingTurn() throws {
        let store = makeStore()
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "w").id, cwd: "/repo"))
        let samples = [AgentPaneSample(pane: .left, agent: .codex, claudeSessionJSON: nil)]
        store.applyAgentSamples(samples, focused: .left, forSession: session.id) { _ in
            "• Working (4s • esc to interrupt)\n\n› Ask Codex to do anything"
        }
        #expect(session.agentIndicator.status == .active)
        store.applyAgentSamples(samples, focused: .left, forSession: session.id) { _ in
            Issue.record("A later sample should not re-read the screen")
            return nil
        }
        store.applyTerminalTitle("work", pane: .left, forSession: session.id)
        #expect(session.agentIndicator.status == .completed)
        #expect(CodexTerminalState(restoredScreen: "  Press enter to confirm or esc to cancel  ") == .blocked)
        #expect(CodexTerminalState(restoredScreen: "tab to add notes | enter to submit answer | esc to interrupt") == .blocked)
        #expect(CodexTerminalState(restoredScreen: "Other thread │ ◦ Working (3s • esc to interrupt)") == .working)
        #expect(CodexTerminalState(restoredScreen: "⠧ Reviewing (2m 44s · esc to interrupt)") == .working)
        #expect(CodexTerminalState(restoredScreen: "› Explain esc to interrupt") == nil)
        #expect(CodexTerminalState(restoredScreen: "• The shortcut (esc to interrupt) stops the task.") == nil)
        #expect(CodexTerminalState(restoredScreen: "Press enter to confirm" + String(repeating: "\n", count: 12)) == nil)
    }

    @Test(arguments: [
        "• Running long-lived task (1h 22m 13s • esc to interrupt) · 2 background terminals running · /ps to view · /clean to stop",
        "• Checking (1m 56s • esc to interrupt) · 1 background terminal running · /ps to view · /clean to stop",
        "Thread │ ◦ Working (21s · esc to interrupt) · tab to queue",
    ])
    func liveTurnWithTrailingHints(_ row: String) {
        let screen = row + "\n\n› Ask Codex to do anything\n\n  ? for shortcuts"
        #expect(CodexTerminalState(restoredScreen: screen) == .working)
    }

    @Test func aPaneWithoutCodexIgnoresItsTitle() throws {
        let store = makeStore()
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/repo"))
        submit(store, session)

        store.applyTerminalTitle(spinner, pane: .left, forSession: session.id)

        #expect(session.agentIndicator.status == .idle)
    }

    @Test func aHookWriteHandsThePaneToTheHooks() throws {
        let (store, session) = try codexSession()
        submit(store, session)
        store.applyControlStatus(AgentIndicator(status: .blocked, statusPane: .left), forSession: session.id)

        store.applyTerminalTitle(spinner, pane: .left, forSession: session.id)
        store.applyTerminalTitle("Create x.txt file | work", pane: .left, forSession: session.id)

        #expect(session.agentIndicator.status == .blocked)
    }

    @Test func codexLeavingMidTurnEndsItsStatus() throws {
        let (store, session) = try codexSession()
        submit(store, session)
        store.applyTerminalTitle(spinner, pane: .left, forSession: session.id)

        store.applyAgentSamples([AgentPaneSample(pane: .left, agent: nil, claudeSessionJSON: nil)], focused: .left,
                                forSession: session.id)
        store.applyTerminalTitle("~/repo", pane: .left, forSession: session.id)

        #expect(session.agentIndicator.status == .idle)
    }

    @Test func codexLeavingAfterItsTurnKeepsCompleted() throws {
        let (store, session) = try codexSession()
        submit(store, session)
        store.applyTerminalTitle(spinner, pane: .left, forSession: session.id)
        store.applyTerminalTitle("work", pane: .left, forSession: session.id)

        store.applyAgentSamples([AgentPaneSample(pane: .left, agent: nil, claudeSessionJSON: nil)], focused: .left,
                                forSession: session.id)

        #expect(session.agentIndicator.status == .completed)
    }

    @Test func theSplitPaneReportsAsRight() throws {
        let (store, session) = try codexSession(pane: .right)
        submit(store, session, pane: .right)

        store.applyTerminalTitle(spinner, pane: .right, forSession: session.id)
        store.applyTerminalTitle(spinner, pane: .left, forSession: session.id)

        #expect(session.agentIndicator == AgentIndicator(status: .active, blink: true, statusPane: .right))
    }
}
