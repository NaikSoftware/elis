public struct PromptQuestionAnswer: Sendable, Equatable {
    public var labels: [String] // single choice: one label, or none with other
    public var other: String?
    public var notes: String?

    public init(labels: [String] = [], other: String? = nil, notes: String? = nil) {
        self.labels = labels
        self.other = other
        self.notes = notes
    }
}

public enum PromptAnswer: Sendable, Equatable {
    case ask([PromptQuestionAnswer]) // one per question, in input.questions order
    case discuss // "Chat about this"
    case cancel
    case option(String) // a numbered row by its verbatim screen label
    case note(yes: Bool, text: String) // "Yes with a note" / "No with a reason"
    case planChange(String) // "Tell Claude what to change"

    fileprivate var name: String {
        switch self {
        case .ask: "ask"
        case .discuss: "discuss"
        case .cancel: "cancel"
        case .option: "option"
        case .note: "note"
        case .planChange: "planChange"
        }
    }
}

public enum PromptKey: String, Sendable, CaseIterable {
    case escape, tab, enter, arrowUp, arrowDown, arrowRight

    public var xterm: String {
        switch self {
        case .escape: "\u{1B}"
        case .tab: "\t"
        case .enter: "\r"
        case .arrowUp: "\u{1B}[A"
        case .arrowDown: "\u{1B}[B"
        case .arrowRight: "\u{1B}[C"
        }
    }
}

public enum PromptWrite: Sendable, Equatable { case key(PromptKey), text(String), paste(String) }

public struct PromptStep: Sendable {
    public let write: PromptWrite
    public let why: String? // the stop reason when ready fails
    public let ready: @Sendable (ScreenGrid) -> Bool // checked right before the write
    public let done: @Sendable (ScreenGrid) -> Bool // the change that ends the step
}

public struct PromptKeysError: Error, Equatable { public let reason: String }

public struct PromptCardChecks: Sendable, Equatable { // card_checks.dart; every flag false until proven
    public var fileAndMcpNotes = false // Yes/No with a note on Write, Edit, MCP: paste and Enter
    // rule and mode rows: "always allow", "don't ask again", "switch to auto mode", plan auto, bypass
    public var persistOptions = false
    public var previewNotes = false // n, paste, Enter on a preview option (at Mac width and at 45 columns)
    public var webFetch = false // every WebFetch answer; its No row reads "No, and tell Claude what to do differently (esc)"
    public var singleOther = false // Enter after pasting into a single-choice Other field at 45 columns (seen only at 100)
    public static let proven = PromptCardChecks()
}

public enum PromptKeys {
    public static let escapeGap: Duration = .milliseconds(100) // Ink reads Esc + key within ~60 ms as Alt+key

    /// The whole key sequence for `answer`, fixed before the first write; each step re-reads the dialog and its anchor.
    public static func steps(_ match: PromptMatch, answer: PromptAnswer) throws(PromptKeysError) -> [PromptStep] {
        switch match.kind {
        case .ask: try Ask(match).steps(answer)
        case .permission: try Permission(card: Card(m: match)).steps(answer)
        case .plan: try Plan(match).steps(answer)
        }
    }

    /// Rows that persist a rule or change the mode need a second tap; a label the card does not know always does.
    public static func needsSecondTap(_ kind: PromptKind, label: String) -> Bool {
        switch kind {
        case .permission: !["Yes", "No"].contains { same($0, label) }
        case .plan: !["Yes, manually approve edits", Plan.change].contains { same($0, label) }
        case .ask: false
        }
    }

    /// The numbered "Chat about this" row below the list's rule.
    public static func discussRow(_ dialog: PromptDialog) -> DialogOption? {
        dialog.options.first { $0.belowRule && $0.number != nil && same($0.label, "Chat about this") }
    }

    /// Whether the cursor option shows `text`: its first line's first 40 characters, or Claude's "[Pasted text" stand-in.
    public static func fieldShows(_ dialog: PromptDialog, text: String) -> Bool { shows(dialog.cursorOption?.label, text) }

