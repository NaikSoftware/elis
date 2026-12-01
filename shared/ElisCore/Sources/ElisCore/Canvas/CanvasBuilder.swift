import Foundation

/// CanvasBuilder folds transcript items into the canvas model in one pass over items sorted by `at`.
public enum CanvasBuilder {
    public static func build(items: [ControlTranscriptItem], pending: [ControlTranscriptPending], meta: ControlTranscriptMeta?,
                             agentItems: [String: [ControlTranscriptItem]] = [:], screenPrompt: Bool = false) -> CanvasModel {
        var build = CanvasBuild(pending: pending, meta: meta)
        for item in ordered(items) { build.lead(item) }
        build.closeTurn()
        build.agentLanes(agentItems)
        return build.finish(waiting: !pending.isEmpty || screenPrompt)
    }

    /// Sorted by `at`, a uuid sent twice kept once as its last copy, since a tool item is re-sent when its result lands.
    static func ordered(_ items: [ControlTranscriptItem]) -> [ControlTranscriptItem] {
        var latest: [String: Int] = [:]
        for (index, item) in items.enumerated() { latest[item.uuid] = index }
        return items.enumerated()
            .filter { latest[$0.element.uuid] == $0.offset }
            .sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }
            .map(\.element)
    }

    static let seamMs = 600_000
    static let maxPaths = 6
    static let outcomeBytes = 65_536
    static let editTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]
    static let badgeTools: Set<String> = ["Skill", "EnterWorktree", "ExitWorktree"]

    static func denial(_ item: ControlTranscriptItem) -> CanvasDenial? {
        // a hook denial may carry no toolDenialKind; a call a hook allowed that then failed is an error, not a denial
        if item.decisionSource == "hook", item.decision == "deny" { return .hook }
        guard let denial = item.denial else { return nil }
        switch denial {
        case "automode-blocked", "automode-unavailable": return .auto
        case "user-rejected", "interrupted": return .user
        default: return .rule
        }
    }

    static func chip(_ item: ControlTranscriptItem) -> CanvasChip {
        let name = item.name ?? ""
        let denial = denial(item)
        let background = item.background == true
        let failed = item.isError == true && denial == nil
        var chip = CanvasChip(id: item.uuid, cls: .other, name: name, durationMs: item.durationMs, failed: failed, denial: denial,
                              background: background, running: item.running == true || (background && !failed && denial == nil))
        switch name {
        case "Bash": (chip.cls, chip.outcome) = bash(item)
        case "Read": chip.cls = .read
        case "Grep", "Glob": chip.cls = .search
        case "WebFetch", "WebSearch": chip.cls = .web
        case "Agent", "Task": chip.cls = .agent
        case "Workflow": chip.cls = .workflow
        case "Skill": chip.cls = .skill
        case _ where editTools.contains(name): chip.cls = .edit
        case _ where name.hasPrefix("mcp__"):
            chip.cls = .mcp
            let rest = name.dropFirst("mcp__".count)
            chip.server = String(rest.range(of: "__").map { rest[..<$0.lowerBound] } ?? rest)
        default: break
        }
        return chip
    }

    /// `TestOutcome.parse` is costly on megabytes of output, so it reads only a bounded tail and only for classes a summary can upgrade.
    static func bash(_ item: ControlTranscriptItem) -> (CanvasChipClass, TestOutcome?) {
        let cls = CanvasChipClass(rawValue: BashAction.classify(item.command ?? "").rawValue) ?? .other
        // a background launch acknowledgement and a denied call carry no run to judge
        if item.running == true || item.background == true || denial(item) != nil { return (cls, nil) }
        let output = item.output.map(tail)
        if cls == .test { return (cls, TestOutcome.parse(output: output, exitCode: item.exitCode ?? (item.isError == true ? 1 : 0))) }
        guard [.run, .build, .other].contains(cls), let found = TestOutcome.parse(output: output, exitCode: nil) else { return (cls, nil) }
        return (.test, found)
    }

    /// The last `outcomeBytes` UTF-8 bytes of `text`, starting after a line break.
    static func tail(_ text: String) -> String {
        let utf8 = text.utf8
        guard utf8.count > outcomeBytes else { return text }
        let start = utf8.index(utf8.endIndex, offsetBy: -outcomeBytes)
        guard let newline = utf8[start...].firstIndex(of: UInt8(ascii: "\n")) else { return "" }
        return String(decoding: utf8[utf8.index(after: newline)...], as: UTF8.self)
    }

    static func blockKind(tool name: String, pending: Bool) -> CanvasBlockKind? {
        switch name {
        case "AskUserQuestion": return .question
        case _ where pending: return .permission
        case "Agent", "Task": return .agent
        case "Workflow": return .workflow
        case _ where badgeTools.contains(name): return .badge
        case _ where editTools.contains(name): return .edit
        default: return nil
        }
    }

    static func lines(_ item: ControlTranscriptItem) -> (added: Int, removed: Int) {
        var added = 0, removed = 0
        for line in (item.patch ?? []).lazy.flatMap(\.lines) {
            if line.hasPrefix("+") { added += 1 } else if line.hasPrefix("-") { removed += 1 }
        }
        return (added, removed)
    }

    /// Whether `text` holds `needle` not followed by another digit, so `pull/50` never matches `pull/500`.
    static func mentions(_ text: String, _ needle: String) -> Bool {
        var from = text.startIndex
        while let found = text.range(of: needle, range: from..<text.endIndex) {
            if found.upperBound == text.endIndex || !text[found.upperBound].isNumber { return true }
            from = found.upperBound
        }
        return false
    }
}

