import Foundation
@testable import ElisCore

enum CanvasFixtures {
    static let base = Date(timeIntervalSince1970: 1_800_000_000)
    private static let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func stamp(_ seconds: Double) -> String { format.format(base.addingTimeInterval(seconds)) }

    /// 40 turns of lead items (30% Bash, 10% MCP, 10% Edit) with 85 agent calls, 10 items in each agent's lane, and one long pause.
    static func synthetic(items count: Int) -> (items: [ControlTranscriptItem], agentItems: [String: [ControlTranscriptItem]]) {
        let agents = 85, perAgent = 10, turns = 40
        let leadCount = count - agents * perAgent
        let perTurn = leadCount / turns
        let agentEvery = leadCount / agents
        var items: [ControlTranscriptItem] = []
        var agentItems: [String: [ControlTranscriptItem]] = [:]
        var clock = 0.0
        for index in 0..<leadCount {
            clock += index == leadCount / 2 ? 3600 : 2
            var item = ControlTranscriptItem(kind: "tool", uuid: "u\(index)", at: index, time: stamp(clock))
            item.id = "toolu_\(index)"
            item.doneTime = stamp(clock + 1)
            item.durationMs = 100 + (index * 37) % 20_000
            if index % perTurn == 0, index / perTurn < turns {
                item = ControlTranscriptItem(kind: "user", uuid: "u\(index)", at: index, time: stamp(clock))
                item.text = "prompt \(index / perTurn): fix Sources/App/File\(index).swift and run the tests"
            } else if index % agentEvery == 0, agentItems.count < agents {
                let agent = "agent-\(agentItems.count)"
                item.name = "Agent"
                item.agentId = agent
                item.arg = "investigate part \(agentItems.count)"
                item.doneTime = stamp(clock + 120)
                agentItems[agent] = lane(agent, start: clock, count: perAgent)
            } else {
                configure(&item, index: index)
            }
            items.append(item)
        }
        return (items, agentItems)
    }

    private static func configure(_ item: inout ControlTranscriptItem, index: Int) {
        switch index % 10 {
        case 0, 1, 2:
            item.name = "Bash"
            item.command = index % 3 == 0 ? "swift test" : "git status"
            item.output = "Test run with 12 tests passed after 0.1 seconds."
            item.exitCode = 0
        case 3: item.name = "mcp__github__get_issue"
        case 4:
            item.name = "Edit"
            item.file = "/tmp/Sources/File\(index).swift"
        case 5, 6:
            item.kind = "text"
            item.text = String(repeating: "A reply line about the change. ", count: 1 + index % 8)
        case 7: item.kind = "thinking"
        default:
            item.name = index % 2 == 0 ? "Read" : "Grep"
            item.arg = "/tmp/Sources/File\(index).swift"
        }
    }

    private static func lane(_ agent: String, start: Double, count: Int) -> [ControlTranscriptItem] {
        (0..<count).map { step in
            var item = ControlTranscriptItem(kind: step % 3 == 0 ? "text" : "tool", uuid: "\(agent)-\(step)", at: step, time: stamp(start + Double(step) * 10))
            if step % 3 == 0 {
                item.text = "agent note \(step)"
            } else {
                item.id = "\(agent)-toolu_\(step)"
                item.name = "Bash"
                item.command = "swift build"
                item.durationMs = 2000
            }
            return item
        }
    }

    /// `blocks` lead replies split evenly into `turns` turns, each block `seconds` apart, with a seam after each index in `seamsAfter`.
    static func model(blocks count: Int, turns: Int, seamsAfter: [Int] = []) -> CanvasModel {
        var model = CanvasModel()
        let perTurn = max(1, count / max(1, turns))
        for index in 0..<count {
            var block = CanvasBlock(id: "b\(index)", kind: index % perTurn == 0 ? .prompt : .reply, turn: index / perTurn + 1, lane: .lead, at: index,
                                    time: base.addingTimeInterval(Double(index)), text: "block \(index)")
            if index % 4 == 1 { block.chips = [CanvasChip(id: "c\(index)", cls: .read, name: "Read", durationMs: 500)] }
            model.blocks.append(block)
        }
        model.turns = (0..<turns).map { turn in
            let lower = min(count, turn * perTurn)
            return CanvasTurn(id: turn + 1, start: base.addingTimeInterval(Double(lower)), prompt: "p", blocks: lower..<min(count, lower + perTurn))
        }
        model.seams = seamsAfter.map { CanvasSeam(afterBlock: $0, gapMs: 3_600_000) }
        return model
    }
}
