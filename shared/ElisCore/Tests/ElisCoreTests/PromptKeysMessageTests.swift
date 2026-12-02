@testable import ElisCore
import Testing

struct PromptKeysMessageTests {
    private func grid(_ name: String) throws -> ScreenGrid { try ScreenVectors.capture(name) }

    @Test func aMessageIsAPasteThenEnter() {
        #expect(PromptKeys.message("hello there").map(\.write) == [.paste("hello there"), .key(.enter)])
    }

    @Test func thePasteWaitsForAnEmptyInputBoxWithNoDialog() throws {
        let paste = PromptKeys.message("hello there")[0]
        #expect(paste.ready(try grid("idle-placeholder-45")))
        #expect(paste.ready(try grid("working-45")))
        #expect(!paste.ready(try grid("idle-draft-45")))
        #expect(!paste.ready(try grid("paste-placeholder-45")))
        #expect(!paste.ready(try grid("card-bash-45")))
    }

    @Test func enterWaitsForThePastedText() throws {
        let steps = PromptKeys.message("hello there")
        #expect(steps[0].done(try grid("idle-draft-45")))
        #expect(steps[1].ready(try grid("idle-draft-45")))
        #expect(!steps[1].ready(try grid("idle-placeholder-45")))
        #expect(!steps[1].ready(try grid("card-bash-45")))
        #expect(PromptKeys.message("alpha line one\nbeta line two\ngamma line three")[1].ready(try grid("paste-inline-45")))
        #expect(PromptKeys.message("any long paste")[1].ready(try grid("paste-placeholder-45")))
        #expect(!PromptKeys.message("something else")[1].ready(try grid("idle-draft-45")))
    }

    @Test func aTextGridSkipsOnlyTheEmptyCheck() throws {
        let v = try ScreenVectors.load()
        func text(_ name: String) throws -> ScreenGrid { try ScreenVectors.grid(try #require(v.grids.first { $0.name == name })) }
        let steps = PromptKeys.message("hello there")
        #expect(steps[0].ready(try text("idle-placeholder-45~text")))
        #expect(!steps[0].ready(try text("paste-placeholder-45~text")))
        #expect(!steps[0].ready(try text("card-bash-45~text")))
        #expect(steps[1].ready(try text("idle-draft-45~text")))
        #expect(steps[1].done(try text("idle-placeholder-45~text")))
        #expect(!steps[1].done(try text("idle-draft-45~text")))
    }

    @Test func aBusyClaudeTakesAMessageForItsQueue() throws {
        let steps = PromptKeys.message("hello there")
        for name in ["working-45", "queued-45", "interrupted-queued-45"] {
            let g = try grid(name)
            #expect(ClaudeScreen.read(g).bottomStack && PromptDialog.read(g) == nil, "\(name)")
            #expect(steps[0].ready(g), "\(name)")
        }
        #expect(steps[1].done(try grid("queued-45")))
    }

    @Test func enterIsDoneWhenTheInputBoxEmpties() throws {
        let enter = PromptKeys.message("hello there")[1]
        #expect(enter.done(try grid("idle-placeholder-45")))
        #expect(!enter.done(try grid("idle-draft-45")))
        #expect(!enter.done(try grid("paste-placeholder-45")))
    }
}
