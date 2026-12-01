import Foundation
import Testing
@testable import ElisCore

struct CanvasBuilderTests {
    private static let base = Date(timeIntervalSince1970: 1_800_000_000)
    private static let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private static func stamp(_ seconds: Double) -> String { format.format(base.addingTimeInterval(seconds)) }
    private static func date(_ seconds: Double) -> Date { try! format.parse(stamp(seconds)) }

    private func item(kind: String, at: Int, time: Double? = nil, name: String? = nil, text: String? = nil,
                      _ configure: (inout ControlTranscriptItem) -> Void = { _ in }) -> ControlTranscriptItem {
        var made = ControlTranscriptItem(kind: kind, uuid: "u\(at)", at: at, time: time.map(Self.stamp))
        made.name = name
        made.text = text
        if kind == "tool" { made.id = "toolu_\(at)" }
        configure(&made)
        return made
    }

    private func bash(at: Int, time: Double? = nil, _ command: String, output: String = "", isError: Bool = false) -> ControlTranscriptItem {
        item(kind: "tool", at: at, time: time, name: "Bash") {
            $0.command = command
            $0.output = output
            $0.exitCode = isError ? 1 : 0
            if isError { $0.isError = true }
        }
    }

    private func build(_ items: [ControlTranscriptItem], pending: [ControlTranscriptPending] = [], meta: ControlTranscriptMeta? = nil,
                       agentItems: [String: [ControlTranscriptItem]] = [:], screenPrompt: Bool = false) -> CanvasModel {
        CanvasBuilder.build(items: items, pending: pending, meta: meta, agentItems: agentItems, screenPrompt: screenPrompt)
    }

    @Test func aPromptStartsATurnAndATurnItemGivesItsDuration() {
        let model = build([
            item(kind: "text", at: 0, time: 0, text: "before any prompt"),
            item(kind: "user", at: 1, time: 10, text: "do it"),
            item(kind: "text", at: 2, time: 12, text: "done"),
            item(kind: "turn", at: 3, time: 15) { $0.durationMs = 5000 },
            item(kind: "user", at: 4, time: 100, text: "again"),
            item(kind: "text", at: 5, time: 130, text: "done again"),
        ])
        #expect(model.blocks.map(\.kind) == [.reply, .prompt, .reply, .prompt, .reply])
        #expect(model.blocks.map(\.turn) == [0, 1, 1, 2, 2])
        #expect(model.turns.map(\.id) == [1, 2])
        #expect(model.turns[0].prompt == "do it")
        #expect(model.turns[0].start == Self.date(10))
        #expect(model.turns[0].durationMs == 5000)
        #expect(model.turns[0].blocks == 1..<3)
        #expect(model.turns[1].durationMs == 30_000)
        #expect(model.turns[1].end == .done)
    }

    @Test func twoToolsInARowFormOnePileAndAnAgentCallBreaksIt() {
        let model = build([
            item(kind: "user", at: 0, text: "go"),
            item(kind: "tool", at: 1, name: "Read") { $0.file = "/tmp/a.swift" },
            item(kind: "thinking", at: 2),
            item(kind: "tool", at: 3, name: "Grep"),
            item(kind: "tool", at: 4, name: "Agent") { $0.agentId = "a1" },
            bash(at: 5, "echo hi"),
        ])
        #expect(model.blocks.map(\.kind) == [.prompt, .pile, .agent, .pile])
        #expect(model.blocks[1].chips.map(\.cls) == [.read, .search])
        #expect(model.blocks[1].id == "u1")
        #expect(model.blocks[1].itemIDs == ["u1", "u3"])
        #expect(model.blocks[3].chips.count == 1)
    }

    @Test func thinkingBecomesATickOnTheNextBlock() {
        let model = build([
            item(kind: "user", at: 0, text: "go"),
            item(kind: "thinking", at: 1) { $0.durationMs = 1200 },
            item(kind: "text", at: 2, text: "reply"),
            item(kind: "thinking", at: 3) { $0.durationMs = 300 },
            item(kind: "thinking", at: 4) { $0.durationMs = 200 },
            item(kind: "tool", at: 5, name: "Read"),
        ])
        #expect(model.blocks.map(\.kind) == [.prompt, .reply, .pile])
        #expect(model.blocks.map(\.thinkingMs) == [nil, 1200, 500])
    }

