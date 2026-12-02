import ElisCore
import Testing

struct CanvasPileTests {
    private func chips(_ names: [String]) -> [CanvasChip] {
        names.enumerated().map { CanvasChip(id: "c\($0.offset)", cls: .other, name: $0.element) }
    }

    @Test func aPileLabelNamesThreeToolsThenCounts() {
        let names = ["Read", "Grep", "Read", "mcp__docs__search", "Bash", "Read", "Glob", "Read"]
        #expect(CanvasPile.label(chips(names)) == "Read, Grep, search and 5 other calls")
    }

    @Test func aSinglePileOfOneToolHasNoCount() {
        #expect(CanvasPile.label(chips(["Read"])) == "Read")
        #expect(CanvasPile.label(chips(["Read", "Read"])) == "Read and 1 other call")
    }

    @Test func aRunningPileMarksRunning() {
        var pile = chips(["Read", "Bash"])
        pile[0].failed = true
        pile[1].running = true
        #expect(CanvasPile.mark(pile) == "◯ running")
    }

    @Test func aFailedPileCountsFailures() {
        var pile = chips(["Read", "Bash", "Edit"])
        #expect(CanvasPile.mark(pile) == "✓")
        pile[0].failed = true
        pile[2].denial = .user
        #expect(CanvasPile.mark(pile) == "✗ 2")
    }
}
