import Darwin
import Foundation
import Testing
import TokenBarPauseKit
@testable import TokenBarDock

struct AgentPauseEngineTests {
    static func withStore(_ name: String, _ body: (PauseJournalStore) async throws -> Void) async rethrows {
        let directory = pauseTestDirectory(name)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(PauseJournalStore(directory: directory))
    }

    static func journal(_ store: PauseJournalStore) -> PauseJournal? {
        if case let .journal(journal) = store.readJournal() { return journal }
        return nil
    }

    /// Resume order for the fixture: deepest first, the shell (301) after its agent, leaders last.
    static let fullResumeOrder: [Int32] = [205, 303, 204, 302, 203, 301, 201]

    // MARK: Plan

    @Test
    func `the plan measures CPU and memory per tree without signalling`() async {
        await Self.withStore("plan") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            let clock = FakeClock()
            // During the one-second measurement the compiler uses 1.5 cores and the codex agent 0.25.
            clock.duringSleep = { _ in
                fixture.table.addCPU(205, nanoseconds: 1_500_000_000)
                fixture.table.addCPU(302, nanoseconds: 250_000_000)
            }
            let engine = fixture.engine(store: store, signals: signals, clock: clock)
            let plan = await engine.plan()

            #expect(signals.sent.isEmpty)
            #expect(plan.targets.count == 2)
            let chat = plan.targets[0]
            #expect(chat.kind == .claude)
            #expect(chat.workspaceName == "Alpha")
            #expect(!chat.isTerminalAgent)
            #expect(chat.processCount == 4)
            #expect(abs(chat.cpuPercent - 150) < 0.001)
            #expect(chat.residentBytes == 3110)
            let terminal = plan.targets[1]
            #expect(terminal.kind == .codex)
            #expect(terminal.isTerminalAgent)
            #expect(terminal.workspaceName == nil)
            #expect(abs(terminal.cpuPercent - 25) < 0.001)
            #expect(abs(plan.totalCPUPercent - 175) < 0.001)
            // Only the codex agent's own process was busy, so only it looks mid-turn.
            #expect(chat.leaderCPUPercent == 0)
            #expect(!chat.isMidTurn)
            #expect(abs(terminal.leaderCPUPercent - 25) < 0.001)
            #expect(terminal.isMidTurn)
            #expect(plan.midTurnCount == 1)
            #expect(store.readJournal() == .absent)
        }
    }

    // MARK: Pause and resume

    @Test
    func `pausing stops top-down and resuming goes deepest first with the shell after its agent`() async throws {
        try await Self.withStore("order") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            let engine = fixture.engine(store: store, signals: signals)
            let plan = await engine.plan()

            let state = try await engine.pause(plan, duration: .untilResumed)
            #expect(state == .paused(since: Date(timeIntervalSince1970: 1_800_000_001), resumesAt: nil, agentCount: 2))
            #expect(signals.stops == [201, 203, 204, 205, 301, 302, 303])
            #expect(fixture.table.stoppedPIDs == [201, 203, 204, 205, 301, 302, 303])

            let journal = try #require(Self.journal(store))
            #expect(journal.agentCount == 2)
            #expect(journal.resumesAt == nil)
            #expect(journal.durationSeconds == nil)
            #expect(journal.processes.map(\.pid) == [201, 203, 204, 205, 301, 302, 303])
            #expect(journal.processes.allSatisfy { $0.state == .stopped && $0.bootID == OrcaFixture.bootID })
            #expect(store.readOwner() == PauseOwnerRecord(
                pid: 99999,
                startTime: 42,
                generation: journal.generation,
                keepPaused: false))

            let resumed = await engine.resume()
            #expect(resumed == .running)
            #expect(signals.resumes == Self.fullResumeOrder)
            #expect(fixture.table.stoppedPIDs.isEmpty)
            #expect(store.readJournal() == .absent)
            #expect(store.readOwner() == nil)
        }
    }

    // MARK: Finding 2: the crash helper must be armed first

    @Test
    func `the helper is armed for this generation before any stop`() async throws {
        try await Self.withStore("armed") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            let helper = RecordingHelperLauncher()
            let engine = fixture.engine(store: store, signals: signals, helper: helper)
            _ = try await engine.pause(engine.plan(), duration: .untilResumed)

            let armed = try #require(helper.armed.first)
            #expect(helper.launches == 1)
            guard case let .journal(journal) = armed.journal else {
                Issue.record("The journal must exist when the helper is armed")
                return
            }
            #expect(journal.generation == armed.generation)
            #expect(journal.processes.isEmpty)
            #expect(armed.owner?.generation == armed.generation)
            #expect(armed.owner?.identity == ProcessIdentity(pid: 99999, startTime: 42))
            #expect(Self.journal(store)?.generation == armed.generation)
        }
    }

    @Test
    func `without an acknowledged helper nothing is stopped`() async throws {
        try await Self.withStore("no-helper") { store in
            for helper in [RecordingHelperLauncher(acknowledges: false), nil] {
                let fixture = OrcaFixture.make()
                let signals = RecordingSignals(table: fixture.table)
                let engine = fixture.engine(store: store, signals: signals, helper: helper)
                let plan = await engine.plan()
                await #expect(throws: AgentPauseError.recoveryUnavailable) {
                    try await engine.pause(plan, duration: .untilResumed)
                }
                #expect(signals.sent.isEmpty)
                #expect(store.readJournal() == .absent)
                #expect(store.readOwner() == nil)
                #expect(await engine.currentState() == .running)
            }
        }
    }

    @Test
    func `a missing or untrusted helper binary is refused before spawning`() throws {
        let directory = pauseTestDirectory("helper-binary")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let missing = directory.appendingPathComponent("missing")
        #expect(!BundledPauseHelperLauncher.isTrustedExecutable(missing))

        let binary = directory.appendingPathComponent("helper")
        try Data("#!/bin/sh\n".utf8).write(to: binary)
        chmod(binary.path, 0o777)
        #expect(!BundledPauseHelperLauncher.isTrustedExecutable(binary))
        chmod(binary.path, 0o644)
        #expect(!BundledPauseHelperLauncher.isTrustedExecutable(binary))
        chmod(binary.path, 0o755)
        #expect(BundledPauseHelperLauncher.isTrustedExecutable(binary))

        let link = directory.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: binary)
        #expect(!BundledPauseHelperLauncher.isTrustedExecutable(link))
    }

    @Test
    func `a real launcher without a helper binary refuses to arm`() async {
        let directory = pauseTestDirectory("launcher")
        defer { try? FileManager.default.removeItem(at: directory) }
        let launcher = BundledPauseHelperLauncher(executable: directory.appendingPathComponent("none"), timeout: 0.2)
        let armed = await launcher.arm(
            store: PauseJournalStore(directory: directory),
            owner: ProcessIdentity(pid: getpid(), startTime: 1),
            generation: "g")
        #expect(!armed)
    }

    // MARK: Finding 3: one owner, one transaction

    @Test
    func `a pause or resume waits for the transaction lock and reports busy`() async throws {
        try await Self.withStore("busy") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            let engine = fixture.engine(store: store, signals: signals)
            let plan = await engine.plan()
            // Another process (a helper resuming, a second Token Bar) holds the lock.
            let held = try #require(store.lockTransaction(timeout: 0).lock)
            await #expect(throws: AgentPauseError.busy) {
                try await engine.pause(plan, duration: .untilResumed)
            }
            #expect(signals.sent.isEmpty)
            held.release()
            _ = try await engine.pause(plan, duration: .untilResumed)

            let again = try #require(store.lockTransaction(timeout: 0).lock)
            let state = await engine.resume()
            guard case .failed = state else {
                Issue.record("Expected a failure while the lock is held, got \(state)")
                return
            }
            #expect(signals.resumes.isEmpty)
            #expect(Self.journal(store) != nil)
            again.release()
            #expect(await engine.resume() == .running)
        }
    }

    @Test
    func `a second Token Bar cannot start another pause or take over a live owner`() async throws {
        try await Self.withStore("second") { store in
            let fixture = OrcaFixture.make()
            let first = fixture.engine(store: store, signals: RecordingSignals(table: fixture.table))
            _ = try await first.pause(first.plan(), duration: .untilResumed)
            let generation = Self.journal(store)?.generation
            // Token Bar 99999 is alive, so a second instance only mirrors the pause.
            fixture.table.add(
                99999,
                parent: 1,
                path: "/Applications/Best Dock Energy.app/Contents/MacOS/CodexBar",
                start: 42)

            let signals = RecordingSignals(table: fixture.table)
            let second = fixture.engine(store: store, signals: signals, selfPID: 88888)
            #expect(await second.currentState().isPaused)
            await #expect(throws: AgentPauseError.alreadyPaused) {
                try await second.pause(AgentPausePlan(targets: [], takenAt: Date()), duration: .untilResumed)
            }
            #expect(signals.stops.isEmpty)
            #expect(store.readOwner()?.pid == 99999)
            #expect(Self.journal(store)?.generation == generation)
        }
    }

    @Test
    func `each batch is journaled as pending before its stops and committed as stopped`() async throws {
        try await Self.withStore("pending") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            let states = LockedStrings()
            signals.afterStop = { pid in
                let entry = Self.journal(store)?.processes.first { $0.pid == pid }
                states.append("\(pid):\(entry?.state.rawValue ?? "missing")")
            }
            let engine = fixture.engine(store: store, signals: signals)
            _ = try await engine.pause(engine.plan(), duration: .untilResumed)
            #expect(states.values == ["201", "203", "204", "205", "301", "302", "303"].map { "\($0):pending" })
            #expect(Self.journal(store)?.processes.allSatisfy { $0.state == .stopped } == true)
        }
    }

    // MARK: Finding 4: resume only what this feature stopped

    @Test
    func `a process someone else already stopped is neither paused nor resumed`() async throws {
        try await Self.withStore("pre-stopped") { store in
            let fixture = OrcaFixture.make()
            // The user stopped the build with job control before pausing.
            fixture.table.setStopped(204, true)
            let signals = RecordingSignals(table: fixture.table)
            let engine = fixture.engine(store: store, signals: signals)
            _ = try await engine.pause(engine.plan(), duration: .untilResumed)
            #expect(!signals.stops.contains(204))
            #expect(signals.stops.contains(205))
            #expect(Self.journal(store)?.processes.contains { $0.pid == 204 } == false)
            _ = await engine.resume()
            #expect(!signals.resumes.contains(204))
            #expect(fixture.table.stoppedPIDs == [204])
        }
    }

    @Test
    func `a failed stop is never recorded and never resumed`() async throws {
        try await Self.withStore("failed-stop") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            signals.failures[303] = EPERM
            let engine = fixture.engine(store: store, signals: signals)
            let state = try await engine.pause(engine.plan(), duration: .untilResumed)
            guard case let .failed(message) = state else {
                Issue.record("Expected a failure, got \(state)")
                return
            }
            #expect(message == "Some agents could not be paused. Resume restarts the ones that were.")
            #expect(Self.journal(store)?.processes.map(\.pid) == [201, 203, 204, 205, 301, 302])
            signals.failures = [:]
            #expect(await engine.resume() == .running)
            #expect(signals.resumes == [205, 204, 302, 203, 301, 201])
            #expect(store.readJournal() == .absent)
        }
    }

    @Test
    func `forks are caught, and a tree that never settles is not over-recorded`() async throws {
        try await Self.withStore("forks") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            let next = LockedCounter(start: 1000)
            // Each time the compiler or one of its new children is stopped, another child has just been forked.
            signals.afterStop = { pid in
                guard pid == 205 || pid > 1000 else { return }
                fixture.table.add(Int32(next.increment()), parent: 205, path: "/usr/bin/swift-plugin-server")
            }
            let engine = fixture.engine(store: store, signals: signals)
            let state = try await engine.pause(engine.plan(), duration: .untilResumed)
            guard case .failed = state else {
                Issue.record("A tree that keeps forking must be reported incomplete")
                return
            }
            let journal = try #require(Self.journal(store))
            let recorded = Set(journal.processes.map(\.pid))
            // Everything recorded was stopped, and everything stopped was recorded.
            #expect(recorded == Set(signals.stops))
            #expect(journal.processes.allSatisfy { $0.state == .stopped })
            #expect(signals.stops.count == 7 + AgentPauseEngine.maximumRounds - 1)
            _ = await engine.resume()
            #expect(Set(signals.resumes) == recorded)
        }
    }

    // MARK: Finding 5: unknown is never treated as gone

    @Test
    func `a failed lookup at resume keeps the entry for a retry`() async throws {
        try await Self.withStore("lookup-resume") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            let engine = fixture.engine(store: store, signals: signals)
            _ = try await engine.pause(engine.plan(), duration: .untilResumed)
            fixture.table.setUnavailable(204)
            guard case .failed = await engine.resume() else {
                Issue.record("Expected a failure")
                return
            }
            #expect(Self.journal(store)?.processes.map(\.pid) == [204])
            fixture.table.setUnavailable(204, false)
            #expect(await engine.resume() == .running)
            #expect(fixture.table.stoppedPIDs.isEmpty)
        }
    }

    @Test
    func `an unknown boot keeps the journal and signals nothing`() async throws {
        try await Self.withStore("boot-unknown") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            let first = fixture.engine(store: store, signals: signals)
            _ = try await first.pause(first.plan(), duration: .untilResumed)
            let stops = signals.stops.count

            let relaunched = fixture.engine(store: store, signals: signals, boot: .unavailable, selfPID: 88888)
            #expect(await relaunched.currentState().isPaused)
            guard case .failed = await relaunched.resume() else {
                Issue.record("Expected a failure")
                return
            }
            #expect(signals.resumes.isEmpty)
            #expect(Self.journal(store)?.processes.count == stops)
        }
    }

    @Test
    func `a journal from another boot is cleared at launch`() async throws {
        try await Self.withStore("stale-boot") { store in
            let fixture = OrcaFixture.make()
            try store.writeJournal(PauseJournal(
                bootID: "an-earlier-boot",
                since: Date(timeIntervalSince1970: 1_700_000_000),
                resumesAt: nil,
                agentCount: 1,
                processes: [PausedProcess(pid: 201, startTime: 1, role: .leader, bootID: "an-earlier-boot")]))
            let signals = RecordingSignals(table: fixture.table)
            let engine = fixture.engine(store: store, signals: signals)
            #expect(await engine.currentState() == .running)
            #expect(store.readJournal() == .absent)
            #expect(signals.sent.isEmpty)
        }
    }

    @Test
    func `a journal is cleared at launch only when every process is positively gone`() async throws {
        try await Self.withStore("all-gone") { store in
            let fixture = OrcaFixture.make()
            try store.writeJournal(PauseJournal(
                bootID: OrcaFixture.bootID,
                since: Date(),
                resumesAt: nil,
                agentCount: 1,
                processes: [PausedProcess(pid: 201, startTime: 5, role: .leader, bootID: OrcaFixture.bootID)]))
            fixture.table.setUnavailable(201)
            let unsure = fixture.engine(store: store, signals: RecordingSignals(table: fixture.table))
            #expect(await unsure.currentState().isPaused)
            #expect(Self.journal(store) != nil)

            fixture.table.setUnavailable(201, false)
            let sure = fixture.engine(store: store, signals: RecordingSignals(table: fixture.table))
            #expect(await sure.currentState() == .running)
            #expect(store.readJournal() == .absent)
        }
    }

    /// A restart ends every process; it resumes none.
    @Test
    func `the text about an unreadable record promises nothing of a restart`() {
        let text = AgentPauseFailure.unreadable.rawValue
        #expect(text.hasSuffix("Restarting the Mac ends them, and unfinished work in them is lost."))
        #expect(DockAgentsText.catalog[AgentPauseFailure.unreadable.stringKey] == text)
    }

    @Test
    func `an unreadable journal stays failed and is never discarded`() async throws {
        try await Self.withStore("unreadable") { store in
            try store.prepareDirectory()
            let fd = open(store.journalURL.path, O_WRONLY | O_CREAT, 0o600)
            _ = write(fd, "{ not json", 10)
            close(fd)
            let fixture = OrcaFixture.make()
            let engine = fixture.engine(store: store, signals: RecordingSignals(table: fixture.table))
            #expect(await engine.currentState() == .failed(message: AgentPauseFailure.unreadable.rawValue))
            #expect(await engine.resume() == .failed(message: AgentPauseFailure.unreadable.rawValue))
            #expect(FileManager.default.fileExists(atPath: store.journalURL.path))
            await #expect(throws: AgentPauseError.alreadyPaused) {
                try await engine.pause(AgentPausePlan(targets: [], takenAt: Date()), duration: .untilResumed)
            }
        }
    }

    @Test
    func `a failed lookup at stop time is not a stop`() async throws {
        try await Self.withStore("lookup-stop") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            let engine = fixture.engine(store: store, signals: signals)
            let plan = await engine.plan()
            fixture.table.setUnavailable(204)
            guard case .failed = try await engine.pause(plan, duration: .untilResumed) else {
                Issue.record("Expected an incomplete pause")
                return
            }
            // 204 was not signalled, and its child was left alone with it.
            #expect(!signals.stops.contains(204))
            #expect(!signals.stops.contains(205))
        }
    }

    // MARK: Finding 6: membership is checked again at stop time

    @Test
    func `a process that left the tree before its stop is not stopped`() async throws {
        try await Self.withStore("reparented") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            // Just after the build stops, its child is orphaned to launchd.
            signals.afterStop = { pid in if pid == 204 { fixture.table.reparent(205, to: 1) } }
            let engine = fixture.engine(store: store, signals: signals)
            _ = try await engine.pause(engine.plan(), duration: .untilResumed)
            #expect(!signals.stops.contains(205))
            #expect(Self.journal(store)?.processes.contains { $0.pid == 205 } == false)
        }
    }

    @Test
    func `a process that exec'd into an excluded bundle is not stopped, nor its children`() async throws {
        try await Self.withStore("exec") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            signals.afterStop = { pid in if pid == 203 { fixture.table.setPath(204, OrcaFixture.providerExec) } }
            let engine = fixture.engine(store: store, signals: signals)
            _ = try await engine.pause(engine.plan(), duration: .untilResumed)
            #expect(signals.stops == [201, 203, 301, 302, 303])
        }
    }

    @Test
    func `a leader that fails verification at stop time is not paused`() async throws {
        try await Self.withStore("reverify") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            let base = fixture.finder()
            let table = fixture.table
            let finder = FixedLeaderFinder(
                pick: { snapshot in base.leaders(in: snapshot, inspector: table) },
                verify: { $0.leader.pid != 201 })
            let engine = AgentPauseEngine(
                store: store,
                inspector: fixture.table,
                finder: finder,
                signals: signals,
                clock: FakeClock(),
                helper: RecordingHelperLauncher(),
                boot: { .id(OrcaFixture.bootID) },
                measureInterval: 0,
                ownIdentity: ProcessIdentity(pid: 99999, startTime: 42),
                selfPID: 99999)
            let state = try await engine.pause(engine.plan(), duration: .untilResumed)
            #expect(state == .paused(since: Date(timeIntervalSince1970: 1_800_000_000), resumesAt: nil, agentCount: 1))
            #expect(signals.stops == [301, 302, 303])
        }
    }

    @Test
    func `a terminal agent that exits mid-pause releases its shell`() async throws {
        try await Self.withStore("leader-exit") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            signals.afterStop = { pid in if pid == 301 { fixture.table.remove(302) } }
            let engine = fixture.engine(store: store, signals: signals)
            let state = try await engine.pause(engine.plan(), duration: .untilResumed)
            #expect(state.isPaused)
            // The shell was stopped first, then its agent was gone: the shell is resumed at once.
            #expect(signals.stops == [201, 203, 204, 205, 301])
            #expect(signals.resumes == [301])
            #expect(!fixture.table.stoppedPIDs.contains(301))
            #expect(Self.journal(store)?.processes.map(\.pid) == [201, 203, 204, 205])
        }
    }

    @Test(arguments: [true, false])
    func `a shell that could not be released stays on record until it is`(_ withAnotherAgent: Bool) async throws {
        try await Self.withStore("undo-stuck") { store in
            var fixture = OrcaFixture.makeListingLogin()
            if !withAnotherAgent { fixture.trusted[201] = nil }
            let table = fixture.table
            let signals = RecordingSignals(table: table)
            // The agent exits just after its shell was stopped, and the shell cannot be resumed either.
            signals.afterStop = { [weak signals] pid in
                guard pid == 301 else { return }
                table.remove(302)
                signals?.failures[301] = EPERM
            }
            let engine = fixture.engine(store: store, signals: signals)
            let state = try await engine.pause(engine.plan(), duration: .untilResumed)
            #expect(state == .failed(message: AgentPauseFailure.partialPause.rawValue))
            #expect(table.stoppedPIDs.contains(301))
            let entry = try #require(Self.journal(store)?.processes.first { $0.pid == 301 })
            #expect(entry.state == .stopped)
            #expect(Self.journal(store)?.processes.count == (withAnotherAgent ? 5 : 1))

            signals.failures = [:]
            #expect(await engine.resume() == .running)
            #expect(table.stoppedPIDs.isEmpty)
            #expect(store.readJournal() == .absent)
        }
    }

    @Test
    func `a stop the kernel never shows is reported as incomplete`() async throws {
        try await Self.withStore("unacknowledged") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            signals.ignoredStops = [205]
            let engine = fixture.engine(store: store, signals: signals)
            guard case .failed = try await engine.pause(engine.plan(), duration: .untilResumed) else {
                Issue.record("Expected an incomplete pause")
                return
            }
            // It is still recorded, so Resume sends it the CONT it is owed.
            #expect(Self.journal(store)?.processes.contains { $0.pid == 205 } == true)
        }
    }

    @Test
    func `a failed re-enumeration is reported as incomplete`() async throws {
        try await Self.withStore("enumeration") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            signals.afterStop = { pid in if pid == 303 { fixture.table.setListingFails(true) } }
            let engine = fixture.engine(store: store, signals: signals)
            guard case .failed = try await engine.pause(engine.plan(), duration: .untilResumed) else {
                Issue.record("Expected an incomplete pause")
                return
            }
            fixture.table.setListingFails(false)
            #expect(await engine.resume() == .running)
        }
    }

    // MARK: Finding 8: interactive shells

    @Test
    func `a background terminal agent is paused without its shell`() async throws {
        try await Self.withStore("background") { store in
            let fixture = OrcaFixture.makeListingLogin()
            // The user moved codex to the background and is using the shell for other work (process group 310).
            fixture.table.add(301, parent: 300, path: "/bin/zsh", foregroundGroup: 310)
            fixture.table.add(310, parent: 301, path: "/usr/bin/make", foregroundGroup: 310)
            fixture.table.add(
                302,
                parent: 301,
                path: "\(OrcaFixture.runtimes)/codex/1.0.0/bin/codex",
                foregroundGroup: 310)
            let signals = RecordingSignals(table: fixture.table)
            let engine = fixture.engine(store: store, signals: signals)
            let plan = await engine.plan()
            #expect(plan.targets.first { $0.isTerminalAgent }?.processCount == 2)
            _ = try await engine.pause(plan, duration: .untilResumed)
            #expect(!signals.stops.contains(301))
            #expect(!signals.stops.contains(310))
            #expect(signals.stops.contains(302))
        }
    }

    @Test
    func `a shell shared by two agents is stopped once and resumed after both`() async throws {
        try await Self.withStore("shared-shell") { store in
            var fixture = OrcaFixture.makeListingLogin()
            // A second, background claude in the same shell as the foreground codex.
            fixture.table.add(
                304,
                parent: 301,
                path: "\(OrcaFixture.runtimes)/claude/9.9.9/claude",
                foregroundGroup: 302)
            fixture.trust(304, [OrcaFixture.claudeRequirement])
            let signals = RecordingSignals(table: fixture.table)
            let engine = fixture.engine(store: store, signals: signals)
            _ = try await engine.pause(engine.plan(), duration: .untilResumed)
            #expect(signals.stops.count { $0 == 301 } == 1)
            #expect(signals.stops.contains(304))
            _ = await engine.resume()
            let resumes = signals.resumes
            let shell = try #require(resumes.firstIndex(of: 301))
            #expect(try #require(resumes.firstIndex(of: 302)) < shell)
            #expect(try #require(resumes.firstIndex(of: 304)) < shell)
        }
    }

    // MARK: Finding 18: timing on the boot clock

    @Test
    func `a timed pause resumes at its deadline`() async throws {
        try await Self.withStore("timed") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            let clock = FakeClock()
            let engine = fixture.engine(store: store, signals: signals, clock: clock)
            let plan = await engine.plan()
            let start = clock.bootSeconds()
            let state = try await engine.pause(plan, duration: .minutes(15))
            guard case let .paused(since, resumesAt, _) = state else {
                Issue.record("Expected paused")
                return
            }
            #expect(resumesAt == since.addingTimeInterval(15 * 60))
            #expect(Self.journal(store)?.deadlineBootSeconds == start + 15 * 60)
            // The deadline task runs on the fake clock, which advances as it sleeps.
            try await waitUntil { store.readJournal() == .absent }
            #expect(await engine.currentState() == .running)
            #expect(fixture.table.stoppedPIDs.isEmpty)
            #expect(clock.bootSeconds() >= start + 15 * 60)
        }
    }

    @Test
    func `changing the wall clock neither ends nor extends a timed pause`() async throws {
        try await Self.withStore("clock-change") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            let clock = SleepingClock()
            let engine = AgentPauseEngine(
                store: store,
                inspector: fixture.table,
                finder: fixture.finder(),
                signals: signals,
                clock: clock,
                helper: RecordingHelperLauncher(),
                boot: { .id(OrcaFixture.bootID) },
                measureInterval: 0,
                ownIdentity: ProcessIdentity(pid: 99999, startTime: 42),
                selfPID: 99999)
            _ = try await engine.pause(engine.plan(), duration: .minutes(45))

            // Three hours forward on the wall clock: still paused.
            clock.base.jumpWallClock(3 * 3600)
            try await Task.sleep(nanoseconds: 50_000_000)
            #expect(await engine.currentState().isPaused)
            // A day back, then 44 minutes of sleep: still paused.
            clock.base.jumpWallClock(-27 * 3600)
            clock.base.sleepSystem(44 * 60)
            try await Task.sleep(nanoseconds: 50_000_000)
            #expect(await engine.currentState().isPaused)
            // 45 minutes after it began, by the boot clock, it ends.
            clock.base.sleepSystem(60)
            try await waitUntil { store.readJournal() == .absent }
            #expect(fixture.table.stoppedPIDs.isEmpty)
        }
    }

    @Test
    func `an untimed pause never resumes on its own`() async throws {
        try await Self.withStore("untimed") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            let clock = FakeClock()
            let engine = fixture.engine(store: store, signals: signals, clock: clock)
            _ = try await engine.pause(engine.plan(), duration: .untilResumed)
            clock.sleepSystem(7 * 24 * 3600)
            for _ in 0..<50 {
                await Task.yield()
            }
            #expect(await engine.currentState().isPaused)
            #expect(signals.resumes.isEmpty)
        }
    }

    @Test
    func `a launch after the deadline resumes at once`() async throws {
        try await Self.withStore("late-launch") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            let first = fixture.engine(store: store, signals: signals)
            _ = try await first.pause(first.plan(), duration: .untilResumed)
            // Rewrite the journal as a timed pause whose deadline passed while Token Bar was not running.
            var journal = try #require(Self.journal(store))
            journal.startedBootSeconds = 100
            journal.durationSeconds = 60
            try store.writeJournal(journal)

            let relaunched = fixture.engine(store: store, signals: signals, selfPID: 88888)
            _ = await relaunched.currentState()
            try await waitUntil { store.readJournal() == .absent }
            #expect(fixture.table.stoppedPIDs.isEmpty)
        }
    }

    // MARK: Launch and quitting

    @Test
    func `a launch restores the paused state and takes over the journal`() async throws {
        try await Self.withStore("restore") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            let first = fixture.engine(store: store, signals: signals)
            _ = try await first.pause(first.plan(), duration: .untilResumed)
            #expect(await first.keepPausedForQuit())
            let generation = try #require(Self.journal(store)?.generation)
            #expect(store.readOwner() == PauseOwnerRecord(
                pid: 99999,
                startTime: 42,
                generation: generation,
                keepPaused: true))

            // The chat agent's compiler exits while Token Bar is away.
            fixture.table.remove(205)
            let helper = RecordingHelperLauncher()
            let second = fixture.engine(store: store, signals: signals, helper: helper, selfPID: 88888)
            let state = await second.currentState()
            #expect(state == .paused(since: Date(timeIntervalSince1970: 1_800_000_001), resumesAt: nil, agentCount: 2))
            #expect(store.readOwner() == PauseOwnerRecord(
                pid: 88888,
                startTime: 42,
                generation: generation,
                keepPaused: false))
            #expect(helper.armed.map(\.generation) == [generation])

            #expect(await second.resume() == .running)
            #expect(fixture.table.stoppedPIDs.isEmpty)
        }
    }

    @Test
    func `keep paused marks only the generation this Token Bar owns`() async throws {
        try await Self.withStore("keep") { store in
            let fixture = OrcaFixture.make()
            let owner = fixture.engine(store: store, signals: RecordingSignals(table: fixture.table))
            #expect(await !(owner.keepPausedForQuit()))
            _ = try await owner.pause(owner.plan(), duration: .untilResumed)
            let other = fixture.engine(store: store, signals: RecordingSignals(table: fixture.table), selfPID: 77777)
            #expect(!other.prepareForQuit(keepPaused: true))
            #expect(store.readOwner()?.keepPaused == false)
            await owner.keepPausedAfterQuit()
            #expect(store.readOwner()?.keepPaused == true)
            #expect(Self.journal(store) != nil)
        }
    }

    @Test
    func `state reads running once the helper has resumed everything`() async throws {
        try await Self.withStore("helper-resumed") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            signals.failures[205] = EPERM
            let engine = fixture.engine(store: store, signals: signals)
            guard case .failed = try await engine.pause(engine.plan(), duration: .untilResumed) else {
                Issue.record("Expected an incomplete pause")
                return
            }
            store.clear()
            #expect(await engine.currentState() == .running)
        }
    }

    @Test
    func `pausing with nothing to pause throws without signalling`() async throws {
        try await Self.withStore("nothing") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            let engine = fixture.engine(store: store, signals: signals)
            await #expect(throws: AgentPauseError.nothingToPause) {
                try await engine.pause(AgentPausePlan(targets: [], takenAt: Date()), duration: .untilResumed)
            }
            #expect(signals.sent.isEmpty)
            #expect(store.readJournal() == .absent)
        }
    }

    @Test
    func `an unwritable journal aborts the pause before any signal`() async throws {
        let directory = pauseTestDirectory("unwritable")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
            at: directory.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        // A file where the folder should be.
        try Data().write(to: directory)
        let store = PauseJournalStore(directory: directory)
        let fixture = OrcaFixture.make()
        let signals = RecordingSignals(table: fixture.table)
        let engine = fixture.engine(store: store, signals: signals)
        let plan = await engine.plan()
        await #expect(throws: AgentPauseError.journalUnavailable) {
            try await engine.pause(plan, duration: .untilResumed)
        }
        #expect(signals.sent.isEmpty)
    }

    @Test
    func `state changes reach the observer`() async throws {
        try await Self.withStore("observer") { store in
            let fixture = OrcaFixture.make()
            let engine = fixture.engine(store: store, signals: RecordingSignals(table: fixture.table))
            let seen = LockedStates()
            await engine.setStateObserver { seen.append($0) }
            _ = try await engine.pause(engine.plan(), duration: .untilResumed)
            _ = await engine.resume()
            let states = seen.values
            #expect(states.first == .pausing)
            #expect(states.contains { $0.isPaused })
            #expect(states.suffix(2) == [.resuming, .running])
        }
    }
}

