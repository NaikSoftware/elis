import Foundation
import Testing
@testable import ElisCore

struct CanvasChatLayoutTests {
    private func text(_ uuid: String, _ text: String = "hello") -> CanvasChatRow {
        var item = ControlTranscriptItem(kind: "text", uuid: uuid, at: 0)
        item.text = text
        return CanvasChatRow(id: uuid, item: item)
    }

    private func run(_ count: Int) -> CanvasChatRow {
        let calls = (0..<count).map { index in
            var call = ControlTranscriptItem(kind: "tool", uuid: "t\(index)", at: 0)
            call.name = "Read"
            call.file = "/tmp/f\(index).swift"
            return call
        }
        return CanvasChatRow(id: "group-t0", group: calls)
    }

    private func layout(_ rows: [CanvasChatRow], expanded: Set<String> = [], scale: Double = 1) -> CanvasChatLayout {
        CanvasChatLayout(rows: rows, width: 600, expanded: expanded, scale: scale)
    }

    @Test func aThoughtAndAClosedMessageOrSummaryEstimateOneLine() {
        let long = String(repeating: "word ", count: 400)
        func row(_ kind: String) -> CanvasChatRow {
            var item = ControlTranscriptItem(kind: kind, uuid: kind, at: 0)
            item.text = long
            return CanvasChatRow(id: kind, item: item)
        }
        for kind in ["thinking", "message", "compactSummary"] {
            #expect(CanvasChatLayout.estimatedHeight(row(kind), expanded: false, width: 600, scale: 1) == 40, "\(kind)")
        }
        #expect(CanvasChatLayout.estimatedHeight(row("thinking"), expanded: true, width: 600, scale: 1) == 40)
        #expect(CanvasChatLayout.estimatedHeight(row("compactSummary"), expanded: true, width: 600, scale: 1) > 40)
    }

    @Test func rowsStackTopToBottomWithTheGap() throws {
        let layout = layout([text("a"), text("b")])
        let first = try #require(layout.frame(of: "a"))
        let second = try #require(layout.frame(of: "b"))
        #expect(first.y == 0)
        #expect(first.width == 600)
        #expect(second.y == first.maxY + CanvasChatLayout.gap)
        #expect(layout.contentHeight == second.maxY + CanvasChatLayout.gap)
    }

    @Test func aMeasuredHeightMovesLaterRowsOnly() throws {
        var layout = layout([text("a"), text("b")])
        let before = layout.contentHeight
        let oldHeight = try #require(layout.frame(of: "a")).height
        layout.setMeasuredHeight(500, of: "a")
        #expect(layout.frame(of: "a")?.y == 0)
        #expect(layout.frame(of: "a")?.height == 500)
        #expect(layout.frame(of: "b")?.y == 500 + CanvasChatLayout.gap)
        #expect(layout.contentHeight == before + 500 - oldHeight)
    }

    @Test func rowsInARectAreTheOnesItTouches() {
        let layout = layout((0..<1000).map { text("r\($0)") })
        let rect = CanvasRect(x: 0, y: 40_000, width: 600, height: 600)
        let found = layout.rows(in: rect, margin: 600)
        let grown = CanvasRect(x: -600, y: 39_400, width: 1800, height: 1800)
        #expect(!found.isEmpty)
        #expect(found.count < 100)
        #expect(found.allSatisfy { layout.frame(of: $0)?.intersects(grown) == true })
        let ys = found.compactMap { layout.frame(of: $0)?.y }
        #expect(ys == ys.sorted())
    }

    @Test func aCollapsedRunEstimatesOneLineAndAnExpandedOneMore() {
        let row = run(5)
        let collapsed = CanvasChatLayout.estimatedHeight(row, expanded: false, width: 600, scale: 1)
        let expanded = CanvasChatLayout.estimatedHeight(row, expanded: true, width: 600, scale: 1)
        let day = CanvasChatLayout.estimatedHeight(CanvasChatRow(id: "day", day: Date()), expanded: false, width: 600, scale: 1)
        #expect(!row.paths.isEmpty)
        #expect(collapsed == day)
        #expect(expanded > collapsed)
        #expect(layout([row], expanded: ["group-t0"]).frame(of: "group-t0")?.height == expanded)
    }

    @Test func longerTextEstimatesTallerAndZoomScalesIt() {
        let short = CanvasChatLayout.estimatedHeight(text("a", "short"), expanded: false, width: 600, scale: 1)
        let long = CanvasChatLayout.estimatedHeight(text("a", String(repeating: "word ", count: 200)), expanded: false, width: 600, scale: 1)
        let zoomed = CanvasChatLayout.estimatedHeight(text("a", "short"), expanded: false, width: 600, scale: 2)
        #expect(long > short)
        #expect(zoomed > short)
    }

    @Test func anUnknownRowHasNoFrame() {
        var layout = layout([text("a")])
        let height = layout.contentHeight
        layout.setMeasuredHeight(500, of: "missing")
        #expect(layout.frame(of: "missing") == nil)
        #expect(layout.contentHeight == height)
    }
}
