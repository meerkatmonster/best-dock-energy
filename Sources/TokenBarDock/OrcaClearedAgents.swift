import CryptoKit
import Foundation

/// The failed and stopped agents the user has cleared from the panel.
///
/// Best Dock Energy only reads from Orca, so Orca still lists these agents as unread; the clearing is remembered here.
/// Each entry is one run that ended badly: a hash of the agent's ID, its state and when that state began. The same
/// agent ending badly again does not match, so it alerts again. Never holds a name, a folder or an ID in the clear.
public struct OrcaClearedAgents: Sendable, Equatable {
    struct Entry: Sendable, Equatable, Codable {
        /// The start of the SHA-256 of Orca's agent ID, in hex.
        var agent: String
        var state: OrcaAgentState
        /// When the state began, in epoch milliseconds, as Orca gives it. Nil when Orca did not say.
        var since: Int64?

        init?(_ agent: OrcaAgent) {
            guard agent.state.endedBadly else { return nil }
            self.agent = OrcaClearedAgents.hash(agent.id)
            self.state = agent.state
            self.since = Self.milliseconds(agent.since)
        }

        /// The same agent in the same run. A time missing on either side cannot tell two runs apart, so it matches.
        func matches(_ other: Entry) -> Bool {
            self.agent == other.agent && self.state == other.state
                && (self.since == nil || other.since == nil || self.since == other.since)
        }

        private static func milliseconds(_ date: Date?) -> Int64? {
            date.flatMap { Int64(exactly: ($0.timeIntervalSince1970 * 1000).rounded()) }
        }
    }

    /// The most entries kept; the oldest go first.
    static let maximumCount = 1000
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
    public mutating func clear(_ agents: [OrcaAgent]) -> Int {
        var known = Dictionary(self.entries.map { ($0.agent, $0) }) { _, last in last }
        var added: [Entry] = []
        for entry in agents.compactMap(Entry.init) where known[entry.agent]?.matches(entry) != true {
            known[entry.agent] = entry
            added.append(entry)
        }
        guard !added.isEmpty else { return 0 }
        let replaced = Set(added.map(\.agent))
        self.entries = Array((self.entries.filter { !replaced.contains($0.agent) } + added).suffix(Self.maximumCount))
        return added.count
    }

    /// `snapshot` with the cleared agents marked as looked at, which takes them out of
    /// ``OrcaAgentsSnapshot/attention`` and so out of everything drawn, listed and spoken from it.
    public func applied(to snapshot: OrcaAgentsSnapshot) -> OrcaAgentsSnapshot {
        guard !self.isEmpty else { return snapshot }
        let known = Dictionary(self.entries.map { ($0.agent, $0) }) { _, last in last }
        var snapshot = snapshot
        for index in snapshot.agents.indices where snapshot.agents[index].unread {
            guard let entry = Entry(snapshot.agents[index]),
                  known[entry.agent]?.matches(entry) == true else { continue }
            snapshot.agents[index].unread = false
        }
        return snapshot
    }

    /// Forgets the entries whose agent is gone or has moved on. Call only with a complete, current reading: a missing
    /// agent in any other says nothing.
    public mutating func prune(against snapshot: OrcaAgentsSnapshot) {
        guard !self.isEmpty, snapshot.status == .ready else { return }
        let current = Dictionary(
            snapshot.agents.compactMap { Entry($0) }.map { ($0.agent, $0) }) { first, _ in first }
        self.entries = self.entries.compactMap { entry in
            guard let now = current[entry.agent], entry.matches(now) else { return nil }
            var entry = entry
            // Orca has said when this run ended since it was cleared; a later run can now be told apart.
            entry.since = entry.since ?? now.since
            return entry
        }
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