    /// A paste into Claude's empty input box with no dialog, then Enter; a text grid, whose placeholder reads as a draft, skips the empty check.
    public static func message(_ text: String) -> [PromptStep] {
        let pasted: GridCheck = { g in
            let s = ClaudeScreen.read(g)
            return s.bottomStack && PromptDialog.read(g) == nil && (s.pastePlaceholder || shows(s.draft, text))
        }
        return [
            PromptStep(write: .paste(text), why: "Claude's input box is not empty or a dialog is open", ready: { g in
                let s = ClaudeScreen.read(g)
                return s.bottomStack && s.input != nil && (s.draft.isEmpty || !g.colours) && !s.pastePlaceholder
                    && PromptDialog.read(g) == nil
            }, done: pasted),
            PromptStep(write: .key(.enter), why: nil, ready: pasted, done: { g in
                let s = ClaudeScreen.read(g)
                return !s.pastePlaceholder && (s.draft.isEmpty || (!g.colours && !shows(s.draft, text)))
            }),
        ]
    }

    /// A one-line slash command typed into Claude's empty input box, then Enter: a typed command runs as typed, where
    /// a pasted one would complete to Claude's menu match.
    public static func command(_ text: String) -> [PromptStep] {
        let typed: GridCheck = { g in shows(ClaudeScreen.read(g).draft, text) }
        return [
            PromptStep(write: .text(text), why: "Claude's input box is not empty or a dialog is open", ready: { g in
                let s = ClaudeScreen.read(g)
                return s.bottomStack && s.input != nil && (s.draft.isEmpty || !g.colours) && !s.pastePlaceholder
                    && PromptDialog.read(g) == nil
            }, done: typed),
            // a panel command leaves the bottom stack
            PromptStep(write: .key(.enter), why: nil, ready: { g in ClaudeScreen.read(g).bottomStack && typed(g) }, done: { g in
                let s = ClaudeScreen.read(g)
                return s.dialog || s.busy || (s.bottomStack && (s.draft.isEmpty || (!g.colours && !shows(s.draft, text))))
            }),
        ]
    }
}

private typealias DialogCheck = @Sendable (PromptDialog) -> Bool
private typealias GridCheck = @Sendable (ScreenGrid) -> Bool

private func fail(_ reason: String) -> PromptKeysError { PromptKeysError(reason: reason) }
private func norm(_ s: String) -> String { ScreenGrid.norm(s) }
private func same(_ a: String, _ b: String) -> Bool { norm(a).utf16.elementsEqual(norm(b).utf16) }
private func contains(_ hay: String, _ needle: some Collection<UInt16>) -> Bool {
    needle.isEmpty || hay.utf16.firstRange(of: needle) != nil
}

private func shows(_ label: String?, _ text: String) -> Bool {
    guard let label else { return false }
    let l = norm(label), n = needle(text)
    return (!n.isEmpty && contains(l, n)) || l.has("[Pastedtext")
}

private func needle(_ text: String) -> [UInt16] {
    let lines = text.unicodeScalars.split(omittingEmptySubsequences: false) { $0 == "\r" || $0 == "\n" }
    let line = lines.map { String(String.UnicodeScalarView($0)) }.first { !$0.trimmed.isEmpty } ?? ""
    return Array(norm(line).utf16.prefix(40))
}

private let nano = "ctrl+gtoeditinnano"

private func field(_ d: PromptDialog) -> Bool { norm(d.footer).has(nano) }
private func list(_ d: PromptDialog) -> [DialogOption] { d.options.filter { $0.number != nil && !$0.belowRule } }
private func cursorAt(_ d: PromptDialog) -> Int { list(d).firstIndex { $0.cursor } ?? -1 }
private func otherRow(_ d: PromptDialog, _ n: Int) -> DialogOption? { list(d).count > n ? list(d)[n] : nil }
// a digit typed into a focused field becomes text
private func keyable(_ d: PromptDialog) -> Bool { !field(d) && cursorAt(d) >= 0 }
private func region(_ g: ScreenGrid, _ d: PromptDialog) -> String { norm((d.top..<max(d.top, g.rows.count)).map(g.text).joined()) }
private func row(_ d: PromptDialog, _ label: String) -> DialogOption? { d.options.first { $0.number != nil && same($0.label, label) } }

