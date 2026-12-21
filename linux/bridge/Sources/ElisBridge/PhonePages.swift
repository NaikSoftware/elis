import ElisCore
import Foundation

struct PhoneOffer {
    let session: String
    let window: UUID
    let pane: OverlayPane?
    let owner: Int
    let number: Int
    let token: String
    let source: HtmlSource
    let deadline = ContinuousClock.now + .seconds(30)
    var claimed = false
    var seq = 0
}

private struct Placement: Decodable {
    let id: UUID
    let session, window, pane, identity: String
    let hidden: Bool
    let sizePercent, width, height: Int
    let pixels: [String: Int]?
    let color: String?
    var points: OverlayPointSize { .init(width: width > 0 ? width : nil, height: height > 0 ? height : nil) }
    var percent: Int? { sizePercent > 0 ? sizePercent : nil }
}

extension QtPresentationHost {
    fileprivate func place(_ p: Placement, overlay: HtmlOverlay) -> Bool {
        let hub = presentationHub
        let identity = UUID(uuidString: p.identity)
        let owner = identity.flatMap { hub.leadClaimant(session: standIn(p.session), pane: $0, work: .page) }
        if let old = pages[p.id] {
            if old.owner == owner { return true }
            withdraw(p.id)
        }
        guard let owner, hub.isPhone(owner: owner), let number = hub.newOffer(toOwner: owner) else { return false }
        var pixels: ImagePixels?
        if let width = p.pixels?["width"], let height = p.pixels?["height"] {
            pixels = ImagePixels(width: width, height: height)
        }
        guard var source = AppStore.presentationSource(overlay.source, imagePixels: pixels) else { return false }
        if case .url(let url) = source, HtmlSource.isLoopback(url) { source = .forwarded(url) }
        let pane = OverlayPane(rawValue: p.pane)
        let token = UUID().uuidString
        var request = PresentationPage(page: p.id.uuidString, token: token, source: source, identity: overlay.identity,
                                       chromeless: overlay.chromeless, javascript: overlay.javascript, navigation: overlay.navigation,
                                       browse: overlay.browse, persistent: overlay.persistent, backgroundColor: p.color,
                                       pane: pane == nil ? nil : identity.map { .identity($0) }, sizePercent: p.percent,
                                       points: p.points, follow: false)
        request.offer = number
        request.hidden = p.hidden
        guard AppStore.presenterShows(request, owner: owner, hub: hub), hub.send(.pageRequest(request), toOwner: owner) else { return false }
        pages[p.id] = PhoneOffer(session: p.session, window: standIn(p.window), pane: pane, owner: owner,
                                 number: number, token: token, source: overlay.source)
        return true
    }

    func receivePage(_ body: PresentationFrame.Body, owner: Int, session: String) {
        let page: String, number: Int?
        var event: [String: Any] = ["session": session]
        switch body {
        case .pageState(let state):
            (page, number) = (state.page, state.offer)
            event["kind"] = "state"
            event["state"] = state.load.rawValue
            event["title"] = state.title
            event["page"] = state.address
            event["error"] = state.error
            event["canGoBack"] = state.canGoBack
            event["canGoForward"] = state.canGoForward
            if let id = UUID(uuidString: page), let seq = pages[id]?.seq, state.appliedSeq >= seq { event["hidden"] = state.hidden }
        case .pageClosed(let change):
            (page, number) = (change.page, change.offer)
            event["kind"] = change.reason == nil ? "dismiss" : "local"
        case .pageRejected(let change):
            (page, number) = (change.page, change.offer)
            event["kind"] = "local"
        default: return
        }
        guard let id = UUID(uuidString: page), let current = pages[id], current.owner == owner,
              current.session == session, current.number == number else { return }
        event["id"] = page
        emit(event)
    }

    func endRemotePage(_ page: UUID) {
        guard let offer = pages[page] else { return }
        withdraw(page)
        emit(["kind": "local", "id": page.uuidString, "session": offer.session])
    }

    func withdraw(_ page: UUID) {
        guard let old = pages.removeValue(forKey: page) else { return }
        pendingPageClaims[old.token] = nil
        presentationHub.send(.pageClose(.init(page: page.uuidString, reason: PresentationPageChange.channelLost,
                                              offer: old.number)), toOwner: old.owner)
        pageServeStreams.removeValue(forKey: page)?.shutdown()
    }

