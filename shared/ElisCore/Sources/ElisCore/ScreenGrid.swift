import Foundation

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

public struct ScreenRows: Sendable, Equatable {
    public var start: Int
    public var end: Int

    public init(start: Int, end: Int) {
        self.start = start
        self.end = end
    }
}

/// The screen Claude's live state is read from: styled rows, or plain screen text lines without styles.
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

    /// Row `row` as text, spacers skipped and trailing blanks trimmed.
    public func text(_ row: Int) -> String { render(row) { $0.text.isEmpty } }

    /// Row `row` with faint cells as spaces, trailing blanks trimmed.
    public func bright(_ row: Int) -> String { render(row) { $0.text.isEmpty || $0.faint } }

    /// Row `row` with faint or coloured cells as spaces, trailing blanks trimmed: text typed in the default colour.
    public func plain(_ row: Int) -> String { render(row) { $0.text.isEmpty || $0.faint || (colours && $0.fg != nil) } }

    public var blank: Bool { rows.indices.allSatisfy { text($0).isEmpty } }

    /// `s` with all whitespace removed: the comparison form of every anchor, so wrapping never matters.
    public static func norm(_ s: String) -> String { s.replacing(whitespace, with: "") }

    static func regex(_ pattern: String, multiline: Bool = false) -> Regex<AnyRegexOutput> {
        do {
            let r = try Regex(pattern).matchingSemantics(.unicodeScalar).asciiOnlyWordCharacters().asciiOnlyDigits()
                .wordBoundaryKind(.simple)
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
        // Claude writes U+00A0 after its `❯`; anchors compare plain spaces
        let trimmed = s.reversed().drop { Self.dartSpace($0) }.reversed().map { $0 == "\u{00A0}" ? " " : $0 }
        return String(String.UnicodeScalarView(trimmed))
    }

    static func dartSpace(_ c: Unicode.Scalar) -> Bool { c.properties.isWhitespace || c == "\u{FEFF}" }
}

extension ScreenGrid {
    /// SGR-only lines, as `zmx screen --vt` or `tmux capture-pane -p -e` give them; colours true.
    /// Nil when there are more lines than `rows` or a row decodes wider than `columns`. A trailing empty line is dropped.
    public init?(vt: String, columns: Int, rows: Int) {
        var lines = ScreenGrid.lines(vt)
        if lines.count > 1 && lines.last?.isEmpty == true { lines.removeLast() }
        guard lines.count <= rows else { return nil }
        var sgr = Sgr()
        var grid: [[ScreenCell]] = []
        // tmux carries SGR state across lines, so it is never reset at a newline
        for runes in lines {
            var cells: [ScreenCell] = []
            var i = 0
            while i < runes.count {
                let ch = runes[i].value
                let next = i + 1 < runes.count ? runes[i + 1].value : nil
                if ch == 0x1b && next == 0x5b {
                    // CSI: parameters up to the final byte 0x40..0x7e
                    var j = i + 2
                    while j < runes.count && !(0x40...0x7e).contains(runes[j].value) { j += 1 }
                    if j < runes.count && runes[j] == "m" {
                        sgr.apply(String(String.UnicodeScalarView(runes[(i + 2)..<j])))
                    }
                    i = j + 1
                } else if ch == 0x1b && next == 0x5d {
                    // OSC (an OSC 8 link): up to BEL or ESC \
                    var j = i + 2
                    while j < runes.count && runes[j].value != 7 && !(runes[j].value == 0x1b && j + 1 < runes.count && runes[j + 1].value == 0x5c) {
                        j += 1
                    }
                    i = j < runes.count && runes[j].value == 7 ? j + 1 : j + 2
                } else if ch == 0x1b {
                    i += 2
                } else if ch < 0x20 {
                    i += 1
                } else {
                    cells.append(ScreenCell(String(runes[i]), fg: sgr.fg, bold: sgr.bold, faint: sgr.faint))
                    i += 1
                }
            }
            guard cells.count <= columns else { return nil }
            grid.append(cells)
        }
        self.init(rows: grid)
    }
}

private struct Sgr {
    var fg: Int?
    var bold = false, faint = false

    mutating func apply(_ params: String) {
        let p = params.isEmpty ? [0] : params.split(separator: ";", omittingEmptySubsequences: false).map {
            Int($0.split(separator: ":", omittingEmptySubsequences: false).first ?? "") ?? -1
        }
        var k = 0
        while k < p.count {
            let v = p[k]
            switch v {
            case 0: (fg, bold, faint) = (nil, false, false)
            case 1: bold = true
            case 2: faint = true
            case 22: (bold, faint) = (false, false)
            case 39: fg = nil
            case 30...37: fg = v - 30
            case 90...97: fg = v - 90 + 8
            case 38, 48, 58:
                let mode = k + 1 < p.count ? p[k + 1] : -1
                let n = mode == 5 ? 1 : (mode == 2 ? 3 : 0)
                if v == 38 && n == 1 && k + 2 < p.count { fg = p[k + 2] }
                if v == 38 && n == 3 && k + 4 < p.count { fg = 0xff000000 | p[k + 2] << 16 | p[k + 3] << 8 | p[k + 4] }
                k += 1 + n
            default: break
            }
            k += 1
        }
    }
}

private nonisolated(unsafe) let whitespace = ScreenGrid.regex(#"\s"#)

extension String {
    var trimmed: String { trimmedLeft.trimmedRight }
    var trimmedLeft: String { String(String.UnicodeScalarView(unicodeScalars.drop { ScreenGrid.dartSpace($0) })) }
    var trimmedRight: String {
        String(String.UnicodeScalarView(unicodeScalars.reversed().drop { ScreenGrid.dartSpace($0) }.reversed()))
    }
    func begins(_ p: String) -> Bool { unicodeScalars.starts(with: p.unicodeScalars) }
    func ends(_ p: String) -> Bool { unicodeScalars.reversed().starts(with: p.unicodeScalars.reversed()) }
    func has(_ p: String) -> Bool { unicodeScalars.firstRange(of: p.unicodeScalars) != nil }
}
