import ElisCore
import Foundation

// The origin's half of Remote sessions: `zmx list` and `zmx tree` built as the Mac's, so a viewer attaches the
// Qt app's Live panes over ssh.

private func object(_ json: UnsafePointer<CChar>) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(String(cString: json).utf8))) as? [String: Any] ?? [:]
}

private func response(_ value: ControlResponse) -> UnsafeMutablePointer<CChar>? {
    let data = (try? JSONEncoder().encode(value)) ?? Data(#"{"ok":false,"error":"could not encode the reply"}"#.utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}

/// The Qt tree's session nodes where they differ from the Mac's: a top-level session's `parent` is "" there and absent
/// here, `customName` is a flag there and the manual name here, and the Mac's required `overlay` and `scratch`.
private func macShaped(_ tree: [String: Any]) -> [String: Any] {
    var tree = tree
    tree["workspaces"] = (tree["workspaces"] as? [[String: Any]] ?? []).map { workspace in
        var workspace = workspace
        let sessions = workspace["sessions"] as? [[String: Any]] ?? []
        // a page reaches another host only through a page hand-off, which this app does not serve
        let pages = Set(sessions.filter { $0["content"] as? String == "page" }.compactMap { $0["id"] as? String })
        workspace["sessions"] = sessions.filter { $0["content"] as? String != "page" }.map { session in
            var session = session
            let parent = session["parent"] as? String ?? ""
            if parent.isEmpty || pages.contains(parent) { session["parent"] = nil }
            if let custom = session["customName"] as? Bool { session["customName"] = custom ? session["name"] : "" }
            session["overlay"] = session["overlay"] ?? false
            session["scratch"] = session["scratch"] ?? false
            return session
        }
        return workspace
    }
    return tree
}

private let unreadList = "could not read the zmx session list"

/// The Qt app's ids are 12 hex digits, and a claim keys its owners by UUID: each is joined under a stand-in, and the
/// encoded answer names the real id again.
private struct Ids {
    var byStandIn: [String: String] = [:]
    private var standIns: [String: UUID] = [:]

    mutating func standIn(_ value: Any?) -> UUID? {
        guard let id = value as? String, !id.isEmpty else { return nil }
        if let known = standIns[id] { return known }
        let made = UUID(uuidString: id) ?? UUID()
        standIns[id] = made
        byStandIn[made.uuidString] = id
        return made
    }

    /// The encoded inventory with each entry's owner ids named as the Qt app names them.
    func restored(_ data: Data) -> Data? {
        guard var inventory = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        inventory["entries"] = (inventory["entries"] as? [[String: Any]] ?? []).map { entry in
            var entry = entry
            for key in ["sessionID", "windowID", "workspaceID"] {
                if let standIn = entry[key] as? String, let id = byStandIn[standIn.uppercased()] { entry[key] = id }
            }
            return entry
        }
        return try? JSONSerialization.data(withJSONObject: inventory)
    }
}

private func endpoint(_ args: [String: Any]) -> ControlZmxEndpoint {
    let state = args["stateDir"] as? String ?? ""
    let runtime = args["runtimeDir"] as? String ?? ""
    let directory = runtime.isEmpty ? ZmxSupport.socketDirectory(forStateDirectory: state)
        : ZmxSupport.socketDirectory(forStateDirectory: state, runtimeDirectory: runtime)
    return ControlZmxEndpoint(executable: args["zmx"] as? String ?? "", socketDirectory: directory)
}

private func claims(_ args: [String: Any], ids: inout Ids) -> [ZmxPaneClaim] {
    (args["claims"] as? [[String: Any]] ?? []).compactMap { c in
        guard let pane = (c["pane"] as? String).flatMap(UUID.init(uuidString:)),
              let role = ZmxPaneRole(rawValue: c["role"] as? String ?? ""),
              let session = ids.standIn(c["sessionID"]), let window = ids.standIn(c["windowID"]) else { return nil }
        return ZmxPaneClaim(paneIdentity: pane, pane: role, pendingClose: c["pendingClose"] as? Bool ?? false,
                            windowID: window, windowName: c["windowName"] as? String,
                            windowState: ZmxOwnerWindowState(rawValue: c["windowState"] as? String ?? "") ?? .open,
                            workspaceID: ids.standIn(c["workspaceID"]), workspaceName: c["workspaceName"] as? String,
                            sessionID: session, sessionName: c["sessionName"] as? String)
    }
}

/// The inventory with the real ids, or nil for a listing that cannot be read.
private func readInventory(_ args: [String: Any]) -> ControlZmxInventory? {
    guard let list = args["list"] as? String, let observed = try? ZmxListParser.parse(list) else { return nil }
    let restore = args["restore"] as? [String: Any] ?? [:]
    func mode(_ key: String) -> RestoreMode { RestoreMode(rawValue: restore[key] as? String ?? "") ?? .none }
    let status = ControlRestoreStatus(configured: mode("configured"), requestedAtLaunch: mode("requestedAtLaunch"),
                                      active: mode("active"), unavailableReason: nil)
    var ids = Ids()
    let joined = ZmxInventory.join(observed: observed, claims: claims(args, ids: &ids), inventoryComplete: args["complete"] as? Bool ?? false)
    let inventory = ControlZmxInventory(restore: status, result: joined, endpoint: endpoint(args))
    guard let data = try? JSONEncoder().encode(inventory), let named = ids.restored(data) else { return nil }
    return try? JSONDecoder().decode(ControlZmxInventory.self, from: named)
}

/// `zmx.list`: `{"list": zmx list stdout | null, "zmx", "stateDir", "runtimeDir", "restore": {configured,
/// requestedAtLaunch, active}, "complete", "claims": [{pane, role, sessionID, sessionName?, workspaceID?,
/// workspaceName?, windowID, windowName?, windowState, pendingClose?}]}` -> the whole response.
@_cdecl("elis_zmx_inventory")
public func elisZmxInventory(_ json: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    guard let inventory = readInventory(object(json)) else { return response(ControlResponse(ok: false, error: unreadList)) }
    return response(ControlResponse(ok: true, result: ControlResult(zmx: inventory)))
}

/// Bare `zmx.tree`: `elis_zmx_inventory`'s arguments plus `"windows": [{id, name, tree}]`, each `tree` the window's own
/// `tree` result, and `"presentation"` (whether this app serves `zmx.present`) -> the whole response.
@_cdecl("elis_zmx_tree")
public func elisZmxTree(_ json: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let args = object(json)
    guard let inventory = readInventory(args) else { return response(ControlResponse(ok: false, error: unreadList)) }
    var windows: [RemoteWindowProjection] = []
    for window in args["windows"] as? [[String: Any]] ?? [] {
        guard let id = window["id"] as? String, let tree = window["tree"] as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: macShaped(tree)) else { continue }
        do {
            windows.append(RemoteWindowProjection(id: id, name: window["name"] as? String ?? "",
                                                  tree: try JSONDecoder().decode(ControlTree.self, from: data)))
        } catch {
            return response(ControlResponse(ok: false, error: "the tree of window \(id) does not read as the Mac's: \(error)"))
        }
    }
    var daemons: [String: [String: String]] = [:]
    for entry in inventory.entries where entry.state == "claimed" && entry.observation == "running" {
        guard let session = entry.sessionID, let pane = entry.pane else { continue }
        daemons[session, default: [:]][pane] = entry.daemon
    }
    guard let endpoint = inventory.endpoint else { return response(ControlResponse(ok: false, error: unreadList)) }
    let tree = RemoteTreeMerger.candidates(windows: windows, daemons: daemons, endpoint: endpoint)
    let served = args["presentation"] as? Bool ?? false
    let remote = ControlRemoteTree(host: nil, endpoint: tree.endpoint, sessions: tree.sessions,
                                   presentation: served ? tree.presentation : nil, headless: nil)
    return response(ControlResponse(ok: true, result: ControlResult(remote: remote)))
}
