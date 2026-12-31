#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// Codex CLI's data directory and the conversation a running `codex` process holds.
public enum CodexHome {
    /// A running `codex` process sampled during one monitor tick.
    public struct Process: Sendable, Equatable {
        public var pid: Int32
        public var argv: [String]
        public var cwd: String?

        public init(pid: Int32, argv: [String] = [], cwd: String? = nil) {
            self.pid = pid
            self.argv = argv
            self.cwd = cwd
        }
    }

    struct TuiLogInfo: Equatable {
        var startedAt: Date?
        var lastOutputAt: Date?
    }

    struct ProcessAnchor: Equatable {
        var startedAt: Date?
        var fromTuiLog: Bool
        var lastOutputAt: Date?
        var isResume: Bool
    }

    struct DaemonRollout: Equatable {
        var id: String
        var path: String
        var cwd: String
        var createdAt: Date?
        var modifiedAt: Date
    }

    private struct RolloutMeta {
        var id: String?
        var cwd: String
        var source: String?
        var isSubagent: Bool
        var createdAt: Date?
    }

    private struct UnresolvedProcess {
        var pid: Int32
        var cwd: String
        var anchor: ProcessAnchor
    }

    private static let valueFlags: Set<String> = [
        "-m", "--model", "-c", "--config", "-C", "--cd", "-p", "--profile", "-s", "--sandbox",
        "-a", "--ask-for-approval", "--enable", "--disable", "--remote", "--remote-auth-token-env",
        "--env", "-i", "--image", "--local-provider", "--add-dir",
    ]

