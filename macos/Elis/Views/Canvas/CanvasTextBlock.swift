import ElisCore
import SwiftUI

/// The last 256 parsed markdown bodies by row id and text hash.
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
