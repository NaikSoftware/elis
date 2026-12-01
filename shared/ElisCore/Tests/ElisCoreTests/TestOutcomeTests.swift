import Testing
@testable import ElisCore

struct TestOutcomeTests {
    @Test func xctestSummaryGivesCounts() {
        let outcome = TestOutcome.parse(output: "Executed 412 tests, with 0 failures (0 unexpected)", exitCode: 0)
        #expect(outcome?.passed == 412)
        #expect(outcome?.failed == 0)
        #expect(outcome?.label == "412 ok")
    }

    @Test func swiftTestingFailureGivesIssues() {
        let outcome = TestOutcome.parse(output: "Test run with 30 tests failed after 1.2 seconds with 3 issues.", exitCode: 1)
        #expect(outcome?.label == "3 fail")
        #expect(outcome?.ok == false)
        #expect(TestOutcome.parse(output: "Test run with 30 tests in 4 suites passed after 1 seconds.", exitCode: 0)?.label == "30 ok")
    }

    @Test func flutterSummaryGivesBothCounts() {
        let outcome = TestOutcome.parse(output: "00:03 +40 -2: Some tests failed.", exitCode: 1)
        #expect(outcome?.passed == 40)
        #expect(outcome?.failed == 2)
        #expect(outcome?.label == "2 fail")
    }

    @Test func ctestSummaryGivesFailedOutOfTotal() {
        let outcome = TestOutcome.parse(output: "92% tests passed, 3 tests failed out of 38", exitCode: 8)
        #expect(outcome?.passed == 35)
        #expect(outcome?.failed == 3)
    }

    @Test func qtTotalsGiveCounts() {
        #expect(TestOutcome.parse(output: "Totals: 12 passed, 1 failed, 0 skipped", exitCode: 1)?.label == "1 fail")
    }

    @Test func theLastSummaryWins() {
        let output = "Executed 3 tests, with 1 failures\nnoise\nExecuted 9 tests, with 0 failures\n"
        #expect(TestOutcome.parse(output: output, exitCode: 0)?.label == "9 ok")
    }

    @Test func aSwiftTestingSummaryAfterAnEmptyXCTestOneWins() {
        let output = "Executed 0 tests, with 0 failures (0 unexpected)\nTest run with 30 tests failed after 1 seconds with 3 issues."
        #expect(TestOutcome.parse(output: output, exitCode: 1)?.label == "3 fail")
    }

    @Test func withoutASummaryTheExitCodeDecides() {
        #expect(TestOutcome.parse(output: nil, exitCode: 0)?.label == "ok")
        #expect(TestOutcome.parse(output: "noise", exitCode: 1)?.label == "fail")
        #expect(TestOutcome.parse(output: nil, exitCode: nil) == nil)
    }

    @Test func xctestSkippedAndSingularForms() {
        #expect(TestOutcome.parse(output: "Executed 5 tests, with 2 tests skipped and 1 failure (0 unexpected)", exitCode: 1)?.label == "1 fail")
        #expect(TestOutcome.parse(output: "Executed 1 test, with 0 failures", exitCode: 0)?.label == "1 ok")
    }

    @Test(.timeLimit(.minutes(1))) func aHugeOutputStaysFast() {
        let output = String(repeating: "line of build noise here\n", count: 200_000) + "Totals: 1 passed, 0 failed"
        #expect(TestOutcome.parse(output: output, exitCode: nil)?.label == "1 ok")
    }
}
