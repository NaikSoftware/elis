import AppKit
import ElisCore
import SwiftUI

/// What one mounted row shows; the scroller re-renders a row only when this changes.
struct CanvasRowContent: Equatable {
    var row: CanvasChatRow
    var expanded = false
    /// The uuids of the calls opened inside an expanded run.
    var open: Set<String> = []
    /// `PaneCanvasModel.mark` by call id.
    var marks: [String: String] = [:]
    /// The agent left the pane, so an open call reads "stopped".
    var gone = false
    var workflow: ControlTranscriptWorkflow?
}

extension PaneCanvasModel {
    func content(for rowID: String) -> CanvasRowContent? {
        row(rowID).map { content($0, expanded: isExpanded($0)) }
    }

    func content(_ row: CanvasChatRow, expanded: Bool) -> CanvasRowContent {
        var content = CanvasRowContent(row: row, expanded: expanded, gone: blocked)
        content.open = Set(row.group.map(\.uuid)).intersection(self.expanded)
        for id in ((row.item.map { [$0] } ?? []) + row.group).compactMap(\.id) { content.marks[id] = mark(id) }
        if let call = row.item, call.name == "Workflow", let id = call.id {
            content.workflow = feed.state.meta?.workflows?.first { $0.id == id }
        }
        return content
    }
}

/// CanvasRowHost is the root of one hosted row; it reports the row's fitted height through `onHeight`.
struct CanvasRowHost: View {
    let content: CanvasRowContent
    let model: PaneCanvasModel
    let style: CanvasStyle
    let onHeight: (Double) -> Void

    var body: some View {
        CanvasChatRowView(content: content, model: model)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { onHeight($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .foregroundStyle(style.foreground)
            .environment(\.colorScheme, style.scheme)
            .environment(\.canvasScale, style.scale)
    }
}

/// CanvasChatRowView draws one chat row by its kind, as the phone's `items.dart` does.
struct CanvasChatRowView: View {
    let content: CanvasRowContent
    let model: PaneCanvasModel

    init(content: CanvasRowContent, model: PaneCanvasModel) {
        self.content = content
        self.model = model
    }

    init(row: CanvasChatRow, expanded: Bool, model: PaneCanvasModel) {
        self.init(content: model.content(row, expanded: expanded), model: model)
    }

    private var row: CanvasChatRow { content.row }
    private var isUser: Bool { row.item?.kind == "user" }

    private var toggle: () -> Void {
        let (model, row) = (model, row)
        return { model.toggleExpanded(row) }
    }

    var body: some View {
        VStack(alignment: isUser ? .trailing : .leading, spacing: 6) {
            main
            if !row.paths.isEmpty, row.group.isEmpty || content.expanded {
                let patch = row.item?.patch
                CanvasFileCards(paths: row.paths, more: row.morePaths, patch: patch,
                                patchPath: patch == nil ? nil : row.item?.file.flatMap { row.paths.contains($0) ? $0 : nil } ?? row.paths.first,
                                settled: row.item?.running != true && !row.group.contains { $0.running == true }, model: model)
            }
        }
        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("canvas-row-" + row.id)
    }

    @ViewBuilder private var main: some View {
        if let day = row.day {
            Text(day, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                .canvasFont(11)
                .opacity(0.55)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("canvas-" + row.id)
        } else if !row.group.isEmpty {
            run
        } else if let item = row.item {
            self.item(item)
        }
    }

    private var run: some View {
        let calls = row.group.filter { $0.kind == "tool" }
        let mark = CanvasChat.runMark(calls, promptMark: { content.marks[$0] }, stopped: row.interruptedAfter || content.gone)
        let (model, id) = (model, row.id)
        return CanvasDisclosure(open: content.expanded, id: "canvas-run-" + row.id, toggle: toggle) {
            Text(verbatim: CanvasChat.runLabel(calls)).lineLimit(1)
            Spacer(minLength: 8)
            CanvasMark(text: mark)
        } content: {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(row.group, id: \.uuid) { call in
                    let open = content.open.contains(call.uuid)
                    if call.kind == "thinking" {
                        CanvasThought(item: call, open: open) { model.toggleCall(call.uuid, in: id) }
                    } else {
                        CanvasToolRow(call: call, open: open, stopped: false, gone: false, mark: call.id.flatMap { content.marks[$0] },
                                      workflow: nil) { model.toggleCall(call.uuid, in: id) }
                    }
                }
            }
        }
    }

    @ViewBuilder private func item(_ item: ControlTranscriptItem) -> some View {
        switch item.kind {
        case "user": bubble(item)
        case "text": CanvasMarkdownText(id: item.uuid, text: item.text ?? "", model: model)
        case "tool":
            CanvasToolRow(call: item, open: content.expanded, stopped: row.interruptedAfter, gone: content.gone,
                          mark: item.id.flatMap { content.marks[$0] }, workflow: content.workflow, toggle: toggle)
        case "compact": divider("Conversation compacted", summary: row.summary?.text)
        case "compactSummary": divider("Conversation compacted", summary: item.text ?? "")
        case "interrupted": divider("Interrupted", summary: nil)
        case "error": Text(verbatim: item.text ?? "").canvasFont(13).foregroundStyle(CanvasPalette.failure).textSelection(.enabled)
        case "hook": notice(item.text, warning: true)
        case "notice": notice(item.text, warning: item.level == "warning")
        case "message": message(item)
        case "thinking": CanvasThought(item: item, open: content.expanded, toggle: toggle)
        case "command":
            HStack(spacing: 8) {
                Text(verbatim: "/" + (item.name ?? ""))
                    .canvasFont(11, design: .monospaced)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.foreground.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
                if let args = item.args, !args.isEmpty { Text(verbatim: args).canvasFont(12).opacity(0.7).lineLimit(1) }
            }
        case "commandOutput":
            Text(verbatim: item.text ?? "")
                .canvasFont(11, design: .monospaced)
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.foreground.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        case "bash": Text(verbatim: "! " + (item.text ?? "")).canvasFont(11, design: .monospaced).textSelection(.enabled)
        case "image": CanvasInlineImage(item: item)
        case "oversized": CanvasPlaceholder(label: "Record too large to show · \(CanvasChat.byteSize(item.bytes ?? 0))")
        default: Text(verbatim: item.text ?? item.name ?? item.kind).canvasFont(13).opacity(0.7)
        }
    }

    private func bubble(_ item: ControlTranscriptItem) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            CanvasTrailing {
                Text(verbatim: item.text ?? "")
                    .canvasFont(13)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.foreground.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
            }
            if let local = row.local {
                HStack(spacing: 6) {
                    Text(verbatim: local.rawValue)
                        .canvasFont(10)
                        .tinted(local == .failed ? CanvasPalette.failure : nil)
                        .opacity(local == .failed ? 1 : 0.6)
                        .accessibilityIdentifier("canvas-local-\(local.rawValue)")
                    if local == .failed {
                        Button { model.dismissLocalPrompt(row.id) } label: {
                            Image(systemName: "xmark").canvasFont(9, weight: .semibold).opacity(0.6)
                        }
                        .buttonStyle(.plain)
                        .help("Dismiss")
                        .accessibilityLabel("dismiss")
                        .accessibilityIdentifier("canvas-local-dismiss")
                    }
                }
            }
        }
    }

