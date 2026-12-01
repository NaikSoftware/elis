import Foundation

extension CanvasBuild {
    // MARK: - Rails

    /// A background agent's `doneTime` is its launch acknowledgement, so its rail ends at the task notification instead.
    mutating func agentRail(_ item: ControlTranscriptItem, time: Date?) {
        guard let id = item.agentId ?? item.id.flatMap({ metaAgents[$0]?.agentId }), railByID[id] == nil else { return }
        let background = item.background == true
        let state = item.running == true || background ? "running" : item.isError == true ? "failed" : "done"
        let rail = CanvasRail(id: id, name: item.agentName ?? item.arg ?? item.agentType ?? "agent", color: item.agentColor,
                              start: time, end: background ? nil : date(item.doneTime), state: state)
        addRail(rail, tool: item.id, background: background)
    }

    /// Workflow steps carry no end time, so a finished step's rail ends with its workflow call.
    mutating func workflowRails(_ item: ControlTranscriptItem, time: Date?) {
        guard let runId = item.runId,
              let workflow = meta?.workflows?.first(where: { $0.runId == runId || $0.id == item.id })
        else { return }
        for step in workflow.steps ?? [] where railByID[step.id] == nil {
            let state = Self.railState(step.state)
            let rail = CanvasRail(id: step.id, name: step.label, start: date(step.startedAt) ?? time,
                                  end: state == "running" || item.background == true ? nil : date(item.doneTime), state: state)
            addRail(rail, tool: item.id, background: true)
            stepRails.insert(step.id)
            if workflow.state != "running" { finishedSteps.insert(step.id) }
        }
    }

    mutating func addRail(_ rail: CanvasRail, tool: String?, background: Bool) {
        model.rails.append(rail)
        let index = model.rails.count - 1
        railByID[rail.id] = index
        railByName[rail.name] = index
        if let tool {
            railByTool[tool, default: []].append(index)
            railTool[rail.id] = tool
        }
        railTurn[rail.id] = turnID
        if background { railBackground.insert(rail.id) }
    }

    mutating func endRail(tool: String, status: String?, time: Date?) {
        for index in railByTool[tool] ?? [] {
            if model.rails[index].end == nil || railBackground.contains(model.rails[index].id) { model.rails[index].end = time }
            if model.rails[index].state == "running" { model.rails[index].state = status == "failed" ? "failed" : "done" }
        }
    }

    /// A mark on the rail of the agent lane being built; lead items mark rails only through messages.
    mutating func mark(_ kind: CanvasRailMark.Kind, _ time: Date?) {
        guard case .agent(let id) = lane, let rail = railByID[id], let time else { return }
        model.rails[rail].marks.append(CanvasRailMark(kind: kind, time: time))
    }

    static func railState(_ state: String) -> String {
        switch state {
        case "running": return "running"
        case "failed": return "failed"
        default: return "done"
        }
    }

    // MARK: - Agent lanes

    /// Agent files have their own `at` offsets, so each lane is built after the lead and its blocks follow the lead's.
    mutating func agentLanes(_ agentItems: [String: [ControlTranscriptItem]]) {
        for rail in model.rails {
            guard let items = agentItems[rail.id] else { continue }
            lane = .agent(rail.id)
            lanePrefix = rail.id + "/"
            turnID = railTurn[rail.id] ?? 0
            pile = nil
            thinking = nil
            for item in CanvasBuilder.ordered(items) { place(item, time: date(item.time)) }
        }
    }

    // MARK: - Finish

