import CryptoKit
import Foundation

/// The failed and stopped agents the user has cleared from the panel.
///
/// Best Dock Energy only reads from Orca, so Orca still lists these agents as unread; the clearing is remembered here.
/// Each entry is one run that ended badly: a hash of the agent's ID, its state, when that began and when the agent was
/// last seen. The same agent ending badly again does not match, so it alerts again. Never holds a name, a folder or an
/// ID in the clear.
public struct OrcaClearedAgents: Sendable, Equatable {
    struct Entry: Sendable, Equatable, Codable {
        /// The start of the SHA-256 of Orca's agent ID, in hex.
        var agent: String
        /// The same for the ID a terminal agent has while its pane is parked. Nil for an agent with a session ID.
        var pane: String?
        var state: OrcaAgentState
        /// When the state began, in epoch milliseconds, as Orca gives it. Nil when Orca did not say.
        var since: Int64?
        /// When a complete reading last had the agent, in epoch seconds; brought up to date about once a day.
        var lastSeen: Int64?

        init?(_ agent: OrcaAgent) {
            guard agent.state.endedBadly else { return nil }
            self.agent = OrcaClearedAgents.hash(agent.id)
            self.pane = agent.paneID.map(OrcaClearedAgents.hash)
            self.state = agent.state
            self.since = Self.milliseconds(agent.since)
        }

        /// The hashes this agent may be listed under.
        var keys: Set<String> {
            Set([self.agent, self.pane].compactMap(\.self))
        }

        /// Whether `other` is the same agent in the run this entry remembers. A later run has a later time; an earlier
        /// time is another pane of the same run. A time missing on either side cannot tell two runs apart, so it
        /// matches.
        func matches(_ other: Entry) -> Bool {
            guard !self.keys.isDisjoint(with: other.keys), self.state == other.state else { return false }
            guard let since = self.since, let otherSince = other.since else { return true }
            return otherSince <= since
        }

        private static func milliseconds(_ date: Date?) -> Int64? {
            date.flatMap { Int64(exactly: ($0.timeIntervalSince1970 * 1000).rounded()) }
        }
    }

    /// The most entries kept; the oldest go first.
    static let maximumCount = 1000
    /// How long an agent may be missing from Orca's list before it is forgotten. Orca can leave agents out for a moment
    /// while it restarts, and they would alert again.
    static let keptWhileMissing: TimeInterval = 7 * 86400
    /// The last-seen time is refreshed only when it is this old, so defaults are not written on every poll.
    static let lastSeenStep: TimeInterval = 86400
    static let defaultsKey = "tokenBarDockClearedOrcaAgents"

    /// Oldest first, one per agent.
    private(set) var entries: [Entry] = []

    public init() {}

    public var isEmpty: Bool {
        self.entries.isEmpty
    }

    static func hash(_ id: String) -> String {
        SHA256.hash(data: Data(id.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Remembers the failed and stopped ones among `agents` as they were shown, and returns how many were new.
    @discardableResult
    public mutating func clear(_ agents: [OrcaAgent], now: Date) -> Int {
        var known = self.entriesByKey
        var added: [Entry] = []
        for entry in agents.compactMap(Entry.init) where !entry.keys.contains(where: {
            known[$0]?.matches(entry) == true
        }) {
            var entry = entry
            entry.lastSeen = Self.seconds(now)
            for key in entry.keys {
                known[key] = entry
            }
            added.append(entry)
        }
        guard !added.isEmpty else { return 0 }
        let replaced = added.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
        self.entries = Array(
            (self.entries.filter { replaced.isDisjoint(with: $0.keys) } + added).suffix(Self.maximumCount))
        return added.count
    }

    /// `snapshot` with the cleared agents marked as looked at, which takes them out of
    /// ``OrcaAgentsSnapshot/attention`` and so out of everything drawn, listed and spoken from it.
    public func applied(to snapshot: OrcaAgentsSnapshot) -> OrcaAgentsSnapshot {
        guard !self.isEmpty else { return snapshot }
        let known = self.entriesByKey
        var snapshot = snapshot
        for index in snapshot.agents.indices where snapshot.agents[index].unread {
            guard let entry = Entry(snapshot.agents[index]),
                  entry.keys.contains(where: { known[$0]?.matches(entry) == true }) else { continue }
            snapshot.agents[index].unread = false
        }
        return snapshot
    }

    /// Forgets at once the entries whose agent is there and has moved on, and those missing for at least
    /// ``keptWhileMissing`` (up to a day longer, because the last-seen time is a day coarse). Call only with a
    /// complete, current reading: a missing agent in any other says nothing.
    public mutating func prune(against snapshot: OrcaAgentsSnapshot, now: Date) {
        guard !self.isEmpty, snapshot.status == .ready else { return }
        let present = Dictionary(snapshot.agents.flatMap { agent in
            [agent.id, agent.paneID].compactMap(\.self).map { (Self.hash($0), agent) }
        }) { first, _ in first }
        let time = Self.seconds(now)
        self.entries = self.entries.compactMap { entry in
            var entry = entry
            // A time in the future comes from a clock that was wrong: start again from now.
            let lastSeen = min(entry.lastSeen ?? time, time)
            entry.lastSeen = lastSeen
            guard let agent = present[entry.agent] ?? entry.pane.flatMap({ present[$0] }) else {
                return time - lastSeen >= Int64(Self.keptWhileMissing + Self.lastSeenStep) ? nil : entry
            }
            guard let current = Entry(agent), entry.matches(current) else { return nil }
            // Orca has said when this run ended since it was cleared; a later run can now be told apart.
            entry.since = entry.since ?? current.since
            if time - lastSeen >= Int64(Self.lastSeenStep) { entry.lastSeen = time }
            return entry
        }
    }

    private var entriesByKey: [String: Entry] {
        Dictionary(self.entries.flatMap { entry in entry.keys.map { ($0, entry) } }) { _, last in last }
    }

    private static func seconds(_ date: Date) -> Int64 {
        Int64(exactly: date.timeIntervalSince1970.rounded()) ?? 0
    }

    // MARK: - Storage

    /// What was saved, or nothing when it is missing, damaged or not ours.
    public static func load(from defaults: UserDefaults) -> OrcaClearedAgents {
        var cleared = OrcaClearedAgents()
        guard let data = defaults.data(forKey: self.defaultsKey),
              let entries = try? JSONDecoder().decode([Entry].self, from: data)
        else { return cleared }
        cleared.entries = Array(entries.filter(\.state.endedBadly).suffix(self.maximumCount))
        return cleared
    }

    public func save(to defaults: UserDefaults) {
        guard !self.isEmpty, let data = try? JSONEncoder().encode(self.entries) else {
            defaults.removeObject(forKey: Self.defaultsKey)
            return
        }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
