public enum PromptGateOutcome: String, Sendable { case done, mismatch, timeout, writeFailed, cancelled }

public struct PromptGateResult: Sendable, Equatable {
    public var outcome: PromptGateOutcome
    public var step: Int, total: Int
    public var reason: String // "" only when done
    public var ok: Bool { outcome == .done }

    public init(outcome: PromptGateOutcome, step: Int, total: Int, reason: String) {
        self.outcome = outcome
        self.step = step
        self.total = total
        self.reason = reason
    }
}

/// Port of `write_gate.dart`'s `WriteGate._send`: the expected screen, one write, the screen's answer, per step.
/// The caller owns busy and blocked state and cancellation; a cancelled run writes nothing more.
public struct PromptGate: Sendable {
    public var timeout: Duration // per step
    public var poll: Duration // how often read() is called while a step waits

    public init(timeout: Duration = .seconds(2), poll: Duration = .milliseconds(50)) {
        self.timeout = timeout
        self.poll = poll
    }

    public func run(_ steps: [PromptStep],
                    read: @Sendable () async -> ScreenGrid?,
                    write: @Sendable (PromptWrite) async -> Bool,
                    pasteSafe: @Sendable (String) -> Bool) async -> PromptGateResult {
        var escape: ContinuousClock.Instant? // escapeGap after the last Esc went out
        var result = PromptGateResult(outcome: .done, step: steps.count, total: steps.count, reason: "")
        for (i, step) in steps.enumerated() {
            if let outcome = await send(step, escape: &escape, read: read, write: write, pasteSafe: pasteSafe) {
                result = PromptGateResult(outcome: outcome.0, step: i + 1, total: steps.count, reason: outcome.1)
                break
            }
        }
        if let escape { await Task { try? await Task.sleep(until: escape, clock: .continuous) }.value }
        return result
    }

    /// Reads until a grid passes `done`, for one step's timeout; false when none did.
    public func wait(until done: @Sendable (ScreenGrid) -> Bool, read: @Sendable () async -> ScreenGrid?) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !Task.isCancelled {
            if let g = await read(), done(g) { return true }
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: poll)
        }
        return false
    }

    private func send(_ step: PromptStep, escape: inout ContinuousClock.Instant?,
                      read: @Sendable () async -> ScreenGrid?,
                      write: @Sendable (PromptWrite) async -> Bool,
                      pasteSafe: @Sendable (String) -> Bool) async -> (PromptGateOutcome, String)? {
        guard !Task.isCancelled else { return (.cancelled, "The answer was cancelled") }
        if let escape { try? await Task.sleep(until: escape, clock: .continuous) }
        guard let before = await read(), step.ready(before) else {
            return (.mismatch, step.why ?? "Claude's screen is not as expected")
        }
        if case let .paste(text) = step.write, !pasteSafe(text) { return (.mismatch, "Claude is not accepting pastes") }
        guard !Task.isCancelled else { return (.cancelled, "The answer was cancelled") }
        let wrote = await write(step.write)
        if step.write == .key(.escape) { escape = .now + PromptKeys.escapeGap }
        guard wrote else { return (.writeFailed, "The key did not reach the computer") }
        let deadline = ContinuousClock.now + timeout
        while true {
            if let g = await read(), step.done(g) { return nil }
            guard !Task.isCancelled else { return (.cancelled, "The answer was cancelled") }
            guard ContinuousClock.now < deadline else { return (.timeout, "Claude's screen did not change") }
            try? await Task.sleep(for: poll)
        }
    }
}
