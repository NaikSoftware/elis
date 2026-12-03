import Foundation
import Testing
@testable import ElisCore

struct CanvasChatTests {
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func item(_ kind: String, _ uuid: String, text: String? = nil, time: String? = "2026-11-20T09:00:00.000Z") -> ControlTranscriptItem {
        var item = ControlTranscriptItem(kind: kind, uuid: uuid, at: 0, time: time)
        item.text = text
        return item
    }

    private func tool(_ uuid: String, _ name: String, edit: (inout ControlTranscriptItem) -> Void = { _ in }) -> ControlTranscriptItem {
        var item = ControlTranscriptItem(kind: "tool", uuid: uuid, at: 0)
        item.name = name
        edit(&item)
        return item
    }

    private func thought(_ uuid: String) -> ControlTranscriptItem {
        var item = ControlTranscriptItem(kind: "thinking", uuid: uuid, at: 0)
        item.durationMs = 1000
        return item
    }

    private func rows(_ items: [ControlTranscriptItem], pending: Set<String> = []) -> [CanvasChatRow] {
        CanvasChat.rows(items, pending: pending, calendar: Self.utc)
    }

    @Test func daySeparatorBetweenDays() {
        let rows = rows([
            item("user", "u1", text: "a", time: "2026-11-19T12:00:00.000Z"),
            item("text", "a1", text: "b", time: "2026-11-19T12:01:00Z"),
            item("user", "u2", text: "c", time: "2026-11-20T12:00:00.000Z"),
        ])
        #expect(rows.map(\.id) == ["day-2026-11-19", "u1", "a1", "day-2026-11-20", "u2"])
        #expect(rows[3].day == Self.utc.date(from: DateComponents(year: 2026, month: 11, day: 20)))
        #expect(rows[3].item == nil)
    }

    @Test func aMemoGivesTheSameRowsAndKeepsOnlyTheLastPass() {
        var edited = tool("e1", "Edit") { $0.file = "/tmp/b.swift" }
        let items = [item("user", "u1", text: "see /tmp/a.swift", time: "2026-11-19T12:00:00.000Z"), edited]
        var memo = CanvasChatMemo()
        #expect(CanvasChat.rows(items, pending: [], calendar: Self.utc, memo: &memo) == rows(items))
        #expect(CanvasChat.rows(items, pending: [], calendar: Self.utc, memo: &memo) == rows(items))
        #expect(memo.count == 3)

        edited.file = "/tmp/c.swift"
        #expect(CanvasChat.rows([edited], pending: [], calendar: Self.utc, memo: &memo) == rows([edited]))
        #expect(rows([edited]).first?.paths == ["/tmp/c.swift"])
        #expect(memo.count == 1)
    }

    @Test func anItemWithoutTimeAddsNoDayRow() {
        #expect(rows([item("user", "u1", time: nil)]).map(\.id) == ["u1"])
    }

    @Test func consecutiveToolCallsFold() throws {
        let two = rows([tool("r1", "Read"), tool("e1", "Edit")])
        let row = try #require(two.count == 1 ? two.first : nil)
        #expect(row.id == "group-r1")
        #expect(row.item == nil)
        #expect(CanvasChat.runLabel(row.group) == "Read, Edit")
        #expect(rows([tool("r1", "Read"), tool("e1", "Edit"), tool("b1", "Bash")]).map(\.id) == ["group-r1"])
        #expect(rows([tool("r1", "Read"), item("text", "a1", time: nil), tool("e1", "Edit")]).map(\.id) == ["r1", "a1", "e1"])
    }

    @Test func thinkingBetweenCallsJoinsTheRun() {
        let rows = rows([thought("k0"), tool("r1", "Read"), thought("k1"), tool("e1", "Edit"), thought("k2")])
        #expect(rows.map(\.id) == ["k0", "group-r1", "k2"])
        #expect(rows[1].group.map(\.uuid) == ["r1", "k1", "e1"])
        #expect(self.rows([tool("r1", "Read"), thought("k1"), item("text", "a1", time: nil)]).map(\.id) == ["r1", "k1", "a1"])
    }

    @Test func onlyARunBeforeTheLastInterruptIsMarkedInterrupted() {
        let rows = rows([tool("r1", "Read"), tool("r2", "Read"), item("interrupted", "x1", time: nil), tool("r3", "Read"), tool("r4", "Read")])
        #expect(rows.map(\.id) == ["group-r1", "x1", "group-r3"])
        #expect(rows.map(\.interruptedAfter) == [true, false, false])
    }

