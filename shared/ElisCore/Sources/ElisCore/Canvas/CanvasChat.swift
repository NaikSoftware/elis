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
                interruptedAfter: Bool = false, summary: ControlTranscriptItem? = nil, local: CanvasLocalPrompt.State? = nil) {
        self.id = id
        self.item = item
        self.group = group
        self.day = day
        self.interruptedAfter = interruptedAfter
        self.summary = summary
        self.local = local
        let found = Self.uniquePaths((item.map { [$0] } ?? []) + group.filter { $0.kind == "tool" })
        paths = Array(found.prefix(CanvasChat.maxPaths))
        morePaths = found.count - paths.count
    }

    private static func uniquePaths(_ items: [ControlTranscriptItem]) -> [String] {
        var seen = Set<String>()
        return items.flatMap { [$0.text, $0.arg, $0.args, $0.file, $0.command].compactMap { $0 }.flatMap(PathFinder.paths(in:)) }
            .filter { seen.insert($0).inserted }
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
        var rows: [CanvasChatRow] = []
        let lastStop = items.lastIndex { $0.kind == "interrupted" } ?? -1
        var run: [ControlTranscriptItem] = []
        var runEnd = 0
        func flush() {
            // thinking after the run's last call is not inside it
            let tail = run.reversed().prefix { $0.kind == "thinking" }.count
            let calls = Array(run.dropLast(tail))
            if calls.count >= 2 {
                rows.append(CanvasChatRow(id: "group-" + calls[0].uuid, group: calls, interruptedAfter: runEnd < lastStop))
            } else {
                rows += calls.map { CanvasChatRow(id: $0.uuid, item: $0) }
            }
            rows += run.suffix(tail).map { CanvasChatRow(id: $0.uuid, item: $0) }
            run = []
        }

        var shown: Date?
        for (n, item) in items.enumerated() {
            if item.kind == "compactSummary", run.isEmpty, let last = rows.last, let divider = last.item, divider.kind == "compact",
               last.summary == nil {
                rows[rows.count - 1] = CanvasChatRow(id: divider.uuid, item: divider, interruptedAfter: last.interruptedAfter, summary: item)
                continue
            }
            if let day = day(item, calendar), day != shown {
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
            rows.append(CanvasChatRow(id: item.uuid, item: item, interruptedAfter: n < lastStop))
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

    private static func day(_ item: ControlTranscriptItem, _ calendar: Calendar) -> Date? {
        guard let time = item.time else { return nil }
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
