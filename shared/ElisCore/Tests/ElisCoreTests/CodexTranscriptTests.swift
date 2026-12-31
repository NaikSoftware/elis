import Foundation
import Testing
@testable import ElisCore

struct CodexTranscriptTests {
    private static func makeTempDir() throws -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("codex-test-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return try #require(realpath(path, nil).map { String(cString: $0) })
    }

    private static func writeRollout(in root: String, relPath: String = "sessions/2026/12/17/rollout-2026-12-17T03-00-00-01a28193-d7e5-7873-b9b7-c7c7d07dd69b.jsonl",
                                     lines: [String]) throws -> String {
        let full = (root as NSString).appendingPathComponent(relPath)
        let dir = (full as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let text = lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
        try Data(text.utf8).write(to: URL(fileURLWithPath: full))
        return full
    }

    private static func appendLines(to path: String, lines: [String]) throws {
        let handle = try #require(FileHandle(forWritingAtPath: path))
        defer { try? handle.close() }
        try handle.seekToEnd()
        let text = lines.joined(separator: "\n") + "\n"
        try handle.write(contentsOf: Data(text.utf8))
    }

    private static func line(_ obj: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private static func itemCompleted(_ item: [String: Any], timestamp: String = "2026-12-17T03:00:01Z",
                                      startedAtMs: Int? = nil, completedAtMs: Int? = nil) throws -> String {
        var payload: [String: Any] = ["type": "item_completed", "item": item]
        if let startedAtMs { payload["started_at_ms"] = startedAtMs }
        if let completedAtMs { payload["completed_at_ms"] = completedAtMs }
        return try line(["timestamp": timestamp, "type": "event_msg", "payload": payload])
    }

    // MARK: - Modern item_completed parsing

    @Test func readsModernCompletedItemsAndMeta() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let id = "01a28193-d7e5-7873-b9b7-c7c7d07dd69b"
        let diff = "@@ -10,2 +10,3 @@\n context\n-old\n+new1\n+new2\n"
        _ = try Self.writeRollout(in: root, lines: [
            try Self.line(["timestamp": "2026-12-17T03:00:00Z", "type": "session_meta",
                           "payload": ["id": id, "cwd": "/repo", "source": "cli"]]),
            try Self.line(["timestamp": "2026-12-17T03:00:00Z", "type": "turn_context",
                           "payload": ["model": "gpt-6.3-astra", "effort": "medium"]]),
            // Duplicate response_item records should be suppressed once item_completed is present
            try Self.line(["timestamp": "2026-12-17T03:00:01Z", "type": "response_item",
                           "payload": ["type": "message", "role": "user", "content": [["type": "input_text", "text": "hello codex"]]]]),
            try Self.itemCompleted(["type": "UserMessage", "id": "u1",
                                    "content": [["type": "text", "text": "hello codex"]]]),
            try Self.itemCompleted(["type": "Reasoning", "id": "r1", "summary_text": [], "raw_content": []],
                                   startedAtMs: 1000, completedAtMs: 3500),
            try Self.itemCompleted(["type": "AgentMessage", "id": "a1", "phase": "commentary",
                                    "content": [["type": "Text", "text": "Checking files."]]]),
            try Self.itemCompleted(["type": "CommandExecution", "id": "cmd1",
                                    "command": ["/usr/bin/bash", "-lc", "ls -la"],
                                    "parsed_cmd": [["type": "list_files", "cmd": "ls -la"]],
                                    "status": "completed", "exit_code": 0, "aggregated_output": "README.md\n"]),
            try Self.itemCompleted(["type": "CommandExecution", "id": "cmd2",
                                    "command": ["/bin/zsh", "-lc", "false"],
                                    "parsed_cmd": [],
                                    "status": "failed", "exit_code": 1, "aggregated_output": "boom"]),
            try Self.itemCompleted(["type": "FileChange", "id": "fc1", "status": "completed",
                                    "changes": ["/repo/src/main.swift": ["type": "update", "unified_diff": diff]]]),
            try Self.itemCompleted(["type": "McpToolCall", "id": "mcp1", "server": "memroot", "tool": "search",
                                    "arguments": ["query": "auth"], "readOnlyHint": true, "status": "completed",
                                    "result": ["content": [["type": "text", "text": "found 1"]], "isError": false]]),
            try Self.itemCompleted(["type": "ImageView", "id": "img1", "path": "file:///tmp/shot.png"]),
            try Self.itemCompleted(["type": "Extension", "id": "ext1", "kind": "web.search", "query": "swift 6"]),
            try Self.itemCompleted(["type": "SubAgentActivity", "id": "sub1", "kind": "spawned", "agent_path": "/root/helper"]),
            try Self.itemCompleted(["type": "ContextCompaction", "id": "cmp1"]),
            try Self.line(["timestamp": "2026-12-17T03:00:09Z", "type": "event_msg",
                           "payload": ["type": "turn_aborted", "reason": "interrupted"]]),
            try Self.line(["timestamp": "2026-12-17T03:00:10Z", "type": "event_msg",
                           "payload": ["type": "thread_settings_applied",
                                       "thread_settings": ["model": "gpt-6.3-astra", "reasoning_effort": "high"]]]),
        ])
        // session_index.jsonl provides the thread title (latest entry wins)
        let indexPath = (root as NSString).appendingPathComponent("session_index.jsonl")
        let indexLines = [
            try Self.line(["id": id, "thread_name": "Old title"]),
            try Self.line(["id": id, "thread_name": "Codex phone chat"]),
        ].joined(separator: "\n") + "\n"
        try Data(indexLines.utf8).write(to: URL(fileURLWithPath: indexPath))

        let reader = CodexTranscript(directory: root)
        let page = try await Task.detached {
            try reader.page(ClaudeTranscriptRequest(sessionID: id)).get()
        }.value

        #expect(page.transcript == id)
        #expect(page.meta.title == "Codex phone chat")
        #expect(page.meta.model == "gpt-6.3-astra")
        #expect(page.meta.effort == "high")

        #expect(page.items.map(\.kind) == [
            "user", "thinking", "text", "tool", "tool", "tool", "tool", "tool", "tool", "tool", "compact", "interrupted",
        ])
        #expect(page.items[0].text == "hello codex")
        #expect(page.items[0].promptSource == "typed")
        #expect(page.items[1].durationMs == 2500)
        #expect(page.items[2].text == "Checking files.")

