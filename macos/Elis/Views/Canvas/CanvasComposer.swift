import AppKit
import ElisCore
import SwiftUI

/// CanvasComposer is the assistant's composer under the canvas, typing into the agent pane; no tags, no `@`.
struct CanvasComposer: View {
    let model: PaneCanvasModel
    let session: Session
    let store: AppStore
    let foreground: Color
    @State private var state: AssistantComposerState
    @Environment(\.colorScheme) private var scheme

    init(model: PaneCanvasModel, session: Session, store: AppStore, foreground: Color) {
        (self.model, self.session, self.store, self.foreground) = (model, session, store, foreground)
        let state = AssistantComposerState()
        state.text = CanvasRegistry.shared.drafts[session.id] ?? ""
        _state = State(initialValue: state)
    }

    var body: some View {
        let refusal = model.inputRefusal
        VStack(alignment: .leading, spacing: 4) {
            AssistantComposer(driver: driver, store: store, state: state, editable: refusal == nil)
                .frame(height: CGFloat(state.lines) * AssistantComposerTextView.lineHeight)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(foreground.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(foreground.opacity(state.focused ? 0.30 : 0.14)) }
                .opacity(refusal == nil ? 1 : 0.5)
                .overlay(alignment: .topLeading) { AssistantCompletionPanel(state: state, dark: scheme == .dark, inset: 10) }
            // a stop reason whose prompt has closed stays here, where the block was
            if let note = refusal ?? model.composerNote ?? (model.prompt == .none ? model.promptReason : nil) {
                Text(verbatim: note)
                    .canvasFont(11)
                    .foregroundStyle(foreground.opacity(0.6))
                    .accessibilityIdentifier("canvas-composer-note")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .onDisappear { [state, id = session.id] in CanvasRegistry.shared.drafts[id] = state.text.isEmpty ? nil : state.text }
    }

    private var driver: AssistantComposerDriver {
        AssistantComposerDriver(
            placeholder: "Message Claude…", identifier: "canvas-composer",
            focusName: .elisFocusCanvasComposer, focusObject: session,
            mayFocus: { [weak model, weak session, weak store] in
                guard let model, let session, let store else { return false }
                return store.selectedSessionID == session.id && session.canvasOwnsKeys && model.composerMayFocus(store)
                    && model.inputRefusal == nil
            },
            directory: { nil },
            send: { [weak model, state] text in
                guard await model?.send(prompt: text) == true else { return false }
                // a panel command unmounts the field before it clears, which would keep the sent text as the draft
                if state.text.trimmingCharacters(in: .whitespacesAndNewlines) == text { state.text = "" }
                return true
            },
            commands: { [weak model] in model?.feed.state.commands ?? [] },
            keyTyped: { [weak model] in model?.noteInput(.other) })
    }
}