    @Test func bashChipsTakeTheirActionClassAndTestOutcome() {
        let model = build([
            item(kind: "user", at: 0, text: "go"),
            bash(at: 1, "swift test", output: "Compiling\nExecuted 412 tests, with 0 failures (0 unexpected)\n"),
            bash(at: 2, "make check", output: "Test run with 30 tests in 4 suites passed after 1 seconds."),
            bash(at: 3, "ls"),
            bash(at: 4, "echo hi"),
            bash(at: 5, "./ci.sh", output: String(repeating: "log line\n", count: 20_000) + "Executed 7 tests, with 2 failures"),
            item(kind: "tool", at: 6, name: "Bash") {
                $0.command = "swift test"
                $0.background = true
            },
        ])
        let chips = model.blocks[1].chips
        #expect(chips.map(\.cls) == [.test, .test, .search, .other, .test, .test])
        #expect(chips[4].outcome?.label == "2 fail")
        #expect(chips[5].outcome == nil)
        #expect(chips[0].outcome?.label == "412 ok")
        #expect(chips[1].outcome?.label == "30 ok")
        #expect(chips[2].outcome == nil)
        #expect(chips[3].outcome == nil)
    }

    @Test func aDenialIsNotAnError() {
        func denied(_ at: Int, _ denial: String?, source: String? = nil) -> ControlTranscriptItem {
            item(kind: "tool", at: at, name: "Bash") {
                $0.command = "rm -rf build"
                $0.isError = true
                $0.denial = denial
                $0.decisionSource = source
                if source != nil { $0.decision = "deny" }
            }
        }
        let model = build([
            item(kind: "user", at: 0, text: "go"),
            denied(1, "permission-rule", source: "hook"),
            denied(2, "permission-rule"),
            denied(3, "automode-blocked"),
            denied(4, "automode-unavailable"),
            denied(5, "user-rejected"),
            denied(6, "interrupted"),
            denied(7, "something-new"),
            denied(8, nil, source: "hook"),
            item(kind: "tool", at: 9, name: "Bash") {
                $0.command = "false"
                $0.decisionSource = "hook"
                $0.decision = "allow"
                $0.isError = true
            },
        ])
        let chips = model.blocks[1].chips
        #expect(chips.map(\.denial) == [.hook, .rule, .auto, .auto, .user, .user, .rule, .hook, nil])
        #expect(chips.map(\.failed) == Array(repeating: false, count: 8) + [true])
        #expect(model.turns[0].errors == 1)
        #expect(model.turns[0].denials == [.hook: 2, .rule: 2, .auto: 2, .user: 2])
    }

    @Test func aBackgroundCallRunsUntilItsTaskNotification() {
        let launched: [ControlTranscriptItem] = [
            item(kind: "user", at: 0, text: "go"),
            item(kind: "tool", at: 1, name: "Bash") {
                $0.command = "./serve.sh"
                $0.background = true
                $0.taskId = "b1"
            },
            item(kind: "tool", at: 2, name: "Bash") {
                $0.command = "./watch.sh"
                $0.background = true
                $0.taskId = "b2"
            },
            item(kind: "text", at: 3, text: "started"),
        ]
        let running = build(launched)
        #expect(running.blocks[1].chips.map(\.running) == [true, true])
        #expect(running.blocks[1].chips.allSatisfy { $0.background })
        #expect(running.now.background.map(\.id) == ["u1", "u2"])

        let notified = build(launched + [
            item(kind: "message", at: 4, text: "exited") {
                $0.channel = "task"
                $0.id = "toolu_1"
                $0.status = "completed"
            },
            item(kind: "tool", at: 5, name: "TaskStop") { $0.taskId = "b2" },
        ])
        #expect(notified.blocks[1].chips.map(\.running) == [false, false])
        #expect(notified.blocks.contains { $0.kind == .taskEnd })
        #expect(notified.now.background.isEmpty)
    }

