import Dispatch
import Foundation

/// Pages of `<directory>/sessions/**/rollout-*-<id>.jsonl`, the Codex CLI's conversation log.
public final class CodexTranscript: @unchecked Sendable {
    static let missRetry: TimeInterval = 2

    private static let instances = Locked<[String: CodexTranscript]>([:])

    public static func instance(directory: String) -> CodexTranscript {
        instances.withLock { all in
            if let known = all[directory] { return known }
            let made = CodexTranscript(directory: directory)
            all[directory] = made
            return made
        }
    }

    private struct Cache {
        var paths: [String: String] = [:]
        var misses: [String: Date] = [:]
        var indexes: [(path: String, index: Locked<CodexTranscriptIndex>)] = []
        var titles: (modified: Date?, size: Int?, names: [String: String]) = (nil, nil, [:])
    }

    let directory: String
    let cacheLimit: Int
    private let now: @Sendable () -> Date
    private let cache = Locked(Cache())
    private let scanCount = Locked(0)

    /// How many indexes were built from scratch.
    var scans: Int { scanCount.withLock { $0 } }

    public init(directory: String, cacheLimit: Int = 8, now: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory
        self.cacheLimit = cacheLimit
        self.now = now
    }

    /// Blocking file reads; never on the main thread.
    public func page(_ request: ClaudeTranscriptRequest) -> Result<ClaudeTranscriptPage, ClaudeTranscriptError> {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard let id = SessionLauncher.plainSessionID(request.sessionID),
              let path = rolloutPath(for: id)
        else { return .failure(.notFound) }
        let built = index(for: path).withLock { index -> ClaudeTranscriptPage? in
            guard refresh(&index), let reader = CodexRowReader(index: index) else { return nil }
            return CodexPageBuilder(reader: reader).page(request, id: id)
        }
        guard var page = built else {
            evict(id: id, path: path)
            return .failure(.notFound)
        }
        if page.meta.title == nil, let title = threadTitle(for: id) {
            page.meta.title = title
        }
        return .success(page)
    }

    /// Finds the rollout JSONL file for `id` under `<directory>/sessions/` (newest date folders first).
    private func rolloutPath(for id: String) -> String? {
        let fm = FileManager.default
        if let known = cache.withLock({ $0.paths[id] }), fm.fileExists(atPath: known) { return known }
        let now = now()
        if let missed = cache.withLock({ $0.misses[id] }), now.timeIntervalSince(missed) < Self.missRetry { return nil }
        let found = locateRollout(id: id, fileManager: fm)
        cache.withLock {
            $0.paths[id] = found
            $0.misses[id] = found == nil ? now : nil
        }
        return found
    }

    private func locateRollout(id: String, fileManager fm: FileManager) -> String? {
        let sessions = (directory as NSString).appendingPathComponent("sessions")
        let direct = "\(sessions)/\(id).jsonl"
        if fm.fileExists(atPath: direct) { return direct }
        let suffix = "-\(id).jsonl"
        let exact = "\(id).jsonl"
        func search(_ dir: String, depth: Int) -> String? {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { return nil }
            for name in entries.sorted(by: >) {
                if name == exact || name.hasSuffix(suffix) { return "\(dir)/\(name)" }
            }
            guard depth > 0 else { return nil }
            for name in entries.sorted(by: >) {
                guard !name.hasPrefix("."), !name.hasSuffix(".jsonl") else { continue }
                if let hit = search("\(dir)/\(name)", depth: depth - 1) { return hit }
            }
            return nil
        }
        return search(sessions, depth: 3)
    }

