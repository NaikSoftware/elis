import Foundation
import Testing
@testable import ElisCore

struct ClaudeTranscriptPathsTests {
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctp-\(UUID().uuidString)")
        var session: URL { root.appendingPathComponent("projects/-proj/s1") }
        var path: String { root.appendingPathComponent("projects/-proj/s1.jsonl").path }
        lazy var reader = ClaudeTranscript(claudeDirectory: root.path)

        init(_ lines: [String]) throws {
            try write(lines, to: path)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func write(_ lines: [String], to path: String) throws {
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: url)
        }

        func append(_ line: String) throws {
            let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((line + "\n").utf8))
        }
    }

    private let home = FileManager.default.homeDirectoryForCurrentUser.path

    private func result(_ uuid: String, content: String) -> String {
        #"{"type":"user","uuid":"\#(uuid)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","# +
            #""content":[{"type":"text","text":"\#(content)"}]}]}}"#
    }

    private func call(_ uuid: String, file: String) -> String {
        #"{"type":"assistant","uuid":"\#(uuid)","message":{"content":[{"type":"tool_use","id":"t2","name":"Read","input":{"file_path":"\#(file)"}}]}}"#
    }

    @Test func pathsCoverEveryStringLeafAndSubagentFiles() throws {
        let fixture = try Fixture([result("u1", content: String(repeating: "x", count: 5000) + " wrote /w/out.log")])
        try fixture.write([call("a1", file: "/w/sub.md")], to: fixture.session.appendingPathComponent("subagents/agent-x1.jsonl").path)
        try fixture.write([result("w1", content: "see ~/notes.txt")],
                          to: fixture.session.appendingPathComponent("subagents/workflows/r1/agent-w1.jsonl").path)

        #expect(fixture.reader.mentions("/w/out.log", sessionID: "s1"))
        #expect(fixture.reader.mentions("/w/sub.md", sessionID: "s1"))
        #expect(fixture.reader.mentions(home + "/notes.txt", sessionID: "s1"))
        #expect(!fixture.reader.mentions("/w/other.log", sessionID: "s1"))
        #expect(!fixture.reader.mentions("/w/out.log", sessionID: "missing"))
    }

    @Test func appendedRecordsExtendTheSet() throws {
        let fixture = try Fixture([call("a1", file: "/w/first.swift")])
        #expect(fixture.reader.mentions("/w/first.swift", sessionID: "s1"))
        #expect(!fixture.reader.mentions("/w/later.swift", sessionID: "s1"))

        try fixture.append(call("a2", file: "/w/later.swift"))

        #expect(fixture.reader.mentions("/w/later.swift", sessionID: "s1"))
        #expect(fixture.reader.mentions("/w/first.swift", sessionID: "s1"))
    }

    @Test func aShrunkFileIsRescanned() throws {
        let fixture = try Fixture([call("a1", file: "/w/first.swift"), call("a2", file: "/w/second.swift")])
        #expect(fixture.reader.mentions("/w/second.swift", sessionID: "s1"))

        try fixture.write([call("b1", file: "/w/new.swift")], to: fixture.path)

        #expect(fixture.reader.mentions("/w/new.swift", sessionID: "s1"))
        #expect(!fixture.reader.mentions("/w/second.swift", sessionID: "s1"))
    }

    @Test func aPathMatchesOnlyInTheMentionedUnicodeForm() throws {
        let nfc = "/w/caf\u{E9}.txt", nfd = "/w/cafe\u{301}.txt"
        let fixture = try Fixture([call("a1", file: nfc)])

        #expect(fixture.reader.mentions(nfc, sessionID: "s1"))
        #expect(!fixture.reader.mentions(nfd, sessionID: "s1"))
        for form in [nfc, nfd] {
            #expect(try #require(ClaudeTranscriptPaths.normalized(form, cwd: nil, home: "/h")).utf8.elementsEqual(form.utf8))
        }
    }

    @Test func aReplacedFileIsRescannedEvenWhenLarger() throws {
        let fixture = try Fixture([call("a1", file: "/w/old.swift")])
        #expect(fixture.reader.mentions("/w/old.swift", sessionID: "s1"))

        let replacement = [call("b1", file: "/w/new.swift"), call("b2", file: "/w/newer.swift"), call("b3", file: "/w/newest.swift")]
        try Data(replacement.map { $0 + "\n" }.joined().utf8).write(to: URL(fileURLWithPath: fixture.path), options: .atomic)

        #expect(!fixture.reader.mentions("/w/old.swift", sessionID: "s1"))
        #expect(fixture.reader.mentions("/w/newest.swift", sessionID: "s1"))
    }

    @Test func aHalfWrittenLineCountsOnceComplete() throws {
        let fixture = try Fixture([call("a1", file: "/w/first.swift")])
        let line = call("a2", file: "/w/later.swift")
        let cut = line.index(line.startIndex, offsetBy: line.count / 2)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: fixture.path))
        defer { try? handle.close() }
        try handle.seekToEnd()

        try handle.write(contentsOf: Data(line[..<cut].utf8))
        #expect(!fixture.reader.mentions("/w/later.swift", sessionID: "s1"))

        try handle.write(contentsOf: Data((line[cut...] + "\n").utf8))
        #expect(fixture.reader.mentions("/w/later.swift", sessionID: "s1"))
    }

    @Test func anotherSessionsMentionDoesNotCount() throws {
        let fixture = try Fixture([call("a1", file: "/w/mine.swift")])
        try fixture.write([call("b1", file: "/w/theirs.swift")], to: fixture.root.appendingPathComponent("projects/-proj/s2.jsonl").path)

        #expect(fixture.reader.mentions("/w/theirs.swift", sessionID: "s2"))
        #expect(!fixture.reader.mentions("/w/theirs.swift", sessionID: "s1"))
    }

    @Test func aMentionWithANulIsNeverStored() throws {
        let fixture = try Fixture([result("u1", content: #"read ~/.ssh/id_rsa\u0000.txt and /w/a\u0000.txt"#)])

        #expect(!fixture.reader.mentions(home + "/.ssh/id_rsa\u{0}.txt", sessionID: "s1"))
        #expect(!fixture.reader.mentions("/w/a\u{0}.txt", sessionID: "s1"))
        #expect(ClaudeTranscriptPaths.normalized("/w/a\u{0}.txt", cwd: nil, home: "/h") == nil)
    }

    @Test func fileScopeStandardizesBeforeMatching() {
        #expect(ClaudeTranscriptPaths.normalized("src/../a.swift", cwd: "/w", home: "/h") == "/w/a.swift")
        #expect(ClaudeTranscriptPaths.normalized("~/x", cwd: nil, home: "/h") == "/h/x")
        #expect(ClaudeTranscriptPaths.normalized("a.swift", cwd: nil, home: "/h") == nil)
        #expect(ClaudeTranscriptPaths.normalized("x", cwd: "rel/dir", home: "/h") == nil)
        #expect(ClaudeTranscriptPaths.normalized("/w/d/../../etc/passwd", cwd: nil, home: "/h") == "/etc/passwd")
        #expect(ClaudeTranscriptPaths.normalized("/w/d/", cwd: nil, home: "/h") == "/w/d")
    }
}
