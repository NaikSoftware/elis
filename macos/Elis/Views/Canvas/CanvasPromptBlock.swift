import AppKit
import ElisCore
import SwiftUI

/// CanvasPromptBlock is the open prompt under the canvas: buttons that answer it through `PromptGate` when the dialog
/// is matched on a coloured grid, else its text with `answer in the terminal` and `Show terminal`.
/// The buttons follow `prompt_cards.dart` read with `PromptCardChecks.proven`.
struct CanvasPromptBlock: View {
    let model: PaneCanvasModel
    let session: Session
    let store: AppStore
    let foreground: Color

    var body: some View {
        Group {
            switch model.prompt {
            case .none: EmptyView()
            case let .readOnly(call, dialog): readOnly(call, dialog).id(call?.id ?? "dialog")
            case let .card(match): CanvasPromptCard(model: model, match: match, foreground: foreground,
                                                   showTerminal: showTerminal).id(match.call.id)
            }
        }
        .padding(.horizontal, 14)
    }

    private func readOnly(_ call: ControlTranscriptPending?, _ dialog: PromptDialog?) -> some View {
        let lines = CanvasPromptText.lines(call, dialog)
        return CanvasPromptFrame(title: call?.name ?? "Claude is asking", foreground: foreground) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line).canvasFont(12).foregroundStyle(foreground.opacity(0.8)).lineLimit(3)
            }
            HStack(spacing: 10) {
                Text(verbatim: call.flatMap { model.mark($0.id) } ?? "answer in the terminal")
                    .canvasFont(11)
                    .foregroundStyle(foreground.opacity(0.6))
                    .accessibilityIdentifier("canvas-prompt-terminal")
                Spacer(minLength: 8)
                Button("Show terminal", action: showTerminal).accessibilityIdentifier("canvas-prompt-show-terminal")
            }
            reason
        }
    }

    @ViewBuilder private var reason: some View {
        if let reason = model.promptReason {
            Text(verbatim: reason).canvasFont(11).foregroundStyle(CanvasPalette.failure).accessibilityIdentifier("canvas-prompt-reason")
        }
    }

    private func showTerminal() {
        guard case .success = store.applyView(.terminal, level: nil, pane: nil, forSession: session.id) else { return NSSound.beep() }
        CanvasRegistry.shared.viewChanged(session)
    }
}

/// The frame every prompt state shares: a tinted box with the tool's name.
private struct CanvasPromptFrame<Content: View>: View {
    let title: String
    let foreground: Color
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title).canvasFont(12, weight: .semibold).foregroundStyle(CanvasPalette.denial)
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CanvasPalette.denial.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(CanvasPalette.denial.opacity(0.35)) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("canvas-prompt")
    }
}

/// The text a read-only prompt shows: the call's own input when the transcript has it, else the dialog's.
enum CanvasPromptText {
    static func lines(_ call: ControlTranscriptPending?, _ dialog: PromptDialog?) -> [String] {
        if case .object(let input)? = call?.input {
            func str(_ value: JSONValue?) -> String? { if case .string(let s)? = value, !s.isEmpty { s } else { nil } }
            if case .array(let questions)? = input["questions"] {
                return questions.flatMap { question -> [String] in
                    guard case .object(let q) = question else { return [] }
                    let options: [String] = if case .array(let all)? = q["options"] {
                        all.compactMap { if case .object(let o) = $0 { str(o["label"]).map { "· " + $0 } } else { nil } }
                    } else { [] }
                    return [str(q["question"])].compactMap { $0 } + options
                }
            }
            if let line = str(input["command"]) ?? str(input["file_path"]) ?? str(input["url"]) ?? str(input["plan"]) { return [line] }
        }
        guard let dialog else { return [] }
        return [dialog.question].filter { !$0.isEmpty } + dialog.options.filter { $0.number != nil }.map { "\($0.number ?? 0). \($0.label)" }
    }
}

/// One button of a card; a field row opens its text box instead of answering.
private struct CanvasPromptRow: Identifiable {
    var label: String
    var answer: ((String) -> PromptAnswer)?
    var field = false
    var primary = false
    var id: String { label }
}

