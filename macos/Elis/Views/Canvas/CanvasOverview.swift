import ElisCore
import SwiftUI

/// One agent's bar in an overview row's gantt: its share of the turn's span and the row it sits on.
struct CanvasGanttBar: Equatable {
    var start: Double
    var end: Double
    var row: Int
    var color: String?
    var state: String

    static let rows = 6

    /// bars places the rails that ran during `turn`, which spans to `end` (its duration, else the next turn or now).
    static func bars(for turn: CanvasTurn, end: Date?, rails: [CanvasRail], now: Date) -> [CanvasGanttBar] {
        guard let start = turn.start else { return [] }
        let finish = turn.durationMs.map { start.addingTimeInterval(Double($0) / 1000) } ?? end ?? now
        let span = max(1, finish.timeIntervalSince(start))
        return rails.compactMap { rail in
            guard let from = rail.start, from < finish else { return nil }
            let to = rail.end ?? now
            guard to > start else { return nil }
            return CanvasGanttBar(start: max(0, from.timeIntervalSince(start) / span), end: min(1, to.timeIntervalSince(start) / span),
                                  row: rail.column % rows, color: rail.color, state: rail.state)
        }
    }
}

/// CanvasOverviewRow draws a turn in one `Canvas`: its strip, the prompt's first line and the agent gantt.
/// A click opens the turn at turn level in place.
struct CanvasOverviewRow: View {
    let turn: CanvasTurn
    let bars: [CanvasGanttBar]
    let model: PaneCanvasModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let ganttWidth = 200.0

    var body: some View {
        let strip = Text(CanvasTurnStrip.line(turn)).font(.system(size: 11, design: .monospaced))
        let prompt = turn.prompt.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let colors = bars.map { CanvasPalette.sender($0.color) ?? CanvasPalette.chip(.agent) }
        let failure = CanvasPalette.failure
        let pulses = model.onScreen && !reduceMotion && bars.contains { $0.state == "running" }
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !pulses)) { context in
            let phase = pulses ? CanvasRails.fade(context.date) : 1
            Canvas { gc, size in
                let gantt = Self.ganttWidth
                let text = max(0, size.width - gantt - 12)
                var line = gc
                line.clip(to: Path(CGRect(x: 0, y: 0, width: text, height: size.height)))
                // drawn at a point, each text keeps one line and the clip cuts what passes the gantt
                let resolved = line.resolve(strip)
                line.draw(resolved, at: CGPoint(x: 0, y: size.height / 2), anchor: .leading)
                let promptX = resolved.measure(in: CGSize(width: CGFloat.infinity, height: size.height)).width + 12
                if promptX < text {
                    line.draw(Text(verbatim: prompt).font(.system(size: 12)), at: CGPoint(x: promptX, y: size.height / 2), anchor: .leading)
                }
                let left = size.width - gantt
                for (bar, color) in zip(bars, colors) {
                    let y = 2 + Double(bar.row) * 4
                    let width = max(2, (bar.end - bar.start) * gantt)
                    let rect = CGRect(x: left + bar.start * gantt, y: y, width: width, height: 3)
                    gc.fill(Path(rect), with: .color(color.opacity(bar.state == "running" ? phase : 0.8)))
                    if bar.state == "failed" {
                        gc.fill(Path(CGRect(x: rect.maxX - 3, y: y, width: 3, height: 3)), with: .color(failure))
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