    /// `CODEX_HOME` when it is absolute, else `<home>/.codex`.
    public static func directory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: String = NSHomeDirectory()
    ) -> String {
        if let configured = environment["CODEX_HOME"], configured.hasPrefix("/") { return configured }
        return (home as NSString).appendingPathComponent(".codex")
    }

    /// The conversation id a running `codex` process holds: first its own open rollout or lock file (`--no-daemon`),
    /// else a `codex resume <id>` argument, else the managed daemon's open rollout matched to the process.
    public static func sessionID(pid: Int32, argv: [String] = [], cwd: String? = nil, directory: String) -> String? {
        sessionIDs(for: [Process(pid: pid, argv: argv, cwd: cwd)], directory: directory)[pid]
    }

    /// Resolves conversation ids for all sampled `codex` processes together so sibling sessions sharing a cwd
    /// and managed daemon each keep their own rollout.
    public static func sessionIDs(for processes: [Process], directory: String) -> [Int32: String] {
        var resolved: [Int32: String] = [:]
        var claimed = Set<String>()
        var pending: [(process: Process, openPaths: [String])] = []

        for process in processes {
            let openPaths = AntigravityHome.openPaths(pid: process.pid)
            if let direct = sessionID(openPaths: openPaths, directory: directory) {
                resolved[process.pid] = direct
                claimed.insert(direct)
                continue
            }
            if let resumed = sessionID(argv: process.argv) {
                resolved[process.pid] = resumed
                claimed.insert(resumed)
                continue
            }
            pending.append((process, openPaths))
        }

        guard !pending.isEmpty, let daemon = daemonPID(in: directory) else { return resolved }
        let rollouts = daemonRollouts(openPaths: AntigravityHome.openPaths(pid: daemon), directory: directory)
        guard !rollouts.isEmpty else { return resolved }

        var unresolved: [UnresolvedProcess] = []
        for entry in pending where entry.process.pid != daemon {
            guard let targetCwd = argvCwd(entry.process.argv) ?? entry.process.cwd ?? processCwd(pid: entry.process.pid) else {
                continue
            }
            let tui = tuiLogInfo(openPaths: entry.openPaths, directory: directory)
            let startedAt = tui.startedAt ?? processStartTime(pid: entry.process.pid)
            let anchor = ProcessAnchor(
                startedAt: startedAt,
                fromTuiLog: tui.startedAt != nil,
                lastOutputAt: tui.lastOutputAt,
                isResume: isResumeArgv(entry.process.argv)
            )
            unresolved.append(UnresolvedProcess(pid: entry.process.pid, cwd: targetCwd, anchor: anchor))
        }

        var stillUnmatched: [UnresolvedProcess] = []
        for item in unresolved {
            if let id = daemonSessionID(rollouts: rollouts, cwd: item.cwd, anchor: item.anchor, claimed: claimed, allowFallback: false) {
                resolved[item.pid] = id
                claimed.insert(id)
            } else {
                stillUnmatched.append(item)
            }
        }
        for item in stillUnmatched {
            if let id = daemonSessionID(rollouts: rollouts, cwd: item.cwd, anchor: item.anchor, claimed: claimed, allowFallback: true) {
                resolved[item.pid] = id
                claimed.insert(id)
            }
        }
        return resolved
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
        guard let resumeAt = resumeIndex(in: argv) else { return nil }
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

    static func isResumeArgv(_ argv: [String]) -> Bool {
        resumeIndex(in: argv) != nil
    }

    private static func resumeIndex(in argv: [String]) -> Int? {
        var index = argv.startIndex + 1
        while index < argv.endIndex {
            let arg = argv[index]
            if arg == "--" { return nil }
            if valueFlags.contains(arg) {
                index = argv.index(index, offsetBy: 2, limitedBy: argv.endIndex) ?? argv.endIndex
                continue
            }
            if arg.hasPrefix("-") {
                index = argv.index(after: index)
                continue
            }
            return arg == "resume" ? index : nil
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
        let rollouts = daemonRollouts(openPaths: openPaths, directory: directory)
        return daemonSessionID(rollouts: rollouts, cwd: cwd, anchor: nil, claimed: [], allowFallback: true)
    }

    static func daemonRollouts(openPaths: [String], directory: String) -> [DaemonRollout] {
        let sessions = (directory as NSString).appendingPathComponent("sessions") + "/"
        let unique = Array(Set(openPaths.filter { $0.hasPrefix(sessions) && $0.hasSuffix(".jsonl") })).sorted()
        var rollouts: [DaemonRollout] = []
        for path in unique {
            guard let meta = rolloutMeta(at: path),
                  !meta.isSubagent,
                  meta.source != "exec",
                  let id = meta.id ?? sessionID(fromRolloutPath: path)
            else { continue }
            let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
            let created = meta.createdAt ?? uuidV7Date(id)
            rollouts.append(DaemonRollout(id: id, path: path, cwd: normalizedPath(meta.cwd), createdAt: created, modifiedAt: modified))
        }
        return rollouts
    }

    static func daemonSessionID(
        rollouts: [DaemonRollout],
        cwd: String,
        anchor: ProcessAnchor?,
        claimed: Set<String>,
        allowFallback: Bool
    ) -> String? {
        let wantedCwd = normalizedPath(cwd)
        guard !wantedCwd.isEmpty else { return nil }
        let candidates = rollouts.filter { $0.cwd == wantedCwd && !claimed.contains($0.id) }
        guard !candidates.isEmpty else { return nil }
        guard let anchor else { return allowFallback ? mostRecent(candidates)?.id : nil }

        if !anchor.isResume {
            if let startedAt = anchor.startedAt {
                let window: TimeInterval = anchor.fromTuiLog ? 15.0 : 30.0
                if let startup = startupMatch(in: candidates, startedAt: startedAt, window: window) {
                    if let outputAt = anchor.lastOutputAt,
                       outputAt.timeIntervalSince(startup.modifiedAt) > 5.0,
                       let active = activityMatch(in: candidates, outputAt: outputAt, startedAt: startedAt) {
                        return active.id
                    }
                    return startup.id
                }
            }
            if let outputAt = anchor.lastOutputAt,
               let active = activityMatch(in: candidates, outputAt: outputAt, startedAt: anchor.startedAt) {
                return active.id
            }
            if allowFallback && anchor.startedAt == nil {
                return mostRecent(candidates)?.id
            }
            return nil
        }

        if let outputAt = anchor.lastOutputAt,
           let active = activityMatch(in: candidates, outputAt: outputAt, startedAt: anchor.startedAt) {
            return active.id
        }
        return allowFallback ? mostRecent(candidates)?.id : nil
    }

    private static func mostRecent(_ candidates: [DaemonRollout]) -> DaemonRollout? {
        candidates.max { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt < rhs.modifiedAt }
            return lhs.path < rhs.path
        }
    }

    private static func startupMatch(in candidates: [DaemonRollout], startedAt: Date, window: TimeInterval) -> DaemonRollout? {
        var best: DaemonRollout?
        var bestDelta: TimeInterval = 0
        for candidate in candidates {
            guard let createdAt = candidate.createdAt else { continue }
            let delta = createdAt.timeIntervalSince(startedAt)
            guard delta >= -2.0 && delta <= window else { continue }
            guard let current = best else {
                best = candidate
                bestDelta = delta
                continue
            }
            let diff = abs(delta)
            let bestDiff = abs(bestDelta)
            if diff < bestDiff
                || (diff == bestDiff && delta >= 0 && bestDelta < 0)
                || (diff == bestDiff && (delta >= 0) == (bestDelta >= 0) && candidate.modifiedAt > current.modifiedAt)
                || (diff == bestDiff && (delta >= 0) == (bestDelta >= 0) && candidate.modifiedAt == current.modifiedAt && candidate.path > current.path) {
                best = candidate
                bestDelta = delta
            }
        }
        return best
    }

    private static func activityMatch(in candidates: [DaemonRollout], outputAt: Date, startedAt: Date?) -> DaemonRollout? {
        var best: DaemonRollout?
        var bestDiff: TimeInterval = 0
        for candidate in candidates {
            if let startedAt, candidate.modifiedAt.timeIntervalSince(startedAt) < -2.0 { continue }
            let diff = abs(candidate.modifiedAt.timeIntervalSince(outputAt))
            guard diff <= 5.0 else { continue }
            guard let current = best else {
                best = candidate
                bestDiff = diff
                continue
            }
            if diff < bestDiff
                || (diff == bestDiff && candidate.modifiedAt > current.modifiedAt)
                || (diff == bestDiff && candidate.modifiedAt == current.modifiedAt && candidate.path > current.path) {
                best = candidate
                bestDiff = diff
            }
        }
        return best
    }

    /// Reads the startup timestamp and latest agent output timestamp from the process's open `<directory>/log/tui/*.log`.
    static func tuiLogInfo(openPaths: [String], directory: String) -> TuiLogInfo {
        let prefix = (directory as NSString).appendingPathComponent("log/tui") + "/"
        guard let path = openPaths.first(where: { $0.hasPrefix(prefix) && $0.hasSuffix(".log") }),
              let handle = FileHandle(forReadingAtPath: path)
        else { return TuiLogInfo() }
        defer { try? handle.close() }

        var startedAt: Date?
        if let head = try? handle.read(upToCount: 128), !head.isEmpty {
            let lineData = head.firstIndex(of: 0x0A).map { head[..<$0] } ?? head[...]
            startedAt = leadingTimestamp(in: String(decoding: lineData, as: UTF8.self)[...])
        }

        var lastOutputAt: Date?
        if let fileSize = try? handle.seekToEnd(), fileSize > 0 {
            let tailLength = min(fileSize, 16384)
            try? handle.seek(toOffset: fileSize - tailLength)
            if let tail = try? handle.read(upToCount: Int(tailLength)), !tail.isEmpty {
                let lines = String(decoding: tail, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true)
                for line in lines.reversed() where line.contains(" DEBUG ConsolidateAgentMessage:") || line.contains(" TRACE push_delta:") {
                    if let ts = leadingTimestamp(in: line) {
                        lastOutputAt = ts
                        break
                    }
                }
            }
        }
        return TuiLogInfo(startedAt: startedAt, lastOutputAt: lastOutputAt)
    }

    private static func leadingTimestamp(in line: Substring) -> Date? {
        guard let space = line.firstIndex(of: " ") else { return nil }
        return parseISO8601(String(line[..<space]))
    }

    /// Pure-Swift ISO-8601 timestamp parser supporting optional fractional seconds and `Z` or `±HH:MM`/`±HHMM` offsets.
    static func parseISO8601(_ string: String) -> Date? {
        let bytes = Array(string.utf8)
        // Minimum: YYYY-MM-DDTHH:MM:SSZ (20 bytes)
        guard bytes.count >= 20, bytes[4] == 0x2D, bytes[7] == 0x2D,
              bytes[10] == 0x54 || bytes[10] == 0x20, bytes[13] == 0x3A, bytes[16] == 0x3A
        else { return nil }
        guard let year = asciiInt(bytes, 0..<4),
              let month = asciiInt(bytes, 5..<7), (1...12).contains(month),
              let day = asciiInt(bytes, 8..<10), (1...31).contains(day),
              let hour = asciiInt(bytes, 11..<13), (0...23).contains(hour),
              let minute = asciiInt(bytes, 14..<16), (0...59).contains(minute),
              let second = asciiInt(bytes, 17..<19), (0...60).contains(second)
        else { return nil }

        var cursor = 19
        var fraction: Double = 0
        if cursor < bytes.count, bytes[cursor] == 0x2E {
            cursor += 1
            var scale = 0.1
            let start = cursor
            while cursor < bytes.count, bytes[cursor] >= 0x30, bytes[cursor] <= 0x39 {
                if scale >= 1e-10 {
                    fraction += Double(bytes[cursor] - 0x30) * scale
                    scale *= 0.1
                }
                cursor += 1
            }
            guard cursor > start else { return nil }
        }

        let offsetSeconds: Int
        guard cursor < bytes.count else { return nil }
        if bytes[cursor] == 0x5A || bytes[cursor] == 0x7A {
            offsetSeconds = 0
            cursor += 1
        } else if bytes[cursor] == 0x2B || bytes[cursor] == 0x2D {
            let sign = bytes[cursor] == 0x2B ? 1 : -1
            cursor += 1
            guard let offHour = asciiInt(bytes, cursor..<(cursor + 2)), (0...23).contains(offHour) else { return nil }
            cursor += 2
            if cursor < bytes.count, bytes[cursor] == 0x3A { cursor += 1 }
            guard let offMinute = asciiInt(bytes, cursor..<(cursor + 2)), (0...59).contains(offMinute) else { return nil }
            cursor += 2
            offsetSeconds = sign * (offHour * 3600 + offMinute * 60)
        } else {
            return nil
        }
        guard cursor == bytes.count else { return nil }

        let days = daysFromCivil(year: year, month: month, day: day)
        let whole = days * 86_400 + hour * 3600 + minute * 60 + second - offsetSeconds
        return Date(timeIntervalSince1970: Double(whole) + fraction)
    }

    private static func asciiInt(_ bytes: [UInt8], _ range: Range<Int>) -> Int? {
        guard range.upperBound <= bytes.count, !range.isEmpty else { return nil }
        var value = 0
        for idx in range {
            let byte = bytes[idx]
            guard byte >= 0x30, byte <= 0x39 else { return nil }
            value = value * 10 + Int(byte - 0x30)
        }
        return value
    }

    /// Howard Hinnant's civil-to-days algorithm returning days since 1970-01-01.
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let adjustedYear = year - (month <= 2 ? 1 : 0)
        let era = (adjustedYear >= 0 ? adjustedYear : adjustedYear - 399) / 400
        let yoe = adjustedYear - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// Extracts the 48-bit millisecond timestamp from a UUIDv7 string when it falls in [2020, 2100).
    static func uuidV7Date(_ id: String) -> Date? {
        guard id.count == 36 else { return nil }
        let hex = id.replacingOccurrences(of: "-", with: "")
        guard hex.count == 32 else { return nil }
        let versionIndex = hex.index(hex.startIndex, offsetBy: 12)
        guard hex[versionIndex] == "7" else { return nil }
        guard let ms = UInt64(hex.prefix(12), radix: 16) else { return nil }
        let seconds = Double(ms) / 1000.0
        guard seconds >= 1_577_836_800 && seconds < 4_102_444_800 else { return nil }
        return Date(timeIntervalSince1970: seconds)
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
        let createdAt = (payload["timestamp"] as? String).flatMap(parseISO8601)
            ?? (object["timestamp"] as? String).flatMap(parseISO8601)
        return RolloutMeta(id: id, cwd: cwd, source: payload["source"] as? String, isSubagent: hasParent || subagentSource, createdAt: createdAt)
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

    /// The process start timestamp: `PROC_PIDTBSDINFO` on macOS, `/proc/stat` `btime` + `/proc/<pid>/stat` field 22 on Linux.
    static func processStartTime(pid: Int32) -> Date? {
        #if canImport(Darwin)
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        let seconds = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000.0
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
        #else
        guard let bootTime = linuxBootTime,
              let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
              let close = stat.lastIndex(of: ")")
        else { return nil }
        let fields = stat[stat.index(after: close)...].split(separator: " ")
        guard fields.count > 19, let startTicks = Double(fields[19]) else { return nil }
        let ticksPerSecond = Double(sysconf(Int32(_SC_CLK_TCK)))
        guard ticksPerSecond > 0 else { return nil }
        return Date(timeIntervalSince1970: bootTime + startTicks / ticksPerSecond)
        #endif
    }

    #if !canImport(Darwin)
    private static let linuxBootTime: Double? = {
        guard let stat = try? String(contentsOfFile: "/proc/stat", encoding: .utf8) else { return nil }
        for line in stat.split(separator: "\n") where line.hasPrefix("btime ") {
            if let value = Double(line.dropFirst("btime ".count)) { return value }
        }
        return nil
    }()
    #endif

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
