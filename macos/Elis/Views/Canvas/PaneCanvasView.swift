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

    private var level: CanvasLevel { session.canvas?.level ?? .turn }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(foreground.opacity(0.10)).frame(height: 1)
            if session.canvas?.awaitingAgent != false || model.feed.state.items.isEmpty {
                Text("waiting for the agent")
                    .foregroundStyle(foreground.opacity(0.55))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("canvas-empty")
            } else {
                CanvasScrollView(model: model, revision: model.revision, foreground: foreground, onClick: onClick)
                    .accessibilityIdentifier("canvas-scroll")
            }
        }
        .foregroundStyle(foreground)
        // opaque and hit-testable, so no click reaches the hidden terminal beneath
        .background { ZStack { background; CanvasKeySink(model: model, session: session, onClick: onClick) } }
        .onChange(of: CanvasRebuildKey(revision: model.feed.state.revision, level: level), initial: true) {
            model.rebuild(level: level)
        }
        .onChange(of: model.feed.agentItems) { model.rebuild(level: level) }
        .accessibilityIdentifier("agent-canvas")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text(session.displayName)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Picker("Level", selection: Binding(get: { level }, set: { store.setCanvasLevel($0, forSession: session.id) })) {
                    Text("Overview").tag(CanvasLevel.overview)
                    Text("Turn").tag(CanvasLevel.turn)
                    Text("Event").tag(CanvasLevel.event)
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
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

private struct CanvasRebuildKey: Equatable {
    let revision: Int
    let level: CanvasLevel
}

/// CanvasKeySink is the canvas's first responder until the composer exists, so the hidden terminal never keeps it.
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

        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, model?.focusPending == true, session?.canvasOwnsKeys == true else { return }
            model?.focusPending = false
            window.makeFirstResponder(self)
        }

        override func mouseDown(with event: NSEvent) {
            onClick?()
            window?.makeFirstResponder(self)
        }
    }
}