    mutating func finish(waiting: Bool) -> CanvasModel {
        refineRails()
        placeColumns()
        model.servers = serverOrder.compactMap { id in
            servers[id].map { server in
                let sorted = server.durations.sorted()
                return CanvasServer(id: id, calls: server.calls, errors: server.errors,
                                    medianMs: sorted.isEmpty ? nil : sorted[(sorted.count - 1) / 2], inFlight: server.inFlight)
            }
        }
        let waitingRails = Set(pendingIDs.flatMap { railByTool[$0] ?? [] })
        let runningAgents = model.rails.indices.filter { model.rails[$0].state == "running" && !waitingRails.contains($0) }.count
        for index in model.turns.indices { settle(turn: index, waiting: waiting, runningAgents: runningAgents) }
        model.now.waiting = waiting
        model.now.agents = runningAgents
        if let last = model.turns.last {
            model.now.turn = last.id
            model.now.turnStart = last.start
            model.now.running = runningCall(in: last)
        }
        let lastBlocks = model.turns.last?.blocks ?? 0..<0
        model.now.background = backgrounds
            .filter { model.blocks[$0.block].chips[$0.chip].running || (lastBlocks.contains($0.block) && model.blocks[$0.block].chips[$0.chip].failed) }
            .map { model.blocks[$0.block].chips[$0.chip] }
            .filter { $0.cls != .agent }
        return model
    }

    func runningCall(in turn: CanvasTurn) -> CanvasChip? {
        for block in model.blocks[turn.blocks].reversed() {
            if let chip = block.chips.last(where: { $0.running && !$0.background }) { return chip }
        }
        return nil
    }

    mutating func settle(turn index: Int, waiting: Bool, runningAgents: Int) {
        let isLast = index == model.turns.count - 1
        var turn = model.turns[index]
        if isLast, waiting {
            turn.end = .waiting
        } else if isLast, runningAgents > 0 || runningCall(in: turn) != nil {
            turn.end = .running
        } else {
            turn.end = turnLastKind[index] == "error" ? .failed : .done
        }
        if turn.durationMs == nil, timed, !isLast || turn.end == .done || turn.end == .failed,
           let start = turn.start, let end = turnLastTime[index] {
            turn.durationMs = Int((end.timeIntervalSince(start) * 1000).rounded())
        }
        model.turns[index] = turn
    }

    /// `meta.agents` lists every running agent and the latest finished ones, so it refines rails and never adds one,
    /// and a rail still running that it does not list has ended unseen.
    mutating func refineRails() {
        guard let meta else { return }
        var listed = Set<Int>()
        for agent in meta.agents ?? [] {
            guard let index = agent.agentId.flatMap({ railByID[$0] }) ?? railByTool[agent.id]?.first else { continue }
            listed.insert(index)
            if let name = agent.name { model.rails[index].name = name }
            if let color = agent.color { model.rails[index].color = color }
            model.rails[index].state = Self.railState(agent.state)
            if agent.state == "running" { model.rails[index].end = nil } else { stopCall(of: index) }
        }
        for index in model.rails.indices {
            let id = model.rails[index].id
            // a lost notification must not hold a column forever
            if finishedSteps.contains(id) { model.rails[index].end = model.rails[index].end ?? lastEnd }
            guard model.rails[index].state == "running", !listed.contains(index), !stepRails.contains(id) else { continue }
            model.rails[index].state = "done"
            model.rails[index].end = model.rails[index].end ?? lastEnd
            stopCall(of: index)
        }
    }

    /// The Agent chip of a rail that ended without a notification stops running too.
    mutating func stopCall(of rail: Int) {
        guard let tool = railTool[model.rails[rail].id], let found = backgroundByID[tool] else { return }
        model.blocks[backgrounds[found].block].chips[backgrounds[found].chip].running = false
    }

    /// Each rail takes the lowest column whose previous rail ended by its start; a rail without an end holds its column.
    mutating func placeColumns() {
        var ends: [Date?] = []
        let order = model.rails.indices.sorted {
            (model.rails[$0].start ?? .distantPast, $0) < (model.rails[$1].start ?? .distantPast, $1)
        }
        for index in order {
            let start = model.rails[index].start ?? .distantPast
            let column = ends.firstIndex { $0.map { $0 <= start } ?? false } ?? ends.count
            if column == ends.count { ends.append(nil) }
            ends[column] = model.rails[index].end
            model.rails[index].column = column
        }
    }
}
