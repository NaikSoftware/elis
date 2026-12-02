import Foundation
import Testing
@testable import ElisCore

@MainActor
struct CanvasFeedTests {
    private static let tooOld = "the Elis on mini is too old for session.transcript"

    private func item(_ uuid: String, at: Int, output: String? = nil) -> ControlTranscriptItem {
        var item = ControlTranscriptItem(kind: "tool", uuid: uuid, at: at)
        item.output = output
        return item
    }

    private func page(_ items: [ControlTranscriptItem], transcript: String = "s1", start: Int = 0, next: Int = 1200,
                      reset: Bool? = nil, pending: [ControlTranscriptPending]? = nil) -> ControlResponse {
        var result = ControlResult()
        result.transcript = transcript
        result.start = start
        result.next = next
        result.reset = reset
        result.items = items
        result.pending = pending
        result.meta = ControlTranscriptMeta()
        return ControlResponse(ok: true, result: result)
    }

    private func failure(_ error: String) -> ControlResponse { ControlResponse(ok: false, error: error) }

    /// Answers queued responses in order; the request after the last one stops the feed.
    @MainActor private final class Script {
        var responses: [ControlResponse]
        var requests: [ControlRequest] = []
        weak var feed: CanvasFeed?

        init(_ responses: [ControlResponse]) { self.responses = responses }

        func perform(_ request: ControlRequest) -> ControlResponse {
            requests.append(request)
            guard !responses.isEmpty else {
                feed?.stop()
                return ControlResponse(ok: false, error: "stopped")
            }
            return responses.removeFirst()
        }
    }

