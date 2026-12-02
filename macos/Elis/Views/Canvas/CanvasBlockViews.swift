import ElisCore
import SwiftUI

/// What one mounted element shows; the scroller re-renders an element only when this changes.
enum CanvasElementContent: Equatable {
    case block(CanvasBlock, expanded: Bool, detail: CanvasBlockDetail)
    case strip(CanvasTurn)
    case seam(CanvasSeam)
    case overviewRow(CanvasTurn, next: Date?, bars: [CanvasGanttBar])
}

/// The transcript fields a block view needs that `CanvasBlock` does not carry, read through the item index.
struct CanvasBlockDetail: Equatable {
    var calls: [CanvasCall] = []
    var patch: [ControlTranscriptHunk]?
    var patchPath: String?
    var status: String?
    var workflow: ControlTranscriptWorkflow?
    /// `CanvasText.preview` of the block's text, computed once per content.
    var preview = ""
    var clamped = false
}

/// One row of an expanded pile.
struct CanvasCall: Equatable, Identifiable {
    var id: String
    var chip: CanvasChip
    var arg: String?
    var mark: String?
}

extension PaneCanvasModel {
    func content(for element: CanvasElement) -> CanvasElementContent? {
        switch element {
        case .block(let id):
            guard let index = blockIndex[id] else { return nil }
            let block = model.blocks[index]
            let open = expanded.contains(id)
            return .block(block, expanded: open, detail: detail(block, expanded: open))
        case .strip(let id): return turn(id).map(CanvasElementContent.strip)
        case .overviewRow(let id):
            guard let turn = self.turn(id) else { return nil }
            let next = self.turn(id + 1)?.start
            let bars = CanvasGanttBar.span(of: turn, next: next).map { CanvasGanttBar.bars(for: $0, rails: model.rails, now: replayClock ?? Date()) }
            return .overviewRow(turn, next: next, bars: bars ?? [])
        case .seam(let index): return model.seams.indices.contains(index) ? .seam(model.seams[index]) : nil
        case .rail: return nil
        }
    }

    private func turn(_ id: Int) -> CanvasTurn? {
        model.turns.indices.contains(id - 1) && model.turns[id - 1].id == id ? model.turns[id - 1] : nil
    }

    private func detail(_ block: CanvasBlock, expanded: Bool) -> CanvasBlockDetail {
        var detail = CanvasBlockDetail()
        if let text = block.text { (detail.preview, detail.clamped) = CanvasText.preview(text) }
        let first = block.itemIDs.first.flatMap { items[$0] }
        switch block.kind {
        case .pile where expanded:
            detail.calls = block.chips.map { chip in
                CanvasCall(id: chip.id, chip: chip, arg: items[chip.id]?.arg, mark: items[chip.id]?.mark)
            }
        case .edit:
            detail.patch = first?.patch
            detail.patchPath = first?.file.flatMap { block.paths.contains($0) ? $0 : nil } ?? block.paths.first
        case .taskEnd:
            detail.status = first?.status
        case .workflow:
            detail.workflow = first?.id.flatMap { id in feed.state.meta?.workflows?.first { $0.id == id } }
        default: break
        }
        return detail
    }
}

/// CanvasElementView is the root of one hosted element; a block reports its fitted height through `onHeight`.
struct CanvasElementView: View {
    let content: CanvasElementContent
    let model: PaneCanvasModel
    let style: CanvasStyle
    let onHeight: (Double) -> Void