// MARK: - Helpers

final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count: Int

    init(start: Int = 0) {
        self.count = start
    }

    var value: Int {
        self.lock.withLock { self.count }
    }

    @discardableResult
    func increment() -> Int {
        self.lock.withLock {
            self.count += 1
            return self.count
        }
    }
}

final class LockedStrings: @unchecked Sendable {
    private let lock = NSLock()
    private var strings: [String] = []

    var values: [String] {
        self.lock.withLock { self.strings }
    }

    func append(_ value: String) { self.lock.withLock { self.strings.append(value) } }
}

final class LockedStates: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [AgentPauseState] = []

    var values: [AgentPauseState] {
        self.lock.withLock { self.states }
    }

    func append(_ state: AgentPauseState) { self.lock.withLock { self.states.append(state) } }
}

/// A clock whose sleeps take a millisecond of real time without advancing it, so only explicit changes move time.
final class SleepingClock: AgentPauseClock, @unchecked Sendable {
    let base = FakeClock()

    func now() -> Date { self.base.now() }
    func bootSeconds() -> Double { self.base.bootSeconds() }
    func uptimeNanoseconds() -> UInt64 { self.base.uptimeNanoseconds() }
    func sleep(seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
}

/// Moves only when told; a deadline waiting on it sleeps until its task is cancelled.
final class StuckClock: AgentPauseClock, @unchecked Sendable {
    let base: FakeClock

