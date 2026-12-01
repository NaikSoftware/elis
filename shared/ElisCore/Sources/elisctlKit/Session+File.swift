import ArgumentParser
import ElisCore

extension Session {
    struct File: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print a file the Claude conversation in a session's pane mentions.",
            discussion: """
            session file PATH [--max-bytes N] [--pane P] [--pane-id T] [--target T]

            The host reads PATH only when the conversation names it. A relative PATH is joined to the agent's \
            directory on the host. Prints a text file's head, else its type and size. --json prints the \
            response, with an image's bytes in base64.
            """
        )
        @Argument(help: "The file, as the conversation names it; put it after -- when it starts with -.") var path: String
        @Option(name: .long, help: "Which pane's Claude: primary/left/top or split/right/bottom. Defaults to the session's agent pane.") var pane: String?
        @Option(name: .customLong("pane-id"), help: "Stable pane token ($ELIS_PANE_ID); overrides --pane when it resolves.") var paneID: String?
        @Option(name: .long, help: "Read at most this many bytes.") var maxBytes: Int?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func validate() throws {
            if let maxBytes, maxBytes <= 0 {
                throw ValidationError("--max-bytes must be greater than 0")
            }
            try validatePaneArgument(pane)
        }

        func makeRequest() throws -> ControlRequest {
            var args = ControlArgs(pane: pane, paneID: paneID)
            args.path = path
            args.maxBytes = maxBytes
            return ControlRequest(cmd: .sessionFile, target: target.target, args: options.withWindow(args))
        }
    }
}

extension SocketClient {
    static func formatFile(_ file: ControlFileRead) -> String {
        let truncated = file.truncated == true
        guard let text = file.text else { return "\(file.mimeType) \(file.size) bytes" + (truncated ? " (truncated)" : "") }
        return truncated ? text + "\n(truncated)" : text
    }
}
