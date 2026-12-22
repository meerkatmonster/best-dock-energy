import Foundation

// MARK: - "An agent has waited 5 minutes"

/// Decides when agents have waited for the user long enough to notify about, and says it. Pure: the caller passes every
/// reading in and posts what comes back.
///
/// - One alert per agent and wait. A wait is an agent waiting since a given moment; a new question is a new wait.
/// - Agents that become due together share one alert.
/// - A terminal agent keeps its wait when its pane is parked or opened again, though its ID changes with that.
/// - When Orca does not say since when an agent waits, the wait counts from the first reading that showed it.
@MainActor
public struct OrcaWaitAlerts {
    /// How long an agent waits before it is worth an interruption.
    public static let threshold: TimeInterval = 5 * 60

    /// One agent's wait.
    public struct Wait: Equatable, Sendable {
        /// The agent's ID in the latest reading.
        public fileprivate(set) var agentID: String
        /// The ID a terminal agent has while its pane is parked. Nil for an agent with a session ID.
        fileprivate(set) var paneID: String?
        /// When it began, as Orca says; nil when Orca does not.
        public fileprivate(set) var since: Date?
        /// The first reading that showed it.
        public let firstSeen: Date
        /// The starts Orca gave for it, one for each pane that lists the agent. When the pane with the earliest is
        /// closed,
        /// a later one stands for the same wait.
        fileprivate var starts: Set<Date> = []
        fileprivate(set) var alertedAt: Date?

        var isAlerted: Bool {
            self.alertedAt != nil
        }

        /// When it began, as far as is known.
        var start: Date {
            min(self.since ?? self.firstSeen, self.firstSeen)
        }

        /// The IDs the agent may be listed under.
        fileprivate var keys: [String] {
            [self.agentID, self.paneID].compactMap(\.self)
        }

        /// Whether `other` is this wait, in an earlier or later reading.
        fileprivate func isSame(as other: Wait) -> Bool {
            self.firstSeen == other.firstSeen && self.keys.contains { other.keys.contains($0) }
        }

        /// Whether `agent`, which goes by one of this wait's IDs, is still in it.
        fileprivate func continues(in agent: OrcaAgent) -> Bool {
            guard agent.state.needsUser else { return false }
            guard let now = agent.since else { return true }
            // A start Orca only gave later belongs to this wait if it is not newer than the wait itself.
            guard let since else { return now <= self.firstSeen }
            // An earlier start comes from another pane too: a new question always starts later.
            return now <= since || self.starts.contains(now)
        }

        /// Takes in what a reading says about the agent.
        fileprivate mutating func update(from agent: OrcaAgent) {
            self.agentID = agent.id
            self.paneID = agent.paneID ?? self.paneID
            self.since = [self.since, agent.since].compactMap(\.self).min()
            // One that began after the alert is a new question, hidden for now behind the older one.
            self.starts.formUnion((agent.waitStarts ?? []).filter { $0 <= self.alertedAt ?? .distantFuture })
        }
    }

    public struct Alert: Equatable, Sendable {
        public let title: String
        public let body: String
        public let waits: [Wait]
    }

    private var waits: [Wait] = []

    public init() {}

    /// Takes a reading in and returns the alert now due, if any, marking its waits as alerted.
    ///
    /// Only a fresh, readable list counts: a held-over one says what was true earlier. When Orca left agents out
    /// (`isComplete` false), an agent missing from the list may still be waiting, so its wait is kept.
    public mutating func alert(for snapshot: OrcaAgentsSnapshot, isComplete: Bool, isHeldOver: Bool) -> Alert? {
        guard snapshot.status == .ready, !isHeldOver else { return nil }
        let now = snapshot.takenAt
        let known = Dictionary(
            self.waits.enumerated().flatMap { index, wait in wait.keys.map { ($0, index) } },
            uniquingKeysWith: { first, _ in first })
        // The earlier waits of agents on this list, whether or not they still wait.
        var listed: Set<Int> = []
        var current: [Wait] = []
        var due: [(wait: Wait, agent: OrcaAgent)] = []
        for agent in snapshot.agents {
            let index = known[agent.id] ?? agent.paneID.flatMap { known[$0] }
            if let index { listed.insert(index) }
            guard agent.state.needsUser else { continue }
            var wait = index.map { self.waits[$0] }.flatMap { $0.continues(in: agent) ? $0 : nil }
                ?? Wait(agentID: agent.id, since: agent.since, firstSeen: now)
            wait.update(from: agent)
            if !wait.isAlerted, now.timeIntervalSince(wait.start) >= Self.threshold {
                wait.alertedAt = now
                due.append((wait, agent))
            }
            current.append(wait)
        }
        if !isComplete {
            current += self.waits.enumerated().filter { !listed.contains($0.offset) }.map(\.element)
        }
        self.waits = current
        return Self.alert(for: due, now: now)
    }

    /// Whether every agent `alert` speaks of is still in the same wait.
    public func isCurrent(_ alert: Alert) -> Bool {
        alert.waits.allSatisfy { wait in self.waits.contains { $0.isSame(as: wait) } }
    }

    /// `alert` was not shown: the agents in it that still wait may alert again.
    public mutating func withdraw(_ alert: Alert) {
        for index in self.waits.indices where alert.waits.contains(where: { $0.isSame(as: self.waits[index]) }) {
            self.waits[index].alertedAt = nil
        }
    }

    // MARK: Words

    /// Names the kind of agent and what it wants, never the workspace: Orca can name a workspace after a prompt, and a
    /// notification shows on the lock screen.
    private static func alert(for due: [(wait: Wait, agent: OrcaAgent)], now: Date) -> Alert? {
        guard let longest = due.min(by: { $0.wait.start < $1.wait.start }) else { return nil }
        let waited = DockAgentsFormatting.wordDuration(now.timeIntervalSince(longest.wait.start))
        let waits = due.map(\.wait)
        guard due.count > 1 else {
            let state = DockAgentsText.format(
                "dock_agents_kind_state",
                OrcaAgentsMenu.kindName(longest.agent),
                OrcaAgentsMenu.stateWords(longest.agent.state))
            return Alert(
                title: DockAgentsText.string("dock_agents_wait_title"),
                body: DockAgentsText.format("dock_agents_wait_body", state, waited),
                waits: waits)
        }
        return Alert(
            title: DockAgentsText.plural("dock_agents_wait_count_title", count: due.count),
            body: DockAgentsText.format("dock_agents_wait_longest", waited),
            waits: waits)
    }
}