    init(_ base: FakeClock = FakeClock()) {
        self.base = base
    }

    func now() -> Date { self.base.now() }
    func bootSeconds() -> Double { self.base.bootSeconds() }
    func uptimeNanoseconds() -> UInt64 { self.base.uptimeNanoseconds() }
    func sleep(seconds: TimeInterval) async {
        guard seconds > 0 else { return }
        try? await Task.sleep(nanoseconds: 3_600_000_000_000)
    }
}

func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else {
            Issue.record("Timed out waiting")
            return
        }
        try await Task.sleep(nanoseconds: 5_000_000)
    }
}

// MARK: - The crash helper while paused

extension AgentPauseEngineTests {
    /// This test process as the pause's owner, the way the engine records itself.
    private static func pausedEngine(
        _ store: PauseJournalStore,
        helper: RecordingHelperLauncher) async throws -> (engine: AgentPauseEngine, signals: RecordingSignals)
    {
        let fixture = OrcaFixture.make()
        let signals = RecordingSignals(table: fixture.table)
        let engine = fixture.engine(store: store, signals: signals, helper: helper)
        _ = try await engine.pause(engine.plan(), duration: .untilResumed)
        return (engine, signals)
    }

    @Test
    func `a dead crash helper is replaced while paused, and nothing is resumed`() async throws {
        try await Self.withStore("rearm") { store in
            let helper = RecordingHelperLauncher()
            let (engine, signals) = try await Self.pausedEngine(store, helper: helper)
            #expect(helper.launches == 1)
            let generation = try #require(Self.journal(store)?.generation)

            // Someone holds the helper lock: the helper is alive.
            let held = try #require(store.lockHelper().lock)
            #expect(await engine.checkHelper() == .running)
            #expect(helper.launches == 1)
            held.release()

            #expect(await engine.checkHelper() == .rearmed)
            #expect(helper.launches == 2)
            #expect(helper.armed.last?.generation == generation)

            helper.acknowledges = false
            #expect(await engine.checkHelper() == .failed)
            #expect(await engine.currentState().isPaused)
            #expect(signals.resumes.isEmpty)
            #expect(Self.journal(store)?.generation == generation)
        }
    }

