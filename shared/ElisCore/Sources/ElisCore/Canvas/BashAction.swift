import Foundation

/// BashAction is what a Bash command does, read from its programs and never from argument words.
public enum BashAction: String, Sendable, CaseIterable {
    case test, build, lint, gitWrite, gitRead, search, run, other

    // shortcut: subshells `( )`, `$( )`, backticks and `then`/`do` are not parsed; their words join the segment, parse them if misclassified.
    /// A command's class is the highest-priority class any of its segments has.
    public static func classify(_ command: String) -> BashAction {
        let chars = Array(command)
        var best = BashAction.other
        var words: [String] = []
        var word = ""
        var inWord = false
        var quote: Character?
        var heredocs: [Heredoc] = []

        func endWord() {
            if inWord { words.append(word) }
            word = ""
            inWord = false
        }
        func endSegment() {
            endWord()
            let found = classify(segment: words)
            if found.rank < best.rank { best = found }
            words.removeAll(keepingCapacity: true)
        }

        var i = 0
        while i < chars.count {
            let ch = chars[i]
            defer { i += 1 }
            if let open = quote {
                if ch == "\\", open == "\"", i + 1 < chars.count {
                    word.append(chars[i + 1])
                    i += 1
                } else if ch == open {
                    quote = nil
                } else {
                    word.append(ch)
                }
                continue
            }
            switch ch {
            case "\\":
                guard i + 1 < chars.count else { break }
                if chars[i + 1] == "\n" {
                    endWord()
                } else {
                    word.append(chars[i + 1])
                    inWord = true
                }
                i += 1
            case "'", "\"": quote = ch; inWord = true
            case " ", "\t": endWord()
            case ";": endSegment()
            case "\n":
                endSegment()
                if !heredocs.isEmpty {
                    i = skipBodies(chars, from: i + 1, heredocs) - 1
                    heredocs.removeAll()
                }
            case "<" where i + 1 < chars.count && chars[i + 1] == "<":
                endWord()
                if i + 2 < chars.count, chars[i + 2] == "<" {
                    i += 2
                } else {
                    let (heredoc, last) = readHeredoc(chars, from: i + 2)
                    if let heredoc { heredocs.append(heredoc) }
                    i = last
                }
            case "&", "|":
                if i > 0, chars[i - 1] == ch { break }
                if ch == "&", i > 0, chars[i - 1] == ">" || chars[i - 1] == "<" { word.append(ch); break }
                endSegment()
            default: word.append(ch); inWord = true
            }
        }
        endSegment()
        return best
    }

    private struct Heredoc {
        var delimiter: String
        var stripTabs: Bool
    }

    /// Reads the delimiter after `<<` and returns the index of its last character.
    private static func readHeredoc(_ chars: [Character], from start: Int) -> (Heredoc?, Int) {
        var j = start
        var stripTabs = false
        if j < chars.count, chars[j] == "-" { stripTabs = true; j += 1 }
        while j < chars.count, chars[j] == " " || chars[j] == "\t" { j += 1 }
        var delimiter = ""
        while j < chars.count, !" \t\n;&|<>".contains(chars[j]) {
            if chars[j] != "'", chars[j] != "\"", chars[j] != "\\" { delimiter.append(chars[j]) }
            j += 1
        }
        return (delimiter.isEmpty ? nil : Heredoc(delimiter: delimiter, stripTabs: stripTabs), j - 1)
    }

    private static func skipBodies(_ chars: [Character], from start: Int, _ heredocs: [Heredoc]) -> Int {
        var p = start
        for heredoc in heredocs {
            while p < chars.count {
                var eol = p
                while eol < chars.count, chars[eol] != "\n" { eol += 1 }
                var line = chars[p..<eol][...]
                if heredoc.stripTabs { line = line.drop { $0 == "\t" } }
                p = eol + 1
                if String(line) == heredoc.delimiter { break }
            }
        }
        return min(p, chars.count)
    }

    /// The words that are not flags, with the values of `valueFlags` dropped.
    private static func positional(_ args: ArraySlice<String>, valueFlags: Set<String> = []) -> [String] {
        var result: [String] = []
        var pending: String?
        for arg in args {
            // `-j` takes a value only when it is a number.
            if let flag = pending, flag != "-j" || arg.allSatisfy(\.isNumber) {
                pending = nil
                continue
            }
            pending = nil
            if valueFlags.contains(arg) {
                pending = arg
            } else if !arg.hasPrefix("-") {
                result.append(arg)
            }
        }
        return result
    }

