import Foundation
import Testing
@testable import ElisCore

struct CanvasLayoutTests {
    private func layout(_ model: CanvasModel, level: CanvasLevel = .detail, lanes: [String] = []) -> CanvasLayout {
        CanvasLayout(model: model, level: level, width: 900, expanded: [], lanes: lanes)
    }

    @Test func prefixSumsFindTheIndexAtAnOffsetAndUpdateInPlace() {
        var sums = CanvasPrefixSums([10, 20, 30])
        #expect(sums.index(atOffset: 15) == 1)
        #expect(sums.index(atOffset: 0) == 0)
        #expect(sums.index(atOffset: 30) == 2)
        #expect(sums.sum(upTo: 2) == 30)
        sums.set(0, 40)
        #expect(sums.sum(upTo: 3) == 90)
        #expect(sums.total == 90)
        #expect(sums.index(atOffset: 45) == 1)
    }

    @Test func blocksOfOneLaneNeverOverlap() {
        let fixture = CanvasFixtures.synthetic(items: 1000)
        let model = CanvasBuilder.build(items: fixture.items, pending: [], meta: nil, agentItems: fixture.agentItems)
        let lanes = ["agent-0", "agent-3"]
        let layout = layout(model, lanes: lanes)
        for lane in [CanvasLane.lead] + lanes.map(CanvasLane.agent) {
            let frames = model.blocks.filter { $0.lane == lane }.compactMap { layout.frame(of: .block($0.id)) }
            #expect(frames.count > 3)
            for (upper, lower) in zip(frames, frames.dropFirst()) { #expect(upper.y + upper.height <= lower.y) }
        }
    }

    @Test func theChipWidthGrowsWithTheLogOfTheDuration() {
        #expect(CanvasMetrics.chipWidth(durationMs: nil) == 14)
        #expect(abs(CanvasMetrics.chipWidth(durationMs: 100) - 14.11) < 0.01)
        #expect(abs(CanvasMetrics.chipWidth(durationMs: 60_000) - 31.45) < 0.01)
        #expect(abs(CanvasMetrics.chipWidth(durationMs: 3_600_000) - 43.89) < 0.01)
        #expect(CanvasMetrics.chipWidth(durationMs: Int.max) == 46)
        #expect(CanvasMetrics.tickWidth(durationMs: 0) == 3)
        #expect(CanvasMetrics.tickWidth(durationMs: Int.max) == 60)
    }

    @Test func onlyElementsInTheRectPlusMarginAreReturned() {
        let layout = layout(CanvasFixtures.model(blocks: 1000, turns: 50, seamsAfter: [300]))
        let rect = CanvasRect(x: 0, y: 20_000, width: 900, height: 800)
        let margin = 100.0
        let grown = CanvasRect(x: -margin, y: rect.y - margin, width: rect.width + 2 * margin, height: rect.height + 2 * margin)
        let found = layout.elements(in: rect, margin: margin)
        #expect(!found.isEmpty)
        #expect(found.count < 60)
        let model = CanvasFixtures.model(blocks: 1000, turns: 50, seamsAfter: [300])
        let every = model.blocks.map { CanvasElement.block($0.id) } + model.turns.map { .strip($0.id) } + model.seams.indices.map { .seam($0) }
        #expect(Set(found) == Set(every.filter { layout.frame(of: $0)?.intersects(grown) == true }))
    }

    @Test func stripsAndSeamsNeverCoverAnExpandedAgentLane() throws {
        var model = CanvasFixtures.model(blocks: 40, turns: 4, seamsAfter: [15])
        model.rails = [CanvasRail(id: "x", name: "x", start: CanvasFixtures.base.addingTimeInterval(2), state: "running")]
        model.blocks += (0..<30).map { CanvasBlock(id: "x/\($0)", kind: .reply, turn: 1, lane: .agent("x"), at: $0, text: "agent step \($0)") }
        let layout = layout(model, lanes: ["x"])
        let agentFrames = (0..<30).compactMap { layout.frame(of: .block("x/\($0)")) }
        let lastAgent = try #require(agentFrames.last)
        #expect(lastAgent.y > layout.y(ofTurn: 2) ?? .infinity)
        for element in model.turns.map({ CanvasElement.strip($0.id) }) + [.seam(0)] {
            let frame = try #require(layout.frame(of: element))
            #expect(!agentFrames.contains { $0.intersects(frame) })
        }
    }

    @Test func aCollapsedBlockIsAtMostThreeLinesAndAChipRow() {
        var block = CanvasBlock(id: "b", kind: .reply, turn: 1, lane: .lead, at: 0, text: String(repeating: "word ", count: 2000))
        block.chips = (0..<200).map { CanvasChip(id: "c\($0)", cls: .read, name: "Read") }
        var metrics = CanvasMetrics()
        #expect(metrics.estimatedHeight(block, level: .detail, expanded: false) <= 2 * 14 + 16 * 4)
        #expect(metrics.estimatedHeight(block, level: .detail, expanded: true) > 2 * 14 + 16 * 4)
        metrics.scale = 2
        #expect(metrics.estimatedHeight(block, level: .detail, expanded: false) == 2 * 14 + 32 * 4)
    }

    @Test func aPileIsOneRowUntilExpandedAndThenGrowsByItsCallRows() throws {
        var model = CanvasModel()
        var pile = CanvasBlock(id: "p", kind: .pile, turn: 1, lane: .lead, at: 0)
        pile.chips = (0..<5).map { CanvasChip(id: "c\($0)", cls: .read, name: "Read") }
        pile.paths = ["/a/one.swift"]
        model.blocks = [pile]
        let collapsed = try #require(CanvasLayout(model: model, level: .detail, width: 900, expanded: [], lanes: []).frame(of: .block("p")))
        let open = try #require(CanvasLayout(model: model, level: .detail, width: 900, expanded: ["p"], lanes: []).frame(of: .block("p")))
        #expect(collapsed.height == 2 * 14 + 16)
        #expect(open.height == 2 * 14 + 16 * 7)
    }

    @Test func aCollapsedEditCountsItsFileCards() {
        var edit = CanvasBlock(id: "e", kind: .edit, turn: 1, lane: .lead, at: 0, text: "x")
        let bare = CanvasMetrics().estimatedHeight(edit, level: .detail, expanded: false)
        edit.paths = ["/a/one.swift", "/a/two.swift"]
        #expect(CanvasMetrics().estimatedHeight(edit, level: .detail, expanded: false) == bare + 2 * 16)
    }

    @Test func aMeasuredHeightMovesEverythingBelowIt() throws {
        var layout = layout(CanvasFixtures.model(blocks: 100, turns: 5))
        let before = try #require(layout.frame(of: .block("b50")))
        let above = try #require(layout.frame(of: .block("b49")))
        let below = try #require(layout.frame(of: .block("b51")))
        layout.setMeasuredHeight(before.height + 37, of: "b50")
        #expect(layout.frame(of: .block("b50"))?.height == before.height + 37)
        #expect(layout.frame(of: .block("b51"))?.y == below.y + 37)
        #expect(layout.frame(of: .block("b49")) == above)
    }

    @Test func overviewHasOneRowPerTurnAndSeams() {
        let layout = layout(CanvasFixtures.model(blocks: 380, turns: 38, seamsAfter: [195]), level: .overview)
        #expect(layout.contentSize.height == 38 * 28 + 22)
        #expect(layout.frame(of: .block("b0")) == nil)
        #expect(layout.frame(of: .overviewRow(1))?.y == 0)
        #expect(layout.frame(of: .seam(0))?.y == Double(20 * 28))
    }

    @Test func theTurnUnderAPointSurvivesALevelChange() throws {
        let model = CanvasFixtures.model(blocks: 200, turns: 10, seamsAfter: [99])
        let layouts = CanvasLevel.allCases.map { layout(model, level: $0) }
        for from in layouts {
            for point in stride(from: -50.0, through: from.contentSize.height + 50, by: 97) {
                let turn = try #require(from.turn(atY: point))
                for to in layouts {
                    let y = try #require(to.y(ofTurn: turn))
                    #expect(to.turn(atY: y) == turn)
                }
            }
        }
    }

    @Test func aRailSpansItsAgentsLifetime() throws {
        var model = CanvasFixtures.model(blocks: 40, turns: 4)
        model.rails = [
            CanvasRail(id: "a", name: "a", start: CanvasFixtures.base.addingTimeInterval(5.2), end: CanvasFixtures.base.addingTimeInterval(11.9), state: "done"),
            CanvasRail(id: "b", name: "b", start: CanvasFixtures.base.addingTimeInterval(20), state: "running"),
            CanvasRail(id: "c", name: "c", start: CanvasFixtures.base.addingTimeInterval(20), state: "done"),
        ]
        model.rails[1].column = 1
        let layout = layout(model)
        let first = try #require(layout.frame(of: .block("b5")))
        let last = try #require(layout.frame(of: .block("b12")))
        let rail = try #require(layout.frame(of: .rail("a")))
        #expect(rail.y == first.y)
        #expect(rail.y + rail.height == last.y + last.height)
        #expect(rail.x >= 320)
        let running = try #require(layout.frame(of: .rail("b")))
        #expect(running.x == rail.x + 20)
        #expect(running.y + running.height == layout.contentSize.height)
        let unended = try #require(layout.frame(of: .rail("c")))
        #expect(unended.y == running.y)
        #expect(unended.height == 0)
    }

    @Test func anExpandedLaneHasItsOwnColumnFromWhereItsRailStarts() throws {
        let fixture = CanvasFixtures.synthetic(items: 1000)
        let model = CanvasBuilder.build(items: fixture.items, pending: [], meta: nil, agentItems: fixture.agentItems)
        let layout = layout(model, lanes: ["agent-0", "agent-3"])
        let lane = try #require(layout.laneFrame("agent-3"))
        let first = try #require(model.blocks.first { $0.lane == .agent("agent-3") })
        let block = try #require(layout.frame(of: .block(first.id)))
        // the lane's header row sits between where its rail starts and its first block
        #expect(lane.x == block.x && lane.width == block.width && lane.y + CanvasMetrics().laneHeader == block.y)
        #expect(lane.y == layout.frame(of: .rail("agent-3"))?.y)
        #expect(lane.maxY <= layout.contentSize.height)
        #expect(lane.x > (layout.laneFrame("agent-0")?.maxX ?? .infinity))
        #expect(layout.laneFrame("agent-1") == nil)
        #expect(self.layout(model, level: .overview, lanes: ["agent-3"]).laneFrame("agent-3") == nil)
        #expect(layout.railsLeft >= lane.maxX)
    }

    @Test func aScaledMetricWidensTheLanesItsTextFills() {
        let metrics = CanvasMetrics(scale: 1.5)
        #expect(metrics.scale == 1.5)
        #expect(metrics.leadWidth == 480 && metrics.detailWidth == 900 && metrics.agentWidth == 345)
        #expect(metrics.overviewRow == 42 && metrics.stripHeight == 36)
        #expect(metrics.laneHeader == 27)
        #expect(metrics.railWidth == CanvasMetrics().railWidth)
    }

    @Test func theLeadLaneFillsTheViewportLessTheAgentLanesAndRails() throws {
        var model = CanvasFixtures.model(blocks: 40, turns: 4)
        model.rails = [CanvasRail(id: "x", name: "x", start: CanvasFixtures.base.addingTimeInterval(2), state: "running")]
        model.blocks += (0..<3).map { CanvasBlock(id: "x/\($0)", kind: .reply, turn: 1, lane: .agent("x"), at: $0, text: "step") }
        let metrics = CanvasMetrics()
        let wide = CanvasLayout(model: model, level: .detail, width: 1200, expanded: [], lanes: ["x"])
        #expect(wide.leadWidth == 1200 - (10 + 230) - (10 + 14))
        #expect(try #require(wide.frame(of: .block("b0"))).width == wide.leadWidth)
        #expect(wide.contentSize.width == 1200)
        #expect(CanvasLayout(model: model, level: .detail, width: 700, expanded: [], lanes: ["x"]).leadWidth == metrics.detailWidth)
        #expect(CanvasLayout(model: model, level: .overview, width: 1200, expanded: [], lanes: ["x"]).leadWidth == metrics.leadWidth)
    }

    @Test func aWiderLeadLaneEstimatesFewerLines() {
        let block = CanvasBlock(id: "b", kind: .reply, turn: 1, lane: .lead, at: 0, text: String(repeating: "word ", count: 60))
        let metrics = CanvasMetrics()
        let narrow = metrics.estimatedHeight(block, level: .detail, expanded: true)
        #expect(narrow == metrics.estimatedHeight(block, level: .detail, expanded: true, leadWidth: metrics.detailWidth))
        #expect(metrics.estimatedHeight(block, level: .detail, expanded: true, leadWidth: 900) < narrow)
    }

    @Test func anEmptyModelHasAZeroContentSize() {
        for level in CanvasLevel.allCases {
            let size = layout(CanvasModel(), level: level).contentSize
            #expect(size.width == 0 && size.height == 0)
            #expect(layout(CanvasModel(), level: level).elements(in: CanvasRect(x: 0, y: 0, width: 500, height: 500), margin: 100).isEmpty)
        }
    }
}

struct CanvasFlightPathTests {
    private let viewport = CanvasRect(x: 0, y: 1000, width: 800, height: 600)

    @Test func aFlightLeavesTheCentreOfItsBlockInView() {
        let block = CanvasRect(x: 0, y: 1100, width: 500, height: 80)
        let start = CanvasFlightPath.start(block: block, viewport: viewport, planetY: 30)
        #expect(start.x == 250 && start.y == 140)
    }

    @Test func aPartlyVisibleBlockStartsFromItsVisiblePart() {
        let block = CanvasRect(x: 0, y: 900, width: 1200, height: 140)
        let scrolled = CanvasRect(x: 200, y: 1000, width: 800, height: 600)
        let start = CanvasFlightPath.start(block: block, viewport: scrolled, planetY: 30)
        #expect(start.x == 400 && start.y == 20)
    }

    @Test func aBlockOffScreenOrMissingStartsAtTheScrollersEdgeAtThePlanetsHeight() {
        let below = CanvasRect(x: 0, y: 1700, width: 500, height: 80)
        for block in [below, nil] {
            let start = CanvasFlightPath.start(block: block, viewport: viewport, planetY: 30)
            #expect(start.x == 800 && start.y == 30)
        }
    }
}
