@testable import ElisCore
import Foundation
import Testing

struct ZmxScreenVTTests {
    private func fixture(_ name: String) throws -> String {
        let shared = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: shared.appendingPathComponent("fixtures/\(name)"), encoding: .utf8)
    }

    @Test func zmxVTReplyKeepsFaintAndColour() throws {
        let s = try #require(ZmxScreen(styledOutput: try fixture("zmx-screen-vt.txt")))
        #expect(s.styled)
        let g = s.grid
        #expect(g.colours && g.rows.count <= s.rows)
        #expect(g.text(0) == "dim 1. Yes")
        #expect(g.bright(0) == "    1. Yes")
        #expect(g.rows[0][4].fg != nil && g.rows[0][7].fg == nil)
    }

    @Test func oldZmxReplyIsNotStyled() throws {
        let plain = "7 45 40 0 0 1\n❯ 1. Yes"
        #expect(ZmxScreen(styledOutput: plain) == nil)
        #expect(!ZmxScreen(output: plain)!.grid.colours)
    }

    @Test func overlongVTIsRefused() {
        #expect(ScreenGrid(vt: "abcdef", columns: 3, rows: 1) == nil)
        #expect(ScreenGrid(vt: "a\nb\nc", columns: 3, rows: 2) == nil)
    }
}