    /// Reads `<directory>/session_index.jsonl` (cached by mtime + size) for the thread's latest `thread_name`.
    private func threadTitle(for id: String) -> String? {
        let path = (directory as NSString).appendingPathComponent("session_index.jsonl")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let modified = attributes[.modificationDate] as? Date
        let size = attributes[.size] as? Int
        if let cached = cache.withLock({ cache -> [String: String]? in
            guard cache.titles.modified == modified, cache.titles.size == size else { return nil }
            return cache.titles.names
        }) {
            return cached[id]
        }
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        var names: [String: String] = [:]
        for line in data.split(separator: 0x0A) {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let entryID = object["id"] as? String,
                  let name = (object["thread_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty
            else { continue }
            names[entryID] = name
        }
        cache.withLock { $0.titles = (modified, size, names) }
        return names[id]
    }

    private func index(for path: String) -> Locked<CodexTranscriptIndex> {
        cache.withLock { cache in
            if let at = cache.indexes.firstIndex(where: { $0.path == path }) {
                let entry = cache.indexes.remove(at: at)
                cache.indexes.append(entry)
                return entry.index
            }
            scanCount.withLock { $0 += 1 }
            let made = Locked(CodexTranscriptIndex(path: path))
            cache.indexes.append((path, made))
            if cache.indexes.count > cacheLimit { cache.indexes.removeFirst() }
            return made
        }
    }

    private func evict(id: String, path: String) {
        cache.withLock { cache in
            cache.paths.removeValue(forKey: id)
            cache.indexes.removeAll { $0.path == path }
        }
    }

    private func refresh(_ index: inout CodexTranscriptIndex) -> Bool {
        if index.extend() { return true }
        scanCount.withLock { $0 += 1 }
        index = CodexTranscriptIndex(path: index.path)
        return index.extend()
    }
}

// MARK: - Index

private enum CodexRowKind {
    case completedItem
    case turnAborted
    case compacted
    case legacyUserMessage
    case legacyAgentMessage
    case legacyReasoning
    case legacyToolCall
    case legacyToolOutput
    case ignored
}

private struct CodexRow {
    var offset: Int
    var length: Int
    var kind: CodexRowKind
}

private final class CodexTranscriptIndex {
    private static let chunk = 1 << 20
    private static let prefixLength = 4096

    let path: String
    private(set) var end = 0
    private(set) var rows: [CodexRow] = []
    private(set) var meta = ControlTranscriptMeta()
    /// True once modern `event_msg:item_completed` records appear; suppresses duplicate legacy records.
    private(set) var hasCompletedItems = false
    /// Session working directory from `session_meta` / `turn_context`, used to resolve relative `local_image` paths.
    private(set) var cwd: String?
    /// `item_completed` `UserMessage` row index -> immediately preceding `response_item:message(role=user)` row index.
    private(set) var userResponseRows: [Int: Int] = [:]
    private var lastUserResponseRow: Int?
    /// Legacy call pairing: `call_id` -> tool call row index.
    private(set) var callRows: [String: Int] = [:]
    /// Legacy call pairing: `call_id` -> tool output row index.
    private(set) var callResults: [String: Int] = [:]
    /// Legacy call pairing: tool output row index -> `call_id` it closed.
    private(set) var closer: [Int: String] = [:]

    private var prefix = Data()

    init(path: String) {
        self.path = path
    }

    func extend() -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let fileSize = try? handle.seekToEnd(), Int(fileSize) >= end else { return false }
        if !prefix.isEmpty {
            try? handle.seek(toOffset: 0)
            guard (try? handle.read(upToCount: prefix.count)) == prefix else { return false }
        }
        scan(handle)
        if prefix.count < Self.prefixLength, end > prefix.count {
            try? handle.seek(toOffset: 0)
            prefix = (try? handle.read(upToCount: min(Self.prefixLength, end))) ?? prefix
        }
        return true
    }

    private func scan(_ handle: FileHandle) {
        try? handle.seek(toOffset: UInt64(end))
        var buffer: [UInt8] = []
        var lineStart = end
        while let data = try? handle.read(upToCount: Self.chunk), !data.isEmpty {
            buffer.append(contentsOf: data)
            var from = 0
            while let newline = buffer[from...].firstIndex(of: 0x0A) {
                add(line: buffer[from..<newline], offset: lineStart)
                lineStart += newline - from + 1
                from = newline + 1
            }
            buffer.removeFirst(from)
        }
        end = lineStart
    }

    private func add(line: ArraySlice<UInt8>, offset: Int) {
        guard !line.isEmpty,
              let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any]
        else { return }
        let rowIndex = rows.count
        let type = object["type"] as? String ?? ""
        let payload = object["payload"] as? [String: Any]
        let kind: CodexRowKind
        switch type {
        case "event_msg":
            kind = classifyEvent(payload, rowIndex: rowIndex)
        case "response_item":
            kind = classifyResponseItem(payload, rowIndex: rowIndex)
        case "session_meta":
            if let dir = payload?["cwd"] as? String, !dir.isEmpty { cwd = dir }
            kind = .ignored
        case "turn_context":
            recordTurnContext(payload)
            kind = .ignored
        case "compacted":
            kind = .compacted
        default:
            kind = .ignored
        }
        rows.append(CodexRow(offset: offset, length: line.count, kind: kind))
    }

    private func classifyEvent(_ payload: [String: Any]?, rowIndex: Int) -> CodexRowKind {
        guard let payload, let eventType = payload["type"] as? String else { return .ignored }
        switch eventType {
        case "item_completed":
            hasCompletedItems = true
            if let item = payload["item"] as? [String: Any], item["type"] as? String == "UserMessage",
               let responseRow = lastUserResponseRow {
                userResponseRows[rowIndex] = responseRow
                lastUserResponseRow = nil
            }
            return .completedItem
        case "thread_settings_applied":
            if let settings = payload["thread_settings"] as? [String: Any] {
                if let model = settings["model"] as? String, !model.isEmpty { meta.model = model }
                if let effort = settings["reasoning_effort"] as? String, !effort.isEmpty { meta.effort = effort }
            }
            return .ignored
        case "turn_aborted":
            return .turnAborted
        case "user_message":
            return .legacyUserMessage
        case "agent_message":
            return .legacyAgentMessage
        case "agent_reasoning":
            return .legacyReasoning
        default:
            return .ignored
        }
    }

