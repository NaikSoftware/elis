/// Finds absolute and home paths with a previewable extension in free text.
public enum PathFinder {
    /// Lowercased extensions a preview can show.
    public static let extensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "svg",
        "swift", "md", "markdown", "txt", "json", "jsonl", "yaml", "yml", "toml", "js", "mjs", "ts", "tsx", "jsx",
        "py", "rb", "go", "rs", "c", "h", "cc", "cpp", "hpp", "m", "mm", "java", "kt", "kts", "dart",
        "sh", "zsh", "bash", "fish", "html", "htm", "css", "scss", "xml", "plist", "log", "csv", "tsv", "sql",
        "conf", "ini", "cfg", "cmake", "gradle", "patch", "diff"
    ]

    private static let startBoundary = Set("\"'`([<=:;,*".unicodeScalars)
    private static let endBoundary = Set("\"'`)]>,*".unicodeScalars)
    private static let splitters = Set(":;".unicodeScalars)
    private static let trailing = Set(".:;".unicodeScalars)
    private static let maxRun = 4096

    /// Absolute (`/…`) and home (`~/…`) paths in `text` with a known extension, as written, first appearance first, no duplicates.
    public static func paths(in text: String) -> [String] {
        let s = Array(text.unicodeScalars)
        var found: [String] = []
        var seen = Set<String>()
        var i = 0
        while i < s.count {
            guard startsPath(s, i) else { i += 1; continue }
            var j = i + 1
            while j < s.count, !s[j].properties.isWhitespace, !endBoundary.contains(s[j]),
                  !(splitters.contains(s[j]) && opens(s, j + 1)) { j += 1 }
            // A rejected run is skipped whole, so the scan stays linear.
            if j - i <= maxRun, let path = trimmed(s[i..<j]), seen.insert(path).inserted { found.append(path) }
            i = j
        }
        return found
    }

    private static func startsPath(_ s: [Unicode.Scalar], _ i: Int) -> Bool {
        if i > 0, !s[i - 1].properties.isWhitespace, !startBoundary.contains(s[i - 1]) { return false }
        return opens(s, i)
    }

    private static func opens(_ s: [Unicode.Scalar], _ i: Int) -> Bool {
        guard i < s.count else { return false }
        let next: Unicode.Scalar? = i + 1 < s.count ? s[i + 1] : nil
        switch s[i] {
        case "/": return next != "/"
        case "~": return next == "/"
        default: return false
        }
    }

    /// Drops trailing punctuation and a `:line[:col]` suffix; nil unless the extension is known.
    private static func trimmed(_ run: ArraySlice<Unicode.Scalar>) -> String? {
        var t = Array(run)
        func dropTrailing() { while let l = t.last, trailing.contains(l) { t.removeLast() } }
        dropTrailing()
        for _ in 0..<2 {
            var k = t.count
            while k > 0, t[k - 1].isASCII, ("0"..."9").contains(t[k - 1]) { k -= 1 }
            if k < t.count, k > 0, t[k - 1] == ":" { t.removeSubrange((k - 1)...) }
        }
        dropTrailing()
        guard let name = t.split(separator: "/", omittingEmptySubsequences: false).last,
              let dot = name.lastIndex(of: ".") else { return nil }
        var ext = String.UnicodeScalarView()
        ext.append(contentsOf: name[name.index(after: dot)...])
        guard extensions.contains(String(ext).lowercased()) else { return nil }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: t)
        return String(out)
    }
}
