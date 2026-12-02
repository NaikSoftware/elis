@testable import ElisCore
import Testing

typealias VectorState = Vectors.State

extension Vectors.State {
    init(_ s: PromptState) {
        switch s {
        case .none: self.init(kind: "none")
        case .unmatched: self.init(kind: "unmatched")
        case let .matched(m): self.init(kind: "matched", call: m.call.id, prompt: m.kind.rawValue, question: m.question)
        }
    }
}

extension Vectors.Grid {
    func pendingSet(in v: Vectors) -> [ControlTranscriptPending] {
        let bare = name.replacing(/~text$/, with: "").replacing(/-\d+$/, with: "")
        return v.pending[bare] ?? v.pending[name] ?? []
    }
}

struct PromptMatchTests {
    @Test func anchorsAndStateMatchThePhone() throws {
        let v = try ScreenVectors.load()
        let refs = v.pending.keys.sorted().flatMap { s in v.pending[s]!.indices.map { "\(s)#\($0)" } }
        for entry in v.grids {
            let g = try ScreenVectors.grid(entry)
            if let d = PromptDialog.read(g) {
                #expect(Set(try refs.filter { PromptMatch.anchored(d, try ScreenVectors.pending($0, in: v)) }) == Set(entry.anchors), "\(entry.name)")
            }
            #expect(VectorState(PromptState.read(g, pending: entry.pendingSet(in: v))) == entry.state, "\(entry.name)")
        }
        for m in v.matches {
            let g = try ScreenVectors.grid(try #require(v.grids.first { $0.name == m.grid }))
            let calls = try m.calls.map { try ScreenVectors.pending($0, in: v) }
            #expect(PromptMatch.match(PromptDialog.read(g), pending: calls)?.call.id == m.match, "\(m.grid) \(m.calls)")
        }
    }

    @Test func textGridsNeverMatch() throws {
        let v = try ScreenVectors.load()
        for entry in v.grids where !entry.colours {
            if case .matched = PromptState.read(try ScreenVectors.grid(entry), pending: entry.pendingSet(in: v)) {
                Issue.record("\(entry.name) matched without SGR")
            }
        }
    }

    @Test func dialogWithoutPendingIsUnmatched() throws {
        let g = try ScreenVectors.capture("card-bash-45")
        guard case .unmatched = PromptState.read(g, pending: []) else { Issue.record("expected unmatched"); return }
    }

    @Test func dartJSONMatchesJsonEncode() {
        #expect(dartJSON(.object(["b": .number(1), "a": .string("x\"y")])) == #"{"a":"x\"y","b":1}"#)
        #expect(dartJSON(.array([.number(1.5), .bool(true), .null, .string("Київ")])) == #"[1.5,true,null,"Київ"]"#)
        #expect(dartJSON(.number(1_700_000_000_000_000)) == "1700000000000000")
        #expect(dartJSON(.number(1e20)) == "100000000000000000000.0")
        #expect(dartJSON(.number(1e21)) == "1e+21")
        #expect(dartJSON(.number(1e-7)) == "1e-7")
        #expect(dartJSON(.number(-1.25e-7)) == "-1.25e-7")
        #expect(dartJSON(.number(0.000001)) == "0.000001")
        #expect(dartJSON(.number(123.456)) == "123.456")
        #expect(dartJSON(.string("\u{1}")) == #""\u0001""#)
        #expect(dartJSON(.object(["b": .object(["d": .number(1), "c": .array([.number(2)])]), "a": .string("\u{8}\u{C}")]))
            == #"{"a":"\b\f","b":{"c":[2],"d":1}}"#)
    }
}
