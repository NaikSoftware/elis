import ElisCore
import Foundation

private func object(_ json: UnsafePointer<CChar>) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(String(cString: json).utf8))) as? [String: Any] ?? [:]
}

private func returned(_ value: Any) -> UnsafeMutablePointer<CChar>? {
    let data = (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) ?? Data("{}".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}

private func failure(_ message: String) -> UnsafeMutablePointer<CChar>? {
    returned(["ok": false, "error": message])
}

@_cdecl("elis_remote_command")
public func elisRemoteCommand(_ json: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let args = object(json)
    let host = args["host"] as? String ?? ""
    if let target = args["target"] as? String {
        guard !host.isEmpty else { return failure("zmx.attach requires a host") }
        guard !target.isEmpty else { return failure("zmx.attach requires a remote session") }
        guard RemoteSession.isPlain(target) else { return failure("invalid remote session") }
    }
    do {
        let argv = try args["probe"] as? Bool == true
            ? RemoteSession.probeCommand(host: host) : RemoteSession.treeCommand(host: host)
        return returned(["argv": argv])
    } catch {
        return failure("invalid host")
    }
}

@_cdecl("elis_remote_decode")
public func elisRemoteDecode(_ json: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let args = object(json)
    let host = args["host"] as? String ?? ""
    let stdout = args["stdout"] as? String ?? ""
    guard args["status"] as? Int == 0 else {
        let stderr = (args["stderr"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return failure(RemoteTreeMerger.remoteError(stdout: stdout)
            ?? (stderr.isEmpty ? "the remote command failed on \(host)" : stderr))
    }
    do {
        let tree = try RemoteTreeMerger.decode(stdout: stdout).stamped(host: host)
        if let target = args["target"] as? String {
            return try binding(tree, host: host, target: target)
        }
        let reply = ControlResponse(ok: true, result: ControlResult(remote: tree))
        return strdup(String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))
    } catch let error as RemoteTreeMerger.MergeError {
        return failure(error.message)
    } catch {
        return failure("the remote answer could not be read")
    }
}

private func binding(_ tree: ControlRemoteTree, host: String, target: String) throws -> UnsafeMutablePointer<CChar>? {
    guard let row = tree.sessions.first(where: { $0.id == target }) else {
        return failure("no attachable session \(target) on \(host)")
    }
    if row.content == "page" { return failure("remote pages are not supported yet") }
    var daemons: [String: String] = [:]
    for pane in row.panes {
        guard let role = ZmxPaneRole(controlName: pane.pane), daemons[role.rawValue] == nil else {
            return failure("\(host) reported panes Elis cannot address")
        }
        daemons[role.rawValue] = pane.daemon
    }
    guard daemons["left"] != nil else { return failure("\(host) reported panes Elis cannot address") }
    // Validate both before Qt inserts a row and starts either terminal.
    for daemon in daemons.values {
        guard (try? RemoteSession.zmxAttachArguments(endpoint: tree.endpoint, daemon: daemon, lead: nil)) != nil else {
            return failure("\(host) reported a session Elis cannot address")
        }
    }
    let endpoint = try JSONSerialization.jsonObject(with: JSONEncoder().encode(tree.endpoint))
    let axis = row.splitAxis.flatMap(SplitAxis.init(rawValue:)) ?? .leftRight
    return returned(["ok": true, "binding": ["id": row.id, "name": row.name, "host": host,
                                              "endpoint": endpoint, "daemons": daemons, "axis": axis.rawValue]])
}

@_cdecl("elis_remote_attach")
public func elisRemoteAttach(_ json: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let args = object(json)
    guard let id = (args["pane"] as? String).flatMap(UUID.init(uuidString:)),
          let role = ZmxPaneRole(controlName: args["role"] as? String ?? ""),
          let endpoint = args["endpoint"] as? [String: Any] else { return failure("invalid remote pane") }
    let lead = ZmxLeadAttachment(claim: args["claim"] as? Bool ?? true)
    do {
        let data = try JSONSerialization.data(withJSONObject: endpoint)
        let command = try RemoteSession.attachPaneCommand(
            host: args["host"] as? String ?? "", endpoint: JSONDecoder().decode(ControlZmxEndpoint.self, from: data),
            daemon: args["daemon"] as? String ?? "", session: args["name"] as? String ?? "", pane: role, lead: lead)
        leads.withLock { $0[id] = ZmxLeadState(attachment: lead, reattaching: $0[id]?.covered == true) }
        return returned(["command": command])
    } catch {
        return failure("invalid remote pane")
    }
}

@_cdecl("elis_remote_lost")
public func elisRemoteLost(_ json: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let args = object(json)
    guard let id = (args["pane"] as? String).flatMap(UUID.init(uuidString:)),
          let notice = RemoteLinkNotice(title: args["title"] as? String ?? "") else { return returned(["lost": false]) }
    let lost = leads.withLock { states in
        guard states[id]?.attachment.nonce == notice.nonce else { return false }
        states[id] = nil
        return true
    }
    return returned(["lost": lost])
}

@_cdecl("elis_remote_delay")
public func elisRemoteDelay(_ failures: Int32) -> Int32 {
    Int32(RemoteRetryBackoff.delay(afterFailures: Int(failures)))
}

@_cdecl("elis_remote_hosts")
public func elisRemoteHosts(_ text: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let entries = parseRemotesConf(String(cString: text)).remotes.entries
    return returned(["hosts": entries.map { ["host": $0.destination, "label": $0.label] }])
}

/// `{"host", "session"}` -> `{"argv"}`: the ssh line that carries the origin's presentation stream of `session`.
@_cdecl("elis_remote_present_command")
public func elisRemotePresentCommand(_ json: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let args = object(json)
    guard let argv = try? RemoteSession.presentCommand(host: args["host"] as? String ?? "", session: args["session"] as? String ?? "")
    else { return failure("invalid remote session") }
    return returned(["argv": argv])
}
