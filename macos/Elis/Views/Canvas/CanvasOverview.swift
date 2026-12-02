import ElisCore
import SwiftUI

/// One agent's bar in an overview row's gantt, by time, so a running bar grows with the clock it is drawn at.
struct CanvasGanttBar: Equatable {
    var start: Date
    /// nil while the agent runs.
    var end: Date?
    var row: Int
    var color: String?
    var state: String

    static let rows = 6

    /// bars lists the rails that ran during `turn`, which spans `span` (`end` nil while it runs).
    static func bars(for span: (start: Date, end: Date?), rails: [CanvasRail], now: Date) -> [CanvasGanttBar] {
        let finish = span.end ?? now
        return rails.compactMap { rail in
            guard let from = rail.start, from < finish, (rail.end ?? now) > span.start else { return nil }
            return CanvasGanttBar(start: from, end: rail.end, row: rail.column % rows, color: rail.color, state: rail.state)
        }
    }

    /// span is a turn's time: from its start through its duration, else to the next turn's start, else still running.
    static func span(of turn: CanvasTurn, next: Date?) -> (start: Date, end: Date?)? {
        guard let start = turn.start else { return nil }
        return (start, turn.durationMs.map { start.addingTimeInterval(Double($0) / 1000) } ?? next)
    }
}

/// CanvasOverviewRow draws a turn in one `Canvas`: its strip, the prompt's first line and the agent gantt.
/// A click opens the turn at detail level in place.
struct CanvasOverviewRow: View {
    let turn: CanvasTurn
    /// The next turn's start, where this one ends when it has no duration.
    let next: Date?
    let bars: [CanvasGanttBar]
    let model: PaneCanvasModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.canvasScale) private var scale

    static let ganttWidth = 200.0

    var body: some View {
        let strip = Text(CanvasTurnStrip.line(turn)).font(.system(size: 11 * scale, design: .monospaced))
        let prompt = turn.prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let colors = bars.map { CanvasPalette.sender($0.color) ?? CanvasPalette.chip(.agent) }
        let failure = CanvasPalette.failure
        let running = bars.contains { $0.state == "running" }
        let clock = model.replayClock
        let (span, bars, scale) = (CanvasGanttBar.span(of: turn, next: next), bars, scale)
        // a running bar grows with the clock and fades unless Reduce Motion holds it still
        TimelineView(.animation(minimumInterval: reduceMotion ? 1 : 1.0 / 20, paused: !(model.onScreen && running))) { context in
            let now = clock ?? context.date
            let phase = running && !reduceMotion ? CanvasRails.fade(context.date) : 1
            Canvas { gc, size in
                let gantt = min(Self.ganttWidth * scale, size.width * 0.4)
                let text = max(0, size.width - gantt - 12)
                var line = gc
                line.clip(to: Path(CGRect(x: 0, y: 0, width: text, height: size.height)))
                // drawn at a point, each text keeps one line and the clip cuts what passes the gantt
                let resolved = line.resolve(strip)
                line.draw(resolved, at: CGPoint(x: 0, y: size.height / 2), anchor: .leading)
                let promptX = resolved.measure(in: CGSize(width: CGFloat.infinity, height: size.height)).width + 12
                if promptX < text {
                    line.draw(Text(verbatim: prompt).font(.system(size: 12 * scale)), at: CGPoint(x: promptX, y: size.height / 2), anchor: .leading)
                }
                if let span {
                    let left = size.width - gantt
                    let length = max(1, (span.end ?? now).timeIntervalSince(span.start))
                    for (bar, color) in zip(bars, colors) {
                        let from = max(0, bar.start.timeIntervalSince(span.start) / length)
                        let to = min(1, (bar.end ?? now).timeIntervalSince(span.start) / length)
                        let y = 2 + Double(bar.row) * 4
                        let rect = CGRect(x: left + from * gantt, y: y, width: max(2, (to - from) * gantt), height: 3)
                        gc.fill(Path(rect), with: .color(color.opacity(bar.state == "running" ? phase : 0.8)))
                        if bar.state == "failed" {
                            gc.fill(Path(CGRect(x: rect.maxX - 3, y: y, width: 3, height: 3)), with: .color(failure))
                        }
                    }
                }
                gc.fill(Path(CGRect(x: 0, y: size.height - 1, width: size.width, height: 1)), with: .color(.secondary.opacity(0.25)))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.openTurn(turn.id) }
        .help("Open turn \(turn.id)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CanvasTurnStrip.parts(turn).map(\.text).joined(separator: ", ") + ", " + prompt)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.openTurn(turn.id) }
        .accessibilityIdentifier("canvas-overview-\(turn.id)")
    }
}