    @Test func aDayChangeSplitsARun() {
        func call(_ uuid: String, _ time: String) -> ControlTranscriptItem { tool(uuid, "Read") { $0.time = time } }
        let rows = rows([
            call("r1", "2026-11-19T23:58:00Z"), call("r2", "2026-11-19T23:59:00Z"),
            call("r3", "2026-11-20T00:01:00Z"), thought("k1"), call("r4", "2026-11-20T00:02:00Z"),
        ])
        #expect(rows.map(\.id) == ["day-2026-11-19", "group-r1", "day-2026-11-20", "group-r3"])
        #expect(rows[3].group.map(\.uuid) == ["r3", "k1", "r4"])
    }

    @Test func runLabelNamesThreeToolsAndCountsTheRest() {
        let run = ["Read", "Grep", "mcp__docs__search", "Read", "Bash", "Edit", "Grep", "Write"].enumerated().map { tool("t\($0.offset)", $0.element) }
        #expect(CanvasChat.runLabel(run) == "Read, Grep, search and 5 other calls")
        #expect(CanvasChat.runLabel(Array(run.prefix(4))) == "Read, Grep, search and 1 other call")
    }

    @Test func agentAndPendingCallsBreakARun() {
        #expect(rows([tool("r1", "Read"), tool("r2", "Read"), tool("a1", "Agent"), tool("r3", "Read")]).map(\.id) == ["group-r1", "a1", "r3"])
        let pending = rows([tool("r1", "Read"), tool("r2", "Read") { $0.id = "toolu_2" }, tool("r3", "Read")], pending: ["toolu_2"])
        #expect(pending.map(\.id) == ["r1", "r2", "r3"])
    }

    @Test func workflowCallsKeepTheirOwnRowAndReadTheNameFromOutput() {
        let workflow = tool("w1", "Workflow") {
            $0.output = "Workflow launched in background. Task ID: wzdeci4nt\n"
                + "Summary: Render store scenes\n"
                + "Script file: /home/u/.claude/projects/p/s/workflows/scripts/play-store-assets-w1-wf_3c0dda95-b8d.js\n"
        }
        #expect(rows([tool("r1", "Read") { $0.arg = "a.dart" }, workflow, tool("e1", "Edit") { $0.arg = "b.dart" }]).map(\.id) == ["r1", "w1", "e1"])
        #expect(CanvasChat.workflowName(workflow) == "play-store-assets-w1")
        #expect(CanvasChat.workflowName(tool("w2", "Workflow") { $0.arg = "explicit-name"; $0.output = "Summary: ignored" }) == "explicit-name")
        #expect(CanvasChat.workflowName(tool("w3", "Workflow") { $0.output = "Summary: Render store scenes" }) == "Render store scenes")
    }

    @Test func subagentStates() {
        let open = tool("a1", "Agent") { $0.running = true; $0.mark = "running" }
        #expect(CanvasChat.subagentState(open, interruptedAfter: false, gone: false) == .running)
        #expect(CanvasChat.subagentState(open, interruptedAfter: true, gone: false) == .stopped)
        #expect(CanvasChat.subagentState(open, interruptedAfter: false, gone: true) == .stopped)
        for mark in ["done", "error"] {
            let ended = tool("a2", "Agent") { $0.running = true; $0.mark = mark }
            #expect(CanvasChat.subagentState(ended, interruptedAfter: true, gone: true) == .finished)
        }
        #expect(CanvasChat.subagentState(tool("a3", "Agent"), interruptedAfter: true, gone: false) == .finished)
        #expect(rows([open, item("interrupted", "i1", time: nil)]).first?.interruptedAfter == true)
        #expect(rows([open]).map(\.interruptedAfter) == [false])
    }

    @Test func compactSummaryFoldsUnderItsDivider() {
        let rows = rows([item("compact", "s1"), item("compactSummary", "s2", text: "summary")])
        #expect(rows.map(\.id) == ["day-2026-11-20", "s1"])
        #expect(rows[1].summary?.uuid == "s2")
    }

