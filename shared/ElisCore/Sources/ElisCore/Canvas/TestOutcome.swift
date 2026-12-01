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

    nonisolated(unsafe) private static let xctest = try! Regex(#"Executed (\d+) tests?, with (?:\d+ tests? skipped and )?(\d+) failures?"#)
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

    nonisolated(unsafe) private static let families = [xctest, swiftTesting, flutter, ctest, qt]

    private static func fromSummary(_ output: String) -> TestOutcome? {
        func int(_ part: Substring?) -> Int? { part.flatMap { Int($0) } }
        // One backward pass: swift test prints XCTest's zero line before swift-testing's real one.
        for line in output.split(whereSeparator: \.isNewline).reversed() {
            for (family, regex) in families.enumerated() {
                guard let match = try? regex.firstMatch(in: line) else { continue }
                let c = match.output.dropFirst().map(\.substring)
                switch family {
                case 0:
                    guard let n = int(c[0]), let m = int(c[1]) else { continue }
                    return TestOutcome(passed: max(n - m, 0), failed: m, ok: m == 0)
                case 1:
                    guard let n = int(c[0]) else { continue }
                    let ok = c[1] == "passed"
                    return TestOutcome(passed: ok ? n : nil, failed: ok ? 0 : int(c[2]), ok: ok)
                case 2:
                    guard let n = int(c[0]) else { continue }
                    let ok = c[2] == "All tests passed"
                    return TestOutcome(passed: n, failed: ok ? 0 : int(c[1]), ok: ok)
                case 3:
                    guard let m = int(c[0]), let n = int(c[1]) else { continue }
                    return TestOutcome(passed: max(n - m, 0), failed: m, ok: m == 0)
                default:
                    guard let p = int(c[0]), let f = int(c[1]) else { continue }
                    return TestOutcome(passed: p, failed: f, ok: f == 0)
                }
            }
        }
        return nil
    }
}
