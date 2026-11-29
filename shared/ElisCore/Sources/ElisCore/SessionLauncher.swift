import Foundation

/// SessionLauncher is what a workspace row's "+" menu starts: a plain shell, or a coding agent typed into one.
public enum SessionLauncher: String, CaseIterable, Sendable {
    case terminal, claude, codex, opencode, antigravity

    public var title: String {
        switch self {
        case .terminal: "Terminal"
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .opencode: "OpenCode"
        case .antigravity: "Antigravity"
        }
    }

    /// The line typed into the new shell; nil for a plain terminal.
    public var command: String? {
        switch self {
        case .terminal: nil
        case .claude: "claude"
        case .codex: "codex"
        case .opencode: "opencode"
        case .antigravity: "agy"
        }
    }

    /// The `/rename` line typed into a running agent's pane when Elis renames its session,
    /// or nil for a plain terminal or a blank name (clearing the custom name reverts Elis's label
    /// without invoking a bare `/rename`).
    public func renameCommand(for name: String) -> String? {
        guard self != .terminal, let trimmed = TerminalText.sanitized(name).trimmedOrNil else { return nil }
        return "/rename \(trimmed)\n"
    }

    /// The agent a pane's foreground argv runs, nil for anything else. A script-based install runs as
    /// `node /path/claude`, so the first argument is checked after an interpreter.
    public static func agent(argv: [String]) -> SessionLauncher? {
        func named(_ arg: String) -> SessionLauncher? {
            let name = String(arg.split(separator: "/").last ?? "")
            return allCases.first { $0.command == name }
        }
        guard let first = argv.first else { return nil }
        if let agent = named(first) { return agent }
        let interpreters: Set = ["node", "bun", "deno"]
        guard interpreters.contains(String(first.split(separator: "/").last ?? "")) else { return nil }
        return argv.dropFirst().first { !$0.hasPrefix("-") }.flatMap(named)
    }

    /// The first agent among a foreground process group's argvs, leader first. A script shell does no job control,
    /// so an agent it starts shares the script's group without leading it.
    public static func agent(group: [[String]]) -> SessionLauncher? {
        group.lazy.compactMap { agent(argv: CommandRestore.stripLoginDash($0)) }.first
    }

    /// The conversation id in a Claude Code `~/.claude/sessions/<pid>.json`; nil unless it is a plain token,
    /// since callers type it into a shell.
    public static func claudeSessionID(json: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let id = object["sessionId"] as? String else { return nil }
        return plainSessionID(id)
    }

    /// plainSessionID is `id` when it is a nonempty run of ASCII letters, digits, `_` and `-`, else nil.
    static func plainSessionID(_ id: String) -> String? {
        guard !id.isEmpty,
              id.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "_-".unicodeScalars.contains($0)) })
        else { return nil }
        return id
    }

    /// The line that resumes a Claude Code conversation, from its `~/.claude/sessions/<pid>.json`. The `cd` comes
    /// first because claude finds a conversation under the folder it began in.
    public static func claudeResumeLine(json: Data) -> String? {
        guard let id = claudeSessionID(json: json),
              let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any]
        else { return nil }
        let cwd = object["cwd"] as? String ?? ""
        // a control character would act as a line-editor key even inside quotes, and fish reads a backslash inside
        // single quotes as an escape, so either could end the quoting and run the rest of the folder name
        guard cwd.isEmpty || (CommandRestore.shouldRestore(argv: [cwd], denylist: []) && !cwd.contains("\\"))
        else { return nil }
        return (cwd.isEmpty ? "" : "cd \(CommandRestore.shellQuotedLine([cwd])) && ") + "claude --resume \(id)"
    }

    /// Terminal plus every agent whose command is an executable in one of `path`'s directories.
    public static func available(path: String, isExecutable: (String) -> Bool) -> [SessionLauncher] {
        let directories = path.split(separator: ":").map(String.init)
        return allCases.filter { launcher in
            guard let command = launcher.command else { return true }
            return directories.contains { isExecutable($0 + "/" + command) }
        }
    }
}