    /// A centred label between two rules; with a `summary` a click opens it underneath.
    @ViewBuilder private func divider(_ label: String, summary: String?) -> some View {
        let rule = Rectangle().fill(.foreground.opacity(0.15)).frame(height: 1)
        let line = HStack(spacing: 8) {
            rule
            if summary != nil {
                Image(systemName: content.expanded ? "chevron.down" : "chevron.right").canvasFont(8, weight: .semibold).opacity(0.5)
            }
            Text(verbatim: label).canvasFont(11).opacity(0.55).fixedSize()
            rule
        }
        if let summary {
            VStack(alignment: .leading, spacing: 6) {
                Button(action: toggle) { line.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityHint(content.expanded ? "Hides the summary" : "Shows the summary")
                if content.expanded { CanvasMarkdownText(id: row.id + "-summary", text: summary, model: model) }
            }
        } else {
            line
        }
    }

    private func notice(_ text: String?, warning: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: warning ? "exclamationmark.triangle" : "info.circle")
            Text(verbatim: text ?? "").textSelection(.enabled)
        }
        .canvasFont(12)
        .tinted(warning ? CanvasPalette.denial : nil)
        .opacity(warning ? 1 : 0.7)
    }

    /// Text another session, a teammate or a background task sent: one line, its body under a click.
    private func message(_ item: ControlTranscriptItem) -> some View {
        let (title, failed) = CanvasChat.messageTitle(item)
        let text = item.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let task = item.channel == "task"
        let tint = failed ? CanvasPalette.failure : task ? nil : CanvasPalette.sender(item.agentColor)
        return CanvasDisclosure(open: content.expanded, toggle: text.isEmpty ? nil : toggle) {
            Image(systemName: failed ? "exclamationmark.circle" : task ? "checkmark.circle" : "envelope").tinted(tint)
            Text(verbatim: title).lineLimit(1)
        } content: {
            CanvasMarkdownText(id: item.uuid, text: text, model: model)
        }
    }
}

