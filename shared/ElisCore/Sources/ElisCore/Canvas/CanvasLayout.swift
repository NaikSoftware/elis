import Foundation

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

public struct CanvasMetrics: Sendable {
    public var leadWidth = 320.0
    public var detailWidth = 600.0
    public var agentWidth = 230.0
    public var gap = 10.0
    public var railWidth = 14.0
    public var railGap = 6.0
    public var orbitWidth = 110.0
    public var stripHeight = 24.0
    public var seamHeight = 22.0
    public var bandHeight = 30.0
    public var overviewRow = 28.0
    /// The row above an expanded agent lane's first block that names the lane.
    public var laneHeader = 18.0
    public var lineHeight = 16.0
    public var blockPadding = 14.0
    public var chipCap = 40
    public var scale = 1.0

    public init() {}

    /// A text scale widens the lanes and the text rows with it, so a block wraps as it does at 1 and only grows.
    public init(scale: Double) {
        self.scale = scale
        leadWidth *= scale
        detailWidth *= scale
        agentWidth *= scale
        stripHeight *= scale
        seamHeight *= scale
        bandHeight *= scale
        overviewRow *= scale
        laneHeader *= scale
    }

    public static func chipWidth(durationMs: Int?) -> Double {
        guard let ms = durationMs else { return 14 }
        return min(46, max(14, 12 + 7 * log10(Double(ms) / 100 + 1)))
    }

    public static func tickWidth(durationMs: Int) -> Double {
        min(60, max(3, 14 * log10(Double(durationMs) / 100 + 1)))
    }

    /// At detail the lead lane fills what the agent lanes and the rails leave of `viewport`, never narrower than
    /// `detailWidth`; the overview keeps `leadWidth`.
    public func leadLaneWidth(_ level: CanvasLevel, viewport: Double, agentLanes: Int, railColumns: Int) -> Double {
        guard level == .detail else { return leadWidth }
        let rails = railColumns > 0 ? gap + Double(railColumns) * (railWidth + railGap) - railGap : 0
        return max(detailWidth, viewport - Double(agentLanes) * (gap + agentWidth) - rails)
    }

    /// A first guess until the view measures the block: wrapped text, chip rows and one line per path.
    /// `leadWidth` is the layout's lead lane width; nil takes the level's fixed width.
    public func estimatedHeight(_ block: CanvasBlock, level: CanvasLevel, expanded: Bool, leadWidth: Double? = nil) -> Double {
        if level == .overview { return overviewRow }
        if block.kind == .compactBand { return bandHeight }
        // a folded pile is its one label row; open, a row per call and its file cards
        if block.kind == .pile { return 2 * blockPadding + lineHeight * scale * Double(expanded ? 1 + block.chips.count + block.paths.count : 1) }
        let width = block.lane == .lead ? leadWidth ?? leadLaneWidth(level, viewport: 0, agentLanes: 0, railColumns: 0) : agentWidth
        let inner = width - 2 * blockPadding
        // about 7 pt per character at scale 1
        let perLine = max(1, Int(inner / (7 * scale)))
        var textLines = 0
        if let text = block.text, !text.isEmpty {
            for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
                textLines += max(1, (paragraph.count + perLine - 1) / perLine)
            }
        }
        let chipsWidth = block.chips.prefix(chipCap).reduce(0.0) { $0 + Self.chipWidth(durationMs: $1.durationMs) + 2 }
        var chipRows = Int((chipsWidth / inner).rounded(.up))
        if !expanded {
            textLines = min(textLines, 3)
            chipRows = min(chipRows, 1)
        }
        let lines = textLines + chipRows + block.paths.count
        return 2 * blockPadding + lineHeight * scale * Double(max(1, lines))
    }
}

public enum CanvasElement: Hashable, Sendable {
    case block(String), strip(Int), seam(Int), rail(String), overviewRow(Int)
}

