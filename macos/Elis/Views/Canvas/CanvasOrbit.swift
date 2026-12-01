import ElisCore
import SwiftUI

/// CanvasOrbit is the MCP column: one planet per server sized by its share of the busiest server's calls, a satellite
/// while a call is in flight, and each settled call flying to its planet and back. At overview, or with Reduce Motion,
/// it shows counts only.
struct CanvasOrbit: View {
    let model: PaneCanvasModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.canvasScale) private var scale

    static let spacing = 12.0

    struct Slot {
        var server: CanvasServer
        var diameter: Double
        var center: CGPoint
    }

    /// The column's width, which its text scales with.
    private var width: Double { CanvasMetrics().orbitWidth * scale }
    private var label: Double { 16 * scale }

    private func slots(_ servers: [CanvasServer]) -> [Slot] {
        let busiest = Double(max(1, servers.map(\.calls).max() ?? 1))
        var top = Self.spacing
        return servers.map { server in
            let diameter = 18 + 26 * Double(server.calls) / busiest
            defer { top += diameter + label + Self.spacing }
            return Slot(server: server, diameter: diameter, center: CGPoint(x: width / 2, y: top + diameter / 2))
        }
    }

    var body: some View {
        let servers = model.model.servers
        if servers.isEmpty {
            Text(verbatim: "no MCP")
                .canvasFont(11)
                .opacity(0.5)
                .frame(width: width)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, Self.spacing)
                .accessibilityIdentifier("canvas-orbit")
        } else {
            orbit(slots(servers))
        }
    }

    private func orbit(_ slots: [Slot]) -> some View {
        let moves = model.onScreen && !reduceMotion && model.level != .overview
        let flights = moves ? model.flights : []
        let animating = moves && (!flights.isEmpty || slots.contains { $0.server.inFlight > 0 })
        let (planet, failure, label, scale) = (CanvasPalette.chip(.mcp), CanvasPalette.failure, label, scale)
        return ZStack(alignment: .topLeading) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animating)) { context in
                Canvas { gc, _ in
                    let now = context.date.timeIntervalSinceReferenceDate
                    for slot in slots {
                        let radius = slot.diameter / 2
                        let disc = CGRect(x: slot.center.x - radius, y: slot.center.y - radius, width: slot.diameter, height: slot.diameter)
                        gc.fill(Circle().path(in: disc), with: .color(planet.opacity(slot.server.errors > 0 ? 0.5 : 0.7)))
                        gc.draw(Text(verbatim: slot.server.id).font(.system(size: 10 * scale)),
                                at: CGPoint(x: slot.center.x, y: disc.maxY + label / 2))
                        if slot.server.inFlight > 0 {
                            let angle = moves ? now * 2 * .pi / 1.6 : -.pi / 4
                            let orbit = radius + 5
                            let at = CGPoint(x: slot.center.x + orbit * cos(angle), y: slot.center.y + orbit * sin(angle))
                            gc.fill(Circle().path(in: CGRect(x: at.x - 2.5, y: at.y - 2.5, width: 5, height: 5)), with: .color(planet))
                        }
                    }
                    for flight in flights {
                        guard let slot = slots.first(where: { $0.server.id == flight.server }) else { continue }
                        let progress = (context.date.timeIntervalSince(flight.start)) / (2 * flight.duration)
                        guard progress >= 0, progress < 1 else { continue }
                        // out to the planet in the first half, back in the second; a failed call flares at the planet
                        let reach = progress < 0.5 ? progress * 2 : 2 - progress * 2
                        let x = reach * (slot.center.x - slot.diameter / 2)
                        if flight.failed, progress >= 0.5 {
                            let flare = slot.diameter / 2 + 10 * (progress - 0.5) * 2
                            let rect = CGRect(x: slot.center.x - flare, y: slot.center.y - flare, width: 2 * flare, height: 2 * flare)
                            gc.stroke(Circle().path(in: rect), with: .color(failure.opacity(2 - progress * 2)), lineWidth: 2)
                        } else {
                            gc.fill(Circle().path(in: CGRect(x: x - 3, y: slot.center.y - 3, width: 6, height: 6)), with: .color(planet))
                        }
                    }
                }
            }
            ForEach(slots, id: \.server.id) { slot in
                Color.clear
                    .frame(width: width, height: slot.diameter + label)
                    .contentShape(Rectangle())
                    .help(Self.summary(slot.server))
                    .accessibilityElement()
                    .accessibilityLabel("\(slot.server.id): " + Self.summary(slot.server))
                    .offset(y: slot.center.y - slot.diameter / 2)
            }
        }
        .frame(width: width)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("canvas-orbit")
    }

    /// summary is the hover text: count, errors and median latency.
    static func summary(_ server: CanvasServer) -> String {
        var parts = [server.calls == 1 ? "1 call" : "\(server.calls) calls"]
        if server.errors > 0 { parts.append(server.errors == 1 ? "1 error" : "\(server.errors) errors") }
        if let median = server.medianMs { parts.append("median " + CanvasTurnStrip.duration(ms: median)) }
        return parts.joined(separator: " · ")
    }
}
