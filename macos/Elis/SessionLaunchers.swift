import AppKit
import ElisCore

/// SessionTyping types a line into a session's shell or agent pane once its surface is realized.
@MainActor
protocol SessionTyping: AnyObject {
    func typeLine(_ line: String, into sessionID: UUID, store: AppStore) async -> Bool
    func typeAgentRename(_ input: AgentRenameInput, into sessionID: UUID, store: AppStore)
}

/// The launchers the workspace row's "+" menu and the phone's New session offer: Terminal plus the agents found on the
/// login shell's PATH. A read starts a re-detection once the list is stale; the next read sees its result.
@MainActor
enum SessionLaunchers {
    private static var detected: [SessionLauncher] = [.terminal]
    static var available: [SessionLauncher] {
        refresh()
        return detected
    }
    /// cached is the last detected list without starting a detection, for paths a phone polls.
    static var cached: [SessionLauncher] { detected }
    /// path is the PATH the last detection searched; nil before the first one finishes.
    private(set) static var path: String?
    private static var detectedAt: Date?
    private static var detection: Task<Void, Never>?

    /// settled awaits the in-flight detection, starting the first one if none ran yet.
    static func settled() async {
        if detectedAt == nil { refresh() }
        await detection?.value
    }

    /// Re-detects in the background when the cached list is older than `maxAge`; the next menu sees the result.
    /// A Finder-launched app gets launchd's minimal PATH, and agents install into directories only the user's
    /// shell startup adds, so the login shell is asked.
    static func refresh(maxAge: TimeInterval = 300) {
        if let detectedAt, Date().timeIntervalSince(detectedAt) < maxAge { return }
        detectedAt = Date()
        let environment = ProcessInfo.processInfo.environment
        detection = Task.detached {
            let shellPath = loginShellPath(environment: environment)
            let path = [shellPath, CommandPath.widened(environment["PATH"], bundledCLIDirectory: nil),
                        NSHomeDirectory() + "/.local/bin"].compactMap(\.self).joined(separator: ":")
            let found = SessionLauncher.available(path: path) { FileManager.default.isExecutableFile(atPath: $0) }
            await MainActor.run {
                detected = found
                Self.path = path
            }
        }
    }

    private nonisolated static func loginShellPath(environment: [String: String], timeout: TimeInterval = 3) -> String? {
        let marker = "elis-launcher-path-\(UUID().uuidString)"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh")
        // printenv rather than "$PATH": fish joins a quoted list with spaces
        process.arguments = ["-l", "-i", "-c", "printf '\\n%s\\n' \(marker); printenv PATH"]
        var environment = environment
        environment.removeValue(forKey: "ELIS_SESSION_ID")
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        guard let text = String(data: data, encoding: .utf8),
              let range = text.range(of: marker + "\n", options: .backwards) else { return nil }
        return text[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension SessionLauncher {
    /// A template image from the asset catalog: the Lucide terminal, or the agent's logo.
    func image(pointSize: CGFloat) -> NSImage? {
        let image = NSImage.bundledIcon(self == .terminal ? "session-terminal" : "launcher-\(rawValue)", size: pointSize)
        image?.accessibilityDescription = title
        return image
    }
}

/// SessionAgentMonitor samples both panes of each local session every two seconds and records the coding agent
/// in their foreground, so a row's agent icon also follows an agent typed by hand and clears when it exits.
@MainActor
final class SessionAgentMonitor {
    private let library: WindowLibrary
    private let zmxResolver: ZmxForegroundResolver?
    private var timer: Timer?
    private static var shared: SessionAgentMonitor?

    static func start(library: WindowLibrary, zmxResolver: ZmxForegroundResolver?) {
        shared = SessionAgentMonitor(library: library, zmxResolver: zmxResolver)
    }

    private init(library: WindowLibrary, zmxResolver: ZmxForegroundResolver?) {
        self.library = library
        self.zmxResolver = zmxResolver
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
    }

    private struct SampledSession {
        let store: AppStore
        let session: Session
        var samples: [AgentPaneSample]
        let codexPIDs: [StatusPane: [Int32]]
    }

    private func sample() {
        zmxResolver?.refreshIfNeeded()
        var sampled: [SampledSession] = []
        var codexProcesses: [CodexHome.Process] = []
        for window in library.windows {
            guard let store = library.store(for: window.id) else { continue }
            for session in store.workspaces.flatMap(\.sessions) where session.remoteHost == nil {
                let panes: [(StatusPane, (any TerminalSurface)?)] = [(.left, session.surface), (.right, session.splitSurface)]
                var samples: [AgentPaneSample] = []
                var codexPIDs: [StatusPane: [Int32]] = [:]
                for (pane, surface) in panes {
                    guard let view = surface as? GhosttySurfaceView else { continue }
                    let result = sample(pane, view)
                    samples.append(result.sample)
                    if !result.codexProcesses.isEmpty {
                        codexPIDs[pane] = result.codexProcesses.map(\.pid)
                        codexProcesses.append(contentsOf: result.codexProcesses)
                    }
                }
                sampled.append(SampledSession(store: store, session: session, samples: samples, codexPIDs: codexPIDs))
            }
        }
        let codexIDs = codexProcesses.isEmpty ? [:] : CodexHome.sessionIDs(for: codexProcesses, directory: CodexHome.directory())
        for var entry in sampled {
            for index in entry.samples.indices {
                if let pids = entry.codexPIDs[entry.samples[index].pane] {
                    entry.samples[index].codexSessionID = pids.lazy.compactMap { codexIDs[$0] }.first
                }
            }
            let session = entry.session
            entry.store.applyAgentSamples(entry.samples, focused: session.focusedPane == .right ? .right : .left,
                                          forSession: session.id) { pane in
                guard let view = (pane == .left ? session.surface : session.splitSurface) as? GhosttySurfaceView,
                      view.backedByZmx else { return nil }
                return view.readScreenText(all: false, lines: nil)
            }
        }
    }

    private func sample(_ pane: StatusPane, _ view: GhosttySurfaceView) -> (sample: AgentPaneSample, codexProcesses: [CodexHome.Process]) {
        let pids = ForegroundProcess.groupPIDs(for: view, zmxResolver: zmxResolver)
        let pidArgs = pids.map { (pid: $0, args: ForegroundProcess.procArgs(pid: $0) ?? []) }
        let agent = SessionLauncher.agent(group: pidArgs.map(\.args).filter { !$0.isEmpty })
        let directory = ClaudeHome.directory()
        let json = agent == .claude
            ? pids.lazy.compactMap { ClaudeHome.sessionJSON(pid: $0, directory: directory) }
                .first { SessionLauncher.claudeSessionID(json: $0) != nil }
            : nil
        let antigravity = AntigravityHome.directory()
        let conversation = agent == .antigravity
            ? pids.lazy.compactMap { AntigravityHome.conversationID(pid: $0, directory: antigravity) }.first
            : nil
        let codexProcesses = agent == .codex
            ? pidArgs.filter { SessionLauncher.agent(argv: $0.args) == .codex }
                .map { CodexHome.Process(pid: $0.pid, argv: $0.args) }
            : []
        let sample = AgentPaneSample(pane: pane, agent: agent, claudeSessionJSON: json,
                                     antigravityConversation: conversation)
        return (sample, codexProcesses)
    }
}
