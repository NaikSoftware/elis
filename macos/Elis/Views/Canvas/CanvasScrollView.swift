import AppKit
import ElisCore
import SwiftUI

/// CanvasScrollView scrolls the canvas in AppKit, so only the blocks near the viewport exist as views.
struct CanvasScrollView: NSViewRepresentable {
    let model: PaneCanvasModel
    /// `model.revision`, passed in so a rebuild reaches `updateNSView` without observation tracking.
    let revision: Int
    let foreground: Color
    /// The text scale, applied as the scroller's magnification so every hosted view, markdown included, scales alike.
    let zoom: Double
    var onClick: (() -> Void)?

    func makeNSView(context _: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        // a pinch steps the level, so the user never magnifies; only `zoom` sets the magnification
        scroll.allowsMagnification = false
        (scroll.minMagnification, scroll.maxMagnification) = (0.25, 4)
        let document = CanvasDocumentView(model: model)
        scroll.documentView = document
        // a recognizer sees clicks the hosted blocks handle themselves, which a mouseDown override would not
        let click = NSClickGestureRecognizer(target: document, action: #selector(CanvasDocumentView.clicked(_:)))
        click.delaysPrimaryMouseButtonEvents = false
        scroll.addGestureRecognizer(click)
        scroll.addGestureRecognizer(NSMagnificationGestureRecognizer(target: document, action: #selector(CanvasDocumentView.pinched(_:))))
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context _: Context) {
        guard let document = scroll.documentView as? CanvasDocumentView else { return }
        if abs(scroll.magnification - zoom) > 0.001 { scroll.magnification = zoom }
        document.onClick = onClick
        document.style = CanvasStyle(foreground: foreground, scheme: GhosttyApp.shared.terminalThemeIsDark ? .dark : .light)
        document.model = model
        document.update()
    }
}

/// The environment a hosted block cannot inherit from the SwiftUI tree around the scroller.
struct CanvasStyle: Equatable {
    var foreground: Color
    var scheme: ColorScheme
}

/// CanvasDocumentView is the flipped document: it holds one `NSHostingView` per element within 600 pt of the viewport
/// and feeds each block's fitted height back into the layout.
final class CanvasDocumentView: NSView {
    static let inset = 14.0
    static let margin = 600.0

    var model: PaneCanvasModel {
        didSet {
            guard model !== oldValue else { return }
            for view in mounted.values { view.removeFromSuperview() }
            for view in laneHeaders.values { view.removeFromSuperview() }
            (mounted, contents, stale, revision, pendingHeights, anchorBlock, laneHeaders) = ([:], [:], [], -1, [:], nil, [:])
            model.document = self
        }
    }
    var style = CanvasStyle(foreground: .primary, scheme: .dark) {
        didSet { if style != oldValue { restyle = true } }
    }
    var onClick: (() -> Void)?
    private(set) var mounted: [CanvasElement: NSView] = [:]
    private var contents: [CanvasElement: CanvasElementContent] = [:]
    /// Mounted elements whose content a revision may have changed; each is re-read once.
    private var stale: Set<CanvasElement> = []
    private var revision = -1
    private var restyle = false
    /// The block an expand or collapse changed, held in place until the next rebuild instead of following the bottom.
    private var anchorBlock: String?
    private var pendingHeights: [String: Double] = [:]
    private var flushScheduled = false
    private var rails: CanvasPassiveHost<CanvasRails>?
    private var laneHeaders: [String: NSHostingView<CanvasLaneHeader>] = [:]
    /// Set once a pinch has stepped the level, so one gesture steps it once.
    private var pinchStepped = false

    /// The visible rect in layout coordinates.
    var viewport: CGRect { visibleRect.offsetBy(dx: -Self.inset, dy: -Self.inset) }

    init(model: PaneCanvasModel) {
        self.model = model
        super.init(frame: .zero)
        model.document = self
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var isFlipped: Bool { true }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
        guard let clip = superview as? NSClipView else { return }
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipChanged), name: NSView.boundsDidChangeNotification, object: clip)
        NotificationCenter.default.addObserver(self, selector: #selector(clipResized), name: NSView.frameDidChangeNotification, object: clip)
    }

    @objc private func clipChanged() { reconcile(visible: visibleRect) }

    @objc private func clipResized() {
        resizeToContent()
        reconcile(visible: visibleRect)
    }

    /// pinched steps the level once per gesture: pinching in shows less detail, spreading more; the turn under the
    /// pointer stays put.
    @objc func pinched(_ recognizer: NSMagnificationGestureRecognizer) {
        if recognizer.state == .began { pinchStepped = false }
        guard recognizer.state == .changed, !pinchStepped else { return }
        let scale = 1 + recognizer.magnification
        let step = scale < 0.8 ? -1 : scale > 1.25 ? 1 : 0
        let levels = CanvasLevel.allCases
        guard step != 0, let index = levels.firstIndex(of: model.level) else { return }
        pinchStepped = true
        model.setLevel(levels[min(levels.count - 1, max(0, index + step))], anchor: recognizer.location(in: self).y - Self.inset)
    }

    @objc func clicked(_ recognizer: NSClickGestureRecognizer) {
        let point = recognizer.location(in: self)
        let probe = CanvasRect(x: point.x - Self.inset - 3, y: point.y - Self.inset, width: 6, height: 1)
        if model.level != .overview, let rail = model.layout.elements(in: probe, margin: 0).lazy.compactMap({ element -> String? in
            if case .rail(let id) = element { return id }
            return nil
        }).first {
            model.expandLane(rail)
        }
        onClick?()
        guard let window, let sink = model.keySink else { return }
        let responder = window.firstResponder as? NSView
        if responder.map({ !$0.isDescendant(of: enclosingScrollView ?? self) }) ?? true { window.makeFirstResponder(sink) }
    }

    /// update follows a model revision: new frames, fresh content for every mounted element, the bottom kept in view.
    func update() {
        if model.revision != revision {
            stale = Set(mounted.keys)
            anchorBlock = model.toggled
        }
        if restyle { stale = Set(mounted.keys) }
        revision = model.revision
        // a level change keeps its turn at the same viewport offset, ahead of following the bottom
        let level = model.takeLevelAnchor()
        let bottom = level == nil && anchorBlock == nil && atBottom
        // the toggled block, else the topmost lead element in view, stays put while backfill or new heights move it
        let anchor = level != nil ? nil : anchorBlock.flatMap { id in mounted[.block(id)].map { (CanvasElement.block(id), $0.frame.minY) } }
            ?? (bottom ? nil : mounted.filter { $0.value.frame.minX == Self.inset && $0.value.frame.maxY > visibleRect.minY }
                .min { $0.value.frame.minY < $1.value.frame.minY }.map { ($0.key, $0.value.frame.minY) })
        resizeToContent()
        reconcile(visible: visibleRect)
        placeLaneHeaders()
        (stale, restyle) = ([], false)
        if let level, let top = model.layout.y(ofTurn: level.turn) {
            scroll(NSPoint(x: visibleRect.minX, y: max(0, top + Self.inset - level.offset)))
        } else if bottom {
            scrollToBottom()
        } else if let (element, was) = anchor, let now = model.layout.frame(of: element), abs(now.y + Self.inset - was) > 0.5 {
            scroll(NSPoint(x: visibleRect.minX, y: max(0, visibleRect.minY + now.y + Self.inset - was)))
        }
    }

    /// reconcile mounts the elements near `visible` (document coordinates) and removes the rest; a mounted element
    /// only moves, unless `update` marked it stale.
    func reconcile(visible: CGRect) {
        let layout = model.layout
        let rect = CanvasRect(x: visible.minX - Self.inset, y: visible.minY - Self.inset, width: visible.width, height: visible.height)
        let found = layout.elements(in: rect, margin: Self.margin)
        var wanted: [CanvasElement] = [], railIDs: [String] = []
        for element in found {
            if case .rail(let id) = element { railIDs.append(id) } else { wanted.append(element) }
        }
        placeRails(railIDs, layout, visible: visible)
        let keep = Set(wanted)
        for (element, view) in mounted where !keep.contains(element) {
            view.removeFromSuperview()
            mounted[element] = nil
            contents[element] = nil
            stale.remove(element)
        }
        for element in wanted { place(element, layout) }
    }

    func scroll(toBlock id: String) {
        guard let frame = model.layout.frame(of: .block(id)) else { return }
        scroll(NSPoint(x: visibleRect.minX, y: max(0, frame.y + Self.inset - 8)))
    }

    /// placeRails draws the rails near the viewport in one view spanning their columns, never the document's height.
    /// At overview the rows' gantt shows the agents instead.
    private func placeRails(_ ids: [String], _ layout: CanvasLayout, visible: CGRect) {
        let frames = model.level == .overview ? [] : ids.compactMap { id in layout.frame(of: .rail(id)).map { (id, $0) } }
        guard let left = frames.map(\.1.x).min(), let right = frames.map(\.1.maxX).max() else {
            rails?.isHidden = true
            return
        }
        let band = CGRect(x: left + Self.inset, y: max(0, visible.minY - Self.margin), width: right - left, height: visible.height + 2 * Self.margin)
        let now = model.replay?.clock ?? Date()
        let draws = frames.compactMap { id, frame in
            model.model.rails.first { $0.id == id }.map { rail in
                CanvasRailDraw(rail: rail, frame: CGRect(x: frame.x + Self.inset - band.minX, y: frame.y + Self.inset - band.minY,
                                                         width: frame.width, height: frame.height), now: now)
            }
        }
        let root = CanvasRails(rails: draws, model: model, style: style)
        if let rails {
            rails.isHidden = false
            if rails.frame != band { rails.frame = band }
            if rails.rootView.rails != draws || restyle { rails.rootView = root }
        } else {
            let host = CanvasPassiveHost(rootView: root)
            host.sizingOptions = []
            host.frame = band
            addSubview(host)
            rails = host
        }
    }

    /// placeLaneHeaders puts ⊟ and the agent's name above each expanded lane, which starts where its rail does.
    private func placeLaneHeaders() {
        let lanes = model.level == .overview ? [] : model.lanes
        for (id, view) in laneHeaders where !lanes.contains(id) {
            view.removeFromSuperview()
            laneHeaders[id] = nil
        }
        let metrics = CanvasMetrics()
        let lead = model.level == .event ? metrics.eventWidth : metrics.leadWidth
        for (index, id) in lanes.enumerated() {
            guard let rail = model.layout.frame(of: .rail(id)), let name = model.model.rails.first(where: { $0.id == id })?.name else { continue }
            let x = lead + metrics.gap + Double(index) * (metrics.agentWidth + metrics.gap)
            let rect = CGRect(x: x + Self.inset, y: max(0, rail.y + Self.inset - 18), width: metrics.agentWidth, height: 16)
            let root = CanvasLaneHeader(name: name, style: style) { [weak model] in model?.collapseLane(id) }
            if let host = laneHeaders[id] {
                host.rootView = root
                host.frame = rect
            } else {
                let host = NSHostingView(rootView: root)
                host.sizingOptions = []
                host.frame = rect
                addSubview(host)
                laneHeaders[id] = host
            }
        }
    }

    private func place(_ element: CanvasElement, _ layout: CanvasLayout) {
        guard let frame = layout.frame(of: element) else { return }
        var rect = CGRect(x: frame.x + Self.inset, y: frame.y + Self.inset, width: frame.width, height: frame.height)
        // an overview row spans the viewport, so its gantt sits at the right edge
        if case .overviewRow = element { rect.size.width = max(rect.width, bounds.width - 2 * Self.inset) }
        let view = mounted[element]
        if let view, view.frame != rect { view.frame = rect }
        if view != nil, !stale.contains(element) { return }
        stale.remove(element)
        guard let content = model.content(for: element) else { return }
        if view != nil, !restyle, contents[element] == content { return }
        contents[element] = content
        let root = CanvasElementView(content: content, model: model, style: style) { [weak self] height in
            guard case .block(let id) = element else { return }
            self?.report(id, height: height)
        }
        if let host = view as? NSHostingView<CanvasElementView> {
            host.rootView = root
            return
        }
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = rect
        addSubview(host, positioned: .below, relativeTo: rails)
        mounted[element] = host
        if case .block(let id) = element, model.arrived.remove(id) != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            host.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                host.animator().alphaValue = 1
            }
        }
    }