    var body: some View {
        Group {
            switch content {
            case .block(let block, let expanded, let detail):
                CanvasBlockView(block: block, expanded: expanded, detail: detail, model: model)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { onHeight($0) }
            case .strip(let turn):
                CanvasTurnStrip(turn: turn, replay: turn.start == nil ? nil : { [model] in
                    model.startReplay(turn: turn.id, speed: model.replay?.speed ?? 1)
                })
            case .seam(let seam):
                Text(verbatim: "paused " + CanvasTurnStrip.duration(ms: seam.gapMs))
                    .canvasFont(11)
                    .opacity(0.55)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .overviewRow(let turn, let next, let bars):
                CanvasOverviewRow(turn: turn, next: next, bars: bars, model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(style.foreground)
        .environment(\.colorScheme, style.scheme)
        .environment(\.canvasScale, style.scale)
    }
}

/// CanvasBlockView draws one block by its kind (the spec's Blocks table).
struct CanvasBlockView: View {
    let block: CanvasBlock
    let expanded: Bool
    let detail: CanvasBlockDetail
    let model: PaneCanvasModel
    @State private var hovering = false

    var body: some View {
        switch block.kind {
        case .compactBand:
            Text(verbatim: "⇊ context compacted")
                .canvasFont(11, weight: .medium)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.14))
                .accessibilityIdentifier("canvas-compacted")
        case .badge, .command:
            badge
        default:
            card
        }
    }

    private var expandable: Bool {
        block.kind == .workflow || block.kind == .pile || detail.clamped
    }

    private var toggle: () -> Void {
        let (model, id) = (model, block.id)
        return { model.toggleExpanded(id) }
    }

    private var tint: Color {
        CanvasPalette.sender(block.color) ?? CanvasPalette.block(block.kind)
    }

    /// Shown on hover, and always on a pinned block, in the card's corner padding.
    @ViewBuilder private var pinButton: some View {
        let pinned = model.pins.contains { $0.id == block.id }
        if hovering || pinned {
            Button { model.pin(block.id) } label: {
                Image(systemName: pinned ? "pin.fill" : "pin").canvasFont(8).opacity(0.7)
            }
            .buttonStyle(.plain)
            .padding(2)
            .help(pinned ? "Unpin" : "Pin to the header")
            .accessibilityLabel(pinned ? "unpin" : "pin")
            .accessibilityIdentifier("canvas-pin-\(block.id)")
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            bodyContent
            if !block.paths.isEmpty, block.kind != .pile || expanded {
                CanvasFileCards(paths: block.paths, more: block.morePaths, patch: detail.patch, patchPath: detail.patchPath,
                                settled: !block.chips.contains(where: \.running), model: model)
            }
            if !block.images.isEmpty {
                CanvasFlow(spacing: 4) {
                    ForEach(Array(block.images.enumerated()), id: \.offset) { _, bytes in CanvasPastedImageChip(bytes: bytes) }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(tint.opacity(block.kind == .error ? 0.16 : 0.07), in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .leading) {
            if [.prompt, .agent, .message, .error].contains(block.kind) {
                UnevenRoundedRectangle(topLeadingRadius: 8, bottomLeadingRadius: 8).fill(tint).frame(width: 3)
            }
        }
        .overlay(alignment: .topTrailing) { pinButton }
        .onHover { hovering = $0 }
        .opacity(block.kind == .recap ? 0.6 : 1)
    }

    @ViewBuilder private var header: some View {
        let row = HStack(spacing: 6) {
            Text(verbatim: label)
                .canvasFont(11, weight: .semibold)
                .foregroundStyle(block.kind == .error ? CanvasPalette.failure : tint)
                .lineLimit(1)
            if let ms = block.thinkingMs, ms > 0 {
                Capsule()
                    .fill(CanvasPalette.thinking)
                    .frame(width: CanvasMetrics.tickWidth(durationMs: ms), height: 3)
                    .help("thinking " + CanvasTurnStrip.duration(ms: ms))
                    .accessibilityLabel("thinking " + CanvasTurnStrip.duration(ms: ms))
            }
            Spacer(minLength: 4)
            if let local = block.local {
                Text(verbatim: local.rawValue)
                    .canvasFont(10)
                    .foregroundStyle(local == .failed ? CanvasPalette.failure : tint)
                    .opacity(local == .failed ? 1 : 0.7)
                    .accessibilityIdentifier("canvas-local-\(local.rawValue)")
                if local == .failed {
                    Button { model.dismissLocalPrompt(block.id) } label: {
                        Image(systemName: "xmark").canvasFont(9, weight: .semibold).opacity(0.6)
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss")
                    .accessibilityLabel("dismiss")
                    .accessibilityIdentifier("canvas-local-dismiss")
                }
            }
            if let time = block.time {
                Text(time, format: .dateTime.hour().minute()).canvasFont(10).opacity(0.5)
            }
            if block.kind == .pile {
                let mark = CanvasPile.mark(block.chips)
                Text(verbatim: mark).canvasFont(10).foregroundStyle(mark.hasPrefix("✗") ? CanvasPalette.failure : .primary).opacity(0.75)
            }
            if expandable {
                Image(systemName: expanded ? "chevron.up" : "chevron.down").canvasFont(9, weight: .semibold).opacity(0.5)
            }
        }
        if expandable {
            Button(action: toggle) { row.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityLabel([label, block.kind == .pile ? CanvasPile.mark(block.chips) : nil, expanded ? "collapse" : "expand"]
                    .compactMap { $0 }.joined(separator: ", "))
        } else {
            row
        }
    }

    private var label: String {
        switch block.kind {
        case .prompt: "you"
        case .reply: "reply"
        case .pile: CanvasPile.label(block.chips)
        case .edit: "edit"
        case .agent: block.sender ?? "agent"
        case .workflow: "workflow"
        case .question: "question"
        case .permission: "permission"
        case .message: block.sender ?? "message"
        case .taskEnd: detail.status == "failed" ? "■ failed" : "◆ completed"
        case .recap: "recap"
        case .error: "error"
        case .badge, .command, .compactBand: ""
        }
    }

    @ViewBuilder private var bodyContent: some View {
        switch block.kind {
        case .pile:
            if expanded { CanvasPileView(calls: detail.calls) }
        case .edit, .agent:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ForEach(block.chips) { CanvasChipView(chip: $0) }
                text
            }
        case .workflow:
            text
            if let workflow = detail.workflow { CanvasWorkflowSteps(workflow: workflow, expanded: expanded) }
        default:
            text
        }
    }

    @ViewBuilder private var text: some View {
        if let text = block.text, !text.isEmpty {
            CanvasTextBlock(blockID: block.id, text: text, preview: detail.preview, clamped: detail.clamped, expanded: expanded,
                            model: model, toggle: toggle)
        }
    }

    private var badge: some View {
        let name = block.chips.first?.name
        let words = block.kind == .command ? block.text ?? "" : [name, block.text].compactMap { $0 }.joined(separator: " ")
        return HStack(spacing: 6) {
            Text(verbatim: words)
                .canvasFont(11, design: block.kind == .command ? .monospaced : .default)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(tint.opacity(0.18), in: Capsule())
            if let ms = block.thinkingMs, ms > 0 {
                Capsule().fill(CanvasPalette.thinking).frame(width: CanvasMetrics.tickWidth(durationMs: ms), height: 3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
