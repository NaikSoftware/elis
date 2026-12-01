import ElisCore
import SwiftUI

/// PaneCanvasHost is the always-present canvas child of a pane: it builds the canvas only while the pane shows
/// it, so the deck's shape never changes. `hosted` is false while zoom hosts that pane elsewhere.
struct PaneCanvasHost: View {
    let session: Session
    let pane: OverlayPane
    var hosted = true
    let shown: Bool
    let visible: Bool
    let store: AppStore
    let background: Color
    let foreground: Color
    /// Whether a click moves split focus to this pane; false in the zoom host, which must not write `splitFocused`.
    var focusesPane = true
    @State private var model: PaneCanvasModel?

    private var canvased: Bool { hosted && session.paneCanvasVisible(pane) }

    var body: some View {
        ZStack {
            if canvased, let model, model.paneIdentity == session.canvas?.pane {
                PaneCanvasView(session: session, model: model, store: store, background: background, foreground: foreground,
                               onClick: paneClick)
                    // a background session's canvas stays built at opacity 0 but does not poll
                    .task(id: CanvasFeedKey(model: ObjectIdentifier(model), live: shown && visible)) {
                        guard shown && visible else { return }
                        model.appeared()
                        defer { model.disappeared() }
                        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
                    }
            }
        }
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown && visible)
        // the registry is not observed, so the model is fetched here rather than during the body
        .task(id: canvased ? session.canvas?.pane : nil) {
            if canvased {
                model = CanvasRegistry.shared.model(for: session)
            } else if session.canvas == nil {
                CanvasRegistry.shared.release(session: session.id)
            }
        }
        .onDisappear {
            if store.session(withID: session.id) == nil || session.canvas == nil {
                CanvasRegistry.shared.release(session: session.id)
            }
        }
    }

    private var paneClick: (() -> Void)? {
        guard focusesPane else { return nil }
        return focusPane
    }

    private func focusPane() {
        store.session(withID: session.id)?.splitFocused = pane == .right
        store.markSeen(session.id)
    }
}

private struct CanvasFeedKey: Hashable {
    let model: ObjectIdentifier
    let live: Bool
}
