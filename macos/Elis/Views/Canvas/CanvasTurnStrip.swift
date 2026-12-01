import ElisCore
import SwiftUI

/// CanvasTurnStrip is a turn's one-line outcome; a part the turn lacks is left out, never shown as zero.
/// With `replay`, its `N ▶` is the button that replays from the turn.
struct CanvasTurnStrip: View {
    let turn: CanvasTurn
    var replay: (() -> Void)?
    static let sequenceCap = 24
    static let denialOrder: [CanvasDenial] = [.hook, .auto, .rule, .user]

    var body: some View {
        HStack(spacing: 0) {
            if let replay {
                Button(action: replay) { Text(verbatim: "\(turn.id) ▶") }
                    .buttonStyle(.plain)
                    .help("Replay from this turn")
                    .accessibilityLabel("replay from turn \(turn.id)")
                    .accessibilityIdentifier("canvas-replay-\(turn.id)")
            }
            Text(Self.line(turn, from: replay == nil ? 0 : 1))
                .truncationMode(.tail)
                .accessibilityLabel(Self.parts(turn).map(\.text).joined(separator: ", "))
                .accessibilityIdentifier("canvas-strip-\(turn.id)")
        }
        .font(.system(size: 11, design: .monospaced))
        .lineLimit(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.secondary.opacity(0.25)).frame(height: 1) }
    }

    struct Part: Equatable {
        var text: String
        var color: Color?
    }

    /// parts are the strip's pieces in order: number, start, duration, end, lines, errors, denials, PR, sequence.
    static func parts(_ turn: CanvasTurn) -> [Part] {
        var parts = [Part(text: "\(turn.id) ▶")]
        if let start = turn.start { parts.append(Part(text: startFormat.string(from: start))) }
        if let ms = turn.durationMs { parts.append(Part(text: duration(ms: ms))) }
        switch turn.end {
        case .done: parts.append(Part(text: "◆ done", color: CanvasPalette.success))
        case .failed: parts.append(Part(text: "■ failed", color: CanvasPalette.failure))
        case .waiting: parts.append(Part(text: "⏳ waiting for you", color: CanvasPalette.denial))
        case .running: break
        }
        if turn.added > 0 || turn.removed > 0 { parts.append(Part(text: "+\(turn.added) −\(turn.removed)")) }
        if turn.errors > 0 { parts.append(Part(text: "✗ \(turn.errors)", color: CanvasPalette.failure)) }
        for denial in denialOrder {
            if let count = turn.denials[denial], count > 0 { parts.append(Part(text: "🔒 \(count) \(denial.rawValue)", color: CanvasPalette.denial)) }
        }
        if let pr = turn.pr { parts.append(Part(text: pr)) }
        let sequence = sequencePieces(turn.sequence)
        if !sequence.isEmpty { parts.append(Part(text: sequence.map(\.text).joined())) }
        return parts
    }

    /// line is the strip as one attributed line, from part `first` on.
    static func line(_ turn: CanvasTurn, from first: Int = 0) -> AttributedString {
        var line = AttributedString()
        let parts = parts(turn)
        for (index, part) in parts.enumerated() where index >= first {
            if index > 0 { line += AttributedString("  ") }
            let pieces = index == parts.count - 1 && !turn.sequence.isEmpty ? sequencePieces(turn.sequence) : [part]
            for piece in pieces {
                var text = AttributedString(piece.text)
                if let color = piece.color { text.foregroundColor = color }
                line += text
            }
        }
        return line
    }

    /// The run-length sequence as coloured pieces, capped at `sequenceCap` glyphs, then `…`.
    private static func sequencePieces(_ runs: [CanvasRun]) -> [Part] {
        var pieces: [Part] = [], count = 0
        for run in runs {
            let take = min(run.count, sequenceCap - count)
            guard take > 0 else { break }
            pieces.append(Part(text: String(repeating: glyph(run), count: take),
                               color: run.failed ? CanvasPalette.failure : CanvasPalette.chip(run.cls)))
            count += take
        }
        if runs.reduce(0, { $0 + $1.count }) > sequenceCap { pieces.append(Part(text: "…")) }
        return pieces
    }

    static func glyph(_ run: CanvasRun) -> String {
        switch run.cls {
        case .test: run.failed ? "✗" : "✓"
        case .build: "⚙"
        case .lint: "≋"
        case .gitWrite: "⇡"
        case .gitRead: "⎇"
        case .search: "⌕"
        case .run: "▶"
        default: "›"
        }
    }

    /// duration reads `42 s`, `38 min` or `1 h 38 min`; under a second, `850 ms`.
    static func duration(ms: Int) -> String {
        if ms < 1000 { return "\(ms) ms" }
        let seconds = ms / 1000
        if seconds < 60 { return "\(seconds) s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    private static let startFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "dd.MM HH:mm"
        return format
    }()
}