/// CanvasLayout places the canvas in per-lane stacks whose heights live in prefix sums, so a measured height and a culling query cost O(log n).
public struct CanvasLayout: Sendable {
    private struct Lane: Sendable {
        var x: Double
        var width: Double
        var gap: Double
        var rail: Int?
        var elements: [CanvasElement] = []
        var heights: [Double] = []
        var sums = CanvasPrefixSums([])

        mutating func add(_ element: CanvasElement, _ height: Double) {
            elements.append(element)
            heights.append(height)
        }
    }

    private struct RailSpan: Sendable {
        var id: String
        var column: Int
        var start: Int?
        var end: Int?
        var running: Bool
    }

    private let level: CanvasLevel
    private let metrics: CanvasMetrics
    private var lanes: [Lane] = []
    private var rails: [RailSpan] = []
    private var railsX = 0.0
    private var contentWidth = 0.0
    private var position: [CanvasElement: (lane: Int, index: Int)] = [:]
    private var turnIDs: [Int] = []
    private var leadTurns: [Int] = []
    private var leadEntries: [Int] = []
    /// The lead lane's width, which a hosted lead block is measured at.
    public let leadWidth: Double

    /// `width` is the viewport's; at detail level the lead lane widens to fill it.
    public init(model: CanvasModel, level: CanvasLevel, width: Double, expanded: Set<String>, lanes: [String], metrics: CanvasMetrics = .init()) {
        self.level = level
        self.metrics = metrics
        turnIDs = model.turns.map(\.id)
        let leadBlocks = model.blocks.indices.filter { model.blocks[$0].lane == .lead }
        leadTurns = leadBlocks.map { model.blocks[$0].turn }
        rails = Self.spans(model, leadBlocks: leadBlocks)
        let columns = (rails.map(\.column).max() ?? -1) + 1
        let leadWidth = metrics.leadLaneWidth(level, viewport: width, agentLanes: lanes.count, railColumns: columns)
        self.leadWidth = leadWidth
        var lead = Lane(x: 0, width: leadWidth, gap: level == .overview ? 0 : metrics.gap)
        let estimate = { (block: CanvasBlock) in
            metrics.estimatedHeight(block, level: level, expanded: expanded.contains(block.id), leadWidth: leadWidth)
        }
        if level == .overview {
            Self.stackOverview(model, into: &lead, metrics: metrics)
        } else {
            leadEntries = Self.stackLead(model, leadBlocks: leadBlocks, into: &lead, metrics: metrics, estimate: estimate)
        }
        self.lanes = [lead]
        var right = leadWidth
        if level != .overview {
            for agent in lanes {
                var lane = Lane(x: right + metrics.gap, width: metrics.agentWidth, gap: metrics.gap, rail: rails.firstIndex { $0.id == agent })
                for block in model.blocks where block.lane == .agent(agent) {
                    lane.add(.block(block.id), estimate(block))
                }
                self.lanes.append(lane)
                right = lane.x + lane.width
            }
        }
        railsX = right + metrics.gap
        contentWidth = max(width, columns > 0 ? railsX + Double(columns) * (metrics.railWidth + metrics.railGap) - metrics.railGap : right)
        for laneIndex in self.lanes.indices {
            self.lanes[laneIndex].sums = CanvasPrefixSums(self.lanes[laneIndex].heights.map { $0 + self.lanes[laneIndex].gap })
            for (index, element) in self.lanes[laneIndex].elements.enumerated() { position[element] = (laneIndex, index) }
        }
    }

    private static func stackLead(_ model: CanvasModel, leadBlocks: [Int], into lane: inout Lane, metrics: CanvasMetrics,
                                  estimate: (CanvasBlock) -> Double) -> [Int] {
        var entries: [Int] = []
        var turn = 0, seam = 0
        func strips(before block: Int) {
            while turn < model.turns.count, model.turns[turn].blocks.lowerBound <= block {
                lane.add(.strip(model.turns[turn].id), metrics.stripHeight)
                turn += 1
            }
        }
        for index in leadBlocks {
            strips(before: index)
            let block = model.blocks[index]
            entries.append(lane.elements.count)
            lane.add(.block(block.id), estimate(block))
            while seam < model.seams.count, model.seams[seam].afterBlock <= index {
                lane.add(.seam(seam), metrics.seamHeight)
                seam += 1
            }
        }
        strips(before: .max)
        while seam < model.seams.count {
            lane.add(.seam(seam), metrics.seamHeight)
            seam += 1
        }
        return entries
    }

