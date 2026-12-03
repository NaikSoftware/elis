public struct CanvasRect: Equatable, Sendable {
    public var x, y, width, height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    public func intersects(_ other: CanvasRect) -> Bool {
        x < other.maxX && other.x < maxX && y < other.maxY && other.y < maxY
    }
}

/// The chat's one column: rows top to bottom, each `height + gap` in one prefix sum.
public struct CanvasChatLayout: Sendable {
    public static let gap = 8.0
    private static let padding = 12.0

    public let width: Double
    private var heights: [Double]
    private var sums: CanvasPrefixSums
    private let ids: [String]
    private let position: [String: Int]

    public init(rows: [CanvasChatRow], width: Double, expanded: Set<String>, scale: Double) {
        self.width = width
        ids = rows.map(\.id)
        position = Dictionary(rows.enumerated().map { ($1.id, $0) }) { first, _ in first }
        heights = rows.map { Self.estimatedHeight($0, expanded: expanded.contains($0.id), width: width, scale: scale) }
        sums = CanvasPrefixSums(heights.map { $0 + Self.gap })
    }

    public var contentHeight: Double { sums.total }

    public func frame(of rowID: String) -> CanvasRect? {
        position[rowID].map(frame(at:))
    }

    public func rows(in rect: CanvasRect, margin: Double) -> [String] {
        let grown = CanvasRect(x: rect.x - margin, y: rect.y - margin, width: rect.width + 2 * margin, height: rect.height + 2 * margin)
        guard sums.count > 0 else { return [] }
        let first = sums.index(atOffset: grown.y)
        let last = min(sums.index(atOffset: grown.maxY), sums.count - 1)
        guard first <= last else { return [] }
        return (first...last).filter { frame(at: $0).intersects(grown) }.map { ids[$0] }
    }

    public mutating func setMeasuredHeight(_ height: Double, of rowID: String) {
        guard let index = position[rowID] else { return }
        heights[index] = height
        sums.set(index, height + Self.gap)
    }

    /// A first guess until the view measures the row: about 7 pt per character and 16 pt per line at scale 1.
    public static func estimatedHeight(_ row: CanvasChatRow, expanded: Bool, width: Double, scale: Double) -> Double {
        let line = 16 * scale
        let perLine = max(1, Int((width - 2 * padding) / (7 * scale)))
        // scalars, not characters: every rebuild estimates every row, and a guess needs no grapheme breaking
        func wrapped(_ text: String?) -> Int {
            guard let text, !text.isEmpty else { return 0 }
            var lines = 0, run = 0
            for scalar in text.unicodeScalars {
                if scalar == "\n" {
                    lines += max(1, (run + perLine - 1) / perLine)
                    run = 0
                } else {
                    run += 1
                }
            }
            return lines + max(1, (run + perLine - 1) / perLine)
        }
        var lines = 1
        if !row.group.isEmpty {
            if expanded { lines += row.group.count }
        } else if let item = row.item {
            switch item.kind {
            case "tool": if expanded { lines += wrapped(item.output) }
            case "compact": if expanded { lines += wrapped(row.summary?.text) }
            case "message", "compactSummary": if expanded { lines += wrapped(item.text) }
            case "thinking": break
            default: lines = max(1, wrapped(item.text))
            }
        }
        // a run shows its file cards only when open
        let cards = row.group.isEmpty || expanded ? row.paths.count : 0
        return 2 * padding + line * Double(lines + cards)
    }

    private func frame(at index: Int) -> CanvasRect {
        CanvasRect(x: 0, y: sums.sum(upTo: index), width: width, height: heights[index])
    }
}
