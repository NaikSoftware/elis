import Dispatch
import Foundation

public struct ClaudeTranscriptRequest: Sendable, Equatable {
    public var sessionID: String
    public var after: Int?
    public var before: Int?
    /// The Claude session id the caller holds; only compared.
    public var held: String?
    public var maxBytes: Int
    /// A subagent file id; its page reads that file instead of the lead's.
    public var agent: String?
    /// Whether `turn` items are included.
    public var detail: Bool

    public init(sessionID: String, after: Int? = nil, before: Int? = nil, held: String? = nil, maxBytes: Int = ClaudeTranscript.pageBudget,
                agent: String? = nil, detail: Bool = false) {
        self.sessionID = sessionID
        self.after = after
        self.before = before
        self.held = held
        self.maxBytes = maxBytes
        self.agent = agent
        self.detail = detail
    }
}

/// One `session.transcript` page; the cursor contract lives in control-api.md.
public struct ClaudeTranscriptPage: Sendable, Equatable {
    public var transcript: String
    public var size: Int
    public var start: Int
    public var next: Int
    public var reset: Bool
    public var items: [ControlTranscriptItem]
    public var pending: [ControlTranscriptPending]
    public var meta: ControlTranscriptMeta
    public var commands: [ControlTranscriptCommand]?
    public var skipped: Int

    public init(transcript: String, size: Int, start: Int, next: Int, reset: Bool = false, items: [ControlTranscriptItem] = [],
                pending: [ControlTranscriptPending] = [], meta: ControlTranscriptMeta = ControlTranscriptMeta(),
                commands: [ControlTranscriptCommand]? = nil, skipped: Int = 0) {
        self.transcript = transcript
        self.size = size
        self.start = start
        self.next = next
        self.reset = reset
        self.items = items
        self.pending = pending
        self.meta = meta
        self.commands = commands
        self.skipped = skipped
    }
}

public enum ClaudeTranscriptError: Error, Equatable, CustomStringConvertible {
    case notFound
    case agentNotFound

    public var description: String {
        switch self {
        case .notFound: "transcript not found"
        case .agentNotFound: "subagent transcript not found"
        }
    }
}

/// Pages of `<claudeDirectory>/projects/*/<id>.jsonl`, each file indexed once and extended per poll.
public final class ClaudeTranscript: @unchecked Sendable {
    /// How long a lookup that found no transcript answers without listing every project directory again.
    static let missRetry: TimeInterval = 2
    public static let pageBudget = 49152, clipBytes = ClaudeTranscriptItems.clipBytes, itemCap = ClaudeTranscriptItems.itemCap

    private static let instances = Locked<[String: ClaudeTranscript]>([:])

    public static func instance(directory: String) -> ClaudeTranscript {
        instances.withLock { all in
            if let known = all[directory] { return known }
            let made = ClaudeTranscript(claudeDirectory: directory)
            all[directory] = made
            return made
        }
    }

    private struct Cache {
        var paths: [String: String] = [:]
        var misses: [String: Date] = [:]
        var metas: [String: (modified: Date?, size: Int?, meta: SubagentMeta)] = [:]
        var tails: [String: (modified: Date, size: Int?, endsTurn: Bool)] = [:]
        var journals: [String: (modified: Date, size: Int?, entries: [ClaudeTranscriptWorkflows.JournalEntry])] = [:]
        var workflowAgents: [String: ClaudeTranscriptWorkflows.AgentSnapshot] = [:]
        var workflowPhases: [String: (modified: Date?, size: Int?, phases: [ControlTranscriptWorkflowPhase])] = [:]
        // least recently used first, as `indexes`
        var mentions: [(path: String, scan: MentionScan)] = []
        // least recently used first, keyed by keepsSidechains so an Agent fan-out never evicts a main transcript;
        // each index has its own lock so one session's first scan never stalls another's poll
        var indexes: [Bool: [(path: String, index: Locked<ClaudeTranscriptIndex>)]] = [:]
    }

