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

    var body: some View {
        ZStack {
            if hosted, session.paneCanvasVisible(pane) {
                let model = CanvasRegistry.shared.model(for: session)
                PaneCanvasView(session: session, model: model, store: store, background: background, foreground: foreground)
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
    }
}

private struct CanvasFeedKey: Hashable {
    let model: ObjectIdentifier
    let live: Bool
}