/// The fold's running state; lead items arrive first, then each loaded agent lane.
struct CanvasBuild {
    struct Server {
        var calls = 0
        var errors = 0
        var durations: [Int] = []
        var inFlight = 0
    }

    struct Background {
        var block: Int
        var chip: Int
        var turn: Int
        var run: Int?
    }

    let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    let pendingIDs: Set<String>
    let meta: ControlTranscriptMeta?
    var model = CanvasModel()

    var lane = CanvasLane.lead
    var lanePrefix = ""
    var turnID = 0
    var pile: Int?
    /// The prompt block a following image, or the text of an image-only prompt, joins.
    var openPrompt: Int?
    var thinking: Int?
    var seen = Set<String>()

    var turnFirstBlock = 0
    var turnLastKind: [String] = []
    var turnLastTime: [Date?] = []
    var lastEnd: Date?
    var prNeedles: [String] = []
    var prNumber: Int?

    var backgrounds: [Background] = []
    var backgroundByID: [String: Int] = [:]
    var railByID: [String: Int] = [:]
    var railByTool: [String: [Int]] = [:]
    var railByName: [String: Int] = [:]
    var railTurn: [String: Int] = [:]
    var railBackground = Set<String>()
    var stepRails = Set<String>()
    var finishedSteps = Set<String>()
    var railTool: [String: String] = [:]
    var metaAgents: [String: ControlTranscriptAgent] = [:]
    var timed = false
    var servers: [String: Server] = [:]
    var serverOrder: [String] = []

    init(pending: [ControlTranscriptPending], meta: ControlTranscriptMeta?) {
        pendingIDs = Set(pending.map(\.id))
        self.meta = meta
        model.costUSD = meta?.cost?.totalCostUSD
        for agent in meta?.agents ?? [] { metaAgents[agent.id] = agent }
        if let number = meta?.pr?.prNumber {
            prNumber = number
            prNeedles = ["/pull/\(number)", "PR #\(number)"]
        }
    }

    func date(_ text: String?) -> Date? { text.flatMap { try? format.parse($0) } }

    // MARK: - Lead

    mutating func lead(_ item: ControlTranscriptItem) {
        let time = date(item.time)
        if let time, let lastEnd, !model.blocks.isEmpty {
            let gap = Int((time.timeIntervalSince(lastEnd) * 1000).rounded())
            if gap > CanvasBuilder.seamMs {
                model.seams.append(CanvasSeam(afterBlock: model.blocks.count - 1, gapMs: gap))
                pile = nil
            }
        }
        if let end = date(item.doneTime) ?? time { lastEnd = max(lastEnd ?? end, end) }
        // thinking durations predate the canvas fields, so they do not mark a host that writes them
        if item.kind == "turn" || item.doneTime != nil || (item.kind == "tool" && item.durationMs != nil) { timed = true }
        if item.kind == "user" || item.kind == "image", !joinsPrompt(item) { startTurn(item, time) }
        if item.kind == "turn" {
            if turnID > 0, let ms = item.durationMs { model.turns[turnID - 1].durationMs = ms }
            return
        }
        if turnID > 0 {
            if item.kind != "thinking" { turnLastKind[turnID - 1] = item.kind }
            if let end = date(item.doneTime) ?? time { turnLastTime[turnID - 1] = end }
            notePR(item)
        }
        place(item, time: time)
    }

    mutating func startTurn(_ item: ControlTranscriptItem, _ time: Date?) {
        closeTurn()
        turnFirstBlock = model.blocks.count
        model.turns.append(CanvasTurn(id: model.turns.count + 1, start: time, prompt: item.text ?? "", blocks: turnFirstBlock..<turnFirstBlock))
        turnLastKind.append(item.kind)
        turnLastTime.append(time)
        turnID = model.turns.count
    }

