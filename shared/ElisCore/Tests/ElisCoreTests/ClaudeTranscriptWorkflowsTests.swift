import Foundation
import Testing
@testable import ElisCore

struct ClaudeTranscriptWorkflowsTests {
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctw-\(UUID().uuidString)")
        var project: URL { root.appendingPathComponent("projects/-proj") }
        var path: String { project.appendingPathComponent("s1.jsonl").path }
        var sessionDir: URL { project.appendingPathComponent("s1") }
        let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        lazy var reader = ClaudeTranscript(claudeDirectory: root.path, now: { [clock] in clock.withLock { $0 } })

        init(_ lines: [String]) throws {
            try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
            try write(lines, to: path)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func write(_ lines: [String], to path: String) throws {
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: url)
        }

        func append(_ lines: [String]) throws {
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(lines.map { $0 + "\n" }.joined().utf8))
        }

        func journal(_ runId: String, _ lines: [String], age: TimeInterval = 5) throws {
            let file = sessionDir.appendingPathComponent("subagents/workflows/\(runId)/journal.jsonl").path
            try write(lines, to: file)
            let stamp = clock.withLock { $0 }.addingTimeInterval(-age)
            try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file)
        }

        func agent(_ runId: String, _ agentId: String, _ lines: [String], age: TimeInterval = 5) throws {
            let file = sessionDir.appendingPathComponent("subagents/workflows/\(runId)/agent-\(agentId).jsonl").path
            try write(lines, to: file)
            let stamp = clock.withLock { $0 }.addingTimeInterval(-age)
            try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file)
        }

        func script(_ fileName: String, _ contents: String) throws {
            let file = sessionDir.appendingPathComponent("workflows/scripts/\(fileName)").path
            try write([contents], to: file)
        }

        var workflows: [ControlTranscriptWorkflow] {
            get throws { try reader.page(ClaudeTranscriptRequest(sessionID: "s1")).get().meta.workflows ?? [] }
        }
    }

    private static let start = "2026-11-29T00:05:00.000Z"

    private func user(_ uuid: String, parent: String?) -> String {
        #"{"type":"user","uuid":"\#(uuid)","parentUuid":\#(parent.map { "\"\($0)\"" } ?? "null"),"isSidechain":false,"# +
            #""timestamp":"\#(Self.start)","message":{"role":"user","content":"go"}}"#
    }

    private func workflowCall(_ uuid: String, parent: String, id: String, input: String, time: String = start) -> String {
        #"{"type":"assistant","uuid":"\#(uuid)","parentUuid":"\#(parent)","isSidechain":false,"timestamp":"\#(time)","# +
            #""message":{"id":"m-\#(uuid)","model":"m","content":[{"type":"tool_use","id":"\#(id)","name":"Workflow","input":\#(input)}]}}"#
    }

    private func workflowResult(_ uuid: String, parent: String, id: String, result: String, time: String = start) -> String {
        #"{"type":"user","uuid":"\#(uuid)","parentUuid":"\#(parent)","isSidechain":false,"timestamp":"\#(time)","# +
            #""toolUseResult":\#(result),"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"launched"}]}}"#
    }

    private func notification(_ uuid: String, parent: String, call: String, status: String) -> String {
        #"{"type":"user","uuid":"\#(uuid)","parentUuid":"\#(parent)","isSidechain":false,"timestamp":"\#(Self.start)","# +
            #""origin":{"kind":"task-notification"},"message":{"role":"user","content":"<task-notification>\n<tool-use-id>\#(call)</tool-use-id>\n"# +
            #"<status>\#(status)</status>\n<summary>done</summary>\n</task-notification>"}}"#
    }

    @Test func workflowPhasesJournalAndLiveAgentActivity() throws {
        let script = """
        export const meta = {
          name: 'landing-mockups',
          description: 'Draw 3 variants',
          phases: [
            { title: 'Draw', detail: 'desktop + phone boards' },
            { title: 'Critique', detail: 'independent critic' },
          ],
        }
        """
        let escapedScript = try #require(String(data: try JSONEncoder().encode(script), encoding: .utf8))
        let launched = #"{"status":"async_launched","taskType":"local_workflow","workflowName":"landing-mockups","runId":"wf_abc-1","summary":"Draw 3 variants"}"#
        let fixture = try Fixture([
            user("u1", parent: nil),
            workflowCall("a1", parent: "u1", id: "w1", input: #"{"script":\#(escapedScript)}"#),
            workflowResult("r1", parent: "a1", id: "w1", result: launched),
        ])
        try fixture.journal("wf_abc-1", [
            #"{"type":"launched"}"#,
            #"{"type":"started","agentId":"a111","label":"draw:A","phase":"Draw"}"#,
            #"{"type":"started","agentId":"a222","label":"draw:B","phase":"Draw"}"#,
            #"{"type":"result","agentId":"a111","result":"ok","toolsUsed":["Read","Write","Bash"]}"#,
        ], age: 1200)
        // active agent keeps the workflow alive past journal mtime silence
        let toolUse = #"{"type":"tool_use","id":"b1","name":"Bash","input":{"description":"Render board B","command":"node render.js"}}"#
        try fixture.agent("wf_abc-1", "a222", [
            #"{"type":"user","timestamp":"2026-11-29T00:06:00.000Z","message":{"role":"user","content":"draw"}}"#,
            #"{"type":"assistant","timestamp":"2026-11-29T00:07:00.000Z","message":{"stop_reason":"tool_use","content":[\#(toolUse)]}}"#,
        ], age: 3)

        let workflows = try fixture.workflows
        #expect(workflows.count == 1)
        let wf = workflows[0]
        #expect(wf.id == "w1")
        #expect(wf.name == "landing-mockups")
        #expect(wf.runId == "wf_abc-1")
        #expect(wf.state == "running")
        #expect(wf.summary == "Draw 3 variants")
        #expect(wf.phases == [
            ControlTranscriptWorkflowPhase(title: "Draw", detail: "desktop + phone boards"),
            ControlTranscriptWorkflowPhase(title: "Critique", detail: "independent critic"),
        ])
        #expect(wf.steps == [
            ControlTranscriptWorkflowStep(id: "a111", label: "draw:A", state: "done", phase: "Draw", tools: 3),
            ControlTranscriptWorkflowStep(id: "a222", label: "draw:B", state: "running", phase: "Draw",
                                          activity: "Bash · Render board B", startedAt: "2026-11-29T00:06:00.000Z"),
        ])

        // tool item gets workflowName as its short argument
        let page = try fixture.reader.page(ClaudeTranscriptRequest(sessionID: "s1")).get()
        let tool = page.items.first { $0.kind == "tool" && $0.id == "w1" }
        #expect(tool?.arg == "landing-mockups")

        // task-notification ends the workflow and marks unfinished steps stopped
        try fixture.append([notification("n1", parent: "r1", call: "w1", status: "completed")])
        let ended = try fixture.workflows
        #expect(ended.count == 1)
        #expect(ended[0].state == "done")
        #expect(ended[0].steps?.map(\.state) == ["done", "stopped"])
    }

    @Test func workflowScriptFileProvidesPhasesOnScriptPathResume() throws {
        let launched = #"{"status":"async_launched","taskType":"local_workflow","workflowName":"my-wf","runId":"wf_123","scriptPath":"/tmp/elsewhere/my-wf-wf_123.js"}"#
        let fixture = try Fixture([
            user("u1", parent: nil),
            workflowCall("a1", parent: "u1", id: "w1", input: #"{"scriptPath":"/tmp/elsewhere/my-wf-wf_123.js"}"#),
            workflowResult("r1", parent: "a1", id: "w1", result: launched),
        ])
        try fixture.script("my-wf-wf_123.js", #"export const meta = { name: "my-wf", phases: [{ title: "Build" }, { title: "Verify", detail: "run tests" }] }"#)
        try fixture.journal("wf_123", [#"{"type":"launched"}"#])
        let wf = try #require(try fixture.workflows.first)
        #expect(wf.phases == [
            ControlTranscriptWorkflowPhase(title: "Build", detail: nil),
            ControlTranscriptWorkflowPhase(title: "Verify", detail: "run tests"),
        ])
    }

    @Test func silentWorkflowWithoutEndIsDropped() throws {
        let fixture = try Fixture([
            user("u1", parent: nil),
            workflowCall("a1", parent: "u1", id: "w1", input: #"{"script":"export const meta = { name: 'old' }"}"#),
            workflowResult("r1", parent: "a1", id: "w1", result: #"{"status":"async_launched","workflowName":"old","runId":"wf_old"}"#),
        ])
        try fixture.journal("wf_old", [#"{"type":"launched"}"#], age: ClaudeTranscript.agentSilence + 60)
        #expect(try fixture.workflows.isEmpty)
    }
}