    // Heights arrive from SwiftUI's layout pass; applying them there would move views mid-layout.
    private func report(_ id: String, height: Double) {
        pendingHeights[id] = height
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async { [weak self] in self?.flushHeights() }
    }

    private func flushHeights() {
        flushScheduled = false
        let top = visibleRect.minY - Self.inset
        let bottom = anchorBlock == nil && atBottom
        var shift = 0.0, changed = false
        for (id, height) in pendingHeights {
            guard let frame = model.layout.frame(of: .block(id)), abs(frame.height - height) > 0.5 else { continue }
            model.setMeasuredHeight(height, of: id, width: frame.width)
            changed = true
            // growth above the viewport in the lead lane would push what the reader is looking at down
            if frame.x == 0, frame.maxY <= top { shift += height - frame.height }
        }
        pendingHeights = [:]
        guard changed else { return }
        resizeToContent()
        reconcile(visible: visibleRect)
        if bottom {
            scrollToBottom()
        } else if shift != 0 {
            scroll(NSPoint(x: visibleRect.minX, y: max(0, visibleRect.minY + shift)))
        }
    }

    private var atBottom: Bool {
        guard let clip = enclosingScrollView?.contentView else { return false }
        return clip.bounds.maxY >= frame.height - 4
    }

    private func resizeToContent() {
        let size = model.layout.contentSize
        let clip = enclosingScrollView?.contentView.bounds.size ?? .zero
        let wanted = NSSize(width: max(size.width + 2 * Self.inset, clip.width), height: max(size.height + 2 * Self.inset, clip.height))
        if frame.size != wanted { setFrameSize(wanted) }
    }

    private func scrollToBottom() {
        guard let clip = enclosingScrollView?.contentView else { return }
        scroll(NSPoint(x: clip.bounds.minX, y: max(0, frame.height - clip.bounds.height)))
    }
}
