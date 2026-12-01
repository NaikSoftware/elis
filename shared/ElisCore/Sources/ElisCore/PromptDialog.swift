private nonisolated(unsafe) let solidPattern = ScreenGrid.regex(#"^─+( .* ─+)?$"#)
private nonisolated(unsafe) let dashedPattern = ScreenGrid.regex(#"^╌+$"#)
private nonisolated(unsafe) let numberedPattern = ScreenGrid.regex(#"^(\s*(?:❯\s*)?)(\d+)\.\s+(\[([ ✔])\]\s+)?"#)
private nonisolated(unsafe) let unnumberedPattern = ScreenGrid.regex(#"^(\s*(?:❯\s*)?)(\[([ ✔])\]\s+)?"#)
private nonisolated(unsafe) let tabBarPattern = ScreenGrid.regex(#"^(←\s+)?[☐☒✔]\s"#)
private nonisolated(unsafe) let conversationPattern = ScreenGrid.regex(#"^(⏺|▔|❯ [^\s\d])"#)
private nonisolated(unsafe) let conversationStart = ScreenGrid.regex(#"^(⏺|▔)"#)
private nonisolated(unsafe) let boxEdge = ScreenGrid.regex(#"^│ ?"#)

public struct DialogOption: Sendable, Equatable {
    public var number: Int? // from the "N. " prefix; nil for Submit, Next and an unnumbered "Chat about this"
    public var label: String // joined across wraps, without the preview box and the "[ ]" mark
    public var checked: Bool? // "[ ]" false, "[✔]" true, nil without a box
    public var cursor: Bool // "❯" on this row
    public var belowRule: Bool // under the list's closing rule ("Chat about this")
    public var row: Int, lastRow: Int // grid rows this option and its description span
}

/// The prompt dialog at the bottom of a Claude Code grid, split into regions; every rule compares width-agnostically.
public struct PromptDialog: Sendable, Equatable {
    public var top: Int // first grid row of the dialog: the rule above the tab bar or title
    public var header: String, body: String, boxed: String, question: String, footer: String
    public var options: [DialogOption]
    public var review: Bool, preview: Bool
    public var answers: [String], reviewQuestions: [String]

    public var cursorOption: DialogOption? { options.first { $0.cursor } }

    public func numbered(_ label: String) -> DialogOption? {
        options.first { $0.number != nil && ScreenGrid.norm($0.label).utf16.elementsEqual(ScreenGrid.norm(label).utf16) }
    }

    /// Nil when the grid has no numbered option row below the conversation.
    public static func read(_ g: ScreenGrid) -> PromptDialog? {
        let s = Rows(g: g)
        // scanned upward from the bottom, so the conversation above the dialog never reaches a region
        var b = g.rows.count - 1
        while b >= 0 && s.blank(b) { b -= 1 }
        if b < 0 { return nil }
        // an untitled session draws no rule under the dialog: the screen's end closes it
        if !s.solid(b) { b += 1 }

        var last = b - 1
        while last >= 0 && !(Lead.numbered(s.t(last)).map { !s.deeper(last, $0.col) } ?? false) {
            if s.conversation(last, prompt: false) { return nil }
            last -= 1
        }
        guard last >= 0, let lastMatch = Lead.numbered(s.t(last)) else { return nil }
        let digitCol = lastMatch.col

        var first = last
        for r in stride(from: last - 1, through: 0, by: -1) {
            if s.numbered(r, at: digitCol) != nil {
                first = r
            } else if s.blank(r) || s.conversation(r) || (!s.solid(r) && s.lead(r) < lastMatch.end) {
                break
            }
        }

        var q1 = first - 1
        while q1 > 0 && s.blank(q1) { q1 -= 1 }
        var q0 = q1 + 1
        while q0 > 0 && !s.blank(q0 - 1) && !s.solid(q0 - 1) && !s.dashed(q0 - 1) && !s.tabBar(q0 - 1) { q0 -= 1 }

        // a solid rule right above the question closes a scrolled body (the plan); the dialog's own rule is higher
        var top = q0 - 1
        while top >= 0 && !(s.solid(top) && top != q0 - 1) {
            if s.conversation(top) { return nil }
            top -= 1
        }
        if top < 0 { return nil }

        guard let options = readOptions(s, first: first, end: b, digitCol: digitCol), let lastRow = options.last?.lastRow
        else { return nil }
        let between = span(top + 1, first)
        var d = PromptDialog(
            top: top, header: "", body: "", boxed: "", question: "", footer: s.join(span(lastRow + 1, b)), options: options,
            review: between.contains { ScreenGrid.norm(s.t($0)) == "Reviewyouranswers" },
            preview: span(first, lastRow + 1).contains { s.t($0).has("┌") }, answers: [], reviewQuestions: []
        )
        d.readRegions(s, q0: q0, first: first, between: between)
        d.readMarks(s, between)
        return d
    }

    private mutating func readRegions(_ s: Rows, q0: Int, first: Int, between: [Int]) {
        if let tabBar = between.first(where: s.tabBar) {
            header = s.join(span(top + 1, tabBar + 1))
            question = s.join(span(tabBar + 1, first))
            return
        }
        let dash = between.first(where: s.dashed)
        let bodyStart = dash ?? q0
        header = s.join(span(top + 1, bodyStart))
        body = s.join(span(bodyStart, q0).filter { !s.solid($0) && !s.dashed($0) })
        question = s.join(span(q0, first))
        guard let dash else { return }
        var box: [String] = []
        var r = dash + 1
        while r < q0 && !s.solid(r) && !s.dashed(r) {
            box.append(s.trimmed(r).replacing(boxEdge, with: "", maxReplacements: 1).trimmed)
            r += 1
        }
        boxed = box.joined()
    }

    private static func readOptions(_ s: Rows, first: Int, end b: Int, digitCol: Int) -> [DialogOption]? {
        let g = s.g
        var dim: Int?
        if g.colours {
            let firstCells = cells(g.rows[first])
            guard digitCol < firstCells.count else { return nil }
            dim = firstCells[digitCol].fg
        }
        var options: [OptionReader] = []
        var current: OptionReader?
        var inList = true, belowRule = false
        for r in span(first, b) {
            let cells = cells(g.rows[r])
            let cursor = s.t(r).trimmedLeft.begins("❯")
            if s.solid(r) {
                (current, inList, belowRule) = (nil, true, true)
            } else if s.blank(r) {
                (current, inList) = (nil, false)
            } else if let m = s.numbered(r, at: digitCol) {
                let o = OptionReader(m, cursor: cursor, belowRule: belowRule, row: r, cells: cells, dim: dim, colours: g.colours)
                (current, inList) = (o, true)
                options.append(o)
            } else if let open = current, s.lead(r) >= open.textCol {
                open.lastRow = r
                if open.open { open.take(cells, dim, g.colours, start: s.lead(r)) }
            } else if inList && s.lead(r) >= digitCol {
                let o = OptionReader(Lead.unnumbered(s.t(r)), cursor: cursor, belowRule: belowRule, row: r, cells: cells, dim: dim,
                                     colours: g.colours)
                current = o
                options.append(o)
            } else {
                (current, inList) = (nil, false)
            }
        }
        return options.map {
            DialogOption(number: $0.number, label: $0.label.trimmed, checked: $0.checked, cursor: $0.cursor, belowRule: $0.belowRule,
                         row: $0.row, lastRow: $0.lastRow)
        }
    }

    // review "● question" and "→ answer" lines, each joined with its deeper-indented wrap rows
    private mutating func readMarks(_ s: Rows, _ between: [Int]) {
        let marks = ["●", "→"]
        var marked: [[String]] = [[], []]
        var into: Int?
        var markCol = 0
        for r in between {
            let line = s.trimmed(r)
            if let mark = marks.firstIndex(where: { !line.isEmpty && line.begins($0) }) {
                (into, markCol) = (mark, s.indent(r))
                marked[mark].append(String(String.UnicodeScalarView(line.unicodeScalars.dropFirst())).trimmed)
            } else if let i = into, !line.isEmpty, s.indent(r) > markCol {
                marked[i][marked[i].count - 1] += " \(line)"
            } else {
                into = nil
            }
        }
        reviewQuestions = marked[0]
        answers = marked[1]
    }
}

private func span(_ from: Int, _ to: Int) -> [Int] { from < to ? Array(from..<to) : [] }

private func cells(_ row: [ScreenCell]) -> [ScreenCell] { row.filter { !$0.spacer } }

private struct Lead {
    var col: Int, end: Int, number: Int?, mark: String?

    static func numbered(_ s: String) -> Lead? { match(s, numberedPattern, number: 2, mark: 4) }

    static func unnumbered(_ s: String) -> Lead {
        match(s, unnumberedPattern, number: nil, mark: 3) ?? Lead(col: 0, end: 0, number: nil, mark: nil)
    }

    private static func match(_ s: String, _ pattern: Regex<AnyRegexOutput>, number: Int?, mark: Int) -> Lead? {
        guard let m = s.firstMatch(of: pattern), let indent = m.output[1].range else { return nil }
        func units(_ i: String.Index) -> Int { s.utf16.distance(from: s.startIndex, to: i) }
        return Lead(col: units(indent.upperBound), end: units(m.range.upperBound),
                    number: number.flatMap { m.output[$0].substring }.flatMap { Int($0) }, mark: m.output[mark].substring.map(String.init))
    }
}

private struct Rows {
    let g: ScreenGrid

    func t(_ r: Int) -> String { g.text(r) }
    func trimmed(_ r: Int) -> String { t(r).trimmed }
    func blank(_ r: Int) -> Bool { trimmed(r).isEmpty }
    func solid(_ r: Int) -> Bool { trimmed(r).contains(solidPattern) }
    func dashed(_ r: Int) -> Bool { trimmed(r).contains(dashedPattern) }
    func tabBar(_ r: Int) -> Bool { trimmed(r).contains(tabBarPattern) }
    func indent(_ r: Int) -> Int { t(r).utf16.count - t(r).trimmedLeft.utf16.count }
    // the text column, past a cursor: `❯    Submit` starts at 5
    func lead(_ r: Int) -> Int { Lead.unnumbered(t(r)).col }
    // column-0 conversation rows; a user prompt `❯ text` is only looked for above the options, where no cursor row is
    func conversation(_ r: Int, prompt: Bool = true) -> Bool { t(r).contains(prompt ? conversationPattern : conversationStart) }
    func join(_ rows: [Int]) -> String { rows.map(trimmed).filter { !$0.isEmpty }.joined(separator: " ") }

    // a `N. ` deeper than a numbered row above it in the same block is wrapped text, not the last option
    func deeper(_ r: Int, _ col: Int) -> Bool {
        var u = r - 1
        while u >= 0 && !blank(u) && !solid(u) {
            if (Lead.numbered(t(u))?.col ?? col) < col { return true }
            u -= 1
        }
        return false
    }

    // a `N. ` away from the list's digit column is text: a description or a pasted Other line
    func numbered(_ r: Int, at digitCol: Int) -> Lead? { Lead.numbered(t(r)).flatMap { $0.col == digitCol ? $0 : nil } }
}

private final class OptionReader {
    let number: Int?, checked: Bool?, cursor: Bool, belowRule: Bool, row: Int, textCol: Int
    var lastRow: Int
    var label = ""

    /// Whether the next indented row still belongs to the label rather than its description.
    var open = true

    init(_ m: Lead, cursor: Bool, belowRule: Bool, row: Int, cells: [ScreenCell], dim: Int?, colours: Bool) {
        (number, checked, self.cursor, self.belowRule, self.row, textCol) = (m.number, m.mark.map { $0 == "✔" }, cursor, belowRule, row, m.end)
        lastRow = row
        take(cells, dim, colours)
    }

    /// Appends the row's label cells from `start`. A label drawn in the dim colour of the `N.` prefix ("Type something.") is whole;
    /// otherwise the first dim cell ends it: the description, a preview box, or " · auto mode handles…".
    func take(_ cells: [ScreenCell], _ dim: Int?, _ colours: Bool, start: Int? = nil) {
        let from = start ?? textCol
        if from >= cells.count { return }
        let wholeDim = colours && cells[from].fg == dim
        if start != nil && wholeDim {
            open = false
            return
        }
        var s = ""
        for c in cells[from...] {
            if colours && !wholeDim && c.fg == dim && !c.text.trimmed.isEmpty {
                open = false
                break
            }
            s += c.text.isEmpty ? " " : c.text
        }
        if wholeDim { open = false }
        let text = String(String.UnicodeScalarView(s.unicodeScalars.map { $0 == "\u{00A0}" ? " " : $0 })).trimmed
        if text.isEmpty { return }
        if !label.isEmpty { label += " " }
        label += text
    }
}
