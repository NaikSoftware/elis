import ElisCore
import SwiftUI

/// CanvasPileView is a run of tool calls: chips in order up to `chipCap`, or, expanded, one row per call.
struct CanvasPileView: View {
    let chips: [CanvasChip]
    let expanded: Bool
    let calls: [CanvasCall]
    let toggle: () -> Void

    /// The header: the call count and the first three distinct tool names.
    static func summary(_ chips: [CanvasChip]) -> String {
        var names: [String] = []
        for chip in chips where !names.contains(chip.name) {
            names.append(chip.name)
            if names.count == 3 { break }
        }
        let count = chips.count == 1 ? "1 call" : "\(chips.count) calls"
        return names.isEmpty ? count : "\(count) · " + names.joined(separator: ", ")
    }

    var body: some View {
        if expanded {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(calls) { row($0) }
            }
        } else {
            let cap = CanvasMetrics().chipCap
            Button(action: toggle) {
                CanvasFlow(spacing: 2) {
                    ForEach(chips.prefix(cap)) { CanvasChipView(chip: $0) }
                    if chips.count > cap {
                        Text(verbatim: "+\(chips.count - cap)").font(.system(size: 10)).opacity(0.7)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(Self.summary(chips)), show each call")
        }
    }

    private func row(_ call: CanvasCall) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            CanvasChipView(chip: call.chip)
            Text(verbatim: call.chip.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            if let arg = call.arg, !arg.isEmpty {
                Text(verbatim: arg).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle).opacity(0.75)
            }
            Spacer(minLength: 4)
            if let mark = call.mark, !mark.isEmpty {
                Text(verbatim: mark).font(.system(size: 10)).lineLimit(1).opacity(0.75)
            }
            if let ms = call.chip.durationMs {
                Text(verbatim: CanvasTurnStrip.duration(ms: ms)).font(.system(size: 10)).opacity(0.55)
            }
        }
    }
}

/// CanvasChipView is one call: as wide as the log of its duration, a red ring when it failed, a dashed outline and 🔒
/// when it was denied (white for the user's own), and a ◷ corner while a background job runs.
struct CanvasChipView: View {
    let chip: CanvasChip

    var body: some View {
        let shape = chip.cls == .mcp ? AnyShape(Capsule()) : AnyShape(RoundedRectangle(cornerRadius: 3))
        let denialColor = chip.denial == .user ? Color.white : CanvasPalette.denial
        shape
            .fill(CanvasPalette.chip(chip.cls).opacity(chip.denial == nil ? 0.6 : 0.2))
            .frame(width: CanvasMetrics.chipWidth(durationMs: chip.durationMs), height: 14)
            .overlay {
                if chip.failed { shape.stroke(CanvasPalette.failure, lineWidth: 1.5) }
                if chip.denial != nil {
                    shape.stroke(denialColor, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                        .shadow(color: .black.opacity(chip.denial == .user ? 0.6 : 0), radius: 0.5)
                    Text(verbatim: "🔒").font(.system(size: 7))
                }
            }
            .overlay(alignment: .topTrailing) {
                if chip.background, chip.running {
                    Text(verbatim: "◷").font(.system(size: 7)).offset(x: 2, y: -3)
                }
            }
            .help(Self.describe(chip))
            .accessibilityElement()
            .accessibilityLabel(Self.describe(chip))
    }

    static func describe(_ chip: CanvasChip) -> String {
        var words = [chip.name]
        if let ms = chip.durationMs { words.append(CanvasTurnStrip.duration(ms: ms)) }
        if chip.failed { words.append("failed") }
        if let denial = chip.denial { words.append("denied (\(denial.rawValue))") }
        if chip.background, chip.running { words.append("running in the background") }
        if let outcome = chip.outcome { words.append(outcome.label) }
        return words.joined(separator: ", ")
    }
}
