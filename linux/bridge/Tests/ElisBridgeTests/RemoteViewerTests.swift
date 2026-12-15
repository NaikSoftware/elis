@testable import ElisBridge
import ElisCore
import Foundation
import Testing

private func read(_ pointer: UnsafeMutablePointer<CChar>?) throws -> [String: Any] {
    defer { free(pointer) }
    let data = Data(String(cString: try #require(pointer)).utf8)
    return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func encoded(_ args: [String: Any]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
}

@Suite struct RemoteViewerTests {
    @Test func commandsAndConfig() throws {
        let hosts = try read(elisRemoteHosts("# list\nlab My host\nlab\n-oProxy\n"))["hosts"] as? [[String: String]]
        #expect(hosts == [["host": "lab", "label": "My host"]])
        let tree = try read(elisRemoteCommand(#"{"host":"lab"}"#))
        #expect(try tree["argv"] as? [String] == RemoteSession.treeCommand(host: "lab"))
        let probe = try read(elisRemoteCommand(#"{"host":"lab","probe":true}"#))
        #expect(try probe["argv"] as? [String] == RemoteSession.probeCommand(host: "lab"))
        #expect(try read(elisRemoteCommand(#"{"host":"-o"}"#))["error"] as? String == "invalid host")
        #expect(try read(elisRemoteCommand(#"{"host":"lab","target":"a b"}"#))["error"] as? String == "invalid remote session")
        #expect(elisRemoteDelay(1) == 1)
        #expect(elisRemoteDelay(100) == 300)
    }

    @Test func discovery() throws {
        let daemon = ZmxSupport.daemonName(for: UUID())
        func decode(_ roles: [String], _ status: Int = 0, _ target: String? = "s") throws -> [String: Any] {
            let row: [String: Any] = ["id": "s", "name": "shell", "windowID": "a", "windowName": "A",
                                      "workspaceID": "b", "workspaceName": "B", "cwd": "/", "splitAxis": "horizontal",
                                      "panes": roles.map { ["pane": $0, "daemon": daemon] }]
            let remote: [String: Any] = ["host": "other", "sessions": [row],
                                         "endpoint": ["executable": "/zmx", "socketDirectory": "/tmp/z"]]
            var args: [String: Any] = ["host": "lab", "status": status, "stderr": " failed ",
                                       "stdout": try encoded(["ok": true, "result": ["remote": remote]])]
            args["target"] = target
            return try read(elisRemoteDecode(encoded(args)))
        }
        let result = try decode(["left"], 0, nil)["result"] as? [String: Any]
        #expect((result?["remote"] as? [String: Any])?["host"] as? String == "lab")
        #expect(try decode(["left"], 1)["error"] as? String == "failed")
        #expect(try decode(["left"], 0, "gone")["error"] as? String == "no attachable session gone on lab")
        for roles in [["left", "top"], ["right"], [], ["left", "bad"]] {
            #expect(try decode(roles)["error"] as? String == "lab reported panes Elis cannot address")
        }
        let binding = try decode(["bottom", "top"])["binding"] as? [String: Any]
        #expect(binding?["axis"] as? String == "horizontal")
        #expect(binding?["daemons"] as? [String: String] == ["left": daemon, "right": daemon])
        let refused = try encoded(["host": "lab", "status": 1, "stdout": #"{"ok":false,"error":"refused"}"#])
        #expect(try read(elisRemoteDecode(refused))["error"] as? String == "refused")
    }

    @Test func localLeadAndLostNonce() throws {
        let pane = UUID()
        let args = try encoded(["pane": pane.uuidString, "role": "left", "name": "work", "host": "lab",
                                "daemon": ZmxSupport.daemonName(for: UUID()),
                                "endpoint": ["executable": "/zmx", "socketDirectory": "/tmp/z"]])
        let command = try #require(read(elisRemoteAttach(args))["command"] as? String)
        let lead = try #require(leads.withLock { $0[pane]?.attachment })
        #expect(command.contains(lead.nonce))
        #expect(command.contains("ZMX_MANAGED_CLAIM=1"))
        func lost(_ nonce: String) throws -> Bool {
            let report = try encoded(["pane": pane.uuidString, "title": "elis-remote;\(nonce):lost"])
            return try read(elisRemoteLost(report))["lost"] as? Bool == true
        }
        #expect(try !lost("stale"))
        #expect(try lost(lead.nonce))
        #expect(try !lost(lead.nonce))
    }
}