    mutating func closeTurn() {
        guard turnID > 0, lane == .lead else { return }
        model.turns[turnID - 1].blocks = turnFirstBlock..<model.blocks.count
    }

    mutating func notePR(_ item: ControlTranscriptItem) {
        guard let number = prNumber,
              [item.text, item.output].contains(where: { text in text.map { t in prNeedles.contains { CanvasBuilder.mentions(t, $0) } } ?? false })
        else { return }
        model.turns[turnID - 1].pr = "PR #\(number)"
        prNumber = nil
    }

    // MARK: - Blocks

    func joinsPrompt(_ item: ControlTranscriptItem) -> Bool {
        guard let open = openPrompt else { return false }
        return item.kind == "image" || model.blocks[open].text == nil
    }

    mutating func place(_ item: ControlTranscriptItem, time: Date?) {
        let joins = joinsPrompt(item)
        let open = openPrompt
        openPrompt = nil
        switch item.kind {
        case "thinking": thinking = (thinking ?? 0) + (item.durationMs ?? 0)
        case "tool": tool(item, time: time)
        case "user", "image":
            if joins, let open { join(open, item) } else { prompt(item, time: time) }
        case "text": textBlock(.reply, item, time: time)
        case "notice", "compactSummary": textBlock(.recap, item, time: time)
        case "error":
            textBlock(.error, item, time: time)
            count { $0.errors += 1 }
            mark(.error, time)
        case "compact": newBlock(.compactBand, item, time: time)
        case "command": newBlock(.command, item, time: time, text: "/" + ([item.name, item.args].compactMap { $0 }.joined(separator: " ")))
        case "message": message(item, time: time)
        default: pile = nil
        }
    }

    /// An image opens an image-only prompt block; a prompt's text and images arrive as neighbouring items of one record.
    mutating func prompt(_ item: ControlTranscriptItem, time: Date?) {
        if item.kind == "image" {
            let index = newBlock(.prompt, item, time: time)
            model.blocks[index].images = [item.bytes ?? 0]
            openPrompt = index
            return
        }
        let count = model.blocks.count
        textBlock(.prompt, item, time: time)
        if model.blocks.count > count { openPrompt = count }
    }

    mutating func join(_ index: Int, _ item: ControlTranscriptItem) {
        openPrompt = index
        model.blocks[index].itemIDs.append(item.uuid)
        if item.kind == "image" {
            model.blocks[index].images.append(item.bytes ?? 0)
            return
        }
        guard let text = item.text, !text.allSatisfy(\.isWhitespace) else { return }
        model.blocks[index].text = text
        addPaths(index, [text])
        if lane == .lead, turnID > 0 { model.turns[turnID - 1].prompt = text }
    }

    mutating func textBlock(_ kind: CanvasBlockKind, _ item: ControlTranscriptItem, time: Date?) {
        guard let text = item.text, !text.allSatisfy(\.isWhitespace) else {
            pile = nil
            return
        }
        let index = newBlock(kind, item, time: time, text: text)
        addPaths(index, [text])
    }

    @discardableResult
    mutating func newBlock(_ kind: CanvasBlockKind, _ item: ControlTranscriptItem, time: Date?, text: String? = nil) -> Int {
        var block = CanvasBlock(id: lanePrefix + item.uuid, kind: kind, turn: turnID, lane: lane, at: item.at, time: time, text: text)
        block.itemIDs = [item.uuid]
        block.thinkingMs = thinking
        thinking = nil
        pile = nil
        seen = []
        model.blocks.append(block)
        return model.blocks.count - 1
    }

    mutating func addPaths(_ index: Int, _ texts: [String?]) {
        for path in texts.lazy.compactMap({ $0 }).flatMap(PathFinder.paths(in:)) where seen.insert(path).inserted {
            if model.blocks[index].paths.count < CanvasBuilder.maxPaths {
                model.blocks[index].paths.append(path)
            } else {
                model.blocks[index].morePaths += 1
            }
        }
    }

