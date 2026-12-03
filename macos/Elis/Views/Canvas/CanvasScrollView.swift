import AppKit
import ElisCore
import SwiftUI

/// CanvasScrollView scrolls the chat in AppKit, so only the rows near the viewport exist as views.
struct CanvasScrollView: NSViewRepresentable {
    let model: PaneCanvasModel
    /// `model.revision`, passed in so a rebuild reaches `updateNSView` without observation tracking.
    let revision: Int
    let foreground: Color
    /// The text scale every hosted row draws at; the layout is already laid out for it.
    let zoom: Double
    var onClick: (() -> Void)?

    func makeNSView(context _: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.allowsMagnification = false
        let document = CanvasDocumentView(model: model)
        scroll.documentView = document
        // a recognizer sees clicks the hosted rows handle themselves, which a mouseDown override would not
        let click = NSClickGestureRecognizer(target: document, action: #selector(CanvasDocumentView.clicked(_:)))
        click.delaysPrimaryMouseButtonEvents = false
        scroll.addGestureRecognizer(click)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context _: Context) {
        guard let document = scroll.documentView as? CanvasDocumentView else { return }
        document.onClick = onClick
        document.style = CanvasStyle(foreground: foreground, scheme: GhosttyApp.shared.terminalThemeIsDark ? .dark : .light, scale: zoom)
        document.model = model
        document.update()
    }
}

/// The environment a hosted row cannot inherit from the SwiftUI tree around the scroller.
struct CanvasStyle: Equatable {
    var foreground: Color
    var scheme: ColorScheme
    /// The text scale, the page zoom `⌘+`/`⌘−` step.
    var scale = 1.0
}

extension EnvironmentValues {
    @Entry var canvasScale = 1.0
}

extension View {
    /// canvasFont is the system font at `size` times the canvas text scale.
    func canvasFont(_ size: Double, weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(CanvasFont(size: size, weight: weight, design: design))
    }
}

private struct CanvasFont: ViewModifier {
    let size: Double
    let weight: Font.Weight
    let design: Font.Design
    @Environment(\.canvasScale) private var scale

    func body(content: Content) -> some View {
        content.font(.system(size: size * scale, weight: weight, design: design))
    }
}

/// CanvasDocumentView is the flipped document: it holds one `NSHostingView` per row within 600 pt of the viewport
/// and feeds each row's fitted height back into the layout.
final class CanvasDocumentView: NSView {
    static let inset = 14.0
    static let margin = 600.0

    var model: PaneCanvasModel {
        didSet {
            guard model !== oldValue else { return }
            for view in mounted.values { view.removeFromSuperview() }
            (mounted, contents, stale, revision, switches, pendingHeights, anchorRow) = ([:], [:], [], -1, -1, [:], nil)
            DispatchQueue.main.async { [weak self] in self?.reportWidth() }
        }
    }
    var style = CanvasStyle(foreground: .primary, scheme: .dark) {
        didSet { if style != oldValue { restyle = true } }
    }
    var onClick: (() -> Void)?
    private(set) var mounted: [String: NSView] = [:]
    private var contents: [String: CanvasRowContent] = [:]
    /// Mounted rows whose content a revision may have changed; each is re-read once.
    private var stale: Set<String> = []
    private var revision = -1
    private var switches = -1
    private var restyle = false
    /// The row an expand or collapse changed, held in place until the next rebuild instead of following the bottom.
    private var anchorRow: String?
    private var pendingHeights: [String: Double] = [:]
    private var flushScheduled = false
    /// Arrived rows mounted by this update, faded once it has scrolled.
    private var arriving: [NSView] = []

    init(model: PaneCanvasModel) {
        self.model = model
        super.init(frame: .zero)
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
        DispatchQueue.main.async { [weak self] in self?.reportWidth() }
    }

    @objc private func clipChanged() { reconcile(visible: visibleRect) }

    @objc private func clipResized() {
        resizeToContent()
        reconcile(visible: visibleRect)
        // a relayout inside the resize's layout pass would move views mid-layout
        DispatchQueue.main.async { [weak self] in self?.reportWidth() }
    }

    /// reportWidth gives the model the viewport width; `update` keeps the topmost row in view in place.
    private func reportWidth() {
        guard let clip = enclosingScrollView?.contentView, model.setViewportWidth(clip.bounds.width - 2 * Self.inset) else { return }
        update()
    }

    @objc func clicked(_: NSClickGestureRecognizer) {
        onClick?()
        guard let window, let sink = model.keySink else { return }
        let responder = window.firstResponder as? NSView
        if responder.map({ !$0.isDescendant(of: enclosingScrollView ?? self) }) ?? true { window.makeFirstResponder(sink) }
    }