    @Test func runMarkAggregates() {
        let ok = tool("o1", "Read") { $0.mark = "ok" }
        let running = tool("r1", "Read") { $0.running = true }
        #expect(CanvasChat.runMark([ok, running], promptMark: { _ in nil }, stopped: false) == "◯ running")
        #expect(CanvasChat.runMark([ok, running], promptMark: { _ in nil }, stopped: true) == "stopped")
        let failed = tool("f1", "Bash") { $0.isError = true }
        let rejected = tool("x1", "Edit") { $0.rejected = true }
        #expect(CanvasChat.runMark([ok, failed, rejected], promptMark: { _ in nil }, stopped: false) == "✗ 2")
        #expect(CanvasChat.runMark([ok, thought("k1")], promptMark: { _ in nil }, stopped: false) == "✓")
        let asked = tool("q1", "AskUserQuestion") { $0.id = "toolu_q" }
        #expect(CanvasChat.runMark([ok, asked], promptMark: { $0 == "toolu_q" ? "✗ Closed on the computer" : nil }, stopped: false) == "✗ 1")
        #expect(CanvasChat.toolMark(rejected, promptMark: { _ in "✓" }) == "Rejected")
    }

    @Test func markTextWords() {
        #expect(CanvasChat.markText(nil) == "")
        #expect(CanvasChat.markText("ok") == "✓")
        #expect(CanvasChat.markText("error") == "✗")
        #expect(CanvasChat.markText("done") == "✓ done")
        #expect(CanvasChat.markText("exit 2") == "✗ exit 2")
        #expect(CanvasChat.markText("12 lines") == "12 lines")
    }

    @Test func messageTitles() {
        func message(_ channel: String?, from: String? = nil, status: String? = nil, summary: String? = nil, text: String? = nil)
            -> ControlTranscriptItem {
            var item = item("message", "m1", text: text)
            (item.channel, item.from, item.status, item.summary) = (channel, from, status, summary)
            return item
        }
        #expect(CanvasChat.messageTitle(message("task", from: "worker", status: "failed")) == ("worker failed", true))
        #expect(CanvasChat.messageTitle(message("task", status: "completed", summary: "Build")) == ("Build", false))
        #expect(CanvasChat.messageTitle(message("task", status: "killed")) == ("Background task stopped", false))
        #expect(CanvasChat.messageTitle(message("task", from: "worker", status: "stopped")) == ("worker stopped", false))
        #expect(CanvasChat.messageTitle(message("task", from: "worker", status: "completed")) == ("worker finished", false))
        #expect(CanvasChat.messageTitle(message("teammate", from: "alice", summary: "Ready")) == ("Message from alice · Ready", false))
        #expect(CanvasChat.messageTitle(message("teammate", from: "alice", text: "first\nsecond")) == ("Message from alice · first", false))
        #expect(CanvasChat.messageTitle(message("teammate", from: "alice", text: "first\r\nsecond")) == ("Message from alice · first", false))
        #expect(CanvasChat.messageTitle(message("session")) == ("Message from another session", false))
    }

    @Test func thoughtAndByteSize() {
        #expect(CanvasChat.thought(thought("k1")) == "Thought for 1s")
        #expect(CanvasChat.thought(item("thinking", "k2")) == "Thought")
        #expect(CanvasChat.byteSize(67) == "67 B")
        #expect(CanvasChat.byteSize(12_288) == "12 KB")
        #expect(CanvasChat.byteSize(2_411_724) == "2.3 MB")
    }

    @Test func rowPathsAreCappedAtSix() {
        let text = (1...8).map { "/tmp/f\($0).swift" }.joined(separator: " and ") + " and /tmp/f1.swift"
        let row = rows([item("text", "a1", text: text, time: nil)])[0]
        #expect(row.paths == (1...6).map { "/tmp/f\($0).swift" })
        #expect(row.morePaths == 2)
        let run = rows([tool("r1", "Read") { $0.file = "/tmp/a.swift" }, tool("e1", "Edit") { $0.arg = "/tmp/b.md"; $0.file = "/tmp/a.swift" }])[0]
        #expect(run.paths == ["/tmp/a.swift", "/tmp/b.md"])
        #expect(run.morePaths == 0)
    }

    @Test func localPromptsBecomeUserRowsAfterTheTranscript() {
        var prompts = CanvasLocalPrompts()
        let id = prompts.append("hi", now: Date(timeIntervalSince1970: 0))
        #expect(prompts.rows.count == 1)
        let row = prompts.rows[0]
        #expect(row.id == "local-" + id)
        #expect(row.item?.kind == "user")
        #expect(row.item?.text == "hi")
        #expect(row.local == .sending)
    }
}