    let claudeDirectory: String
    let cacheLimit: Int
    let subagentCacheLimit: Int
    private let now: @Sendable () -> Date
    private let cache = Locked(Cache())
    private let scanCount = Locked(0)

    /// How many transcript files keep their mention sets.
    static let mentionCacheLimit = 256

    func mentionScan(_ file: String) -> MentionScan? {
        cache.withLock { cache in
            guard let at = cache.mentions.firstIndex(where: { $0.path == file }) else { return nil }
            let entry = cache.mentions.remove(at: at)
            cache.mentions.append(entry)
            return entry.scan
        }
    }

    func storeMentionScan(_ file: String, _ scan: MentionScan) {
        cache.withLock { cache in
            cache.mentions.removeAll { $0.path == file }
            cache.mentions.append((file, scan))
            if cache.mentions.count > Self.mentionCacheLimit { cache.mentions.removeFirst() }
        }
    }

    /// How many indexes were built from scratch.
    var scans: Int { scanCount.withLock { $0 } }

    public init(claudeDirectory: String, cacheLimit: Int = 8, subagentCacheLimit: Int = 64, now: @escaping @Sendable () -> Date = Date.init) {
        self.now = now
        self.claudeDirectory = claudeDirectory
        self.cacheLimit = cacheLimit
        self.subagentCacheLimit = subagentCacheLimit
    }

    /// Blocking file reads; never call it on the main thread.
    public func page(_ request: ClaudeTranscriptRequest) -> Result<ClaudeTranscriptPage, ClaudeTranscriptError> {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard let id = SessionLauncher.plainSessionID(request.sessionID), let path = path(for: id) else { return .failure(.notFound) }
        let sessionDirectory = String(path.dropLast(".jsonl".count))
        if let agent = request.agent { return agentPage(request, agent: agent, id: id, path: path, sessionDirectory: sessionDirectory) }
        let built = index(path, keepsSidechains: false).withLock { index -> BuiltPage? in
            guard refresh(&index), let reader = RecordReader(index: index, sessionDirectory: sessionDirectory) else { return nil }
            return PageBuilder(reader: reader, detail: request.detail).page(request, id: id, source: "main")
        }
        guard let built else {
            _ = cache.withLock { $0.paths.removeValue(forKey: id) }
            return .failure(.notFound)
        }
        var page = built.page
        var running: [String: String] = [:]
        if !built.openAgents.isEmpty {
            let open = subagentPending(built.openAgents, sessionDirectory: sessionDirectory)
            page.pending += open.pending
            running = open.agentIds
        }
        // a foreground agent's result carries its id only when it ends; its `.meta.json` names it while it runs
        page.meta.agents = listed(built.agents, sessionDirectory: sessionDirectory)?.map { agent in
            var agent = agent
            if agent.agentId == nil { agent.agentId = running[agent.id] }
            return agent
        }
        page.meta.workflows = listedWorkflows(built.workflows, sessionDirectory: sessionDirectory)
        return .success(page)
    }

    /// A page over `subagents/agent-<agent>.jsonl`, else a workflow run's `agent-<agent>.jsonl`; cursors are that file's offsets.
    private func agentPage(_ request: ClaudeTranscriptRequest, agent: String, id: String, path: String,
                           sessionDirectory: String) -> Result<ClaudeTranscriptPage, ClaudeTranscriptError> {
        let runs = index(path, keepsSidechains: false).withLock { index in
            refresh(&index) ? index.workflows.values.compactMap { $0.runId.flatMap(SessionLauncher.plainSessionID) }.sorted() : nil
        }
        guard let runs else {
            _ = cache.withLock { $0.paths.removeValue(forKey: id) }
            return .failure(.notFound)
        }
        guard let name = SessionLauncher.plainSessionID(agent),
              let file = (["\(sessionDirectory)/subagents"] + runs.map { "\(sessionDirectory)/subagents/workflows/\($0)" })
                  .map({ "\($0)/agent-\(name).jsonl" }).first(where: FileManager.default.fileExists(atPath:))
        else { return .failure(.agentNotFound) }
        let built = index(file, keepsSidechains: true).withLock { index -> BuiltPage? in
            guard refresh(&index), let reader = RecordReader(index: index, sessionDirectory: sessionDirectory) else { return nil }
            return PageBuilder(reader: reader, detail: request.detail).page(request, id: id, source: name)
        }
        guard var page = built?.page else { return .failure(.agentNotFound) }
        page.commands = nil
        return .success(page)
    }

