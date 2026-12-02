import Foundation
import Observation

/// The canvas's copy of one transcript (the lead's, or one agent's): pages applied under the `session.transcript` cursor contract.
public struct CanvasFeedState: Equatable, Sendable {
    public private(set) var items: [ControlTranscriptItem] = []
    public private(set) var pending: [ControlTranscriptPending] = []
    public private(set) var meta: ControlTranscriptMeta?
    /// The agent's slash commands from the last page that listed them.
    public private(set) var commands: [ControlTranscriptCommand]?
    public private(set) var held: String?
    public private(set) var next: Int?
    public private(set) var start: Int?
    public private(set) var notice: String?
    public private(set) var revision = 0
    /// False once the host refused `--detail` as too old; the cursors restarted with it.
    public private(set) var detailed = true
    let agent: String?
    private var offsets: [String: Int] = [:]
    private var tooOld: String?

    static let backfillCap = 20_000

    public init() { agent = nil }

    init(agent: String?) { self.agent = agent }

    var backfills: Bool { held != nil && (start ?? 0) > 0 && items.count < Self.backfillCap }

    public mutating func apply(_ response: ControlResponse, earlier: Bool = false) {
        guard response.ok, let page = response.result else {
            let error = response.error ?? "no answer"
            if error.contains("too old for session.transcript") {
                tooOld = error
                if detailed { (detailed, held, next, start) = (false, nil, nil, nil) }
            }
            // a fresh Claude has no file until its first message: an empty transcript, not a fault
            notice = error == ClaudeTranscriptError.notFound.description ? tooOld : error
            return
        }
        notice = tooOld
        var changed: Bool
        let replaces = page.reset == true || held == nil
        if replaces {
            let old = items
            items = []
            offsets = [:]
            merge(page.items ?? [])
            changed = old != items
            (held, next, start) = (page.transcript, page.next, page.start)
        } else {
            changed = merge(page.items ?? [])
            // an exhausted `before` answers no items with `start` unchanged, since a file can open with item-less records
            if earlier { start = (page.items ?? []).isEmpty ? 0 : page.start } else { next = page.next ?? next }
        }
        if replaces || !earlier {
            let pending = page.pending ?? []
            if pending != self.pending { self.pending = pending; changed = true }
            if page.meta != meta { meta = page.meta; changed = true }
            if let listed = page.commands { commands = listed }
        }
        if changed { revision += 1 }
    }

    public func request(session: String, paneID: String?, earlier: Bool) -> ControlRequest {
        var args = ControlArgs(paneID: paneID)
        if let held {
            args.transcript = held
            if earlier, let start { args.before = String(start) } else if let next { args.after = String(next) }
        }
        args.detailed = detailed ? true : nil
        args.agent = agent
        return ControlRequest(cmd: .sessionTranscript, target: session, args: args)
    }

    /// Upserts by uuid: a held item is replaced in place, new ones are merged in by `at` without a per-item shift.
    @discardableResult
    private mutating func merge(_ incoming: [ControlTranscriptItem]) -> Bool {
        var changed = false
        var fresh: [ControlTranscriptItem] = []
        var freshIndex: [String: Int] = [:]
        for item in incoming {
            if let slot = freshIndex[item.uuid] {
                fresh[slot] = item
                offsets[item.uuid] = item.at
                continue
            }
            if let at = offsets[item.uuid], let index = position(of: item.uuid, at: at) {
                if items[index] == item { continue }
                changed = true
                if at == item.at {
                    items[index] = item
                    continue
                }
                items.remove(at: index)
            }
            offsets[item.uuid] = item.at
            freshIndex[item.uuid] = fresh.count
            fresh.append(item)
        }
        guard !fresh.isEmpty else { return changed }
        fresh = fresh.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
        if let last = items.last, last.at > fresh[0].at {
            var merged: [ControlTranscriptItem] = []
            merged.reserveCapacity(items.count + fresh.count)
            var (old, new) = (0, 0)
            while old < items.count, new < fresh.count {
                if items[old].at <= fresh[new].at {
                    merged.append(items[old])
                    old += 1
                } else {
                    merged.append(fresh[new])
                    new += 1
                }
            }
            merged += items[old...]
            merged += fresh[new...]
            items = merged
        } else {
            items += fresh
        }
        return true
    }

