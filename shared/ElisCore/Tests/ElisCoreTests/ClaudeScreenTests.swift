@testable import ElisCore
import Testing

struct ClaudeScreenTests {
    @Test func screenMatchesThePhone() throws {
        let v = try ScreenVectors.load()
        for entry in v.grids {
            let s = ClaudeScreen.read(try ScreenVectors.grid(entry))
            #expect(VectorScreen(s) == VectorScreen(entry.screen), "\(entry.name)")
        }
    }

    @Test func limitBanner() throws {
        #expect(ClaudeScreen.read(try ScreenVectors.capture("limit-45")).limit?.contains("Usage limit reached") == true)
    }
}

/// `ClaudeScreen` in the vectors' shape.
struct VectorScreen: Equatable {
    var screen: Vectors.Screen

    init(_ screen: Vectors.Screen) { self.screen = screen }

    init(_ s: ClaudeScreen) {
        screen = Vectors.Screen(
            bottomStack: s.bottomStack, dialog: s.dialog, idle: s.idle, agy: s.agy, busy: s.busy,
            input: s.input, inputRows: s.inputRows.map { [$0.start, $0.end] }, draft: s.draft,
            pastePlaceholder: s.pastePlaceholder, working: s.working, waiting: s.waiting, limit: s.limit,
            queued: s.queued, statusRows: s.statusRows, streaming: s.streaming.map { [$0.start, $0.end] },
            interrupted: s.interrupted, mode: s.mode?.rawValue, modeText: s.modeText, shells: s.shells,
            workflows: s.workflows.map {
                Vectors.Workflow(name: $0.name, progress: $0.progress, count: $0.count, elapsed: $0.elapsed,
                                 detail: $0.detail, running: $0.running)
            })
    }
}
