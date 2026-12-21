#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// Codex CLI's data directory and the conversation a running `codex` process holds.
public enum CodexHome {
    /// `CODEX_HOME` when it is absolute, else `<home>/.codex`.
    public static func directory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: String = NSHomeDirectory()
    ) -> String {
        if let configured = environment["CODEX_HOME"], configured.hasPrefix("/") { return configured }
        return (home as NSString).appendingPathComponent(".codex")
    }

    /// The conversation id a running `codex` process holds: first its own open rollout or lock file (`--no-daemon`),
    /// else a `codex resume <id>` argument, else the managed daemon's open rollout matching the process's cwd.
    public static func sessionID(pid: Int32, argv: [String] = [], cwd: String? = nil, directory: String) -> String? {
        if let direct = sessionID(openPaths: AntigravityHome.openPaths(pid: pid), directory: directory) {
            return direct
        }
        if let resumed = sessionID(argv: argv) {
            return resumed
        }
        guard let daemon = daemonPID(in: directory), daemon != pid else { return nil }
        guard let targetCwd = argvCwd(argv) ?? cwd ?? processCwd(pid: pid) else { return nil }
        return daemonSessionID(openPaths: AntigravityHome.openPaths(pid: daemon), directory: directory, cwd: targetCwd)
    }

    /// Extracts the conversation id from open file paths: prefers `sessions/.../*.jsonl`, else `thread-writer-locks/<id>.lock`.
    static func sessionID(openPaths: [String], directory: String) -> String? {
        let sessions = (directory as NSString).appendingPathComponent("sessions") + "/"
        if let id = openPaths.lazy
            .filter({ $0.hasPrefix(sessions) && $0.hasSuffix(".jsonl") })
            .compactMap(sessionID(fromRolloutPath:))
            .first {
            return id
        }
        let locks = (directory as NSString).appendingPathComponent("thread-writer-locks") + "/"
        return openPaths.lazy
            .filter { $0.hasPrefix(locks) && $0.hasSuffix(".lock") }
            .compactMap { SessionLauncher.plainSessionID(String($0.dropFirst(locks.count).dropLast(".lock".count))) }
            .first
    }

    /// Extracts `<id>` from `codex [options] resume [options] <id>`.
    static func sessionID(argv: [String]) -> String? {
        guard let resumeAt = argv.dropFirst().firstIndex(of: "resume") else { return nil }
        let valueFlags: Set<String> = [
            "-m", "--model", "-c", "--config", "-C", "--cd", "-p", "--profile", "-s", "--sandbox",
            "-a", "--ask-for-approval", "--enable", "--disable", "--remote", "--remote-auth-token-env",
            "--env", "-i", "--image", "--local-provider", "--add-dir",
        ]
        var index = argv.index(after: resumeAt)
        while index < argv.endIndex {
            let arg = argv[index]
            if arg == "--" {
                let next = argv.index(after: index)
                return next < argv.endIndex ? SessionLauncher.plainSessionID(argv[next]) : nil
            }
            if valueFlags.contains(arg) {
                index = argv.index(index, offsetBy: 2, limitedBy: argv.endIndex) ?? argv.endIndex
                continue
            }
            if arg.hasPrefix("-") {
                index = argv.index(after: index)
                continue
            }
            return SessionLauncher.plainSessionID(arg)
        }
        return nil
    }

    /// Extracts the `-C` / `--cd` directory from `argv`, when present.
    static func argvCwd(_ argv: [String]) -> String? {
        var index = argv.startIndex
        while index < argv.endIndex {
            let arg = argv[index]
            if (arg == "-C" || arg == "--cd"), argv.index(after: index) < argv.endIndex {
                let value = argv[argv.index(after: index)]
                if !value.isEmpty { return value }
            } else if arg.hasPrefix("--cd=") {
                let value = String(arg.dropFirst("--cd=".count))
                if !value.isEmpty { return value }
            }
            index = argv.index(after: index)
        }
        return nil
    }

    /// Extracts the trailing UUID (or plain id) from `rollout-<timestamp>-<id>.jsonl` or `<id>.jsonl`.
    static func sessionID(fromRolloutPath path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        guard name.hasSuffix(".jsonl") else { return nil }
        let stem = String(name.dropLast(".jsonl".count))
        if let uuid = trailingUUID(in: stem) { return uuid }
        return SessionLauncher.plainSessionID(stem)
    }

    /// Reads the managed daemon's PID from `<directory>/app-server-daemon/daemon.pid` (JSON `{"pid":N}` or decimal text).
    static func daemonPID(in directory: String) -> Int32? {
        let path = (directory as NSString).appendingPathComponent("app-server-daemon/daemon.pid")
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        if let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let pid = object["pid"] as? Int, pid > 0 {
            return Int32(pid)
        }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if let pid = Int32(text), pid > 0 { return pid }
        return nil
    }

    /// Picks the most recently modified interactive rollout held open by the daemon whose `session_meta.cwd` matches `cwd`.
    static func daemonSessionID(openPaths: [String], directory: String, cwd: String) -> String? {
        let sessions = (directory as NSString).appendingPathComponent("sessions") + "/"
        let wantedCwd = normalizedPath(cwd)
        guard !wantedCwd.isEmpty else { return nil }
        let unique = Array(Set(openPaths.filter { $0.hasPrefix(sessions) && $0.hasSuffix(".jsonl") })).sorted()
        var best: (id: String, modified: Date, path: String)?
        for path in unique {
            guard let meta = rolloutMeta(at: path),
                  !meta.isSubagent,
                  meta.source != "exec",
                  normalizedPath(meta.cwd) == wantedCwd,
                  let id = meta.id ?? sessionID(fromRolloutPath: path)
            else { continue }
            let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
            if best == nil || modified > best!.modified || (modified == best!.modified && path > best!.path) {
                best = (id, modified, path)
            }
        }
        return best?.id
    }

    private struct RolloutMeta {
        var id: String?
        var cwd: String
        var source: String?
        var isSubagent: Bool
    }

    /// Reads the `session_meta` first line of a rollout JSONL file.
    private static func rolloutMeta(at path: String) -> RolloutMeta? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        // session_meta may carry base_instructions, so read up to 64 KiB to reach its newline
        guard let chunk = try? handle.read(upToCount: 65536), !chunk.isEmpty else { return nil }
        let lineData = chunk.firstIndex(of: 0x0A).map { chunk[..<$0] } ?? chunk[...]
        guard let object = (try? JSONSerialization.jsonObject(with: Data(lineData))) as? [String: Any],
              object["type"] as? String == "session_meta",
              let payload = object["payload"] as? [String: Any],
              let cwd = payload["cwd"] as? String, !cwd.isEmpty
        else { return nil }
        let hasParent = (payload["parent_thread_id"] as? String).map { !$0.isEmpty } ?? false
        let subagentSource = payload["source"] is [String: Any]
        let id = (payload["id"] as? String).flatMap(SessionLauncher.plainSessionID)
        return RolloutMeta(id: id, cwd: cwd, source: payload["source"] as? String, isSubagent: hasParent || subagentSource)
    }

    private static func normalizedPath(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") { result.removeLast() }
        return result
    }

    private static func trailingUUID(in stem: String) -> String? {
        guard stem.count >= 36 else { return nil }
        let suffix = String(stem.suffix(36))
        guard UUID(uuidString: suffix) != nil else { return nil }
        if stem.count == 36 || stem[stem.index(stem.endIndex, offsetBy: -37)] == "-" {
            return suffix
        }
        return nil
    }

    /// The current working directory of `pid`: libproc on macOS, `/proc/<pid>/cwd` on Linux.
    static func processCwd(pid: Int32) -> String? {
        #if canImport(Darwin)
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
        #else
        guard let resolved = realpath("/proc/\(pid)/cwd", nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
        #endif
    }
}