private struct Card: Sendable {
    let m: PromptMatch

    var d0: PromptDialog { m.dialog }

    func read(_ g: ScreenGrid) -> PromptDialog? {
        guard let d = PromptDialog.read(g), PromptMatch.anchored(d, m.call) else { return nil }
        return d
    }

    func at(_ g: ScreenGrid, _ f: (PromptDialog) -> Bool) -> Bool { read(g).map(f) ?? false }

    func gone(_ g: ScreenGrid) -> Bool { read(g) == nil }

    func step(_ w: PromptWrite, _ ready: @escaping DialogCheck, _ done: @escaping GridCheck, why: String? = nil) -> PromptStep {
        PromptStep(write: w, why: why, ready: { at($0, ready) }, done: done)
    }

    func number(_ label: String) throws(PromptKeysError) -> Int {
        guard let k = d0.numbered(label)?.number else { throw fail("no row \(label)") }
        return k
    }

    func pick(_ label: String, _ keyable: @escaping DialogCheck) throws(PromptKeysError) -> PromptStep {
        let k = try number(label)
        return step(.text("\(k)"), { keyable($0) && row($0, label)?.number == k }, { gone($0) })
    }
}

private struct Ask: Sendable {
    let card: Card
    let qs: [[String: JSONValue]]

    init(_ m: PromptMatch) {
        card = Card(m: m)
        qs = if case let .object(input)? = m.call.input { objects(input["questions"]) } else { [] }
    }

    var d0: PromptDialog { card.d0 }

    func labels(_ i: Int) -> [String] { objects(qs[i]["options"]).map { if case let .string(s)? = $0["label"] { s } else { "" } } }

    func multi(_ i: Int) -> Bool { qs[i]["multiSelect"] == .bool(true) }

    func preview(_ i: Int) -> Bool { objects(qs[i]["options"]).contains { $0["preview"].map { $0 != .null } ?? false } }

    // the tab showing question i; a Review tab is never one
    func on(_ i: Int, _ d: PromptDialog) -> Bool { !d.review && question(d) == i }

    func question(_ d: PromptDialog) -> Int? { PromptMatch.match(d, pending: [card.m.call])?.question }

    // gone, the next question's text, or Review
    func advanced(_ g: ScreenGrid, _ i: Int) -> Bool {
        guard let d = card.read(g) else { return true }
        return d.review || question(d) == i + 1
    }

    // a tab not shown yet is assumed untouched: digits by position, verified on screen before each write
    func digit(_ shown: PromptDialog?, _ i: Int, _ label: String) throws(PromptKeysError) -> Int {
        if let shown {
            guard let k = shown.numbered(label)?.number else { throw fail("no row \(label)") }
            return k
        }
        guard let k = labels(i).firstIndex(where: { same($0, label) }) else { throw fail("no option \(label)") }
        return k + 1
    }

    func steps(_ a: PromptAnswer) throws(PromptKeysError) -> [PromptStep] {
        switch a {
        case .discuss:
            guard let n = PromptKeys.discussRow(d0)?.number else { return [] }
            return [card.step(.text("\(n)"), { keyable($0) && PromptKeys.discussRow($0)?.number == n }, { card.gone($0) })]
        case .cancel:
            if d0.review, let n = row(d0, "Cancel")?.number {
                return [card.step(.text("\(n)"), { $0.review && !field($0) && row($0, "Cancel")?.number == n }, { card.gone($0) })]
            }
            // the only Esc a card sends, always its last write
            return [card.step(.key(.escape), { !field($0) }, { card.gone($0) })]
        case let .ask(questions): return try answer(questions)
        default: throw fail("\(a.name) does not answer AskUserQuestion")
        }
    }

