@testable import ElisCore
import Testing

/// The screen a run sees: a write matching the script's next entry switches to that entry's grid.
actor Scripted {
    private var current: ScreenGrid
    private var script: [(PromptWrite, ScreenGrid)]
    private let accept: Bool
    private(set) var writes: [PromptWrite] = []
    private(set) var stamps: [ContinuousClock.Instant] = []

    init(_ grid: ScreenGrid, script: [(PromptWrite, ScreenGrid)] = [], accept: Bool = true) {
        current = grid
        self.script = script
        self.accept = accept
    }

    nonisolated var grid: @Sendable () async -> ScreenGrid? { { await self.current } }
    nonisolated var write: @Sendable (PromptWrite) async -> Bool { { await self.record($0) } }

    private func record(_ w: PromptWrite) -> Bool {
        guard accept else { return false }
        writes.append(w)
        stamps.append(.now)
        if let next = script.first, next.0 == w {
            script.removeFirst()
            current = next.1
        }
        return true
    }
}

struct PromptGateTests {
    // swiftlint:disable:next force_try
    static let v = try! ScreenVectors.load()

    private static func grid(_ name: String) throws -> ScreenGrid {
        try ScreenVectors.grid(try #require(v.grids.first { $0.name == name }))
    }

    private static func northCape() throws -> [PromptStep] {
        let start = try grid("card-ask-single-45")
        let call = try ScreenVectors.pending("card-ask-single#0", in: v)
        let m = try #require(PromptMatch.match(PromptDialog.read(start), pending: [call]))
        return try PromptKeys.steps(m, answer: .ask([.init(labels: ["North Cape"])]))
    }

    private static func step(_ write: PromptWrite) -> PromptStep {
        PromptStep(write: write, why: nil, ready: { _ in true }, done: { _ in true })
    }

    private static let anyPaste: @Sendable (String) -> Bool = { _ in true }

    @Test func singleChoiceAnswers() async throws {
        let steps = try Self.northCape()
        let s = Scripted(try Self.grid("card-ask-single-45"), script: [(.text("1"), try Self.grid("idle-placeholder-45"))])
        let r = await PromptGate(timeout: .seconds(30)).run(steps, read: s.grid, write: s.write, pasteSafe: Self.anyPaste)
        #expect(r == PromptGateResult(outcome: .done, step: 1, total: 1, reason: ""))
        #expect(r.ok)
        #expect(await s.writes == [.text("1")])
    }

    @Test func screenNotAsExpectedStops() async throws {
        let s = Scripted(try Self.grid("idle-placeholder-45"))
        let r = await PromptGate(timeout: .seconds(30)).run(try Self.northCape(), read: s.grid, write: s.write,
                                                            pasteSafe: Self.anyPaste)
        #expect(r.outcome == .mismatch && r.reason == "Claude's screen is not as expected")
        #expect(r.step == 1 && r.total == 1 && !r.ok)
        #expect(await s.writes.isEmpty)
    }

    @Test func unchangedScreenTimesOut() async throws {
        let s = Scripted(try Self.grid("card-ask-single-45"))
        let r = await PromptGate(timeout: .milliseconds(200)).run(try Self.northCape(), read: s.grid, write: s.write,
                                                                  pasteSafe: Self.anyPaste)
        #expect(r.outcome == .timeout && r.reason == "Claude's screen did not change")
    }

    @Test func multilinePasteWithoutBracketedPasteStops() async throws {
        let s = Scripted(ScreenGrid(text: ""))
        let r = await PromptGate(timeout: .seconds(30)).run([Self.step(.paste("two\nlines"))], read: s.grid, write: s.write,
                                                            pasteSafe: { !$0.contains("\n") })
        #expect(r.outcome == .mismatch && r.reason == "Claude is not accepting pastes")
        #expect(await s.writes.isEmpty)
    }

    @Test func escapeGapDelaysTheNextWrite() async throws {
        let s = Scripted(ScreenGrid(text: ""))
        let r = await PromptGate(timeout: .seconds(30)).run([Self.step(.key(.escape)), Self.step(.text("1"))],
                                                            read: s.grid, write: s.write, pasteSafe: Self.anyPaste)
        #expect(r.ok)
        let stamps = await s.stamps
        try #require(stamps.count == 2)
        #expect(stamps[1] - stamps[0] >= PromptKeys.escapeGap)
    }

    @Test func runEndingInEscapeReturnsAfterTheGap() async throws {
        let s = Scripted(ScreenGrid(text: ""))
        let start = ContinuousClock.now
        _ = await PromptGate(timeout: .seconds(30)).run([Self.step(.key(.escape))], read: s.grid, write: s.write,
                                                        pasteSafe: Self.anyPaste)
        #expect(ContinuousClock.now - start >= PromptKeys.escapeGap)
    }

    @Test func refusedWriteStops() async throws {
        let s = Scripted(try Self.grid("card-ask-single-45"), accept: false)
        let r = await PromptGate(timeout: .seconds(30)).run(try Self.northCape(), read: s.grid, write: s.write,
                                                            pasteSafe: Self.anyPaste)
        #expect(r.outcome == .writeFailed && r.reason == "The key did not reach the computer")
    }

    @Test func cancelledRunWritesNothingMore() async throws {
        let s = Scripted(ScreenGrid(text: ""))
        let r = await PromptGate(timeout: .seconds(30)).run([Self.step(.text("1")), Self.step(.text("2"))], read: s.grid,
                                                            write: Self.cancelling(s), pasteSafe: Self.anyPaste)
        #expect(r.outcome == .cancelled && r.reason == "The answer was cancelled")
        #expect(await s.writes == [.text("1")])
    }

    @Test func cancelledRunStillWaitsOutTheEscapeGap() async throws {
        let s = Scripted(ScreenGrid(text: ""))
        let r = await PromptGate(timeout: .seconds(30)).run([Self.step(.key(.escape)), Self.step(.text("1"))], read: s.grid,
                                                            write: Self.cancelling(s), pasteSafe: Self.anyPaste)
        let returned = ContinuousClock.now
        #expect(r.outcome == .cancelled)
        let stamps = await s.stamps
        try #require(stamps.count == 1)
        #expect(returned - stamps[0] >= PromptKeys.escapeGap)
    }

    /// Writes, then cancels the run's task, as a caller cancelling mid-run would.
    private static func cancelling(_ s: Scripted) -> @Sendable (PromptWrite) async -> Bool {
        { w in
            let wrote = await s.write(w)
            withUnsafeCurrentTask { $0?.cancel() }
            return wrote
        }
    }
}
