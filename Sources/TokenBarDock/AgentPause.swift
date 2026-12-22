import Foundation

// MARK: - Pause All Agents: shared model

// Contract between the pause engine (finds verified Orca agent process trees, freezes and resumes them, keeps the
// pause journal and the crash helper) and the Dock panel (pause button, pause menu, PAUSED state).
//
// Product rules, decided by the owner:
// - Pausing never resumes on its own unless the user picked a timed pause. "Until I resume" is the default.
// - The first timed choice is 45 minutes. After 45 minutes of an untimed pause the panel shows a gentle reminder.
// - Terminal agents are included. None is found at present, because root's `login` above them is not in the process
// list.
// - Agents must never stay frozen without the panel saying so. If Token Bar quits deliberately while paused, it asks
//   whether to resume first. If it crashes and does not come back within a minute, the crash helper resumes them.

/// One agent process tree the engine would freeze, as shown in the pause menu.
public struct AgentPauseTarget: Sendable, Equatable, Identifiable {
    /// Stable for the life of the tree: the leader's pid and start time.
    public var id: String
    public var kind: OrcaAgentKind
    /// The Orca workspace this tree belongs to, when it could be matched; shown in the pause menu.
    public var workspaceName: String?
    public var isTerminalAgent: Bool
    /// Processes in the tree, leader included.
    public var processCount: Int
    /// Sum over the tree, in percent of one core.
    public var cpuPercent: Double
    /// Sum over the tree.
    public var residentBytes: UInt64
    /// The agent process's own CPU during the plan's sample, in percent of one core. An idle agent sits near zero;
    /// one that is streaming a reply or reading tool output uses more. Added for `isMidTurn`.
    public var leaderCPUPercent: Double

    /// At or above this leader CPU, the agent is probably mid-turn.
    public static let midTurnCPUThreshold: Double = 1

    /// A best-effort hint, from the process tree alone, that the agent is in the middle of a turn. Freezing a turn
    /// that is streaming a reply can end it with an API error after resuming (Orca then marks the agent failed), so
    /// the pause menu can warn about these targets. The Orca feed's `working` state is the authoritative signal.
    public var isMidTurn: Bool {
        self.leaderCPUPercent >= Self.midTurnCPUThreshold
    }

    public init(
        id: String,
        kind: OrcaAgentKind,
        workspaceName: String?,
        isTerminalAgent: Bool,
        processCount: Int,
        cpuPercent: Double,
        residentBytes: UInt64,
        leaderCPUPercent: Double = 0)
    {
        self.id = id
        self.kind = kind
        self.workspaceName = workspaceName
        self.isTerminalAgent = isTerminalAgent
        self.processCount = processCount
        self.cpuPercent = cpuPercent
        self.residentBytes = residentBytes
        self.leaderCPUPercent = leaderCPUPercent
    }
}

/// What a pause would affect right now.
public struct AgentPausePlan: Sendable, Equatable {
    public var targets: [AgentPauseTarget]
    public var takenAt: Date
    /// Live agents Orca keeps a record of that no target covers, because something about them could not be verified.
    public var leftOutCount: Int
    /// Live agents Orca keeps a record of that were stopped before, by the user or by job control. A pause leaves them
    /// as they are, and they are not running.
    public var alreadyStoppedCount: Int

    public init(
        targets: [AgentPauseTarget],
        takenAt: Date,
        leftOutCount: Int = 0,
        alreadyStoppedCount: Int = 0)
    {
        self.targets = targets
        self.takenAt = takenAt
        self.leftOutCount = leftOutCount
        self.alreadyStoppedCount = alreadyStoppedCount
    }

    public var totalCPUPercent: Double {
        self.targets.reduce(0) { $0 + $1.cpuPercent }
    }

    public var totalResidentBytes: UInt64 {
        self.targets.reduce(0) { $0 + $1.residentBytes }
    }

    /// Targets that look mid-turn (see `AgentPauseTarget.isMidTurn`).
    public var midTurnCount: Int {
        self.targets.count(where: \.isMidTurn)
    }