    func answer(_ answers: [PromptQuestionAnswer]) throws(PromptKeysError) -> [PromptStep] {
        if answers.count != qs.count || qs.isEmpty { throw fail("\(answers.count) answers for \(qs.count) questions") }
        // a blank Other leaves no text the screen can show, so its paste could never be confirmed
        if answers.contains(where: { $0.other.map { needle($0).isEmpty } ?? false }) { throw fail("a blank Other") }
        var out: [PromptStep] = []
        let start = card.m.question ?? qs.count
        for i in start..<qs.count {
            let shown = i == start ? d0 : nil
            var tab = multi(i) ? try multiSteps(i, answers[i], shown) : try singleSteps(i, answers[i], shown)
            if shown == nil, let first = tab.first {
                tab[0] = PromptStep(write: first.write, why: first.why, ready: { g in
                    card.at(g) { d in
                        let l = list(d)
                        return !l.isEmpty && l[0].cursor && l.allSatisfy { $0.checked != true }
                    } && first.ready(g)
                }, done: first.done)
            }
            out += tab
        }
        if qs.count > 1 || multi(0) { out.append(submit(answers)) }
        return out
    }

    func singleSteps(_ i: Int, _ a: PromptQuestionAnswer, _ shown: PromptDialog?) throws(PromptKeysError) -> [PromptStep] {
        let next: GridCheck = { advanced($0, i) }
        if let other = a.other {
            if !a.labels.isEmpty || a.notes != nil { throw fail("single choice takes one label or only other") }
            let n = labels(i).count
            let k: Int
            if let shown {
                guard let row = otherRow(shown, n)?.number else { throw fail("no Other row") }
                k = row
            } else {
                k = n + 1
            }
            let open: DialogCheck = { d in on(i, d) && otherRow(d, n)?.cursor == true && field(d) }
            return [
                card.step(.text("\(k)"), { d in on(i, d) && keyable(d) && otherRow(d, n)?.number == k }, { card.at($0, open) }),
                card.step(.paste(other), open, { card.at($0) { d in on(i, d) && PromptKeys.fieldShows(d, text: other) } }),
                card.step(.key(.enter), { d in on(i, d) && PromptKeys.fieldShows(d, text: other) }, next),
            ]
        }
        guard a.labels.count == 1 else { throw fail("single choice takes one label or only other") }
        let label = a.labels[0], k = try digit(shown, i, label)
        let pick = card.step(.text("\(k)"), { d in on(i, d) && keyable(d) && row(d, label)?.number == k }, next)
        if !preview(i) {
            if a.notes != nil { throw fail("notes need a preview option") }
            return [pick]
        }
        // a preview digit only moves the cursor; already there, it would change nothing and time out
        let onK: DialogCheck = { d in on(i, d) && d.cursorOption?.number == k }
        var out: [PromptStep] = []
        if (shown?.cursorOption?.number ?? 1) != k {
            out.append(PromptStep(write: pick.write, why: nil, ready: pick.ready, done: { card.at($0, onK) }))
        }
        guard let notes = a.notes else {
            out.append(card.step(.key(.enter), { onK($0) && !field($0) }, next))
            return out
        }
        let n = needle(notes)
        let prompted: @Sendable (ScreenGrid, PromptDialog) -> Bool = { g, d in contains(region(g, d), "pressntoaddnotes".utf16) }
        // the pane's "press n to add notes" gives way to the field; the footer keeps "n to add notes"
        out.append(card.step(
            .text("n"),
            { d in onK(d) && !field(d) && norm(d.footer).has("ntoaddnotes") },
            { g in card.at(g) { d in onK(d) && !prompted(g, d) } }
        ))
        out.append(PromptStep(
            write: .paste(notes), why: nil,
            ready: { g in card.at(g) { d in onK(d) && !prompted(g, d) } },
            done: { g in card.at(g) { d in contains(region(g, d), n) } }
        ))
        out.append(PromptStep(write: .key(.enter), why: nil, ready: { g in card.at(g) { d in onK(d) && contains(region(g, d), n) } }, done: next))
        return out
    }

