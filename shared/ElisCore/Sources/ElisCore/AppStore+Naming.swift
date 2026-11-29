import Foundation

/// The `/rename` line to type into a session's running agent pane after an Elis rename.
public struct AgentRenameInput: Equatable, Sendable {
    public let pane: StatusPane
    public let text: String

    public init(pane: StatusPane, text: String) {
        self.pane = pane
        self.text = text
    }

    /// Pure decision shared by `Session.agentRenameInput(for:)` and `ElisBridge`:
    /// returns the agent pane and `/rename <name>\n` line, or nil when no `/rename` should be typed.
    public static func resolve(agent: SessionLauncher?, pane: StatusPane?,
                               status: AgentStatus, statusPane: StatusPane?,
                               renamed: String?) -> AgentRenameInput? {
        guard let agent, let pane, pane != .scratch,
              !(status == .blocked && (statusPane ?? .left) == pane),
              let renamed, let command = agent.renameCommand(for: renamed)
        else { return nil }
        return AgentRenameInput(pane: pane, text: command)
    }
}

extension Session {
    /// The `/rename` input for this session's running agent pane after a rename to `renamed`, or nil
    /// when no local, unblocked agent runs in a left/right pane or `renamed` is nil/empty.
    public func agentRenameInput(for renamed: String?) -> AgentRenameInput? {
        guard remoteHost == nil, content == .terminal, !ended else { return nil }
        return AgentRenameInput.resolve(agent: runningAgent, pane: agentPane,
                                        status: agentIndicator.status, statusPane: agentIndicator.statusPane,
                                        renamed: renamed)
    }
}

// MARK: - Naming

extension AppStore {
    /// Sets a session's custom name, with a blank value restoring its automatic display name.
    public func renameSession(_ sessionID: UUID, to name: String) {
        _ = renameSessionForAgent(sessionID, to: name)
    }

    /// Sets a session's custom name and returns the `/rename` input to type into its running agent pane, if any.
    /// Returns nil when the rename was a no-op, cleared the custom name, targets a remote/page/ended session,
    /// has no running agent pane, or that pane is blocked on a prompt.
    public func renameSessionForAgent(_ sessionID: UUID, to name: String) -> AgentRenameInput? {
        guard let session = session(withID: sessionID) else { return nil }
        // customName feeds {AGT_SESSION_NAME}; see TerminalText.
        let renamed = TerminalText.sanitized(name).trimmedOrNil
        guard session.customName != renamed else { return nil }
        session.customName = renamed
        scheduleTreeChanged()
        save()
        return session.agentRenameInput(for: renamed)
    }

    /// Renames a workspace. Blank and same-value names are structural no-ops.
    public func renameWorkspace(_ workspaceID: UUID, to name: String) {
        // the name feeds {AGT_WORKSPACE_NAME}; see TerminalText.
        guard let trimmed = TerminalText.sanitized(name).trimmedOrNil,
              let index = workspaces.firstIndex(where: { $0.id == workspaceID }),
              workspaces[index].name != trimmed else { return }
        workspaces[index].name = trimmed
        scheduleTreeChanged()
        save()
    }

    /// listLabel names a session in a list that drops the tree: `parent › child` for a companion. The
    /// sidebar tree, rename and Copy Name keep the bare `displayName`.
    public func listLabel(for session: Session) -> String {
        guard let parent = parent(of: session) else { return session.displayName }
        return "\(parent.displayName) › \(session.displayName)"
    }

    /// listOrdered sorts `sessions` A-Z by label for a flat list, each parent followed by its companions in
    /// input order, wherever they sit in the input; a companion listed without its parent sorts on its own label.
    public func listOrdered(_ sessions: [Session]) -> [Session] {
        let present = Set(sessions.map(\.id))
        var groups: [(label: String, members: [Session])] = []
        var groupOfParent: [UUID: Int] = [:]
        for session in sessions where session.parentID.map(present.contains) != true {
            groupOfParent[session.id] = groups.count
            groups.append((listLabel(for: session), [session]))
        }
        for session in sessions {
            guard let parentID = session.parentID, let group = groupOfParent[parentID] else { continue }
            groups[group].members.append(session)
        }
        return groups.enumerated().sorted { lhs, rhs in
            let order = lhs.element.label.localizedCaseInsensitiveCompare(rhs.element.label)
            return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
        }.flatMap(\.element.members)
    }

    /// The name of `workspaceID`; nil when it is gone, and when it is blank — `renameWorkspace` rejects a
    /// blank one, but `AppStore+PendingClose` rebuilds a `Workspace` from a snapshot without that guard.
    public func workspaceName(_ workspaceID: UUID) -> String? {
        workspaces.first(where: { $0.id == workspaceID })?.name.trimmedOrNil
    }
}