extension View {
    /// `color`, else the row's own foreground, which `foregroundStyle(.foreground)` would replace with the scheme's.
    @ViewBuilder fileprivate func tinted(_ color: Color?) -> some View {
        if let color { foregroundStyle(color) } else { self }
    }
}

/// A call's or a run's mark, red when it failed.
private struct CanvasMark: View {
    let text: String

    var body: some View {
        Text(verbatim: text).tinted(text.hasPrefix("✗") ? CanvasPalette.failure : nil).lineLimit(1).fixedSize()
    }
}

/// A muted line whose click opens `content` under it; a nil `toggle` draws the line alone.
private struct CanvasDisclosure<Title: View, Content: View>: View {
    let open: Bool
    var id = ""
    let toggle: (() -> Void)?
    @ViewBuilder let title: Title
    @ViewBuilder let content: Content
    @Environment(\.canvasScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let toggle {
                Button(action: toggle) { line.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityHint(open ? "Collapses" : "Expands")
                    .accessibilityIdentifier(id)
                if open { content.padding(.leading, 16 * scale) }
            } else {
                line
            }
        }
        .canvasFont(12)
    }

    private var line: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: open ? "chevron.down" : "chevron.right")
                .canvasFont(8, weight: .semibold)
                .opacity(toggle == nil ? 0 : 0.6)
                .frame(width: 10 * scale)
            title
        }
        .opacity(0.8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One tool call: its name, argument and mark, and under a click its diff or output.
private struct CanvasToolRow: View {
    let call: ControlTranscriptItem
    let open: Bool
    /// An `interrupted` item follows the call.
    let stopped: Bool
    let gone: Bool
    /// The prompt's own mark, which replaces the call's.
    let mark: String?
    let workflow: ControlTranscriptWorkflow?
    let toggle: () -> Void

    private var agent: Bool { call.name == "Agent" || call.name == "Task" }

    private var trailing: String {
        guard agent else { return CanvasChat.toolMark(call) { _ in mark } }
        return switch CanvasChat.subagentState(call, interruptedAfter: stopped, gone: gone) {
        case .running: "◯ running"
        case .stopped: "stopped"
        case .finished: CanvasChat.markText(call.mark ?? "done")
        }
    }

    private var expandable: Bool {
        if let workflow { return (workflow.steps?.count ?? 0) > CanvasWorkflowSteps.collapsedSteps }
        return call.patch != nil || call.output != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CanvasDisclosure(open: open, toggle: expandable ? toggle : nil) {
                Text(verbatim: agent ? call.agentName ?? "Agent" : call.name ?? "tool")
                    .fontWeight(.semibold)
                    .tinted(agent ? CanvasPalette.sender(call.agentColor) : nil)
                    .lineLimit(1)
                    .fixedSize()
                if agent, let type = call.agentType { Text(verbatim: type).lineLimit(1).fixedSize() }
                Text(verbatim: call.name == "Workflow" ? CanvasChat.workflowName(call) : call.arg ?? "").lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                CanvasMark(text: trailing)
            } content: {
                if workflow != nil {
                    EmptyView()
                } else if let patch = call.patch {
                    CanvasDiffView(file: call.file, hunks: patch)
                } else if let output = call.output {
                    Text(verbatim: output).canvasFont(11, design: .monospaced).textSelection(.enabled)
                    if call.clipped == true { Text("Full output in the terminal").opacity(0.55) }
                }
            }
            if let workflow { CanvasWorkflowSteps(workflow: workflow, expanded: open).padding(.leading, 16).opacity(0.8) }
        }
    }
}

/// `Thought for Ns`, and under a click what was thought.
private struct CanvasThought: View {
    let item: ControlTranscriptItem
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        let text = item.text ?? ""
        CanvasDisclosure(open: open, toggle: text.isEmpty ? nil : toggle) {
            Text(verbatim: CanvasChat.thought(item))
        } content: {
            Text(verbatim: text).opacity(0.7).textSelection(.enabled)
        }
    }
}