    func multiSteps(_ i: Int, _ a: PromptQuestionAnswer, _ shown: PromptDialog?) throws(PromptKeysError) -> [PromptStep] {
        if a.notes != nil { throw fail("notes need a preview option") }
        let opts = labels(i), n = opts.count, other = a.other
        for l in a.labels where !opts.contains(where: { same($0, l) }) { throw fail("no option \(l)") }
        let cursor = shown.map(cursorAt) ?? 0
        var out: [PromptStep] = []
        for label in opts {
            let now = shown?.numbered(label)?.checked ?? false, want = a.labels.contains { same($0, label) }
            if now == want { continue }
            let k = try digit(shown, i, label)
            out.append(card.step(
                .text("\(k)"),
                { d in on(i, d) && keyable(d) && row(d, label)?.number == k && row(d, label)?.checked == now && cursorAt(d) == cursor },
                { g in card.at(g) { d in on(i, d) && row(d, label)?.checked == want && cursorAt(d) == cursor } }
            ))
        }

        let filled = shown.flatMap { otherRow($0, n) }
        let ticked = filled?.checked == true
        // never paste into a ticked Other: the text would join what the computer typed
        let conflict = ticked && (other.map { !shows(filled?.label, $0) } ?? true)
        var at0 = cursor
        if let other, !ticked {
            for r in stride(from: cursor, to: n, by: 1) {
                out.append(card.step(.key(.arrowDown), { d in on(i, d) && cursorAt(d) == r }, { card.at($0) { cursorAt($0) == r + 1 } }))
            }
            out.append(card.step(
                .paste(other),
                { d in on(i, d) && cursorAt(d) == n && field(d) },
                { card.at($0) { d in otherRow(d, n)?.checked == true && PromptKeys.fieldShows(d, text: other) } }
            ))
            at0 = n
        }
        if let other, !conflict, at0 == n {
            out.append(card.step(
                .key(.arrowUp),
                { d in on(i, d) && cursorAt(d) == n && otherRow(d, n)?.checked == true && PromptKeys.fieldShows(d, text: other) },
                { card.at($0) { d in cursorAt(d) == n - 1 && shows(otherRow(d, n)?.label, other) } }
            ))
        }

        // Tab and → do nothing on a filled Other row or on Next
        let one = qs.count == 1
        out.append(card.step(
            .key(one ? .tab : .arrowRight),
            { d in on(i, d) && !field(d) && cursorAt(d) >= 0 && cursorAt(d) < n },
            { card.at($0) { d in d.review || (!one && question(d) == i + 1) } }
        ))

        if conflict {
            let first = out[0]
            out[0] = PromptStep(
                write: first.write, why: "Other is filled on the computer",
                ready: { g in card.at(g) { otherRow($0, n)?.checked != true } && first.ready(g) },
                done: first.done
            )
        }
        return out
    }

    func submit(_ answers: [PromptQuestionAnswer]) -> PromptStep {
        let k = (d0.review ? row(d0, "Submit answers")?.number : nil) ?? 1
        let matches: DialogCheck = { d in
            if d.answers.count != answers.count { return false }
            for (i, a) in answers.enumerated() {
                let parts = (a.labels + (a.other.map { [$0] } ?? [])).map(norm), shown = norm(d.answers[i])
                let length = parts.reduce(parts.count - 1) { $0 + $1.utf16.count }
                if shown.utf16.count != length || !parts.allSatisfy({ contains(shown, $0.utf16) }) { return false }
            }
            return true
        }
        return card.step(.text("\(k)"), { d in d.review && !field(d) && matches(d) && row(d, "Submit answers")?.number == k }, { card.gone($0) })
    }
}

private func objects(_ v: JSONValue?) -> [[String: JSONValue]] {
    guard case let .array(items)? = v else { return [] }
    return items.compactMap { if case let .object(m) = $0 { m } else { nil } }
}

