import Foundation

/// One terminal cell: a grapheme cluster and the styles the Claude screen readers look at.
public struct ScreenCell: Sendable, Equatable {
    /// The grapheme cluster, "" for an empty cell.
    public var text: String
    /// nil: the default colour; an opaque key compared for equality only.
    public var fg: Int?
    public var bold: Bool, faint: Bool
    /// The right half of a wide character.
    public var spacer: Bool

    public init(_ text: String, fg: Int? = nil, bold: Bool = false, faint: Bool = false, spacer: Bool = false) {
        self.text = text
        self.fg = fg
        self.bold = bold
        self.faint = faint
        self.spacer = spacer
    }
}

/// An inclusive row range.
public struct ScreenRows: Sendable, Equatable {
    public var start: Int
    public var end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }
}

/// The screen Claude's live state is read from: styled rows, or plain screen text lines without styles.
/// A port of the phone's `mobile/lib/chat/grid.dart`.
public struct ScreenGrid: Sendable, Equatable {
    public let rows: [[ScreenCell]]
    public let colours: Bool

    public init(rows: [[ScreenCell]], colours: Bool = true) {
        self.rows = rows
        self.colours = colours
    }

    /// Screen text carries no SGR, so `bright` cannot tell a dim placeholder from a draft.
    public init(text: String) {
        self.init(rows: Self.lines(text).map { $0.map { ScreenCell(String($0)) } }, colours: false)
    }

    // Claude writes U+00A0 after its `❯`; anchors compare plain spaces
    /// Row `row` as text, spacers skipped and trailing blanks trimmed.
    public func text(_ row: Int) -> String { render(row) { $0.text.isEmpty } }

    /// Row `row` with faint cells as spaces, trailing blanks trimmed.
    public func bright(_ row: Int) -> String { render(row) { $0.text.isEmpty || $0.faint } }

    /// Row `row` with faint or coloured cells as spaces, trailing blanks trimmed: text typed in the default colour.
    public func plain(_ row: Int) -> String { render(row) { $0.text.isEmpty || $0.faint || (colours && $0.fg != nil) } }

    public var blank: Bool { rows.indices.allSatisfy { text($0).isEmpty } }

    /// `s` with all whitespace removed: the comparison form of every anchor, so wrapping never matters.
    public static func norm(_ s: String) -> String { s.replacing(whitespace, with: "") }

    /// A pattern with Dart's classes: ASCII `\w` and `\d`, `\s` with U+00A0, matched per Unicode scalar.
    static func regex(_ pattern: String, multiline: Bool = false) -> Regex<AnyRegexOutput> {
        do {
            let r = try Regex(pattern).matchingSemantics(.unicodeScalar).asciiOnlyWordCharacters().asciiOnlyDigits()
            return multiline ? r.anchorsMatchLineEndings() : r
        } catch {
            preconditionFailure("bad pattern \(pattern): \(error)")
        }
    }

    /// `s` split at every U+000A scalar, as Dart's `split('\n')` (a Character split keeps `\r\n` whole).
    static func lines(_ s: String) -> [[Unicode.Scalar]] {
        s.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(Array.init)
    }

    private func render(_ row: Int, blank: (ScreenCell) -> Bool) -> String {
        var s = String.UnicodeScalarView()
        for c in rows[row] where !c.spacer {
            s.append(contentsOf: blank(c) ? " ".unicodeScalars : c.text.unicodeScalars)
        }
        let trimmed = s.reversed().drop { Self.dartSpace($0) }.reversed().map { $0 == "\u{00A0}" ? " " : $0 }
        return String(String.UnicodeScalarView(trimmed))
    }

    /// Dart's `trimRight` set: Unicode White_Space plus U+FEFF.
    private static func dartSpace(_ c: Unicode.Scalar) -> Bool { c.properties.isWhitespace || c == "\u{FEFF}" }
}

private nonisolated(unsafe) let whitespace = ScreenGrid.regex(#"\s"#)
