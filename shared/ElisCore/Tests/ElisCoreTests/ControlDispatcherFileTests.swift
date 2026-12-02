import Foundation
import Testing
@testable import ElisCore

@MainActor
struct ControlDispatcherFileTests {
    private final class Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cdf-\(UUID().uuidString)")
        var work: String { root.appendingPathComponent("w").path }

        /// The transcript mentions what `mentioned` lists for this fixture's work directory.
        init(mentioning mentioned: (String) -> [String] = { _ in [] }) throws {
            try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
            let transcript = root.appendingPathComponent("projects/-proj/c1.jsonl")
            try FileManager.default.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
            let line = #"{"type":"user","uuid":"u1","message":{"role":"user","content":"look at \#(mentioned(work).joined(separator: " "))"}}"#
            try Data((line + "\n").utf8).write(to: transcript)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func file(_ name: String, _ text: String) throws {
            try Data(text.utf8).write(to: URL(fileURLWithPath: "\(work)/\(name)"))
        }

        func lookup(cwd: String? = nil, agent: SessionLauncher = .claude) -> ControlTranscriptLookup {
            .source(ControlTranscriptSource(claudeSessionID: "c1", pane: .left, claudeDirectory: root.path, agent: agent, cwd: cwd))
        }
    }

    private func dispatch(_ args: ControlArgs?, _ lookup: ControlTranscriptLookup? = nil) async -> ControlResponse? {
        let actions = MockControlActions()
        if let lookup { actions.nextTranscriptLookup = lookup }
        return await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionFile, target: "s", args: args))
    }

    private func args(_ path: String?, maxBytes: Int? = nil, pane: String? = nil) -> ControlArgs {
        var args = ControlArgs(pane: pane)
        args.path = path
        args.maxBytes = maxBytes
        return args
    }

    @Test func mentionedFileIsRead() async throws {
        let fixture = try Fixture { ["\($0)/a.txt"] }
        try fixture.file("a.txt", "hi")

        let reply = await dispatch(args(fixture.work + "/a.txt"), fixture.lookup())

        #expect(reply?.ok == true)
        #expect(reply?.result?.file?.text == "hi")
        #expect(reply?.result?.file?.path == fixture.work + "/a.txt")
    }

    @Test func unmentionedPathIsRefused() async throws {
        let fixture = try Fixture()
        #expect(await dispatch(args("/etc/hosts"), fixture.lookup())?.error == "path is not in this session's transcript")
    }

    @Test func refusalComesBeforeAnyFileAccess() async throws {
        let fixture = try Fixture()
        #expect(await dispatch(args(fixture.work + "/missing.txt"), fixture.lookup())?.error == "path is not in this session's transcript")
    }

    @Test func anotherUnicodeFormOfAMentionIsRefused() async throws {
        let fixture = try Fixture { ["\($0)/caf\u{E9}.txt"] }
        try fixture.file("caf\u{E9}.txt", "nfc")

        #expect(await dispatch(args(fixture.work + "/caf\u{E9}.txt"), fixture.lookup())?.result?.file?.text == "nfc")
        #expect(await dispatch(args(fixture.work + "/cafe\u{301}.txt"), fixture.lookup())?.error == "path is not in this session's transcript")
    }

    @Test func aMentionWithANulIsRefusedBeforeOpen() async throws {
        let fixture = try Fixture { [#"\#($0)/a\u0000.txt"#] }
        try fixture.file("a", "secret")

        #expect(await dispatch(args(fixture.work + "/a\u{0}.txt"), fixture.lookup())?.error == "path is not in this session's transcript")
    }

    @Test func relativePathResolvesAgainstTheSourceCwd() async throws {
        let fixture = try Fixture { ["\($0)/a.txt"] }
        try fixture.file("a.txt", "rel")

        let reply = await dispatch(args("x/../a.txt"), fixture.lookup(cwd: fixture.work))

        #expect(reply?.result?.file?.text == "rel")
        #expect(reply?.result?.file?.path == fixture.work + "/a.txt")
        #expect(await dispatch(args("a.txt"), fixture.lookup())?.error == "path is not in this session's transcript")
    }

    @Test func argumentChecks() async {
        #expect(await dispatch(nil)?.error == "session.file needs a path")
        #expect(await dispatch(args(""))?.error == "session.file needs a path")
        #expect(await dispatch(args("/a.txt", maxBytes: 0))?.error == "max-bytes must be greater than 0")
        #expect(await dispatch(args("/a.txt", pane: "scratch"))?.error == "session.file reads --pane left or right")
    }

    @Test func antigravityHasNoAdapter() async throws {
        let fixture = try Fixture()
        #expect(await dispatch(args("/a.txt"), fixture.lookup(agent: .antigravity))?.error == "no adapter")
    }

    @Test func defaultLookupIsTooOldForSessionFile() async {
        #expect(await dispatch(args("/a.txt"))?.error == "the Elis on this host is too old for session.file")
    }

    @Test func lookupRefusalPassesThrough() async {
        #expect(await dispatch(args("/a.txt"), .refused(ControlResponse(ok: false, error: "unknown pane id: p")))?.error == "unknown pane id: p")
    }

    @Test func pageRowRefusesFile() {
        let request = ControlRequest(cmd: .sessionFile, target: "s", args: args("/a.txt"))
        #expect(PageSessionRefusal.refusal(request) { _, _ in true }?.error == "session.file: not available on a page session")
    }

    @Test func fileResultRoundTripsAndOmitsNil() throws {
        var result = ControlResult()
        result.file = ControlFileRead(path: "/a.txt", size: 2, mimeType: "text/plain", text: "hi")

        let data = try JSONEncoder().encode(result)

        #expect(try JSONDecoder().decode(ControlResult.self, from: data).file == result.file)
        let json = String(decoding: data, as: UTF8.self)
        for key in ["data", "truncated"] { #expect(!json.contains("\"\(key)\""), "\(key)") }
        #expect(Command.sessionFile.rawValue == "session.file")
    }
}
