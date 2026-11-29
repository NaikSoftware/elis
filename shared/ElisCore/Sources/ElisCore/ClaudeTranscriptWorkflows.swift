import Foundation

/// A Workflow tool call folded from the main records; the page enriches it from `journal.jsonl` and its script.
struct TranscriptWorkflow {
    var call: Int
    var id: String
    var name: String?
    var runId: String?
    var summary: String?
    var scriptPath: String?
    var inlineScript: String?
    var startedAt: String?
    var launched = false
    var ended: (state: String, at: String?)?
}

/// Parses Claude Code dynamic workflow scripts (`meta.phases`), `journal.jsonl` runs and live agent tails.
enum ClaudeTranscriptWorkflows {
    struct JournalEntry: Equatable {
        var id: String
        var label: String
        var phase: String?
        var done: Bool
        var tools: Int?
    }

    struct AgentSnapshot: Equatable {
        var modified: Date
        var size: Int?
        var startedAt: String?
        var activity: String?
    }

    static let headWindow = 4096
    static let tailWindow = 32 << 10
    static let activityLimit = 120

    /// Workflow name from `export const meta` or a `<name>-wf_<id>.js` script path.
    static func name(scriptPath: String?, script: String?) -> String? {
        if let script, let found = metaString("name", in: script), !found.isEmpty { return found }
        guard let scriptPath, !scriptPath.isEmpty else { return nil }
        var base = (scriptPath as NSString).lastPathComponent
        if base.hasSuffix(".js") { base = String(base.dropLast(3)) }
        if let run = base.range(of: "-wf_") { base = String(base[..<run.lowerBound]) }
        return base.isEmpty ? nil : base
    }

    /// Declared `phases: [{ title, detail }, ...]` from `export const meta` in a workflow script.
    static func phases(in script: String) -> [ControlTranscriptWorkflowPhase] {
        guard let block = metaBlock(in: script),
              let key = block.range(of: "phases"),
              let open = block[key.upperBound...].firstIndex(of: "["),
              let array = balanced(in: block, from: open, open: "[", close: "]")
        else { return [] }
        var out: [ControlTranscriptWorkflowPhase] = []
        var at = array.startIndex
        while at < array.endIndex {
            guard let brace = array[at...].firstIndex(of: "{"),
                  let object = balanced(in: array, from: brace, open: "{", close: "}")
            else { break }
            if let title = jsString("title", in: object), !title.isEmpty {
                let detail = jsString("detail", in: object).flatMap { $0.isEmpty ? nil : $0 }
                out.append(ControlTranscriptWorkflowPhase(title: title, detail: detail))
            }
            at = object.endIndex
        }
        return out
    }