    private func position(of uuid: String, at: Int) -> Int? {
        var (low, high) = (0, items.count)
        while low < high {
            let mid = (low + high) / 2
            if items[mid].at < at { low = mid + 1 } else { high = mid }
        }
        while low < items.count, items[low].at == at {
            if items[low].uuid == uuid { return low }
            low += 1
        }
        return nil
    }
}

/// Polls one pane's transcript while the canvas is on screen: a tail page, older pages back to the start or the cap, then `after: next`.
@MainActor @Observable public final class CanvasFeed {
    public typealias Perform = @MainActor (ControlRequest) async -> ControlResponse

    public private(set) var state = CanvasFeedState()
    public private(set) var agentItems: [String: [ControlTranscriptItem]] = [:]
    @ObservationIgnored private let session: String
    @ObservationIgnored private let paneID: String?
    @ObservationIgnored private let remote: Bool
    @ObservationIgnored private let perform: Perform
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored private(set) var loop: Task<Void, Never>?
    @ObservationIgnored private var agents: [String: CanvasFeedState] = [:]
    @ObservationIgnored private var loadingAgents: Set<String> = []
    @ObservationIgnored private var unchangedPolls = 0
    /// Bumped by `stop` and by a new lead transcript, so an agent load begun before either is dropped.
    @ObservationIgnored private var generation = 0
    /// Counts a reset page or a new held transcript (`PromptLedger.feed`'s `switched`).
    @ObservationIgnored public private(set) var switches = 0
    /// Agents whose own pages every lead poll reads again: the open lanes of running agents.
    @ObservationIgnored public var lanes: Set<String> = []

    public init(session: UUID, paneID: UUID?, remote: Bool, perform: @escaping Perform,
                sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.session = session.uuidString
        self.paneID = paneID?.uuidString
        self.remote = remote
        self.perform = perform
        self.sleep = sleep
    }

    public func start() {
        guard loop == nil else { return }
        let sleep = sleep
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let wait = await self?.step() else { return }
                await sleep(wait)
            }
        }
    }

    public func stop() {
        generation += 1
        loop?.cancel()
        loop = nil
    }

    /// Pages one agent's own file under its own cursors; a host too old for `--detail` cannot name an agent.
    public func loadAgent(_ agentId: String) async {
        guard state.detailed, loadingAgents.insert(agentId).inserted else { return }
        defer { loadingAgents.remove(agentId) }
        let generation = generation
        var agent = agents[agentId] ?? CanvasFeedState(agent: agentId)
        var earlier = false
        repeat {
            let response = await perform(agent.request(session: session, paneID: paneID, earlier: earlier))
            guard !Task.isCancelled, generation == self.generation else { return }
            agent.apply(response, earlier: earlier)
            guard response.ok else { break }
            earlier = agent.backfills
        } while earlier
        agents[agentId] = agent
        if agentItems[agentId] != agent.items { agentItems[agentId] = agent.items }
    }

    public static func interval(remote: Bool, unchangedPolls: Int) -> Duration {
        (remote ? .seconds(2) : .milliseconds(700)) * (1 << min(unchangedPolls / 10, 2))
    }

    private func step() async -> Duration? {
        let earlier = state.backfills
        let response = await perform(state.request(session: session, paneID: paneID, earlier: earlier))
        guard !Task.isCancelled else { return nil }
        var updated = state
        updated.apply(response, earlier: earlier)
        let changed = updated.revision != state.revision
        let advanced = (updated.next ?? 0) > (state.next ?? 0) && !(response.result?.items ?? []).isEmpty
        if updated.held != state.held || response.result?.reset == true {
            generation += 1
            switches += 1
            agents = [:]
            lanes = []
            if !agentItems.isEmpty { agentItems = [:] }
        }
        if updated != state { state = updated }
        if response.ok, !state.backfills {
            for agent in lanes.sorted() { await loadAgent(agent) }
            guard !Task.isCancelled else { return nil }
        }
        if response.ok, state.backfills { return .zero }
        if response.ok, !earlier, advanced, let next = response.result?.next, let size = response.result?.size, next < size { return .zero }
        unchangedPolls = changed ? 0 : unchangedPolls + 1
        return Self.interval(remote: remote, unchangedPolls: unchangedPolls)
    }
}
