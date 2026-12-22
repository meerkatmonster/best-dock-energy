import AppKit
import Darwin
import Foundation
import os
import TokenBarPauseKit

// MARK: - Pause All Agents: the engine

// Freezes verified Orca agent process trees with SIGSTOP and resumes them with SIGCONT.
//
// - Selection: `AgentTreeSelection.swift` (an allowlist of verified leaders and their descendants).
// - A pause is one transaction, under the cross-process transaction lock (`PauseJournalStore`), shared with the crash
//   helper and the manual `--resume-now`:
//   1. The journal for a new generation and the owner record are written.
//   2. The crash helper is started (or an existing one re-targeted) and must acknowledge this generation and owner.
//      Without that acknowledgement nothing is stopped and the pause fails with `recoveryUnavailable`.
//   3. Each batch is recorded as `pending` before any SIGSTOP, every process is checked again right before its signal
//      (identity, parent, image, signature for leaders), and only processes that were actually stopped are committed
//      as `stopped`. A process that exits in between (ESRCH) is simply gone; a freeze never stops part-way.
//   4. Trees are re-enumerated until no new process appears, so forks made during the pause are caught.
// - Resuming: exactly the processes the journal says this feature stopped, deepest first, by identity. The journal is
//   cleared after a full resume; after a partial one it keeps what is left, so Resume keeps working.
// - The engine keeps its own copy of the pause it owns. If the journal is deleted or damaged meanwhile, what that copy
//   says this app stopped, and is still stopped, is resumed from it, so no agent is left frozen without a record.
// - Timed pauses end by the boot clock (`BootClock`: seconds since boot, including sleep), so neither sleep nor a
//   wall-clock change shortens or extends them. Checked at least every 15 seconds and straight after wake. Untimed
//   pauses never resume on their own.
// - At launch, `currentState()` restores PAUSED from the journal and takes it over. It discards a journal only when its
//   boot is positively different or all of its processes are positively gone.
//
// Known costs, seen in a live freeze of real agents on a throwaway Orca workspace:
// - A reply that was streaming when the agent froze can end with "API Error: The response stopped arriving" after a
//   few minutes' pause, and Orca then marks the agent failed. This is the main cost; `AgentPausePlan.midTurnCount`
//   gives a cheap hint for warning about it.
// - Claude Code's 2-minute Bash tool timeout fires straight after resuming a longer pause: the command is moved to the
//   background and its work survives, but the turn ends early.
// - Orca keeps showing frozen agents as working and does not flag a hang. Looping work loses nothing.
//
// macOS cannot signal by process identity, only by pid. See `GuardedSignal` for how small the remaining window is.

public enum AgentPauseError: Error, Equatable, LocalizedError, CaseIterable {
    case alreadyPaused
    case nothingToPause
    case journalUnavailable
    /// The crash helper could not be confirmed, so nothing was stopped.
    case recoveryUnavailable
    /// Another Token Bar or the crash helper is changing the pause right now.
    case busy

    /// In the app's language (`DockAgentsText`).
    public var errorDescription: String? {
        DockAgentsText.message(for: self)
    }
}

/// Why a pause or resume the engine ran did not finish. A `.failed` state carries the English text;
/// `DockAgentsText.localized(_:)` translates it, and every case has its string key here.
enum AgentPauseFailure: String, CaseIterable {
    case nonePaused = "No agents could be paused."
    case partialPause = "Some agents could not be paused. Resume restarts the ones that were."
    case partialResume = "Some agents could not be resumed. Choose Resume to try again."
    case busyResume = "Best Dock Energy is still finishing a pause. Choose Resume again in a moment."
    case unreadable = """
    Best Dock Energy cannot read its record of paused agents, so it cannot tell which to resume. Restarting the Mac \
    ends them, and unfinished work in them is lost.
    """
    case unsafe = "Best Dock Energy cannot use its record of paused agents safely."

    var stringKey: String {
        switch self {
        case .nonePaused: "dock_agents_engine_none_paused"
        case .partialPause: "dock_agents_engine_partial_pause"
        case .partialResume: "dock_agents_engine_partial_resume"
        case .busyResume: "dock_agents_engine_busy_resume"
        case .unreadable: "dock_agents_engine_unreadable"
        case .unsafe: "dock_agents_engine_unsafe"
        }
    }
}

/// Time and waiting, injected so tests control them.
protocol AgentPauseClock: Sendable {
    /// Wall-clock time, for display only.
    func now() -> Date
    /// Seconds since boot including sleep (`BootClock`): what timed pauses are measured in.
    func bootSeconds() -> Double
    /// Monotonic time for measuring CPU over an interval.
    func uptimeNanoseconds() -> UInt64
    func sleep(seconds: TimeInterval) async
}

struct SystemAgentPauseClock: AgentPauseClock {
    func now() -> Date { Date() }

    func bootSeconds() -> Double { BootClock.seconds() }