    // overview rows and seams stack without `gap` (M7)
    private static func stackOverview(_ model: CanvasModel, into lane: inout Lane, metrics: CanvasMetrics) {
        var seam = 0
        for turn in model.turns {
            while seam < model.seams.count, model.seams[seam].afterBlock < turn.blocks.lowerBound {
                lane.add(.seam(seam), metrics.seamHeight)
                seam += 1
            }
            lane.add(.overviewRow(turn.id), metrics.overviewRow)
        }
        while seam < model.seams.count {
            lane.add(.seam(seam), metrics.seamHeight)
            seam += 1
        }
    }

    /// Each rail's nearest lead blocks (positions in the lead order) by time.
    private static func spans(_ model: CanvasModel, leadBlocks: [Int]) -> [RailSpan] {
        let times = leadBlocks.enumerated().compactMap { order, index in model.blocks[index].time.map { ($0, order) } }.sorted { $0.0 < $1.0 }
        func nearest(_ date: Date) -> Int? {
            guard !times.isEmpty else { return nil }
            var low = 0, high = times.count
            while low < high {
                let mid = (low + high) / 2
                if times[mid].0 < date { low = mid + 1 } else { high = mid }
            }
            if low == times.count { return times[low - 1].1 }
            if low > 0, date.timeIntervalSince(times[low - 1].0) <= times[low].0.timeIntervalSince(date) { return times[low - 1].1 }
            return times[low].1
        }
        return model.rails.map { rail in
            RailSpan(id: rail.id, column: rail.column, start: rail.start.flatMap(nearest) ?? (leadBlocks.isEmpty ? nil : 0),
                     end: rail.end.flatMap(nearest), running: rail.state == "running")
        }
    }

    // MARK: - Geometry

    private func origin(of lane: Int) -> Double {
        guard lane > 0 else { return 0 }
        return (lanes[lane].rail.map { railY($0).top } ?? 0) + metrics.laneHeader
    }

    private func end(of lane: Int) -> Double {
        let stack = lanes[lane]
        guard stack.sums.count > 0 else { return origin(of: lane) }
        return origin(of: lane) + stack.sums.total - stack.gap
    }

    public var contentSize: (width: Double, height: Double) {
        let height = lanes.indices.map(end(of:)).max() ?? 0
        return height > 0 ? (contentWidth, height) : (0, 0)
    }

    /// The lead entry a lead block sits in; at overview its turn's row, turn 0 counting as the first.
    private func leadEntry(_ order: Int) -> Int? {
        if level != .overview { return leadEntries[order] }
        guard !turnIDs.isEmpty else { return nil }
        return position[.overviewRow(max(turnIDs[0], leadTurns[order]))]?.index
    }

    private func railY(_ rail: Int) -> (top: Double, bottom: Double) {
        let span = rails[rail]
        let lead = lanes[0]
        let top = span.start.flatMap(leadEntry).map { lead.sums.sum(upTo: $0) } ?? 0
        let bottom = span.running ? end(of: 0) : span.end.flatMap(leadEntry).map { lead.sums.sum(upTo: $0) + lead.heights[$0] } ?? top
        return (top, max(top, bottom))
    }

    private func frame(lane: Int, index: Int) -> CanvasRect {
        let stack = lanes[lane]
        let y = origin(of: lane) + stack.sums.sum(upTo: index)
        if case .overviewRow = stack.elements[index] { return CanvasRect(x: 0, y: y, width: contentWidth, height: stack.heights[index]) }
        return CanvasRect(x: stack.x, y: y, width: stack.width, height: stack.heights[index])
    }

