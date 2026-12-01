import Foundation

public enum ClaudeMode: String, Sendable { case manual, acceptEdits, plan, auto, bypass }

private nonisolated(unsafe) let rulePattern = ScreenGrid.regex(#"^─+( .* ─+)?$"#)
private nonisolated(unsafe) let spinnerPattern = ScreenGrid.regex(#"^[✶✻✽✢·] \S+…( \(|$)"#)
private nonisolated(unsafe) let waitingPattern =
    ScreenGrid.regex(#"^[✶✻✽✢·]\s+(Waiting for .+?)(?:\s+·\s+\d+\s+messages? hidden\b.*)?$"#)
private nonisolated(unsafe) let workflowLead = ScreenGrid.regex(#"^([◯●◐◌✓✔✗✕⊘])\s+(.+)$"#)
private nonisolated(unsafe) let workflowBar = ScreenGrid.regex(#"[▰▱]{2,}"#)
private nonisolated(unsafe) let fraction = ScreenGrid.regex(#"^(\d+)/(\d+)$"#)
private nonisolated(unsafe) let duration = ScreenGrid.regex(#"^\d+[dhms](?:\s*\d+[hms])*$"#)
private nonisolated(unsafe) let toolCall = ScreenGrid.regex(#"^(?:[\w.:-]+|[^(]+ \(MCP\))\("#)
private nonisolated(unsafe) let blinkedCall = ScreenGrid.regex(#"^(?:[A-Z][\w.:-]*|[^(]+ \(MCP\))\("#)
private nonisolated(unsafe) let pastePattern = ScreenGrid.regex(#"^\[Pasted text #\d+( \+\d+ lines)?\]$"#)
private nonisolated(unsafe) let shellsPattern = ScreenGrid.regex(#"·\s*(\d+)\s*shells?"#)
private nonisolated(unsafe) let agySpinner = ScreenGrid.regex(#"^[⣾⣽⣻⢿⡿⣟⣯⣷]\s+(\S.*)$"#)
private nonisolated(unsafe) let frame = ScreenGrid.regex(#"^[\s│┃|╭╮╰╯─━]+|[\s│┃|╭╮╰╯─━]+$"#)
private nonisolated(unsafe) let numbered = ScreenGrid.regex(#"^(?:[❯›>▶●]\s*)?(\d)[.)]\s+(.+)$"#)
private nonisolated(unsafe) let yesNo = ScreenGrid.regex(#"\[(?:y/N|Y/n|y/n)\]|\((?:y/n|Y/n|y/N)\)"#)
private let modes: [(String, ClaudeMode)] = [
    ("manual", .manual), ("acceptedits", .acceptEdits), ("planmode", .plan), ("automode", .auto), ("bypass", .bypass),
]

/// One dynamic workflow row drawn below Claude's mode line.
public struct ClaudeWorkflow: Sendable, Equatable {
    public var name: String
    public var progress: Double?
    public var count: String?
    public var elapsed: String?
    public var detail: String
    public var running: Bool
}

/// Claude Code's live state read from one grid frame; every rule compares width-agnostically.
/// Antigravity's (`agy`) input box, a `>` row between rules, reads into the same fields (`agy`).
public struct ClaudeScreen: Sendable, Equatable {
    private var blank: Bool
    public var agy = false
    public var bottomStack = false
    /// The spinner row or `esc to interrupt` on the footer: 2.1.329 drops the spinner row while reply text streams.
    public var busy = false
    public var pastePlaceholder = false
    public var input: String?
    public var draft = ""
    public var working: String?
    /// Background-wait status (`Waiting for 1 dynamic workflow to finish`), without marking the main prompt busy.
    public var waiting: String?
    public var limit: String?
    public var modeText: String?
    /// The input block's first row and its closing rule.
    public var inputRows: ScreenRows?
    public var streaming: ScreenRows?
    public var interrupted: Int?
    public var mode: ClaudeMode?
    public var shells = 0
    public var queued: [String] = []
    public var statusRows: [Int] = []
    public var workflows: [ClaudeWorkflow] = []

    private init(blank: Bool) { self.blank = blank }

    /// A single-frame reading; callers act on it only as plan B Task 18 says.
    public var dialog: Bool { !blank && !bottomStack }
    public var idle: Bool { bottomStack && !busy }

    // swiftlint:disable:next cyclomatic_complexity
    public static func read(_ g: ScreenGrid) -> ClaudeScreen {
        var s = ClaudeScreen(blank: g.blank)
        let n = g.rows.count
        func rule(_ r: Int) -> Bool { g.text(r).trimmed.contains(rulePattern) }

        // the last rule directly followed by a `❯` (or bash-mode `!`, or agy's `>`) row at column 0, then a closing rule
        var top = -1, bottom = -1
        var r = n - 2
        while r >= 0 && top < 0 {
            defer { r -= 1 }
            let next = g.text(r + 1)
            guard rule(r), next.begins("❯") || next.begins("!") || next == ">" || next.begins("> ") else { continue }
            for b in (r + 2)..<max(n, r + 2) where rule(b) {
                let agy = next.begins(">")
                if !agy || agyInputBox(g, r, b) {
                    (top, bottom) = (r, b)
                    s.agy = agy
                }
                break
            }
        }
        let above = top < 0 ? n : top

        if top >= 0 {
            s.bottomStack = true
            s.inputRows = ScreenRows(start: top + 1, end: bottom)
            func strip(_ t: String, _ i: Int) -> String { (i == 0 && !t.isEmpty ? String(t.unicodeScalars.dropFirst()) : t).trimmed }
            let rows = Array((top + 1)..<bottom)
            let input = rows.enumerated().map { strip(g.text($1), $0) }.joined(separator: "\n").trimmed
            s.input = input
            // agy draws its placeholder in a colour, not faint
            s.draft = rows.enumerated().map { strip(s.agy ? g.plain($1) : g.bright($1), $0) }.joined(separator: "\n").trimmed
            if s.draft == "Press up to edit queued messages" { s.draft = "" }
            s.pastePlaceholder = input.contains(pastePattern)

            var afterMode = false
            var footerRows: [String] = []
            for r in (bottom + 1)..<max(n, bottom + 1) {
                let t = g.text(r).trimmed
                if t.isEmpty { continue }
                if !afterMode && (t.has("mode on") || t.begins("⏸") || t.begins("⏵")) {
                    s.modeText = t
                    afterMode = true
                    continue
                }
                if afterMode {
                    footerRows.append(t)
                } else if footerRows.isEmpty && t.contains(workflowLead) && (t.contains(workflowBar) || t.has("/workflows")) {
                    afterMode = true
                    footerRows.append(t)
                } else {
                    s.statusRows.append(r)
                }
            }
            if !s.agy && !footerRows.isEmpty { s.workflows = parseWorkflows(footerRows) }
            if let m = s.modeText {
                let k = ScreenGrid.norm(m)
                s.mode = modes.first { k.has($0.0) }?.1
                s.shells = m.firstMatch(of: shellsPattern).flatMap { group($0, 1) }.flatMap { Int($0) } ?? 0
            }
            let footer = ScreenGrid.norm(((bottom + 1)..<max(n, bottom + 1)).map(g.text).joined()).lowercased()
            s.busy = s.agy ? footer.has("esctocancel") || footer.has("pressuptoeditqueuedmessages") : footer.has("esctointerrupt")
        }
        if s.agy {
            // agy's history and spinner rows follow none of Claude's markers below
            if s.busy { s.working = (0..<above).compactMap { g.text($0).firstMatch(of: agySpinner).flatMap { group($0, 1) } }.last }
            return s
        }

        var prompt = -1, spin = -1, wait = -1, reply = -1, limit = -1
        for r in 0..<above {
            let t = g.text(r)
            if t.contains(spinnerPattern) { spin = r }
            if t.contains(waitingPattern) { wait = r }
            if t.begins("⏺") { reply = r }
            if t.trimmedLeft.begins("⎿") && t.has("Interrupted") { s.interrupted = r }
            if limit <= max(prompt, reply) && (t.has("Usage limit reached") || t.has("Continuing automatically at")) { limit = r }
            guard t.begins("❯ ") else { continue }
            var p = [String(t.unicodeScalars.dropFirst(2)).trimmed]
            var e = r + 1
            while e < above && g.text(e).begins("  ") && !ScreenGrid.norm(g.text(e)).begins("⎿") {
                p.append(g.text(e).trimmed)
                e += 1
            }
            if e < n && ScreenGrid.norm(g.text(e)).begins("⎿Queued") {
                s.queued.append(p.joined(separator: " "))
            } else {
                prompt = r
            }
        }
        // the spinner and the limit live below the conversation: an older row of either is history
        let live = max(prompt, reply)
        if limit > live { s.limit = block(g, limit, above) }
        if wait > live && spin <= wait { s.waiting = g.text(wait).firstMatch(of: waitingPattern).flatMap { group($0, 1) }?.trimmed }
        if spin > live {
            s.busy = s.bottomStack
            var w = String(g.text(spin).unicodeScalars.dropFirst(2)).trimmed
            var r = spin + 1
            while w.has(" (") && !w.has(")") && r < above {
                let t = g.text(r).trimmed
                if t.isEmpty || rule(r) { break }
                w += " \(t)"
                r += 1
            }
            s.working = w
        }

        if s.busy {
            // `⏺ server - tool (MCP)(` may wrap; a running call blinks its ⏺ off, leaving the indent after a blank row
            // a collapsed call group's header is free text; its `⎿` row is what tells it from reply text
            func result(_ r: Int) -> Bool {
                var e = r + 1
                while e < above && g.text(e).begins("  ") && !ScreenGrid.norm(g.text(e)).begins("⎿") { e += 1 }
                return e < above && ScreenGrid.norm(g.text(e)).begins("⎿")
            }
            func call(_ r: Int) -> Bool {
                let t = g.text(r)
                if t.begins("⏺ ") { return String(block(g, r, above).unicodeScalars.dropFirst(2)).contains(toolCall) || result(r) }
                return t.begins("  ") && r > 0 && g.text(r - 1).trimmed.isEmpty && (block(g, r, above).contains(blinkedCall) || result(r))
            }

            if let start = ((prompt + 1)..<max(above, prompt + 1)).last(where: { g.text($0).begins("⏺ ") && !call($0) }) {
                var end = start
                for r in (start + 1)..<max(above, start + 1) {
                    let t = g.text(r)
                    if t.isEmpty { continue }
                    if !t.begins("  ") || call(r) { break }
                    end = r
                }
                s.streaming = ScreenRows(start: start, end: end)
            }
        }
        return s
    }

    /// Row `r` joined with its indented continuation rows.
    private static func block(_ g: ScreenGrid, _ r: Int, _ end: Int) -> String {
        var b = [g.text(r).trimmed]
        var i = r + 1
        while i < end && g.text(i).begins("  ") {
            b.append(g.text(i).trimmed)
            i += 1
        }
        return b.joined(separator: " ")
    }

    /// Parses workflow entries below the mode line, joining narrow-screen wraps before reading the bar and stats.
    private static func parseWorkflows(_ rows: [String]) -> [ClaudeWorkflow] {
        var entries: [(glyph: String, body: String)] = []
        for t in rows {
            if let m = t.firstMatch(of: workflowLead), let glyph = group(m, 1), let body = group(m, 2) {
                entries.append((glyph, body.trimmed))
            } else if let (glyph, prev) = entries.last {
                let midBar = (prev.ends("▰") || prev.ends("▱")) && (t.begins("▰") || t.begins("▱"))
                entries[entries.count - 1] = (glyph, midBar ? prev + t : "\(prev) \(t)")
            }
        }
        var out: [ClaudeWorkflow] = []
        for (glyph, body) in entries {
            let bar = body.firstMatch(of: workflowBar)
            if bar == nil && !body.has("/workflows") { continue }
            let running = ["◯", "◐", "◌"].contains(glyph)
            let name: String
            let rawAfter: String
            if let bar {
                name = String(body[..<bar.range.lowerBound]).trimmed
                rawAfter = String(body[bar.range.upperBound...]).trimmed
            } else if let firstDot = body.unicodeScalars.firstIndex(of: "·") {
                name = String(body[..<firstDot]).trimmed
                rawAfter = String(body.unicodeScalars[body.unicodeScalars.index(after: firstDot)...]).trimmed
            } else {
                name = body.trimmed
                rawAfter = ""
            }
            if name.isEmpty { continue }
            let truncated = rawAfter.begins("…")
            let after = truncated ? String(rawAfter.unicodeScalars.dropFirst()).trimmed : rawAfter
            var parts = after.components(separatedBy: "·").map(\.trimmed).filter {
                !$0.isEmpty && $0 != "…" && !$0.begins("/workflows")
            }
            var count: String?, elapsed: String?
            var progress: Double?
            if let first = parts.first, let f = first.firstMatch(of: fraction),
               let done = group(f, 1).flatMap({ Int($0) }), let total = group(f, 2).flatMap({ Int($0) }) {
                count = parts.removeFirst()
                progress = total > 0 ? min(max(Double(done) / Double(total), 0), 1) : 0
            }
            if progress == nil, let bar, !truncated {
                let glyphs = bar.output[0].substring.map { Array($0.unicodeScalars) } ?? []
                progress = Double(glyphs.filter { $0 == "▰" }.count) / Double(glyphs.count)
            }
            if let first = parts.first, first.contains(duration) { elapsed = parts.removeFirst() }
            out.append(ClaudeWorkflow(name: name, progress: progress, count: count, elapsed: elapsed,
                                      detail: parts.joined(separator: " · "), running: running))
        }
        return out
    }

    /// Tells agy's real input box from a prompt echo (`───\n> …`) followed later by a dialog's top rule.
    private static func agyInputBox(_ g: ScreenGrid, _ r: Int, _ b: Int) -> Bool {
        // agy's prompt echo draws a 60-col divider while its input box rules span the full width
        if g.text(r).trimmed.utf16.count != g.text(b).trimmed.utf16.count { return false }
        // on a coloured grid, a prompt echo's `>` is bold while the input box's `>` is not
        if g.colours && g.rows[r + 1].first?.bold == true { return false }
        var end = g.rows.count
        while end > b + 1 && g.text(end - 1).trimmed.isEmpty { end -= 1 }
        // below the box sit only background-task rows and the footer, packed directly under `b` with no blank gap or dialog
        for f in (b + 1)..<max(end, b + 1) {
            let t = g.text(f).trimmed
            if t.isEmpty || t.has("↑/↓") { return false }
        }
        return promptOptions(((b + 1)..<max(end, b + 1)).map(g.text).joined(separator: "\n")).isEmpty
    }

    /// Port of prompt.dart's `promptOptions`, keeping only the option keys: numbered choices running 1, 2, 3…
    /// in the last 16 rows, else y/n when the screen ends in a [y/N] question.
    private static func promptOptions(_ screen: String) -> [String] {
        let lines = ScreenGrid.lines(screen).suffix(16).map { String(String.UnicodeScalarView($0)).replacing(frame, with: "") }
        var found: [String] = []
        for l in lines {
            guard let m = l.firstMatch(of: numbered), let key = group(m, 1) else { continue }
            if key == "1" { found.removeAll() } // a later list replaces an earlier one
            if key == "\(found.count + 1)" { found.append(key) }
        }
        if found.count >= 2 { return found }
        if let last = lines.last(where: { !$0.trimmed.isEmpty }), last.contains(yesNo) { return ["y", "n"] }
        return []
    }

    private static func group(_ m: Regex<AnyRegexOutput>.Match, _ i: Int) -> String? { m.output[i].substring.map(String.init) }
}

/// Dart's `String` operations: code-unit comparisons, not Character equivalence, and Dart's whitespace for trims.
private extension String {
    var trimmed: String { trimmedLeft.trimmedRight }
    var trimmedLeft: String { String(String.UnicodeScalarView(unicodeScalars.drop { ScreenGrid.dartSpace($0) })) }
    var trimmedRight: String {
        String(String.UnicodeScalarView(unicodeScalars.reversed().drop { ScreenGrid.dartSpace($0) }.reversed()))
    }
    func begins(_ p: String) -> Bool { unicodeScalars.starts(with: p.unicodeScalars) }
    func ends(_ p: String) -> Bool { unicodeScalars.reversed().starts(with: p.unicodeScalars.reversed()) }
    func has(_ p: String) -> Bool { unicodeScalars.firstRange(of: p.unicodeScalars) != nil }
}
