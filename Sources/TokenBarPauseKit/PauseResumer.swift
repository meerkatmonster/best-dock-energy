import Darwin
import Foundation

// MARK: - Resume

/// What a resume did.
public struct PauseResumeReport: Sendable, Equatable {
    /// Processes sent SIGCONT.
    public var resumed: Int
    /// Processes positively gone, reused, or never actually stopped by the pause (never signalled).
    public var gone: Int
    /// Processes that could not be resumed or whose state could not be determined. They stay in the journal so a
    /// retry can finish the job.
    public var kept: [PausedProcess]
    /// True when the current boot could not be determined, so nothing was signalled or discarded.
    public var bootUnavailable: Bool

    public init(resumed: Int = 0, gone: Int = 0, kept: [PausedProcess] = [], bootUnavailable: Bool = false) {
        self.resumed = resumed
        self.gone = gone
        self.kept = kept
        self.bootUnavailable = bootUnavailable
    }

    public var isComplete: Bool {
        self.kept.isEmpty && !self.bootUnavailable
    }
}

public enum PauseResumer {
    /// Resumes what `journal` recorded, deepest first, signalling each process by identity.
    ///
    /// - A `stopped` entry (SIGSTOP was delivered to exactly that process) is resumed if it still exists.
    /// - A `pending` entry (recorded, but a crash may have come before its SIGSTOP) is resumed only if it is stopped
    ///   now. If someone else stopped it in that window it is resumed too: that ambiguity cannot be resolved.
    /// - Processes the pause found already stopped are never recorded, so they are never resumed.
    /// - A journal from a positively different boot resumes nothing: none of its processes can exist.
    /// - When the boot or a process cannot be looked up, nothing is concluded: the entry is kept for a retry.
    public static func resume(
        _ journal: PauseJournal,
        boot: BootSession,
        uid: UInt32 = getuid(),
        lookup: some ProcessLookup,
        signals: some PauseSignalSending)
        -> PauseResumeReport
    {
        var report = PauseResumeReport()
        switch boot.matches(journal.bootID) {
        case nil:
            report.kept = journal.processes
            report.bootUnavailable = true
            return report
        case false?:
            report.gone = journal.processes.count
            return report
        case true?:
            break
        }
        let ordered = journal.processes.enumerated()
            .sorted { lhs, rhs in
                lhs.element.depth != rhs.element.depth ? lhs.element.depth > rhs.element.depth : lhs.offset > rhs.offset
            }
            .map(\.element)
        var kept: [PausedProcess] = []
        for entry in ordered {
            let outcome = GuardedSignal.send(
                .resume,
                to: entry.identity,
                parent: nil,
                uid: uid,
                lookup: lookup,
                signals: signals,
                accept: { process in entry.state == .stopped || process.isStopped })
            switch outcome {
            case .sent: report.resumed += 1
            case .gone, .mismatch: report.gone += 1
            case .unavailable, .failed: kept.append(entry)
            }
        }
        // Keep the journal's own order for a retry.
        let keptSet = Set(kept.map(\.identity))
        report.kept = journal.processes.filter { keptSet.contains($0.identity) }
        return report
    }
}

// MARK: - Recovery transaction

public enum PauseRecoveryResult: Sendable, Equatable {
    /// Resumed; the journal was cleared when the report is complete, otherwise it keeps only what is left.
    case resumed(PauseResumeReport)
    case noJournal
    /// Another resume, pause or takeover holds the transaction lock; try again later.
    case busy
    /// The journal cannot be read. Nothing was signalled or removed.
    case unreadable
    /// The journal no longer describes the pause the caller decided about (`shouldProceed` declined it).
    case superseded
    /// The pause files or lock cannot be used safely.
    case unavailable
}

public enum PauseRecovery {
    /// Resumes the journal in `store` as one transaction: under the transaction lock it re-reads the journal and the
    /// owner record, asks `shouldProceed` whether to go ahead with exactly that state, resumes, then clears the
    /// journal (when complete) or rewrites it with what is left.
    ///
    /// `remembered` is the caller's own copy of the pause it guards, used only when the journal is missing or cannot be
    /// read (see ``resumeMissing(_:store:lockTimeout:boot:uid:lookup:signals:)``).
    public static func resume(
        store: PauseJournalStore,
        lockTimeout: TimeInterval = 10,
        boot: BootSession,
        uid: UInt32 = getuid(),
        lookup: some ProcessLookup,
        signals: some PauseSignalSending,
        remembered: PauseJournal? = nil,
        shouldProceed: (PauseJournal, PauseOwnerRecord?) -> Bool = { _, _ in true })
        -> PauseRecoveryResult
    {
        let lock: PauseLock
        switch store.lockTransaction(timeout: lockTimeout) {
        case let .acquired(held): lock = held
        case .busy: return .busy
        case .unavailable: return .unavailable
        }
        defer { lock.release() }
        let owner = store.readOwner()
        let journal: PauseJournal
        let result = store.readJournal()
        if case let .journal(read) = result {
            journal = read
        } else {
            let isMissing = result == .absent
            guard let remembered, remembered.isStill(owner) else { return isMissing ? .noJournal : .unreadable }
            guard shouldProceed(remembered, owner) else { return .superseded }
            let report = PauseResumer.resumeLost(remembered, boot: boot, uid: uid, lookup: lookup, signals: signals)
            if isMissing { return report.didNothing ? .noJournal : .resumed(report) }
            if report.isComplete { store.clear() }
            return .resumed(report)
        }
        guard shouldProceed(journal, owner) else { return .superseded }
        let report = PauseResumer.resume(journal, boot: boot, uid: uid, lookup: lookup, signals: signals)
        if report.isComplete {
            store.clear()
        } else if report.kept != journal.processes {
            var remaining = journal
            remaining.processes = report.kept
            try? store.writeJournal(remaining)
        }
        return .resumed(report)
    }