    func pageChannelLost(_ page: UUID) {
        // The relay closes its pipe before reporting a swipe dismissal on the presentation stream.
        guard let old = pages[page] else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if pages[page]?.number == old.number { endRemotePage(page) }
        }
    }

    func claimRemotePage(token: String) -> (page: UUID, served: PageServeClaim)? {
        guard let (id, offer) = pages.first(where: { $0.value.token == token }),
              !offer.claimed, ContinuousClock.now < offer.deadline, offer.source.kind != .url else { return nil }
        pages[id]?.claimed = true
        return (id, PageServeClaim(source: offer.source))
    }

    func isCurrentPageClaim(_ page: UUID, token: String) -> Bool { pages[page]?.token == token }

    func remotePagePlace(_ page: UUID) -> (session: UUID, pane: OverlayPane?, window: UUID?)? {
        guard let offer = pages[page] else { return nil }
        return (standIn(offer.session), offer.pane, offer.window)
    }

    nonisolated static func pageMimeType(_ path: String) -> String {
        mimeTypes[(path as NSString).pathExtension.lowercased()] ?? "application/octet-stream"
    }

    private nonisolated static let mimeTypes = [
        "html": "text/html", "htm": "text/html", "css": "text/css", "js": "text/javascript", "mjs": "text/javascript",
        "json": "application/json", "svg": "image/svg+xml", "png": "image/png", "jpg": "image/jpeg",
        "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp", "ico": "image/x-icon", "txt": "text/plain",
        "md": "text/markdown", "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
        "wasm": "application/wasm", "xml": "application/xml", "pdf": "application/pdf", "mp4": "video/mp4",
        "webm": "video/webm", "mp3": "audio/mpeg", "wav": "audio/wav",
    ]

    func dispatchPageBridge(_ request: ControlRequest) async -> ControlResponse? {
        var request = request
        if let target = request.target, let uuid = UUID(uuidString: target), let original = name(uuid) { request.target = original }
        if let window = request.args?.window, let uuid = UUID(uuidString: window), let original = name(uuid) { request.args?.window = original }
        guard let data = try? JSONEncoder().encode(request), let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return await withCheckedContinuation { continuation in
            let key = UUID().uuidString
            answers[key] = continuation
            emit(["kind": "bridge", "key": key, "request": object])
        }
    }
}

@_cdecl("elis_phone_page")
@MainActor
public func elisPhonePage(_ json: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    struct Action: Decodable {
        let op: String
        var id: UUID?
        var token, key: String?
        var fd: Int32?
    }
    guard let a = decode(Action.self, json) else { return nil }
    let host = QtPresentationHost.shared
    if a.op == "answer", let key = a.key {
        struct Answer: Decodable { let response: ControlResponse }
        host.answers.removeValue(forKey: key)?.resume(returning: decode(Answer.self, json)?.response)
        return nil
    }
    if a.op == "claim", let token = a.token { return encoded(host.claimPageStream(token)) }
    guard let id = a.id else { return nil }
    if a.op == "adopt", let token = a.token, let fd = a.fd {
        if fd < 0 { host.pageClaimUnanswered(id, token: token) }
        else { host.adoptPageServeStream(descriptor: fd, page: id, token: token) }
        return nil
    }
    if a.op == "close" { host.withdraw(id); return nil }
    guard let p = decode(Placement.self, json) else { return nil }
    if a.op == "place", let overlay = decode(PageRequest.self, json)?.overlay {
        return encoded(["phone": host.place(p, overlay: overlay)])
    }
    guard let action = PresentationPageAction(rawValue: a.op), let offer = host.pages[id] else { return nil }
    host.pages[id]?.seq += 1
    let command = PresentationPageCommand(page: id.uuidString, seq: offer.seq + 1, action: action,
                                          sizePercent: action == .resize ? p.percent : nil,
                                          points: action == .resize ? p.points : .init())
    return encoded(["sent": host.presentationHub.send(.pageCommand(command), toOwner: offer.owner)])
}
