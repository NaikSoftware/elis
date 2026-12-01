import Foundation
import ElisCore

extension ControlServer {
    /// fileReadDeadline bounds a forwarded `session.file`: an 8 MiB image is about 10.7 MiB of base64 on one ssh line.
    static let fileReadDeadline: TimeInterval = 30

    func transcriptSource(_ target: String?, window: String?, pane: StatusPane?, paneID: String?) -> ControlTranscriptLookup {
        switch resolver.resolveSessionTarget(target, window: window) {
        case .failure(let refusal):
            return .refused(refusal)
        case .success(let (store, id)):
            guard let session = store.session(withID: id) else { return .refused(ControlResponse(ok: false, error: "session not found")) }
            switch session.transcriptSource(token: paneID, pane: pane, claudeDirectory: claudeDirectory) {
            case .success(let source): return .source(source)
            case .failure(let refusal): return .refused(ControlResponse(ok: false, error: refusal.message))
            }
        }
    }

    /// transcriptRoute sends a read on an attached row to its origin and on a server row to its server; nil reads here.
    func transcriptRoute(_ request: ControlRequest) -> RemoteRoute? {
        forwardRoute(request, parse: ControlDispatcher.transcriptArguments, paneID: \.paneID) {
            TranscriptForward.words(session: $1, paneID: $2, pane: $0.pane, arguments: $0)
        }
    }

    /// fileRoute sends `session.file` on an attached or server row to the host whose transcript names the path.
    func fileRoute(_ request: ControlRequest) -> RemoteRoute? {
        forwardRoute(request, parse: ControlDispatcher.fileArguments, paneID: \.paneID, operands: { [$0.path] },
                     words: { FileForward.words(session: $1, paneID: $2, pane: $0.pane, arguments: $0) })
    }

    private func forwardRoute<Arguments>(_ request: ControlRequest, parse: (ControlArgs?) -> Result<Arguments, ControlResponse>,
                                         paneID: (Arguments) -> String?, operands: (Arguments) -> [String] = { _ in [] },
                                         words: (Arguments, String, String?) -> [String]) -> RemoteRoute? {
        guard case .success(let (store, id)) = resolver.resolveSessionTarget(request.target, window: request.args?.window),
              let row = store.session(withID: id) else { return nil }
        let origin = AttachedOrigin(row)
        let serverHost = row.remotePresentation?.binding.catalogOwned == true ? catalogPool(forSession: id)?.host : nil
        guard let host = origin?.host ?? serverHost else { return nil }
        if let refusal = pageCompanionRefusal(request) { return .refused(refusal) }
        let arguments: Arguments
        switch parse(request.args) {
        case .failure(let refusal): return .refused(refusal)
        case .success(let parsed): arguments = parsed
        }
        guard let origin else {
            return .transcript(host: host, row: id, words: words(arguments, id.uuidString, paneID(arguments)),
                               operands: operands(arguments), command: request.cmd)
        }
        var mappedPaneID: String?
        if let token = paneID(arguments).flatMap({ $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }) {
            let local = UUID(uuidString: token).flatMap { [row.paneIdentity, row.splitPaneIdentity].contains($0) ? $0 : nil }
            guard let local, let mapped = AttachedOrigin.originPaneID(of: row, local: local) else {
                return .refused(ControlResponse(ok: false, error: "unknown pane id: \(token)"))
            }
            mappedPaneID = mapped
        }
        return .transcript(host: host, row: id, words: words(arguments, origin.session, mappedPaneID),
                           operands: operands(arguments), command: request.cmd)
    }

    /// runTranscript runs a forwarded read on a pooled ssh channel and answers the host's reply unchanged.
    func runTranscript(host: String, row: UUID, words: [String], operands: [String], command: Command) async -> ControlResponse {
        let tooOld = ControlResponse(ok: false, error: "the Elis on \(host) is too old for \(command.rawValue)")
        let pool = catalogPool(forSession: row) ?? attachedTranscriptPool(host)
        let (user, path) = pool.leaseOnce()
        defer { pool.release(user) }
        guard await pool.ready(path) else { return ControlResponse(ok: false, error: "\(host) did not answer") }
        guard let argv = try? RemoteSession.controlCommand(host: host, arguments: words, operands: operands, controlPath: path) else {
            return ControlResponse(ok: false, error: "\(host) cannot be addressed")
        }
        let deadline = command == .sessionFile ? Self.fileReadDeadline : Self.remoteTreeDeadline
        let result = await remoteRunner.run(argv, deadline: deadline)
        if result.refusedArguments { return tooOld }
        // a file or transcript reply runs to megabytes, so it decodes off the main actor
        let stdout = result.stdout
        let decoded = await Task.detached(priority: .userInitiated) { try? JSONDecoder().decode(ControlResponse.self, from: Data(stdout.utf8)) }.value
        // a slow or offline host is a transient error, never "too old", which disables Chat on the phone
        guard let reply = decoded else {
            let stderr = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return ControlResponse(ok: false, error: "\(host) gave no answer\(stderr.isEmpty ? "" : " (\(stderr))")")
        }
        return reply.refusesUnknown(command) ? tooOld : reply
    }

    // never closed: an idle master exits after its ControlPersist
    private func attachedTranscriptPool(_ host: String) -> SshConnectionPool {
        if let pool = attachedTranscriptPools[host] { return pool }
        let runner = remoteRunner
        let pool = SshConnectionPool(host: host, root: Self.sshPoolRoot, key: "\(socketPath)|transcript|\(host)") { argv in
            await runner.run(argv, deadline: 15).status
        }
        attachedTranscriptPools[host] = pool
        return pool
    }
}