    @Test func theTurnStripCountsEditedLinesErrorsAndRuns() {
        func edit(_ at: Int, name: String, added: Int, removed: Int) -> ControlTranscriptItem {
            item(kind: "tool", at: at, name: name) {
                $0.file = "/tmp/f\(at).swift"
                $0.patch = [ControlTranscriptHunk(oldStart: 1, oldLines: removed, newStart: 1, newLines: added,
                                                  lines: [" context"] + Array(repeating: "+x", count: added) + Array(repeating: "-y", count: removed))]
            }
        }
        var items = [
            item(kind: "user", at: 0, text: "go"),
            edit(1, name: "Edit", added: 50, removed: 10),
            edit(2, name: "Write", added: 15, removed: 7),
            bash(at: 3, "swift build"),
            bash(at: 4, "swift build"),
            bash(at: 5, "swift test", output: "Executed 3 tests, with 0 failures"),
            bash(at: 6, "swift test", output: "Executed 3 tests, with 0 failures"),
            bash(at: 7, "git commit -m wip"),
            item(kind: "tool", at: 8, name: "Grep"),
            item(kind: "tool", at: 9, name: "Glob"),
            bash(at: 10, "./run.sh"),
        ]
        items += (11..<21).map { at in item(kind: "tool", at: at, name: "Edit") { $0.isError = true } }
        items += [item(kind: "error", at: 21, text: "API error"), item(kind: "text", at: 22, text: "finished")]
        let turn = build(items).turns[0]
        #expect(turn.added == 65)
        #expect(turn.removed == 17)
        #expect(turn.errors == 11)
        #expect(turn.sequence == [
            CanvasRun(cls: .build, count: 2, failed: false), CanvasRun(cls: .test, count: 2, failed: false),
            CanvasRun(cls: .gitWrite, count: 1, failed: false), CanvasRun(cls: .search, count: 2, failed: false),
            CanvasRun(cls: .run, count: 1, failed: false),
        ])
        #expect(turn.end == .done)
    }

    @Test func anOpenQuestionMakesTheTurnWait() {
        let items = [
            item(kind: "user", at: 0, text: "go"),
            item(kind: "tool", at: 1, name: "Bash") {
                $0.command = "rm -rf build"
                $0.running = true
            },
        ]
        let pending = [ControlTranscriptPending(id: "toolu_1", uuid: "u1", source: "main", name: "Bash")]
        let waiting = build(items, pending: pending)
        #expect(waiting.turns[0].end == .waiting)
        #expect(waiting.now.waiting)
        #expect(waiting.blocks.map(\.kind) == [.prompt, .permission])
        #expect(build(items, screenPrompt: true).turns[0].end == .waiting)
        #expect(build(items).turns[0].end == .running)
        let edit = item(kind: "tool", at: 1, name: "Edit") {
            $0.file = "/tmp/a.swift"
            $0.running = true
        }
        #expect(build([items[0], edit], pending: pending).blocks.map(\.kind) == [.prompt, .permission])
        #expect(build(items).turns[0].durationMs == nil)
        #expect(build([items[0], item(kind: "error", at: 1, text: "overloaded")]).turns[0].end == .failed)
    }

    @Test func anIdleGapOverTenMinutesBecomesASeam() {
        let model = build([
            item(kind: "user", at: 0, time: 0, text: "go"),
            item(kind: "text", at: 1, time: 5, text: "ok"),
            item(kind: "tool", at: 2, time: 6, name: "Read") { $0.doneTime = Self.stamp(700) },
            item(kind: "text", at: 3, time: 701, text: "read it"),
            item(kind: "user", at: 4, time: 701 + 15_600, text: "back"),
        ])
        #expect(model.seams == [CanvasSeam(afterBlock: 3, gapMs: 15_600_000)])
    }

    @Test func railsReuseFreedColumns() {
        func agent(_ at: Int, _ id: String, from: Double, to: Double) -> ControlTranscriptItem {
            item(kind: "tool", at: at, time: from, name: "Agent") {
                $0.agentId = id
                $0.agentName = id.uppercased()
                $0.doneTime = Self.stamp(to)
            }
        }
        var meta = ControlTranscriptMeta()
        var refined = ControlTranscriptAgent(id: "toolu_3", state: "failed")
        refined.color = "green"
        meta.agents = [refined]
        let model = build([
            item(kind: "user", at: 0, time: 0, text: "go"),
            agent(1, "a", from: 0, to: 10),
            agent(2, "b", from: 5, to: 20),
            agent(3, "c", from: 12, to: 30),
        ], meta: meta)
        #expect(model.rails.map(\.id) == ["a", "b", "c"])
        #expect(model.rails.map(\.column) == [0, 1, 0])
        #expect(model.rails[0].start == Self.date(0))
        #expect(model.rails[0].end == Self.date(10))
        #expect(model.rails[2].color == "green")
        #expect(model.rails[2].state == "failed")
        #expect(model.rails[0].state == "done")
    }

    @Test func agentItemsBecomeALaneAndMarkTheirRail() {
        let model = build([
            item(kind: "user", at: 0, time: 0, text: "go"),
            item(kind: "tool", at: 1, time: 1, name: "Agent") {
                $0.agentId = "a"
                $0.background = true
            },
            item(kind: "tool", at: 2, time: 1, name: "Agent") { $0.running = true },
        ], agentItems: ["a": [
            item(kind: "text", at: 0, time: 2, text: "on it"),
            bash(at: 1, time: 3, "swift test", output: "Executed 4 tests, with 1 failure", isError: true),
            item(kind: "tool", at: 2, time: 4, name: "Bash") {
                $0.command = "./serve.sh"
                $0.background = true
            },
            item(kind: "message", at: 3, time: 5, text: "exited") {
                $0.channel = "task"
                $0.id = "toolu_2"
            },
        ]])
        #expect(model.blocks.map(\.lane) == [.lead, .lead, .lead, .agent("a"), .agent("a"), .agent("a")])
        #expect(model.blocks.map(\.turn) == [1, 1, 1, 1, 1, 1])
        #expect(model.blocks[3].id == "a/u0")
        #expect(model.turns[0].blocks == 0..<3)
        #expect(model.rails.map(\.id) == ["a"])
        #expect(model.rails[0].state == "running")
        #expect(model.rails[0].marks.map(\.kind) == [.testFail])
        #expect(model.now.agents == 1)
        #expect(model.now.background.isEmpty)
        #expect(model.turns[0].end == .running)
    }

    @Test func mcpCallsFoldIntoServersWithMedianLatency() {
        func mcp(_ at: Int, _ name: String, ms: Int?, error: Bool = false) -> ControlTranscriptItem {
            item(kind: "tool", at: at, name: name) {
                $0.durationMs = ms
                if ms == nil { $0.running = true }
                if error { $0.isError = true }
            }
        }
        let model = build([
            item(kind: "user", at: 0, text: "go"),
            mcp(1, "mcp__github__get_pr", ms: 100),
            mcp(2, "mcp__github__list_pr", ms: 300, error: true),
            mcp(3, "mcp__github__get_pr", ms: 200),
            mcp(4, "mcp__my_server__do__thing", ms: nil),
        ])
        #expect(model.blocks[1].chips.map(\.cls) == [.mcp, .mcp, .mcp, .mcp])
        #expect(model.blocks[1].chips.map(\.server) == ["github", "github", "github", "my_server"])
        #expect(model.servers == [
            CanvasServer(id: "github", calls: 3, errors: 1, medianMs: 200, inFlight: 0),
            CanvasServer(id: "my_server", calls: 1, errors: 0, medianMs: nil, inFlight: 1),
        ])
        #expect(model.now.running?.id == "u4")
    }

    @Test func aBlockKeepsSixPathsAndCountsTheRest() {
        let listed = (1...8).map { "/src/f\($0).swift" }
        let model = build([
            item(kind: "user", at: 0, text: "look at " + listed.joined(separator: " ") + " and /src/f1.swift again"),
            item(kind: "tool", at: 1, name: "Read") { $0.file = "/src/a.md" },
            item(kind: "tool", at: 2, name: "Read") { $0.file = "/src/a.md" },
            bash(at: 3, "cat ~/notes/b.txt"),
        ])
        #expect(model.blocks[0].paths == Array(listed.prefix(6)))
        #expect(model.blocks[0].morePaths == 2)
        #expect(model.blocks[1].paths == ["/src/a.md", "~/notes/b.txt"])
        #expect(model.blocks[1].morePaths == 0)
    }

    @Test func itemsWithoutNewFieldsStillFormTurns() {
        let model = build([
            item(kind: "user", at: 0, time: 0, text: "first"),
            item(kind: "tool", at: 1, time: 1, name: "Read"),
            item(kind: "tool", at: 2, time: 2, name: "Agent") { $0.arg = "explore" },
            item(kind: "text", at: 3, time: 3, text: "ok"),
            item(kind: "user", at: 4, time: 10, text: "second"),
            item(kind: "tool", at: 5, time: 11, name: "Bash") { $0.arg = "list files" },
        ])
        #expect(model.turns.map(\.prompt) == ["first", "second"])
        #expect(model.rails == [])
        #expect(model.blocks.flatMap(\.chips).allSatisfy { $0.durationMs == nil })
        #expect(model.blocks.last?.chips.first?.cls == .other)
        #expect(model.turns.map(\.durationMs) == [nil, nil])
    }

    @Test func upsertedItemsRebuildToTheSameModel() {
        let prompt = item(kind: "user", at: 0, time: 0, text: "go")
        let call = bash(at: 1, time: 1, "swift build")
        var done = call
        done.output = "Build complete!"
        done.durationMs = 900
        done.doneTime = Self.stamp(2)
        let reply = item(kind: "text", at: 2, time: 3, text: "built")
        let upserted = build([prompt, call, reply, done])
        #expect(upserted == build([prompt, done, reply]))
        #expect(upserted.blocks[1].chips[0].durationMs == 900)
    }

    @Test func aPRLandsOnTheTurnThatOpensIt() {
        var meta = ControlTranscriptMeta()
        meta.pr = ControlTranscriptPR(prNumber: 50, prUrl: "https://github.com/o/r/pull/50")
        meta.cost = ControlTranscriptCost()
        meta.cost?.totalCostUSD = 1.5
        let model = build([
            item(kind: "user", at: 0, text: "go"),
            item(kind: "user", at: 1, text: "open it"),
            bash(at: 2, "gh pr create", output: "https://github.com/o/r/pull/50"),
            item(kind: "user", at: 3, text: "thanks"),
        ], meta: meta)
        #expect(model.turns.map(\.pr) == [nil, "PR #50", nil])
        #expect(model.costUSD == 1.5)
    }

    @Test func aFailedBackgroundCallCountsInItsTurn() {
        let model = build([
            item(kind: "user", at: 0, text: "go"),
            item(kind: "tool", at: 1, name: "Bash") {
                $0.command = "./serve.sh"
                $0.background = true
                $0.taskId = "b1"
            },
            item(kind: "user", at: 2, text: "next"),
            item(kind: "message", at: 3, text: "crashed") {
                $0.channel = "task"
                $0.id = "toolu_1"
                $0.status = "failed"
            },
        ])
        #expect(model.blocks[1].chips[0].failed)
        #expect(model.turns[0].errors == 1)
        #expect(model.turns[0].sequence == [CanvasRun(cls: .run, count: 1, failed: true)])
        #expect(model.turns[1].errors == 0)
    }

    @Test func metaAgentsRefineRailsAndEndPhantoms() {
        var meta = ControlTranscriptMeta()
        var teammate = ControlTranscriptAgent(id: "toolu_1", state: "running")
        teammate.agentId = "t"
        var foreground = ControlTranscriptAgent(id: "toolu_3", state: "running")
        foreground.agentId = "f"
        foreground.color = "blue"
        var waiting = ControlTranscriptAgent(id: "toolu_4", state: "running")
        waiting.agentId = "w"
        meta.agents = [teammate, foreground, waiting]
        let model = build([
            item(kind: "user", at: 0, time: 0, text: "go"),
            item(kind: "tool", at: 1, time: 1, name: "Agent") {
                $0.agentId = "t"
                $0.background = true
                $0.doneTime = Self.stamp(2)
            },
            item(kind: "tool", at: 2, time: 3, name: "Agent") {
                $0.agentId = "p"
                $0.background = true
            },
            item(kind: "tool", at: 3, time: 4, name: "Agent") { $0.running = true },
            item(kind: "tool", at: 4, time: 5, name: "Agent") { $0.running = true },
        ], pending: [ControlTranscriptPending(id: "toolu_4", uuid: "u4", source: "main", name: "Agent")], meta: meta)
        #expect(model.rails.map(\.id) == ["t", "p", "f", "w"])
        #expect(model.rails.map(\.state) == ["running", "done", "running", "running"])
        #expect(model.rails[0].end == nil)
        #expect(model.rails[1].end == Self.date(5))
        let chips = model.blocks.flatMap(\.chips)
        #expect(chips.first { $0.id == "u1" }?.running == true)
        #expect(chips.first { $0.id == "u2" }?.running == false)
        #expect(model.blocks.first { $0.id == "u3" }?.color == "blue")
        #expect(model.now.agents == 2)
    }

    @Test func workflowStepsBecomeRailsThatEndWithTheWorkflow() {
        var meta = ControlTranscriptMeta()
        meta.workflows = [ControlTranscriptWorkflow(id: "toolu_1", name: "flow", state: "running", runId: "r1", steps: [
            ControlTranscriptWorkflowStep(id: "s1", label: "plan", state: "done", startedAt: Self.stamp(2)),
            ControlTranscriptWorkflowStep(id: "s2", label: "build", state: "running", startedAt: Self.stamp(3)),
        ])]
        let launched = [
            item(kind: "user", at: 0, time: 0, text: "go"),
            item(kind: "tool", at: 1, time: 1, name: "Workflow") {
                $0.runId = "r1"
                $0.background = true
                $0.doneTime = Self.stamp(1)
            },
        ]
        let running = build(launched, meta: meta)
        #expect(running.rails.map(\.id) == ["s1", "s2"])
        #expect(running.rails.map(\.end) == [nil, nil])
        #expect(running.rails.map(\.state) == ["done", "running"])
        let ended = build(launched + [item(kind: "message", at: 2, time: 9, text: "done") {
            $0.channel = "task"
            $0.id = "toolu_1"
            $0.status = "completed"
        }], meta: meta)
        #expect(ended.rails.map(\.end) == [Self.date(9), Self.date(9)])
        #expect(ended.rails.map(\.state) == ["done", "done"])
        meta.workflows?[0].state = "done"
        #expect(build(launched, meta: meta).rails.map(\.end) == [Self.date(1), Self.date(1)])
    }

    @Test func anImageOnlyPromptStartsATurn() {
        let model = build([
            item(kind: "user", at: 0, text: "first"),
            item(kind: "text", at: 1, text: "ok"),
            item(kind: "image", at: 2) { $0.bytes = 1200 },
            item(kind: "image", at: 3) { $0.bytes = 800 },
            item(kind: "text", at: 4, text: "I see two pictures"),
            item(kind: "user", at: 5, text: "third"),
        ])
        #expect(model.blocks.map(\.kind) == [.prompt, .reply, .prompt, .reply, .prompt])
        #expect(model.blocks.map(\.turn) == [1, 1, 2, 2, 3])
        #expect(model.blocks[2].images == [1200, 800])
        #expect(model.blocks[2].text == nil)
        #expect(model.turns.map(\.id) == [1, 2, 3])
        #expect(model.turns[1].blocks == 2..<4)
    }

    @Test func aPromptWithTextAndImagesKeepsOneBlock() {
        let model = build([
            item(kind: "image", at: 0) { $0.bytes = 500 },
            item(kind: "user", at: 1, text: "look at this"),
            item(kind: "image", at: 2) { $0.bytes = 700 },
            item(kind: "text", at: 3, text: "seen"),
            item(kind: "user", at: 4, text: "next"),
            item(kind: "image", at: 5) { $0.bytes = 900 },
        ])
        #expect(model.blocks.map(\.kind) == [.prompt, .reply, .prompt])
        #expect(model.blocks[0].text == "look at this")
        #expect(model.blocks[0].images == [500, 700])
        #expect(model.blocks[2].images == [900])
        #expect(model.turns.map(\.prompt) == ["look at this", "next"])
    }
}