    private func railFrame(_ rail: Int) -> CanvasRect {
        let (top, bottom) = railY(rail)
        return CanvasRect(x: railsX + Double(rails[rail].column) * (metrics.railWidth + metrics.railGap), y: top, width: metrics.railWidth, height: bottom - top)
    }

    public func frame(of element: CanvasElement) -> CanvasRect? {
        if case .rail(let id) = element { return rails.firstIndex { $0.id == id }.map(railFrame) }
        return position[element].map { frame(lane: $0.lane, index: $0.index) }
    }

    /// The column an expanded agent lane fills, from where its rail starts to its last block; nil when it is not laid out.
    public func laneFrame(_ agentID: String) -> CanvasRect? {
        guard let lane = lanes.indices.dropFirst().first(where: { index in lanes[index].rail.map { rails[$0].id == agentID } ?? false })
        else { return nil }
        let top = origin(of: lane) - metrics.laneHeader
        return CanvasRect(x: lanes[lane].x, y: top, width: lanes[lane].width, height: end(of: lane) - top)
    }

    /// Where the rail columns begin; the overview's rows stop short of it.
    public var railsLeft: Double { railsX }

    public func elements(in rect: CanvasRect, margin: Double) -> [CanvasElement] {
        let grown = CanvasRect(x: rect.x - margin, y: rect.y - margin, width: rect.width + 2 * margin, height: rect.height + 2 * margin)
        var found: [CanvasElement] = []
        for lane in lanes.indices where lanes[lane].sums.count > 0 {
            let stack = lanes[lane]
            let origin = origin(of: lane)
            let first = stack.sums.index(atOffset: grown.y - origin)
            let last = min(stack.sums.index(atOffset: grown.maxY - origin), stack.sums.count - 1)
            guard first <= last else { continue }
            for index in first...last where frame(lane: lane, index: index).intersects(grown) { found.append(stack.elements[index]) }
        }
        for rail in rails.indices where railFrame(rail).intersects(grown) { found.append(.rail(rails[rail].id)) }
        return found
    }

    public mutating func setMeasuredHeight(_ height: Double, of blockID: String) {
        guard let (lane, index) = position[.block(blockID)] else { return }
        lanes[lane].heights[index] = height
        lanes[lane].sums.set(index, height + lanes[lane].gap)
    }

    public func y(ofTurn id: Int) -> Double? {
        guard let entry = position[level == .overview ? .overviewRow(id) : .strip(id)] else { return nil }
        return lanes[entry.lane].sums.sum(upTo: entry.index)
    }

    /// The last turn starting at or above `y`; above the first turn, the first.
    public func turn(atY y: Double) -> Int? {
        guard !turnIDs.isEmpty else { return nil }
        var low = 0, high = turnIDs.count
        while low < high {
            let mid = (low + high) / 2
            if (self.y(ofTurn: turnIDs[mid]) ?? 0) <= y { low = mid + 1 } else { high = mid }
        }
        return turnIDs[max(0, low - 1)]
    }
}

public enum CanvasFlightPath {
    /// Where an MCP flight leaves, in the scroller's visible coordinates (`viewport` is the visible layout rect): the
    /// centre of the part of its block the scroller shows, else the scroller's right edge at the planet's height.
    /// The centre, not the right edge, because a lead block that fills the viewport ends next to the orbit column.
    public static func start(block: CanvasRect?, viewport: CanvasRect, planetY: Double) -> (x: Double, y: Double) {
        guard let block, block.intersects(viewport) else { return (viewport.width, planetY) }
        let x = (max(block.x, viewport.x) + min(block.maxX, viewport.maxX)) / 2
        let y = (max(block.y, viewport.y) + min(block.maxY, viewport.maxY)) / 2
        return (x - viewport.x, y - viewport.y)
    }
}