    private static let priority: [BashAction] = [.test, .build, .lint, .gitWrite, .run, .gitRead, .search, .other]
    private var rank: Int { Self.priority.firstIndex(of: self) ?? Self.priority.count }

    private static let wrappers: Set<String> = ["time", "sudo", "env"]
    private static let gitWriteVerbs: Set<String> = [
        "add", "commit", "push", "merge", "rebase", "checkout", "switch", "stash", "reset", "tag",
        "cherry-pick", "revert", "restore", "rm", "mv",
    ]
    private static let searchPrograms: Set<String> = [
        "grep", "rg", "ag", "fd", "find", "ls", "cat", "head", "tail", "wc", "awk", "jq", "tree", "stat", "which",
    ]
    private static let runPrograms: Set<String> = [
        "open", "node", "python", "python3", "sh", "bash", "zsh", "elisctl", "curl",
    ]

    private static func isAssignment(_ word: String) -> Bool {
        guard let eq = word.firstIndex(of: "="), eq != word.startIndex else { return false }
        let name = word[..<eq]
        return !(name.first?.isNumber ?? true) && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func makeAction(_ args: ArraySlice<String>) -> BashAction {
        let targets = positional(args, valueFlags: ["-C", "-f", "-j"]).filter { !$0.contains("=") }
        let found = targets.map { $0 == "test" || $0 == "test-app" ? BashAction.test : $0 == "lint" ? .lint : .build }
        return found.min { $0.rank < $1.rank } ?? .build
    }

    private static func classify(segment words: [String]) -> BashAction {
        var i = 0
        while i < words.count {
            if wrappers.contains(words[i]) {
                let wrapper = words[i]
                i += 1
                while i < words.count, words[i].hasPrefix("-") {
                    i += (wrapper == "sudo" && ["-u", "-g"].contains(words[i])) || (wrapper == "env" && words[i] == "-u") ? 2 : 1
                }
            } else if isAssignment(words[i]) {
                i += 1
            } else if words[i] == "cd" {
                i += 2
            } else {
                break
            }
        }
        guard i < words.count else { return .other }
        let isPath = words[i].contains("/")
        let program = isPath ? String(words[i].split(separator: "/").last ?? "") : words[i]
        let args = words[(i + 1)...]
        let valueFlags: Set<String> = program == "git" ? ["-C", "-c", "--git-dir", "--work-tree"]
            : program == "gh" ? ["-R", "--repo"] : []
        let pos = positional(args, valueFlags: valueFlags)
        let sub = pos.first
        let next = pos.dropFirst().first

        switch program {
        case "test.sh", "test-app.sh": return .test
        case "build.sh", "setup.sh": return .build
        case "swift": return sub == "test" ? .test : sub == "build" ? .build : .other
        case "xcodebuild": return args.contains("test") || args.contains("test-without-building") ? .test : .build
        case "make": return makeAction(args)
        case "ctest", "pytest": return .test
        case "xcodegen", "cmake": return .build
        case "swiftlint", "shellcheck", "eslint", "swift-format": return .lint
        case "flutter":
            switch sub {
            case "test": return .test
            case "build": return .build
            case "analyze": return .lint
            case "run": return .run
            default: return .other
            }
        case "npm":
            switch (sub, next) {
            case ("test", _): return .test
            case ("run", "build"): return .build
            case ("run", _) where next?.hasPrefix("test") == true: return .test
            case ("start", _): return .run
            default: return .other
            }
        case "go": return sub == "test" ? .test : .other
        case "cargo": return sub == "test" ? .test : sub == "build" ? .build : .other
        case "npx": return sub == "jest" || sub == "vitest" ? .test : .other
        case "zig": return sub == "build" ? .build : .other
        case "dart": return sub == "format" ? .lint : .other
        case "git":
            if sub == "worktree" { return next == "add" || next == "remove" ? .gitWrite : .gitRead }
            return sub.map(gitWriteVerbs.contains) == true ? .gitWrite : .gitRead
        case "gh":
            switch (sub, next) {
            case ("pr", "create"), ("pr", "merge"), ("pr", "close"), ("pr", "comment"), ("release", "create"):
                return .gitWrite
            default: return .gitRead
            }
        case "sed": return args.first == "-n" ? .search : .other
        default:
            if searchPrograms.contains(program) { return .search }
            return isPath || runPrograms.contains(program) ? .run : .other
        }
    }
}
