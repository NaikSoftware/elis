import Foundation
import Testing
@testable import ElisCore

@MainActor
struct AgentRenameTests {
    @Test(arguments: [SessionLauncher.claude, .codex, .opencode, .antigravity])
    func everyCodingAgentFormatsRenameSlashCommand(agent: SessionLauncher) {
        #expect(agent.renameCommand(for: "  fix auth\nrm -rf / ") == "/rename fix authrm -rf /\n")
        #expect(agent.renameCommand(for: "   ") == nil)
        #expect(agent.renameCommand(for: "\u{07}\n") == nil)
    }

    @Test func terminalLauncherHasNoRenameCommand() {
        #expect(SessionLauncher.terminal.renameCommand(for: "build") == nil)
    }

    @Test func renameSessionForAgentTargetsRunningAgentPane() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))

        // Plain shell: renames session without emitting an agent command.
        #expect(store.renameSessionForAgent(session.id, to: "shell") == nil)
        #expect(session.customName == "shell")

        // Agent on right split pane receives /rename there.
        store.setRunningAgent(.claude, pane: .right, forSession: session.id)
        #expect(store.renameSessionForAgent(session.id, to: "  fix login  ") == AgentRenameInput(pane: .right, text: "/rename fix login\n"))
        #expect(session.customName == "fix login")

        // Unchanged name is a no-op.
        #expect(store.renameSessionForAgent(session.id, to: "fix login") == nil)

        // Blank clears customName without sending a bare /rename.
        #expect(store.renameSessionForAgent(session.id, to: "   ") == nil)
        #expect(session.customName == nil)
    }

    @Test func blockedAgentPaneSkipsMirroringWhileStillRenamingSession() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        store.setRunningAgent(.antigravity, pane: .left, forSession: session.id)
        store.setAgentIndicator(AgentIndicator(status: .blocked, statusPane: .left), forSession: session.id)

        #expect(store.renameSessionForAgent(session.id, to: "blocked-rename") == nil)
        #expect(session.customName == "blocked-rename")

        // Blocked on the other pane does not block the agent's own pane.
        store.toggleSplit(session.id)
        store.setAgentIndicator(AgentIndicator(status: .blocked, statusPane: .right), forSession: session.id)
        #expect(store.renameSessionForAgent(session.id, to: "other-pane-blocked") == AgentRenameInput(pane: .left, text: "/rename other-pane-blocked\n"))

        // Active and completed panes still receive /rename.
        store.setAgentIndicator(AgentIndicator(status: .active, statusPane: .left), forSession: session.id)
        #expect(store.renameSessionForAgent(session.id, to: "while-active") == AgentRenameInput(pane: .left, text: "/rename while-active\n"))
        store.setAgentIndicator(AgentIndicator(status: .completed, statusPane: .left), forSession: session.id)
        #expect(store.renameSessionForAgent(session.id, to: "while-completed") == AgentRenameInput(pane: .left, text: "/rename while-completed\n"))
    }

    @Test func exitedEndedRemoteAndPageSessionsSkipAgentRename() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let exited = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        store.setAgentSessionID("conv-123", forSession: exited.id)
        #expect(store.renameSessionForAgent(exited.id, to: "after-exit") == nil)

        let ended = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        store.setRunningAgent(.codex, pane: .left, forSession: ended.id)
        ended.ended = true
        #expect(store.renameSessionForAgent(ended.id, to: "ended-one") == nil)

        let remote = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a", remoteHost: "box", remoteSessionID: UUID().uuidString))
        store.setRunningAgent(.claude, pane: .left, forSession: remote.id)
        #expect(store.renameSessionForAgent(remote.id, to: "remote-one") == nil)

        let page = try store.addPageSession(after: exited.id, overlay: HtmlOverlay(source: .url(URL(string: "https://example.com")!))).get()
        store.setRunningAgent(.claude, pane: .left, forSession: page.id)
        #expect(store.renameSessionForAgent(page.id, to: "new-docs") == nil)
    }
}
