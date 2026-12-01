import Dispatch
import Foundation

/// ClaudeTranscriptPaths puts a requested path and a transcript's mentions in one form, so `session.file` compares them.
public enum ClaudeTranscriptPaths {
    /// normalized expands `~`, joins a relative path to `cwd` and resolves `.` and `..` lexically, never touching the
    /// filesystem; nil for a path with a NUL, or a relative path without an absolute `cwd`.
    /// Works on Unicode scalars and keeps every other byte: URL and String comparison both equate NFC with NFD,
    /// which name different files on ext4.
    public static func normalized(_ path: String, cwd: String?, home: String) -> String? {
        let scalars = path.unicodeScalars
        // open() stops at a NUL, so a mention like `id_rsa\0.txt` would read `id_rsa`
        guard !scalars.contains("\0") else { return nil }
        let absolute: String.UnicodeScalarView
        if scalars.first == "~", scalars.count == 1 || scalars.dropFirst().first == "/" {
            absolute = home.unicodeScalars + scalars.dropFirst()
        } else if scalars.first == "/" {
            absolute = scalars
        } else {
            guard let cwd, cwd.unicodeScalars.first == "/", !cwd.unicodeScalars.contains("\0") else { return nil }
            absolute = cwd.unicodeScalars + "/".unicodeScalars + scalars
        }
        var parts: [Substring.UnicodeScalarView] = []
        for part in absolute.split(separator: "/") {
            if part.elementsEqual(".".unicodeScalars) { continue }
            if part.elementsEqual("..".unicodeScalars) { _ = parts.popLast(); continue }
            parts.append(part)
        }
        var out = String.UnicodeScalarView()
        for part in parts { out.append("/"); out.append(contentsOf: part) }
        return out.isEmpty ? "/" : String(out)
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
        // bytes, not String equality: Swift equates NFC and NFD, which name different files on ext4
        let bytes = Data(path.utf8)
        return ([lead] + agents).contains { mentionedPaths($0).contains(bytes) }
    }

    /// The UTF-8 paths a transcript file mentions in its whole lines before `offset`, for the file `device`/`inode` named.
    struct MentionScan {
        var device: UInt64
        var inode: UInt64
        var offset = 0
        var paths: Set<Data> = []
    }

    private static func listing(_ directory: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []).sorted()
    }

    /// The file's mention set, extended from the last scanned offset, or rescanned when the file was replaced or shrank.
    private func mentionedPaths(_ file: String) -> Set<Data> {
        guard let handle = FileHandle(forReadingAtPath: file) else { return [] }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { return [] }
        let device = UInt64(truncatingIfNeeded: info.st_dev), inode = UInt64(info.st_ino), size = Int(info.st_size)
        let known = mentionScan(file).flatMap { $0.device == device && $0.inode == inode && $0.offset <= size ? $0 : nil }
        var scan = known ?? MentionScan(device: device, inode: inode)
        guard scan.offset < size, (try? handle.seek(toOffset: UInt64(scan.offset))) != nil else { return scan.paths }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var pending = Data()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            pending.append(chunk)
            // a line Claude is still writing waits for the next call
            guard let end = pending.lastIndex(of: 0x0A) else { continue }
            for line in pending[..<end].split(separator: 0x0A) {
                guard let record = try? JSONSerialization.jsonObject(with: Data(line)) else { continue }
                Self.collect(record) { found in
                    if let path = ClaudeTranscriptPaths.normalized(found, cwd: nil, home: home) { scan.paths.insert(Data(path.utf8)) }
                }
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
