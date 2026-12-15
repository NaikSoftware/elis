@testable import ElisBridge
import ElisCore
import Foundation
import Testing

private func call(_ result: UnsafeMutablePointer<CChar>?) -> ControlResponse {
    defer { free(result) }
    return try! JSONDecoder().decode(ControlResponse.self, from: Data(String(cString: result!).utf8))
}

private func json(_ value: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self)
}

private let left = "11111111-1111-4111-8111-111111111111"
private let right = "22222222-2222-4222-8222-222222222222"
private let lone = "33333333-3333-4333-8333-333333333333"

private func daemon(_ pane: String) -> String { ZmxSupport.daemonName(for: UUID(uuidString: pane)!) }

// the Qt tree's own spelling: 12-hex ids, `customName` a flag, `parent` "" at top level, no `scratch` or `overlay`
private func session(_ id: String, name: String, split: Bool, parent: String = "", backed: Bool = true) -> [String: Any] {
    ["id": id, "name": name, "customName": false, "cwd": "/home/u", "status": "idle", "blink": false, "flagged": false,
     "agent": "", "title": "", "active": false, "hasSplit": split, "split": split, "splitAxis": "vertical", "splitRatio": 0.5,
     "unseen": 0, "parent": parent, "fontSize": 0, "splitFontSize": 0, "backedByZmx": backed]
}

private func claim(_ pane: String, _ role: String, session: String) -> [String: Any] {
    ["pane": pane, "role": role, "sessionID": session, "sessionName": "s", "workspaceID": "0a0b0c0d0e0f", "workspaceName": "main",
     "windowID": "9db1609284c0", "windowName": "window 1", "windowState": "open"]
}

private func args(list: String?, sessions: [[String: Any]]) -> [String: Any] {
    var out: [String: Any] = [
        "zmx": "/usr/libexec/elis/zmx", "stateDir": "/tmp/eo", "runtimeDir": "/run/user/1000", "complete": true,
        "restore": ["configured": "live", "requestedAtLaunch": "live", "active": "live"],
        "claims": [claim(left, "left", session: "aaaaaaaaaaaa"), claim(right, "right", session: "aaaaaaaaaaaa"),
                   claim(lone, "left", session: "bbbbbbbbbbbb")],
        "windows": [["id": "9db1609284c0", "name": "window 1",
                     "tree": ["workspaces": [["id": "0a0b0c0d0e0f", "name": "main", "active": true, "sessions": sessions]]]]],
    ]
    if let list { out["list"] = list }
    return out
}

private func listing(_ panes: [String]) -> String {
    panes.map { "name=\(daemon($0))\tpid=4\tclients=1\tcreated=1700000000\tstart_dir=/home/u\n" }.joined()
}

@Suite struct RemoteOriginTests {
    @Test func theTreeListsEveryLiveSessionWithItsSplitAndQtIds() throws {
        let sessions = [session("aaaaaaaaaaaa", name: "work", split: true), session("bbbbbbbbbbbb", name: "solo", split: false)]
        let reply = call(elisZmxTree(json(args(list: listing([left, right, lone]), sessions: sessions))))
        let remote = try #require(reply.result?.remote)
        #expect(remote.presentation == nil)
        #expect(remote.headless == nil)
        #expect(remote.endpoint.executable == "/usr/libexec/elis/zmx")
        let work = try #require(remote.sessions.first { $0.id == "aaaaaaaaaaaa" })
        #expect(work.windowID == "9db1609284c0")
        #expect(work.parent == nil)
        #expect(work.panes.map(\.pane) == ["left", "right"])
        #expect(work.panes.map(\.daemon) == [daemon(left), daemon(right)])
        #expect(remote.sessions.contains { $0.id == "bbbbbbbbbbbb" })
    }

    @Test func aSplitWithAMissingDaemonIsNotOffered() throws {
        let sessions = [session("aaaaaaaaaaaa", name: "work", split: true), session("bbbbbbbbbbbb", name: "solo", split: false)]
        let reply = call(elisZmxTree(json(args(list: listing([left, lone]), sessions: sessions))))
        #expect(try #require(reply.result?.remote).sessions.map(\.id) == ["bbbbbbbbbbbb"])
    }

    @Test func aRemoteViewerIsNeverOffered() throws {
        var row = session("bbbbbbbbbbbb", name: "viewer", split: false)
        row["remoteHost"] = "lab"
        let reply = call(elisZmxTree(json(args(list: listing([lone]), sessions: [row]))))
        #expect(try #require(reply.result?.remote).sessions.isEmpty)
    }

    @Test func aRowNotOnZmxIsNotOffered() throws {
        let sessions = [session("bbbbbbbbbbbb", name: "solo", split: false, backed: false)]
        let reply = call(elisZmxTree(json(args(list: listing([lone]), sessions: sessions))))
        #expect(try #require(reply.result?.remote).sessions.isEmpty)
    }

    @Test func aPageIsNotOfferedAndItsTerminalCompanionStandsAlone() throws {
        var page = session("cccccccccccc", name: "docs", split: false, backed: false)
        page["content"] = "page"
        let sessions = [page, session("bbbbbbbbbbbb", name: "solo", split: false, parent: "cccccccccccc")]
        let remote = try #require(call(elisZmxTree(json(args(list: listing([lone]), sessions: sessions)))).result?.remote)
        #expect(remote.sessions.map(\.id) == ["bbbbbbbbbbbb"])
        #expect(remote.sessions.first?.parent == nil)
    }

    @Test func theListingNamesTheQtIdsBack() throws {
        let reply = call(elisZmxInventory(json(args(list: listing([left, lone]) + "name=elis-stray\tpid=9\tclients=0\n", sessions: []))))
        let zmx = try #require(reply.result?.zmx)
        #expect(zmx.inventoryComplete)
        #expect(zmx.endpoint?.socketDirectory.hasPrefix("/run/user/1000/") == true)
        let claimed = zmx.entries.first { $0.daemon == daemon(left) }
        #expect(claimed?.state == "claimed")
        #expect(claimed?.sessionID == "aaaaaaaaaaaa")
        #expect(claimed?.windowID == "9db1609284c0")
        #expect(claimed?.workspaceID == "0a0b0c0d0e0f")
        #expect(zmx.entries.contains { $0.daemon == daemon(right) && $0.observation != "running" })
    }

    @Test func anUnreadableListingIsAnError() {
        let reply = call(elisZmxTree(json(args(list: nil, sessions: []))))
        #expect(!reply.ok)
        #expect(reply.error == "could not read the zmx session list")
    }
}
