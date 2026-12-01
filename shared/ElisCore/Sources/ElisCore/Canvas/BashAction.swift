import Foundation

/// BashAction is what a Bash command does, read from its programs and never from argument words.
public enum BashAction: String, Sendable, CaseIterable {
    case test, build, lint, gitWrite, gitRead, search, run, other

    /// A command's class is the highest-priority class any of its segments has.
    public static func classify(_ command: String) -> BashAction {
        var best = BashAction.other
        var words: [String] = []
        var word = ""
        var inWord = false
        var quote: Character?
        var escaped = false
        var previous: Character = " "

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

        for ch in command {
            defer { previous = ch }
            if escaped { escaped = false; word.append(ch); continue }
            if let open = quote {
                if ch == open { quote = nil } else { word.append(ch) }
                continue
            }
            switch ch {
            case "\\": escaped = true; inWord = true
            case "'", "\"": quote = ch; inWord = true
            case " ", "\t": endWord()
            case ";", "\n": endSegment()
            case "&", "|":
                if previous == ch { continue }
                endSegment()
            default: word.append(ch); inWord = true
            }
        }
        endSegment()
        return best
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

    private static func classify(segment words: [String]) -> BashAction {
        var i = 0
        while i < words.count {
            if isAssignment(words[i]) || wrappers.contains(words[i]) {
                i += 1
            } else if words[i] == "cd" {
                i += 2
            } else {
                break
            }
        }
        guard i < words.count else { return .other }
        let program = words[i]
        let args = words[(i + 1)...]
        let sub = args.first { !$0.hasPrefix("-") }
        let next = args.dropFirst().first

        if program.contains("/") {
            switch program.split(separator: "/").last {
            case "test.sh", "test-app.sh": return .test
            case "build.sh", "setup.sh": return .build
            default: return .run
            }
        }
        switch program {
        case "swift": return sub == "test" ? .test : sub == "build" ? .build : .other
        case "xcodebuild": return args.contains("test") ? .test : .build
        case "make": return sub == "test" || sub == "test-app" ? .test : sub == "lint" ? .lint : .build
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
            case ("test", _), ("run", "test"): return .test
            case ("run", "build"): return .build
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
            return runPrograms.contains(program) ? .run : .other
        }
    }
}