private struct Permission: Sendable {
    let card: Card

    // an open amend field takes digits and Tab as text; WebFetch has no "Tab to amend" footer to lose
    static func closed(_ d: PromptDialog) -> Bool { keyable(d) && !amending(d, "Yes") && !amending(d, "No") }

    static func amending(_ d: PromptDialog, _ word: String) -> Bool {
        (d.cursorOption?.label.begins("\(word),") ?? false) && !norm(d.footer).has("Tabtoamend")
    }

    func steps(_ a: PromptAnswer) throws(PromptKeysError) -> [PromptStep] {
        switch a {
        case let .option(label): [try card.pick(label, Self.closed)]
        case let .note(yes, text): try note(yes ? "Yes" : "No", text)
        default: throw fail("\(a.name) does not answer a permission prompt")
        }
    }

    // Yes needs ❯ on its row already; No walks down to its row one key at a time
    func note(_ word: String, _ text: String) throws(PromptKeysError) -> [PromptStep] {
        let k = try card.number(word), target = list(card.d0).firstIndex { $0.number == k } ?? -1
        let on: DialogCheck = { $0.cursorOption?.number == k }
        var out: [PromptStep] = []
        if word == "No", cursorAt(card.d0) >= 0 {
            for r in stride(from: cursorAt(card.d0), to: target, by: 1) {
                out.append(card.step(.key(.arrowDown), { cursorAt($0) == r && !field($0) }, { card.at($0) { cursorAt($0) == r + 1 } }))
            }
        }
        out.append(card.step(
            .key(.tab),
            { d in Self.closed(d) && on(d) && row(d, word)?.number == k },
            { card.at($0) { d in on(d) && Self.amending(d, word) } }
        ))
        out.append(card.step(.paste(text), { d in on(d) && Self.amending(d, word) }, {
            card.at($0) { d in on(d) && PromptKeys.fieldShows(d, text: text) }
        }))
        out.append(card.step(.key(.enter), { d in on(d) && PromptKeys.fieldShows(d, text: text) }, { card.gone($0) }))
        return out
    }
}

private struct Plan: Sendable {
    static let change = "Tell Claude what to change"

    let card: Card
    // ❯ on the change row focuses its field, and the plan footer always reads "ctrl+g to edit in nano"
    let changeRow: Int?

    init(_ m: PromptMatch) {
        card = Card(m: m)
        changeRow = m.dialog.numbered(Self.change)?.number ?? list(m.dialog).last?.number
    }

    func keyable(_ d: PromptDialog) -> Bool { cursorAt(d) >= 0 && d.cursorOption?.number != changeRow }

    func steps(_ a: PromptAnswer) throws(PromptKeysError) -> [PromptStep] {
        switch a {
        // its digit only focuses the field
        case let .option(label) where same(label, Self.change): throw fail("\(Self.change) takes a planChange")
        case let .option(label): return [try card.pick(label, keyable)]
        case let .planChange(text): return try changeSteps(text)
        default: throw fail("\(a.name) does not answer a plan prompt")
        }
    }

    func changeSteps(_ text: String) throws(PromptKeysError) -> [PromptStep] {
        let k = try card.number(Self.change)
        let on: DialogCheck = { $0.cursorOption?.number == k }
        var out: [PromptStep] = []
        if !on(card.d0) {
            out.append(card.step(.text("\(k)"), { d in keyable(d) && row(d, Self.change)?.number == k }, { card.at($0, on) }))
        }
        out.append(card.step(
            .paste(text),
            { d in on(d) && same(d.cursorOption?.label ?? "", Self.change) },
            { card.at($0) { d in on(d) && PromptKeys.fieldShows(d, text: text) } }
        ))
        // a revised plan anchors to this call again, with an empty change row
        out.append(card.step(.key(.enter), { d in on(d) && PromptKeys.fieldShows(d, text: text) }, { g in
            !card.at(g) { PromptKeys.fieldShows($0, text: text) }
        }))
        return out
    }
}
