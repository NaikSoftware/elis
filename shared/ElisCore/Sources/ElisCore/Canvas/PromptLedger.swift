/// Port of `prompt_ledger.dart`: every card shown, per call id, after its dialog is gone — answered here, stopped,
/// or closed on the computer. `blocked` (exited or stale) clears every mark.
public struct PromptLedger: Sendable, Equatable {
    public static let closedText = "Closed on the computer"

    private var shownIDs: Set<String> = [], answeredIDs: Set<String> = [], stoppedIDs: Set<String> = []
    private var marked: Set<String> = []
    private var spentIDs: Set<String> = [] // shown, then the input box came back: its dialog is over
    private var off: [String: Int] = [:] // consecutive grids whose dialog is not this call's

    public init() {}

    public mutating func shown(_ id: String) { shownIDs.insert(id) }

    public mutating func answered(_ id: String) {
        answeredIDs.insert(id)
        marked.remove(id)
    }

    public mutating func stopped(_ id: String) { stoppedIDs.insert(id) }

    public func suppressed(_ id: String) -> Bool { stoppedIDs.contains(id) }

    /// Answered here or closed: the pending list lags the screen, so such a call must never anchor again.
    public func spent(_ id: String) -> Bool { answeredIDs.contains(id) || spentIDs.contains(id) }

    public func mark(_ toolID: String, blocked: Bool) -> String? { !blocked && marked.contains(toolID) ? Self.closedText : nil }

    public mutating func read(_ grid: ScreenGrid, pending: [ControlTranscriptPending], blocked: Bool) {
        if grid.blank { return } // a resync replaying, or nothing drawn yet
        if blocked {
            marked.removeAll()
            off.removeAll()
            return
        }
        if ClaudeScreen.read(grid).bottomStack {
            stoppedIDs.removeAll()
            spentIDs.formUnion(shownIDs)
        }
        let d = PromptDialog.read(grid)
        for c in pending where shownIDs.contains(c.id) {
            if let d, PromptMatch.anchored(d, c) {
                off[c.id] = nil
                marked.remove(c.id)
            } else {
                let n = (off[c.id] ?? 0) + 1
                off[c.id] = n
                if n >= 2 && !answeredIDs.contains(c.id) { marked.insert(c.id) }
            }
        }
    }

    /// `switched`: the feed saw a reset or a new held transcript.
    public mutating func feed(pending: [ControlTranscriptPending], switched: Bool, blocked: Bool) {
        if switched {
            self = PromptLedger()
        } else {
            let open = Set(pending.map(\.id))
            shownIDs.formIntersection(open)
            answeredIDs.formIntersection(open)
            stoppedIDs.formIntersection(open)
            marked.formIntersection(open)
            spentIDs.formIntersection(open)
            off = off.filter { open.contains($0.key) }
        }
        if blocked { marked.removeAll() }
    }
}
