import ElisCore
import Foundation

// A viewer's presentation stream of one of the Qt app's sessions (`zmx.present`): ElisCore's hub and stream, fed with
// each session's status, context and layout. Everything here runs on the Qt GUI thread, which is the process's main
// thread, and the stream's reader threads hop there through the main queue `elis_main_pump` drains.

private func object(_ json: String) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
}

private func returned(_ streams: Int) -> UnsafeMutablePointer<CChar>? { strdup("{\"streams\":\(streams)}") }

/// What a viewer mirrors of one session, rebuilt from the Qt store at each update and published where it changed.
private struct Mirror: Equatable {
    var status: PresentationStatus?
    var context: String?
    var layout: PresentationLayout?

    init(_ row: [String: Any]) {
        let status = AgentStatus(rawValue: row["status"] as? String ?? "") ?? .idle
        self.status = status == .idle ? nil
            : PresentationStatus(status: status, blink: row["blink"] as? Bool ?? false, color: nil, shape: nil, pane: nil,
                                 changedAt: nil, autoReset: row["autoReset"] as? Bool ?? false)
        let context = row["context"] as? String ?? ""
        self.context = context.isEmpty ? nil : context
        let panes = (row["panes"] as? [String] ?? []).compactMap(UUID.init(uuidString:))
        if let primary = panes.first {
            let layout = PresentationLayout(panes: panes, primary: primary, axis: panes.count > 1 ? row["axis"] as? String : nil,
                                            shown: panes.count > 1 && row["shown"] as? Bool == true)
            self.layout = layout.isValid ? layout : nil
        }
    }
}

/// Set once, before the first stream, from the GUI thread that later calls it.
nonisolated(unsafe) private var viewerSink: (@convention(c) (UnsafePointer<CChar>) -> Void)?

@MainActor
final class QtPresentationHost: PresentationStreamHost, PageServeHost {
    static let shared = QtPresentationHost()

    let presentationHub = PresentationHub(staleTimeout: 30)
    var presentationStreams: [PresentationStream] = []
    var presentationHeartbeat: Task<Void, Never>?
    let presentationHelloDeadline: TimeInterval = 10
    /// The Qt app's 12-hex session ids under the UUIDs the hub keys sessions by, for this run.
    private var standIns: [String: UUID] = [:]

    var pages: [UUID: PhoneOffer] = [:]
    var pageServeStreams: [UUID: PageServeStream] = [:]
    var pendingPageClaims: [String: PendingPageClaim] = [:]
    var answers: [String: CheckedContinuation<ControlResponse?, Never>] = [:]

    func emit(_ frame: [String: Any]) {
        guard let sink = viewerSink, let data = try? JSONSerialization.data(withJSONObject: frame) else { return }
        String(decoding: data, as: UTF8.self).withCString { sink($0) }
    }

    func name(_ session: UUID) -> String? { standIns.first(where: { $0.value == session })?.key }

    // The last unsubscribe stops the Qt pump before a deferred onOpenWork task can run.
    private var placements: Set<UUID> = []

    func placePages() {
        let due = placements
        placements.removeAll()
        for session in due {
            if let id = name(session) { emit(["session": id, "kind": "place"]) }
        }
    }

    init() {
        presentationHub.onLeadReport = { [unowned self] session in placements.insert(session) }
        presentationHub.onOwnerLost = { [unowned self] session, _ in placements.insert(session) }
        presentationHub.onPresenterFrame = { [unowned self] session, owner, body in
            guard let id = name(session) else { return }
            var frame: [String: Any] = ["session": id]
            switch body {
            case .statusClear(let clear): frame["kind"] = "status.clear"; frame["reason"] = clear.reason?.rawValue ?? ""
            case .statusSeen: frame["kind"] = "status.seen"
            default: return receivePage(body, owner: owner, session: id)
            }
            emit(frame)
        }
    }
    private var mirrors: [UUID: Mirror] = [:]

    func standIn(_ id: String) -> UUID {
        if let known = standIns[id] { return known }
        let made = UUID(uuidString: id) ?? UUID()
        standIns[id] = made
        return made
    }

    func presentationSourceExists(_ session: UUID) -> Bool { mirrors[session] != nil }

