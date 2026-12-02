/// CanvasPile words a folded run of tool calls as the phone's Chat does (`runLabel`, `_runMark`).
public enum CanvasPile {
    /// The first three distinct tool names, an MCP tool by the part after its last `__`, then how many calls remain.
    public static func label(_ chips: [CanvasChip]) -> String {
        var names: [String] = []
        for chip in chips {
            let name = chip.name.components(separatedBy: "__").last ?? chip.name
            if !names.contains(name) { names.append(name) }
            if names.count == 3 { break }
        }
        let rest = chips.count - names.count
        let list = names.joined(separator: ", ")
        return rest == 0 ? list : "\(list) and \(rest) other \(rest == 1 ? "call" : "calls")"
    }

    public static func mark(_ chips: [CanvasChip]) -> String {
        if chips.contains(where: \.running) { return "◯ running" }
        let failed = chips.filter { $0.failed || $0.denial != nil }.count
        return failed > 0 ? "✗ \(failed)" : "✓"
    }
}