        let lsTool = page.items[3]
        #expect(lsTool.name == "Shell")
        #expect(lsTool.arg == "ls -la")
        #expect(lsTool.readOnly == true)
        #expect(lsTool.mark == "ok")
        #expect(lsTool.output == "README.md\n")

        let failTool = page.items[4]
        #expect(failTool.isError == true)
        #expect(failTool.exitCode == 1)
        #expect(failTool.mark == "exit 1")

        let editTool = page.items[5]
        #expect(editTool.name == "Edit")
        #expect(editTool.file == "/repo/src/main.swift")
        #expect(editTool.arg == "main.swift")
        #expect(editTool.mark == "+2 \u{2212}1")
        #expect(editTool.patch?.count == 1)
        #expect(editTool.patch?.first?.oldStart == 10)
        #expect(editTool.patch?.first?.newLines == 3)

        let mcpTool = page.items[6]
        #expect(mcpTool.name == "memroot__search")
        #expect(mcpTool.arg == "auth")
        #expect(mcpTool.readOnly == true)
        #expect(mcpTool.output == "found 1")

        let imgTool = page.items[7]
        #expect(imgTool.name == "Read")
        #expect(imgTool.file == "/tmp/shot.png")
        #expect(imgTool.arg == "shot.png")
        #expect(imgTool.readOnly == true)

        let webTool = page.items[8]
        #expect(webTool.name == "WebSearch")
        #expect(webTool.arg == "swift 6")
        #expect(webTool.readOnly == true)

