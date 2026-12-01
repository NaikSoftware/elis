import Foundation

/// One row of a `session.transcript` page; `kind` names which optional fields apply (control-api.md).
public struct ControlTranscriptItem: Codable, Sendable, Equatable {
    public var kind: String
    public var uuid: String
    public var at: Int
    public var time: String?
    public var text: String?
    public var promptSource: String?
    public var origin: String?
    public var clipped: Bool?
    public var mediaType: String?
    public var bytes: Int?
    public var data: String?
    public var name: String?
    public var args: String?
    public var message: String?
    public var durationMs: Int?
    public var id: String?
    public var arg: String?
    public var mark: String?
    public var running: Bool?
    public var output: String?
    public var patch: [ControlTranscriptHunk]?
    public var file: String?
    public var isError: Bool?
    public var rejected: Bool?
    public var exitCode: Int?
    public var readOnly: Bool?
    public var agentType: String?
    public var agentName: String?
    public var agentColor: String?
    public var trigger: String?
    public var level: String?
    public var channel: String?
    public var from: String?
    public var summary: String?
    public var status: String?
    public var doneTime: String?
    public var command: String?
    public var background: Bool?
    public var taskId: String?
    public var denial: String?
    public var decisionSource: String?
    /// The permission decision `decisionSource` made: `allow` or `deny`.
    public var decision: String?
    public var messageCount: Int?
    public var agentId: String?
    public var runId: String?

    public init(kind: String, uuid: String, at: Int, time: String? = nil) {
        self.kind = kind
        self.uuid = uuid
        self.at = at
        self.time = time
    }
}

public struct ControlTranscriptHunk: Codable, Sendable, Equatable {
    public var oldStart: Int
    public var oldLines: Int
    public var newStart: Int
    public var newLines: Int
    public var lines: [String]

    public init(oldStart: Int, oldLines: Int, newStart: Int, newLines: Int, lines: [String]) {
        self.oldStart = oldStart
        self.oldLines = oldLines
        self.newStart = newStart
        self.newLines = newLines
        self.lines = lines
    }
}

/// An open prompt-capable tool call; `source` is `main` or the bare subagent id.
public struct ControlTranscriptPending: Codable, Sendable, Equatable {
    public var id: String
    public var uuid: String
    public var source: String
    public var agentType: String?
    public var agentName: String?
    public var name: String
    public var input: JSONValue?
    public var clipped: Bool?

    public init(id: String, uuid: String, source: String, agentType: String? = nil, agentName: String? = nil,
                name: String, input: JSONValue? = nil, clipped: Bool? = nil) {
        self.id = id
        self.uuid = uuid
        self.source = source
        self.agentType = agentType
        self.agentName = agentName
        self.name = name
        self.input = input
        self.clipped = clipped
    }
}

public struct ControlTranscriptPR: Codable, Sendable, Equatable {
    public var prNumber: Int?
    public var prRepository: String?
    public var prUrl: String?

    public init(prNumber: Int? = nil, prRepository: String? = nil, prUrl: String? = nil) {
        self.prNumber = prNumber
        self.prRepository = prRepository
        self.prUrl = prUrl
    }
}

public struct ControlTranscriptTodo: Codable, Sendable, Equatable {
    public var content: String
    public var status: String
    public var activeForm: String?

    public init(content: String, status: String, activeForm: String? = nil) {
        self.content = content
        self.status = status
        self.activeForm = activeForm
    }
}

/// Session-wide fields folded from the whole file, the last record of each type winning.
public struct ControlTranscriptMeta: Codable, Sendable, Equatable {
    public var title: String?
    public var lastPrompt: String?
    public var permissionMode: String?
    public var pr: ControlTranscriptPR?
    public var agentName: String?
    public var model: String?
    public var effort: String?
    public var todos: [ControlTranscriptTodo]?
    public var queued: [String]?
    public var continuedIn: String?
    public var skillsAt: Int?
    public var agents: [ControlTranscriptAgent]?
    public var workflows: [ControlTranscriptWorkflow]?
    public var cost: ControlTranscriptCost?

    public init() {}
}

/// Claude Code's last `cost-state` record; durations are milliseconds as written.
public struct ControlTranscriptCost: Codable, Sendable, Equatable {
    public var totalCostUSD: Double?
    public var totalDuration: Int?
    public var totalAPIDuration: Int?
    public var totalToolDuration: Int?
    public var totalLinesAdded: Int?
    public var totalLinesRemoved: Int?

    public init() {}
}

/// One subagent; `id` is its Agent call's tool_use id and `state` is `running`, `done`, `failed` or `stopped`.
public struct ControlTranscriptAgent: Codable, Sendable, Equatable {
    public var id: String
    public var agentType: String?
    public var name: String?
    public var color: String?
    public var description: String?
    public var startedAt: String?
    public var state: String
    public var agentId: String?

    public init(id: String, state: String) {
        self.id = id
        self.state = state
    }
}

/// One declared phase of a Claude Code dynamic workflow (`meta.phases` in its script).
public struct ControlTranscriptWorkflowPhase: Codable, Sendable, Equatable {
    public var title: String
    public var detail: String?

    public init(title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }
}

/// One agent step inside a Claude Code dynamic workflow (`journal.jsonl` and its `agent-<id>.jsonl`).
public struct ControlTranscriptWorkflowStep: Codable, Sendable, Equatable {
    public var id: String
    public var label: String
    public var phase: String?
    public var state: String
    public var activity: String?
    public var tools: Int?
    public var startedAt: String?

