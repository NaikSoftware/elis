import AppKit
import ElisCore
import SwiftUI

/// PaneCanvasView is the agent canvas standing in for a pane's terminal: its header and the scroller, or, until the
/// agent's transcript arrives, the empty state.
struct PaneCanvasView: View {
    let session: Session
    let model: PaneCanvasModel
    let store: AppStore
    let background: Color
    let foreground: Color
    var onClick: (() -> Void)?

    /// The canvas text scale is the page zoom ⌘+/⌘− and `font.*` step, which `canvas.zoom` reports.
    private var zoom: Double { HtmlOverlayRegistry.shared.zoom }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(foreground.opacity(0.10)).frame(height: 1)
            if session.canvas?.awaitingAgent != false {
                empty("waiting for the agent")
            } else {
                // a fresh Claude writes no transcript until its first message; that message's local row still shows
                if model.rows.isEmpty {
                    empty("no messages yet")
                } else {
                    CanvasScrollView(model: model, revision: model.revision, foreground: foreground, zoom: zoom, onClick: onClick)
                        .accessibilityIdentifier("canvas-scroll")
                }
                CanvasPromptBlock(model: model, session: session, foreground: foreground)
                CanvasComposer(model: model, session: session, store: store, foreground: foreground)
                Rectangle().fill(foreground.opacity(0.10)).frame(height: 1)
                CanvasNowStrip(model: model, statusLine: model.statusLine, limitBanner: model.limit)
            }
        }
        .environment(\.canvasScale, zoom)
        // the terminal theme, not the macOS appearance, as AssistantView does: the header and composer are system controls
        .environment(\.colorScheme, GhosttyApp.shared.terminalThemeIsDark ? .dark : .light)
        .foregroundStyle(foreground)
        // opaque and hit-testable, so no click reaches the hidden terminal beneath
        .background { ZStack { background; CanvasKeySink(model: model, session: session, onClick: onClick) } }
        .onChange(of: CanvasRebuildKey(revision: model.feed.state.revision, zoom: zoom), initial: true) {
            model.store = store
            model.rebuild()
        }
        .accessibilityIdentifier("agent-canvas")
    }

    private func empty(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(foreground.opacity(0.55))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("canvas-empty")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(session.displayName)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            if let notice = model.feed.state.notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(foreground.opacity(0.65))
                    .lineLimit(1)
                    .accessibilityIdentifier("canvas-notice")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CanvasRebuildKey: Equatable {
    let revision: Int
    let zoom: Double
}

/// CanvasKeySink is the canvas's first responder when the composer cannot take it, so the hidden terminal never keeps it.
private struct CanvasKeySink: NSViewRepresentable {
    let model: PaneCanvasModel
    let session: Session
    let onClick: (() -> Void)?

    func makeNSView(context _: Context) -> SinkView {
        let view = SinkView()
        configure(view)
        return view
    }

    func updateNSView(_ view: SinkView, context _: Context) { configure(view) }

    private func configure(_ view: SinkView) {
        view.model = model
        view.session = session
        view.onClick = onClick
        model.keySink = view
    }

    final class SinkView: NSView {
        weak var model: PaneCanvasModel?
        weak var session: Session?
        var onClick: (() -> Void)?
        private var keyObserver: NSObjectProtocol?

        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observeKey()
            guard let window, model?.focusPending == true, session?.canvasOwnsKeys == true else { return }
            model?.focusPending = false
            window.makeFirstResponder(self)
        }

        override func mouseDown(with event: NSEvent) {
            onClick?()
            window?.makeFirstResponder(self)
        }

        /// Returning to the window while its canvas has the keys counts as seeing the session, as a refocused pane does.
        private func observeKey() {
            keyObserver.map(NotificationCenter.default.removeObserver)
            keyObserver = nil
            guard let window else { return }
            keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window,
                                                                 queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let session = self?.session, let store = self?.model?.store,
                          CanvasRegistry.shared.keysFocused(session) else { return }
                    store.markSeen(session.id)
                    NotificationManager.shared.clearDelivered(sessionID: session.id)
                }
            }
        }
    }
}
