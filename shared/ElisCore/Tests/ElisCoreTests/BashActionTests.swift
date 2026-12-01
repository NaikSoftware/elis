import Testing
@testable import ElisCore

struct BashActionTests {
    @Test(arguments: [
        ("swift test --filter Foo", BashAction.test), ("cd macos && make lint", .lint),
        ("FOO=1 xcodebuild -scheme Elis build", .build),
        ("git status && git commit -m 'run the test'", .gitWrite), ("grep -rn test src | head", .search),
        ("git log --oneline", .gitRead), ("./scripts/run.sh", .run), ("echo build test lint", .other), ("", .other),
        ("git commit -m 'a; swift test'", .gitWrite), ("sudo make test-app", .test), ("xcodebuild -scheme X test", .test),
        ("scripts/setup.sh", .build), ("git worktree add ../x", .gitWrite), ("git worktree list", .gitRead),
        ("gh pr create --title t", .gitWrite), ("gh pr view 3", .gitRead), ("sed -n 1,5p f", .search),
        ("npm run test", .test), ("a=1\nswift build", .build), ("make", .build),
        ("git -C dir commit -m x", .gitWrite), ("git -c k=v push", .gitWrite), ("make -C macos lint", .lint),
        ("make -C macos test-app", .test), ("make -j 8 test", .test), ("make lint test", .test),
        ("gh -R o/r pr create", .gitWrite), ("echo \"a \\\"x\\\" ; swift test\"", .other),
        ("cat > f <<'EOF'\ngit push\nEOF", .search), ("cat > f <<'EOF'\nit's\nEOF\nswift test", .test),
        ("cat <<-EOF | grep x\n\tgit push\n\tEOF\nls", .search), ("cd x && \\\n  make test", .test),
    ])
    func classifiesByProgramNeverByArgumentWords(_ command: String, _ expected: BashAction) {
        #expect(BashAction.classify(command) == expected)
    }

    @Test func aLongCommandStaysFast() {
        let script = String(repeating: "echo 'a; b' && x=1 || true\n", count: 50_000) + "swift test"
        #expect(BashAction.classify(script) == .test)
    }
}