    public init(id: String, label: String, state: String, phase: String? = nil,
                activity: String? = nil, tools: Int? = nil, startedAt: String? = nil) {
        self.id = id
        self.label = label
        self.state = state
        self.phase = phase
        self.activity = activity
        self.tools = tools
        self.startedAt = startedAt
    }
}

/// One Claude Code dynamic workflow; `id` is its Workflow call's tool_use id and `state` is `running`, `done`, `failed` or `stopped`.
public struct ControlTranscriptWorkflow: Codable, Sendable, Equatable {
    public var id: String
    public var runId: String?
    public var name: String
    public var summary: String?
    public var state: String
    public var startedAt: String?
    public var phases: [ControlTranscriptWorkflowPhase]?
    public var steps: [ControlTranscriptWorkflowStep]?

    public init(id: String, name: String, state: String, runId: String? = nil, summary: String? = nil,
                startedAt: String? = nil, phases: [ControlTranscriptWorkflowPhase]? = nil,
                steps: [ControlTranscriptWorkflowStep]? = nil) {
        self.id = id
        self.name = name
        self.state = state
        self.runId = runId
        self.summary = summary
        self.startedAt = startedAt
        self.phases = phases
        self.steps = steps
    }
}

public struct ControlTranscriptCommand: Codable, Sendable, Equatable {
    public var name: String
    public var description: String
    public var source: String
    public var panel: Bool?

    public init(name: String, description: String, source: String, panel: Bool? = nil) {
        self.name = name
        self.description = description
        self.source = source
        self.panel = panel
    }
}

/// Any JSON value, so a tool input travels as written.
public indirect enum JSONValue: Codable, Sendable, Equatable {
    case string(String), number(Double), bool(Bool), null, array([JSONValue]), object([String: JSONValue])

    /// From `JSONSerialization` output. It round-trips through `JSONDecoder` because an `NSNumber` cannot tell
    /// `true` from `1` portably across Darwin and Linux.
    public init?(any: Any) {
        guard JSONSerialization.isValidJSONObject([any]),
              let data = try? JSONSerialization.data(withJSONObject: [any]),
              let values = try? JSONDecoder().decode([JSONValue].self, from: data),
              let value = values.first
        else { return nil }
        self = value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

/// The transcript a host found for the addressed pane; the host names the agent's directory, so tests point it at a temp dir.
/// For `.antigravity` the id is the agy conversation and the directory `AntigravityHome.directory()`.
public struct ControlTranscriptSource: Sendable, Equatable {
    public var claudeSessionID: String
    public var pane: StatusPane
    public var claudeDirectory: String
    public var agent: SessionLauncher
    /// The agent's working directory, which a relative `session.file` path is joined to.
    public var cwd: String?

    public init(claudeSessionID: String, pane: StatusPane, claudeDirectory: String, agent: SessionLauncher = .claude, cwd: String? = nil) {
        self.claudeSessionID = claudeSessionID
        self.pane = pane
        self.claudeDirectory = claudeDirectory
        self.agent = agent
        self.cwd = cwd
    }
}

public enum ControlTranscriptLookup: Sendable, Equatable {
    case source(ControlTranscriptSource)
    case refused(ControlResponse)

    /// What a host predating `session.transcript` answers; the phone reads `too old` as a host without Chat.
    public static let tooOld = ControlTranscriptLookup.refused(
        ControlResponse(ok: false, error: "the Elis on this host is too old for session.transcript"))
}

public struct ControlTranscriptRefusal: Error, Equatable {
    public let message: String

    public init(message: String) { self.message = message }

    public static let noAdapter = ControlTranscriptRefusal(message: "no adapter")
}

/// TranscriptForward is a `session.transcript` read as the remote host's own `elisctl` arguments.
public enum TranscriptForward {
    /// words join each free value to its flag, so a value starting with `-` is never read as an option.
    public static func words(session: String, paneID: String?, pane: StatusPane?, arguments: ClaudeTranscriptArguments) -> [String] {
        ["session", "transcript", "--target", session] + paneWords(paneID: paneID, pane: pane)
            + (arguments.after.map { ["--after=\($0)"] } ?? []) + (arguments.before.map { ["--before=\($0)"] } ?? [])
            + (arguments.held.map { ["--transcript=" + $0] } ?? []) + ["--max-bytes=\(arguments.maxBytes)"]
            + (arguments.agent.map { ["--agent=" + $0] } ?? []) + (arguments.detail ? ["--detail"] : [])
    }

    static func paneWords(paneID: String?, pane: StatusPane?) -> [String] {
        paneID.map { ["--pane-id=" + $0] } ?? pane.map { ["--pane", $0.rawValue] } ?? []
    }
}

/// FileForward is a `session.file` read as the remote host's own `elisctl` arguments; the path is not among them, it
/// goes as `RemoteSession.controlCommand`'s operand, after `--json` and `--`.
public enum FileForward {
    public static func words(session: String, paneID: String?, pane: StatusPane?, arguments: SessionFileArguments) -> [String] {
        ["session", "file", "--target", session] + TranscriptForward.paneWords(paneID: paneID, pane: pane)
            + (arguments.maxBytes.map { ["--max-bytes=\($0)"] } ?? [])
    }
}
