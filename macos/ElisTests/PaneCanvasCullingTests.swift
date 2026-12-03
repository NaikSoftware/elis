import AppKit
import XCTest
@testable import Elis
import ElisCore

@MainActor
final class PaneCanvasCullingTests: XCTestCase {
    private var window: NSWindow!
    private var model: PaneCanvasModel!
    private var document: CanvasDocumentView!
    /// What every tail page answers.
    private var items: [ControlTranscriptItem] = []
    /// What a `before` page answers once `backfill` is set.
    private var earlier: [ControlTranscriptItem] = []
    private var backfill = false
    private var transcript = "t1"

    override func setUp() async throws {
        try await super.setUp()
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }

    override func tearDown() async throws {
        model?.disappeared()
        HtmlOverlayRegistry.shared.setZoom(1)
        window.contentView = nil
        window.orderOut(nil)
        (window, model, document) = (nil, nil, nil)
        try await super.tearDown()
    }

    private func page(_ request: ControlRequest) async -> ControlResponse {
        if request.args?.before != nil {
            while !backfill, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
            var page = CanvasWindowFixture.page(earlier, first: false)
            page.result?.start = 0
            return page
        }
        var page = CanvasWindowFixture.page(items, first: request.args?.transcript != transcript)
        page.result?.transcript = transcript
        page.result?.start = earlier.isEmpty ? 0 : items.first?.at
        return page
    }

    /// A 600 pt viewport over `items`, laid out once the feed has them all.
    private func mount(_ items: [ControlTranscriptItem], earlier: [ControlTranscriptItem] = []) {
        (self.items, self.earlier) = (items, earlier)
        model = PaneCanvasModel(sessionID: UUID(), paneIdentity: UUID(), remote: false) { [unowned self] in await page($0) }
        model.appeared()
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        document = CanvasDocumentView(model: model)
        scroll.documentView = document
        window.contentView = scroll
        window.orderFront(nil)
        _ = model.setViewportWidth(800 - 2 * CanvasDocumentView.inset)
        feed(items.count)
    }

    /// Waits for the feed to hold `count` items, then shows them as the canvas view's rebuild does.
    private func feed(_ count: Int) {
        wait("\(count) items") { model.feed.state.items.count == count }
        model.rebuild()
        document.update()
        settle()
    }

    private func wait(_ what: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(condition(), "timed out waiting for \(what)")
    }