    mutating func tool(_ item: ControlTranscriptItem, time: Date?) {
        let name = item.name ?? ""
        let chip = CanvasBuilder.chip(item)
        let index: Int
        if let kind = CanvasBuilder.blockKind(tool: name, pending: item.id.map(pendingIDs.contains) ?? false) {
            index = newBlock(kind, item, time: time, text: item.arg)
            if kind == .agent {
                model.blocks[index].sender = item.agentName ?? item.agentType
                model.blocks[index].color = item.agentColor ?? item.id.flatMap { metaAgents[$0]?.color }
            }
        } else if let open = pile {
            index = open
            if let ms = thinking { model.blocks[index].thinkingMs = (model.blocks[index].thinkingMs ?? 0) + ms }
            thinking = nil
            model.blocks[index].itemIDs.append(item.uuid)
        } else {
            index = newBlock(.pile, item, time: time)
            pile = index
        }
        model.blocks[index].chips.append(chip)
        addPaths(index, [item.arg, item.args, item.file, item.command])
        noteChip(chip, item, block: index, time: time)
        if ClaudeTranscriptItems.stopTools.contains(name) { stop(item) }
        guard lane == .lead else { return }
        if name == "Agent" || name == "Task" { agentRail(item, time: time) }
        if name == "Workflow" { workflowRails(item, time: time) }
    }

    mutating func noteChip(_ chip: CanvasChip, _ item: ControlTranscriptItem, block: Int, time: Date?) {
        if let server = chip.server {
            if servers[server] == nil { serverOrder.append(server) }
            servers[server, default: Server()].calls += 1
            if chip.failed { servers[server]?.errors += 1 }
            if chip.running { servers[server]?.inFlight += 1 } else if let ms = chip.durationMs { servers[server]?.durations.append(ms) }
        }
        if let outcome = chip.outcome { mark(outcome.ok ? .testOk : .testFail, time) } else if chip.failed { mark(.error, time) }
        if chip.denial != nil { mark(.denial, time) }
        let (added, removed) = CanvasBuilder.lines(item)
        let isPile = model.blocks[block].kind == .pile
        count { turn in
            turn.added += added
            turn.removed += removed
            if chip.failed { turn.errors += 1 }
            if let denial = chip.denial { turn.denials[denial, default: 0] += 1 }
            guard isPile else { return }
            if let last = turn.sequence.last, last.cls == chip.cls {
                turn.sequence[turn.sequence.count - 1].count += 1
                turn.sequence[turn.sequence.count - 1].failed = last.failed || chip.failed
            } else {
                turn.sequence.append(CanvasRun(cls: chip.cls, count: 1, failed: chip.failed))
            }
        }
        if chip.background, chip.running {
            let counted = lane == .lead && turnID > 0
            let run = counted && isPile ? model.turns[turnID - 1].sequence.count - 1 : nil
            backgrounds.append(Background(block: block, chip: model.blocks[block].chips.count - 1, turn: counted ? turnID : 0, run: run))
            for key in [item.id, item.taskId].compactMap({ $0 }) { backgroundByID[key] = backgrounds.count - 1 }
        }
    }

    /// Updates the current lead turn; agent lanes and turn 0 have no strip.
    mutating func count(_ update: (inout CanvasTurn) -> Void) {
        guard lane == .lead, turnID > 0 else { return }
        update(&model.turns[turnID - 1])
    }

    mutating func message(_ item: ControlTranscriptItem, time: Date?) {
        if item.channel == "task" {
            let index = newBlock(.taskEnd, item, time: time, text: item.summary ?? item.text)
            addPaths(index, [item.text])
            guard let id = item.id ?? item.taskId else { return }
            endBackground(id, failed: item.status == "failed")
            if lane == .lead { endRail(tool: id, status: item.status, time: time) }
            return
        }
        guard let text = item.text, !text.allSatisfy(\.isWhitespace) else {
            pile = nil
            return
        }
        let index = newBlock(.message, item, time: time, text: text)
        model.blocks[index].sender = item.from
        model.blocks[index].color = item.agentColor
        addPaths(index, [item.text])
        if lane == .lead, let from = item.from, let rail = railByName[from], let time {
            model.rails[rail].marks.append(CanvasRailMark(kind: .message, time: time))
        }
    }

    mutating func endBackground(_ id: String, failed: Bool) {
        guard let found = backgroundByID[id] else { return }
        let background = backgrounds[found]
        model.blocks[background.block].chips[background.chip].running = false
        guard failed, !model.blocks[background.block].chips[background.chip].failed else { return }
        model.blocks[background.block].chips[background.chip].failed = true
        guard background.turn > 0 else { return }
        model.turns[background.turn - 1].errors += 1
        if let run = background.run { model.turns[background.turn - 1].sequence[run].failed = true }
    }

    /// A TaskStop's `taskId` is the task it stops.
    mutating func stop(_ item: ControlTranscriptItem) {
        guard let taskId = item.taskId, let found = backgroundByID[taskId] else { return }
        model.blocks[backgrounds[found].block].chips[backgrounds[found].chip].running = false
    }
}