    private func classifyResponseItem(_ payload: [String: Any]?, rowIndex: Int) -> CodexRowKind {
        guard let payload, let itemType = payload["type"] as? String else { return .ignored }
        switch itemType {
        case "message":
            if payload["role"] as? String == "user" {
                lastUserResponseRow = rowIndex
            }
            return .ignored
        case "function_call", "custom_tool_call":
            if let callID = payload["call_id"] as? String, !callID.isEmpty {
                callRows[callID] = rowIndex
            }
            return .legacyToolCall
        case "function_call_output", "custom_tool_call_output":
            if let callID = payload["call_id"] as? String, !callID.isEmpty {
                callResults[callID] = rowIndex
                closer[rowIndex] = callID
            }
            return .legacyToolOutput
        default:
            return .ignored
        }
    }

    private func recordTurnContext(_ payload: [String: Any]?) {
        guard let payload else { return }
        if let dir = payload["cwd"] as? String, !dir.isEmpty { cwd = dir }
        if let model = payload["model"] as? String, !model.isEmpty { meta.model = model }
        if let effort = payload["effort"] as? String, !effort.isEmpty { meta.effort = effort }
    }
}

// MARK: - Row Reader

private final class CodexRowReader {
    let index: CodexTranscriptIndex
    private let handle: FileHandle
    private var objects: [Int: [String: Any]] = [:]

    init?(index: CodexTranscriptIndex) {
        guard let handle = FileHandle(forReadingAtPath: index.path) else { return nil }
        self.index = index
        self.handle = handle
    }

    deinit { try? handle.close() }

    func object(_ rowIndex: Int) -> [String: Any]? {
        if let known = objects[rowIndex] { return known }
        let row = index.rows[rowIndex]
        guard (try? handle.seek(toOffset: UInt64(row.offset))) != nil,
              let data = try? handle.read(upToCount: row.length),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        objects[rowIndex] = object
        return object
    }
}

// MARK: - Page Builder

private final class CodexPageBuilder {
    private static let readOnlyParsed: Set<String> = ["read", "search", "list_files"]
    private static let legacyReadOnlyTools: Set<String> = ["read_file", "list_dir", "grep_files", "web_search", "view_image"]

    private let reader: CodexRowReader
    private var index: CodexTranscriptIndex { reader.index }
    private let encoder = JSONEncoder()

    init(reader: CodexRowReader) {
        self.reader = reader
    }

    func page(_ request: ClaudeTranscriptRequest, id: String) -> ClaudeTranscriptPage {
        let budget = min(request.maxBytes, ClaudeTranscript.pageBudget)
        let size = index.end
        let reset = request.held.map { $0 != id } == true || request.after.map { $0 > size } == true
        var page = ClaudeTranscriptPage(transcript: id, size: size, start: size, next: size, reset: reset, meta: index.meta)
        if let after = request.after, !reset {
            (page.items, page.next) = forward(from: after, budget: budget)
            page.start = after
        } else {
            let before = reset ? nil : request.before
            page.items = backward(before: before ?? size + 1, budget: budget)
            page.start = page.items.first?.at ?? before ?? size
            page.next = before ?? size
        }
        return page
    }

    // MARK: - Walks

    private func forward(from after: Int, budget: Int) -> ([ControlTranscriptItem], Int) {
        var reemitted: [ControlTranscriptItem] = []
        var regular: [ControlTranscriptItem] = []
        var emittedToolIDs = Set<String>()
        var used = 1
        var next = index.end
        let startIndex = firstRow(atOrAfter: after)
        for rowIndex in startIndex..<index.rows.count {
            let hasItems = !reemitted.isEmpty || !regular.isEmpty
            if !index.hasCompletedItems,
               let callID = index.closer[rowIndex],
               let callRow = index.callRows[callID],
               index.rows[callRow].offset < after,
               !emittedToolIDs.contains(callID),
               let tool = legacyToolItem(rowIndex: callRow) {
                let cost = encodedSize(tool) + 1
                if hasItems, used + cost > budget {
                    next = index.rows[rowIndex].offset
                    break
                }
                used += cost
                reemitted.append(tool)
                emittedToolIDs.insert(callID)
                continue
            }
            let made = items(of: rowIndex)
            guard !made.isEmpty else { continue }
            let cost = made.reduce(0) { $0 + encodedSize($1) + 1 }
            if hasItems, used + cost > budget {
                next = index.rows[rowIndex].offset
                break
            }
            used += cost
            regular.append(contentsOf: made)
        }
        return (reemitted + regular, next)
    }