/// A matched prompt's buttons. Rows are frozen while an answer runs: a paste or Tab relabels the dialog under it.
private struct CanvasPromptCard: View {
    let model: PaneCanvasModel
    let match: PromptMatch
    let foreground: Color
    let showTerminal: () -> Void
    @State private var open: String?
    @State private var text = ""
    @State private var sender: String?
    @State private var frozen: [CanvasPromptRow]?
    // AskUserQuestion: one step per question, then a review step with two or more
    @State private var step = 0
    @State private var answers: [PromptQuestionAnswer] = []
    @State private var picked: Set<String> = []
    @State private var other = ""

    private static let terminal = "answer in the terminal"
    private var locked: Bool { model.answering || model.inputRefusal != nil }

    var body: some View {
        CanvasPromptFrame(title: title, foreground: foreground) {
            if match.kind == .ask { ask } else { rows }
            if let refusal = model.inputRefusal { note(refusal, color: foreground.opacity(0.6)) }
            if let reason = model.promptReason { note(reason, color: CanvasPalette.failure) }
        }
    }

    private var title: String {
        guard match.call.name.hasPrefix("mcp__") else { return match.call.name }
        return match.call.name.dropFirst(5).replacingOccurrences(of: "__", with: " · ")
    }

    private func note(_ text: String, color: Color) -> some View {
        Text(verbatim: text).canvasFont(11).foregroundStyle(color).accessibilityIdentifier("canvas-prompt-reason")
    }

    private func button(_ label: String, primary: Bool = false, checked: Bool? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let checked { Image(systemName: checked ? "checkmark.square" : "square") }
                Text(verbatim: model.answering && sender == label ? label + " …" : label).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .tint(primary ? .accentColor : nil)
        .disabled(locked)
        .accessibilityIdentifier("canvas-prompt-\(label)")
    }

    private func send(_ label: String, _ answer: PromptAnswer) {
        sender = label
        Task { await model.answer(answer) }
    }

    // MARK: - Permission and plan

    private var rows: some View {
        let rows = model.answering ? frozen ?? Self.rows(match) : Self.rows(match)
        return VStack(alignment: .leading, spacing: 4) {
            if let input = CanvasPromptText.lines(match.call, nil).first {
                Text(verbatim: input).canvasFont(12, design: .monospaced).lineLimit(4).foregroundStyle(foreground.opacity(0.8))
            }
            if let rows {
                ForEach(rows.filter { !$0.primary } + rows.filter(\.primary)) { row in
                    if let answer = row.answer {
                        button(row.label, primary: row.primary) {
                            guard row.field else { return send(row.label, answer("")) }
                            (open, text) = (open == row.label ? nil : row.label, "")
                        }
                        if row.field, open == row.label { field(placeholder: row.label) { send(row.label, answer($0)) } }
                    } else {
                        button(row.label, action: showTerminal)
                    }
                }
            } else {
                button(Self.terminal, action: showTerminal)
            }
        }
        .onChange(of: model.answering) { _, running in frozen = running ? Self.rows(match) : nil }
    }

