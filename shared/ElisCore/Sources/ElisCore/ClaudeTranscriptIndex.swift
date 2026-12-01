import Foundation

/// The index fields of one transcript line; record bodies are reread from the file by offset.
struct TranscriptRecord: Equatable {
    var uuid: String?
    var parent: String?
    var logicalParent: String?
    var offset: Int
    var length: Int
    var type: String
    var subtype: String?
    var sidechain: Bool
    var messageID: String?
    var oversized: Bool
}

/// An Agent call folded from the main records; the page resolves a launched one's state from its file.
struct TranscriptAgent {
    var call: Int
    var wire: ControlTranscriptAgent
    /// The `subagents/agent-<id>` name of a background agent or teammate, whose call returns at launch.
    var file: String?
    var launched = false
    var ended: (state: String, at: String?)?
}

/// A Claude Code transcript JSONL indexed once and extended per poll; only whole lines count.
final class ClaudeTranscriptIndex {
    static let chunk = 1 << 20
    static let lineWindow = 4 << 20
    static let prefixLength = 4096

    let path: String
    private(set) var end = 0
    private(set) var size = 0
    private(set) var records: [TranscriptRecord] = []
    private(set) var skipped = 0
    private(set) var openCalls: [String: Int] = [:]
    private(set) var meta = ControlTranscriptMeta()
    /// tool_use id → its record, kept after the call closes.
    private(set) var toolUses: [String: Int] = [:]
    /// Result record → the tool_use ids it closes.
    private(set) var closers: [Int: [String]] = [:]
    /// The `skill_listing` records since the last initial one.
    private(set) var skillListings: [Int] = []
    /// Agent tool_use id → its call.
    private(set) var agents: [String: TranscriptAgent] = [:]
    /// Workflow tool_use id → its call.
    private(set) var workflows: [String: TranscriptWorkflow] = [:]

    private var prefix = Data()
    private var byUUID: [String: Int] = [:]
    private var results: [String: Int] = [:]
    private var customTitle: String?
    private var aiTitle: String?
    // nil holds the place of a content-less enqueue, which a later dequeue takes
    private var queue: [String?] = []
    private var chainCache: (count: Int, chain: [Int])?
    private var activeCache: (count: Int, records: [Int])?
    // a subagent file is all sidechain records, so its calls fold only when they are kept
    let keepsSidechains: Bool

    init(path: String, keepsSidechains: Bool = false) {
        self.path = path
        self.keepsSidechains = keepsSidechains
    }

