@testable import ElisCore
import Testing

struct ScreenGridTests {
    @Test func ansiCaptureKeepsDimCells() throws {
        let g = try ScreenVectors.capture("idle-placeholder-45")
        let r = try #require(g.rows.indices.last { g.text($0).hasPrefix("❯ ") })
        #expect(g.text(r).hasPrefix("❯ Try"))
        #expect(g.bright(r).trimmingCharacters(in: .whitespaces) == "❯")
    }

    @Test func textGridHasNoColours() {
        let g = ScreenGrid(text: "a\n❯ hi")
        #expect(!g.colours)
        #expect(g.bright(1) == "❯ hi")
    }

    @Test func normDropsAllWhitespace() { #expect(ScreenGrid.norm(" a b\n c \u{00A0}") == "abc") }

    @Test func wordBoundaryIsDartsAsciiOne() {
        let b = ScreenGrid.regex(#"a\b"#)
        #expect("aé".contains(b))
        #expect("a'b".contains(b))
        #expect(!"ab".contains(b))
    }

    @Test func nbspReadsAsSpace() { #expect(ScreenGrid(text: "❯\u{00A0}hi").text(0) == "❯ hi") }

    @Test func everyVectorGridLoads() throws {
        let v = try ScreenVectors.load()
        #expect(v.grids.count >= 171)   // 84 captures, 84 ~text twins, 2 .txt, the uk grid
        for entry in v.grids {
            let g = try ScreenVectors.grid(entry)
            #expect(g.colours == entry.colours, "\(entry.name)")
            for (key, row) in entry.rows ?? [:] {
                let k = try #require(Int(key))
                #expect(g.text(k) == row.replacing(/\s+$/, with: ""), "\(entry.name) row \(k)")
            }
            // a cursor walk rewrites its earlier pairs, so only the last one must show
            if let to = entry.retext?.last?[1] {
                #expect(g.rows.indices.contains { g.text($0).contains(to) }, "\(entry.name) \(to)")
            }
        }
    }
}