    @Test
    func `no helper is started when this app has no pause for it to cover`() async throws {
        try await Self.withStore("rearm-none") { store in
            let helper = RecordingHelperLauncher()
            let (engine, _) = try await Self.pausedEngine(store, helper: helper)
            let own = try #require(store.readOwner())
            let journal = try #require(Self.journal(store))

            // A quit that kept the agents paused, then another Token Bar's record.
            #expect(await engine.keepPausedForQuit())
            #expect(await engine.checkHelper() == .notNeeded)
            try store.writeOwner(PauseOwnerRecord(
                pid: own.pid, startTime: own.startTime + 1, generation: journal.generation, keepPaused: false))
            #expect(await engine.checkHelper() == .notNeeded)
            #expect(helper.launches == 1)

            try store.writeOwner(own)
            #expect(await engine.resume() == .running)
            #expect(await engine.checkHelper() == .notNeeded)
            #expect(helper.launches == 1)
        }
    }

    @Test
    func `a pause that ends while its new helper starts is not a failure`() async throws {
        try await Self.withStore("rearm-race") { store in
            let helper = RecordingHelperLauncher()
            let (engine, _) = try await Self.pausedEngine(store, helper: helper)
            helper.acknowledges = false
            helper.duringArm = { store.clear() }
            #expect(await engine.checkHelper() == .notNeeded)
        }
    }
}

