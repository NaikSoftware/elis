import ElisCore
import Foundation

/// The next pane state and the status change, if any, from a report, a title or a restored screen.
@_cdecl("elis_codex_terminal_status")
public func elisCodexTerminalStatus(_ json: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>? {
    struct Input: Decodable {
        let title: String?
        let programStatus: String?
        let restoredScreen: String?
        let previous: String?
    }
    struct Report: Encodable {
        let status: AgentStatus
        let blink: Bool
        let autoReset: Bool
    }
    struct Output: Encodable {
        let state: String
        let status: Report?

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: Keys.self)
            try container.encode(state, forKey: .state)
            try container.encode(status, forKey: .status)
        }

        private enum Keys: String, CodingKey { case state, status }
    }
    guard let input = try? JSONDecoder().decode(Input.self, from: Data(String(cString: json).utf8)) else { return strdup("null") }
    let state: CodexTerminalState
    if let body = input.programStatus {
        guard let parsed = CodexTerminalState(programStatus: body) else { return strdup("null") }
        state = parsed
    } else if let screen = input.restoredScreen {
        guard let parsed = CodexTerminalState(restoredScreen: screen) else { return strdup("null") }
        state = parsed
    } else if let title = input.title {
        state = CodexTerminalState(title: title)
    } else {
        return strdup("null")
    }
    let report = state.status(after: input.previous.flatMap(CodexTerminalState.init(rawValue:)))
    return encoded(Output(state: state.rawValue,
                          status: report.map { Report(status: $0.status, blink: $0.blink, autoReset: $0.autoReset) }))
}
