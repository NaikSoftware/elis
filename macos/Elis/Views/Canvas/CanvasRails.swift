import AppKit
import ElisCore
import SwiftUI

/// One rail as the rails view draws it: its frame in the view and each mark's y by time along the rail's lifetime.
struct CanvasRailDraw: Equatable, Identifiable {
    struct Mark: Equatable {
        var kind: CanvasRailMark.Kind
        var y: Double
    }

    var id: String
    var frame: CGRect
    var color: String?
    var state: String
    var marks: [Mark]

    init(rail: CanvasRail, frame: CGRect, now: Date) {
        id = rail.id
        self.frame = frame
        color = rail.color
        state = rail.state
        let start = rail.start ?? now
        let span = max(1, (rail.end ?? now).timeIntervalSince(start))
        marks = rail.marks.map { mark in
            let share = min(1, max(0, mark.time.timeIntervalSince(start) / span))
            return Mark(kind: mark.kind, y: frame.minY + share * frame.height)
        }
    }
}

/// CanvasRails draws every rail in view in one `Canvas`: the lifetime bar, its marks and the end cap.
struct CanvasRails: View {
    let rails: [CanvasRailDraw]
    let model: PaneCanvasModel
    let style: CanvasStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// fade is the running cap's opacity, a slow pulse.
    static func fade(_ date: Date) -> Double {
        0.35 + 0.65 * (0.5 + 0.5 * cos(date.timeIntervalSinceReferenceDate * .pi / 0.9))
    }

    var body: some View {
        let colors = rails.map { CanvasPalette.sender($0.color) ?? CanvasPalette.chip(.agent) }
        let (success, failure, message) = (CanvasPalette.success, CanvasPalette.failure, CanvasPalette.chip(.gitWrite))
        let pulses = model.onScreen && !reduceMotion && rails.contains { $0.state == "running" }
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !pulses)) { context in
            let phase = pulses ? Self.fade(context.date) : 1
            Canvas { gc, _ in
                for (rail, color) in zip(rails, colors) {
                    let frame = rail.frame
                    let bar = CGRect(x: frame.midX - 3, y: frame.minY, width: 6, height: max(6, frame.height - 10))
                    gc.fill(Capsule().path(in: bar), with: .color(color.opacity(0.55)))
                    for mark in rail.marks {
                        switch mark.kind {
                        case .testOk: gc.fill(Path(CGRect(x: frame.minX + 3, y: mark.y - 2, width: 8, height: 4)), with: .color(success))
                        case .testFail: gc.fill(Path(CGRect(x: frame.minX + 3, y: mark.y - 2, width: 8, height: 4)), with: .color(failure))
                        case .error: gc.fill(Circle().path(in: CGRect(x: frame.midX - 2.5, y: mark.y - 2.5, width: 5, height: 5)), with: .color(failure))
                        case .message: gc.fill(Circle().path(in: CGRect(x: frame.midX - 2.5, y: mark.y - 2.5, width: 5, height: 5)), with: .color(message))
                        case .denial: gc.draw(Text(verbatim: "🔒").font(.system(size: 8)), at: CGPoint(x: frame.midX, y: mark.y))
                        }
                    }
                    let cap = CGPoint(x: frame.midX, y: frame.maxY - 5)
                    switch rail.state {
                    case "running":
                        gc.fill(Circle().path(in: CGRect(x: cap.x - 4, y: cap.y - 4, width: 8, height: 8)), with: .color(color.opacity(phase)))
                    case "failed":
                        gc.draw(Text(verbatim: "✕").font(.system(size: 10, weight: .bold)).foregroundColor(failure), at: cap)
                    default:
                        gc.draw(Text(verbatim: "◆").font(.system(size: 10)).foregroundColor(success), at: cap)
                    }
                }
            }
        }
        .environment(\.colorScheme, style.scheme)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rails.count == 1 ? "1 agent rail" : "\(rails.count) agent rails")
        .accessibilityIdentifier("canvas-rails")
    }
}

/// CanvasLaneHeader names an expanded agent lane; ⊟ folds it back into its rail.
struct CanvasLaneHeader: View {
    let name: String
    let style: CanvasStyle
    let collapse: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: collapse) { Text(verbatim: "⊟") }
                .buttonStyle(.plain)
                .help("Fold the lane into its rail")
                .accessibilityLabel("collapse \(name)")
            Text(verbatim: name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(style.foreground)
        .environment(\.colorScheme, style.scheme)
    }
}

/// A hosting view the pointer passes through, so the scroller's own click recognizer decides what a click hit.
final class CanvasPassiveHost<Content: View>: NSHostingView<Content> {
    override func hitTest(_: NSPoint) -> NSView? { nil }
}
