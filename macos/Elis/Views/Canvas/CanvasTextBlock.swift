import ElisCore
import SwiftUI

/// CanvasTextBlock is a block's text: its `CanvasText.preview` clamped to three lines, or, expanded, the full markdown.
/// Only the clamped text takes the click, so selecting inside the expanded markdown never collapses it.
struct CanvasTextBlock: View {
    let text: String
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        let preview = CanvasText.preview(text)
        if expanded, preview.clamped {
            AssistantMarkdown(text: text)
                .textSelection(.enabled)
        } else if preview.clamped {
            line(preview.text.hasSuffix("…") ? preview.text : preview.text + " …")
                .contentShape(Rectangle())
                .onTapGesture(perform: toggle)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Shows the whole text")
        } else {
            line(preview.text)
                .textSelection(.enabled)
        }
    }

    private func line(_ shown: String) -> some View {
        Text(verbatim: shown)
            .font(.system(size: 13))
            .lineLimit(3)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
