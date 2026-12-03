import Foundation

/// One chat row: an item, a run of consecutive tool calls (`group`), or a day separator (`day`).
public struct CanvasChatRow: Equatable, Sendable, Identifiable {
    public var id: String
    public var item: ControlTranscriptItem?
    public var group: [ControlTranscriptItem] = []
    public var day: Date?
    /// An `interrupted` item follows: an open call reads "stopped".
    public var interruptedAfter = false
    /// The `compactSummary` folded under a `compact` row.
    public var summary: ControlTranscriptItem?
    public var paths: [String] = []
    public var morePaths = 0
    /// Set on a composer prompt not yet in the transcript.
    public var local: CanvasLocalPrompt.State?

    public init(id: String, item: ControlTranscriptItem? = nil, group: [ControlTranscriptItem] = [], day: Date? = nil,
                interruptedAfter: Bool = false, summary: ControlTranscriptItem? = nil, local: CanvasLocalPrompt.State? = nil,
                found: (ControlTranscriptItem) -> [String] = CanvasChatRow.itemPaths) {
        self.id = id
        self.item = item
        self.group = group
        self.day = day
        self.interruptedAfter = interruptedAfter
        self.summary = summary
        self.local = local
        var seen = Set<String>()
        let all = ((item.map { [$0] } ?? []) + group.filter { $0.kind == "tool" }).flatMap(found).filter { seen.insert($0).inserted }
        paths = Array(all.prefix(CanvasChat.maxPaths))
        morePaths = all.count - paths.count
    }

    /// The strings of an item a path is looked for in.
    static func searched(_ item: ControlTranscriptItem) -> [String] {
        [item.text, item.arg, item.args, item.file, item.command].compactMap { $0 }
    }

    public static func itemPaths(_ item: ControlTranscriptItem) -> [String] { searched(item).flatMap(PathFinder.paths(in:)) }
}

/// What `CanvasChat.rows` derived from item strings on the last pass, so a long chat polled again parses only what is new.
public struct CanvasChatMemo: Sendable {
    /// By item uuid: the strings searched and what they held. An unchanged item keeps its strings' storage, so `==` is cheap.
    private var paths: [String: (searched: [String], found: [String])] = [:]
    private var days: [String: Date?] = [:]
    public init() {}

    var count: Int { paths.count + days.count }

    mutating func paths(_ item: ControlTranscriptItem, last: CanvasChatMemo) -> [String] {
        let searched = CanvasChatRow.searched(item)
        if let hit = paths[item.uuid] ?? last.paths[item.uuid], hit.searched == searched {
            paths[item.uuid] = hit
            return hit.found
        }
        let found = searched.flatMap(PathFinder.paths(in:))
        paths[item.uuid] = (searched, found)
        return found
    }

    mutating func day(_ time: String, last: CanvasChatMemo, _ parse: (String) -> Date?) -> Date? {
        let day = days[time] ?? last.days[time] ?? parse(time)
        days[time] = day
        return day
    }
}

public enum CanvasSubagentState: Sendable { case running, finished, stopped }

/// A port of the phone's `chatRows` (`mobile/lib/chat/rows.dart`) and its row wording (`items.dart`).
public enum CanvasChat {
    public static let maxPaths = 6

    /// Oldest first, for a top-to-bottom list; a day row sits above each day's first item.
    /// A `compactSummary` right after a `compact` folds into the divider's row.
    /// Two or more consecutive tool calls share one row keyed by the first, so a poll that grows it keeps the id;
    /// thinking between them joins it, and Agent/Workflow calls and calls in `pending` keep their own.
    public static func rows(_ items: [ControlTranscriptItem], pending: Set<String>, calendar: Calendar = .current) -> [CanvasChatRow] {
        var memo = CanvasChatMemo()
        return rows(items, pending: pending, calendar: calendar, memo: &memo)
    }