// MARK: - Resume during and after other changes

/// Answers only when the test says so, as a helper that takes a while to start.
final class HeldHelperLauncher: AgentPauseHelperLaunching, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Bool, Never>?

    var isArming: Bool {
        self.lock.withLock { self.waiting != nil }
    }

    func answer(_ acknowledged: Bool) {
        self.lock.withLock {
            self.waiting?.resume(returning: acknowledged)
            self.waiting = nil
        }
    }

    func arm(store: PauseJournalStore, owner: ProcessIdentity, generation: String) async -> Bool {
        await withCheckedContinuation { continuation in
            self.lock.withLock { self.waiting = continuation }
        }
    }
}

struct AgentPauseResumeTimingTests {
    private static func engine(
        _ store: PauseJournalStore,
        _ fixture: OrcaFixture,
        _ signals: RecordingSignals,
        helper: any AgentPauseHelperLaunching,
        clock: any AgentPauseClock = FakeClock(),
        selfPID: Int32 = 99999) -> AgentPauseEngine
    {
        AgentPauseEngine(
            store: store,
            inspector: fixture.table,
            finder: fixture.finder(),
            signals: signals,
            clock: clock,
            helper: helper,
            boot: { .id(OrcaFixture.bootID) },
            measureInterval: 0,
            ownIdentity: ProcessIdentity(pid: selfPID, startTime: 42),
            selfPID: selfPID)
    }

