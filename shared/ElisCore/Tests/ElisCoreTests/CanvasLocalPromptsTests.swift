import Foundation
import Testing
@testable import ElisCore

struct CanvasLocalPromptsTests {
    private static let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func prompt(_ text: String, at: Int, kind: String = "user") -> ControlTranscriptItem {
        var item = ControlTranscriptItem(kind: kind, uuid: "u\(at)", at: at)
        item.text = text
        return item
    }

    private func local(_ text: String, id: String = "a", state: CanvasLocalPrompt.State = .sending, after seconds: Double = 0) -> CanvasLocalPrompt {
        CanvasLocalPrompt(id: id, text: text, sentAt: Self.base.addingTimeInterval(seconds), state: state)
    }

    @Test func aTranscriptPromptWithTheSameTextRemovesTheLocalOne() {
        let sent = [local("fix the  build\nnow")]
        #expect(CanvasLocalPrompt.reconcile(sent, items: [prompt("fix the build now", at: 10)], queued: nil, now: Self.base).isEmpty)
        #expect(CanvasLocalPrompt.reconcile(sent, items: [prompt("something else", at: 10)], queued: nil, now: Self.base) == sent)
    }

    @Test func onlyPromptsPagedAfterTheSendConfirmIt() {
        var prompts = CanvasLocalPrompts()
        prompts.update(held: "s1", items: [prompt("again", at: 10)], queued: nil, now: Self.base)
        _ = prompts.append("again", now: Self.base)
        prompts.update(held: "s1", items: [prompt("again", at: 10)], queued: nil, now: Self.base)
        #expect(prompts.prompts.count == 1)
        prompts.update(held: "s1", items: [prompt("again", at: 10), prompt("again", at: 20)], queued: nil, now: Self.base)
        #expect(prompts.prompts.isEmpty)
    }

    @Test func twoEqualTextsNeedTwoTranscriptItems() {
        let sent = [local("yes", id: "a"), local("yes", id: "b")]
        let left = CanvasLocalPrompt.reconcile(sent, items: [prompt("yes", at: 10)], queued: nil, now: Self.base)
        #expect(left.map(\.id) == ["b"])

        var prompts = CanvasLocalPrompts()
        prompts.update(held: "s1", items: [], queued: nil, now: Self.base)
        _ = prompts.append("yes", now: Self.base)
        _ = prompts.append("yes", now: Self.base)
        prompts.update(held: "s1", items: [prompt("yes", at: 10)], queued: nil, now: Self.base)
        #expect(prompts.prompts.count == 1)
        prompts.update(held: "s1", items: [prompt("yes", at: 10)], queued: nil, now: Self.base)
        #expect(prompts.prompts.count == 1)
        prompts.update(held: "s1", items: [prompt("yes", at: 10), prompt("yes", at: 20)], queued: nil, now: Self.base)
        #expect(prompts.prompts.isEmpty)
    }

    @Test func aNewTranscriptCountsEveryItemAsNew() {
        var prompts = CanvasLocalPrompts()
        prompts.update(held: "s1", items: [prompt("old", at: 50)], queued: nil, now: Self.base)
        _ = prompts.append("first", now: Self.base)
        prompts.update(held: "s2", items: [prompt("first", at: 5)], queued: nil, now: Self.base)
        #expect(prompts.prompts.isEmpty)
    }

    @Test func aQueuedTextReadsQueued() {
        let left = CanvasLocalPrompt.reconcile([local("run the tests", id: "a"), local("run the tests", id: "b")],
                                               items: [], queued: ["run  the tests"], now: Self.base)
        #expect(left.map(\.state) == [.queued, .sending])
    }

    @Test func aSendingPromptFailsAfterThirtySeconds() {
        let sent = [local("hello")]
        #expect(CanvasLocalPrompt.reconcile(sent, items: [], queued: nil, now: Self.base.addingTimeInterval(29)).map(\.state) == [.sending])
        #expect(CanvasLocalPrompt.reconcile(sent, items: [], queued: nil, now: Self.base.addingTimeInterval(30)).map(\.state) == [.failed])
    }