    /// `memo` keeps only what this pass used, so it holds no more than the items given; one memo serves one calendar.
    public static func rows(_ items: [ControlTranscriptItem], pending: Set<String>, calendar: Calendar = .current,
                            memo: inout CanvasChatMemo) -> [CanvasChatRow] {
        let last = memo
        var next = CanvasChatMemo()
        defer { memo = next }
        func found(_ item: ControlTranscriptItem) -> [String] { next.paths(item, last: last) }
        var rows: [CanvasChatRow] = []
        let lastStop = items.lastIndex { $0.kind == "interrupted" } ?? -1
        var run: [ControlTranscriptItem] = []
        var runEnd = 0
        func flush() {
            // thinking after the run's last call is not inside it
            let tail = run.reversed().prefix { $0.kind == "thinking" }.count
            let calls = Array(run.dropLast(tail))
            if calls.count >= 2 {
                rows.append(CanvasChatRow(id: "group-" + calls[0].uuid, group: calls, interruptedAfter: runEnd < lastStop, found: found))
            } else {
                rows += calls.map { CanvasChatRow(id: $0.uuid, item: $0, found: found) }
            }
            rows += run.suffix(tail).map { CanvasChatRow(id: $0.uuid, item: $0, found: found) }
            run = []
        }

        var shown: Date?
        for (n, item) in items.enumerated() {
            if item.kind == "compactSummary", run.isEmpty, let last = rows.last, let divider = last.item, divider.kind == "compact",
               last.summary == nil {
                rows[rows.count - 1] = CanvasChatRow(id: divider.uuid, item: divider, interruptedAfter: last.interruptedAfter, summary: item, found: found)
                continue
            }
            if let day = item.time.flatMap({ next.day($0, last: last) { day($0, calendar) } }), day != shown {
                flush()
                let parts = calendar.dateComponents([.year, .month, .day], from: day)
                let id = String(format: "day-%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
                rows.append(CanvasChatRow(id: id, day: day))
                shown = day
            }
            if item.kind == "tool", !isAgent(item), !isWorkflow(item), !pending.contains(item.id ?? "") {
                run.append(item)
                runEnd = n
                continue
            }
            if item.kind == "thinking", !run.isEmpty {
                run.append(item)
                continue
            }
            flush()
            rows.append(CanvasChatRow(id: item.uuid, item: item, interruptedAfter: n < lastStop, found: found))
        }
        flush()
        return rows
    }

    /// The first three distinct tools, an MCP tool by its own name, then a count: `Read, Grep, search and 5 other calls`.
    public static func runLabel(_ calls: [ControlTranscriptItem]) -> String {
        let tools = calls.filter { $0.kind == "tool" }
        var names: [String] = []
        for tool in tools {
            let name = (tool.name ?? "tool").components(separatedBy: "__").last ?? ""
            if names.count < 3, !names.contains(name) { names.append(name) }
        }
        let rest = tools.count - names.count
        let list = names.joined(separator: ", ")
        return rest == 0 ? list : "\(list) and \(rest) other \(rest == 1 ? "call" : "calls")"
    }

    public static func runMark(_ calls: [ControlTranscriptItem], promptMark: (String) -> String?, stopped: Bool) -> String {
        let tools = calls.filter { $0.kind == "tool" }
        if tools.contains(where: { $0.running == true }) { return stopped ? "stopped" : "◯ running" }
        let failed = tools.filter { $0.rejected == true || $0.isError == true || toolMark($0, promptMark: promptMark).hasPrefix("✗") }.count
        return failed > 0 ? "✗ \(failed)" : "✓"
    }

    /// A prompt's own mark replaces the call's.
    public static func toolMark(_ call: ControlTranscriptItem, promptMark: (String) -> String?) -> String {
        if call.rejected == true { return "Rejected" }
        return call.id.flatMap(promptMark) ?? markText(call.mark)
    }

    public static func markText(_ mark: String?) -> String {
        switch mark {
        case nil: ""
        case "ok": "✓"
        case "error": "✗"
        case "done": "✓ done"
        case let mark? where mark.hasPrefix("exit "): "✗ " + mark
        case let mark?: mark
        }
    }

    public static func subagentState(_ call: ControlTranscriptItem, interruptedAfter: Bool, gone: Bool) -> CanvasSubagentState {
        if call.running != true || call.mark == "done" || call.mark == "error" { return .finished }
        return interruptedAfter || gone ? .stopped : .running
    }

    /// The call's `arg`, else the script name or summary its output names.
    public static func workflowName(_ call: ControlTranscriptItem) -> String {
        if let arg = call.arg, !arg.isEmpty { return arg }
        guard let output = call.output, !output.isEmpty else { return "" }
        return [workflowScript, workflowSummary].lazy.compactMap { first($0, in: output) }.first ?? ""
    }

    /// Text another session, a teammate or a background task sent, as one line.
    public static func messageTitle(_ message: ControlTranscriptItem) -> (title: String, failed: Bool) {
        if message.channel == "task" {
            let verb = switch message.status {
            case "failed": "failed"
            case "killed", "stopped": "stopped"
            default: "finished"
            }
            let title = message.from.map { "\($0) \(verb)" } ?? message.summary ?? "Background task \(verb)"
            return (title, verb == "failed")
        }
        let body = message.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let gist = message.summary ?? body.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return ("Message from \(message.from ?? "another session")" + (gist.isEmpty ? "" : " · " + gist), false)
    }

    public static func thought(_ thinking: ControlTranscriptItem) -> String {
        thinking.durationMs.map { "Thought for \(Int((Double($0) / 1000).rounded()))s" } ?? "Thought"
    }

    /// `67 B`, `12 KB` or `2.3 MB`, in binary units.
    public static func byteSize(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return "\(Int((Double(bytes) / 1024).rounded())) KB" }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }

    private static func isAgent(_ item: ControlTranscriptItem) -> Bool { item.name == "Agent" || item.name == "Task" }

    private static func isWorkflow(_ item: ControlTranscriptItem) -> Bool { item.name == "Workflow" }

    private static func day(_ time: String, _ calendar: Calendar) -> Date? {
        let date = (try? Date(time, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(time, strategy: Date.ISO8601FormatStyle()))
        return date.map(calendar.startOfDay(for:))
    }

    private static let workflowScript = try! NSRegularExpression( // swiftlint:disable:this force_try
        pattern: #"^Script file:\s*.+/([^/\n]+?)(?:-wf_[a-zA-Z0-9-]+)?\.js$"#, options: .anchorsMatchLines)
    private static let workflowSummary = try! NSRegularExpression(pattern: #"^Summary:\s*(.+)$"#, options: .anchorsMatchLines) // swiftlint:disable:this force_try

    private static func first(_ pattern: NSRegularExpression, in text: String) -> String? {
        guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return text[range].trimmingCharacters(in: .whitespaces)
    }
}