    /// How long a launched agent's file may stay unwritten and still read running. A subagent inside a foreground Bash,
    /// capped at 600 s, writes nothing meanwhile; past this bound an agent with no end record is presumed gone.
    public static let agentSilence: TimeInterval = 15 * 60
    static let tailWindow = 256 << 10

    /// Running agents in call order, then the three most recently finished; a launched agent with no end record and
    /// no readable file, or one silent past `agentSilence`, is left out.
    private func listed(_ agents: [TranscriptAgent], sessionDirectory: String) -> [ControlTranscriptAgent]? {
        let now = now()
        var running: [(call: Int, agent: ControlTranscriptAgent)] = [], finished: [(at: Date, agent: ControlTranscriptAgent)] = []
        for folded in agents {
            var agent = folded.wire
            if let ended = folded.ended {
                agent.state = ended.state
                finished.append((ended.at.flatMap { try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0) } ?? .distantPast,
                                 agent))
            } else if !folded.launched {
                running.append((folded.call, agent))
            } else if let name = folded.file.flatMap(SessionLauncher.plainSessionID),
                      let tail = tail("\(sessionDirectory)/subagents/agent-\(name).jsonl") {
                if tail.endsTurn {
                    agent.state = "done"
                    finished.append((tail.modified, agent))
                } else if now.timeIntervalSince(tail.modified) < Self.agentSilence {
                    running.append((folded.call, agent))
                }
            }
        }
        let list = running.sorted { $0.call < $1.call }.map(\.agent) + finished.sorted { $0.at > $1.at }.prefix(3).map(\.agent)
        return list.isEmpty ? nil : list
    }

    /// Running workflows in launch order, then the three most recently finished, enriched from `journal.jsonl`,
    /// the workflow script's `meta.phases`, and running agents' JSONL tails.
    private func listedWorkflows(_ workflows: [TranscriptWorkflow], sessionDirectory: String) -> [ControlTranscriptWorkflow]? {
        let now = now()
        var running: [(call: Int, workflow: ControlTranscriptWorkflow)] = []
        var finished: [(at: Date, workflow: ControlTranscriptWorkflow)] = []
        for folded in workflows {
            let name = folded.name ?? folded.runId ?? "workflow"
            let state: String
            let endedAt: Date?
            if let ended = folded.ended {
                state = ended.state
                endedAt = ended.at.flatMap { try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0) } ?? .distantPast
            } else if !folded.launched {
                state = "running"
                endedAt = nil
            } else {
                state = "running"
                endedAt = nil
            }
            let (steps, latestModified) = workflowSteps(folded, state: state, sessionDirectory: sessionDirectory)
            if folded.launched, folded.ended == nil {
                let fallback = folded.startedAt.flatMap { try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0) }
                if let freshest = latestModified ?? fallback, now.timeIntervalSince(freshest) >= Self.agentSilence {
                    continue
                }
            }
            let phases = workflowPhases(folded, sessionDirectory: sessionDirectory)
            let wire = ControlTranscriptWorkflow(
                id: folded.id, name: name, state: state, runId: folded.runId, summary: folded.summary,
                startedAt: folded.startedAt, phases: phases.isEmpty ? nil : phases, steps: steps.isEmpty ? nil : steps
            )
            if let endedAt {
                finished.append((endedAt, wire))
            } else {
                running.append((folded.call, wire))
            }
        }
        let list = running.sorted { $0.call < $1.call }.map(\.workflow) + finished.sorted { $0.at > $1.at }.prefix(3).map(\.workflow)
        return list.isEmpty ? nil : list
    }

    private func workflowSteps(_ folded: TranscriptWorkflow, state: String,
                               sessionDirectory: String) -> ([ControlTranscriptWorkflowStep], Date?) {
        guard let runId = folded.runId.flatMap(SessionLauncher.plainSessionID) else { return ([], nil) }
        let directory = "\(sessionDirectory)/subagents/workflows/\(runId)"
        let journalPath = "\(directory)/journal.jsonl"
        guard let journal = cachedJournal(journalPath) else { return ([], nil) }
        var latest = journal.modified
        let steps = journal.entries.map { entry -> ControlTranscriptWorkflowStep in
            if entry.done {
                return ControlTranscriptWorkflowStep(id: entry.id, label: entry.label, state: "done", phase: entry.phase, tools: entry.tools)
            }
            if state != "running" {
                let terminal = state == "failed" ? "failed" : "stopped"
                return ControlTranscriptWorkflowStep(id: entry.id, label: entry.label, state: terminal, phase: entry.phase, tools: entry.tools)
            }
            let snapshot = SessionLauncher.plainSessionID(entry.id).flatMap { cachedAgentSnapshot("\(directory)/agent-\($0).jsonl") }
            if let modified = snapshot?.modified, modified > latest { latest = modified }
            return ControlTranscriptWorkflowStep(
                id: entry.id, label: entry.label, state: "running", phase: entry.phase,
                activity: snapshot?.activity, tools: entry.tools, startedAt: snapshot?.startedAt
            )
        }
        return (steps, latest)
    }

    private func cachedJournal(_ path: String) -> (modified: Date, size: Int?, entries: [ClaudeTranscriptWorkflows.JournalEntry])? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attributes[.modificationDate] as? Date
        else { return nil }
        let size = attributes[.size] as? Int
        if let known = cache.withLock({ $0.journals[path] }), known.modified == modified, known.size == size { return known }
        guard let parsed = ClaudeTranscriptWorkflows.journal(at: path) else { return nil }
        cache.withLock { $0.journals[path] = parsed }
        return parsed
    }

    private func cachedAgentSnapshot(_ path: String) -> ClaudeTranscriptWorkflows.AgentSnapshot? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attributes[.modificationDate] as? Date
        else { return nil }
        let size = attributes[.size] as? Int
        if let known = cache.withLock({ $0.workflowAgents[path] }), known.modified == modified, known.size == size { return known }
        guard let parsed = ClaudeTranscriptWorkflows.agentSnapshot(at: path) else { return nil }
        cache.withLock { $0.workflowAgents[path] = parsed }
        return parsed
    }

    private func workflowPhases(_ folded: TranscriptWorkflow, sessionDirectory: String) -> [ControlTranscriptWorkflowPhase] {
        if let inline = folded.inlineScript {
            let parsed = ClaudeTranscriptWorkflows.phases(in: inline)
            if !parsed.isEmpty { return parsed }
        }
        let scriptsDir = "\(sessionDirectory)/workflows/scripts"
        let candidate: String? = folded.scriptPath.flatMap { path in
            let file = (path as NSString).lastPathComponent
            return file.isEmpty ? nil : "\(scriptsDir)/\(file)"
        }
        guard let path = candidate,
              let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        else { return [] }
        let modified = attributes[.modificationDate] as? Date, size = attributes[.size] as? Int
        if let known = cache.withLock({ $0.workflowPhases[path] }), known.modified == modified, known.size == size { return known.phases }
        guard let data = FileManager.default.contents(atPath: path),
              let script = String(data: data, encoding: .utf8)
        else { return [] }
        let parsed = ClaudeTranscriptWorkflows.phases(in: script)
        cache.withLock { $0.workflowPhases[path] = (modified, size, parsed) }
        return parsed
    }

    /// An agent file's modification date and whether its last turn ended, read again only when the file changed.
    private func tail(_ path: String) -> (modified: Date, endsTurn: Bool)? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attributes[.modificationDate] as? Date
        else { return nil }
        let size = attributes[.size] as? Int
        if let known = cache.withLock({ $0.tails[path] }), known.modified == modified, known.size == size { return (modified, known.endsTurn) }
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        let from = end > UInt64(Self.tailWindow) ? end - UInt64(Self.tailWindow) : 0
        try? handle.seek(toOffset: from)
        let endsTurn = Self.endsTurn((try? handle.readToEnd()) ?? Data(), whole: from == 0)
        cache.withLock { $0.tails[path] = (modified, size, endsTurn) }
        return (modified, endsTurn)
    }

    /// True when the last whole conversation record is an assistant turn that ended; an idle teammate stops there too.
    static func endsTurn(_ data: Data, whole: Bool) -> Bool {
        var lines = data.split(separator: 0x0A)
        if !whole, !lines.isEmpty { lines.removeFirst() }
        if data.last != 0x0A, !lines.isEmpty { lines.removeLast() }
        for line in lines.reversed() {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            switch object["type"] as? String {
            case "assistant": return (object["message"] as? [String: Any])?["stop_reason"] as? String == "end_turn"
            case "user": return false
            default: continue
            }
        }
        return false
    }

    func path(for id: String) -> String? {
        let fileManager = FileManager.default
        if let known = cache.withLock({ $0.paths[id] }), fileManager.fileExists(atPath: known) { return known }
        let now = now()
        if let missed = cache.withLock({ $0.misses[id] }), now.timeIntervalSince(missed) < Self.missRetry { return nil }
        let projects = (claudeDirectory as NSString).appendingPathComponent("projects")
        let found = ((try? fileManager.contentsOfDirectory(atPath: projects)) ?? []).sorted().lazy
            .map { "\(projects)/\($0)/\(id).jsonl" }
            .first { fileManager.fileExists(atPath: $0) }
        cache.withLock {
            $0.paths[id] = found
            $0.misses[id] = found == nil ? now : nil
        }
        return found
    }

    private func index(_ path: String, keepsSidechains: Bool) -> Locked<ClaudeTranscriptIndex> {
        cache.withLock { cache in
            var indexes = cache.indexes[keepsSidechains] ?? []
            defer { cache.indexes[keepsSidechains] = indexes }
            if let at = indexes.firstIndex(where: { $0.path == path }) {
                let entry = indexes.remove(at: at)
                indexes.append(entry)
                return entry.index
            }
            scanCount.withLock { $0 += 1 }
            let made = Locked(ClaudeTranscriptIndex(path: path, keepsSidechains: keepsSidechains))
            indexes.append((path, made))
            if indexes.count > (keepsSidechains ? subagentCacheLimit : cacheLimit) { indexes.removeFirst() }
            return made
        }
    }

    /// Extends the index, rebuilding it when the file shrank or changed its head; false when the file is gone.
    private func refresh(_ index: inout ClaudeTranscriptIndex) -> Bool {
        if index.extend() { return true }
        scanCount.withLock { $0 += 1 }
        index = ClaudeTranscriptIndex(path: index.path, keepsSidechains: index.keepsSidechains)
        return index.extend()
    }

    private typealias SubagentMeta = (call: String, agentType: String?)

    /// A subagent's `.meta.json`, parsed again only when its modification date or size changed.
    private func meta(_ path: String) -> SubagentMeta? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let modified = attributes[.modificationDate] as? Date, size = attributes[.size] as? Int
        if let known = cache.withLock({ $0.metas[path] }), known.modified == modified, known.size == size { return known.meta }
        guard let data = FileManager.default.contents(atPath: path),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let call = object["toolUseId"] as? String
        else { return nil }
        let meta = (call: call, agentType: object["agentType"] as? String)
        cache.withLock { $0.metas[path] = (modified, size, meta) }
        return meta
    }

    /// Open calls in `subagents/agent-<id>.jsonl` whose `.meta.json` names an open Agent call, and each such call's agent id;
    /// `agents` maps its id to its `name`.
    private func subagentPending(_ agents: [String: String?],
                                 sessionDirectory: String) -> (pending: [ControlTranscriptPending], agentIds: [String: String]) {
        let directory = sessionDirectory + "/subagents"
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []).sorted()
        var agentIds: [String: String] = [:]
        let pending = files.flatMap { file -> [ControlTranscriptPending] in
            guard file.hasPrefix("agent-"), file.hasSuffix(".meta.json"),
                  let agent = SessionLauncher.plainSessionID(String(file.dropFirst("agent-".count).dropLast(".meta.json".count))),
                  let meta = meta("\(directory)/\(file)"), let agentName = agents[meta.call]
            else { return [] }
            agentIds[meta.call] = agent
            return index("\(directory)/agent-\(agent).jsonl", keepsSidechains: true).withLock { index in
                guard refresh(&index), let reader = RecordReader(index: index, sessionDirectory: sessionDirectory) else { return [] }
                return reader.openCalls { _ in true }.compactMap { call in
                    RecordReader.isAgent(call) ? nil : reader.pending(call, source: agent, agentType: meta.agentType, agentName: agentName)
                }
            }
        }
        return (pending, agentIds)
    }
}