    private func backward(before: Int, budget: Int) -> [ControlTranscriptItem] {
        var items: [ControlTranscriptItem] = []
        var used = 1
        let limit = firstRow(atOrAfter: before)
        for rowIndex in (0..<limit).reversed() {
            let made = self.items(of: rowIndex)
            guard !made.isEmpty else { continue }
            let cost = made.reduce(0) { $0 + encodedSize($1) + 1 }
            if !items.isEmpty, used + cost > budget { break }
            used += cost
            items.insert(contentsOf: made, at: 0)
        }
        return items
    }

    private func firstRow(atOrAfter offset: Int) -> Int {
        var low = 0, high = index.rows.count
        while low < high {
            let mid = (low + high) / 2
            if index.rows[mid].offset < offset { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private func encodedSize(_ item: ControlTranscriptItem) -> Int {
        (try? encoder.encode(item).count) ?? 0
    }

    // MARK: - Items

    private func items(of rowIndex: Int) -> [ControlTranscriptItem] {
        let row = index.rows[rowIndex]
        switch row.kind {
        case .completedItem:
            return completedItem(rowIndex: rowIndex)
        case .turnAborted:
            let time = reader.object(rowIndex)?["timestamp"] as? String
            return [ControlTranscriptItem(kind: "interrupted", uuid: "abort-\(rowIndex)", at: row.offset, time: time)]
        case .compacted:
            guard !index.hasCompletedItems else { return [] }
            let time = reader.object(rowIndex)?["timestamp"] as? String
            return [ControlTranscriptItem(kind: "compact", uuid: "compact-\(rowIndex)", at: row.offset, time: time)]
        case .legacyUserMessage:
            guard !index.hasCompletedItems,
                  let object = reader.object(rowIndex),
                  let payload = object["payload"] as? [String: Any],
                  let text = (payload["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty
            else { return [] }
            var item = ControlTranscriptItem(kind: "user", uuid: "user-\(rowIndex)", at: row.offset, time: object["timestamp"] as? String)
            item.text = text
            item.promptSource = "typed"
            return [ClaudeTranscriptItems.capped(item)]
        case .legacyAgentMessage:
            guard !index.hasCompletedItems,
                  let object = reader.object(rowIndex),
                  let payload = object["payload"] as? [String: Any],
                  let text = (payload["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty
            else { return [] }
            var item = ControlTranscriptItem(kind: "text", uuid: "agent-\(rowIndex)", at: row.offset, time: object["timestamp"] as? String)
            item.text = text
            return [ClaudeTranscriptItems.capped(item)]
        case .legacyReasoning:
            guard !index.hasCompletedItems else { return [] }
            let time = reader.object(rowIndex)?["timestamp"] as? String
            return [ControlTranscriptItem(kind: "thinking", uuid: "think-\(rowIndex)", at: row.offset, time: time)]
        case .legacyToolCall:
            guard !index.hasCompletedItems, let tool = legacyToolItem(rowIndex: rowIndex) else { return [] }
            return [tool]
        case .legacyToolOutput, .ignored:
            return []
        }
    }

    private func completedItem(rowIndex: Int) -> [ControlTranscriptItem] {
        let row = index.rows[rowIndex]
        guard let object = reader.object(rowIndex),
              let payload = object["payload"] as? [String: Any],
              let item = payload["item"] as? [String: Any],
              let itemType = item["type"] as? String
        else { return [] }
        let time = object["timestamp"] as? String
        let baseUUID = (item["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "item-\(rowIndex)"
        switch itemType {
        case "UserMessage":
            return userMessageItem(item, rowIndex: rowIndex, uuid: baseUUID, at: row.offset, time: time)
        case "AgentMessage":
            return agentMessageItem(item, uuid: baseUUID, at: row.offset, time: time)
        case "Reasoning":
            return [reasoningItem(payload: payload, uuid: baseUUID, at: row.offset, time: time)]
        case "CommandExecution":
            return [commandExecutionItem(item, uuid: baseUUID, at: row.offset, time: time)]
        case "FileChange":
            return fileChangeItems(item, uuid: baseUUID, at: row.offset, time: time)
        case "McpToolCall":
            return [mcpToolItem(item, uuid: baseUUID, at: row.offset, time: time)]
        case "ImageView":
            return imageViewItem(item, uuid: baseUUID, at: row.offset, time: time)
        case "Extension":
            return extensionItem(item, uuid: baseUUID, at: row.offset, time: time)
        case "SubAgentActivity":
            return [subAgentItem(item, uuid: baseUUID, at: row.offset, time: time)]
        case "ContextCompaction":
            return [ControlTranscriptItem(kind: "compact", uuid: baseUUID, at: row.offset, time: time)]
        default:
            return []
        }
    }

    private func userMessageItem(_ item: [String: Any], rowIndex: Int, uuid: String, at offset: Int, time: String?) -> [ControlTranscriptItem] {
        let blocks = item["content"] as? [[String: Any]] ?? []
        let texts = blocks.compactMap { block -> String? in
            let type = block["type"] as? String ?? ""
            guard type == "text" || type == "input_text" || type == "Text",
                  let text = block["text"] as? String, !text.isEmpty
            else { return nil }
            return text
        }
        var made: [ControlTranscriptItem] = []
        let joined = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !joined.isEmpty {
            var user = ControlTranscriptItem(kind: "user", uuid: uuid, at: offset, time: time)
            user.text = joined
            user.promptSource = "typed"
            made.append(ClaudeTranscriptItems.capped(user))
        }
        let imageBlocks = blocks.filter {
            let type = $0["type"] as? String ?? ""
            return type == "local_image" || type == "image"
        }
        let dataURLs = pairedInputImages(forUserMessageRow: rowIndex)
        for (idx, block) in imageBlocks.enumerated() {
            let rawPath = block["path"] as? String ?? ""
            let resolved = Self.resolveImagePath(rawPath, cwd: index.cwd)
            let dataURL = idx < dataURLs.count ? dataURLs[idx] : nil
            made.append(buildImageItem(uuid: "\(uuid)#img\(idx)", at: offset, time: time, file: resolved, dataURL: dataURL))
        }
        if imageBlocks.isEmpty, !dataURLs.isEmpty {
            for (idx, dataURL) in dataURLs.enumerated() {
                made.append(buildImageItem(uuid: "\(uuid)#img\(idx)", at: offset, time: time, file: nil, dataURL: dataURL))
            }
        }
        return made
    }

    private func pairedInputImages(forUserMessageRow rowIndex: Int) -> [String] {
        guard let responseRow = index.userResponseRows[rowIndex],
              let object = reader.object(responseRow),
              let payload = object["payload"] as? [String: Any],
              let content = payload["content"] as? [[String: Any]]
        else { return [] }
        return content.compactMap { block in
            guard block["type"] as? String == "input_image",
                  let url = block["image_url"] as? String, !url.isEmpty
            else { return nil }
            return url
        }
    }

    private func buildImageItem(uuid: String, at offset: Int, time: String?, file: String?, dataURL: String?) -> ControlTranscriptItem {
        var image = ControlTranscriptItem(kind: "image", uuid: uuid, at: offset, time: time)
        image.file = file
        if let dataURL, let parsed = Self.parseDataURL(dataURL) {
            image.mediaType = parsed.mediaType
            image.bytes = parsed.bytes
            image.data = parsed.base64
        } else if let file {
            image.mediaType = Self.imageMediaType(for: file)
            if let size = (try? FileManager.default.attributesOfItem(atPath: file)[.size] as? Int) {
                image.bytes = size
            }
        }
        return ClaudeTranscriptItems.capped(image)
    }

    private func agentMessageItem(_ item: [String: Any], uuid: String, at offset: Int, time: String?) -> [ControlTranscriptItem] {
        let blocks = item["content"] as? [[String: Any]] ?? []
        let text = blocks.compactMap { block -> String? in
            let type = block["type"] as? String ?? ""
            guard type == "Text" || type == "text" || type == "output_text",
                  let value = block["text"] as? String, !value.isEmpty
            else { return nil }
            return value
        }.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return [] }
        var made = ControlTranscriptItem(kind: "text", uuid: uuid, at: offset, time: time)
        made.text = text
        return [ClaudeTranscriptItems.capped(made)]
    }

    private func reasoningItem(payload: [String: Any], uuid: String, at offset: Int, time: String?) -> ControlTranscriptItem {
        var made = ControlTranscriptItem(kind: "thinking", uuid: uuid, at: offset, time: time)
        if let start = payload["started_at_ms"] as? Int, let end = payload["completed_at_ms"] as? Int, end >= start {
            made.durationMs = end - start
        }
        return made
    }

    private func commandExecutionItem(_ item: [String: Any], uuid: String, at offset: Int, time: String?) -> ControlTranscriptItem {
        var tool = ControlTranscriptItem(kind: "tool", uuid: uuid, at: offset, time: time)
        tool.id = uuid
        tool.name = "Shell"
        tool.arg = Self.commandArgument(item["command"])
        if let parsed = item["parsed_cmd"] as? [[String: Any]], !parsed.isEmpty,
           parsed.allSatisfy({ Self.readOnlyParsed.contains($0["type"] as? String ?? "") }) {
            tool.readOnly = true
        }
        if let rawOutput = item["aggregated_output"] as? String, !rawOutput.isEmpty {
            let (output, cut) = ClaudeTranscriptItems.clip(rawOutput, ClaudeTranscript.clipBytes)
            tool.output = output
            if cut { tool.clipped = true }
        }
        let exitCode = item["exit_code"] as? Int
        let failed = (item["status"] as? String) == "failed" || (exitCode != nil && exitCode != 0)
        tool.exitCode = exitCode
        if failed {
            tool.isError = true
            tool.mark = exitCode.flatMap { $0 != 0 ? "exit \($0)" : nil } ?? "error"
        } else {
            tool.mark = "ok"
        }
        return ClaudeTranscriptItems.capped(tool)
    }

    private func fileChangeItems(_ item: [String: Any], uuid: String, at offset: Int, time: String?) -> [ControlTranscriptItem] {
        let changes = item["changes"] as? [String: Any] ?? [:]
        let failed = (item["status"] as? String) == "failed"
        let fallbackOutput = [item["stdout"] as? String, item["stderr"] as? String]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        if changes.isEmpty {
            var tool = ControlTranscriptItem(kind: "tool", uuid: uuid, at: offset, time: time)
            tool.id = uuid
            tool.name = "Edit"
            if !fallbackOutput.isEmpty {
                let (output, cut) = ClaudeTranscriptItems.clip(fallbackOutput, ClaudeTranscript.clipBytes)
                tool.output = output
                if cut { tool.clipped = true }
            }
            if failed { tool.isError = true }
            tool.mark = failed ? "error" : "ok"
            return [ClaudeTranscriptItems.capped(tool)]
        }
        return changes.keys.sorted().enumerated().map { idx, rawPath in
            let change = changes[rawPath] as? [String: Any] ?? [:]
            let path = Self.stripFileScheme(rawPath)
            let itemUUID = idx == 0 ? uuid : "\(uuid)#\(idx)"
            var tool = ControlTranscriptItem(kind: "tool", uuid: itemUUID, at: offset, time: time)
            tool.id = itemUUID
            let kind = change["type"] as? String ?? "update"
            tool.name = kind == "add" ? "Write" : (kind == "delete" ? "Delete" : "Edit")
            tool.file = path
            tool.arg = Self.lastComponent(path)
            if failed { tool.isError = true }
            if let diff = change["unified_diff"] as? String, !diff.isEmpty {
                let parsed = Self.parseUnifiedDiff(diff, budget: ClaudeTranscript.clipBytes)
                if !parsed.hunks.isEmpty {
                    tool.patch = parsed.hunks
                    if parsed.clipped { tool.clipped = true }
                    tool.mark = failed ? "error" : "+\(parsed.adds) \u{2212}\(parsed.dels)"
                } else {
                    let (output, cut) = ClaudeTranscriptItems.clip(diff, ClaudeTranscript.clipBytes)
                    tool.output = output
                    if cut { tool.clipped = true }
                    tool.mark = failed ? "error" : "ok"
                }
            } else {
                if !fallbackOutput.isEmpty {
                    let (output, cut) = ClaudeTranscriptItems.clip(fallbackOutput, ClaudeTranscript.clipBytes)
                    tool.output = output
                    if cut { tool.clipped = true }
                }
                tool.mark = failed ? "error" : "ok"
            }
            return ClaudeTranscriptItems.capped(tool)
        }
    }

    private func mcpToolItem(_ item: [String: Any], uuid: String, at offset: Int, time: String?) -> ControlTranscriptItem {
        let server = item["server"] as? String ?? ""
        let toolName = item["tool"] as? String ?? "mcp"
        var tool = ControlTranscriptItem(kind: "tool", uuid: uuid, at: offset, time: time)
        tool.id = uuid
        tool.name = server.isEmpty ? toolName : "\(server)__\(toolName)"
        if let args = item["arguments"] as? [String: Any], let key = args.keys.min() {
            tool.arg = args[key].map { $0 as? String ?? "\($0)" }
        }
        if item["readOnlyHint"] as? Bool == true { tool.readOnly = true }
        let result = item["result"] as? [String: Any]
        let resultError = result?["isError"] as? Bool == true
        let failed = (item["status"] as? String) == "failed" || resultError || item["error"] != nil
        let rawOutput = Self.mcpOutput(result: result, error: item["error"])
        if !rawOutput.isEmpty {
            let (output, cut) = ClaudeTranscriptItems.clip(rawOutput, ClaudeTranscript.clipBytes)
            tool.output = output
            if cut { tool.clipped = true }
        }
        if failed { tool.isError = true }
        tool.mark = failed ? "error" : "ok"
        return ClaudeTranscriptItems.capped(tool)
    }

    private func imageViewItem(_ item: [String: Any], uuid: String, at offset: Int, time: String?) -> [ControlTranscriptItem] {
        guard let rawPath = item["path"] as? String, !rawPath.isEmpty else { return [] }
        let path = Self.stripFileScheme(rawPath)
        var tool = ControlTranscriptItem(kind: "tool", uuid: uuid, at: offset, time: time)
        tool.id = uuid
        tool.name = "Read"
        tool.file = path
        tool.arg = Self.lastComponent(path)
        tool.readOnly = true
        tool.mark = "ok"
        return [ClaudeTranscriptItems.capped(tool)]
    }

    private func extensionItem(_ item: [String: Any], uuid: String, at offset: Int, time: String?) -> [ControlTranscriptItem] {
        let extKind = item["kind"] as? String ?? ""
        var tool = ControlTranscriptItem(kind: "tool", uuid: uuid, at: offset, time: time)
        tool.id = uuid
        if extKind == "web.search" {
            tool.name = "WebSearch"
            tool.arg = (item["query"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            tool.readOnly = true
            if let results = item["results"] as? [[String: Any]], !results.isEmpty {
                let formatted = results.compactMap { r -> String? in
                    let title = (r["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let url = (r["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let parts = [title, url].filter { !$0.isEmpty }
                    return parts.isEmpty ? nil : parts.joined(separator: "\n")
                }.joined(separator: "\n\n")
                if !formatted.isEmpty {
                    let (output, cut) = ClaudeTranscriptItems.clip(formatted, ClaudeTranscript.clipBytes)
                    tool.output = output
                    if cut { tool.clipped = true }
                }
            }
        } else {
            tool.name = extKind.isEmpty ? "Extension" : extKind
            tool.arg = (item["query"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        tool.mark = "ok"
        return [ClaudeTranscriptItems.capped(tool)]
    }

    private func subAgentItem(_ item: [String: Any], uuid: String, at offset: Int, time: String?) -> ControlTranscriptItem {
        var tool = ControlTranscriptItem(kind: "tool", uuid: uuid, at: offset, time: time)
        tool.id = uuid
        tool.name = "Agent"
        if let path = item["agent_path"] as? String, !path.isEmpty {
            tool.agentName = Self.lastComponent(path)
        }
        tool.agentType = item["kind"] as? String
        tool.mark = "done"
        return ClaudeTranscriptItems.capped(tool)
    }

    // MARK: - Legacy Tool Items

    private func legacyToolItem(rowIndex: Int) -> ControlTranscriptItem? {
        let row = index.rows[rowIndex]
        guard let object = reader.object(rowIndex),
              let payload = object["payload"] as? [String: Any]
        else { return nil }
        let callID = (payload["call_id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "call-\(rowIndex)"
        let name = payload["name"] as? String ?? "tool"
        var tool = ControlTranscriptItem(kind: "tool", uuid: callID, at: row.offset, time: object["timestamp"] as? String)
        tool.id = callID
        tool.name = name
        tool.arg = Self.legacyToolArgument(name: name, payload: payload)
        if Self.legacyReadOnlyTools.contains(name) { tool.readOnly = true }

        if let outRow = index.callResults[callID],
           let outObj = reader.object(outRow),
           let outPayload = outObj["payload"] as? [String: Any] {
            let rawOutput = Self.legacyOutputText(outPayload["output"])
            let (output, cut) = ClaudeTranscriptItems.clip(rawOutput, ClaudeTranscript.clipBytes)
            tool.output = output
            if cut { tool.clipped = true }
            if let code = Self.parseLegacyExitCode(from: rawOutput) {
                tool.exitCode = code
                if code != 0 {
                    tool.isError = true
                    tool.mark = "exit \(code)"
                } else {
                    tool.mark = "ok"
                }
            } else {
                tool.mark = "ok"
            }
        } else {
            tool.running = true
            tool.mark = "running"
        }
        return ClaudeTranscriptItems.capped(tool)
    }

    // MARK: - Helpers

    private static func stripFileScheme(_ path: String) -> String {
        path.hasPrefix("file://") ? String(path.dropFirst("file://".count)) : path
    }

    private static func resolveImagePath(_ rawPath: String, cwd: String?) -> String? {
        let trimmed = stripFileScheme(rawPath).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "-" else { return nil }
        if trimmed.hasPrefix("/") { return trimmed }
        guard let cwd, cwd.hasPrefix("/") else { return nil }
        return (cwd as NSString).appendingPathComponent(trimmed)
    }

    private static func parseDataURL(_ url: String) -> (mediaType: String, base64: String, bytes: Int)? {
        guard url.hasPrefix("data:"), let marker = url.range(of: ";base64,") else { return nil }
        let mediaType = String(url[url.index(url.startIndex, offsetBy: 5)..<marker.lowerBound])
        let base64 = String(url[marker.upperBound...])
        guard !base64.isEmpty else { return nil }
        let bytes = base64.utf8.count / 4 * 3 - base64.suffix(2).filter { $0 == "=" }.count
        return (mediaType.isEmpty ? "image" : mediaType, base64, max(0, bytes))
    }

    private static func imageMediaType(for path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        default: "image"
        }
    }

    private static func lastComponent(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    private static func commandArgument(_ raw: Any?) -> String? {
        if let text = raw as? String { return text.isEmpty ? nil : text }
        guard let parts = raw as? [String], !parts.isEmpty else { return nil }
        if parts.count == 3, parts[1] == "-lc" || parts[1] == "-c" {
            let shell = lastComponent(parts[0])
            if ["sh", "bash", "zsh", "fish"].contains(shell) { return parts[2] }
        }
        return parts.joined(separator: " ")
    }

    private static func mcpOutput(result: [String: Any]?, error: Any?) -> String {
        if let blocks = result?["content"] as? [[String: Any]] {
            let texts = blocks.compactMap { $0["text"] as? String }.filter { !$0.isEmpty }
            if !texts.isEmpty { return texts.joined(separator: "\n") }
        }
        if let text = error as? String { return text }
        if let dict = error as? [String: Any], let msg = dict["message"] as? String { return msg }
        return ""
    }

    private static func legacyToolArgument(name: String, payload: [String: Any]) -> String? {
        if let rawArgs = payload["arguments"] as? String,
           let args = (try? JSONSerialization.jsonObject(with: Data(rawArgs.utf8))) as? [String: Any] {
            if let cmd = args["command"] as? String ?? args["cmd"] as? String { return cmd }
            if let cmdArray = args["command"] as? [String] { return commandArgument(cmdArray) }
            if let path = args["path"] as? String ?? args["file_path"] as? String { return lastComponent(path) }
            if let key = args.keys.min(), let value = args[key] { return value as? String ?? "\(value)" }
        }
        if let input = payload["input"] as? String, !input.isEmpty {
            return String(input.prefix(120)).split(separator: "\n").first.map(String.init)
        }
        return nil
    }

    private static func legacyOutputText(_ raw: Any?) -> String {
        if let text = raw as? String { return text }
        if let blocks = raw as? [[String: Any]] {
            return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        return ""
    }

    private static func parseLegacyExitCode(from text: String) -> Int? {
        let prefix = "Exit code: "
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).prefix(4) {
            guard line.hasPrefix(prefix) else { continue }
            let rest = line.dropFirst(prefix.count).prefix { $0.isASCII && ($0.isNumber || $0 == "-") }
            if let code = Int(rest) { return code }
        }
        return nil
    }

    struct ParsedDiff {
        var hunks: [ControlTranscriptHunk]
        var adds: Int
        var dels: Int
        var clipped: Bool
    }

    private struct HunkHeader {
        var oldStart: Int
        var oldLines: Int
        var newStart: Int
        var newLines: Int
    }

    /// Parses standard unified diff hunks (`@@ -oldStart,oldLines +newStart,newLines @@`), clipping to `budget` bytes.
    static func parseUnifiedDiff(_ diff: String, budget: Int) -> ParsedDiff {
        var hunks: [ControlTranscriptHunk] = []
        var current: ControlTranscriptHunk?
        var adds = 0, dels = 0, remaining = budget
        var clipped = false

        func flush() {
            guard let hunk = current else { return }
            hunks.append(hunk)
            current = nil
        }

        for rawLine in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.hasPrefix("@@ "), let header = parseHunkHeader(line) {
                flush()
                current = ControlTranscriptHunk(oldStart: header.oldStart, oldLines: header.oldLines,
                                                newStart: header.newStart, newLines: header.newLines, lines: [])
                continue
            }
            guard var hunk = current else { continue }
            if line.hasPrefix("+") { adds += 1 } else if line.hasPrefix("-") { dels += 1 }
            let cost = line.utf8.count + 1
            if remaining >= cost {
                hunk.lines.append(line)
                remaining -= cost
            } else {
                clipped = true
            }
            current = hunk
        }
        flush()
        return ParsedDiff(hunks: hunks, adds: adds, dels: dels, clipped: clipped)
    }

    private static func parseHunkHeader(_ line: String) -> HunkHeader? {
        guard let afterOpen = line.range(of: "@@ -")?.upperBound,
              let closeRange = line.range(of: " @@", range: afterOpen..<line.endIndex)
        else { return nil }
        let parts = line[afterOpen..<closeRange.lowerBound].split(separator: " ")
        guard parts.count == 2, parts[1].hasPrefix("+") else { return nil }
        func range(_ token: Substring) -> (Int, Int)? {
            let nums = token.split(separator: ",")
            guard let start = Int(nums[0]) else { return nil }
            let count = nums.count > 1 ? (Int(nums[1]) ?? 1) : 1
            return (start, count)
        }
        guard let old = range(parts[0]), let new = range(parts[1].dropFirst()) else { return nil }
        return HunkHeader(oldStart: old.0, oldLines: old.1, newStart: new.0, newLines: new.1)
    }
}
