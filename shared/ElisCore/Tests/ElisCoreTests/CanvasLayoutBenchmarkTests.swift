import Foundation
import Testing
@testable import ElisCore

struct CanvasLayoutBenchmarkTests {
    @Test func fiveThousandItemsBuildAndLayOutUnderTheCeiling() {
        let fixture = CanvasFixtures.synthetic(items: 5000)
        let clock = ContinuousClock()
        var model = CanvasModel()
        let build = clock.measure { model = CanvasBuilder.build(items: fixture.items, pending: [], meta: nil, agentItems: fixture.agentItems) }
        var layout: CanvasLayout?
        let lay = clock.measure { layout = CanvasLayout(model: model, level: .detail, width: 1200, expanded: [], lanes: ["agent-0", "agent-40"]) }
        print("canvas benchmark: \(model.blocks.count) blocks, \(model.rails.count) rails; build \(build), layout \(lay)")
        #expect(model.turns.count == 40)
        #expect(model.rails.count == 85)
        #expect(layout?.contentSize.height ?? 0 > 0)
        #expect(build + lay <= .seconds(1))
    }

    @Test func aThousandScrollStepsStayUnderTheCeiling() {
        let fixture = CanvasFixtures.synthetic(items: 5000)
        let model = CanvasBuilder.build(items: fixture.items, pending: [], meta: nil, agentItems: fixture.agentItems)
        let lanes = ["agent-0", "agent-40"]
        var layout = CanvasLayout(model: model, level: .detail, width: 1200, expanded: [], lanes: lanes)
        let shown = Set([CanvasLane.lead] + lanes.map(CanvasLane.agent))
        let ids = model.blocks.filter { shown.contains($0.lane) }.map(\.id)
        let height = layout.contentSize.height
        var seen = 0
        let elapsed = ContinuousClock().measure {
            for step in 0..<1000 {
                layout.setMeasuredHeight(Double(40 + step % 50), of: ids[(step * 7) % ids.count])
                let y = Double(step * 50).truncatingRemainder(dividingBy: max(1, height - 800))
                seen += layout.elements(in: CanvasRect(x: 0, y: y, width: 1200, height: 800), margin: 400).count
            }
        }
        print("canvas benchmark: 1000 measure + cull steps \(elapsed), \(seen) elements")
        #expect(seen > 0)
        #expect(elapsed <= .milliseconds(500))
    }
}
