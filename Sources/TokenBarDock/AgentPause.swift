import Foundation

// MARK: - Pause All Agents: shared model

// Contract between the pause engine (finds verified Orca agent process trees, freezes and resumes them, keeps the
// pause journal and the crash helper) and the Dock panel (pause button, pause menu, PAUSED state).
//
// Product rules, decided by the owner:
// - Pausing never resumes on its own unless the user picked a timed pause. "Until I resume" is the default.
// - The first timed choice is 45 minutes. After 45 minutes of an untimed pause the panel shows a gentle reminder.
// - Terminal agents are included.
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

    public init(targets: [AgentPauseTarget], takenAt: Date, leftOutCount: Int = 0) {
        self.targets = targets
        self.takenAt = takenAt
        self.leftOutCount = leftOutCount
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

    /// How many agents a pause would leave running, or nil when that is not known. Never more than there are.
    ///
    /// Two counts, neither of which sees everything: `leftOutCount`, and the active agents in Orca's list beyond the
    /// targets of their kind. The second also covers agents Orca runs elsewhere and kinds this app cannot pause, but
    /// idle agents are targets too and can hide a missing one, so it is a lower bound. They overlap, so the larger is
    /// taken, not the sum.
    /// - Parameters:
    ///   - snapshot: Orca's list, read at about the time of the plan.
    ///   - isHeldOver: the list is an older one, kept because Orca did not answer.
    ///   - isComplete: Orca left nothing out of the list.
    public func unpausableCount(
        in snapshot: OrcaAgentsSnapshot?,
        isHeldOver: Bool = false,
        isComplete: Bool = true)
        -> Int?
    {
        // Zero from a source that does not see everything is not known to be zero.
        let recorded = self.leftOutCount > 0 ? self.leftOutCount : nil
        guard let snapshot else { return recorded }
        switch snapshot.status {
        case .notRunning, .notInstalled:
            return self.leftOutCount
        case .formatChanged, .unreachable:
            return recorded
        case .ready:
            guard !isHeldOver else { return recorded }
        }
        let active = Dictionary(grouping: snapshot.agents.filter(\.state.isActive), by: \.kind).mapValues(\.count)
        let targets = Dictionary(grouping: self.targets, by: \.kind).mapValues(\.count)
        let missing = active.reduce(0) { $0 + max(0, $1.value - (targets[$1.key] ?? 0)) }
        let count = max(self.leftOutCount, missing)
        return count > 0 || isComplete ? count : nil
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
