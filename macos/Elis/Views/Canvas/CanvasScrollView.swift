import AppKit
import ElisCore
import SwiftUI

/// CanvasScrollView scrolls the canvas in AppKit, so only the blocks near the viewport exist as views.
struct CanvasScrollView: NSViewRepresentable {
    let model: PaneCanvasModel
    /// `model.revision`, passed in so a rebuild reaches `updateNSView` without observation tracking.
    let revision: Int
    let foreground: Color
    var onClick: (() -> Void)?

    func makeNSView(context _: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let document = CanvasDocumentView(model: model)
        scroll.documentView = document
        // a recognizer sees clicks the hosted blocks handle themselves, which a mouseDown override would not
        let click = NSClickGestureRecognizer(target: document, action: #selector(CanvasDocumentView.clicked))
        click.delaysPrimaryMouseButtonEvents = false
        scroll.addGestureRecognizer(click)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context _: Context) {
        guard let document = scroll.documentView as? CanvasDocumentView else { return }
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
            (mounted, contents, stale, revision, pendingHeights, anchorBlock) = ([:], [:], [], -1, [:], nil)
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

    @objc func clicked() {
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
        let bottom = anchorBlock == nil && atBottom
        // the toggled block, else the topmost lead element in view, stays put while backfill or new heights move it
        let anchor = anchorBlock.flatMap { id in mounted[.block(id)].map { (CanvasElement.block(id), $0.frame.minY) } }
            ?? (bottom ? nil : mounted.filter { $0.value.frame.minX == Self.inset && $0.value.frame.maxY > visibleRect.minY }
                .min { $0.value.frame.minY < $1.value.frame.minY }.map { ($0.key, $0.value.frame.minY) })
        resizeToContent()
        reconcile(visible: visibleRect)
        (stale, restyle) = ([], false)
        if bottom {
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
        let wanted = layout.elements(in: rect, margin: Self.margin).filter {
            if case .rail = $0 { return false }
            return true
        }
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

    private func place(_ element: CanvasElement, _ layout: CanvasLayout) {
        guard let frame = layout.frame(of: element) else { return }
        let rect = CGRect(x: frame.x + Self.inset, y: frame.y + Self.inset, width: frame.width, height: frame.height)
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
        addSubview(host)
        mounted[element] = host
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
