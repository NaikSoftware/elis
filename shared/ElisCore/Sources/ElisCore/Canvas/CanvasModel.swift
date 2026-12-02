import Foundation

public enum CanvasChipClass: String, Sendable {
    case test, build, lint, gitWrite, gitRead, search, run, other, read, edit, mcp, agent, workflow, skill, web
}

public enum CanvasDenial: String, Sendable { case auto, rule, hook, user }

/// One tool call; `id` is its item's uuid and `server` the `SERVER` of an `mcp__SERVER__tool` name.
public struct CanvasChip: Equatable, Sendable, Identifiable {
    public var id: String
    public var cls: CanvasChipClass
    public var name: String
    public var durationMs: Int?
    public var failed: Bool
    public var denial: CanvasDenial?
    public var background: Bool
    public var running: Bool
    public var outcome: TestOutcome?
    public var server: String?

    public init(id: String, cls: CanvasChipClass, name: String, durationMs: Int? = nil, failed: Bool = false, denial: CanvasDenial? = nil,
                background: Bool = false, running: Bool = false, outcome: TestOutcome? = nil, server: String? = nil) {
        self.id = id
        self.cls = cls
        self.name = name
        self.durationMs = durationMs
        self.failed = failed
        self.denial = denial
        self.background = background
        self.running = running
        self.outcome = outcome
        self.server = server
    }
}

public enum CanvasBlockKind: Equatable, Sendable {
    case prompt, reply, pile, edit, agent, workflow, question, permission, badge, message, taskEnd, recap, compactBand, error, command
}

public enum CanvasLane: Hashable, Sendable { case lead, agent(String) }

public struct CanvasBlock: Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: CanvasBlockKind
    public var turn: Int
    public var lane: CanvasLane
    public var at: Int
    public var time: Date?
    public var text: String?
    public var chips: [CanvasChip] = []
    public var thinkingMs: Int?
    public var paths: [String] = []
    public var morePaths = 0
    /// The byte sizes of the images pasted with a prompt.
    public var images: [Int] = []
    public var itemIDs: [String] = []
    public var sender: String?
    public var color: String?
    /// Set on a composer prompt whose transcript item has not arrived.
    public var local: CanvasLocalPrompt.State?

    public init(id: String, kind: CanvasBlockKind, turn: Int, lane: CanvasLane, at: Int, time: Date? = nil, text: String? = nil) {
        self.id = id
        self.kind = kind
        self.turn = turn
        self.lane = lane
        self.at = at
        self.time = time
        self.text = text
    }
}

public enum CanvasTurnEnd: String, Sendable { case done, failed, waiting, running }

public struct CanvasRun: Equatable, Sendable {
    public var cls: CanvasChipClass
    public var count: Int
    public var failed: Bool

    public init(cls: CanvasChipClass, count: Int, failed: Bool) {
        self.cls = cls
        self.count = count
        self.failed = failed
    }
}

/// One prompt and what followed it; `id` is 1-based and `blocks` indexes the turn's lead blocks in `CanvasModel.blocks`.
public struct CanvasTurn: Equatable, Sendable, Identifiable {
    public var id: Int
    public var start: Date?
    public var durationMs: Int?
    public var end: CanvasTurnEnd = .done
    public var added = 0
    public var removed = 0
    public var errors = 0
    public var denials: [CanvasDenial: Int] = [:]
    public var pr: String?
    public var sequence: [CanvasRun] = []
    public var prompt: String
    public var blocks: Range<Int>

    public init(id: Int, start: Date?, prompt: String, blocks: Range<Int>) {
        self.id = id
        self.start = start
        self.prompt = prompt
        self.blocks = blocks
    }
}

public struct CanvasRailMark: Equatable, Sendable {
    public enum Kind: Sendable { case testOk, testFail, error, denial, message }
    public var kind: Kind
    public var time: Date

    public init(kind: Kind, time: Date) {
        self.kind = kind
        self.time = time
    }
}

/// One subagent's lifetime; `id` is its `agentId` and `state` is `running`, `done` or `failed`.
public struct CanvasRail: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var color: String?
    public var start: Date?
    public var end: Date?
    public var state: String
    public var marks: [CanvasRailMark] = []
    public var column = 0

    public init(id: String, name: String, color: String? = nil, start: Date? = nil, end: Date? = nil, state: String) {
        self.id = id
        self.name = name
        self.color = color
        self.start = start
        self.end = end
        self.state = state
    }
}

public struct CanvasSeam: Equatable, Sendable {
    public var afterBlock: Int
    public var gapMs: Int

    public init(afterBlock: Int, gapMs: Int) {
        self.afterBlock = afterBlock
        self.gapMs = gapMs
    }
}

public struct CanvasServer: Equatable, Sendable, Identifiable {
    public var id: String
    public var calls: Int
    public var errors: Int
    public var medianMs: Int?
    public var inFlight: Int

    public init(id: String, calls: Int, errors: Int, medianMs: Int?, inFlight: Int) {
        self.id = id
        self.calls = calls
        self.errors = errors
        self.medianMs = medianMs
        self.inFlight = inFlight
    }
}

public struct CanvasNow: Equatable, Sendable {
    public var turn: Int?
    public var turnStart: Date?
    public var running: CanvasChip?
    public var agents = 0
    public var background: [CanvasChip] = []
    public var waiting = false

    public init() {}
}

public struct CanvasModel: Equatable, Sendable {
    public var blocks: [CanvasBlock] = []
    public var turns: [CanvasTurn] = []
    public var rails: [CanvasRail] = []
    public var seams: [CanvasSeam] = []
    public var servers: [CanvasServer] = []
    public var now = CanvasNow()
    public var costUSD: Double?

    public init() {}
}
