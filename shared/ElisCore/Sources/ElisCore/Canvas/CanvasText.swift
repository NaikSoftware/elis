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
        if rest.allSatisfy({ "*_-".contains($0) || $0.isWhitespace }) { return nil }
        while let next = dropMarker(rest) { rest = next.drop(while: \.isWhitespace) }
        let trimmed = unemphasized(rest).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    private enum Side { case space, word, punct }

    /// Up to `lineLimit` characters without backticks and without `*`/`_` runs that open or close emphasis: a run whose
    /// two neighbours differ in class. `snake_case`, `src/**/*.swift` and `a * 2` keep theirs.
    private static func unemphasized(_ text: Substring) -> String {
        func side(_ char: Character?) -> Side {
            guard let char, !char.isWhitespace else { return .space }
            return char.isLetter || char.isNumber ? .word : .punct
        }
        var out = "", count = 0, previous: Character?
        var at = text.startIndex
        while at < text.endIndex, count < lineLimit {
            let char = text[at]
            guard char == "*" || char == "_" else {
                if char != "`" {
                    out.append(char)
                    count += 1
                }
                previous = char
                at = text.index(after: at)
                continue
            }
            let end = text[at...].firstIndex { $0 != char } ?? text.endIndex
            if side(previous) == side(end < text.endIndex ? text[end] : nil) {
                out += text[at..<end]
                count += text.distance(from: at, to: end)
            }
            previous = char
            at = end
        }
        return String(out.prefix(lineLimit))
    }

    private static func dropMarker(_ text: Substring) -> Substring? {
        guard let first = text.first else { return nil }
        if first == ">" { return text.dropFirst() }
        if first == "#" {
            let rest = text.drop { $0 == "#" }
            return rest.first.map(\.isWhitespace) ?? true ? rest : nil
        }
        if "-*+".contains(first), text.dropFirst().first?.isWhitespace == true { return text.dropFirst() }
        let digits = text.prefix(while: \.isASCII).prefix(while: \.isNumber)
        guard !digits.isEmpty, digits.count < 10 else { return nil }
        let after = text.dropFirst(digits.count)
        if let mark = after.first, mark == "." || mark == ")", after.dropFirst().first?.isWhitespace == true { return after.dropFirst() }
        return nil
    }
}
