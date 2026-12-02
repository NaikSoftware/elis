/// The canvas composer's slash command menu, as the phone's `slashMatches`.
public enum CanvasSlashMenu {
    /// The commands for a draft that is `/` and one word: prefix matches first, then substring ones, ignoring case.
    public static func matches(_ all: [ControlTranscriptCommand], typed: String) -> [ControlTranscriptCommand] {
        guard typed.hasPrefix("/"), !typed.contains(where: \.isWhitespace) else { return [] }
        let word = typed.dropFirst().lowercased()
        let prefix = all.filter { $0.name.lowercased().hasPrefix(word) }
        return prefix + all.filter { !$0.name.lowercased().hasPrefix(word) && $0.name.lowercased().contains(word) }
    }

    /// Whether a `/` draft runs a command that opens a panel in the terminal.
    public static func opensPanel(_ text: String, in all: [ControlTranscriptCommand]) -> Bool {
        guard text.hasPrefix("/") else { return false }
        let name = text.dropFirst().prefix { !$0.isWhitespace }
        return all.contains { $0.name == name && $0.panel == true }
    }
}