    @Test func queuedStaysUntilItsItemArrives() {
        let queued = [local("later", state: .queued)]
        let now = Self.base.addingTimeInterval(600)
        #expect(CanvasLocalPrompt.reconcile(queued, items: [], queued: ["later"], now: now).map(\.state) == [.queued])
        #expect(CanvasLocalPrompt.reconcile(queued, items: [prompt("later", at: 10)], queued: nil, now: now).isEmpty)
    }

    @Test func aPromptThatLeftTheQueueWaitsAgainForItsItem() {
        let now = Self.base.addingTimeInterval(600)
        let left = CanvasLocalPrompt.reconcile([local("later", state: .queued)], items: [], queued: nil, now: now)
        #expect(left.map(\.state) == [.sending])
        #expect(left.map(\.sentAt) == [now])
    }

    @Test func aFailedPromptStillLeavesWhenItsItemArrives() {
        #expect(CanvasLocalPrompt.reconcile([local("late", state: .failed)], items: [prompt("late", at: 10)], queued: nil, now: Self.base).isEmpty)
    }

    @Test func slashCommandsAndClippedTextsMatch() {
        var command = ControlTranscriptItem(kind: "command", uuid: "c", at: 10)
        (command.name, command.args) = ("review", "the diff")
        #expect(CanvasLocalPrompt.reconcile([local("/review the diff")], items: [command], queued: nil, now: Self.base).isEmpty)
        var shell = ControlTranscriptItem(kind: "bash", uuid: "b", at: 12)
        shell.text = "git status"
        #expect(CanvasLocalPrompt.reconcile([local("!git status")], items: [shell], queued: nil, now: Self.base).isEmpty)
        var clipped = prompt("a very long", at: 11)
        clipped.clipped = true
        #expect(CanvasLocalPrompt.reconcile([local("a very long prompt")], items: [clipped], queued: nil, now: Self.base).isEmpty)
    }

    @Test func aNewSendDropsFailedPrompts() {
        var prompts = CanvasLocalPrompts()
        _ = prompts.append("one", now: Self.base)
        prompts.update(held: "s1", items: [], queued: nil, now: Self.base.addingTimeInterval(31))
        #expect(prompts.prompts.map(\.state) == [.failed])
        _ = prompts.append("two", now: Self.base.addingTimeInterval(40))
        #expect(prompts.prompts.map(\.text) == ["two"])
        #expect(prompts.expiry == Self.base.addingTimeInterval(70))
    }

    @Test func aDismissedBlockRemovesItsPrompt() {
        var prompts = CanvasLocalPrompts()
        let id = prompts.append("one", now: Self.base)
        _ = prompts.append("two", now: Self.base)
        prompts.dismiss(block: "local-" + id)
        #expect(prompts.prompts.map(\.text) == ["two"])
    }

    @Test func anEmptyClippedItemConfirmsNothing() {
        var clipped = prompt("", at: 11)
        clipped.clipped = true
        #expect(CanvasLocalPrompt.reconcile([local("anything")], items: [clipped], queued: nil, now: Self.base).count == 1)
    }

    @Test func localPromptsFollowTheLeadTailWithoutATurn() {
        var model = CanvasModel()
        model.blocks = [CanvasBlock(id: "p", kind: .prompt, turn: 1, lane: .lead, at: 40),
                        CanvasBlock(id: "x", kind: .reply, turn: 0, lane: .agent("ag"), at: 90)]
        model.turns = [CanvasTurn(id: 1, start: nil, prompt: "p", blocks: 0..<1)]
        var prompts = CanvasLocalPrompts()
        let id = prompts.append("next", now: Self.base)
        prompts.append(to: &model)
        let block = model.blocks.last
        #expect(block?.id == "local-" + id)
        #expect(block?.local == .sending)
        #expect(block?.lane == .lead)
        #expect(block?.at == 40)
        #expect(block?.text == "next")
        #expect(model.turns.count == 1)
        #expect(model.turns[0].blocks == 0..<1)
    }
}