        let subTool = page.items[9]
        #expect(subTool.name == "Agent")
        #expect(subTool.agentName == "helper")
        #expect(subTool.agentType == "spawned")
    }

    @Test func readsUserAttachedImagesAndWebSearchResults() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let id = "01a28193-d7e5-7873-b9b7-c7c7d07dd69c"
        let tinyPng = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        let hugeB64 = String(repeating: "A", count: 24000)
        _ = try Self.writeRollout(in: root, relPath: "sessions/\(id).jsonl", lines: [
            try Self.line(["timestamp": "2026-12-17T03:00:00Z", "type": "session_meta",
                           "payload": ["id": id, "cwd": "/repo/app", "source": "cli"]]),
            try Self.line(["timestamp": "2026-12-17T03:00:01Z", "type": "response_item",
                           "payload": ["type": "message", "role": "user", "content": [
                               ["type": "input_text", "text": "check shots"],
                               ["type": "input_image", "image_url": "data:image/png;base64,\(tinyPng)"],
                               ["type": "input_image", "image_url": "data:image/jpeg;base64,\(hugeB64)"],
                           ]]]),
            try Self.itemCompleted(["type": "UserMessage", "id": "u1", "content": [
                ["type": "text", "text": "check shots"],
                ["type": "local_image", "path": "shots/small.png"],
                ["type": "local_image", "path": "shots/big.jpg"],
            ]]),
            try Self.itemCompleted(["type": "Extension", "id": "ext1", "kind": "web.search", "query": "elis docs",
                                    "results": [["title": "Elis Guide", "url": "https://example.com/elis"]]]),
        ])

        let reader = CodexTranscript(directory: root)
        let page = try await Task.detached {
            try reader.page(ClaudeTranscriptRequest(sessionID: id)).get()
        }.value

        #expect(page.items.map(\.kind) == ["user", "image", "image", "tool"])
        #expect(page.items[0].text == "check shots")

        let small = page.items[1]
        #expect(small.file == "/repo/app/shots/small.png")
        #expect(small.mediaType == "image/png")
        #expect(small.data == tinyPng)
        #expect((small.bytes ?? 0) > 0)

        let big = page.items[2]
        #expect(big.file == "/repo/app/shots/big.jpg")
        #expect(big.mediaType == "image/jpeg")
        #expect(big.data == nil) // capped strips oversized inline payload while keeping file path
        #expect((big.bytes ?? 0) >= 18000)

        let web = page.items[3]
        #expect(web.name == "WebSearch")
        #expect(web.output?.contains("https://example.com/elis") == true)
    }

    // MARK: - Legacy format and forward re-emission

    @Test func legacyFormatPairsToolCallsAndReemitsOnForwardPage() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let id = "legacy-thread-1"
        let path = try Self.writeRollout(in: root, relPath: "sessions/2026/01/01/rollout-2026-01-01T00-00-00-\(id).jsonl", lines: [
            try Self.line(["timestamp": "2026-01-01T00:00:00Z", "type": "event_msg",
                           "payload": ["type": "user_message", "message": "run tests"]]),
            try Self.line(["timestamp": "2026-01-01T00:00:01Z", "type": "response_item",
                           "payload": ["type": "function_call", "call_id": "c1", "name": "shell_command",
                                       "arguments": #"{"command":"swift test"}"#]]),
        ])
        let reader = CodexTranscript(directory: root)
        let first = try await Task.detached {
            try reader.page(ClaudeTranscriptRequest(sessionID: id)).get()
        }.value

        #expect(first.items.count == 2)
        #expect(first.items[0].kind == "user")
        #expect(first.items[0].text == "run tests")
        #expect(first.items[1].kind == "tool")
        #expect(first.items[1].running == true)
        #expect(first.items[1].mark == "running")

        try Self.appendLines(to: path, lines: [
            try Self.line(["timestamp": "2026-01-01T00:00:02Z", "type": "response_item",
                           "payload": ["type": "function_call_output", "call_id": "c1",
                                       "output": "Exit code: 0\nAll passed"]]),
            try Self.line(["timestamp": "2026-01-01T00:00:03Z", "type": "event_msg",
                           "payload": ["type": "agent_message", "message": "All green."]]),
        ])

        let second = try await Task.detached {
            try reader.page(ClaudeTranscriptRequest(sessionID: id, after: first.next, held: id)).get()
        }.value

        #expect(reader.scans == 1)
        #expect(second.reset == false)
        #expect(second.items.count == 2)
        #expect(second.items[0].id == "c1")
        #expect(second.items[0].running == nil)
        #expect(second.items[0].mark == "ok")
        #expect(second.items[0].exitCode == 0)
        #expect(second.items[1].kind == "text")
        #expect(second.items[1].text == "All green.")
    }

    // MARK: - Paging, reset, and invalid IDs

    @Test func backwardAndForwardPagingWithReset() async throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let id = "page-thread-1"
        let pad = String(repeating: "x", count: 400)
        var lines: [String] = []
        for idx in 0..<8 {
            lines.append(try Self.itemCompleted(["type": "UserMessage", "id": "u\(idx)",
                                                 "content": [["type": "text", "text": "msg-\(idx)-\(pad)"]]]))
        }
        _ = try Self.writeRollout(in: root, relPath: "sessions/\(id).jsonl", lines: lines)
        let reader = CodexTranscript(directory: root)

        let tail = try await Task.detached {
            try reader.page(ClaudeTranscriptRequest(sessionID: id, maxBytes: 1200)).get()
        }.value
        #expect(!tail.items.isEmpty)
        #expect(tail.items.last?.text?.hasPrefix("msg-7-") == true)
        #expect(tail.start > 0)

        let earlier = try await Task.detached {
            try reader.page(ClaudeTranscriptRequest(sessionID: id, before: tail.start, maxBytes: 1200)).get()
        }.value
        #expect(!earlier.items.isEmpty)
        #expect(earlier.items.last!.at < tail.items.first!.at)

        let switched = try await Task.detached {
            try reader.page(ClaudeTranscriptRequest(sessionID: id, after: 0, held: "other-id", maxBytes: 1200)).get()
        }.value
        #expect(switched.reset == true)

        let bad = await Task.detached {
            reader.page(ClaudeTranscriptRequest(sessionID: "../escape"))
        }.value
        #expect(bad == .failure(.notFound))
    }

    // MARK: - CodexHome discovery

    @Test func codexHomeDirectoryAndArgvAndOpenPaths() throws {
        #expect(CodexHome.directory(environment: ["CODEX_HOME": "/custom/codex"], home: "/home/u") == "/custom/codex")
        #expect(CodexHome.directory(environment: ["CODEX_HOME": "relative"], home: "/home/u") == "/home/u/.codex")
        #expect(CodexHome.directory(environment: [:], home: "/home/u") == "/home/u/.codex")

        let uuid = "01a280ee-94ea-7322-bf69-845425c9a810"
        #expect(CodexHome.sessionID(argv: ["codex", "resume", uuid]) == uuid)
        #expect(CodexHome.sessionID(argv: ["codex", "-m", "o3", "resume", "-C", "/repo", uuid]) == uuid)
        #expect(CodexHome.sessionID(argv: ["codex", "resume", "--last"]) == nil)
        #expect(CodexHome.sessionID(argv: ["codex"]) == nil)

        let dir = "/home/u/.codex"
        let lockPath = "\(dir)/thread-writer-locks/\(uuid).lock"
        let rolloutPath = "\(dir)/sessions/2026/12/17/rollout-2026-12-17T00-17-29-01a28132-d614-7731-adc2-74d196575662.jsonl"
        #expect(CodexHome.sessionID(openPaths: [lockPath], directory: dir) == uuid)
        // rollout file wins over lock file when both are open
        #expect(CodexHome.sessionID(openPaths: [lockPath, rolloutPath], directory: dir) == "01a28132-d614-7731-adc2-74d196575662")
    }

    @Test func codexHomeDaemonFallbackMatchesCwdAndSkipsSubagentsAndExec() throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let mainID = "01a280ee-94ea-7322-bf69-845425c9a810"
        let subID = "01a28132-d614-7731-adc2-74d196575662"
        let execID = "01a28193-d7e5-7873-b9b7-c7c7d07dd69b"

        let mainPath = try Self.writeRollout(in: root, relPath: "sessions/2026/12/17/rollout-2026-12-17T00-17-29-\(mainID).jsonl", lines: [
            try Self.line(["type": "session_meta", "payload": ["id": mainID, "cwd": "/repo/app", "source": "cli"]]),
        ])
        let subPath = try Self.writeRollout(in: root, relPath: "sessions/2026/12/17/rollout-2026-12-17T01-32-02-\(subID).jsonl", lines: [
            try Self.line(["type": "session_meta",
                           "payload": ["id": subID, "cwd": "/repo/app", "parent_thread_id": mainID,
                                       "source": ["subagent": ["thread_spawn": ["parent_thread_id": mainID]]]]]),
        ])
        let execPath = try Self.writeRollout(in: root, relPath: "sessions/2026/12/17/rollout-2026-12-17T03-17-59-\(execID).jsonl", lines: [
            try Self.line(["type": "session_meta", "payload": ["id": execID, "cwd": "/repo/app", "source": "exec"]]),
        ])

        // Make subagent and exec newer so only filtering keeps mainID winning
        let future = Date().addingTimeInterval(60)
        try FileManager.default.setAttributes([.modificationDate: future], ofItemAtPath: subPath)
        try FileManager.default.setAttributes([.modificationDate: future], ofItemAtPath: execPath)

        #expect(CodexHome.daemonSessionID(openPaths: [mainPath, subPath, execPath], directory: root, cwd: "/repo/app/") == mainID)
        #expect(CodexHome.daemonSessionID(openPaths: [mainPath, subPath, execPath], directory: root, cwd: "/other") == nil)

        // daemon.pid parsing (JSON and plain text)
        let daemonDir = (root as NSString).appendingPathComponent("app-server-daemon")
        try FileManager.default.createDirectory(atPath: daemonDir, withIntermediateDirectories: true)
        let pidFile = (daemonDir as NSString).appendingPathComponent("daemon.pid")
        try Data(#"{"pid":77475,"processStartTime":"Thu"}"#.utf8).write(to: URL(fileURLWithPath: pidFile))
        #expect(CodexHome.daemonPID(in: root) == 77475)
        try Data("12345\n".utf8).write(to: URL(fileURLWithPath: pidFile))
        #expect(CodexHome.daemonPID(in: root) == 12345)
    }

    @Test func codexHomeReadsLockFileHeldByCurrentProcess() throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: root) }
        #expect(CodexHome.sessionID(pid: getpid(), directory: root) == nil)
        let locksDir = (root as NSString).appendingPathComponent("thread-writer-locks")
        try FileManager.default.createDirectory(atPath: locksDir, withIntermediateDirectories: true)
        let lockPath = (locksDir as NSString).appendingPathComponent("01a280ee-94ea-7322-bf69-845425c9a810.lock")
        _ = FileManager.default.createFile(atPath: lockPath, contents: nil)
        let handle = try #require(FileHandle(forReadingAtPath: lockPath))
        defer { try? handle.close() }

        #expect(CodexHome.sessionID(pid: getpid(), directory: root) == "01a280ee-94ea-7322-bf69-845425c9a810")
    }

    @Test func codexHomeDisambiguatesSiblingDaemonSessionsAndPreventsHijack() throws {
        let base = Date(timeIntervalSince1970: 1_798_678_946)
        let r1 = CodexHome.DaemonRollout(
            id: "01a2c99e-a44b-7c22-8170-ac632bb994ff",
            path: "/codex/sessions/2026/12/31/r1.jsonl",
            cwd: "/repo/app",
            createdAt: base,
            modifiedAt: base.addingTimeInterval(300)
        )
        let r2 = CodexHome.DaemonRollout(
            id: "01a2c9a1-ca67-7843-b761-965d055a64fe",
            path: "/codex/sessions/2026/12/31/r2.jsonl",
            cwd: "/repo/app",
            createdAt: base.addingTimeInterval(200),
            modifiedAt: base.addingTimeInterval(900)
        )
        let rollouts = [r1, r2]

        // Session 1 matches r1 by startup time even though r2 has a newer mtime.
        let anchor1 = CodexHome.ProcessAnchor(startedAt: base.addingTimeInterval(-0.03), fromTuiLog: true, lastOutputAt: nil, isResume: false)
        let anchor2 = CodexHome.ProcessAnchor(startedAt: base.addingTimeInterval(199.98), fromTuiLog: true, lastOutputAt: nil, isResume: false)
        #expect(CodexHome.daemonSessionID(rollouts: rollouts, cwd: "/repo/app", anchor: anchor1, claimed: [], allowFallback: false) == r1.id)
        #expect(CodexHome.daemonSessionID(rollouts: rollouts, cwd: "/repo/app", anchor: anchor2, claimed: [], allowFallback: false) == r2.id)

        // Brand-new session before its first prompt has no matching rollout and must not hijack r1 or r2.
        let freshAnchor = CodexHome.ProcessAnchor(startedAt: base.addingTimeInterval(1200), fromTuiLog: true, lastOutputAt: nil, isResume: false)
        #expect(CodexHome.daemonSessionID(rollouts: rollouts, cwd: "/repo/app", anchor: freshAnchor, claimed: [], allowFallback: false) == nil)
        #expect(CodexHome.daemonSessionID(rollouts: rollouts, cwd: "/repo/app", anchor: freshAnchor, claimed: [], allowFallback: true) == nil)

        // Process start-time fallback (without TUI log) still matches within the wider 30s window.
        let procAnchor1 = CodexHome.ProcessAnchor(startedAt: base.addingTimeInterval(-1.2), fromTuiLog: false, lastOutputAt: nil, isResume: false)
        #expect(CodexHome.daemonSessionID(rollouts: rollouts, cwd: "/repo/app", anchor: procAnchor1, claimed: [], allowFallback: false) == r1.id)

        // `codex resume --last` skips pass 1 and claims the unclaimed rollout in pass 2.
        let resumeAnchor = CodexHome.ProcessAnchor(startedAt: base.addingTimeInterval(1200), fromTuiLog: true, lastOutputAt: nil, isResume: true)
        #expect(CodexHome.daemonSessionID(rollouts: rollouts, cwd: "/repo/app", anchor: resumeAnchor, claimed: [r2.id], allowFallback: false) == nil)
        #expect(CodexHome.daemonSessionID(rollouts: rollouts, cwd: "/repo/app", anchor: resumeAnchor, claimed: [r2.id], allowFallback: true) == r1.id)

        // Switch-away (`/new` or `/resume`): output timestamp past startup rollout's mtime switches to the active rollout.
        let switchedAnchor = CodexHome.ProcessAnchor(
            startedAt: base.addingTimeInterval(-0.03),
            fromTuiLog: true,
            lastOutputAt: base.addingTimeInterval(899.98),
            isResume: false
        )
        #expect(CodexHome.daemonSessionID(rollouts: rollouts, cwd: "/repo/app", anchor: switchedAnchor, claimed: [], allowFallback: false) == r2.id)

        // Mid-tool-call (rollout mtime newer than last TUI delta) stays on the startup rollout.
        let toolCallAnchor = CodexHome.ProcessAnchor(
            startedAt: base.addingTimeInterval(-0.03),
            fromTuiLog: true,
            lastOutputAt: base.addingTimeInterval(250),
            isResume: false
        )
        #expect(CodexHome.daemonSessionID(rollouts: rollouts, cwd: "/repo/app", anchor: toolCallAnchor, claimed: [], allowFallback: false) == r1.id)
    }

    @Test func codexHomeParsesTuiLogTimestampsAndIsoAndUuidV7() throws {
        let root = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let tuiDir = (root as NSString).appendingPathComponent("log/tui")
        try FileManager.default.createDirectory(atPath: tuiDir, withIntermediateDirectories: true)
        let logPath = (tuiDir as NSString).appendingPathComponent("550653b9-78d5-433a-97e9-048fb6d7edb1.1.log")
        let logText = [
            "2026-12-31T01:02:26.862860Z DEBUG connected app-server platform",
            "2026-12-31T01:04:35.909275Z TRACE push_delta: \"hi\"",
            "2026-12-31T01:09:37.351129Z DEBUG ConsolidateAgentMessage: replacing cells [54..63]",
            "2026-12-31T01:10:00.000000Z INFO unrelated line",
        ].joined(separator: "\n") + "\n"
        try Data(logText.utf8).write(to: URL(fileURLWithPath: logPath))

        let info = CodexHome.tuiLogInfo(openPaths: [logPath], directory: root)
        #expect(info.startedAt == CodexHome.parseISO8601("2026-12-31T01:02:26.862860Z"))
        #expect(info.lastOutputAt == CodexHome.parseISO8601("2026-12-31T01:09:37.351129Z"))

        #expect(CodexHome.parseISO8601("2026-12-31T01:02:26Z") == Date(timeIntervalSince1970: 1_798_678_946))
        #expect(CodexHome.parseISO8601("2026-12-31T03:02:26.500+02:00") == Date(timeIntervalSince1970: 1_798_678_946.5))
        #expect(CodexHome.parseISO8601("2026-12-30T20:02:26-0500") == Date(timeIntervalSince1970: 1_798_678_946))
        #expect(CodexHome.parseISO8601("not-a-timestamp") == nil)

        #expect(CodexHome.uuidV7Date("01a2c99e-a44b-7c22-8170-ac632bb994ff") == Date(timeIntervalSince1970: 1_798_678_946.891))
        #expect(CodexHome.uuidV7Date("550653b9-78d5-433a-97e9-048fb6d7edb1") == nil)

        #expect(CodexHome.isResumeArgv(["codex", "resume"]))
        #expect(CodexHome.isResumeArgv(["codex", "-m", "o3", "resume", "--last"]))
        #expect(!CodexHome.isResumeArgv(["codex"]))
        #expect(!CodexHome.isResumeArgv(["codex", "--", "resume"]))
    }
}