    /// update follows a model revision: new frames, fresh content for every mounted row, and the bottom kept in view
    /// or, scrolled up, the read row kept where it was.
    func update() {
        if model.revision != revision {
            stale = Set(mounted.keys)
            anchorRow = model.toggled
        }
        if restyle { stale = Set(mounted.keys) }
        revision = model.revision
        // a new transcript shares no row with the old one, so nothing of the read position is left to keep
        let bottom = model.switches != switches || (anchorRow == nil && atBottom)
        switches = model.switches
        let layout = model.layout
        // the toggled row, else the topmost row in view the new layout still has, stays put while backfill or new heights move it
        let anchor = anchorRow.flatMap { id in mounted[id].map { (id, $0.frame.minY) } }
            ?? (bottom ? nil : mounted.filter { $0.value.frame.maxY > visibleRect.minY && layout.frame(of: $0.key) != nil }
                .min { $0.value.frame.minY < $1.value.frame.minY }.map { ($0.key, $0.value.frame.minY) })
        resizeToContent()
        reconcile(visible: visibleRect)
        (stale, restyle) = ([], false)
        if bottom {
            scrollToBottom()
        } else if let (id, was) = anchor, let now = layout.frame(of: id), abs(now.y + Self.inset - was) > 0.5 {
            scroll(NSPoint(x: visibleRect.minX, y: max(0, visibleRect.minY + now.y + Self.inset - was)))
        }
        fadeArrivals()
    }

    /// fadeArrivals fades in the arrived rows the viewport shows once the update has scrolled; one off screen, or
    /// mounted later by a scroll, appears still.
    private func fadeArrivals() {
        defer { (arriving, model.arrived) = ([], []) }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        for host in arriving where host.superview === self && host.frame.intersects(visibleRect) {
            host.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                host.animator().alphaValue = 1
            }
        }
    }

    /// reconcile mounts the rows near `visible` (document coordinates) and removes the rest; a mounted row only
    /// moves, unless `update` marked it stale.
    func reconcile(visible: CGRect) {
        let layout = model.layout
        let rect = CanvasRect(x: 0, y: visible.minY - Self.inset, width: layout.width, height: visible.height)
        let wanted = layout.rows(in: rect, margin: Self.margin)
        let keep = Set(wanted)
        for (id, view) in mounted where !keep.contains(id) {
            view.removeFromSuperview()
            mounted[id] = nil
            contents[id] = nil
            stale.remove(id)
        }
        for id in wanted { place(id, layout) }
    }

    func scroll(toRow id: String) {
        guard let frame = model.layout.frame(of: id) else { return }
        scroll(NSPoint(x: visibleRect.minX, y: max(0, frame.y + Self.inset - 8)))
    }

    private func place(_ id: String, _ layout: CanvasChatLayout) {
        guard let frame = layout.frame(of: id) else { return }
        // the real width, not the layout's 20 pt step, so a right-aligned bubble ends where the composer does
        let rect = CGRect(x: Self.inset, y: frame.y + Self.inset, width: max(0, bounds.width - 2 * Self.inset), height: frame.height)
        let view = mounted[id]
        if let view, view.frame != rect { view.frame = rect }
        if view != nil, !stale.contains(id) { return }
        stale.remove(id)
        guard let content = model.content(for: id) else { return }
        if view != nil, !restyle, contents[id] == content { return }
        contents[id] = content
        let root = CanvasRowHost(content: content, model: model, style: style) { [weak self] in self?.report(id, height: $0) }
        if let host = view as? NSHostingView<CanvasRowHost> {
            host.rootView = root
            return
        }
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        host.frame = rect
        addSubview(host)
        mounted[id] = host
        if model.arrived.contains(id) { arriving.append(host) }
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
        let bottom = anchorRow == nil && atBottom
        var shift = 0.0, changed = false
        // frames from before this flush: a height set earlier in the loop would move the rows below it
        let layout = model.layout
        for (id, height) in pendingHeights {
            guard let frame = layout.frame(of: id), abs(frame.height - height) > 0.5 else { continue }
            model.setMeasuredHeight(height, of: id)
            changed = true
            // growth above the viewport would push what the reader is looking at down
            if frame.maxY <= top { shift += height - frame.height }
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
        let clip = enclosingScrollView?.contentView.bounds.size ?? .zero
        // the layout ends with one row gap, which the bottom inset replaces
        let height = model.layout.contentHeight - CanvasChatLayout.gap + 2 * Self.inset
        let wanted = NSSize(width: clip.width, height: max(height, clip.height))
        if frame.size != wanted { setFrameSize(wanted) }
    }

    private func scrollToBottom() {
        guard let clip = enclosingScrollView?.contentView else { return }
        scroll(NSPoint(x: clip.bounds.minX, y: max(0, frame.height - clip.bounds.height)))
    }
}