/// Reads indexed records back from the file by offset.
private final class RecordReader {
    typealias OpenCall = (id: String, record: Int, block: [String: Any])

    static func isAgent(_ call: OpenCall) -> Bool { ["Agent", "Task"].contains(call.block["name"] as? String) }

    let index: ClaudeTranscriptIndex
    let sessionDirectory: String
    private let handle: FileHandle
    private var objects: [Int: [String: Any]] = [:]

    init?(index: ClaudeTranscriptIndex, sessionDirectory: String) {
        guard let handle = FileHandle(forReadingAtPath: index.path) else { return nil }
        self.index = index
        self.sessionDirectory = sessionDirectory
        self.handle = handle
    }

    deinit { try? handle.close() }

    func object(_ record: Int) -> [String: Any]? {
        if let known = objects[record] { return known }
        let entry = index.records[record]
        guard !entry.oversized, (try? handle.seek(toOffset: UInt64(entry.offset))) != nil,
              let data = try? handle.read(upToCount: entry.length),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        objects[record] = object
        return object
    }

    /// The first `clipBytes` and a few more of a spilled `tool-results/<id>.txt`, so the clip can tell it was cut.
    func spilled(_ id: String) -> Data? {
        guard let name = SessionLauncher.plainSessionID(id),
              let file = FileHandle(forReadingAtPath: "\(sessionDirectory)/tool-results/\(name).txt")
        else { return nil }
        defer { try? file.close() }
        return try? file.read(upToCount: ClaudeTranscript.clipBytes + 8)
    }

