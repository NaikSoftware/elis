import AppKit
import XCTest
@testable import Elis
import ElisCore

@MainActor
final class PaneCanvasCullingTests: XCTestCase {
    private var window: NSWindow!
    private var model: PaneCanvasModel!
    private var document: CanvasDocumentView!

    override func setUp() async throws {
        try await super.setUp()
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }

    override func tearDown() async throws {
        model?.disappeared()
        window.contentView = nil
        window.orderOut(nil)
        (window, model, document) = (nil, nil, nil)
        try await super.tearDown()
    }

    /// A 600 pt viewport over `items`, laid out at detail level once the feed has them all.
    private func mount(_ items: [ControlTranscriptItem]) {
        model = PaneCanvasModel(sessionID: UUID(), paneIdentity: UUID(), remote: false) { request in
            CanvasWindowFixture.page(items, first: request.args?.transcript == nil)
        }
        model.appeared()
        let deadline = Date().addingTimeInterval(10)
        while model.feed.state.items.count < items.count, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(model.feed.state.items.count, items.count)
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        document = CanvasDocumentView(model: model)
        scroll.documentView = document
        window.contentView = scroll
        model.rebuild(level: .detail)
        _ = model.setViewportWidth(800 - 2 * CanvasDocumentView.inset)
        document.update()
    }

    private func scroll(to y: Double) {
        document.scroll(NSPoint(x: 0, y: y))
        document.reconcile(visible: document.visibleRect)
    }

    private var grown: CGRect { document.visibleRect.insetBy(dx: 0, dy: -CanvasDocumentView.margin) }

    func testOnlyBlocksNearTheVisibleRectAreMounted() {
        mount(CanvasWindowFixture.conversation(turns: 1000))
        XCTAssertGreaterThan(document.frame.height, 41_000)

        scroll(to: 40_000)

        XCTAssertEqual(document.visibleRect.minY, 40_000, accuracy: 1)
        XCTAssertFalse(document.mounted.isEmpty)
        XCTAssertLessThan(document.mounted.count, 80)
        for (element, view) in document.mounted {
            XCTAssertTrue(view.frame.intersects(grown), "\(element) at \(view.frame) is outside \(grown)")
        }
    }

    func testScrollingReusesAndRemovesHostingViews() {
        mount(CanvasWindowFixture.conversation(turns: 1000))
        scroll(to: 20_000)
        let before = document.mounted

        scroll(to: 30_000)

        XCTAssertFalse(document.mounted.isEmpty)
        for (element, view) in document.mounted {
            XCTAssertTrue(view.frame.intersects(grown), "\(element) at \(view.frame) is outside \(grown)")
        }
        for (element, view) in before where document.mounted[element] == nil {
            XCTAssertNil(view.superview, "\(element) left the viewport but its view stayed")
        }
    }

    func testAMeasuredHeightKeepsLaterBlocksBelow() throws {
        mount(CanvasWindowFixture.conversation(turns: 3))
        scroll(to: 0)
        let blocks = model.model.blocks.filter { $0.lane == .lead }
        let (first, second) = (try XCTUnwrap(blocks.first), try XCTUnwrap(blocks.dropFirst().first))
        let frame = try XCTUnwrap(model.layout.frame(of: .block(first.id)))

        model.setMeasuredHeight(frame.height + 500, of: first.id, width: frame.width)
        document.reconcile(visible: document.visibleRect)

        let top = try XCTUnwrap(document.mounted[.block(first.id)]?.frame)
        let below = try XCTUnwrap(document.mounted[.block(second.id)]?.frame)
        XCTAssertEqual(top.height, frame.height + 500, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(below.minY, top.maxY)
    }
}
