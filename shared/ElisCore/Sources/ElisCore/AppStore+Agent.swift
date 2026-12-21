import Foundation

/// AgentPaneSample is what the app's sampler saw in one pane: the agent in its foreground group and, for Claude,
/// the first `sessions/<pid>.json` that parses; for Antigravity, the conversation it holds (`AntigravityHome`);
/// for Codex, the conversation it holds (`CodexHome`).
public struct AgentPaneSample: Sendable, Equatable {
    public var pane: StatusPane
    public var agent: SessionLauncher?
    public var claudeSessionJSON: Data?
    public var antigravityConversation: String?
    public var codexSessionID: String?

    public init(pane: StatusPane, agent: SessionLauncher?, claudeSessionJSON: Data?,
                antigravityConversation: String? = nil, codexSessionID: String? = nil) {
        self.pane = pane
        self.agent = agent
        self.claudeSessionJSON = claudeSessionJSON
        self.antigravityConversation = antigravityConversation
        self.codexSessionID = codexSessionID
    }
}

extension AppStore {
    /// applyAgentSamples records the focused pane's agent, else the other pane's, and the Claude or agy id that pane reports.
    public func applyAgentSamples(_ samples: [AgentPaneSample], focused: StatusPane, forSession id: UUID,
                                  restoredScreen: ((StatusPane) -> String?)? = nil) {
        guard let session = session(withID: id) else { return }
        for sample in samples where sample.agent == nil && session.paneAgentCwd[sample.pane] != nil { session.paneAgentCwd[sample.pane] = nil }
        for sample in samples {
            let pane = sample.pane
            if sample.agent == .codex {
                guard session.codexStatus[pane] == nil else { continue }
                session.codexStatus[pane] = CodexPaneStatus()
                if let screen = restoredScreen?(pane), let state = CodexTerminalState(restoredScreen: screen) {
                    applyCodexState(state, pane: pane, of: session)
                }
            } else if let gone = session.codexStatus.removeValue(forKey: pane), !gone.hooksReport, gone.state?.inProgress == true {
                applyPaneStatus(AgentIndicator(status: .idle, statusPane: pane), of: session)
            }
        }
        let pick = samples.first { $0.pane == focused && $0.agent != nil } ?? samples.first { $0.agent != nil }
        setRunningAgent(pick?.agent, pane: pick?.pane, forSession: id)
        guard let pick, let agent = pick.agent else { return }
        // only a new value replaces the old, so a session closed after claude exits still resumes it;
        // another agent puts its own id (agy/codex conversation) or none, since Claude's no longer names what the session runs
        guard agent == .claude else {
            let otherID: String? = switch agent {
            case .antigravity: pick.antigravityConversation
            case .codex: pick.codexSessionID
            default: nil
            }
            return setAgentSessionID(otherID, forSession: id)
        }
        guard let json = pick.claudeSessionJSON, let claudeID = SessionLauncher.claudeSessionID(json: json) else { return }
        if let line = SessionLauncher.claudeResumeLine(json: json) { session.resumeLine = line }
        setAgentSessionID(claudeID, forSession: id)
    }

    /// Return the new status so the app can sound a block just as it would for a hook.
    @discardableResult
    public func applyTerminalTitle(_ title: String, pane: StatusPane, forSession id: UUID) -> AgentStatus? {
        guard let session = session(withID: id), let tracked = session.codexStatus[pane], !tracked.hooksReport else { return nil }
        let state = CodexTerminalState(title: title)
        // A permission prompt is unambiguous even before a local submit. Startup also spins the title.
        guard tracked.armed || state == .blocked else { return nil }
        return applyCodexState(state, pane: pane, of: session)
    }

    @discardableResult
    private func applyCodexState(_ state: CodexTerminalState, pane: StatusPane, of session: Session) -> AgentStatus? {
        guard var tracked = session.codexStatus[pane], state != tracked.state else { return nil }
        let report = state.status(after: tracked.state)
        tracked.armed = true
        tracked.state = state
        session.codexStatus[pane] = tracked
        guard var indicator = report else { return nil }
        indicator.statusPane = pane
        applyPaneStatus(indicator, of: session)
        return indicator.status
    }

    /// setRunningAgent records the session's agent and its pane, and tells viewers and the tree when either changed.
    public func setRunningAgent(_ agent: SessionLauncher?, pane: StatusPane?, forSession id: UUID) {
        guard let session = session(withID: id), session.runningAgent != agent || session.agentPane != pane else { return }
        if session.runningAgent != agent { session.runningAgent = agent }
        session.agentPane = pane
        presentationHub?.publish(.agent(presentationAgent(of: session)), session: id)
        scheduleTreeChanged()
    }

    /// applyRemoteAgent records the origin's running agent on an attached row; a name that is not an agent, or a pane
    /// other than left or right, reads as none.
    /// shortcut: the origin's pane role is taken as the local one, wrong only after a swap on one Mac.
    public func applyRemoteAgent(_ agent: PresentationAgent?, forSession id: UUID) {
        guard let session = session(withID: id), session.remotePresentation != nil else { return }
        let launcher = agent.flatMap { SessionLauncher(rawValue: $0.name) }.flatMap { $0 == .terminal ? nil : $0 }
        let pane = agent.flatMap { StatusPane(rawValue: $0.pane) }.flatMap { $0 == .scratch ? nil : $0 }
        let known = launcher != nil && pane != nil
        let (newAgent, newPane) = known ? (launcher, pane) : (nil, nil)
        guard session.runningAgent != newAgent || session.agentPane != newPane else { return }
        if session.runningAgent != newAgent { session.runningAgent = newAgent }
        session.agentPane = newPane
        scheduleTreeChanged()
    }

    func presentationAgent(of session: Session) -> PresentationAgent? {
        guard let agent = session.runningAgent, let pane = session.agentPane else { return nil }
        return PresentationAgent(name: agent.rawValue, pane: pane.rawValue)
    }
}

extension Session {
    /// transcriptSource names the Claude, agy, or Codex transcript `pane` runs, the agent's pane by default; any other pane is refused.
    /// An agy or Codex pane before its first prompt may have no conversation yet, so its empty id reads as `transcript not found`.
    public func transcriptSource(token: String?, pane: StatusPane?, claudeDirectory: String = ClaudeHome.directory(),
                                 antigravityDirectory: String = AntigravityHome.directory(),
                                 codexDirectory: String = CodexHome.directory())
        -> Result<ControlTranscriptSource, ControlTranscriptRefusal> {
        let resolved: StatusPane
        switch paneAddress(token: token, pane: pane) {
        case .unknownToken(let token): return .failure(ControlTranscriptRefusal(message: "unknown pane id: \(token)"))
        case .pane(let addressed): resolved = addressed ?? agentPane ?? .left
        }
        guard let agent = runningAgent, [.claude, .antigravity, .codex].contains(agent),
              let id = agentSessionID ?? ([.antigravity, .codex].contains(agent) ? "" : nil), resolved == agentPane
        else { return .failure(.noAdapter) }
        let directory: String = switch agent {
        case .claude: claudeDirectory
        case .antigravity: antigravityDirectory
        case .codex: codexDirectory
        default: claudeDirectory
        }
        return .success(ControlTranscriptSource(claudeSessionID: id, pane: resolved, claudeDirectory: directory, agent: agent))
    }
}
