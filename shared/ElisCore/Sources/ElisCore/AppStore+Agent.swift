import Foundation

/// AgentPaneSample is what the app's sampler saw in one pane: the agent in its foreground group and, for Claude,
/// the first `sessions/<pid>.json` that parses; for Antigravity, the conversation it holds (`AntigravityHome`).
public struct AgentPaneSample: Sendable, Equatable {
    public var pane: StatusPane
    public var agent: SessionLauncher?
    public var claudeSessionJSON: Data?
    public var antigravityConversation: String?

    public init(pane: StatusPane, agent: SessionLauncher?, claudeSessionJSON: Data?, antigravityConversation: String? = nil) {
        self.pane = pane
        self.agent = agent
        self.claudeSessionJSON = claudeSessionJSON
        self.antigravityConversation = antigravityConversation
    }
}

extension AppStore {
    /// applyAgentSamples records the focused pane's agent, else the other pane's, and the Claude or agy id that pane reports.
    /// `opensCanvas` false keeps an agent start from opening the canvas, for elis-server, which shows none.
    public func applyAgentSamples(_ samples: [AgentPaneSample], focused: StatusPane, forSession id: UUID, opensCanvas: Bool = true) {
        guard let session = session(withID: id) else { return }
        for sample in samples where sample.agent == nil && session.paneAgentCwd[sample.pane] != nil { session.paneAgentCwd[sample.pane] = nil }
        let pick = samples.first { $0.pane == focused && $0.agent != nil } ?? samples.first { $0.agent != nil }
        // a pane whose surface is not realized yet is missing from the samples, which is no sample of it
        if let canvasPane = session.canvasPane, let own = samples.first(where: { $0.pane.rawValue == canvasPane.rawValue }) {
            settleCanvas(session, keeps: own.agent?.hasCanvas == true, agent: pick?.agent, pane: pick?.pane)
        }
        let starts = samples.filter {
            $0.pane != .scratch && session.agentObservedPanes.contains($0.pane) && $0.agent?.hasCanvas == true && session.paneAgents[$0.pane] != $0.agent
        }
        session.agentObservedPanes.formUnion(samples.map(\.pane))
        let panesChanged = recordPaneAgents(samples, of: session)
        if opensCanvas { openCanvas(session, onAgentStartIn: (starts.first { $0.pane == focused } ?? starts.first)?.pane) }
        let reported = (session.runningAgent, session.agentPane)
        setRunningAgent(pick?.agent, pane: pick?.pane, forSession: id)
        if panesChanged, reported == (session.runningAgent, session.agentPane) {
            presentationHub?.publish(.agent(presentationAgent(of: session)), session: id)
        }
        guard let pick, let agent = pick.agent else { return }
        // only a new value replaces the old, so a session closed after claude exits still resumes it;
        // another agent puts its own id (agy's conversation) or none, since Claude's no longer names what the session runs
        guard agent == .claude else { return setAgentSessionID(agent == .antigravity ? pick.antigravityConversation : nil, forSession: id) }
        guard let json = pick.claudeSessionJSON, let claudeID = SessionLauncher.claudeSessionID(json: json) else { return }
        if let line = SessionLauncher.claudeResumeLine(json: json) { session.resumeLine = line }
        setAgentSessionID(claudeID, forSession: id)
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
        let keeps: Bool
        if let panes = agent?.panes {
            keeps = session.canvasPane.flatMap { panes[$0.rawValue] }.flatMap(SessionLauncher.init(rawValue:))?.hasCanvas == true
        } else {
            // an older origin reports one pane's agent, so a capable one elsewhere reads as a focus change
            let ownPane = session.canvasPane.map { newPane?.rawValue == $0.rawValue } ?? false
            keeps = newAgent?.hasCanvas == true && (ownPane || session.canvas?.awaitingAgent == false)
        }
        settleCanvas(session, keeps: keeps, agent: newAgent, pane: newPane)
        // shortcut: a start reads from the reported agent alone, so one in an unfocused origin pane beside another
        // agent opens nothing; keep the origin's last `panes` if that matters
        let starts = !session.agentObservedPanes.isEmpty && newAgent?.hasCanvas == true && session.runningAgent?.hasCanvas != true
        session.agentObservedPanes = [.left, .right]
        openCanvas(session, onAgentStartIn: starts ? newPane : nil)
        setRemoteAgent(newAgent, pane: newPane, of: session)
    }

    /// applyRemoteAgentLost forgets the origin's agent when its report stops, not because the agent exited: the link
    /// dropped or the row stopped presenting. The canvas waits for the next snapshot as a restored one does.
    public func applyRemoteAgentLost(forSession id: UUID) {
        guard let session = session(withID: id), session.remotePresentation != nil else { return }
        if var canvas = session.canvas {
            canvas.awaitingAgent = true
            setCanvas(canvas, of: session)
        }
        session.agentObservedPanes = []
        setRemoteAgent(nil, pane: nil, of: session)
    }

    private func setRemoteAgent(_ agent: SessionLauncher?, pane: StatusPane?, of session: Session) {
        guard session.runningAgent != agent || session.agentPane != pane else { return }
        if session.runningAgent != agent { session.runningAgent = agent }
        session.agentPane = pane
        scheduleTreeChanged()
    }

    func presentationAgent(of session: Session) -> PresentationAgent? {
        guard let agent = session.runningAgent, let pane = session.agentPane else { return nil }
        let panes = Dictionary(uniqueKeysWithValues: session.paneAgents.map { ($0.key.rawValue, $0.value.rawValue) })
        return PresentationAgent(name: agent.rawValue, pane: pane.rawValue, panes: panes.isEmpty ? nil : panes)
    }

    // a pane missing from the samples keeps its last agent, as the canvas settle does; true when one changed
    private func recordPaneAgents(_ samples: [AgentPaneSample], of session: Session) -> Bool {
        var agents = session.paneAgents
        for sample in samples where sample.pane != .scratch { agents[sample.pane] = sample.agent }
        guard agents != session.paneAgents else { return false }
        session.paneAgents = agents
        return true
    }
}

extension Session {
    /// transcriptSource names the Claude or agy transcript `pane` runs, the agent's pane by default; any other pane is refused.
    /// An agy pane before its first prompt has no conversation yet, so its empty id reads as `transcript not found`.
    public func transcriptSource(token: String?, pane: StatusPane?, claudeDirectory: String = ClaudeHome.directory(),
                                 antigravityDirectory: String = AntigravityHome.directory())
        -> Result<ControlTranscriptSource, ControlTranscriptRefusal> {
        let resolved: StatusPane
        switch paneAddress(token: token, pane: pane) {
        case .unknownToken(let token): return .failure(ControlTranscriptRefusal(message: "unknown pane id: \(token)"))
        case .pane(let addressed): resolved = addressed ?? agentPane ?? .left
        }
        guard let agent = runningAgent, [.claude, .antigravity].contains(agent),
              let id = agentSessionID ?? (agent == .antigravity ? "" : nil), resolved == agentPane
        else { return .failure(.noAdapter) }
        return .success(ControlTranscriptSource(claudeSessionID: id, pane: resolved,
                                                claudeDirectory: agent == .claude ? claudeDirectory : antigravityDirectory, agent: agent,
                                                cwd: paneAgentCwd[resolved] ?? cwd(for: resolved == .right ? .right : .left)))
    }
}
