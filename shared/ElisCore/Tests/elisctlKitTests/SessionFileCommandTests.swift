import ArgumentParser
import Testing
import ElisCore
@testable import elisctlKit

@Suite(.outsidePane)
struct SessionFileCommandTests {
    private func request(_ argv: [String]) throws -> ControlRequest {
        let command = try #require(try Elisctl.parseAsRoot(argv) as? any RequestCommand)
        return try command.makeRequest()
    }

    @Test func fileBuildsRequest() throws {
        var args = ControlArgs(pane: "right")
        args.path = "-odd.txt"
        args.maxBytes = 4096
        #expect(try request(["session", "file", "--pane", "right", "--max-bytes", "4096", "--", "-odd.txt"])
                == ControlRequest(cmd: .sessionFile, target: "active", args: args))
    }

    @MainActor @Test func fileForwardWordsParse() throws {
        var args = ControlArgs(paneID: "-p")
        args.path = "-a.txt"
        args.maxBytes = 9
        let arguments = try ControlDispatcher.fileArguments(args).get()
        // controlCommand's tail: `--json`, then `--` and the operands
        #expect(try request(FileForward.words(session: "s1", paneID: "-p", pane: nil, arguments: arguments) + ["--json", "--", "-a.txt"])
                == ControlRequest(cmd: .sessionFile, target: "s1", args: args))

        var plain = ControlArgs(pane: "right")
        plain.path = "/a.txt"
        let words = FileForward.words(session: "s1", paneID: nil, pane: .right, arguments: try ControlDispatcher.fileArguments(plain).get())
        #expect(try request(words + ["--json", "--", "/a.txt"]) == ControlRequest(cmd: .sessionFile, target: "s1", args: plain))
    }

    @Test func humanOutputPrintsTextOrKind() {
        var result = ControlResult()
        result.file = ControlFileRead(path: "/a.txt", size: 2, mimeType: "text/plain", text: "hi")
        #expect(SocketClient.formatResponse(ControlResponse(ok: true, result: result)) == "hi")

        result.file?.truncated = true
        #expect(SocketClient.formatResponse(ControlResponse(ok: true, result: result)) == "hi\n(truncated)")

        result.file = ControlFileRead(path: "/a.png", size: 12, mimeType: "image/png", truncated: true)
        #expect(SocketClient.formatResponse(ControlResponse(ok: true, result: result)) == "image/png 12 bytes (truncated)")

        result.file = ControlFileRead(path: "/a.bin", size: 3, mimeType: "application/octet-stream")
        #expect(SocketClient.formatResponse(ControlResponse(ok: true, result: result)) == "application/octet-stream 3 bytes")
    }
}
