import Foundation

/// TestOutcome is the verdict of a test run, read from its summary line or else its exit code.
public struct TestOutcome: Equatable, Sendable {
    public var passed: Int?
    public var failed: Int?
    public var ok: Bool

    public init(passed: Int? = nil, failed: Int? = nil, ok: Bool) {
        self.passed = passed
        self.failed = failed
        self.ok = ok
    }

    public var label: String {
        if !ok { return failed.map { $0 > 0 ? "\($0) fail" : "fail" } ?? "fail" }
        return passed.map { "\($0) ok" } ?? "ok"
    }

    nonisolated(unsafe) private static let xctest = try! Regex(#"Executed (\d+) tests?, with (\d+) failures?"#)
    nonisolated(unsafe) private static let swiftTesting = try! Regex(
        #"Test run with (\d+) tests?(?: in \d+ suites?)? (passed|failed)(?:.*? with (\d+) issues?)?"#)
    nonisolated(unsafe) private static let flutter = try! Regex(
        #"\+(\d+)(?: ~\d+)?(?: -(\d+))?: (All tests passed|Some tests failed)"#)
    nonisolated(unsafe) private static let ctest = try! Regex(#"(\d+) tests? failed out of (\d+)"#)
    nonisolated(unsafe) private static let qt = try! Regex(#"Totals: (\d+) passed, (\d+) failed"#)

    public static func parse(output: String?, exitCode: Int?) -> TestOutcome? {
        if let output, let found = fromSummary(output) { return found }
        guard let exitCode else { return nil }
        return TestOutcome(ok: exitCode == 0)
    }

    private static func fromSummary(_ output: String) -> TestOutcome? {
        let lines = output.split(whereSeparator: \.isNewline)
        func last(_ regex: Regex<AnyRegexOutput>) -> [Substring?]? {
            for line in lines.reversed() {
                if let match = try? regex.firstMatch(in: line) { return match.output.dropFirst().map(\.substring) }
            }
            return nil
        }
        func int(_ part: Substring?) -> Int? { part.flatMap { Int($0) } }

        if let c = last(xctest), let n = int(c[0]), let m = int(c[1]) {
            return TestOutcome(passed: max(n - m, 0), failed: m, ok: m == 0)
        }
        if let c = last(swiftTesting), let n = int(c[0]) {
            let ok = c[1] == "passed"
            return TestOutcome(passed: ok ? n : nil, failed: ok ? 0 : int(c[2]), ok: ok)
        }
        if let c = last(flutter), let n = int(c[0]) {
            let ok = c[2] == "All tests passed"
            return TestOutcome(passed: n, failed: ok ? 0 : int(c[1]), ok: ok)
        }
        if let c = last(ctest), let m = int(c[0]), let n = int(c[1]) {
            return TestOutcome(passed: max(n - m, 0), failed: m, ok: m == 0)
        }
        if let c = last(qt), let p = int(c[0]), let f = int(c[1]) {
            return TestOutcome(passed: p, failed: f, ok: f == 0)
        }
        return nil
    }
}