    /// Indexes lines appended since the last call; false when the file shrank, changed its head or is unreadable.
    func extend() -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let fileSize = try? handle.seekToEnd(), Int(fileSize) >= size else { return false }
        if !prefix.isEmpty {
            try? handle.seek(toOffset: 0)
            guard (try? handle.read(upToCount: prefix.count)) == prefix else { return false }
        }
        if prefix.count < Self.prefixLength, Int(fileSize) > prefix.count {
            try? handle.seek(toOffset: 0)
            prefix = (try? handle.read(upToCount: min(Self.prefixLength, Int(fileSize)))) ?? prefix
        }
        size = Int(fileSize)
        scan(handle)
        return true
    }

    func resultIndex(forToolUse id: String) -> Int? { results[id] }

    /// The record indices from the root to the leaf, the last kept record with a uuid.
    func activeChain() -> [Int] {
        if let cache = chainCache, cache.count == records.count { return cache.chain }
        var chain: [Int] = []
        var visited = Set<Int>()
        var next = records.lastIndex { $0.uuid != nil && (!$0.sidechain || keepsSidechains) }
        while let index = next, visited.insert(index).inserted {
            let record = records[index]
            if !record.sidechain || keepsSidechains { chain.append(index) }
            next = (record.parent ?? record.logicalParent).flatMap { byUUID[$0] }
        }
        chain.reverse()
        chainCache = (records.count, chain)
        return chain
    }

    /// The active chain plus every record sharing a `message.id` with it, and their calls' results: parallel tool calls
    /// chain off one another and each result off its own call, so all but one of each sit off the chain.
    func activeRecords() -> [Int] {
        if let cache = activeCache, cache.count == records.count { return cache.records }
        let chain = activeChain()
        let messages = Set(chain.compactMap { records[$0].messageID })
        var active = Set(chain)
        for (index, record) in records.enumerated() where (!record.sidechain || keepsSidechains) && record.messageID.map(messages.contains) == true {
            active.insert(index)
        }
        for (id, call) in toolUses where active.contains(call) {
            if let result = results[id] { active.insert(result) }
        }
        let sorted = active.sorted()
        activeCache = (records.count, sorted)
        return sorted
    }

    private func scan(_ handle: FileHandle) {
        try? handle.seek(toOffset: UInt64(end))
        var buffer: [UInt8] = []
        var lineStart = end
        // an oversized line is streamed through a field scanner to its newline instead of being held
        var skipping: (fields: TopLevelFieldScanner, length: Int)?
        while let data = try? handle.read(upToCount: Self.chunk), !data.isEmpty {
            buffer.append(contentsOf: data)
            var from = 0
            while let newline = buffer[from...].firstIndex(of: 0x0A) {
                if var skip = skipping {
                    skip.fields.feed(buffer[from..<newline])
                    skip.length += newline - from
                    addOversized(skip.fields, offset: lineStart, length: skip.length)
                    lineStart += skip.length + 1
                    skipping = nil
                } else {
                    add(line: buffer[from..<newline], offset: lineStart)
                    lineStart += newline - from + 1
                }
                from = newline + 1
            }
            buffer.removeFirst(from)
            if skipping == nil, buffer.count > Self.lineWindow { skipping = (TopLevelFieldScanner(), 0) }
            if var skip = skipping {
                skip.fields.feed(buffer)
                skip.length += buffer.count
                skipping = skip
                buffer.removeAll(keepingCapacity: true)
            }
        }
        end = lineStart
    }

    private func add(line: ArraySlice<UInt8>, offset: Int) {
        guard !line.isEmpty else { return }
        guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else {
            skipped += 1
            return
        }
        let message = object["message"] as? [String: Any]
        append(TranscriptRecord(
            uuid: object["uuid"] as? String, parent: object["parentUuid"] as? String,
            logicalParent: object["logicalParentUuid"] as? String, offset: offset, length: line.count,
            type: object["type"] as? String ?? "", subtype: object["subtype"] as? String,
            sidechain: object["isSidechain"] as? Bool ?? false, messageID: message?["id"] as? String, oversized: false
        ))
        fold(object, message: message, index: records.count - 1)
    }

    private func addOversized(_ fields: TopLevelFieldScanner, offset: Int, length: Int) {
        append(TranscriptRecord(
            uuid: fields.strings["uuid"], parent: fields.strings["parentUuid"], logicalParent: fields.strings["logicalParentUuid"],
            offset: offset, length: length, type: "", subtype: nil, sidechain: fields.sidechain, messageID: nil, oversized: true
        ))
        // a tool_result too big to parse closes the calls of the assistant record it names
        guard !fields.sidechain || keepsSidechains, let source = fields.strings["sourceToolAssistantUUID"].flatMap({ byUUID[$0] })
        else { return }
        for (id, call) in openCalls where call == source {
            close(id, by: records.count - 1)
            if agents[id]?.launched == false { agents[id]?.ended = ("done", nil) }
            if workflows[id]?.launched == false { workflows[id]?.ended = ("done", nil) }
        }
    }

    private func append(_ record: TranscriptRecord) {
        if let uuid = record.uuid { byUUID[uuid] = records.count }
        records.append(record)
    }

    private func fold(_ object: [String: Any], message: [String: Any]?, index: Int) {
        let sidechain = (object["isSidechain"] as? Bool ?? false) && !keepsSidechains
        switch object["type"] as? String {
        case "custom-title": customTitle = object["customTitle"] as? String ?? customTitle
        case "ai-title": aiTitle = object["aiTitle"] as? String ?? aiTitle
        case "last-prompt": meta.lastPrompt = object["lastPrompt"] as? String ?? meta.lastPrompt
        case "permission-mode": meta.permissionMode = object["permissionMode"] as? String ?? meta.permissionMode
        case "agent-name": meta.agentName = object["agentName"] as? String ?? meta.agentName
        case "continued-in": meta.continuedIn = object["continuedInSessionId"] as? String ?? meta.continuedIn
        case "pr-link":
            meta.pr = ControlTranscriptPR(prNumber: object["prNumber"] as? Int, prRepository: object["prRepository"] as? String,
                                          prUrl: object["prUrl"] as? String)
        case "cost-state":
            var cost = ControlTranscriptCost()
            cost.totalCostUSD = (object["totalCostUSD"] as? NSNumber)?.doubleValue
            cost.totalDuration = (object["totalDuration"] as? NSNumber)?.intValue
            cost.totalAPIDuration = (object["totalAPIDuration"] as? NSNumber)?.intValue
            cost.totalToolDuration = (object["totalToolDuration"] as? NSNumber)?.intValue
            cost.totalLinesAdded = (object["totalLinesAdded"] as? NSNumber)?.intValue
            cost.totalLinesRemoved = (object["totalLinesRemoved"] as? NSNumber)?.intValue
            meta.cost = cost
        case "queue-operation": foldQueue(object)
        case "attachment" where !sidechain:
            let attachment = object["attachment"] as? [String: Any]
            if attachment?["type"] as? String == "skill_listing" {
                meta.skillsAt = records[index].offset
                if attachment?["isInitial"] as? Bool == true { skillListings = [] }
                skillListings.append(index)
            } else if attachment?["type"] as? String == "queued_command",
                      (attachment?["origin"] as? [String: Any])?["kind"] as? String == "task-notification",
                      let prompt = attachment?["prompt"] as? String {
                endAgent(prompt, at: object["timestamp"] as? String)
            }
        case "assistant" where !sidechain:
            if let model = message?["model"] as? String, model != "<synthetic>" {
                meta.model = model
                meta.effort = object["effort"] as? String ?? meta.effort
            }
            for block in Self.blocks(message, type: "tool_use") {
                guard let id = block["id"] as? String else { continue }
                toolUses[id] = index
                if results[id] == nil { openCalls[id] = index }
                if ["Agent", "Task"].contains(block["name"] as? String) { foldAgentCall(id, block: block, object: object, index: index) }
                if block["name"] as? String == "Workflow" { foldWorkflowCall(id, block: block, object: object, index: index) }
                if block["name"] as? String == "TodoWrite", let todos = (block["input"] as? [String: Any])?["todos"] as? [[String: Any]] {
                    let folded = todos.compactMap { todo in
                        (todo["content"] as? String).map {
                            ControlTranscriptTodo(content: $0, status: todo["status"] as? String ?? "pending",
                                                  activeForm: todo["activeForm"] as? String)
                        }
                    }
                    meta.todos = folded.isEmpty ? nil : folded
                }
            }
        case "user" where !sidechain:
            for block in Self.blocks(message, type: "tool_result") {
                guard let id = block["tool_use_id"] as? String else { continue }
                close(id, by: index)
                if agents[id] != nil { foldAgentResult(id, block: block, object: object) }
                if workflows[id] != nil { foldWorkflowResult(id, block: block, object: object) }
            }
            if (object["origin"] as? [String: Any])?["kind"] as? String == "task-notification" {
                let text = message?["content"] as? String ?? Self.blocks(message, type: "text").compactMap { $0["text"] as? String }.joined()
                endAgent(text, at: object["timestamp"] as? String)
            }
        default: break
        }
        meta.title = customTitle ?? aiTitle
    }

    private func close(_ id: String, by result: Int) {
        results[id] = result
        openCalls[id] = nil
        closers[result, default: []].append(id)
    }

    // Claude Code 2.1.329 writes the queue only as these operations; its queued_command attachment is the delivery.
    private func foldQueue(_ object: [String: Any]) {
        let content = object["content"] as? String
        switch object["operation"] as? String {
        case "enqueue":
            queue.append(content)
            // a notification queued behind a busy turn already ends the agent
            if let content, content.contains("<task-notification>") { endAgent(content, at: object["timestamp"] as? String) }
        case "dequeue": if !queue.isEmpty { queue.removeFirst() }
        case "remove", "popAll":
            if let at = queue.firstIndex(where: { $0 == content }) ?? queue.firstIndex(where: { $0 == nil }) { queue.remove(at: at) }
        default: break
        }
        let queued = queue.compactMap { $0 }
        meta.queued = queued.isEmpty ? nil : queued
    }

    private func foldAgentCall(_ id: String, block: [String: Any], object: [String: Any], index: Int) {
        let input = block["input"] as? [String: Any]
        var wire = ControlTranscriptAgent(id: id, state: "running")
        wire.agentType = input?["subagent_type"] as? String
        wire.name = input?["name"] as? String
        wire.description = input?["description"] as? String
        wire.startedAt = object["timestamp"] as? String
        agents[id] = TranscriptAgent(call: index, wire: wire)
    }

    private func foldAgentResult(_ id: String, block: [String: Any], object: [String: Any]) {
        let result = object["toolUseResult"] as? [String: Any]
        agents[id]?.wire.agentId = result?["agentId"] as? String
        guard ["async_launched", "teammate_spawned"].contains(result?["status"] as? String) else {
            agents[id]?.ended = (block["is_error"] as? Bool == true ? "failed" : "done", object["timestamp"] as? String)
            return
        }
        agents[id]?.launched = true
        agents[id]?.file = result?["agentId"] as? String
        agents[id]?.wire.color = result?["color"] as? String
        if agents[id]?.wire.agentType == nil { agents[id]?.wire.agentType = result?["agent_type"] as? String }
    }

    private func foldWorkflowCall(_ id: String, block: [String: Any], object: [String: Any], index: Int) {
        let input = block["input"] as? [String: Any]
        let scriptPath = input?["scriptPath"] as? String
        let script = input?["script"] as? String
        workflows[id] = TranscriptWorkflow(
            call: index, id: id, name: ClaudeTranscriptWorkflows.name(scriptPath: scriptPath, script: script),
            scriptPath: scriptPath, inlineScript: script, startedAt: object["timestamp"] as? String
        )
    }

    private func foldWorkflowResult(_ id: String, block: [String: Any], object: [String: Any]) {
        let result = object["toolUseResult"] as? [String: Any]
        guard result?["status"] as? String == "async_launched" else {
            workflows[id]?.ended = (block["is_error"] as? Bool == true ? "failed" : "done", object["timestamp"] as? String)
            return
        }
        workflows[id]?.launched = true
        workflows[id]?.runId = result?["runId"] as? String
        if let name = result?["workflowName"] as? String, !name.isEmpty { workflows[id]?.name = name }
        workflows[id]?.summary = (result?["summary"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if let path = result?["scriptPath"] as? String, !path.isEmpty { workflows[id]?.scriptPath = path }
    }

    // Claude Code 2.1.329 ends a launched agent or workflow with `<task-notification>`; agents were only seen `completed`,
    // the other statuses come from its shell and workflow tasks.
    private func endAgent(_ text: String, at time: String?) {
        let states = ["completed": "done", "failed": "failed", "killed": "stopped", "stopped": "stopped"]
        guard let call = ClaudeTranscriptItems.tag("tool-use-id", in: text),
              agents[call] != nil || workflows[call] != nil,
              let state = ClaudeTranscriptItems.tag("status", in: text).flatMap({ states[$0] })
        else { return }
        if agents[call] != nil { agents[call]?.ended = (state, time) }
        if workflows[call] != nil { workflows[call]?.ended = (state, time) }
    }

    private static func blocks(_ message: [String: Any]?, type: String) -> [[String: Any]] {
        (message?["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == type }
    }
}

/// The short top-level string fields and `isSidechain` of one JSON object fed in pieces; nested keys never match.
struct TopLevelFieldScanner {
    private(set) var strings: [String: String] = [:]
    private(set) var sidechain = false
    private var depth = 0
    private var inString = false
    private var escaped = false
    private var expectsKey = true
    private var key: String?
    // nil while the current string is nested or too long to be an id
    private var token: [UInt8]?

    mutating func feed(_ bytes: some Sequence<UInt8>) {
        for byte in bytes {
            if inString {
                if escaped || byte != 0x22 {
                    escaped = !escaped && byte == 0x5C
                    if token != nil { token = token!.count < 256 ? token! + [byte] : nil }
                } else {
                    inString = false
                    closeString()
                }
                continue
            }
            switch byte {
            case 0x22: inString = true; token = depth == 1 ? [] : nil
            case 0x7B, 0x5B: depth += 1
            case 0x7D, 0x5D: depth -= 1
            case 0x3A where depth == 1: expectsKey = false
            case 0x2C where depth == 1: expectsKey = true; key = nil
            case 0x74 where depth == 1 && !expectsKey && key == "isSidechain": sidechain = true; key = nil
            default: break
            }
        }
    }

    private mutating func closeString() {
        guard let token, depth == 1 else { return }
        let text = String(decoding: token, as: UTF8.self)
        if expectsKey { key = text } else if let key { strings[key] = text }
        key = expectsKey ? key : nil
    }
}
