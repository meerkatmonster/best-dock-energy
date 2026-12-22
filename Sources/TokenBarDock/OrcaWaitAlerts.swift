import Foundation

// MARK: - "An agent has waited 5 minutes"

/// Decides when agents have waited for the user long enough to notify about, and says it. Pure: the caller passes every
/// reading in and posts what comes back.
///
/// - One alert per agent and wait. A wait is an agent waiting since a given moment; a new question is a new wait.
/// - Agents that become due together share one alert.
/// - When Orca does not say since when an agent waits, the wait counts from the first reading that showed it.
@MainActor
public struct OrcaWaitAlerts {
    /// How long an agent waits before it is worth an interruption.
    public static let threshold: TimeInterval = 5 * 60

    /// One agent's wait.
    public struct Wait: Equatable, Sendable {
        public let agentID: String
        /// When it began, as Orca says; nil when Orca does not.
        public fileprivate(set) var since: Date?
        /// The first reading that showed it.
        public let firstSeen: Date
        fileprivate(set) var isAlerted = false

        /// When it began, as far as is known.
        var start: Date {
            min(self.since ?? self.firstSeen, self.firstSeen)
        }

        /// Whether `agent` is still in this wait.
        fileprivate func continues(in agent: OrcaAgent) -> Bool {
            guard agent.id == self.agentID, agent.state.needsUser else { return false }
            guard let now = agent.since else { return true }
            // A start Orca only gave later belongs to this wait if it is not newer than the wait itself.
            guard let since else { return now <= self.firstSeen }
            return now == since
        }
    }

    public struct Alert: Equatable, Sendable {
        public let title: String
        public let body: String
        public let waits: [Wait]
    }

    private var waits: [String: Wait] = [:]

    public init() {}

    /// Takes a reading in and returns the alert now due, if any, marking its waits as alerted.
    ///
    /// Only a fresh, readable list counts: a held-over one says what was true earlier. When Orca left agents out
    /// (`isComplete` false), an agent missing from the list may still be waiting, so its wait is kept.
    public mutating func alert(for snapshot: OrcaAgentsSnapshot, isComplete: Bool, isHeldOver: Bool) -> Alert? {
        guard snapshot.status == .ready, !isHeldOver else { return nil }
        let now = snapshot.takenAt
        var current: [String: Wait] = [:]
        var due: [(wait: Wait, agent: OrcaAgent)] = []
        for agent in snapshot.agents where agent.state.needsUser {
            var wait = self.waits[agent.id].flatMap { $0.continues(in: agent) ? $0 : nil }
                ?? Wait(agentID: agent.id, since: agent.since, firstSeen: now)
            wait.since = wait.since ?? agent.since
            if !wait.isAlerted, now.timeIntervalSince(wait.start) >= Self.threshold {
                wait.isAlerted = true
                due.append((wait, agent))
            }
            current[agent.id] = wait
        }
        if !isComplete {
            let listed = Set(snapshot.agents.map(\.id))
            current.merge(self.waits.filter { !listed.contains($0.key) }) { current, _ in current }
        }
        self.waits = current
        return Self.alert(for: due, now: now)
    }

    /// Whether every agent `alert` speaks of is still in the same wait.
    public func isCurrent(_ alert: Alert) -> Bool {
        alert.waits.allSatisfy { self.waits[$0.agentID]?.firstSeen == $0.firstSeen }
    }

    /// `alert` was not shown: the agents in it that still wait may alert again.
    public mutating func withdraw(_ alert: Alert) {
        for wait in alert.waits where self.waits[wait.agentID]?.firstSeen == wait.firstSeen {
            self.waits[wait.agentID]?.isAlerted = false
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
