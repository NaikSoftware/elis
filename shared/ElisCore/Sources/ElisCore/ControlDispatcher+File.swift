import Dispatch
import Foundation

/// `session.file`'s arguments, validated the same way on every host.
public struct SessionFileArguments: Sendable, Equatable {
    public var pane: StatusPane?
    public var paneID: String?
    public var path: String
    public var maxBytes: Int?
}

extension ControlDispatcher {
    nonisolated public static func fileArguments(_ args: ControlArgs?) -> Result<SessionFileArguments, ControlResponse> {
        func refuse(_ error: String) -> Result<SessionFileArguments, ControlResponse> {
            .failure(ControlResponse(ok: false, error: error))
        }
        guard let path = args?.path, !path.isEmpty else { return refuse("session.file needs a path") }
        if let maxBytes = args?.maxBytes, maxBytes <= 0 { return refuse("max-bytes must be greater than 0") }
        let pane: StatusPane?
        switch parseSurfacePane(args?.pane) {
        case .rejected(let rejection): return .failure(rejection)
        case .pane(let parsed): pane = parsed
        }
        if pane == .scratch { return refuse("session.file reads --pane left or right") }
        return .success(SessionFileArguments(pane: pane, paneID: args?.paneID, path: path, maxBytes: args?.maxBytes))
    }

    func dispatchSessionFile(_ request: ControlRequest) async -> ControlResponse {
        let arguments: SessionFileArguments
        switch Self.fileArguments(request.args) {
        case .failure(let refusal): return refusal
        case .success(let parsed): arguments = parsed
        }
        switch actions.transcriptSource(request.target, window: request.args?.window, pane: arguments.pane, paneID: arguments.paneID) {
        case .tooOld: return ControlResponse(ok: false, error: "the Elis on this host is too old for session.file")
        case .refused(let refusal): return refusal
        case .source(let source):
            return await withCheckedContinuation { (continuation: CheckedContinuation<ControlResponse, Never>) in
                DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: Self.fileResponse(source, arguments)) }
            }
        }
    }

    /// The blocking read behind `session.file`, public for the Linux Qt app's bridge. Nothing touches the requested
    /// path before the transcript scope check passes.
    nonisolated public static func fileResponse(_ source: ControlTranscriptSource, _ arguments: SessionFileArguments) -> ControlResponse {
        if source.agent == .antigravity { return ControlResponse(ok: false, error: ControlTranscriptRefusal.noAdapter.message) }
        let outOfScope = ControlResponse(ok: false, error: "path is not in this session's transcript")
        guard let path = ClaudeTranscriptPaths.normalized(arguments.path, cwd: source.cwd,
                                                          home: FileManager.default.homeDirectoryForCurrentUser.path),
              ClaudeTranscript.instance(directory: source.claudeDirectory).mentions(path, sessionID: source.claudeSessionID)
        else { return outOfScope }
        switch SessionFile.read(path: path, maxBytes: arguments.maxBytes) {
        case .failure(let refusal): return refusal
        case .success(let file):
            var result = ControlResult()
            result.file = file
            return ControlResponse(ok: true, result: result)
        }
    }
}