    /// Runs the loop until measured heights stop moving the document.
    private func settle() {
        var last = CGRect.null, still = 0
        let deadline = Date().addingTimeInterval(10)
        while still < 10, Date() < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            let now = CGRect(x: 0, y: document.visibleRect.minY, width: 1, height: document.frame.height)
            still = now == last ? still + 1 : 0
            last = now
        }
        XCTAssertEqual(still, 10, "the document never settled")
    }

    private func scroll(to y: Double) {
        document.scroll(NSPoint(x: 0, y: y))
        document.reconcile(visible: document.visibleRect)
    }

    private var grown: CGRect { document.visibleRect.insetBy(dx: 0, dy: -CanvasDocumentView.margin) }

    /// How far below the viewport's top a mounted row starts.
    private func offset(of rowID: String) throws -> Double {
        try XCTUnwrap(document.mounted[rowID], "\(rowID) is not mounted").frame.minY - document.visibleRect.minY
    }

    private func tool(_ at: Int) -> ControlTranscriptItem {
        var tool = CanvasWindowFixture.item("tool", at)
        (tool.name, tool.id, tool.arg) = ("Bash", "toolu_\(at)", "arg \(at)")
        return tool
    }

    func testOnlyRowsNearTheVisibleRectAreMounted() {
        mount(CanvasWindowFixture.conversation(turns: 1000))
        XCTAssertGreaterThan(document.frame.height, 41_000)

        scroll(to: 40_000)

        XCTAssertEqual(document.visibleRect.minY, 40_000, accuracy: 1)
        XCTAssertFalse(document.mounted.isEmpty)
        XCTAssertLessThan(document.mounted.count, 120)
        for (row, view) in document.mounted {
            XCTAssertTrue(view.frame.intersects(grown), "\(row) at \(view.frame) is outside \(grown)")
        }
    }

    func testScrollingReusesAndRemovesHostingViews() {
        mount(CanvasWindowFixture.conversation(turns: 1000))
        scroll(to: 20_000)
        let before = document.mounted

        scroll(to: 30_000)

        XCTAssertFalse(document.mounted.isEmpty)
        for (row, view) in document.mounted {
            XCTAssertTrue(view.frame.intersects(grown), "\(row) at \(view.frame) is outside \(grown)")
        }
        for (row, view) in before where document.mounted[row] == nil {
            XCTAssertNil(view.superview, "\(row) left the viewport but its view stayed")
        }
    }

    func testAMeasuredHeightKeepsLaterRowsBelow() throws {
        mount(CanvasWindowFixture.conversation(turns: 3))
        scroll(to: 0)
        let (first, second) = (try XCTUnwrap(model.rows.first), try XCTUnwrap(model.rows.dropFirst().first))
        let frame = try XCTUnwrap(model.layout.frame(of: first.id))

        model.setMeasuredHeight(frame.height + 500, of: first.id)
        document.reconcile(visible: document.visibleRect)

        let top = try XCTUnwrap(document.mounted[first.id]?.frame)
        let below = try XCTUnwrap(document.mounted[second.id]?.frame)
        XCTAssertEqual(top.height, frame.height + 500, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(below.minY, top.maxY)
    }

    func testAnAppendAtTheBottomFollowsIt() {
        mount(CanvasWindowFixture.conversation(turns: 50))
        XCTAssertGreaterThan(document.frame.height, 1000)
        XCTAssertEqual(document.visibleRect.maxY, document.frame.height, accuracy: 1)

        items += (0..<5).map { CanvasWindowFixture.item("text", 1000 + $0, text: "more \($0)") }
        feed(items.count)

        XCTAssertEqual(document.visibleRect.maxY, document.frame.height, accuracy: 1)
        XCTAssertNotNil(document.mounted["u1004"])
    }

    func testAnAppendWhileScrolledUpKeepsTheReadRow() throws {
        var items = CanvasWindowFixture.conversation(turns: 19) + [tool(190), tool(191), CanvasWindowFixture.item("text", 195, text: "between")]
        items += (20..<60).flatMap { [CanvasWindowFixture.item("user", $0 * 10, text: "question \($0)"),
                                      CanvasWindowFixture.item("text", $0 * 10 + 1, text: "answer \($0)")] }
        mount(items)
        XCTAssertEqual(model.rows[40].id, "u200")
        model.toggleExpanded(try XCTUnwrap(model.row("group-u190")))
        document.update()
        // the first scroll uses estimated heights and can leave the run across the top, the row a growth keeps in place
        document.scroll(toRow: "u200")
        settle()
        document.scroll(toRow: "u200")
        settle()
        let before = try offset(of: "u200")
        let run = try XCTUnwrap(document.mounted["group-u190"]).frame.height

        self.items.insert(tool(193), at: 40)
        self.items += (0..<5).map { CanvasWindowFixture.item("text", 1000 + $0, text: "more \($0)") }
        feed(self.items.count)

        XCTAssertGreaterThan(try XCTUnwrap(document.mounted["group-u190"]).frame.height, run + 5)
        XCTAssertEqual(try offset(of: "u200"), before, accuracy: 0.5)
    }

    func testABackfilledPageKeepsTheReadRow() throws {
        let all = CanvasWindowFixture.conversation(turns: 500)
        mount(Array(all[500...]), earlier: Array(all[..<500]))
        document.scroll(toRow: "u3500")
        settle()
        let before = try offset(of: "u3500")

        backfill = true
        feed(all.count)

        XCTAssertEqual(model.rows.first?.id, "u0")
        XCTAssertEqual(try offset(of: "u3500"), before, accuracy: 0.5)
    }

    func testANewTranscriptLandsAtTheBottom() {
        mount(CanvasWindowFixture.conversation(turns: 50))
        scroll(to: 500)
        settle()
        XCTAssertLessThan(document.visibleRect.maxY, document.frame.height - 100)

        (transcript, items) = ("t2", Array(CanvasWindowFixture.conversation(turns: 1080).suffix(160)))
        wait("the new transcript") { model.feed.state.held == "t2" }
        feed(items.count)

        XCTAssertGreaterThan(document.frame.height, 3000)
        XCTAssertEqual(document.visibleRect.maxY, document.frame.height, accuracy: 1)
    }

    func testAZoomStepAtTheBottomStaysAtTheBottom() {
        mount(CanvasWindowFixture.conversation(turns: 50))
        let height = document.frame.height
        XCTAssertEqual(document.visibleRect.maxY, height, accuracy: 1)

        HtmlOverlayRegistry.shared.setZoom(1.2)
        document.style = CanvasStyle(foreground: .primary, scheme: .dark, scale: HtmlOverlayRegistry.shared.zoom)
        model.rebuild()
        document.update()
        settle()

        XCTAssertGreaterThan(document.frame.height, height + 50)
        XCTAssertEqual(document.visibleRect.maxY, document.frame.height, accuracy: 1)
    }
}
