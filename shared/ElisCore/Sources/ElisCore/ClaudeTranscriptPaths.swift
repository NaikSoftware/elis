import Dispatch
import Foundation

/// ClaudeTranscriptPaths puts a requested path and a transcript's mentions in one form, so `session.file` compares them.
public enum ClaudeTranscriptPaths {
    /// normalized expands `~`, joins a relative path to `cwd` and standardizes it without touching the filesystem;
    /// nil for a relative path without `cwd`.
    public static func normalized(_ path: String, cwd: String?, home: String) -> String? {
        var absolute = path
        if path == "~" || path.hasPrefix("~/") {
            absolute = home + path.dropFirst()
        } else if !path.hasPrefix("/") {
            guard let cwd, !cwd.isEmpty else { return nil }
            absolute = cwd + "/" + path
        }
        // isDirectory: false, or URL stats the path to decide on a trailing slash
        var standardized = URL(fileURLWithPath: absolute, isDirectory: false).standardized.path
        while standardized.count > 1, standardized.hasSuffix("/") { standardized.removeLast() }
        return standardized
    }
}

extension ClaudeTranscript {
    /// mentions is whether the lead file, a subagent or a workflow agent of session `sessionID` names `path`, which is
    /// already normalized. Blocking file reads; never call it on the main thread.
    public func mentions(_ path: String, sessionID: String) -> Bool {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard let id = SessionLauncher.plainSessionID(sessionID), let lead = self.path(for: id) else { return false }
        let subagents = String(lead.dropLast(".jsonl".count)) + "/subagents"
        let runs = Self.listing(subagents + "/workflows").map { "\(subagents)/workflows/\($0)" }
        let agents = ([subagents] + runs).flatMap { directory in
            Self.listing(directory).filter { $0.hasPrefix("agent-") && $0.hasSuffix(".jsonl") }.map { "\(directory)/\($0)" }
        }
        return ([lead] + agents).contains { mentionedPaths($0).contains(path) }
    }

    private static func listing(_ directory: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []).sorted()
    }

    /// The file's mention set, extended from the last scanned offset, or rescanned when the file shrank.
    private func mentionedPaths(_ file: String) -> Set<String> {
        guard let handle = FileHandle(forReadingAtPath: file) else { return [] }
        defer { try? handle.close() }
        let size = Int((try? handle.seekToEnd()) ?? 0)
        var scan: MentionScan = mentionScan(file).flatMap { $0.offset <= size ? $0 : nil } ?? (0, [])
        guard scan.offset < size, (try? handle.seek(toOffset: UInt64(scan.offset))) != nil else { return scan.paths }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var pending = Data()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            pending.append(chunk)
            // a line Claude is still writing waits for the next call
            guard let end = pending.lastIndex(of: 0x0A) else { continue }
            for line in pending[..<end].split(separator: 0x0A) {
                guard let record = try? JSONSerialization.jsonObject(with: Data(line)) else { continue }
                Self.collect(record) { scan.paths.insert(ClaudeTranscriptPaths.normalized($0, cwd: nil, home: home) ?? $0) }
            }
            scan.offset += end + 1
            pending = Data(pending[(end + 1)...])
        }
        storeMentionScan(file, scan)
        return scan.paths
    }

    private static func collect(_ value: Any, _ found: (String) -> Void) {
        switch value {
        case let text as String: PathFinder.paths(in: text).forEach(found)
        case let array as [Any]: array.forEach { collect($0, found) }
        case let object as [String: Any]: object.values.forEach { collect($0, found) }
        default: break
        }
    }
}
