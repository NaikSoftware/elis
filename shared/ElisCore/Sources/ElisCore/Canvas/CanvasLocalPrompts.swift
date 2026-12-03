import Foundation

/// A composer prompt shown before its transcript item arrives.
public struct CanvasLocalPrompt: Equatable, Sendable {
    public enum State: String, Sendable { case sending, queued, failed }

    public var id: String
    public var text: String
    /// When the send began, or when the prompt left Claude's queue; the timeout counts from it.
    public var sentAt: Date
    public var state: State

    public static let timeout: TimeInterval = 30

    public init(id: String, text: String, sentAt: Date, state: State) {
        self.id = id
        self.text = text
        self.sentAt = sentAt
        self.state = state
    }

    /// `items` are only those paged since the last call: each confirms at most one prompt, oldest first.
    public static func reconcile(_ local: [CanvasLocalPrompt], items: [ControlTranscriptItem], queued: [String]?, now: Date)
        -> [CanvasLocalPrompt] {
        var candidates = items.compactMap { item in typed(item).map { (key: ScreenGrid.norm($0), clipped: item.clipped == true) } }
        var queue = (queued ?? []).map(ScreenGrid.norm)
        var kept: [CanvasLocalPrompt] = []
        for var prompt in local {
            let key = ScreenGrid.norm(prompt.text)
            if let found = candidates.firstIndex(where: { $0.key == key || ($0.clipped && !$0.key.isEmpty && key.hasPrefix($0.key)) }) {
                candidates.remove(at: found)
                continue
            }
            if let slot = queue.firstIndex(of: key) {
                queue.remove(at: slot)
                prompt.state = .queued
            } else if prompt.state == .queued {
                // the dequeue is written before its delivery item, so a page can fall between them
                (prompt.state, prompt.sentAt) = (.sending, now)
            } else if prompt.state == .sending, now.timeIntervalSince(prompt.sentAt) >= timeout {
                prompt.state = .failed
            }
            kept.append(prompt)
        }
        return kept
    }

    /// What the user typed for a prompt item; a slash command and a `!` shell command arrive as their own items.
    private static func typed(_ item: ControlTranscriptItem) -> String? {
        switch item.kind {
        case "user": item.text
        case "command": "/" + [item.name, item.args].compactMap { $0 }.joined(separator: " ")
        case "bash": item.text.map { "!" + $0 }
        default: nil
        }
    }
}

/// The canvas's pending prompts and how far into the lead transcript they were matched.
public struct CanvasLocalPrompts: Equatable, Sendable {
    public private(set) var prompts: [CanvasLocalPrompt] = []
    private var held: String?
    private var seen = Int.min

    public init() {}

    /// The next instant a `sending` prompt times out; nothing in the feed changes when a paste never sent.
    public var expiry: Date? {
        prompts.filter { $0.state == .sending }.map { $0.sentAt + CanvasLocalPrompt.timeout }.min()
    }

    /// A new send clears failed prompts, so a failure lasts until the user acts again.
    public mutating func append(_ text: String, now: Date) -> String {
        let id = UUID().uuidString
        prompts.removeAll { $0.state == .failed }
        prompts.append(CanvasLocalPrompt(id: id, text: text, sentAt: now, state: .sending))
        return id
    }

    public mutating func remove(_ id: String) { prompts.removeAll { $0.id == id } }

    /// Removes the prompt `append(to:)` drew as `blockID`.
    public mutating func dismiss(block blockID: String) { prompts.removeAll { "local-" + $0.id == blockID } }

    /// Folds the lead feed in; `items` sorted by `at` as `CanvasFeedState` keeps them, and a new `held` counts all as new.
    public mutating func update(held: String?, items: [ControlTranscriptItem], queued: [String]?, now: Date) {
        let same = held == self.held
        let start = same ? (items.lastIndex { $0.at <= seen }.map { $0 + 1 } ?? 0) : 0
        (self.held, seen) = (held, items.last?.at ?? (same ? seen : .min))
        guard !prompts.isEmpty else { return }
        prompts = CanvasLocalPrompt.reconcile(prompts, items: Array(items[start...]), queued: queued, now: now)
    }

    /// User rows drawn after the transcript's rows.
    public var rows: [CanvasChatRow] {
        prompts.map { prompt in
            var item = ControlTranscriptItem(kind: "user", uuid: "local-" + prompt.id, at: 0)
            item.text = prompt.text
            return CanvasChatRow(id: item.uuid, item: item, local: prompt.state)
        }
    }

    /// Prompt blocks after the lead's last block, in no turn, so no strip or overview row counts them.
    public func append(to model: inout CanvasModel) {
        let at = model.blocks.last { $0.lane == .lead }?.at ?? 0
        for prompt in prompts {
            var block = CanvasBlock(id: "local-" + prompt.id, kind: .prompt, turn: model.turns.count, lane: .lead, at: at, text: prompt.text)
            block.local = prompt.state
            model.blocks.append(block)
        }
    }
}
