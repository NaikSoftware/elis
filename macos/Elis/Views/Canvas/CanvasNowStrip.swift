import ElisCore
import SwiftUI

/// CanvasNowStrip is the line pinned under the canvas: the current turn, the running call, working agents, background
/// jobs and an open prompt, with elapsed times on the replay clock while one runs.
/// `statusLine` and `limitBanner` are the agent's own screen rows, verbatim; Elis computes no meter of its own.
struct CanvasNowStrip: View {
    let model: PaneCanvasModel
    var statusLine: String?
    var limitBanner: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let height = 30.0

    var body: some View {
        Group {
            if let clock = model.replay?.clock {
                line(clock)
            } else if model.onScreen {
                TimelineView(.periodic(from: .now, by: 1)) { line($0.date) }
            } else {
                line(Date())
            }
        }
        .font(.system(size: 11))
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("canvas-now")
    }

    private func line(_ clock: Date) -> some View {
        let now = model.model.now
        return HStack(spacing: 14) {
            if let turn = now.turn {
                Text(verbatim: "turn \(turn)" + (now.turnStart.map { " · " + Self.elapsed(since: $0, at: clock) } ?? ""))
            }
            if let call = now.running {
                let start = model.items[call.id]?.time.flatMap { try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0) }
                Text(verbatim: "▶ " + call.name + (start.map { " · " + Self.elapsed(since: $0, at: clock) } ?? ""))
                    .foregroundStyle(CanvasPalette.chip(call.cls))
            }
            if now.agents > 0 {
                Text(verbatim: now.agents == 1 ? "1 agent working" : "\(now.agents) agents working")
            }
            ForEach(now.background) { job in
                Text(verbatim: (job.failed ? "✗ " : "⧗ ") + job.name)
                    .foregroundStyle(job.failed ? CanvasPalette.failure : CanvasPalette.chip(job.cls))
            }
            if now.waiting { CanvasWaiting(live: model.onScreen && !reduceMotion) }
            if let limitBanner { Text(verbatim: limitBanner).foregroundStyle(CanvasPalette.denial) }
            Spacer(minLength: 8)
            if let statusLine { Text(verbatim: statusLine).opacity(0.7).truncationMode(.head) }
        }
    }

    /// elapsed reads like the strip's durations; a clock before the start reads `0 ms`.
    static func elapsed(since start: Date, at clock: Date) -> String {
        CanvasTurnStrip.duration(ms: max(0, Int(clock.timeIntervalSince(start) * 1000)) / 1000 * 1000)
    }
}

/// `⏳ waiting for you`, fading slowly while the canvas is live; still under Reduce Motion.
private struct CanvasWaiting: View {
    let live: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !live)) { context in
            Text(verbatim: "⏳ waiting for you")
                .foregroundStyle(CanvasPalette.denial)
                .opacity(live ? CanvasRails.fade(context.date) : 1)
        }
    }
}
