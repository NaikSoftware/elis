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

    private var level: CanvasLevel { session.canvas?.level ?? .detail }
    /// The canvas text scale is the page zoom ⌘+/⌘− and `font.*` step, which `canvas.zoom` reports.
    private var zoom: Double { HtmlOverlayRegistry.shared.zoom }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(foreground.opacity(0.10)).frame(height: 1)
            if session.canvas?.awaitingAgent != false {
                empty("waiting for the agent")
            } else {
                // a fresh Claude writes no transcript until its first message; that message's local block still shows
                if model.model.blocks.isEmpty {
                    empty("no messages yet")
                } else {
                    HStack(spacing: 0) {
                        CanvasScrollView(model: model, revision: model.revision, foreground: foreground, zoom: zoom, onClick: onClick)
                            .accessibilityIdentifier("canvas-scroll")
                        CanvasOrbit(model: model)
                    }
                    .overlay { CanvasFlights(model: model) }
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
        .onChange(of: CanvasRebuildKey(revision: model.feed.state.revision, level: level, zoom: zoom), initial: true) {
            model.store = store
            model.rebuild(level: level)
        }
        .onChange(of: model.feed.agentItems) { model.rebuild(level: level) }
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
            HStack(spacing: 12) {
                Text(session.displayName)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if model.replay != nil { CanvasReplayControl(model: model) }
                Picker("Level", selection: Binding(get: { level }, set: { model.setLevel($0, anchor: nil) })) {
                    Text("Overview").tag(CanvasLevel.overview)
                    Text("Detail").tag(CanvasLevel.detail)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("canvas-level")
            }
            if let notice = model.feed.state.notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(foreground.opacity(0.65))
                    .lineLimit(1)
                    .accessibilityIdentifier("canvas-notice")
            }
            if !model.pins.isEmpty { shelf }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    /// The pinned blocks, one capsule each; a click shows the block, and one a replay has not reached yet is disabled.
    private var shelf: some View {
        // `shows` reads the block index, which changes with each rebuild
        _ = model.revision
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(model.pins) { pin in
                    Button { model.reveal(pin.id) } label: {
                        Label { Text(verbatim: pin.title).lineLimit(1).truncationMode(.tail) } icon: { Image(systemName: "pin.fill") }
                            .font(.system(size: 11))
                            .frame(maxWidth: 220)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(foreground.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.shows(pin.id))
                    .accessibilityIdentifier("canvas-pin-shelf-\(pin.id)")
                }
            }
        }
        .accessibilityIdentifier("canvas-pins")
    }
}

/// The header's replay control while a replay runs: the speed and ■. It drives the replay clock, paused off screen.
private struct CanvasReplayControl: View {
    let model: PaneCanvasModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let replay = model.replay ?? CanvasReplay(from: 0, speed: 1)
        TimelineView(.animation(minimumInterval: reduceMotion ? 1 : 1.0 / 30, paused: !model.onScreen)) { context in
            HStack(spacing: 6) {
                Text(verbatim: "replay \(replay.from) ▶").font(.system(size: 11)).opacity(0.7)
                Picker("Speed", selection: Binding(get: { replay.speed }, set: { model.setReplaySpeed($0) })) {
                    Text(verbatim: "1×").tag(1)
                    Text(verbatim: "3×").tag(3)
                    Text(verbatim: "10×").tag(10)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("canvas-replay-speed")
                Button { model.stopReplay() } label: { Text(verbatim: "■") }
                    .help("Stop the replay")
                    .accessibilityLabel("stop replay")
                    .accessibilityIdentifier("canvas-replay-stop")
            }
            .onChange(of: context.date) { _, date in model.tick(date, reduceMotion: reduceMotion) }
        }
    }
}

private struct CanvasRebuildKey: Equatable {
    let revision: Int
    let level: CanvasLevel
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