    private final class Sleeps: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [Duration] = []
        var all: [Duration] { lock.withLock { recorded } }
        func record(_ duration: Duration) { lock.withLock { recorded.append(duration) } }
    }

    private func run(_ script: Script, sleeps: Sleeps = Sleeps()) async -> CanvasFeed {
        let feed = CanvasFeed(session: UUID(), paneID: nil, remote: false, perform: { script.perform($0) },
                              sleep: { sleeps.record($0) })
        script.feed = feed
        feed.start()
        await feed.loop?.value
        return feed
    }

    @Test func aPageWithoutCommandsKeepsTheLastListed() {
        var state = CanvasFeedState()
        var listed = page([])
        listed.result?.commands = [ControlTranscriptCommand(name: "review", description: "Review", source: "builtin")]
        state.apply(listed)
        state.apply(page([item("a", at: 10)]))
        #expect(state.commands?.map(\.name) == ["review"])
    }

    @Test func aReSentToolItemReplacesItsEarlierCopy() {
        var state = CanvasFeedState()
        state.apply(page([item("t1", at: 10, output: nil)]))
        state.apply(page([item("t1", at: 10, output: "done")]))
        #expect(state.items.count == 1)
        #expect(state.items.first?.output == "done")
    }

    @Test func aResetPageReplacesEveryItem() {
        var state = CanvasFeedState()
        state.apply(page([item("a", at: 10), item("b", at: 20)]))
        state.apply(page([item("c", at: 5)], transcript: "s2", next: 300, reset: true))
        #expect(state.items.map(\.uuid) == ["c"])
        #expect(state.held == "s2")
        #expect(state.next == 300)
        state.apply(page([item("a", at: 10)], transcript: "s2", next: 400))
        #expect(state.items.map(\.uuid) == ["c", "a"])
    }

    @Test func itemsStaySortedByOffsetAcrossBackwardPages() {
        var state = CanvasFeedState()
        state.apply(page([item("e", at: 500), item("f", at: 600)], start: 400, next: 700))
        state.apply(page([item("c", at: 300), item("d", at: 350)], start: 200, next: 400), earlier: true)
        state.apply(page([item("a", at: 0), item("b", at: 100)], start: 0, next: 200), earlier: true)
        state.apply(page([item("g", at: 700), item("d", at: 350, output: "x")], start: 400, next: 800))
        #expect(state.items.map(\.uuid) == ["a", "b", "c", "d", "e", "f", "g"])
        #expect(state.items.map(\.at) == state.items.map(\.at).sorted())
        #expect(state.start == 0)
        #expect(state.next == 800)
    }

    @Test func anUnchangedPageDoesNotBumpTheRevision() {
        var state = CanvasFeedState()
        state.apply(page([item("a", at: 10)]))
        let revision = state.revision
        state.apply(page([item("a", at: 10)]))
        state.apply(page([]))
        #expect(state.revision == revision)
        state.apply(page([], pending: [ControlTranscriptPending(id: "p", uuid: "a", source: "main", name: "Bash")]))
        #expect(state.revision == revision + 1)
    }

    @Test func aTooOldHostSetsTheNoticeAndKeepsPolling() async {
        let script = Script([failure(Self.tooOld), failure(Self.tooOld), failure(Self.tooOld)])
        let feed = await run(script)
        #expect(feed.state.notice == Self.tooOld)
        #expect(script.requests.count == 4)
    }

    @Test func aTooOldHostFallsBackToAPlainPage() async {
        let script = Script([page([item("a", at: 10)], start: 0), failure(Self.tooOld),
                             page([item("b", at: 20)], start: 0, next: 30), page([], start: 0, next: 30)])
        let feed = await run(script)
        #expect(script.requests[0].args?.detailed == true)
        #expect(script.requests[1].args?.after == "1200")
        #expect(script.requests[2].args?.detailed == nil)
        #expect(script.requests[2].args?.after == nil)
        #expect(script.requests[2].args?.transcript == nil)
        #expect(script.requests[3].args?.after == "30")
        #expect(feed.state.items.map(\.uuid) == ["b"])
        #expect(feed.state.notice == Self.tooOld)
        let count = script.requests.count
        await feed.loadAgent("abc")
        #expect(script.requests.count == count)
        #expect(feed.agentItems.isEmpty)
    }

    @Test func aPageWithTheSameUuidTwiceKeepsTheLastCopy() {
        var state = CanvasFeedState()
        state.apply(page([item("a", at: 10)]))
        state.apply(page([item("t", at: 20, output: "first"), item("t", at: 30, output: "last")]))
        state.apply(page([item("t", at: 30, output: "later")]))
        #expect(state.items.map(\.uuid) == ["a", "t"])
        #expect(state.items.last?.output == "later")
    }

    @Test func aNewLeadTranscriptDropsTheAgentLanes() async {
        let script = Script([page([item("a", at: 0)], transcript: "s1", start: 0, next: 10)])
        let feed = await run(script)
        script.responses = [page([item("y", at: 0)], transcript: "s1", start: 0, next: 10)]
        await feed.loadAgent("abc")
        #expect(feed.agentItems["abc"]?.map(\.uuid) == ["y"])
        script.responses = [page([item("a", at: 0)], transcript: "s1", start: 0, next: 10),
                            page([item("b", at: 0)], transcript: "s2", start: 0, next: 20, reset: true)]
        feed.start()
        await feed.loop?.value
        #expect(feed.agentItems.isEmpty)
        #expect(feed.state.items.map(\.uuid) == ["b"])
        script.responses = [page([item("x", at: 5)], transcript: "s2", start: 0, next: 10)]
        await feed.loadAgent("abc")
        #expect(script.requests.last?.args?.after == nil)
        #expect(feed.agentItems["abc"]?.map(\.uuid) == ["x"])
    }

    @Test func everyLeadPollReadsTheFollowedLanes() async {
        let script = Script([page([item("a", at: 0)], next: 10)])
        let feed = await run(script)
        script.responses = [page([item("b", at: 10)], next: 20), page([item("x", at: 0)], next: 10),
                            page([item("c", at: 20)], next: 30), page([item("y", at: 10)], next: 20)]
        feed.lanes = ["abc"]
        feed.start()
        await feed.loop?.value
        #expect(script.requests.dropFirst(2).map { $0.args?.agent } == [nil, "abc", nil, "abc", nil])
        #expect(script.requests[5].args?.after == "10")
        #expect(feed.agentItems["abc"]?.map(\.uuid) == ["x", "y"])
    }

    @Test func aNewLeadTranscriptStopsFollowingTheLanes() async {
        let script = Script([page([item("a", at: 0)], transcript: "s2", next: 10, reset: true)])
        let feed = CanvasFeed(session: UUID(), paneID: nil, remote: false, perform: { script.perform($0) }, sleep: { _ in })
        script.feed = feed
        feed.lanes = ["abc"]
        feed.start()
        await feed.loop?.value
        #expect(feed.lanes.isEmpty)
        #expect(script.requests.allSatisfy { $0.args?.agent == nil })
    }

    @Test func loadAgentDropsAPageThatArrivesAfterStop() async {
        let script = Script([page([item("x", at: 0)], start: 0, next: 10)])
        let feed = CanvasFeed(session: UUID(), paneID: nil, remote: false, perform: { request in
            script.feed?.stop()
            return script.perform(request)
        }, sleep: { _ in })
        script.feed = feed
        await feed.loadAgent("abc")
        #expect(script.requests.count == 1)
        #expect(feed.agentItems.isEmpty)
    }

    @Test func aReadErrorKeepsTheItems() {
        var state = CanvasFeedState()
        state.apply(page([item("a", at: 10)]))
        state.apply(failure("mini gave no answer"))
        #expect(state.items.map(\.uuid) == ["a"])
        #expect(state.notice == "mini gave no answer")
        #expect(state.next == 1200)
        state.apply(page([]))
        #expect(state.notice == nil)
    }

    @Test func aTranscriptNotYetWrittenIsNoNotice() {
        var state = CanvasFeedState()
        state.apply(failure("transcript not found"))
        #expect(state.notice == nil)
        #expect(state.items.isEmpty)
    }

    @Test func theFollowingRequestCarriesAfterHeldAndDetailed() {
        var state = CanvasFeedState()
        #expect(state.request(session: "s", paneID: "p", earlier: false).args?.after == nil)
        state.apply(page([item("a", at: 10)], start: 900, next: 1200))
        let request = state.request(session: "s", paneID: "p", earlier: false)
        #expect(request.cmd == .sessionTranscript)
        #expect(request.target == "s")
        #expect(request.args?.paneID == "p")
        #expect(request.args?.after == "1200")
        #expect(request.args?.before == nil)
        #expect(request.args?.transcript == "s1")
        #expect(request.args?.detailed == true)
        #expect(state.request(session: "s", paneID: nil, earlier: true).args?.before == "900")
    }

    @Test func theIntervalBacksOffAfterTenUnchangedPolls() {
        #expect(CanvasFeed.interval(remote: false, unchangedPolls: 0) == .milliseconds(700))
        #expect(CanvasFeed.interval(remote: false, unchangedPolls: 9) == .milliseconds(700))
        #expect(CanvasFeed.interval(remote: false, unchangedPolls: 10) == .milliseconds(1400))
        #expect(CanvasFeed.interval(remote: false, unchangedPolls: 30) == .milliseconds(2800))
        #expect(CanvasFeed.interval(remote: true, unchangedPolls: 0) == .seconds(2))
        #expect(CanvasFeed.interval(remote: true, unchangedPolls: 100) == .seconds(8))
    }

    @Test func theLoopPagesBackThenFollows() async {
        let script = Script([page([item("c", at: 300)], start: 200, next: 400),
                             page([item("b", at: 100)], start: 50, next: 200),
                             page([item("a", at: 0)], start: 0, next: 50),
                             page([item("d", at: 400)], start: 200, next: 500)])
        let sleeps = Sleeps()
        let feed = await run(script, sleeps: sleeps)
        #expect(sleeps.all == [.zero, .zero, .milliseconds(700), .milliseconds(700)])
        #expect(script.requests[0].args?.after == nil && script.requests[0].args?.before == nil)
        #expect(script.requests[1].args?.before == "200")
        #expect(script.requests[2].args?.before == "50")
        #expect(script.requests[3].args?.after == "400")
        #expect(feed.state.items.map(\.uuid) == ["a", "b", "c", "d"])
    }

    @Test func anEmptyEarlierPageEndsTheBackfill() async {
        let script = Script([page([item("b", at: 600)], start: 500, next: 700), page([], start: 500, next: 700)])
        let sleeps = Sleeps()
        _ = await run(script, sleeps: sleeps)
        #expect(sleeps.all == [.zero, .milliseconds(700)])
        #expect(script.requests[1].args?.before == "500")
        #expect(script.requests[2].args?.after == "700")
        #expect(script.requests[2].args?.before == nil)
    }

    @Test func aFollowPageShortOfTheSizeReadsAgainAtOnce() async {
        var short = page([item("b", at: 700)], start: 0, next: 900)
        short.result?.size = 2000
        var caughtUp = page([item("c", at: 900)], start: 0, next: 2000)
        caughtUp.result?.size = 2000
        let script = Script([page([item("a", at: 0)], start: 0, next: 700), short, caughtUp])
        let sleeps = Sleeps()
        _ = await run(script, sleeps: sleeps)
        #expect(sleeps.all == [.milliseconds(700), .zero, .milliseconds(700)])
        #expect(script.requests[2].args?.after == "900")
    }

    @Test func stopEndsTheLoop() async {
        let script = Script([page([], start: 0), page([], start: 0)])
        let feed = await run(script)
        #expect(script.requests.count == 3)
        #expect(feed.loop == nil)
        await Task.yield()
        #expect(script.requests.count == 3)
    }

    @Test func loadAgentPagesTheAgentsOwnFile() async {
        let script = Script([page([item("x2", at: 90)], transcript: "s1", start: 80, next: 100),
                             page([item("x1", at: 0)], transcript: "s1", start: 0, next: 80)])
        let feed = CanvasFeed(session: UUID(), paneID: nil, remote: false, perform: { script.perform($0) }, sleep: { _ in })
        await feed.loadAgent("abc")
        #expect(script.requests.map { $0.args?.agent } == ["abc", "abc"])
        #expect(script.requests[0].args?.detailed == true)
        #expect(script.requests[1].args?.before == "80")
        #expect(feed.agentItems["abc"]?.map(\.uuid) == ["x1", "x2"])
        #expect(feed.state.items.isEmpty)
    }
}