    /// Resumes while the helper is held back, and lets it answer only once the resume waits.
    private static func resumeWhileArming(
        _ engine: AgentPauseEngine,
        _ helper: HeldHelperLauncher,
        acknowledged: Bool) async throws -> AgentPauseState
    {
        try await waitUntil { helper.isArming }
        let resume = Task { await engine.resume() }
        let deadline = Date().addingTimeInterval(5)
        while await engine.waitingCount == 0, Date() < deadline {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(await engine.waitingCount == 1)
        helper.answer(acknowledged)
        return await resume.value
    }

    @Test(arguments: [true, false])
    func `resume before anything is stopped cancels the pause`(_ acknowledged: Bool) async throws {
        try await AgentPauseEngineTests.withStore("resume-arming") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            let helper = HeldHelperLauncher()
            let engine = Self.engine(store, fixture, signals, helper: helper)
            let plan = await engine.plan()
            let pause = Task { try await engine.pause(plan, duration: .minutes(15)) }
            #expect(try await Self.resumeWhileArming(engine, helper, acknowledged: acknowledged) == .running)
            #expect(try await pause.value == .running)
            #expect(await engine.currentState() == .running)
            #expect(signals.sent.isEmpty)
            #expect(store.readJournal() == .absent)

            // It cancelled that pause only.
            let again = Task { try await engine.pause(plan, duration: .untilResumed) }
            try await waitUntil { helper.isArming }
            await #expect(throws: AgentPauseError.busy) {
                try await engine.pause(plan, duration: .untilResumed)
            }
            helper.answer(true)
            #expect(try await again.value.isPaused)
        }
    }

    @Test
    func `resume while a restored pause waits for its helper resumes it`() async throws {
        try await AgentPauseEngineTests.withStore("resume-takeover") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            let first = fixture.engine(store: store, signals: signals)
            _ = try await first.pause(first.plan(), duration: .untilResumed)

            let helper = HeldHelperLauncher()
            let relaunched = Self.engine(store, fixture, signals, helper: helper, selfPID: 88888)
            let restore = Task { await relaunched.currentState() }
            #expect(try await Self.resumeWhileArming(relaunched, helper, acknowledged: true) == .running)
            _ = await restore.value
            #expect(fixture.table.stoppedPIDs.isEmpty)
            #expect(store.readJournal() == .absent)
        }
    }

    @Test
    func `a resume that finds the pause busy keeps the deadline`() async throws {
        try await AgentPauseEngineTests.withStore("busy-deadline") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            let clock = SleepingClock()
            let engine = Self.engine(store, fixture, signals, helper: RecordingHelperLauncher(), clock: clock)
            _ = try await engine.pause(engine.plan(), duration: .minutes(15))

            let held = try #require(store.lockTransaction(timeout: 0).lock)
            guard case .failed = await engine.resume() else {
                Issue.record("Expected a failure while the lock is held")
                return
            }
            held.release()
            #expect(signals.resumes.isEmpty)
            clock.base.sleepSystem(15 * 60)
            try await waitUntil { store.readJournal() == .absent }
            #expect(await engine.currentState() == .running)
            #expect(fixture.table.stoppedPIDs.isEmpty)
        }
    }

    @Test
    func `asking for the state ends an overdue pause and corrects the end shown after a clock change`() async throws {
        try await AgentPauseEngineTests.withStore("overdue") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            // Its own waiting never wakes, so only the question can end the pause.
            let clock = StuckClock()
            let engine = Self.engine(store, fixture, signals, helper: RecordingHelperLauncher(), clock: clock)
            guard case let .paused(since, resumesAt?, count) = try await engine.pause(
                engine.plan(), duration: .minutes(15))
            else {
                Issue.record("Expected a timed pause")
                return
            }
            #expect(await engine.currentState() == .paused(since: since, resumesAt: resumesAt, agentCount: count))

            // Three hours forward on the wall clock: still paused, with the same time left.
            clock.base.jumpWallClock(3 * 3600)
            let moved = resumesAt.addingTimeInterval(3 * 3600)
            #expect(await engine.currentState() == .paused(since: since, resumesAt: moved, agentCount: count))
            clock.base.jumpWallClock(-27 * 3600)
            clock.base.sleepSystem(14 * 60)
            #expect(await engine.currentState().isPaused)
            #expect(signals.resumes.isEmpty)

            clock.base.sleepSystem(60)
            #expect(await engine.currentState() == .running)
            #expect(fixture.table.stoppedPIDs.isEmpty)
        }
    }

    @Test
    func `a deadline that could not resume everyone tries again, a while later`() async throws {
        try await AgentPauseEngineTests.withStore("retry-deadline") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            signals.afterStop = { [weak signals] pid in if pid == 205 { signals?.failures[205] = EPERM } }
            let clock = FakeClock()
            let end = clock.bootSeconds() + 15 * 60
            clock.duringSleep = { [weak signals] _ in
                // The fault passes a minute after the end.
                if clock.bootSeconds() >= end + 60 { signals?.failures = [:] }
            }
            let engine = Self.engine(store, fixture, signals, helper: RecordingHelperLauncher(), clock: clock)
            #expect(try await engine.pause(engine.plan(), duration: .minutes(15)).isPaused)
            try await waitUntil { store.readJournal() == .absent }
            #expect(await engine.currentState() == .running)
            #expect(fixture.table.stoppedPIDs.isEmpty)
            // Every 15 seconds for a minute or so, not in a tight loop.
            #expect((2...7).contains(signals.resumes.count { $0 == 205 }))
        }
    }
}

