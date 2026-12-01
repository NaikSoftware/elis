import Foundation

/// CanvasText is a block's collapsed text: short text whole, else its first three lines without markdown markers.
public enum CanvasText {
    public static let shortLimit = 160
    static let lineLimit = 240
    static let lines = 3

    public static func preview(_ text: String) -> (text: String, clamped: Bool) {
        if text.allSatisfy(\.isWhitespace) { return ("", false) }
        let head = text.prefix(shortLimit + 1)
        if head.count <= shortLimit, !head.contains(where: \.isNewline) { return (text, false) }
        var kept: [String] = []
        var rest = text[...]
        while kept.count < lines, !rest.isEmpty {
            let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
            if let stripped = strip(rest[..<end]) { kept.append(stripped) }
            rest = end == rest.endIndex ? "" : rest[rest.index(after: end)...]
        }
        if kept.isEmpty {
            let raw = text.split(whereSeparator: \.isNewline).lazy
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(lines)
            return (String(raw.joined(separator: "\n").prefix(shortLimit)), true)
        }
        return (kept.joined(separator: "\n"), true)
    }

    /// The line without its markers, nil when nothing is left or it is a code fence.
    private static func strip(_ line: Substring) -> String? {
        var rest = line.drop(while: \.isWhitespace)
        if rest.hasPrefix("```") || rest.hasPrefix("~~~") { return nil }
        while let next = dropMarker(rest) { rest = next.drop(while: \.isWhitespace) }
        let cut = String(rest.lazy.filter { !"*_`".contains($0) }.prefix(lineLimit))
        let trimmed = cut.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func dropMarker(_ text: Substring) -> Substring? {
        guard let first = text.first else { return nil }
        if first == "#" || first == ">" { return text.dropFirst() }
        if "-*+".contains(first), text.dropFirst().first?.isWhitespace == true { return text.dropFirst() }
        let digits = text.prefix(while: \.isASCII).prefix(while: \.isNumber)
        guard !digits.isEmpty, digits.count < 10 else { return nil }
        let after = text.dropFirst(digits.count)
        if let mark = after.first, mark == "." || mark == ")", after.dropFirst().first?.isWhitespace == true { return after.dropFirst() }
        return nil
    }
}
