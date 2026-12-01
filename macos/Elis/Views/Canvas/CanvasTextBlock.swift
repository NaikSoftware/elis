import ElisCore
import SwiftUI

/// CanvasTextBlock is a block's text: its `CanvasText.preview` clamped to three lines, or, expanded, the full markdown,
/// parsed off the main actor while the preview stays. Only the clamped text takes the click, so selecting inside the
/// expanded markdown never collapses it.
struct CanvasTextBlock: View {
    let blockID: String
    let text: String
    let preview: String
    let clamped: Bool
    let expanded: Bool
    let model: PaneCanvasModel
    let toggle: () -> Void
    @State private var parsed: [AssistantMarkdown.Block]?
    @Environment(\.canvasScale) private var scale

    var body: some View {
        if expanded, clamped {
            Group {
                if let blocks = parsed ?? model.markdown.blocks(blockID, text) {
                    AssistantMarkdown(text: text, parsed: blocks, scale: scale).textSelection(.enabled)
                } else {
                    line(preview)
                }
            }
            .task(id: text) { parsed = await model.markdownBlocks(blockID, text) }
        } else if clamped {
            line(preview.hasSuffix("…") ? preview : preview + " …")
                .contentShape(Rectangle())
                .onTapGesture(perform: toggle)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Shows the whole text")
        } else {
            line(preview).textSelection(.enabled)
        }
    }

    private func line(_ shown: String) -> some View {
        Text(verbatim: shown)
            .canvasFont(13)
            .lineLimit(3)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The last 256 parsed markdown bodies by block id and text hash.
struct CanvasMarkdownCache {
    static let capacity = 256
    private var entries: [String: [AssistantMarkdown.Block]] = [:]
    private var order: [String] = []

    static func key(_ id: String, _ text: String) -> String { "\(text.hashValue)|\(id)" }

    mutating func blocks(_ id: String, _ text: String) -> [AssistantMarkdown.Block]? {
        let key = Self.key(id, text)
        guard let blocks = entries[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return blocks
    }

    mutating func insert(_ blocks: [AssistantMarkdown.Block], _ id: String, _ text: String) {
        let key = Self.key(id, text)
        if entries.updateValue(blocks, forKey: key) == nil { order.append(key) }
        if order.count > Self.capacity { entries[order.removeFirst()] = nil }
    }
}

extension PaneCanvasModel {
    func markdownBlocks(_ id: String, _ text: String) async -> [AssistantMarkdown.Block] {
        if let hit = markdown.blocks(id, text) { return hit }
        let blocks = await Task.detached(priority: .userInitiated) { AssistantMarkdown.blocks(text) }.value
        markdown.insert(blocks, id, text)
        return blocks
    }
}