    /// The agents a pause would leave running, or nil when that is not known. The count is never too high; where it may
    /// be too low, it says so (`isAtLeast`).
    ///
    /// Two sources, neither of which sees everything: `leftOutCount`, and the active agents in Orca's list beyond the
    /// targets. The list also covers agents Orca runs elsewhere and kinds this app cannot pause. Targets are matched
    /// to it by kind and by terminal or chat, because an idle chat is a target too and would hide a working terminal
    /// agent.
    /// - Parameters:
    ///   - snapshot: Orca's list, read at about the time of the plan.
    ///   - isHeldOver: the list is an older one, kept because Orca did not answer.
    ///   - isComplete: Orca left nothing out of the list.
    public func unpausable(
        in snapshot: OrcaAgentsSnapshot?,
        isHeldOver: Bool = false,
        isComplete: Bool = true)
        -> UnpausableAgents?
    {
        // Zero from a source that does not see everything is not known to be zero.
        let recorded = UnpausableAgents(atLeast: self.leftOutCount)
        guard let snapshot else { return recorded }
        switch snapshot.status {
        case .notRunning, .notInstalled:
            return UnpausableAgents(count: self.leftOutCount)
        case .formatChanged, .unreachable:
            return recorded
        case .ready:
            guard !isHeldOver else { return recorded }
        }

        var isDoubtful = !isComplete
        var missingChats = 0
        var missingTerminals = 0
        var unmatchedRecords = self.leftOutCount + self.alreadyStoppedCount
        for kind in Set(snapshot.agents.map(\.kind)) {
            let chats = Coverage(self, snapshot, kind: kind, isTerminal: false)
            let terminals = Coverage(self, snapshot, kind: kind, isTerminal: true)
            // A target that its own group has no room for may be listed in the other: a chat that is also open in a
            // terminal, or a terminal agent whose parked pane makes it look like a chat.
            missingChats += max(0, chats.missing - terminals.unlisted)
            missingTerminals += max(0, terminals.missing - chats.unlisted)
            unmatchedRecords -= max(0, chats.listed - chats.targets)
            isDoubtful = isDoubtful || chats.isDoubtful || terminals.isDoubtful
        }
        // Orca may still call a stopped agent active.
        isDoubtful = isDoubtful || (self.alreadyStoppedCount > 0 && missingChats > 0)
        missingChats = max(0, missingChats - self.alreadyStoppedCount)
        // Orca keeps records of chats, so these overlap with the missing chats and are not added to them.
        if unmatchedRecords > 0 {
            missingTerminals = max(0, missingTerminals - unmatchedRecords)
            isDoubtful = true
        }
        isDoubtful = isDoubtful || (self.leftOutCount > 0 && missingChats > 0 && self.leftOutCount != missingChats)
        let count = max(self.leftOutCount, missingChats) + missingTerminals
        return isDoubtful ? UnpausableAgents(atLeast: count) : UnpausableAgents(count: count)
    }

    /// How the targets of one kind and surface cover the agents Orca lists for it.
    private struct Coverage {
        let targets: Int
        let listed: Int
        let active: Int

        init(_ plan: AgentPausePlan, _ snapshot: OrcaAgentsSnapshot, kind: OrcaAgentKind, isTerminal: Bool) {
            let agents = snapshot.agents.filter { $0.kind == kind && $0.isInTerminal == isTerminal }
            self.targets = plan.targets.count { $0.kind == kind && $0.isTerminalAgent == isTerminal }
            self.listed = agents.count
            self.active = agents.count(where: \.state.isActive)
        }

        /// Active agents that no target can be.
        var missing: Int {
            max(0, self.active - self.targets)
        }

        /// Targets that none of the listed agents can be.
        var unlisted: Int {
            max(0, self.targets - self.listed)
        }

        /// Whether a target may be an idle agent, and so hide an active one.
        var isDoubtful: Bool {
            self.unlisted > 0 || (self.targets > 0 && self.active > 0 && self.listed > self.active)
        }
    }
}

/// Agents that a pause would leave running.
public struct UnpausableAgents: Sendable, Equatable {
    public var count: Int
    /// There may be more of them.
    public var isAtLeast: Bool

    var isNone: Bool {
        self.count < 1
    }

    public init(count: Int, isAtLeast: Bool = false) {
        self.count = count
        self.isAtLeast = isAtLeast
    }

    /// Nil for zero: "at least none" says nothing.
    init?(atLeast count: Int) {
        guard count > 0 else { return nil }
        self.init(count: count, isAtLeast: true)
    }

    /// Settles two counts of one plan, against Orca's list from before and after it was measured. An agent that started
    /// or ended meanwhile is in only one of them; one that cannot be paused is in both.
    public static func settled(before: Self?, after: Self?) -> Self? {
        guard let before, let after else { return nil }
        if after.count < before.count { return after }
        if after.count > before.count { return Self(atLeast: before.count) }
        return Self(count: after.count, isAtLeast: before.isAtLeast || after.isAtLeast)
    }
}

/// How long to pause. `untilResumed` is the default.
public enum AgentPauseDuration: Sendable, Equatable, Hashable {
    case untilResumed
    case minutes(Int)

    /// What the pause menu offers; the first entry is the default. ``AgentPauseMenu`` lists the timed ones shortest
    /// first.
    public static let menuChoices: [AgentPauseDuration] = [.untilResumed, .minutes(45), .minutes(15), .minutes(90)]

    /// An untimed pause shows a reminder after this long.
    public static let reminderAfter: TimeInterval = 45 * 60
}

public enum AgentPauseState: Sendable, Equatable {
    case running
    /// Freezing is in progress.
    case pausing
    /// `resumesAt` is nil for an untimed pause. `agentCount` is the number of agent trees frozen.
    case paused(since: Date, resumesAt: Date?, agentCount: Int)
    case resuming
    /// The last pause or resume failed part-way; `message` is plain text without names or IDs.
    case failed(message: String)

    public var isPaused: Bool {
        if case .paused = self { return true }
        return false
    }
}

/// The pause engine as the app sees it. Implementations do their process work off the main thread.
public protocol AgentPausing: AnyObject, Sendable {
    /// Lists what a pause would freeze now. Never signals anything.
    func plan() async -> AgentPausePlan
    /// Freezes the verified agent trees in `plan` that still exist, writing the pause journal first.
    func pause(_ plan: AgentPausePlan, duration: AgentPauseDuration) async throws -> AgentPauseState
    /// Resumes exactly what the journal recorded, bottom-up, and clears the journal.
    func resume() async -> AgentPauseState
    /// The current state, restored from the journal at launch. Ends a timed pause that is past its end, by a clock that
    /// neither sleep nor a change of the Mac's time affects.
    func currentState() async -> AgentPauseState
}