    private func field(placeholder: String, send: @escaping (String) -> Void) -> some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .disabled(locked)
                .accessibilityIdentifier("canvas-prompt-field")
            Button("Send") { send(text) }
                .disabled(locked || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    /// `_screenRows` plus the note rows: nil when only the terminal can answer (WebFetch until proven).
    static func rows(_ m: PromptMatch, cards: PromptCardChecks = .proven) -> [CanvasPromptRow]? {
        let name = m.call.name
        if m.kind == .permission, name == "WebFetch", !cards.webFetch { return nil }
        let primary = m.kind == .plan ? "Yes, manually approve edits" : "Yes", change = "Tell Claude what to change"
        var rows: [CanvasPromptRow] = []
        for option in m.dialog.options where option.number != nil {
            let label = option.label
            if m.kind == .plan, same(label, change) {
                rows.append(CanvasPromptRow(label: "Change", answer: { .planChange($0) }, field: true))
            } else if PromptKeys.needsSecondTap(m.kind, label: label), !cards.persistOptions {
                if !rows.contains(where: { $0.label == terminal }) { rows.append(CanvasPromptRow(label: terminal)) }
            } else {
                rows.append(CanvasPromptRow(label: label, answer: { _ in .option(label) }, primary: same(label, primary)))
            }
        }
        guard m.kind == .permission, name == "Bash" || (name != "WebFetch" && cards.fileAndMcpNotes) else { return rows }
        if m.dialog.numbered("Yes") != nil {
            rows.append(CanvasPromptRow(label: "Yes with a note", answer: { .note(yes: true, text: $0) }, field: true))
        }
        if m.dialog.numbered("No") != nil {
            rows.append(CanvasPromptRow(label: "No with a reason", answer: { .note(yes: false, text: $0) }, field: true))
        }
        return rows
    }

    private static func same(_ a: String, _ b: String) -> Bool { ScreenGrid.norm(a) == ScreenGrid.norm(b) }

    // MARK: - AskUserQuestion

    private struct Question {
        var question: String, header: String, multi: Bool, labels: [String]
    }

    private var questions: [Question] {
        guard case .object(let input)? = match.call.input, case .array(let all)? = input["questions"] else { return [] }
        return all.compactMap { value in
            guard case .object(let q) = value else { return nil }
            func str(_ key: String) -> String { if case .string(let s)? = q[key] { s } else { "" } }
            let labels: [String] = if case .array(let options)? = q["options"] {
                options.compactMap { if case .object(let o) = $0, case .string(let l)? = o["label"] { l } else { nil } }
            } else { [] }
            return Question(question: str("question"), header: str("header"), multi: q["multiSelect"] == .bool(true), labels: labels)
        }
    }

    @ViewBuilder private var ask: some View {
        let qs = questions
        let go = qs.count == 1 ? "Send" : "Next"
        VStack(alignment: .leading, spacing: 4) {
            if step < qs.count {
                let q = qs[step]
                if qs.count > 1 { Text(verbatim: "\(step + 1)/\(qs.count)").canvasFont(11).foregroundStyle(foreground.opacity(0.6)) }
                if !q.header.isEmpty { Text(verbatim: q.header).canvasFont(11).foregroundStyle(foreground.opacity(0.6)) }
                Text(verbatim: q.question).canvasFont(12, weight: .semibold)
                if q.multi {
                    ForEach(q.labels, id: \.self) { label in
                        button(label, checked: picked.contains(label)) {
                            if picked.remove(label) == nil { picked.insert(label) }
                        }
                    }
                    TextField("Other", text: $other, axis: .vertical).lineLimit(1...4).textFieldStyle(.roundedBorder).disabled(locked)
                    button(go, primary: true) {
                        let trimmed = other.trimmingCharacters(in: .whitespacesAndNewlines)
                        next(PromptQuestionAnswer(labels: q.labels.filter(picked.contains), other: trimmed.isEmpty ? nil : other), go, qs.count)
                    }
                } else {
                    ForEach(q.labels, id: \.self) { label in
                        button(label) { next(PromptQuestionAnswer(labels: [label]), label, qs.count) }
                    }
                    // a single-choice Other and preview notes stay in the terminal until proven
                    button(Self.terminal, action: showTerminal)
                }
            } else {
                ForEach(Array(qs.enumerated()), id: \.offset) { i, q in
                    Text(verbatim: q.question).canvasFont(11).foregroundStyle(foreground.opacity(0.6))
                    Text(verbatim: "→ " + Self.shown(answers.indices.contains(i) ? answers[i] : nil)).canvasFont(12)
                }
                button("Send", primary: true) { send("Send", .ask(answers)) }
            }
            if PromptKeys.discussRow(match.dialog) != nil { button("Chat about this") { send("Chat about this", .discuss) } }
            button("Cancel") { send("Cancel", .cancel) }
        }
    }

    /// Records question `step`'s answer; one question sends at once, more go on to the review.
    private func next(_ answer: PromptQuestionAnswer, _ sender: String, _ count: Int) {
        if answers.count > step { answers[step] = answer } else { answers.append(answer) }
        if count == 1 { return send(sender, .ask([answer])) }
        (step, picked, other) = (step + 1, [], "")
    }

    private static func shown(_ answer: PromptQuestionAnswer?) -> String {
        ((answer?.labels ?? []) + (answer?.other.map { [$0] } ?? [])).joined(separator: ", ")
    }
}
