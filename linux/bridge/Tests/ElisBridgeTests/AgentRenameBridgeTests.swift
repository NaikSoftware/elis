import ElisBridge
import Foundation
import Testing

private func call(_ pointer: UnsafeMutablePointer<CChar>?) -> [String: Any] {
    guard let pointer else { return [:] }
    defer { free(pointer) }
    return (try? JSONSerialization.jsonObject(with: Data(String(cString: pointer).utf8))) as? [String: Any] ?? [:]
}

private func rename(_ input: [String: Any]) -> [String: Any] {
    let data = (try? JSONSerialization.data(withJSONObject: input)) ?? Data("{}".utf8)
    return call(elisAgentRename(String(decoding: data, as: UTF8.self)))
}

@Suite struct AgentRenameBridgeTests {
    @Test func runningAgentGetsSanitizedSlashRename() {
        let reply = rename(["agent": "claude", "agentPane": "right", "status": "completed", "currentName": "", "name": "  fix auth\nrm -rf / "])
        #expect(reply["changed"] as? Bool == true)
        #expect(reply["name"] as? String == "fix authrm -rf /")
        #expect(reply["pane"] as? String == "right")
        #expect(reply["text"] as? String == "/rename fix authrm -rf /\n")
    }

    @Test func unchangedBlankBlockedAndPageSkipMirroring() {
        let same = rename(["agent": "claude", "agentPane": "left", "status": "idle", "currentName": "api", "name": "  api  "])
        #expect(same["changed"] as? Bool == false)
        #expect(same["text"] == nil)

        let cleared = rename(["agent": "claude", "agentPane": "left", "status": "idle", "currentName": "api", "name": "   "])
        #expect(cleared["changed"] as? Bool == true)
        #expect(cleared["name"] == nil)
        #expect(cleared["text"] == nil)

        let blocked = rename(["agent": "antigravity", "agentPane": "left", "status": "blocked", "currentName": "", "name": "work"])
        #expect(blocked["changed"] as? Bool == true)
        #expect(blocked["name"] as? String == "work")
        #expect(blocked["text"] == nil)

        let page = rename(["agent": "claude", "agentPane": "left", "status": "idle", "page": true, "currentName": "", "name": "docs"])
        #expect(page["changed"] as? Bool == true)
        #expect(page["name"] as? String == "docs")
        #expect(page["text"] == nil)
    }
}