    /// Reads `journal.jsonl`, folding `started` and `result` lines in launch order.
    static func journal(at path: String) -> (modified: Date, size: Int?, entries: [JournalEntry])? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attributes[.modificationDate] as? Date,
              let data = FileManager.default.contents(atPath: path)
        else { return nil }
        return (modified, attributes[.size] as? Int, parseJournal(data))
    }

    static func parseJournal(_ data: Data) -> [JournalEntry] {
        var entries: [JournalEntry] = []
        var byId: [String: Int] = [:]
        for line in data.split(separator: 0x0A) {
            guard !line.isEmpty,
                  let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let type = object["type"] as? String
            else { continue }
            switch type {
            case "started":
                guard let id = object["agentId"] as? String, !id.isEmpty else { continue }
                let label = (object["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
                let phase = (object["phase"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                if let at = byId[id] {
                    entries[at].label = label
                    entries[at].phase = phase
                } else {
                    byId[id] = entries.count
                    entries.append(JournalEntry(id: id, label: label, phase: phase, done: false, tools: nil))
                }
            case "result":
                guard let id = object["agentId"] as? String, let at = byId[id] else { continue }
                entries[at].done = true
                if let used = object["toolsUsed"] as? [Any] { entries[at].tools = used.count }
            default: continue
            }
        }
        return entries
    }

    /// Reads an agent JSONL's first timestamp and latest assistant activity from its head and tail.
    static func agentSnapshot(at path: String) -> AgentSnapshot? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let modified = attributes[.modificationDate] as? Date,
              let handle = FileHandle(forReadingAtPath: path)
        else { return nil }
        defer { try? handle.close() }
        let size = attributes[.size] as? Int
        let head = (try? handle.read(upToCount: headWindow)) ?? Data()
        let startedAt = firstTimestamp(head)
        let end = (try? handle.seekToEnd()) ?? 0
        let from = end > UInt64(tailWindow) ? end - UInt64(tailWindow) : 0
        try? handle.seek(toOffset: from)
        let tail = (try? handle.readToEnd()) ?? Data()
        let activity = latestActivity(tail, whole: from == 0)
        return AgentSnapshot(modified: modified, size: size, startedAt: startedAt, activity: activity)
    }

    static func firstTimestamp(_ data: Data) -> String? {
        for line in data.split(separator: 0x0A) {
            guard !line.isEmpty,
                  let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let stamp = object["timestamp"] as? String, !stamp.isEmpty
            else { continue }
            return stamp
        }
        return nil
    }

    static func latestActivity(_ data: Data, whole: Bool) -> String? {
        var lines = data.split(separator: 0x0A)
        if !whole, !lines.isEmpty { lines.removeFirst() }
        if data.last != 0x0A, !lines.isEmpty { lines.removeLast() }
        for line in lines.reversed() {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  object["type"] as? String == "assistant",
                  let blocks = (object["message"] as? [String: Any])?["content"] as? [[String: Any]]
            else { continue }
            for block in blocks.reversed() {
                switch block["type"] as? String {
                case "tool_use":
                    guard let rawName = block["name"] as? String, !rawName.isEmpty else { continue }
                    let display = rawName.components(separatedBy: "__").last ?? rawName
                    let input = block["input"] as? [String: Any] ?? [:]
                    let arg = ClaudeTranscriptItems.shortArgument(name: rawName, input: input)
                    let joined = arg.map { "\(display) · \($0)" } ?? display
                    return ClaudeTranscriptItems.clip(joined, activityLimit).0
                case "thinking":
                    return "Thinking…"
                default: continue
                }
            }
        }
        return nil
    }

    // MARK: - Minimal JS meta parsing

    private static func metaBlock(in script: String) -> Substring? {
        guard let anchor = script.range(of: "export const meta") ?? script.range(of: "const meta"),
              let open = script[anchor.upperBound...].firstIndex(of: "{")
        else { return nil }
        return balanced(in: script[...], from: open, open: "{", close: "}")
    }

    private static func metaString(_ key: String, in script: String) -> String? {
        metaBlock(in: script).flatMap { jsString(key, in: $0) }
    }

    private static func jsString(_ key: String, in text: Substring) -> String? {
        var search = text.startIndex
        while search < text.endIndex, let found = text[search...].range(of: key) {
            let prev = found.lowerBound == text.startIndex ? nil : text[text.index(before: found.lowerBound)]
            let beforeOK = prev.map { !($0.isLetter || $0.isNumber || $0 == "_") } ?? true
            var at = found.upperBound
            while at < text.endIndex, text[at].isWhitespace { at = text.index(after: at) }
            if beforeOK, at < text.endIndex, text[at] == ":" {
                at = text.index(after: at)
                while at < text.endIndex, text[at].isWhitespace { at = text.index(after: at) }
                if at < text.endIndex, let value = quoted(in: text, from: at) { return value }
            }
            search = found.upperBound
        }
        return nil
    }

    private static func quoted(in text: Substring, from start: Substring.Index) -> String? {
        let quote = text[start]
        guard quote == "'" || quote == "\"" else { return nil }
        var at = text.index(after: start)
        var out = ""
        var escaped = false
        while at < text.endIndex {
            let ch = text[at]
            if escaped {
                out.append(ch == "n" ? "\n" : ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == quote {
                return out
            } else {
                out.append(ch)
            }
            at = text.index(after: at)
        }
        return nil
    }

    private static func balanced(in text: Substring, from start: Substring.Index, open: Character, close: Character) -> Substring? {
        var depth = 0
        var quote: Character?
        var escaped = false
        var at = start
        while at < text.endIndex {
            let ch = text[at]
            if let q = quote {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == q {
                    quote = nil
                }
            } else if ch == "'" || ch == "\"" || ch == "`" {
                quote = ch
            } else if ch == open {
                depth += 1
            } else if ch == close {
                depth -= 1
                if depth == 0 { return text[start...at] }
            }
            at = text.index(after: at)
        }
        return nil
    }
}