    /// Resumes a pause whose journal disappeared, from the caller's copy of it. Without this its agents would stay
    /// frozen with nothing left to say so.
    ///
    /// The usual reason for a missing journal is that everything was resumed: then none of its processes is stopped,
    /// nothing is sent and the answer is `noJournal`. Any journal that exists now is `superseded`: a pause on disk is
    /// never resumed from here. A missing journal is not written again; the caller keeps its copy for a retry.
    public static func resumeMissing(
        _ remembered: PauseJournal,
        store: PauseJournalStore,
        lockTimeout: TimeInterval = 1,
        boot: BootSession,
        uid: UInt32 = getuid(),
        lookup: some ProcessLookup,
        signals: some PauseSignalSending)
        -> PauseRecoveryResult
    {
        guard remembered.mayHoldFrozenProcesses(boot: boot, uid: uid, lookup: lookup) else { return .noJournal }
        let lock: PauseLock
        switch store.lockTransaction(timeout: lockTimeout) {
        case let .acquired(held): lock = held
        case .busy: return .busy
        case .unavailable: return .unavailable
        }
        defer { lock.release() }
        guard store.readJournal() == .absent, remembered.isStill(store.readOwner()) else { return .superseded }
        let report = PauseResumer.resumeLost(remembered, boot: boot, uid: uid, lookup: lookup, signals: signals)
        return report.didNothing ? .noJournal : .resumed(report)
    }
}

// MARK: - A pause remembered in memory

extension PauseResumer {
    /// Resumes only what this pause is known to have stopped itself, that is still the same process, and that is
    /// stopped now. Entries that must be retried come back as they were.
    static func resumeLost(
        _ remembered: PauseJournal,
        boot: BootSession,
        uid: UInt32,
        lookup: some ProcessLookup,
        signals: some PauseSignalSending)
        -> PauseResumeReport
    {
        var lost = remembered
        // A pending entry is resumed only if it is stopped now, which is the rule wanted here.
        lost.processes = remembered.stoppedByThisPause.map { $0.with(.pending) }
        var report = self.resume(lost, boot: boot, uid: uid, lookup: lookup, signals: signals)
        report.kept = report.kept.map { $0.with(.stopped) }
        return report
    }
}

extension PauseResumeReport {
    var didNothing: Bool {
        self.resumed == 0 && self.isComplete
    }
}

extension PausedProcess {
    func with(_ state: State) -> Self {
        var copy = self
        copy.state = state
        return copy
    }
}

extension PauseJournal {
    var stoppedByThisPause: [PausedProcess] {
        self.processes.filter { $0.state == .stopped }
    }

    /// False when the owner record on disk names another pause: the files are then about that one.
    func isStill(_ owner: PauseOwnerRecord?) -> Bool {
        owner.map { $0.generation == self.generation } ?? true
    }

    /// Whether any process this pause stopped is frozen now, or might be. False once everything was resumed.
    public func mayHoldFrozenProcesses(
        boot: BootSession,
        uid: UInt32 = getuid(),
        lookup: some ProcessLookup)
        -> Bool
    {
        guard boot.matches(self.bootID) != false else { return false }
        return self.stoppedByThisPause.contains { process in
            switch lookup.liveness(process.identity, uid: uid) {
            case let .alive(found): found.isStopped
            case .gone: false
            case .unknown: true
            }
        }
    }
}

/// The pause a crash helper guards, as it last read it. It stands in for files that can no longer be read, so the
/// helper keeps its promise with the same rules (the owner, Keep Paused, the deadline) instead of giving up.
public struct PauseMemory: Sendable, Equatable {
    public private(set) var journal: PauseJournal
    public private(set) var owner: PauseOwnerRecord?
    /// True while the journal on disk cannot be read and this copy is used instead.
    public private(set) var isStandingIn = false

    public init(journal: PauseJournal, owner: PauseOwnerRecord?) {
        self.journal = journal
        self.owner = owner
    }

    /// Notes what was just read and says what to go by.
    public mutating func reading(
        journal: PauseJournalReadResult,
        owner: PauseOwnerRecord?)
        -> (journal: PauseHelperWatch.JournalStatus, owner: PauseOwnerRecord?)
    {
        self.isStandingIn = false
        switch journal {
        case let .journal(read):
            self.journal = read
            // Kept across a damaged record of the same pause.
            if owner != nil || self.owner?.generation != read.generation { self.owner = owner }
            return (.present(generation: read.generation, deadline: read.deadlineBootSeconds), owner)
        case .absent:
            return (.absent, owner)
        case .unreadable:
            guard self.journal.isStill(owner) else { return (.unreadable, owner) }
            self.isStandingIn = true
            return (
                .present(generation: self.journal.generation, deadline: self.journal.deadlineBootSeconds),
                owner ?? self.owner)
        }
    }
}