// MARK: - A pause whose journal disappears

/// Someone deletes the pause folder, or its files are damaged, while agents are frozen.
struct AgentPauseLostJournalTests {
    private static let frozen: Set<Int32> = [201, 203, 204, 205, 301, 302, 303]

    private static func paused(
        _ store: PauseJournalStore,
        _ fixture: OrcaFixture,
        _ signals: RecordingSignals,
        clock: FakeClock = FakeClock(),
        duration: AgentPauseDuration = .untilResumed) async throws -> AgentPauseEngine
    {
        let engine = fixture.engine(store: store, signals: signals, clock: clock)
        let state = try await engine.pause(engine.plan(), duration: duration)
        #expect(state.isPaused)
        #expect(fixture.table.stoppedPIDs == self.frozen)
        return engine
    }

    private static func damage(_ store: PauseJournalStore) throws {
        for url in [store.journalURL, store.backupURL] {
            try Data("{".utf8).write(to: url)
        }
        #expect(store.readJournal() == .unreadable)
    }

    @Test(arguments: [true, false])
    func `a deleted folder resumes what this app stopped`(_ byResume: Bool) async throws {
        try await AgentPauseEngineTests.withStore("lost") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            let engine = try await Self.paused(store, fixture, signals)
            let stops = signals.stops
            try FileManager.default.removeItem(at: store.directory)

            #expect(await (byResume ? engine.resume() : engine.currentState()) == .running)
            #expect(signals.resumes == AgentPauseEngineTests.fullResumeOrder)
            #expect(fixture.table.stoppedPIDs.isEmpty)
            #expect(signals.stops == stops)
            #expect(store.readJournal() == .absent)
            // Nothing is remembered any more: the next pause starts afresh.
            #expect(await engine.plan().targets.count == 2)
            #expect(try await engine.pause(engine.plan(), duration: .untilResumed).isPaused)
        }
    }

    /// A timed pause whose folder is moved away, which resumes its agents, and then back.
    private static func returned(
        _ store: PauseJournalStore,
        _ fixture: OrcaFixture,
        _ signals: RecordingSignals,
        _ clock: FakeClock) async throws -> AgentPauseEngine
    {
        let engine = fixture.engine(store: store, signals: signals, clock: StuckClock(clock), measureInterval: 0)
        _ = try await engine.pause(engine.plan(), duration: .minutes(15))
        let away = store.directory.appendingPathExtension("away")
        try FileManager.default.moveItem(at: store.directory, to: away)
        #expect(await engine.currentState() == .running)
        #expect(fixture.table.stoppedPIDs.isEmpty)
        // Looking for the journal may have made the folder again, with lock files only.
        try? FileManager.default.removeItem(at: store.directory)
        try FileManager.default.moveItem(at: away, to: store.directory)
        #expect(AgentPauseEngineTests.journal(store) != nil)
        return engine
    }

    @Test
    func `a folder that comes back with nothing stopped does not stand in the way of a pause`() async throws {
        try await AgentPauseEngineTests.withStore("returned") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            let engine = try await Self.returned(store, fixture, signals, FakeClock())
            let old = AgentPauseEngineTests.journal(store)?.generation
            let resumes = signals.resumes

            #expect(try await engine.pause(engine.plan(), duration: .untilResumed).isPaused)
            #expect(AgentPauseEngineTests.journal(store)?.generation != old)
            #expect(fixture.table.stoppedPIDs == Self.frozen)
            #expect(signals.resumes == resumes)
            #expect(await engine.resume() == .running)
            #expect(fixture.table.stoppedPIDs.isEmpty)
        }
    }

    @Test(arguments: [true, false])
    func `a folder that comes back with something stopped offers resume, and does nothing itself`(
        _ isKnown: Bool) async throws
    {
        try await AgentPauseEngineTests.withStore("returned-stopped") { store in
            let fixture = OrcaFixture.make()
            let signals = RecordingSignals(table: fixture.table)
            let clock = FakeClock()
            let engine = try await Self.returned(store, fixture, signals, clock)
            let sent = signals.sent.count
            if isKnown {
                fixture.table.setStopped(204, true)
            } else {
                fixture.table.setUnavailable(204)
            }
            // Long past the end the old pause had.
            clock.sleepSystem(3600)

            await #expect(throws: AgentPauseError.alreadyPaused) {
                try await engine.pause(engine.plan(), duration: .untilResumed)
            }
            let state = await engine.currentState()
            guard case .paused(_, resumesAt: nil, agentCount: 1) = state else {
                Issue.record("Expected a pause without an end, not \(state)")
                return
            }
            #expect(await engine.currentState() == state)
            #expect(signals.sent.count == sent)
            #expect(AgentPauseEngineTests.journal(store) != nil)

            fixture.table.setUnavailable(204, false)
            #expect(await engine.resume() == .running)
            #expect(fixture.table.stoppedPIDs.isEmpty)
            #expect(store.readJournal() == .absent)
        }
    }

    @Test
    func `only the same processes, stopped by this pause and stopped still, are resumed`() async throws {
        try await AgentPauseEngineTests.withStore("lost-same") { store in
            let fixture = OrcaFixture.makeListingLogin()
            // Stopped by the user before the pause, so never this pause's to resume.
            fixture.table.setStopped(204, true)
            let signals = RecordingSignals(table: fixture.table)
            let engine = fixture.engine(store: store, signals: signals)
            _ = try await engine.pause(engine.plan(), duration: .untilResumed)
            // Meanwhile one was resumed by hand, one ended, and one ended and its pid went to another stopped process.
            fixture.table.setStopped(201, false)
            fixture.table.remove(205)
            fixture.table.add(303, parent: 1, path: "/usr/bin/other", start: 5, stopped: true)
            try FileManager.default.removeItem(at: store.directory)

            #expect(await engine.currentState() == .running)
            #expect(Set(signals.resumes) == [203, 301, 302])
            #expect(fixture.table.stoppedPIDs == [204, 303])
        }
    }

    @Test
    func `a journal cleared by a normal resume sends nothing more`() async throws {
        try await AgentPauseEngineTests.withStore("lost-normal") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            let engine = try await Self.paused(store, fixture, signals)
            // The crash helper or --resume-now.
            let others = RecordingSignals(table: fixture.table)
            _ = PauseRecovery.resume(
                store: store,
                boot: .id(OrcaFixture.bootID),
                lookup: fixture.table.processLookup,
                signals: others)
            #expect(others.resumes.count == Self.frozen.count)
            #expect(await engine.currentState() == .running)
            #expect(signals.resumes.isEmpty)
        }
    }

    @Test
    func `another app's pause is never resumed from this app's copy`() async throws {
        try await AgentPauseEngineTests.withStore("lost-other") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            let engine = try await Self.paused(store, fixture, signals)
            // The first pause ends elsewhere, and another app freezes the same agents in a new one.
            let others = RecordingSignals(table: fixture.table)
            _ = PauseRecovery.resume(
                store: store,
                boot: .id(OrcaFixture.bootID),
                lookup: fixture.table.processLookup,
                signals: others)
            let other = fixture.engine(store: store, signals: others, selfPID: 77777)
            #expect(try await other.pause(other.plan(), duration: .untilResumed).isPaused)
            #expect(await engine.currentState().isPaused)
            try FileManager.default.removeItem(at: store.directory)

            #expect(await engine.currentState() == .running)
            #expect(signals.resumes.isEmpty)
            #expect(fixture.table.stoppedPIDs == Self.frozen)
            // Its own app resumes it.
            #expect(await other.currentState() == .running)
            #expect(fixture.table.stoppedPIDs.isEmpty)
        }
    }

    @Test
    func `an app that only shows another's pause leaves it alone, kept or not`() async throws {
        try await AgentPauseEngineTests.withStore("lost-mirror") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let owner = try await Self.paused(store, fixture, RecordingSignals(table: fixture.table))
            fixture.table.add(
                99999,
                parent: 1,
                path: "/Applications/Best Dock Energy.app/Contents/MacOS/CodexBar",
                start: 42)
            let signals = RecordingSignals(table: fixture.table)
            let mirror = fixture.engine(store: store, signals: signals, selfPID: 88888)
            #expect(await mirror.currentState().isPaused)
            #expect(await owner.keepPausedForQuit())
            try FileManager.default.removeItem(at: store.directory)

            #expect(await mirror.currentState() == .running)
            // Nor does one launched after the folder went.
            let later = fixture.engine(store: store, signals: signals, selfPID: 66666)
            #expect(await later.currentState() == .running)
            #expect(await later.resume() == .running)
            #expect(signals.sent.isEmpty)
            #expect(fixture.table.stoppedPIDs == Self.frozen)
        }
    }

    @Test
    func `a process that cannot be resumed yet keeps the pause until it can`() async throws {
        try await AgentPauseEngineTests.withStore("lost-retry") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            let engine = try await Self.paused(store, fixture, signals)
            try FileManager.default.removeItem(at: store.directory)
            signals.failures[205] = EPERM
            #expect(await engine.currentState().isPaused)
            #expect(fixture.table.stoppedPIDs == [205])
            await #expect(throws: AgentPauseError.alreadyPaused) {
                try await engine.pause(engine.plan(), duration: .untilResumed)
            }
            signals.failures = [:]
            #expect(await engine.currentState() == .running)
            #expect(fixture.table.stoppedPIDs.isEmpty)
        }
    }

    @Test
    func `a damaged journal stays paused, and resume works from memory`() async throws {
        try await AgentPauseEngineTests.withStore("damaged") { store in
            let fixture = OrcaFixture.makeListingLogin()
            let signals = RecordingSignals(table: fixture.table)
            let engine = try await Self.paused(store, fixture, signals)
            try Self.damage(store)
            #expect(await engine.currentState().isPaused)
            #expect(signals.resumes.isEmpty)
            #expect(await engine.resume() == .running)
            #expect(fixture.table.stoppedPIDs.isEmpty)
            #expect(store.readJournal() == .absent)

            // Without a copy of its own an app still cannot tell what to resume.
            _ = try await engine.pause(engine.plan(), duration: .untilResumed)
            try Self.damage(store)
            let other = fixture.engine(store: store, signals: signals, selfPID: 88888)
            guard case .failed = await other.resume() else {
                Issue.record("Expected a failure")
                return
            }
            #expect(fixture.table.stoppedPIDs == Self.frozen)
        }
    }

    @Test
    func `recovery from memory never touches a pause that is on disk`() throws {
        let store = PauseJournalStore(directory: pauseTestDirectory("lost-superseded"))
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let table = FakeProcessTable()
        let signals = RecordingSignals(table: table)
        let entries = [10, 11, 12].map { pid in
            let process = table.add(Int32(pid), parent: 1, path: "/bin/sleep", stopped: true)
            return PausedProcess(
                pid: process.pid,
                startTime: process.startTime,
                role: .member,
                bootID: OrcaFixture.bootID,
                state: pid == 12 ? .pending : .stopped)
        }
        func journal(_ generation: String) -> PauseJournal {
            PauseJournal(
                generation: generation,
                bootID: OrcaFixture.bootID,
                since: Date(),
                resumesAt: nil,
                agentCount: 1,
                processes: entries)
        }
        func recover(_ boot: BootSession = .id(OrcaFixture.bootID)) -> PauseRecoveryResult {
            PauseRecovery.resumeMissing(
                journal("G1"),
                store: store,
                lockTimeout: 0,
                boot: boot,
                lookup: table.processLookup,
                signals: signals)
        }
        try store.writeJournal(journal("G2"))
        #expect(recover() == .superseded)
        store.clear()
        try store.writeOwner(PauseOwnerRecord(pid: 5, startTime: 1, generation: "G2", keepPaused: false))
        #expect(recover() == .superseded)
        store.clear()
        #expect(recover(.id("another-boot")) == .noJournal)
        #expect(signals.sent.isEmpty)
        // Whether this pause stopped the pending one is not known, so it is not resumed from memory.
        #expect(recover() == .resumed(PauseResumeReport(resumed: 2)))
        #expect(signals.resumes == [11, 10])
        #expect(recover() == .noJournal)
    }
}