    func presentationSnapshot(forSession session: UUID) -> PresentationSnapshot {
        let mirror = mirrors[session]
        return PresentationSnapshot(status: mirror?.status, hud: nil, context: mirror?.context, layout: mirror?.layout)
    }

    func prepareForPresentationStream() {}

    func update(_ rows: [[String: Any]]) {
        var seen: Set<UUID> = []
        for row in rows {
            guard let id = row["id"] as? String else { continue }
            let session = standIn(id)
            seen.insert(session)
            let next = Mirror(row)
            let previous = mirrors.updateValue(next, forKey: session)
            if previous?.layout != next.layout { placements.insert(session) }
            guard let previous, presentationHub.subscriberCount(session: session) > 0 else { continue }
            presentationHub.batch(session: session) {
                if previous.status != next.status { presentationHub.publish(.status(next.status), session: session) }
                if previous.context != next.context { presentationHub.publish(.context(next.context), session: session) }
                if previous.layout != next.layout, let layout = next.layout { presentationHub.publish(.layout(layout), session: session) }
            }
        }
        mirrors = mirrors.filter { seen.contains($0.key) }
        for (page, offer) in pages where !seen.contains(standIn(offer.session)) { withdraw(page) }
        dropOrphanedPresentationStreams()
    }

    func notify(session: String, title: String, body: String) {
        guard let id = standIns[session] else { return }
        presentationHub.publish(.notify(PresentationNotify(title: title, body: body, pane: nil, source: "control")), session: id)
    }
}

/// Runs what the main queue holds, the presentation streams' hops among it; the Qt loop calls it on a timer while any
/// stream is open, since nothing else drains Swift's main queue under Qt. Returns the streams still open.
@_cdecl("elis_main_pump")
public func elisMainPump() -> Int32 {
    _ = RunLoop.main.run(mode: .default, before: Date())
    return MainActor.assumeIsolated {
        let host = QtPresentationHost.shared
        host.placePages()
        return Int32(host.presentationStreams.count)
    }
}

/// What a viewer reports about the session it shows: `{"session", "kind": "status.clear", "reason"}` or
/// `{"session", "kind": "status.seen"}`, on the GUI thread.
@_cdecl("elis_presentation_on_viewer")
public func elisPresentationOnViewer(_ sink: @convention(c) (UnsafePointer<CChar>) -> Void) {
    viewerSink = sink
}

/// `{"sessions": [{id, status, blink, autoReset, context, panes: [pane ids], axis, shown}]}`, every session of every open
/// window, after any change -> `{"streams": count}`, the presentation streams still open.
@_cdecl("elis_presentation_update")
public func elisPresentationUpdate(_ json: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let text = String(cString: json)
    let streams = MainActor.assumeIsolated {
        QtPresentationHost.shared.update(object(text)["sessions"] as? [[String: Any]] ?? [])
        return QtPresentationHost.shared.presentationStreams.count
    }
    return returned(streams)
}

/// `{"fd", "session"}`: the connection `zmx.present` just answered ok becomes that session's stream; the descriptor is
/// the stream's from here -> `{"streams": count}`.
@_cdecl("elis_presentation_adopt")
public func elisPresentationAdopt(_ json: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    let args = object(String(cString: json))
    let fd = Int32(args["fd"] as? Int ?? -1)
    let session = args["session"] as? String
    let streams = MainActor.assumeIsolated {
        let host = QtPresentationHost.shared
        if fd >= 0, let session {
            host.adoptPresentationStream(descriptor: fd, session: host.standIn(session))
        } else if fd >= 0 {
            close(fd)
        }
        return host.presentationStreams.count
    }
    return returned(streams)
}

/// `{"session", "title", "body"}`: a control notification, mirrored to the session's viewers.
@_cdecl("elis_presentation_notify")
public func elisPresentationNotify(_ json: UnsafePointer<CChar>) {
    let text = String(cString: json)
    MainActor.assumeIsolated {
        let args = object(text)
        QtPresentationHost.shared.notify(session: args["session"] as? String ?? "", title: args["title"] as? String ?? "",
                                         body: args["body"] as? String ?? "")
    }
}
