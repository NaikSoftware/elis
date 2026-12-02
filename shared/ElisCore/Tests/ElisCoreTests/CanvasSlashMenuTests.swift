import Testing
@testable import ElisCore

struct CanvasSlashMenuTests {
    private let all = [
        ControlTranscriptCommand(name: "review", description: "Review a PR", source: "builtin"),
        ControlTranscriptCommand(name: "model", description: "Set the model", source: "builtin", panel: true),
        ControlTranscriptCommand(name: "security-review", description: "Security review", source: "builtin"),
    ]

    @Test func aSlashOpensEveryCommand() {
        #expect(CanvasSlashMenu.matches(all, typed: "/").map(\.name) == ["review", "model", "security-review"])
    }

    @Test func prefixMatchesComeFirst() {
        #expect(CanvasSlashMenu.matches(all, typed: "/REV").map(\.name) == ["review", "security-review"])
        #expect(CanvasSlashMenu.matches(all, typed: "/view").map(\.name) == ["review", "security-review"])
    }

    @Test func whitespaceClosesTheMenu() {
        #expect(CanvasSlashMenu.matches(all, typed: "/review ").isEmpty)
        #expect(CanvasSlashMenu.matches(all, typed: "/rev\n").isEmpty)
        #expect(CanvasSlashMenu.matches(all, typed: "review").isEmpty)
    }

    @Test func noMatchGivesNoMenu() {
        #expect(CanvasSlashMenu.matches(all, typed: "/zzz").isEmpty)
    }

    @Test func onlyAPanelCommandOpensAPanel() {
        #expect(CanvasSlashMenu.opensPanel("/model opus", in: all))
        #expect(CanvasSlashMenu.opensPanel("/model", in: all))
        #expect(!CanvasSlashMenu.opensPanel("/review", in: all))
        #expect(!CanvasSlashMenu.opensPanel("/models", in: all))
    }
}
