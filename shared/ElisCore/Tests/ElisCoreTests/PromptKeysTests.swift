@testable import ElisCore
import Testing

struct PromptKeysTests {
    // swiftlint:disable:next force_try
    static let v = try! ScreenVectors.load()
    // swiftlint:disable:next force_try
    static let grids = try! Dictionary(uniqueKeysWithValues: v.grids.map { ($0.name, try ScreenVectors.grid($0)) })

    @Test(arguments: Self.v.answers.indices) func stepsMatchThePhone(_ n: Int) throws {
        let v = Self.v, grids = Self.grids, a = v.answers[n]
        let start = try #require(grids[a.grid])
        let call = try ScreenVectors.pending(a.call, in: v)
        let m = try #require(PromptMatch.match(PromptDialog.read(start), pending: [call]), "\(a.grid)")
        let label = "\(a.grid) \(a.answer)"
        guard let steps = try? PromptKeys.steps(m, answer: a.answer.value) else { #expect(a.error, "\(label)"); return }
        #expect(!a.error, "\(label)")
        #expect(steps.map(\.write) == a.writes.map(\.value), "\(label)")
        let probes = v.probes(for: a.grid).map { grids[$0]! }
        for (i, step) in steps.enumerated() {
            #expect(String(probes.map { step.ready($0) ? "1" : "0" }) == a.ready[i], "\(label) ready \(i)")
            #expect(String(probes.map { step.done($0) ? "1" : "0" }) == a.done[i], "\(label) done \(i)")
        }
    }

    @Test func errorsNameTheFault() throws {
        #expect(try reason("card-ask-single-45", .ask([])) == "0 answers for 1 questions")
        #expect(try reason("card-ask-single-45", .ask([.init(labels: ["Oil"], other: "x")]))
            == "single choice takes one label or only other")
        #expect(try reason("card-ask-multi-100", .ask([.init(labels: ["Nope"])])) == "no option Nope")
        #expect(try reason("card-ask-single-45", .option("Yes")) == "option does not answer AskUserQuestion")
    }

    private func reason(_ grid: String, _ answer: PromptAnswer) throws -> String? {
        let set = String(grid[..<grid.lastIndex(of: "-")!])
        let state = PromptState.read(try #require(Self.grids[grid]), pending: Self.v.pending[set] ?? [])
        guard case let .matched(m) = state else { return nil }
        do {
            _ = try PromptKeys.steps(m, answer: answer)
            return nil
        } catch {
            return error.reason
        }
    }

    @Test func secondTapRows() {
        #expect(!PromptKeys.needsSecondTap(.permission, label: "Yes"))
        #expect(PromptKeys.needsSecondTap(.permission, label: "Yes, and don't ask again for ls commands"))
        #expect(!PromptKeys.needsSecondTap(.plan, label: "Tell Claude what to change"))
        #expect(!PromptKeys.needsSecondTap(.ask, label: "anything"))
    }

    @Test func aCommandIsTypedThenEntered() {
        #expect(PromptKeys.command("/review the diff").map(\.write) == [.text("/review the diff"), .key(.enter)])
    }

    @Test func aTypedCommandWaitsForItsDraftAndEndsInAPanel() throws {
        let steps = PromptKeys.command("/mo")
        let idle = try #require(Self.grids["idle-placeholder-45"])
        let menu = try #require(Self.grids["slash-menu-45"])
        let panel = try #require(Self.grids["panel-model-45"])
        #expect(steps[0].ready(idle) && !steps[0].ready(menu) && !steps[0].ready(panel))
        #expect(steps[0].done(menu) && !steps[0].done(idle))
        #expect(steps[1].ready(menu) && !steps[1].done(menu))
        #expect(steps[1].done(panel) && steps[1].done(idle))
    }

    @Test func keySequences() {
        #expect(PromptKey.allCases.map(\.xterm) == ["\u{1B}", "\t", "\r", "\u{1B}[A", "\u{1B}[B", "\u{1B}[C"])
    }
}

extension Vectors {
    /// Task 1's probe rule: every grid whose name ends with the start grid's `-<width>` suffix, in `grids` order.
    func probes(for grid: String) -> [String] {
        let suffix = grid.split(separator: "-").last.map { "-\($0)" } ?? grid
        return grids.map(\.name).filter { $0.hasSuffix(suffix) }
    }
}

extension Vectors.AnswerSpec {
    var value: PromptAnswer {
        switch kind {
        case "ask": .ask((questions ?? []).map { PromptQuestionAnswer(labels: $0.labels, other: $0.other, notes: $0.notes) })
        case "discuss": .discuss
        case "cancel": .cancel
        case "option": .option(label ?? "")
        case "note": .note(yes: yes ?? false, text: text ?? "")
        case "planChange": .planChange(text ?? "")
        default: preconditionFailure("unknown answer kind \(kind)")
        }
    }
}

extension Vectors.Write {
    var value: PromptWrite {
        if let text { return .text(text) }
        if let paste { return .paste(paste) }
        guard let key, let k = PromptKey(rawValue: key) else { preconditionFailure("bad write \(self)") }
        return .key(k)
    }
}
