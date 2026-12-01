import ArgumentParser
import ElisCore

extension Session {
    struct ViewMode: RequestCommand {
        static let configuration = CommandConfiguration(
            commandName: "view",
            abstract: "Show the agent canvas or the terminal on a session's agent pane.",
            discussion: """
                session view [terminal|canvas|toggle] [--level overview|turn|event] [--pane P] [--pane-id T] [--target T]

                The canvas shows the Claude Code conversation in the agent pane in place of its terminal. \
                toggle is the default; a --level with toggle shows the canvas at that level. \
                Read the shown canvas back from `canvas` in `tree`.
                """)
        @Argument(help: "terminal, canvas or toggle.") var mode: String = "toggle"
        @Option(name: .long, help: "The canvas level: overview, turn or event.") var level: String?
        @Option(name: .long, help: "Which pane: primary/left/top or split/right/bottom. Defaults to the agent pane.") var pane: String?
        @Option(name: .customLong("pane-id"), help: "Stable pane token ($ELIS_PANE_ID); overrides --pane when it resolves.") var paneID: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func validate() throws { try validatePaneArgument(pane) }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionView, target: target.target,
                           args: options.withWindow(ControlArgs(mode: mode, level: level, pane: pane, paneID: paneID)))
        }
    }
}