/// A tool call's patch: each hunk's header, then its lines tinted by their sign.
struct CanvasDiffView: View {
    let file: String?
    let hunks: [ControlTranscriptHunk]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(hunks.enumerated()), id: \.offset) { _, hunk in
                Text(verbatim: "\(file ?? "")  @@ -\(hunk.oldStart),\(hunk.oldLines) +\(hunk.newStart),\(hunk.newLines) @@")
                    .opacity(0.55)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.foreground.opacity(0.06))
                ForEach(Array(hunk.lines.enumerated()), id: \.offset) { _, line in
                    let color = line.hasPrefix("-") ? CanvasPalette.failure : line.hasPrefix("+") ? CanvasPalette.success : nil
                    Text(verbatim: line)
                        .tinted(color)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(color?.opacity(0.12) ?? .clear)
                }
            }
        }
        .canvasFont(11, design: .monospaced)
        .textSelection(.enabled)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// Markdown parsed off the main actor; the plain text shows until it is.
private struct CanvasMarkdownText: View {
    let id: String
    let text: String
    let model: PaneCanvasModel
    @State private var parsed: [AssistantMarkdown.Block]?
    @Environment(\.canvasScale) private var scale

    var body: some View {
        Group {
            if let blocks = parsed ?? model.markdown.blocks(id, text) {
                AssistantMarkdown(text: text, parsed: blocks, scale: scale).textSelection(.enabled)
            } else {
                Text(verbatim: text).canvasFont(13).lineSpacing(4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: text) { parsed = await model.markdownBlocks(id, text) }
    }
}

/// A transcript image up to 200 pt a side; its type and size when it cannot be decoded.
private struct CanvasInlineImage: View {
    let item: ControlTranscriptItem
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image, image.size.width > 0, image.size.height > 0 {
                let fit = min(1, 200 / max(image.size.width, image.size.height))
                Image(nsImage: image)
                    .resizable()
                    .frame(width: image.size.width * fit, height: image.size.height * fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel("image")
            } else {
                CanvasPlaceholder(label: "\(item.mediaType ?? "image") · \(CanvasChat.byteSize(item.bytes ?? 0))")
            }
        }
        .task(id: item.uuid) { image = item.data.flatMap { Data(base64Encoded: $0) }.flatMap(NSImage.init(data:)) }
    }
}

private struct CanvasPlaceholder: View {
    let label: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "photo").opacity(0.55)
            Text(verbatim: label).opacity(0.7)
        }
        .canvasFont(12)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.foreground.opacity(0.15)) }
    }
}

/// CanvasTrailing puts its one child at the trailing edge, at most `fraction` of the width.
private struct CanvasTrailing: Layout {
    var fraction = 0.75

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let size = fitted(subviews, in: proposal.width)
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let size = fitted(subviews, in: bounds.width)
        subviews.first?.place(at: CGPoint(x: bounds.maxX - size.width, y: bounds.minY), proposal: ProposedViewSize(size))
    }

    private func fitted(_ subviews: Subviews, in width: CGFloat?) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: width.map { $0 * fraction }, height: nil)) ?? .zero
    }
}

/// A workflow's phases and their steps from `meta.workflows`; collapsed, the first six steps.
struct CanvasWorkflowSteps: View {
    let workflow: ControlTranscriptWorkflow
    let expanded: Bool
    static let collapsedSteps = 6

    var body: some View {
        let steps = workflow.steps ?? []
        let shown = expanded ? steps : Array(steps.prefix(Self.collapsedSteps))
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "\(workflow.name) · \(workflow.state)").canvasFont(11, weight: .medium)
            ForEach(workflow.phases ?? [], id: \.title) { phase in
                Text(verbatim: phase.title).canvasFont(11, weight: .semibold).opacity(0.8)
                ForEach(shown.filter { $0.phase == phase.title }, id: \.id) { row($0) }
            }
            let titles = Set((workflow.phases ?? []).map(\.title))
            ForEach(shown.filter { $0.phase.map { !titles.contains($0) } ?? true }, id: \.id) { row($0) }
            if shown.count < steps.count {
                Text(verbatim: "+\(steps.count - shown.count)").canvasFont(10).opacity(0.6)
            }
        }
    }

    private func row(_ step: ControlTranscriptWorkflowStep) -> some View {
        Text(verbatim: "\(Self.glyph(step.state)) \(step.label)")
            .canvasFont(11)
            .lineLimit(1)
            .padding(.leading, 8)
    }

    static func glyph(_ state: String) -> String {
        switch state {
        case "done": "✓"
        case "failed": "✗"
        case "running": "●"
        default: "○"
        }
    }
}

/// CanvasFlow places its children in rows, wrapping at the proposed width.
struct CanvasFlow: Layout {
    var spacing: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        for (index, point) in arrange(width: bounds.width, subviews).points.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                (x, y, row) = (0, y + row + spacing, 0)
            }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            row = max(row, size.height)
            widest = max(widest, x - spacing)
        }
        return (points, CGSize(width: widest, height: y + row))
    }
}
