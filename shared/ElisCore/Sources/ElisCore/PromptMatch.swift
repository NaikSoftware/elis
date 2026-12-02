import Foundation

private nonisolated(unsafe) let nonKeyPattern = ScreenGrid.regex(#"[^a-z0-9]"#)
private nonisolated(unsafe) let headingPattern = ScreenGrid.regex(#"^#+\s*(.*)$"#, multiline: true)

public enum PromptKind: String, Sendable {
    case ask, permission, plan

    public init?(toolName: String) {
        switch toolName {
        case "AskUserQuestion": self = .ask
        case "ExitPlanMode": self = .plan
        case "Bash", "Write", "Edit", "WebFetch": self = .permission
        case let n where n.begins("mcp__"): self = .permission
        default: return nil
        }
    }
}

public struct PromptMatch: Sendable, Equatable {
    public var call: ControlTranscriptPending
    public var kind: PromptKind
    public var dialog: PromptDialog
    public var question: Int? // the shown question's index in input.questions; nil on Review

    public static func anchored(_ dialog: PromptDialog, _ call: ControlTranscriptPending) -> Bool { anchor(dialog, call) != nil }

    /// Nil when no pending call anchors to `dialog`, or two or more do: the panel sheet shows then.
    public static func match(_ dialog: PromptDialog?, pending: [ControlTranscriptPending]) -> PromptMatch? {
        guard let d = dialog else { return nil }
        let hits = pending.compactMap { c in
            anchor(d, c).flatMap { q in PromptKind(toolName: c.name).map { PromptMatch(call: c, kind: $0, dialog: d, question: q) } }
        }
        return hits.count == 1 ? hits[0] : nil
    }

    private static func anchor(_ d: PromptDialog, _ c: ControlTranscriptPending) -> Int?? {
        guard let kind = PromptKind(toolName: c.name), case let .object(input)? = c.input, c.clipped != true, source(d, c)
        else { return nil }
        func str(_ k: String) -> String { if case let .string(s)? = input[k] { s } else { "" } }
        if kind == .ask { return ask(d, input) }
        let ok = switch c.name {
        case "Bash": !str("command").trimmed.isEmpty && same(norm(d.boxed), norm(str("command")))
        case "Write": path(d, str("file_path")) && shows(d, str("content"))
        case "Edit": path(d, str("file_path")) && shows(d, str("new_string").trimmed.isEmpty ? str("old_string") : str("new_string"))
        case "WebFetch": url(d, str("url"))
        case "ExitPlanMode": plan(d, input)
        case let n: tool(d, n) && mcp(d, input)
        }
        return ok ? .some(nil) : nil
    }

    // "· from the" is an expected-state check; X is the model-chosen agent type or name.
    private static func source(_ d: PromptDialog, _ c: ControlTranscriptPending) -> Bool {
        let h = norm(d.header)
        if c.source == "main" { return !h.has("·fromthe") }
        // shortcut: a header X that only starts with the type or name anchors too (the 45-column header interleaves the
        // title's second word before "agent"), upgrade by reading X from the header's rows
        return [c.agentType, c.agentName].contains { x in
            let from = "·fromthe\(norm(x ?? ""))"
            guard !norm(x ?? "").isEmpty, let at = h.unicodeScalars.firstRange(of: from.unicodeScalars) else { return false }
            return h.unicodeScalars[at.upperBound...].firstRange(of: "agent".unicodeScalars) != nil
        }
    }

    private static func ask(_ d: PromptDialog, _ input: [String: JSONValue]) -> Int?? {
        let qs = maps(input["questions"])
        func text(_ q: [String: JSONValue], _ k: String) -> String { if case let .string(s)? = q[k] { s } else { "" } }
        func header(_ q: [String: JSONValue]) -> Bool {
            text(q, "header").trimmed.isEmpty || text(q, "header").utf16.count > 10 || has(norm(d.header), norm(text(q, "header")))
        }
        if qs.isEmpty { return nil }
        if d.review {
            let shown = d.reviewQuestions
            let matches = shown.count == qs.count && qs.indices.allSatisfy { same(norm(shown[$0]), norm(text(qs[$0], "question"))) && header(qs[$0]) }
            return matches ? .some(nil) : nil
        }
        let labels = d.options.filter { $0.number != nil }.map { norm($0.label) }
        for (i, q) in qs.enumerated() {
            let options = maps(q["options"])
            if !same(norm(d.question), norm(text(q, "question"))) || norm(d.question).isEmpty || !header(q) { continue }
            if options.isEmpty || labels.count < options.count { continue }
            if options.indices.allSatisfy({ same(labels[$0], norm(text(options[$0], "label"))) }) { return i }
        }
        return nil
    }

    // The header shows the path cut after "…" or relative to the cwd ("../"); whatever is left must end file_path.
    private static func path(_ d: PromptDialog, _ filePath: String) -> Bool {
        let h = Array(norm(d.header).utf16), p = norm(filePath), base = norm(baseName(filePath))
        if base.isEmpty || !has(norm(d.question), base) { return false }
        let dots = h.ranges(of: "../".utf16).last, ellipsis = h.ranges(of: "…".utf16).last
        let cut = max(ellipsis?.upperBound ?? 0, dots?.upperBound ?? 0)
        if cut == 0 { return h.reversed().starts(with: base.utf16.reversed()) }
        let tail = h[cut...]
        return tail.count >= base.utf16.count && p.utf16.reversed().starts(with: tail.reversed())
    }

    // A stale pending call on the same path must not anchor the next edit: the diff shows the text's first line.
    // shortcut: only the first 12 characters, so a line wrapped before them by deep indentation has no card; upgrade with a
    // width-aware join of the diff rows
    private static func shows(_ d: PromptDialog, _ text: String) -> Bool {
        guard let line = ScreenGrid.lines(text).map({ norm(String(String.UnicodeScalarView($0))) }).first(where: { !$0.isEmpty })
        else { return true }
        return norm(d.body).utf16.firstRange(of: line.utf16.prefix(12)) != nil
    }

    // The header names the tool by its title or its name; either holds the name's letters and digits.
    private static func tool(_ d: PromptDialog, _ name: String) -> Bool {
        func key(_ s: String) -> String { s.lowercased().replacing(nonKeyPattern, with: "") }
        let last = name.unicodeScalars.ranges(of: "__".unicodeScalars).last.map { String(name.unicodeScalars[$0.upperBound...]) } ?? name
        return has(key(d.header), key(last))
    }

    // "(MCP)" is an expected-state check; the box shows each argument as "key: value", apart from the server-written description.
    // shortcut: a value that is a prefix of the shown one still anchors, upgrade with a capture of several arguments' layout
    private static func mcp(_ d: PromptDialog, _ input: [String: JSONValue]) -> Bool {
        norm(d.header).ends("(MCP)") && !input.isEmpty && input.allSatisfy { k, v in
            var shown: [String] = []
            if case let .string(s) = v { shown.append(s) }
            shown.append(dartJSON(v))
            return shown.contains { !norm($0).isEmpty && has(norm(d.boxed), norm("\(k):\($0)")) }
        }
    }

    // boxed joins "url: <url>" and "prompt: <prompt>" with no separator, so the URL must end where "prompt:" starts.
    private static func url(_ d: PromptDialog, _ url: String) -> Bool {
        var u = norm(url)
        if u.ends("/") { u.unicodeScalars.removeLast() }
        return !u.isEmpty && (has(norm(d.boxed), "url:\(u)prompt:") || has(norm(d.boxed), "url:\(u)/prompt:"))
    }

    private static func plan(_ d: PromptDialog, _ input: [String: JSONValue]) -> Bool {
        if case let .string(file)? = input["planFilePath"], !file.isEmpty { return has(norm(d.footer), norm(baseName(file))) }
        guard case let .string(plan)? = input["plan"], let heading = plan.firstMatch(of: headingPattern)?.output[1].substring
        else { return false }
        return has(norm(d.body), norm(String(heading)))
    }

    private static func maps(_ v: JSONValue?) -> [[String: JSONValue]] {
        guard case let .array(items)? = v else { return [] }
        return items.compactMap { if case let .object(m) = $0 { m } else { nil } }
    }

    private static func norm(_ s: String) -> String { ScreenGrid.norm(s) }
    private static func same(_ a: String, _ b: String) -> Bool { a.utf16.elementsEqual(b.utf16) }
    private static func has(_ hay: String, _ needle: String) -> Bool { !needle.isEmpty && hay.has(needle) }
    private static func baseName(_ path: String) -> String {
        path.unicodeScalars.lastIndex(of: "/").map { String(path.unicodeScalars[path.unicodeScalars.index(after: $0)...]) } ?? path
    }
}

/// What the composer offers: keys only for `.matched`; `.unmatched` means "answer in the terminal".
public enum PromptState: Sendable, Equatable {
    case none
    case unmatched(PromptDialog) // a dialog with no single anchored call, or a grid without SGR
    case matched(PromptMatch)

    public static func read(_ grid: ScreenGrid, pending: [ControlTranscriptPending]) -> PromptState {
        guard let d = PromptDialog.read(grid) else { return .none }
        // without SGR the current tab and dim text cannot be told apart
        guard grid.colours, let m = PromptMatch.match(d, pending: pending) else { return .unmatched(d) }
        return .matched(m)
    }
}

// shortcut: JSONValue drops key order, so an object argument anchors only when its keys are sorted on screen; keep the order to upgrade
func dartJSON(_ value: JSONValue) -> String {
    switch value {
    case .null: "null"
    case let .bool(b): b ? "true" : "false"
    case let .number(n): dartNumber(n)
    case let .string(s): dartJSONString(s)
    case let .array(items): "[\(items.map(dartJSON).joined(separator: ","))]"
    case let .object(m): "{\(m.keys.sorted().map { "\(dartJSONString($0)):\(dartJSON(m[$0]!))" }.joined(separator: ","))}"
    }
}

// Dart decodes an integral JSON number in int64 range as an int; any other is a double, printed as Dart's double.toString.
private func dartNumber(_ n: Double) -> String {
    if n.rounded() == n && abs(n) < 9.223372036854775807e18 { return String(Int64(n)) }
    guard n.isFinite else { return "\(n)" }
    // Swift's description holds the same shortest round-trip digits; only the layout differs
    let parts = "\(abs(n))".split(separator: "e")
    let mantissa = parts[0]
    var digits = Array(mantissa.filter { $0 != "." })
    var point = (mantissa.firstIndex(of: ".").map { mantissa.distance(from: mantissa.startIndex, to: $0) } ?? mantissa.count)
        + (parts.count > 1 ? Int(parts[1]) ?? 0 : 0)
    while digits.count > 1 && digits[0] == "0" { digits.removeFirst(); point -= 1 }
    while digits.count > 1 && digits.last == "0" { digits.removeLast() }
    let k = digits.count, s = String(digits), sign = n < 0 ? "-" : ""
    if k <= point && point <= 21 { return sign + s + String(repeating: "0", count: point - k) + ".0" }
    if point > 0 && point <= 21 { return sign + s.prefix(point) + "." + s.dropFirst(point) }
    if point > -6 && point <= 0 { return sign + "0." + String(repeating: "0", count: -point) + s }
    let e = point - 1
    return sign + s.prefix(1) + (k > 1 ? "." + s.dropFirst() : "") + "e" + (e < 0 ? "-" : "+") + String(abs(e))
}

private func dartJSONString(_ s: String) -> String {
    var out = String.UnicodeScalarView(["\""])
    for c in s.unicodeScalars {
        let escaped: String? = switch c {
        case "\"": #"\""#
        case "\\": #"\\"#
        case "\n": #"\n"#
        case "\r": #"\r"#
        case "\t": #"\t"#
        case "\u{08}": #"\b"#
        case "\u{0C}": #"\f"#
        case _ where c.value < 0x20: String(format: "\\u%04x", c.value)
        default: nil
        }
        if let escaped { out.append(contentsOf: escaped.unicodeScalars) } else { out.append(c) }
    }
    out.append("\"")
    return String(out)
}
