@testable import ElisCore
import Testing

struct PromptLedgerTests {
    private let v: Vectors
    private let call: ControlTranscriptPending
    private let dialog: ScreenGrid // anchors `call`
    private let other: ScreenGrid // a dialog `call` does not anchor
    private let idle: ScreenGrid

    init() throws {
        v = try ScreenVectors.load()
        call = try ScreenVectors.pending("card-bash#0", in: v)
        dialog = try ScreenVectors.capture("card-bash-45")
        other = try ScreenVectors.capture("card-plan-45")
        idle = try ScreenVectors.capture("idle-placeholder-45")
    }

    private func shown() -> PromptLedger {
        var l = PromptLedger()
        l.shown(call.id)
        return l
    }

    @Test func aShownCallIsSpentOnceTheInputBoxComesBack() {
        var l = shown()
        l.read(dialog, pending: [call], blocked: false)
        #expect(!l.spent(call.id))
        l.read(idle, pending: [call], blocked: false)
        #expect(l.spent(call.id))
    }

    @Test func anAnsweredCallNeverAnchorsAgain() {
        var l = shown()
        l.answered(call.id)
        l.feed(pending: [call], switched: false, blocked: false)
        #expect(l.spent(call.id))
    }

    @Test func aDialogGoneForTwoGridsMarksTheCallClosed() {
        var l = shown()
        l.read(other, pending: [call], blocked: false)
        #expect(l.mark(call.id, blocked: false) == nil)
        l.read(other, pending: [call], blocked: false)
        #expect(l.mark(call.id, blocked: false) == PromptLedger.closedText)
        #expect(PromptLedger.closedText == "Closed on the computer")
        l.read(dialog, pending: [call], blocked: false)
        #expect(l.mark(call.id, blocked: false) == nil)
    }

    @Test func anAnsweredCallIsNeverMarked() {
        var l = shown()
        l.answered(call.id)
        l.read(other, pending: [call], blocked: false)
        l.read(other, pending: [call], blocked: false)
        #expect(l.mark(call.id, blocked: false) == nil)
    }

    @Test func aStoppedCallIsSuppressedUntilTheInputBoxReturns() {
        var l = shown()
        l.stopped(call.id)
        l.read(dialog, pending: [call], blocked: false)
        #expect(l.suppressed(call.id))
        l.read(idle, pending: [call], blocked: false)
        #expect(!l.suppressed(call.id))
    }

    @Test func aTranscriptSwitchClearsEverything() {
        var l = shown()
        l.answered(call.id)
        l.stopped(call.id)
        l.feed(pending: [call], switched: true, blocked: false)
        #expect(!l.spent(call.id) && !l.suppressed(call.id))
        l.read(other, pending: [call], blocked: false)
        l.read(other, pending: [call], blocked: false)
        #expect(l.mark(call.id, blocked: false) == nil) // no longer shown
    }

    @Test func aCallNoLongerPendingIsForgotten() {
        var l = shown()
        l.answered(call.id)
        l.stopped(call.id)
        l.feed(pending: [], switched: false, blocked: false)
        #expect(!l.spent(call.id) && !l.suppressed(call.id))
    }

    @Test func aBlankGridChangesNothing() {
        var l = shown()
        l.read(other, pending: [call], blocked: false)
        let before = l
        l.read(ScreenGrid(text: ""), pending: [call], blocked: false)
        l.read(ScreenGrid(text: ""), pending: [call], blocked: false)
        #expect(l == before)
        #expect(l.mark(call.id, blocked: false) == nil)
    }

    @Test func blockedClearsTheMarks() {
        var l = shown()
        l.read(other, pending: [call], blocked: false)
        l.read(other, pending: [call], blocked: false)
        #expect(l.mark(call.id, blocked: true) == nil)
        l.read(other, pending: [call], blocked: true)
        #expect(l.mark(call.id, blocked: false) == nil)
        l.read(other, pending: [call], blocked: false)
        l.read(other, pending: [call], blocked: false)
        l.feed(pending: [call], switched: false, blocked: true)
        #expect(l.mark(call.id, blocked: false) == nil)
    }
}
