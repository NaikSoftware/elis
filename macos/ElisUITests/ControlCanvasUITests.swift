import XCTest

@MainActor
final class ControlCanvasUITests: ControlAPITestCase {
    private func canvas(_ id: String) -> [String: Any]? {
        (try? sessionNodeIfPresent(id: id))?["canvas"] as? [String: Any]
    }

    private func pollCanvas(_ id: String, shown: Bool, timeout: TimeInterval = 10) -> Bool {
        poll(until: shown ? canvas(id)?["pane"] as? String == "left" && canvas(id)?["level"] as? String == "detail" : canvas(id) == nil,
             timeout: timeout)
    }

    func testTheTitlebarButtonTogglesTheCanvasAndTheTreeReadsItBack() throws {
        let id = try activeSessionID()
        // the agent monitor reads the foreground argv every 2 s, and `exec -a` names this sleep claude
        let typed = try sendCommand(typeRequest(text: "zsh -c 'exec -a claude sleep 120'\n", target: id, select: false))
        XCTAssertEqual(typed["ok"] as? Bool, true, "\(typed)")
        addTeardownBlock { [self] in _ = try? sendCommand(typeRequest(text: "\u{3}", target: id, select: false)) }
        XCTAssertTrue(poll(until: (try? sessionNodeIfPresent(id: id))?["agent"] as? String == "claude", timeout: 6),
                      "the tree should report claude: \(String(describing: try? sessionNodeIfPresent(id: id)))")
        XCTAssertTrue(pollCanvas(id, shown: true), "the agent start should open the canvas: \(String(describing: canvas(id)))")
        let button = app.buttons["titlebar-canvas-toggle"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))

        button.click()
        XCTAssertTrue(pollCanvas(id, shown: false), "a click should show the terminal: \(String(describing: canvas(id)))")
        XCTAssertFalse(pollCanvas(id, shown: true, timeout: 5), "the terminal should hold while the agent runs")

        button.click()
        XCTAssertTrue(pollCanvas(id, shown: true), "a second click should show the canvas again: \(String(describing: canvas(id)))")

        _ = try sendCommand(typeRequest(text: "\u{3}", target: id, select: false))
        XCTAssertTrue(pollCanvas(id, shown: false), "the agent's end should drop the canvas: \(String(describing: canvas(id)))")
    }

    func testTheButtonIsVisibleAndDisabledWithoutAnAgent() throws {
        let button = app.buttons["titlebar-canvas-toggle"]

        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertFalse(button.isEnabled)
        XCTAssertNil(canvas(try activeSessionID()))
    }
}