    func uptimeNanoseconds() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    func sleep(seconds: TimeInterval) async {
        guard seconds > 0 else { return }
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

/// Starts the crash helper and confirms it. Injected so tests never spawn it.
protocol AgentPauseHelperLaunching: Sendable {
    /// Makes sure a crash helper watches `owner` for `generation` and has acknowledged it. False when that could not
    /// be confirmed in time.
    func arm(store: PauseJournalStore, owner: ProcessIdentity, generation: String) async -> Bool
}

/// Whether the crash helper that covers a pause is there.
public enum AgentPauseHelperHealth: Equatable, Sendable {
    /// Nothing for this app's helper to cover: no pause, or one another Token Bar owns or a quit kept.
    case notNeeded
    case running
    /// Could not be determined; conclude nothing.
    case unknown
    /// It was gone, and a new one now covers the pause.
    case rearmed
    /// It is gone and no new one could be confirmed.
    case failed
}

/// Optional for a pause engine: checks its crash helper while paused, and replaces a dead one. Never resumes agents.
public protocol AgentPauseHelperChecking: AnyObject, Sendable {
    func checkHelper() async -> AgentPauseHelperHealth
}

public actor AgentPauseEngine: AgentPausing, AgentPauseHelperChecking {
    // MARK: Configuration

    private let store: PauseJournalStore
    private let inspector: any AgentProcessInspecting
    private let finder: any AgentLeaderFinding
    private let signals: any PauseSignalSending
    private let clock: any AgentPauseClock
    private let helper: (any AgentPauseHelperLaunching)?
    private let boot: @Sendable () -> BootSession
    private let workspaceName: (@Sendable (String) -> String?)?
    private let measureInterval: TimeInterval
    private let ownIdentity: ProcessIdentity?
    private let selfPID: Int32
    private let logger = Logger(subsystem: TokenBarProduct.logSubsystem, category: "agent-pause")

    /// The most stop-and-re-enumerate rounds before giving up on a tree that keeps forking.
    static let maximumRounds = 12
    /// How often a timed pause checks the clock while waiting.
    static let deadlineCheckInterval: TimeInterval = 15
    /// How far the wall-clock end shown for a timed pause may drift before it is corrected.
    static let displayedEndTolerance: TimeInterval = 5
    /// How long a stopped process may take to show as stopped before the pause reports incomplete coverage.
    static let stopAcknowledgementTimeout: TimeInterval = 0.3

    // MARK: State

    private var state: AgentPauseState = .running
    private var restored = false
    /// The pause this app owns, as last written or taken over; nil for a pause another Token Bar owns.
    private var remembered: PauseJournal?
    /// True when the current `.failed` state is about a journal that may still exist.
    private var failureHasJournal = false
    private var deadlineTask: Task<Void, Never>?
    /// What holds the transaction lock while this actor waits for the crash helper. Anything else that needs the lock
    /// must wait for it with `waitForTransaction()`: blocking on the lock would keep the helper's answer out.
    private var transaction: Transaction?
    private var transactionWaiters: [CheckedContinuation<Void, Never>] = []

    private enum Transaction {
        /// A pause that has not stopped anything yet, and whether Resume was chosen meanwhile.
        case pausing(isCancelled: Bool)
        case takingOver
    }

    private var wakeObserver: (any NSObjectProtocol)?
    private var stateObserver: (@Sendable (AgentPauseState) -> Void)?

    /// The production engine.
    /// - Parameters:
    ///   - journalDirectory: where `paused.json` lives (`~/Library/Application Support/Best Dock Energy`).
    ///   - helperURL: the bundled crash helper. Without one, pausing is refused (`recoveryUnavailable`).
    ///   - workspaceName: maps an agent's working directory to its Orca workspace name, for the pause menu.
    public init(
        journalDirectory: URL = PauseJournalStore.defaultDirectory(),
        helperURL: URL? = AgentPauseEngine.bundledHelperURL(),
        workspaceName: (@Sendable (String) -> String?)? = nil)
    {
        let verifier = SecurityCodeVerifier()
        self.init(
            store: PauseJournalStore(directory: journalDirectory),
            inspector: SystemAgentProcessInspector(),
            finder: OrcaAgentLeaderFinder(
                allowlist: .orca(),
                verifier: verifier,
                bootID: { KernelProcessTable.bootSessionID() }),
            signals: KillSignalSender(),
            clock: SystemAgentPauseClock(),
            helper: helperURL.map { BundledPauseHelperLauncher(executable: $0) },
            boot: { KernelProcessTable.bootSession() },
            workspaceName: workspaceName)
    }

    init(
        store: PauseJournalStore,
        inspector: any AgentProcessInspecting,
        finder: any AgentLeaderFinding,
        signals: any PauseSignalSending,
        clock: any AgentPauseClock,
        helper: (any AgentPauseHelperLaunching)?,
        boot: @escaping @Sendable () -> BootSession,
        workspaceName: (@Sendable (String) -> String?)? = nil,
        measureInterval: TimeInterval = 0.5,
        ownIdentity: ProcessIdentity? = KernelProcessTable.process(getpid())?.identity,
        selfPID: Int32 = getpid())
    {
        self.store = store
        self.inspector = inspector
        self.finder = finder
        self.signals = signals
        self.clock = clock
        self.helper = helper
        self.boot = boot
        self.workspaceName = workspaceName
        self.measureInterval = measureInterval
        self.ownIdentity = ownIdentity
        self.selfPID = selfPID
    }

    /// `Contents/Helpers/TokenBarPauseHelper` in the running app, when it exists.
    public static func bundledHelperURL(bundle: Bundle = .main) -> URL? {
        let url = bundle.bundleURL.appendingPathComponent("Contents/Helpers/TokenBarPauseHelper")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// Receives every state change, including a timed pause ending on its own. Called off the main thread.
    public func setStateObserver(_ observer: (@Sendable (AgentPauseState) -> Void)?) {
        self.stateObserver = observer
    }

    // MARK: AgentPausing

    public func plan() async -> AgentPausePlan {
        let selection = self.currentSelection()
        let trees = selection.trees
        let members = trees.flatMap(\.members).map(\.process)
        var before: [ProcessIdentity: AgentProcessUsage] = [:]
        for process in members {
            before[process.identity] = self.inspector.usage(process.pid)
        }
        let start = self.clock.uptimeNanoseconds()
        await self.clock.sleep(seconds: self.measureInterval)
        let elapsed = max(1, self.clock.uptimeNanoseconds() &- start)

        let targets = trees.map { tree -> AgentPauseTarget in
            var cpuNanoseconds: UInt64 = 0
            var leaderNanoseconds: UInt64 = 0
            var resident: UInt64 = 0
            for member in tree.members {
                let identity = member.process.identity
                guard self.inspector.process(identity.pid)?.startTime == identity.startTime,
                      let after = self.inspector.usage(identity.pid)
                else { continue }
                resident &+= after.residentBytes
                if let earlier = before[identity], after.cpuNanoseconds >= earlier.cpuNanoseconds {
                    cpuNanoseconds &+= after.cpuNanoseconds - earlier.cpuNanoseconds
                    if member.role == .leader { leaderNanoseconds = after.cpuNanoseconds - earlier.cpuNanoseconds }
                }
            }
            let workspace = self.workspaceName.flatMap { name in
                self.inspector.workingDirectory(tree.leader.leader.pid).flatMap(name)
            }
            return AgentPauseTarget(
                id: tree.id,
                kind: tree.leader.kind,
                workspaceName: workspace,
                isTerminalAgent: tree.leader.isTerminal,
                processCount: tree.members.count,
                cpuPercent: Double(cpuNanoseconds) / Double(elapsed) * 100,
                residentBytes: resident,
                leaderCPUPercent: Double(leaderNanoseconds) / Double(elapsed) * 100)
        }
        .sorted { lhs, rhs in
            lhs.cpuPercent != rhs.cpuPercent ? lhs.cpuPercent > rhs.cpuPercent : lhs.id < rhs.id
        }
        return AgentPausePlan(
            targets: targets,
            takenAt: self.clock.now(),
            leftOutCount: selection.leftOut,
            alreadyStoppedCount: selection.alreadyStopped)
    }

    public func pause(_ plan: AgentPausePlan, duration: AgentPauseDuration) async throws -> AgentPauseState {
        // Settles a pause that ended, or lost its journal, behind the engine's back.
        _ = await self.currentState()
        guard self.transaction == nil else { throw AgentPauseError.busy }
        guard self.remembered == nil else { throw AgentPauseError.alreadyPaused }
        guard let owner = self.ownIdentity, case let .id(bootID) = self.boot() else {
            throw AgentPauseError.journalUnavailable
        }
        let lock: PauseLock
        switch self.store.lockTransaction(timeout: 2) {
        case let .acquired(held): lock = held
        case .busy: throw AgentPauseError.busy
        case .unavailable: throw AgentPauseError.journalUnavailable
        }
        self.transaction = .pausing(isCancelled: false)
        // Those waiting go on once the lock is free.
        defer { self.endTransaction() }
        defer { lock.release() }
        switch self.store.readJournal() {
        case .absent: break
        case let .journal(found):
            guard self.state == .running, self.settleFound(found, bootID: bootID) else {
                throw AgentPauseError.alreadyPaused
            }
        case .unreadable: throw AgentPauseError.alreadyPaused
        }
        let wanted = Set(plan.targets.map(\.id))
        let trees = self.currentTrees().filter { wanted.contains($0.id) }
        guard !trees.isEmpty else { throw AgentPauseError.nothingToPause }

        let since = self.clock.now()
        let durationSeconds: Double? = switch duration {
        case .untilResumed: nil
        case let .minutes(minutes): TimeInterval(max(1, minutes)) * 60
        }
        let generation = UUID().uuidString
        var journal = PauseJournal(
            generation: generation,
            bootID: bootID,
            since: since,
            resumesAt: durationSeconds.map { since.addingTimeInterval($0) },
            startedBootSeconds: self.clock.bootSeconds(),
            durationSeconds: durationSeconds,
            agentCount: trees.count,
            processes: [])

        // 1. The journal and owner record for this generation.
        do {
            try self.store.writeJournal(journal)
            try self.store.writeOwner(PauseOwnerRecord(
                pid: owner.pid,
                startTime: owner.startTime,
                generation: generation,
                keepPaused: false))
        } catch {
            self.store.clear()
            self.logger.error("Pause aborted: the journal could not be written")
            throw AgentPauseError.journalUnavailable
        }
        // 2. A crash helper armed for exactly this generation, or nothing is stopped.
        let isArmed = await self.helper?.arm(store: self.store, owner: owner, generation: generation) ?? false
        if case .pausing(isCancelled: true) = self.transaction {
            self.store.clear()
            self.logger.info("Pause cancelled by Resume before anything was stopped")
            return self.state
        }
        guard isArmed else {
            self.store.clear()
            self.logger.error("Pause aborted: the crash helper did not acknowledge")
            throw AgentPauseError.recoveryUnavailable
        }
        self.setState(.pausing)

        // 3. Stop, batch by batch.
        let outcome = self.freeze(trees, journal: &journal)
        guard outcome.stopped > 0 else {
            self.store.clear()
            self.logger.error("Pause failed: no process could be stopped (\(outcome.failures) failures)")
            self.setFailed(.nonePaused, journal: false)
            return self.state
        }
        journal.agentCount = outcome.frozenAgents
        if !outcome.journalFailed { try? self.store.writeJournal(journal) }
        self.remembered = journal
        self.logger.info("""
        Paused \(outcome.frozenAgents) agents (\(outcome.stopped) processes, \(outcome.failures) failures, \
        \(outcome.rounds) rounds, complete: \(outcome.isComplete))
        """)
        if outcome.isComplete {
            self.setState(.paused(since: since, resumesAt: journal.resumesAt, agentCount: outcome.frozenAgents))
        } else {
            self.setFailed(.partialPause, journal: true)
        }
        self.scheduleDeadline(journal)
        return self.state
    }

    /// Resumes everything. Chosen while a pause still waits for its crash helper, it cancels that pause. When it cannot
    /// finish, a timed pause keeps its deadline.
    public func resume() async -> AgentPauseState {
        if case .pausing = self.transaction { self.transaction = .pausing(isCancelled: true) }
        await self.waitForTransaction()
        await self.restoreIfNeeded()
        self.setState(.resuming)
        let result = PauseRecovery.resume(
            store: self.store,
            lockTimeout: 5,
            boot: self.boot(),
            lookup: self.inspector.processLookup,
            signals: self.signals,
            remembered: self.remembered)
        switch result {
        case .noJournal:
            self.remembered = nil
            self.setState(.running)
        case let .resumed(report):
            self.logger.info(
                "Resumed \(report.resumed) processes (\(report.gone) gone, \(report.kept.count) kept)")
            if report.isComplete {
                self.remembered = nil
                self.setState(.running)
            } else {
                self.remembered?.processes = report.kept
                self.setFailed(.partialResume, journal: true)
            }
        case .busy:
            self.setFailed(.busyResume, journal: true)
        case .unreadable:
            self.setFailed(.unreadable, journal: true)
        case .superseded, .unavailable:
            self.setFailed(.unsafe, journal: true)
        }
        // This may run inside the deadline's own task, which ends with it: an unfinished resume needs a new one.
        self.scheduleDeadline(self.isFailed ? self.currentJournal() : nil)
        return self.state
    }

    /// How many callers wait for the pause or takeover in progress.
    var waitingCount: Int {
        self.transactionWaiters.count
    }

    private func waitForTransaction() async {
        while self.transaction != nil {
            await withCheckedContinuation { self.transactionWaiters.append($0) }
        }
    }

    private func endTransaction() {
        self.transaction = nil
        let waiters = self.transactionWaiters
        self.transactionWaiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }

    public func currentState() async -> AgentPauseState {
        await self.restoreIfNeeded()
        // The crash helper or a manual --resume-now may have resumed everything behind our back.
        guard self.state.isPaused || (self.failureHasJournal && self.isFailed) else { return self.state }
        switch self.store.readJournal() {
        case .absent:
            self.settleMissingJournal()
        case let .journal(journal):
            // Another Token Bar has the pause now, or it is a different one: this copy must never act on it.
            if self.remembered != nil, self.remembered?.generation != journal.generation
                || self.store.readOwner().map({ $0.identity != self.ownIdentity }) ?? false
            {
                self.remembered = nil
            }
            await self.settleDeadline(journal)
        case .unreadable:
            break
        }
        return self.state
    }

    /// Ends a timed pause whose deadline was missed, and keeps the time shown right after the Mac's clock was changed.
    private func settleDeadline(_ journal: PauseJournal) async {
        guard case let .paused(since, resumesAt?, count) = self.state, let deadline = journal.deadlineBootSeconds else {
            return
        }
        let remaining = deadline - self.clock.bootSeconds()
        guard remaining > 0 else {
            await self.deadlineReached(journal.generation)
            return
        }
        let end = self.clock.now().addingTimeInterval(remaining)
        if abs(end.timeIntervalSince(resumesAt)) > Self.displayedEndTolerance {
            self.setState(.paused(since: since, resumesAt: end, agentCount: count))
        }
    }

    /// The journal is gone. Normally everything was resumed; if this app's pause still holds agents, the file was
    /// deleted, and they are resumed from the copy in memory. Until that has worked the state stays as it is.
    private func settleMissingJournal() {
        if let remembered = self.remembered {
            let result = PauseRecovery.resumeMissing(
                remembered,
                store: self.store,
                boot: self.boot(),
                lookup: self.inspector.processLookup,
                signals: self.signals)
            switch result {
            case .noJournal:
                break
            case let .resumed(report):
                self.logger.error("The pause journal disappeared; resumed \(report.resumed) processes from memory")
                self.remembered?.processes = report.kept
                guard report.isComplete else { return }
            case .busy, .superseded, .unreadable, .unavailable:
                return
            }
            self.remembered = nil
        }
        self.scheduleDeadline(nil)
        self.setState(.running)
    }

    // MARK: The crash helper while paused

    /// Starts a new crash helper when the one covering this app's pause has died. The agents stay exactly as they are
    /// whatever the outcome. Arming runs without the transaction lock, so Resume never waits for it.
    public func checkHelper() async -> AgentPauseHelperHealth {
        guard let owner = self.ownIdentity, let generation = self.coveredGeneration(owner) else { return .notNeeded }
        switch self.store.isHelperRunning() {
        case true?: return .running
        case nil: return .unknown
        case false?: break
        }
        if let helper = self.helper, await helper.arm(store: self.store, owner: owner, generation: generation) {
            self.logger.info("Started a new crash helper for the current pause")
            return .rearmed
        }
        // The pause may have ended, or been kept for a quit, while the helper was starting.
        guard self.coveredGeneration(owner) == generation else { return .notNeeded }
        self.logger.error("The crash helper is gone and a new one could not be confirmed")
        return .failed
    }

    /// The generation of a pause that `owner`'s crash helper should be watching now, if any.
    private func coveredGeneration(_ owner: ProcessIdentity) -> String? {
        guard self.state.isPaused || (self.failureHasJournal && self.isFailed),
              case let .journal(journal) = self.store.readJournal(),
              let record = self.store.readOwner(), record.generation == journal.generation,
              record.identity == owner, !record.keepPaused
        else { return nil }
        return journal.generation
    }

    // MARK: Quitting

    /// "Keep Paused and Quit": the crash helper stands down, the agents stay frozen and the journal stays in place, so
    /// the next launch restores PAUSED from it. Matches `AgentPauseQuitHandling` (added by the menus branch).
    public func keepPausedAfterQuit() async {
        _ = await self.keepPausedForQuit()
    }

    /// Like `keepPausedAfterQuit()`, reporting whether the helper was told to stand down. On false, the helper will
    /// resume the agents about a minute after Token Bar quits.
    public func keepPausedForQuit() async -> Bool {
        await self.waitForTransaction()
        return self.prepareForQuit(keepPaused: true)
    }

    /// Call before a deliberate quit. With `keepPaused`, marks this Token Bar's pause generation as kept, so the crash
    /// helper stands down (a timed pause still ends at its deadline). Without it, resume first.
    @discardableResult
    public nonisolated func prepareForQuit(keepPaused: Bool) -> Bool {
        guard keepPaused, let owner = self.ownIdentity, let lock = self.store.lockTransaction(timeout: 2).lock else {
            return false
        }
        defer { lock.release() }
        guard case let .journal(journal) = self.store.readJournal() else { return false }
        // Only the pause this Token Bar owns: never mark another owner's generation.
        if let record = self.store.readOwner(), record.generation == journal.generation,
           record.identity != owner
        {
            return false
        }
        do {
            try self.store.writeOwner(PauseOwnerRecord(
                pid: owner.pid,
                startTime: owner.startTime,
                generation: journal.generation,
                keepPaused: true))
            return true
        } catch {
            return false
        }
    }

    // MARK: Freezing

    struct FreezeOutcome {
        var stopped = 0
        var frozenAgents = 0
        var failures = 0
        var rounds = 0
        var journalFailed = false
        var unstable = false
        var unacknowledged = 0
        var enumerationFailed = false

        var isComplete: Bool {
            self.failures == 0 && !self.journalFailed && !self.unstable && self.unacknowledged == 0
                && !self.enumerationFailed
        }
    }

    private struct Candidate {
        var treeID: String
        var member: AgentTree.Member
    }

    /// Stops `trees` batch by batch, recording each batch as pending first and committing only what was stopped.
    private func freeze(_ trees: [AgentTree], journal: inout PauseJournal) -> FreezeOutcome {
        var outcome = FreezeOutcome()
        let uid = getuid()
        let lookup = self.inspector.processLookup
        let treesByID = Dictionary(trees.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var recorded = Set<ProcessIdentity>()
        var stoppedLeaders = Set<String>()
        var aborted = Set<String>()
        var skipped = Set<ProcessIdentity>()
        var limits = AgentPauseGuard.current(
            snapshot: AgentProcessSnapshot(self.inspector.processes() ?? []),
            selfPID: self.selfPID)

        // Round one: every tree's members, each process once (a shell shared by two agents is stopped once).
        var batch: [Candidate] = []
        for tree in trees {
            for member in tree.members where recorded.insert(member.process.identity).inserted {
                batch.append(Candidate(treeID: tree.id, member: member))
            }
        }

        while !batch.isEmpty {
            outcome.rounds += 1
            let pending = batch.map { candidate in
                PausedProcess(
                    pid: candidate.member.process.pid,
                    startTime: candidate.member.process.startTime,
                    role: candidate.member.role,
                    bootID: journal.bootID,
                    state: .pending,
                    depth: candidate.member.depth)
            }
            journal.processes += pending
            do {
                try self.store.writeJournal(journal)
            } catch {
                // Never signal a process the journal does not hold.
                journal.processes.removeLast(pending.count)
                outcome.journalFailed = true
                break
            }

            var stoppedThisBatch: [ProcessIdentity] = []
            for candidate in batch {
                guard let tree = treesByID[candidate.treeID] else { continue }
                let identity = candidate.member.process.identity
                // A process whose tree was abandoned, or whose parent was not stopped, is left alone.
                if aborted.contains(tree.id) || candidate.member.parent.map(skipped.contains) == true {
                    Self.forget(identity, in: &journal)
                    skipped.insert(identity)
                    continue
                }
                let result = self.stop(candidate.member, of: tree.leader, uid: uid, lookup: lookup, guard: limits)
                switch result {
                case .sent:
                    Self.mark(identity, in: &journal)
                    stoppedThisBatch.append(identity)
                    outcome.stopped += 1
                    if candidate.member.role == .leader { stoppedLeaders.insert(tree.id) }
                case .gone, .mismatch, .unavailable, .failed:
                    Self.forget(identity, in: &journal)
                    skipped.insert(identity)
                    switch result {
                    case .unavailable, .failed: outcome.failures += 1
                    default: break
                    }
                    // Without its leader (or a foreground agent's shell) the tree is not paused at all.
                    if candidate.member.role != .member {
                        aborted.insert(tree.id)
                        stoppedLeaders.remove(tree.id)
                        let undone = self.undo(tree, in: &journal, uid: uid, lookup: lookup)
                        outcome.stopped -= undone.released
                        outcome.failures += undone.stuck
                        stoppedThisBatch.removeAll { identity in
                            !journal.processes.contains { $0.identity == identity }
                        }
                    }
                }
            }
            do {
                try self.store.writeJournal(journal)
            } catch {
                // The pending entries on disk still let recovery resume what was stopped.
                outcome.journalFailed = true
                break
            }
            outcome.unacknowledged += self.unacknowledgedStops(stoppedThisBatch, lookup: lookup)

            // Catch anything forked while the trees were being stopped.
            guard let listing = self.inspector.processes() else {
                outcome.enumerationFailed = true
                break
            }
            let snapshot = AgentProcessSnapshot(listing)
            limits = AgentPauseGuard.current(snapshot: snapshot, selfPID: self.selfPID)
            batch = []
            for tree in trees where stoppedLeaders.contains(tree.id) && !aborted.contains(tree.id) {
                guard snapshot.process(tree.leader.leader.pid)?.startTime == tree.leader.leader.startTime else {
                    continue
                }
                let fresh = AgentTreeBuilder.descendants(
                    of: tree.leader,
                    snapshot: snapshot,
                    inspector: self.inspector,
                    guard: limits)
                for process in fresh where !recorded.contains(process.identity) {
                    recorded.insert(process.identity)
                    batch.append(Candidate(treeID: tree.id, member: AgentTree.Member(
                        process: process,
                        role: .member,
                        parent: snapshot.parent(of: process)?.identity,
                        depth: snapshot.depth(of: process.pid))))
                }
            }
            if !batch.isEmpty, outcome.rounds >= Self.maximumRounds {
                outcome.unstable = true
                break
            }
        }
        outcome.frozenAgents = stoppedLeaders.count
        return outcome
    }

    /// Stops one member after checking, immediately before the signal, that it is still the process selected: same
    /// identity and parent, not already stopped, still allowed (image outside excluded bundles), and for a leader still
    /// the verified agent.
    private func stop(
        _ member: AgentTree.Member,
        of leader: AgentLeader,
        uid: UInt32,
        lookup: InspectorLookup,
        guard limits: AgentPauseGuard)
        -> GuardedSignalOutcome
    {
        let inspector = self.inspector
        let finder = self.finder
        return GuardedSignal.send(
            .stop,
            to: member.process.identity,
            parent: member.parent,
            uid: uid,
            lookup: lookup,
            signals: self.signals,
            accept: { process in
                guard !process.isStopped, limits.allows(process) else { return false }
                switch member.role {
                case .member:
                    return AgentTreeBuilder.mayPause(process, leader: leader, inspector: inspector, guard: limits)
                case .leader:
                    return finder.reverify(leader, inspector: inspector)
                case .shell:
                    return true
                }
            })
    }

    /// Resumes what this pause already stopped in `tree` and drops it from the journal. A process that could not be
    /// resumed is still frozen, so it stays in the journal, counts as a failure, and Resume can try again.
    private func undo(
        _ tree: AgentTree,
        in journal: inout PauseJournal,
        uid: UInt32,
        lookup: InspectorLookup)
        -> (released: Int, stuck: Int)
    {
        let members = Set(tree.members.map(\.process.identity))
        var released = 0
        var stuck = 0
        for entry in journal.processes.reversed() where members.contains(entry.identity) {
            if entry.state == .stopped {
                let result = GuardedSignal.send(
                    .resume, to: entry.identity, parent: nil, uid: uid, lookup: lookup, signals: self.signals)
                switch result {
                case .sent, .gone, .mismatch:
                    released += 1
                case .unavailable, .failed:
                    stuck += 1
                    continue
                }
            }
            Self.forget(entry.identity, in: &journal)
        }
        return (released, stuck)
    }

    private static func mark(_ identity: ProcessIdentity, in journal: inout PauseJournal) {
        if let index = journal.processes.firstIndex(where: { $0.identity == identity }) {
            journal.processes[index].state = .stopped
        }
    }

    private static func forget(_ identity: ProcessIdentity, in journal: inout PauseJournal) {
        journal.processes.removeAll { $0.identity == identity }
    }

    /// How many of `identities` the kernel has not shown as stopped within a short wait.
    private func unacknowledgedStops(_ identities: [ProcessIdentity], lookup: InspectorLookup) -> Int {
        var waiting = identities
        let deadline = Date().addingTimeInterval(Self.stopAcknowledgementTimeout)
        while true {
            waiting.removeAll { identity in
                switch lookup.lookup(identity.pid) {
                case let .found(process): process.startTime != identity.startTime || process.isStopped
                case .absent: true
                case .unavailable: false
                }
            }
            if waiting.isEmpty || Date() >= deadline { return waiting.count }
            usleep(5000)
        }
    }

    // MARK: Internals

    private var isFailed: Bool {
        if case .failed = self.state { return true }
        return false
    }

    private func currentTrees() -> [AgentTree] {
        self.currentSelection().trees
    }

    /// What a pause would freeze now, and how many agents Orca has on record that no tree covers: those that run, and
    /// those that are stopped already.
    private func currentSelection() -> (trees: [AgentTree], leftOut: Int, alreadyStopped: Int) {
        let snapshot = AgentProcessSnapshot(self.inspector.processes() ?? [])
        let leaders = self.finder.leaders(in: snapshot, inspector: self.inspector)
        let trees = AgentTreeBuilder.trees(
            leaders: leaders,
            snapshot: snapshot,
            inspector: self.inspector,
            guard: AgentPauseGuard.current(snapshot: snapshot, selfPID: self.selfPID))
        let covered = Set(trees.flatMap(\.members).map(\.process.identity))
        let uncovered = self.finder.recordedAgents(in: snapshot).subtracting(covered)
        let stopped = uncovered.count { snapshot.process($0.pid)?.isStopped == true }
        return (trees, uncovered.count - stopped, stopped)
    }

    /// Restores the state from the journal at the first call after launch, and takes the pause over. Retried on the
    /// next call when the boot, the lock or a process could not be checked.
    private func restoreIfNeeded() async {
        guard !self.restored else { return }
        await self.waitForTransaction()
        guard !self.restored else { return }
        switch self.store.readJournal() {
        case .absent:
            self.restored = true
            self.state = .running
        case .unreadable:
            self.restored = true
            self.state = .failed(message: AgentPauseFailure.unreadable.rawValue)
            self.failureHasJournal = true
        case let .journal(journal):
            await self.restore(journal)
        }
    }

    private func restore(_ journal: PauseJournal) async {
        let shown = AgentPauseState.paused(
            since: journal.since,
            resumesAt: journal.resumesAt,
            agentCount: max(1, journal.agentCount))
        switch self.boot().matches(journal.bootID) {
        case nil:
            // Cannot tell whether this journal is from this boot: show it, keep it, and try again later.
            self.state = shown
            return
        case false?:
            if self.clearIfStill(journal.generation) {
                self.logger.info("Cleared a pause journal from an earlier boot")
                self.restored = true
                self.state = .running
            } else {
                self.state = shown
            }
            return
        case true?:
            break
        }
        let uid = getuid()
        let lookup = self.inspector.processLookup
        var alive: [PausedProcess] = []
        var unknown = false
        for entry in journal.processes {
            switch lookup.liveness(entry.identity, uid: uid) {
            case .alive: alive.append(entry)
            case .gone: break
            case .unknown: unknown = true
            }
        }
        if alive.isEmpty, !unknown {
            if self.clearIfStill(journal.generation) {
                self.restored = true
                self.state = .running
            } else {
                self.state = shown
            }
            return
        }
        let leaders = alive.count { $0.role == .leader }
        self.state = .paused(
            since: journal.since,
            resumesAt: journal.resumesAt,
            agentCount: max(1, leaders == 0 ? journal.agentCount : leaders))
        self.scheduleDeadline(journal)
        guard await self.takeOver(journal) else { return }
        self.restored = true
        self.logger.info("Restored a pause: \(alive.count) recorded processes still exist")
    }

    /// Becomes the owner of `journal`'s generation, unless another live Token Bar already owns it, and arms the helper.
    /// False when it should be tried again later.
    private func takeOver(_ journal: PauseJournal) async -> Bool {
        guard let owner = self.ownIdentity else { return true }
        guard let lock = self.store.lockTransaction(timeout: 2).lock else { return false }
        self.transaction = .takingOver
        defer { self.endTransaction() }
        defer { lock.release() }
        guard case let .journal(current) = self.store.readJournal(), current.generation == journal.generation else {
            return false
        }
        if let record = self.store.readOwner(), record.generation == journal.generation, record.identity != owner,
           !record.keepPaused, self.inspector.processLookup.isAlive(record.identity, uid: getuid())
        {
            // Another Token Bar is running and owns it; just show it.
            return true
        }
        do {
            try self.store.writeOwner(PauseOwnerRecord(
                pid: owner.pid,
                startTime: owner.startTime,
                generation: journal.generation,
                keepPaused: false))
        } catch {
            return false
        }
        self.remembered = current
        if let helper = self.helper,
           await helper.arm(store: self.store, owner: owner, generation: journal.generation)
        {
            return true
        }
        self.logger.error("The crash helper did not acknowledge the restored pause")
        return true
    }

    /// Settles a journal that turned up while this app knew of no pause: its folder came back after its agents were
    /// resumed from memory, or another copy of the app paused. Sends nothing. Called under the transaction lock.
    ///
    /// True when it was cleared, because none of its processes is stopped. Otherwise it is shown as a pause, so that
    /// Resume is offered. Its end is not shown and not kept: whoever stopped them since, only the user resumes them.
    private func settleFound(_ found: PauseJournal, bootID: String) -> Bool {
        let lookup = self.inspector.processLookup
        let mayBeStopped = found.bootID == bootID ? found.processes.filter { entry in
            switch lookup.liveness(entry.identity, uid: getuid()) {
            case let .alive(process): process.isStopped
            case .gone: false
            case .unknown: true
            }
        } : []
        guard !mayBeStopped.isEmpty else {
            self.store.clear()
            self.logger.info("Cleared a pause journal that came back; none of its processes is stopped")
            return true
        }
        let leaders = mayBeStopped.count { $0.role == .leader }
        self.setState(.paused(since: found.since, resumesAt: nil, agentCount: max(1, leaders)))
        return false
    }

    /// Clears the journal under the transaction lock if it still holds `generation`.
    private func clearIfStill(_ generation: String) -> Bool {
        guard let lock = self.store.lockTransaction(timeout: 2).lock else { return false }
        defer { lock.release() }
        switch self.store.readJournal() {
        case let .journal(current) where current.generation == generation:
            self.store.clear()
            return true
        case .absent:
            return true
        default:
            return false
        }
    }

    private func setState(_ state: AgentPauseState) {
        if case .failed = state {} else { self.failureHasJournal = false }
        guard state != self.state else { return }
        self.state = state
        self.stateObserver?(state)
    }

    private func setFailed(_ failure: AgentPauseFailure, journal: Bool) {
        self.setState(.failed(message: failure.rawValue))
        self.failureHasJournal = journal
    }

    private func scheduleDeadline(_ journal: PauseJournal?) {
        self.deadlineTask?.cancel()
        self.deadlineTask = nil
        if let observer = self.wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            self.wakeObserver = nil
        }
        guard let journal, let deadline = journal.deadlineBootSeconds else { return }
        let generation = journal.generation
        let clock = self.clock
        // Already past when a resume could not finish: try again in a while, not at once.
        let isRetry = self.isFailed && deadline <= clock.bootSeconds()
        self.deadlineTask = Task { [weak self] in
            if isRetry { await clock.sleep(seconds: Self.deadlineCheckInterval) }
            while !Task.isCancelled {
                let remaining = deadline - clock.bootSeconds()
                if remaining <= 0 {
                    await self?.deadlineReached(generation)
                    return
                }
                await clock.sleep(seconds: min(remaining, Self.deadlineCheckInterval))
            }
        }
        // The waiting task's timer pauses while the Mac sleeps; check the boot clock as soon as it wakes.
        self.wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil)
        { [weak self] _ in
            Task { await self?.checkDeadline() }
        }
    }

    private func checkDeadline() async {
        guard let journal = self.currentJournal(), let deadline = journal.deadlineBootSeconds,
              self.clock.bootSeconds() >= deadline
        else { return }
        await self.deadlineReached(journal.generation)
    }

    /// The journal on disk, or this app's copy of it when the file is missing or damaged.
    private func currentJournal() -> PauseJournal? {
        if case let .journal(journal) = self.store.readJournal() { return journal }
        return self.remembered
    }

    /// Resumes when the journal still describes the timed pause that scheduled this deadline.
    private func deadlineReached(_ generation: String) async {
        guard let journal = self.currentJournal(), journal.generation == generation,
              let deadline = journal.deadlineBootSeconds, self.clock.bootSeconds() >= deadline
        else { return }
        self.logger.info("A timed pause ended")
        _ = await self.resume()
    }
}

// MARK: - Crash helper launcher

/// Starts the bundled helper in its own session and waits for its acknowledgement.
struct BundledPauseHelperLauncher: AgentPauseHelperLaunching {
    let executable: URL
    var timeout: TimeInterval = 5

    func arm(store: PauseJournalStore, owner: ProcessIdentity, generation: String) async -> Bool {
        guard Self.isTrustedExecutable(self.executable) else { return false }
        let lookup = LiveProcessLookup()
        let deadline = Date().addingTimeInterval(self.timeout)
        var spawned = 0
        while Date() < deadline {
            let running = store.isHelperRunning()
            if running == true, let ack = store.readAcknowledgement(), ack.generation == generation,
               ack.owner == owner, lookup.isAlive(ack.helper, uid: getuid())
            {
                return true
            }
            // No helper (or one that just exited): start one. A running helper picks the new generation up itself.
            if running == false, spawned < 3 {
                if self.spawn(store: store, owner: owner, generation: generation) { spawned += 1 }
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }

    /// A regular file (not a symlink) owned by this user or root, executable, and not writable by anyone else.
    static func isTrustedExecutable(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return false }
        return (info.st_uid == getuid() || info.st_uid == 0) && info.st_mode & 0o022 == 0
            && info.st_mode & 0o100 != 0
    }

    private func spawn(store: PauseJournalStore, owner: ProcessIdentity, generation: String) -> Bool {
        var arguments = [
            self.executable.path, "--watch", String(owner.pid), "--owner-start", String(owner.startTime),
            "--generation", generation,
        ]
        // A minimal environment: nothing from the user's shell reaches the helper.
        var environment = ["PATH=/usr/bin:/bin"]
        if store.directory.standardizedFileURL != PauseJournalStore.defaultDirectory().standardizedFileURL {
            arguments += ["--journal-dir", store.directory.path]
            environment.append("TOKENBAR_PAUSE_TEST_DIRECTORY=1")
        }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return false }
        defer { posix_spawnattr_destroy(&attributes) }
        // Its own session, so it outlives Token Bar; no inherited descriptors beyond /dev/null.
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0
        else { return false }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return false }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0) == 0
        else { return false }

        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup($0) } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, self.executable.path, &actions, &attributes, &argv, &envp)
        guard result == 0 else {
            Logger(subsystem: TokenBarProduct.logSubsystem, category: "agent-pause")
                .error("Could not start the pause helper (error \(result))")
            return false
        }
        HelperReaper.shared.reap(pid)
        return true
    }
}

/// Collects the helper's exit status so it never lingers as a zombie while Token Bar runs.
private final class HelperReaper: @unchecked Sendable {
    static let shared = HelperReaper()
    private let lock = NSLock()
    private var sources: [pid_t: any DispatchSourceProcess] = [:]

    func reap(_ pid: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            var status: Int32 = 0
            waitpid(pid, &status, WNOHANG)
            self?.lock.withLock { self?.sources[pid]?.cancel(); self?.sources[pid] = nil }
        }
        self.lock.withLock { self.sources[pid] = source }
        source.resume()
        // It may have exited before the source was armed.
        var status: Int32 = 0
        if waitpid(pid, &status, WNOHANG) == pid {
            self.lock.withLock { self.sources[pid]?.cancel(); self.sources[pid] = nil }
        }
    }
}
