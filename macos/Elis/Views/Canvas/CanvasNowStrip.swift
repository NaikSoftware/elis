import ElisCore
import SwiftUI

/// CanvasNowStrip is the line pinned under the canvas: the agent's spinner line, working subagents and an open prompt.
/// `statusLine` and `limitBanner` are the agent's own screen rows, verbatim; Elis computes no meter of its own.
struct CanvasNowStrip: View {
    let model: PaneCanvasModel
    var statusLine: String?
    var limitBanner: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height = 30.0

    var body: some View {
        let agents = model.feed.state.meta?.agents?.filter { $0.state == "running" }.count ?? 0
        HStack(spacing: 14) {
            if let working = model.working {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(verbatim: working).truncationMode(.tail)
                }
                .layoutPriority(1)
            }
            if agents > 0 { Text(verbatim: agents == 1 ? "1 agent working" : "\(agents) agents working") }
            if model.prompt != .none || !model.feed.state.pending.isEmpty { CanvasWaiting(live: model.onScreen && !reduceMotion) }
            if let limitBanner { Text(verbatim: limitBanner).foregroundStyle(CanvasPalette.denial) }
            Spacer(minLength: 8)
            if let statusLine { Text(verbatim: statusLine).opacity(0.7).truncationMode(.head) }
        }
        .canvasFont(11)
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("canvas-now")
    }
}

/// `⏳ waiting for you`, fading slowly while the canvas is live; still under Reduce Motion.
private struct CanvasWaiting: View {
    let live: Bool

    static func fade(_ date: Date) -> Double {
        0.35 + 0.65 * (0.5 + 0.5 * cos(date.timeIntervalSinceReferenceDate * .pi / 0.9))
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !live)) { context in
            Text(verbatim: "⏳ waiting for you")
                .foregroundStyle(CanvasPalette.denial)
                .opacity(live ? Self.fade(context.date) : 1)
        }
    }
}
