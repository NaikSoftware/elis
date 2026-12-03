import Foundation
import Testing
import ElisCore
@testable import elisctlKit

@Suite(.outsidePane)
struct SessionViewCommandsTests {
    private func request(_ argv: [String]) throws -> ControlRequest {
        let command = try #require(try Elisctl.parseAsRoot(argv) as? any RequestCommand)
        return try command.makeRequest()
    }

    @Test func sessionViewCarriesModeAndPane() throws {
        #expect(try request(["session", "view", "canvas", "--pane", "right", "--target", "s1"])
                == ControlRequest(cmd: .sessionView, target: "s1", args: ControlArgs(mode: "canvas", pane: "right")))
        #expect(throws: (any Error).self) { try request(["session", "view", "canvas", "--level", "overview"]) }
    }

    @Test func sessionViewDefaultsToAToggleOfTheActiveSession() throws {
        #expect(try request(["session", "view"]) == ControlRequest(cmd: .sessionView, target: "active", args: ControlArgs(mode: "toggle")))
        #expect(try request(["session", "view", "--pane-id", "tok"])
                == ControlRequest(cmd: .sessionView, target: "active", args: ControlArgs(mode: "toggle", paneID: "tok")))
    }

    @Test func sessionViewHelpHasNoLevel() {
        #expect(!Session.ViewMode.helpMessage(columns: 200).contains("--level"))
    }

    @Test func sessionViewRejectsAnUnknownPane() {
        #expect(throws: (any Error).self) { try Elisctl.parseAsRoot(["session", "view", "--pane", "middle"]) }
    }

    @Test func theHumanTreeTagsACanvasSession() throws {
        let data = Data(#"{"id":"s","name":"agent","cwd":"/a","active":true,"split":false,"overlay":false,"scratch":false,"flagged":false,"canvas":{"pane":"left"}}"#.utf8)
        let session = try JSONDecoder().decode(ControlSessionNode.self, from: data)
        let tree = ControlTree(workspaces: [ControlWorkspaceNode(id: "w", name: "work", active: true, sessions: [session])])
        #expect(SocketClient.formatResponse(ControlResponse(ok: true, result: ControlResult(tree: tree)))
                == "* work  [w]\n  * agent (canvas left)  [s]  /a")
    }
}