    func openCalls(where keep: (Int) -> Bool) -> [OpenCall] {
        index.openCalls.filter { keep($0.value) }.sorted { ($0.value, $0.key) < ($1.value, $1.key) }.compactMap { id, record in
            let content = (object(record)?["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            guard let block = content.first(where: { $0["type"] as? String == "tool_use" && $0["id"] as? String == id }) else { return nil }
            return (id, record, block)
        }
    }

    func pending(_ call: OpenCall, source: String, agentType: String? = nil, agentName: String? = nil) -> ControlTranscriptPending {
        let input = call.block["input"].flatMap(JSONValue.init(any:))
        let fits = input.flatMap { try? JSONEncoder().encode($0).count }.map { $0 <= ClaudeTranscript.itemCap } ?? true
        return ControlTranscriptPending(id: call.id, uuid: index.records[call.record].uuid ?? "", source: source, agentType: agentType,
                                        agentName: agentName, name: call.block["name"] as? String ?? "",
                                        input: fits ? input : nil, clipped: fits ? nil : true)
    }
}

private struct BuiltPage {
    var page: ClaudeTranscriptPage
    var openAgents: [String: String?]
    var agents: [TranscriptAgent]
    var workflows: [TranscriptWorkflow]
}

/// One page over the active records: budget walk, reset, re-emission, text groups, main pending and commands.
private final class PageBuilder {
    private let reader: RecordReader
    private var index: ClaudeTranscriptIndex { reader.index }
    private let active: [Int]
    private var rawItems: [Int: [ControlTranscriptItem]] = [:]
    private lazy var messageMembers: [String: [Int]] = active.reduce(into: [:]) { members, record in
        if let message = index.records[record].messageID { members[message, default: []].append(record) }
    }
    private let encoder = JSONEncoder()
    private let detail: Bool

    init(reader: RecordReader, detail: Bool) {
        self.reader = reader
        self.detail = detail
        active = reader.index.activeRecords()
    }

    func page(_ request: ClaudeTranscriptRequest, id: String, source: String) -> BuiltPage {
        let budget = min(request.maxBytes, ClaudeTranscript.pageBudget)
        var page = ClaudeTranscriptPage(transcript: id, size: index.size, start: index.end, next: index.end,
                                        meta: index.meta, skipped: index.skipped)
        page.reset = request.held.map { $0 != id } == true || request.after.map { $0 > index.size || leftChain(before: $0) } == true
        if let after = request.after, !page.reset {
            (page.items, page.next) = forward(from: after, budget: budget)
            page.start = after
            if let skillsAt = index.meta.skillsAt, (after..<page.next).contains(skillsAt) { page.commands = commands() }
        } else {
            let before = page.reset ? nil : request.before
            page.items = backward(before: before ?? index.end + 1, budget: budget)
            page.start = page.items.first?.at ?? before ?? index.end
            page.next = before ?? index.end
            if before == nil { page.commands = commands() }
        }
        var agents: [String: String?] = [:]
        for call in reader.openCalls(where: isActive) {
            if RecordReader.isAgent(call) {
                agents[call.id] = (call.block["input"] as? [String: Any])?["name"] as? String
            } else {
                page.pending.append(reader.pending(call, source: source))
            }
        }
        return BuiltPage(
            page: page, openAgents: agents,
            agents: index.agents.values.filter { isActive($0.call) },
            workflows: index.workflows.values.filter { isActive($0.call) }
        )
    }

    // MARK: - Walks

    private func forward(from after: Int, budget: Int) -> ([ControlTranscriptItem], Int) {
        var items: [ControlTranscriptItem] = [], emitted = Set<String>(), used = 1, next = index.end
        for record in active[firstActive(atOrAfter: after)...] {
            let made = (reemitted(by: record, after: after) + self.items(of: record, after: after)).filter { !emitted.contains($0.uuid) }
            let cost = made.reduce(0) { $0 + size($1) + 1 }
            if !items.isEmpty, used + cost > budget {
                next = index.records[record].offset
                break
            }
            used += cost
            items += made
            emitted.formUnion(made.map(\.uuid))
        }
        return (items, next)
    }

    private func backward(before: Int, budget: Int) -> [ControlTranscriptItem] {
        var items: [ControlTranscriptItem] = [], used = 1
        for record in active[..<firstActive(atOrAfter: before)].reversed() {
            let made = self.items(of: record, after: nil)
            let cost = made.reduce(0) { $0 + size($1) + 1 }
            if !items.isEmpty, used + cost > budget { break }
            used += cost
            items.insert(contentsOf: made, at: 0)
        }
        return items
    }

    /// True when the last item-bearing record before `after` left the active records (rewind, retry).
    private func leftChain(before after: Int) -> Bool {
        var record = firstRecord(atOrAfter: after) - 1
        while record >= 0 {
            let entry = index.records[record]
            if entry.uuid != nil, !entry.sidechain || index.keepsSidechains {
                if isActive(record) { return false }
                if !raw(record).isEmpty { return true }
            }
            record -= 1
        }
        return false
    }

    // MARK: - Items

    /// The record's items with text folded into its message's first text item; on an `after` page a later block of a
    /// message that began before `after` yields that first item again.
    private func items(of record: Int, after: Int?) -> [ControlTranscriptItem] {
        raw(record).compactMap { item in
            guard item.kind == "text", let message = item.message else { return item }
            guard let head = group(message), head.uuid != item.uuid else { return group(message) }
            if let after, head.at < after, index.records[record].offset >= after { return head }
            return nil
        }
    }

    /// Tool items whose call sits before `after` and whose result is this record.
    private func reemitted(by record: Int, after: Int) -> [ControlTranscriptItem] {
        (index.closers[record] ?? []).flatMap { id -> [ControlTranscriptItem] in
            guard let call = index.toolUses[id], index.records[call].offset < after, isActive(call) else { return [] }
            return raw(call).filter { $0.kind == "tool" && $0.id == id }
        }
    }

    /// The message's text blocks merged into its first text item.
    private func group(_ message: String) -> ControlTranscriptItem? {
        let texts = (messageMembers[message] ?? []).flatMap { raw($0).filter { $0.kind == "text" && $0.message == message } }
        guard var head = texts.first else { return nil }
        guard texts.count > 1 else { return head }
        head.text = texts.compactMap(\.text).joined(separator: "\n\n")
        if texts.contains(where: { $0.clipped == true }) { head.clipped = true }
        return ClaudeTranscriptItems.capped(head)
    }

    private func raw(_ record: Int) -> [ControlTranscriptItem] {
        if let known = rawItems[record] { return known }
        let entry = index.records[record]
        var made: [ControlTranscriptItem] = []
        if entry.oversized {
            if let uuid = entry.uuid {
                var item = ControlTranscriptItem(kind: "oversized", uuid: uuid, at: entry.offset)
                item.bytes = entry.length
                made = [item]
            }
        } else if let object = reader.object(record) {
            made = decoded(object, at: entry.offset).map(namingAgent)
        }
        if !detail { made.removeAll { $0.kind == "turn" } }
        rawItems[record] = made
        return made
    }

    /// A task message about an Agent call comes `from` that agent: its name, else its description or type.
    private func namingAgent(_ item: ControlTranscriptItem) -> ControlTranscriptItem {
        guard item.channel == "task", let agent = item.id.flatMap({ index.agents[$0]?.wire }) else { return item }
        var item = item
        item.from = agent.name ?? agent.description ?? agent.agentType
        return item
    }

    // shortcut: one result record per tool record, as Claude Code writes one tool_use per record; upgrade if that changes
    private func decoded(_ object: [String: Any], at offset: Int) -> [ControlTranscriptItem] {
        let content = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
        guard let id = content.first(where: { $0["type"] as? String == "tool_use" })?["id"] as? String,
              let result = index.resultIndex(forToolUse: id)
        else { return ClaudeTranscriptItems.items(record: object, at: offset, result: nil, spilled: reader.spilled) }
        guard index.records[result].oversized else {
            return ClaudeTranscriptItems.items(record: object, at: offset, result: reader.object(result), spilled: reader.spilled)
        }
        // a result too big to read still closes its call
        let stub: [String: Any] = ["message": ["content": [["type": "tool_result", "tool_use_id": id, "content": ""]]]]
        return ClaudeTranscriptItems.items(record: object, at: offset, result: stub, spilled: reader.spilled).map { item in
            var item = item
            if item.kind == "tool", item.id == id { item.clipped = true }
            return item
        }
    }

    private func commands() -> [ControlTranscriptCommand] {
        let listings = index.skillListings.compactMap { record -> (isInitial: Bool, names: [String], content: String)? in
            guard let attachment = reader.object(record)?["attachment"] as? [String: Any] else { return nil }
            return (attachment["isInitial"] as? Bool ?? false, attachment["names"] as? [String] ?? [], attachment["content"] as? String ?? "")
        }
        let builtins = ClaudeCommandCatalog.builtins
        let taken = Set(builtins.map(\.name))
        return builtins + ClaudeCommandCatalog.skills(listings: listings).filter { !taken.contains($0.name) }
    }

    // MARK: - Lookup

    private func size(_ item: ControlTranscriptItem) -> Int { (try? encoder.encode(item).count) ?? 0 }

    private func isActive(_ record: Int) -> Bool {
        let at = lowerBound(active.count) { active[$0] < record }
        return at < active.count && active[at] == record
    }

    private func firstActive(atOrAfter offset: Int) -> Int { lowerBound(active.count) { index.records[active[$0]].offset < offset } }

    private func firstRecord(atOrAfter offset: Int) -> Int { lowerBound(index.records.count) { index.records[$0].offset < offset } }

    private func lowerBound(_ count: Int, _ below: (Int) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2
            if below(mid) { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
