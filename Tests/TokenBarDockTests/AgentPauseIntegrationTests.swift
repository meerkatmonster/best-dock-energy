import Darwin
import Foundation
import Testing
import TokenBarPauseKit
@testable import TokenBarDock

/// Freezes and resumes a throwaway process tree these tests start themselves, through the engine's real process table
/// and real `kill(2)` path. The allowlist is pointed at that tree only, so nothing else can be signalled.
@Suite(.serialized)
struct AgentPauseIntegrationTests {
    struct ThrowawayTree {
        let shell: Process
        let members: [KernelProcess]

        var rootPID: Int32 {
            self.shell.processIdentifier
        }

        /// A finder that picks only this tree's shell as a leader.
        var finder: FixedLeaderFinder {
            let root = self.rootPID
            return FixedLeaderFinder { snapshot in
                guard let process = snapshot.process(root) else { return [] }
                return [AgentLeader(
                    leader: process,
                    shell: nil,
                    kind: .other,
                    isTerminal: false,
                    excludedPathPrefixes: [])]
            }
        }

        func cleanUp() {
            // Only processes this test started.
            for member in self.members.reversed()
                where KernelProcessTable.process(member.pid)?.startTime == member.startTime
            {
                kill(member.pid, SIGCONT)
                kill(member.pid, SIGKILL)
            }
            if self.shell.isRunning { self.shell.terminate() }
            AgentPauseIntegrationTests.waitForExit(of: self.shell)
        }
    }

    /// Not `waitUntilExit()`: after an `await` the test may be on another thread than the one that started the
    /// process, and there that call can sleep on for good although the process has gone and `isRunning` is false.
    static func waitForExit(of process: Process) {
        let deadline = Date().addingTimeInterval(60)
        while process.isRunning, Date() < deadline {
            usleep(5000)
        }
        #expect(!process.isRunning)
    }

    /// Starts `/bin/sh` with two `sleep` children and a subshell holding a third, and waits until all are running.
    static func startThrowawayTree() throws -> ThrowawayTree {
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "sleep 300 & sleep 300 & (sleep 300; :) & wait"]
        shell.standardOutput = FileHandle.nullDevice
        shell.standardError = FileHandle.nullDevice
        try shell.run()
        let pid = shell.processIdentifier
        func members() -> [KernelProcess] {
            let snapshot = AgentProcessSnapshot(KernelProcessTable.processes() ?? [])
            guard let root = snapshot.process(pid) else { return [] }
            return [root] + snapshot.descendants(of: root) { _ in false }
        }
        let deadline = Date().addingTimeInterval(5)
        while members().count < 5, Date() < deadline {
            usleep(20000)
        }
        return ThrowawayTree(shell: shell, members: members())
    }

    static func waitForState(_ pids: [KernelProcess], stopped: Bool, timeout: TimeInterval = 3) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let states = pids.compactMap { KernelProcessTable.process($0.pid) }.map(\.isStopped)
            if states.count == pids.count, states.allSatisfy({ $0 == stopped }) { return true }
            usleep(10000)
        }
        return false
    }

    @Test
    func `a throwaway tree is frozen and resumed through the real signalling path`() async throws {
        let tree = try Self.startThrowawayTree()
        defer { tree.cleanUp() }
        try #require(tree.members.count == 5, "Expected sh, two sleeps, a subshell and its sleep")

        let directory = pauseTestDirectory("integration")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PauseJournalStore(directory: directory)
        let engine = AgentPauseEngine(
            store: store,
            inspector: SystemAgentProcessInspector(),
            finder: tree.finder,
            signals: KillSignalSender(),
            clock: SystemAgentPauseClock(),
            helper: RecordingHelperLauncher(),
            boot: { KernelProcessTable.bootSession() },
            measureInterval: 0.1)

        let plan = await engine.plan()
        #expect(plan.targets.count == 1)
        #expect(plan.targets.first?.processCount == 5)
        #expect((plan.targets.first?.residentBytes ?? 0) > 0)

        let state = try await engine.pause(plan, duration: .untilResumed)
        #expect(state.isPaused)
        #expect(Self.waitForState(tree.members, stopped: true))
        guard case let .journal(journal) = store.readJournal() else {
            Issue.record("No journal while paused")
            return
        }
        #expect(Set(journal.processes.map(\.pid)) == Set(tree.members.map(\.pid)))
        #expect(journal.processes.allSatisfy { $0.state == .stopped })
        #expect(journal.processes.first?.pid == tree.rootPID)

        // A fresh engine (a relaunch) sees the pause.
        let relaunched = AgentPauseEngine(
            store: store,
            inspector: SystemAgentProcessInspector(),
            finder: tree.finder,
            signals: KillSignalSender(),
            clock: SystemAgentPauseClock(),
            helper: RecordingHelperLauncher(),
            boot: { KernelProcessTable.bootSession() })
        #expect(await relaunched.currentState().isPaused)

        #expect(await relaunched.resume() == .running)
        #expect(Self.waitForState(tree.members, stopped: false))
        #expect(store.readJournal() == .absent)
    }
}

/// Opt-in, with a built helper: set `TOKENBAR_PAUSE_HELPER` to a built `TokenBarPauseHelper`. These run the production
/// launcher and helper against throwaway trees; the crash test takes about a minute.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TOKENBAR_PAUSE_HELPER"] != nil))
struct AgentPauseHelperIntegrationTests {
    private static var helperURL: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["TOKENBAR_PAUSE_HELPER"] ?? "/nonexistent")
    }

    private static func standIn() throws -> (Process, KernelProcess) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["300"]
        try process.run()
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            if let kernel = KernelProcessTable.process(process.processIdentifier), kernel.name == "sleep" {
                return (process, kernel)
            }
            usleep(10000)
        }
        throw POSIXError(.ESRCH)
    }

    /// The real launcher arms the real helper (owner record, handshake, acknowledgement) before any stop; when the
    /// stand-in Token Bar dies without a successor, the helper resumes the tree and clears the journal.
    @Test
    func `the production launcher arms the helper, which resumes a frozen tree when its owner dies`() async throws {
        let tree = try AgentPauseIntegrationTests.startThrowawayTree()
        defer { tree.cleanUp() }
        try #require(tree.members.count == 5)
        let (standIn, owner) = try Self.standIn()
        defer { if standIn.isRunning { standIn.terminate() } }

        let directory = pauseTestDirectory("helper")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PauseJournalStore(directory: directory)
        let engine = AgentPauseEngine(
            store: store,
            inspector: SystemAgentProcessInspector(),
            finder: tree.finder,
            signals: KillSignalSender(),
            clock: SystemAgentPauseClock(),
            helper: BundledPauseHelperLauncher(executable: Self.helperURL),
            boot: { KernelProcessTable.bootSession() },
            measureInterval: 0.1,
            ownIdentity: owner.identity)

        let state = try await engine.pause(engine.plan(), duration: .untilResumed)
        #expect(state.isPaused)
        let generation = try #require(AgentPauseEngineTests.journal(store)?.generation)
        let ack = try #require(store.readAcknowledgement())
        #expect(ack.generation == generation)
        #expect(ack.owner == owner.identity)
        #expect(store.isHelperRunning() == true)
        #expect(AgentPauseIntegrationTests.waitForState(tree.members, stopped: true))
        try await Task.sleep(nanoseconds: 2_000_000_000)
        #expect(
            AgentPauseIntegrationTests.waitForState(tree.members, stopped: true),
            "The helper must not resume while its owner lives")

        standIn.terminate()
        AgentPauseIntegrationTests.waitForExit(of: standIn)
        let deadline = Date().addingTimeInterval(90)
        while store.readJournal() != .absent, Date() < deadline {
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        #expect(store.readJournal() == .absent)
        #expect(AgentPauseIntegrationTests.waitForState(tree.members, stopped: false))
        try await Task.sleep(nanoseconds: 1_000_000_000)
        #expect(store.isHelperRunning() == false)
    }

    /// Its owner is alive the whole time: only the folder goes.
    @Test
    func `the helper resumes a frozen tree when the pause folder is deleted`() async throws {
        let tree = try AgentPauseIntegrationTests.startThrowawayTree()
        defer { tree.cleanUp() }
        let (standIn, owner) = try Self.standIn()
        defer { standIn.terminate() }
        let directory = pauseTestDirectory("helper-lost")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PauseJournalStore(directory: directory)
        let engine = AgentPauseEngine(
            store: store,
            inspector: SystemAgentProcessInspector(),
            finder: tree.finder,
            signals: KillSignalSender(),
            clock: SystemAgentPauseClock(),
            helper: BundledPauseHelperLauncher(executable: Self.helperURL),
            boot: { KernelProcessTable.bootSession() },
            measureInterval: 0.1,
            ownIdentity: owner.identity)
        #expect(try await engine.pause(engine.plan(), duration: .untilResumed).isPaused)
        #expect(AgentPauseIntegrationTests.waitForState(tree.members, stopped: true))
        let helper = try #require(store.readAcknowledgement()?.helper)
        // The helper reads the journal every quarter second.
        try await Task.sleep(nanoseconds: 1_000_000_000)

        // Damaged files alone resume nothing while the owner lives.
        for url in [store.journalURL, store.backupURL] {
            try Data("{".utf8).write(to: url)
        }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        #expect(AgentPauseIntegrationTests.waitForState(tree.members, stopped: true))

        try FileManager.default.removeItem(at: directory)
        #expect(AgentPauseIntegrationTests.waitForState(tree.members, stopped: false))
        for _ in 0..<50 where LiveProcessLookup().isAlive(helper, uid: getuid()) {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        #expect(!LiveProcessLookup().isAlive(helper, uid: getuid()))
        #expect(await engine.currentState() == .running)
    }

    /// A copy of `/bin/sleep`, signed afresh so that each identifier is an identity of its own, as an app to move.
    private static func app(at url: URL, identifier: String) throws {
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: url)
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["--force", "--sign", "-", "--identifier", identifier, url.path]
        sign.standardError = FileHandle.nullDevice
        try sign.run()
        sign.waitUntilExit()
        try #require(sign.terminationStatus == 0)
    }

    private static func start(_ url: URL) throws -> (process: Process, identity: ProcessIdentity) {
        let process = Process()
        process.executableURL = url
        process.arguments = ["300"]
        try process.run()
        // The start time settles with the exec.
        usleep(200_000)
        return try (process, #require(KernelProcessTable.process(process.processIdentifier)).identity)
    }

    private static func acknowledged(_ store: PauseJournalStore, _ owner: ProcessIdentity) async throws -> Bool {
        for _ in 0..<20 {
            if store.readAcknowledgement()?.owner == owner { return true }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        return false
    }

    /// The journal holds no process, so nothing is signalled whatever the helper decides.
    @Test
    func `the helper follows its app after a move, and only its own app may take over`() async throws {
        let directory = pauseTestDirectory("helper-moved")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PauseJournalStore(directory: directory)
        try store.prepareDirectory()
        let original = directory.appendingPathComponent("original")
        let moved = directory.appendingPathComponent("moved")
        let stranger = directory.appendingPathComponent("stranger")
        try Self.app(at: original, identifier: "example.app")
        try Self.app(at: stranger, identifier: "example.stranger")
        let first = try Self.start(original)
        defer { first.process.terminate() }

        let boot = try #require(KernelProcessTable.bootSessionID())
        func record(_ owner: ProcessIdentity) throws {
            try store.writeOwner(PauseOwnerRecord(
                pid: owner.pid, startTime: owner.startTime, generation: "G1", keepPaused: false))
        }
        try store.writeJournal(PauseJournal(
            generation: "G1", bootID: boot, since: Date(), resumesAt: nil, agentCount: 0, processes: []))
        try record(first.identity)
        defer { store.clear() }
        let launcher = BundledPauseHelperLauncher(executable: Self.helperURL)
        #expect(await launcher.arm(store: store, owner: first.identity, generation: "G1"))

        // Moved while running: still the owner, which a fresh acknowledgement shows.
        try FileManager.default.moveItem(at: original, to: moved)
        try? FileManager.default.removeItem(at: store.acknowledgementURL)
        #expect(try await Self.acknowledged(store, first.identity))

        let other = try Self.start(stranger)
        defer { other.process.terminate() }
        try record(other.identity)
        #expect(try await !(Self.acknowledged(store, other.identity)))

        // The same app, started from where it is now.
        let second = try Self.start(moved)
        defer { second.process.terminate() }
        try record(second.identity)
        #expect(try await Self.acknowledged(store, second.identity))
    }

    @Test
    func `the production launcher refuses to arm for an owner that does not match its record`() async throws {
        let directory = pauseTestDirectory("helper-mismatch")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PauseJournalStore(directory: directory)
        let (standIn, owner) = try Self.standIn()
        defer { standIn.terminate() }
        let boot = try #require(KernelProcessTable.bootSessionID())
        try store.writeJournal(PauseJournal(
            generation: "G1", bootID: boot, since: Date(), resumesAt: nil, agentCount: 0, processes: []))
        // The record names another generation: the helper must refuse to arm.
        try store.writeOwner(PauseOwnerRecord(
            pid: owner.pid, startTime: owner.startTime, generation: "G0", keepPaused: false))
        let launcher = BundledPauseHelperLauncher(executable: Self.helperURL, timeout: 2)
        #expect(await !(launcher.arm(store: store, owner: owner.identity, generation: "G1")))
        #expect(store.readAcknowledgement() == nil)
    }

    @Test
    func `resume-now resumes, reports busy and unreadable records with distinct exit codes`() throws {
        let tree = try AgentPauseIntegrationTests.startThrowawayTree()
        defer { tree.cleanUp() }
        let directory = pauseTestDirectory("resume-now")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PauseJournalStore(directory: directory)
        let boot = try #require(KernelProcessTable.bootSessionID())
        try store.writeJournal(PauseJournal(
            bootID: boot,
            since: Date(),
            resumesAt: nil,
            agentCount: 1,
            processes: tree.members.map {
                PausedProcess(pid: $0.pid, startTime: $0.startTime, role: .member, bootID: boot)
            }))
        for member in tree.members {
            kill(member.pid, SIGSTOP)
        }
        #expect(AgentPauseIntegrationTests.waitForState(tree.members, stopped: true))

        func run(output: Pipe? = nil) throws -> Int32 {
            let helper = Process()
            helper.executableURL = Self.helperURL
            helper.arguments = ["--resume-now", "--journal-dir", directory.path]
            helper.environment = ["TOKENBAR_PAUSE_TEST_DIRECTORY": "1"]
            helper.standardOutput = output ?? FileHandle.nullDevice
            helper.standardError = FileHandle.nullDevice
            try helper.run()
            helper.waitUntilExit()
            return helper.terminationStatus
        }

        let held = try #require(store.lockTransaction(timeout: 0).lock)
        #expect(try run() == 75)
        held.release()
        #expect(AgentPauseIntegrationTests.waitForState(tree.members, stopped: true))
        #expect(try run() == 0)
        #expect(AgentPauseIntegrationTests.waitForState(tree.members, stopped: false))
        #expect(store.readJournal() == .absent)
        #expect(try run() == 0)

        let fd = open(store.journalURL.path, O_WRONLY | O_CREAT, 0o600)
        _ = write(fd, "{", 1)
        close(fd)
        let output = Pipe()
        #expect(try run(output: output) == 65)
        let text = try String(bytes: output.fileHandleForReading.readToEnd() ?? Data(), encoding: .utf8)
        #expect(text?.contains("nothing was resumed") == true)
        #expect(text?.contains("Restarting the Mac ends them") == true)
        #expect(FileManager.default.fileExists(atPath: store.journalURL.path))
    }
}

/// Opt-in and read-only: set `TOKENBAR_LIVE_PAUSE_PLAN=1` to run the real allowlist against this Mac's Orca. It lists
/// what a pause would freeze and checks the selection rules; it never signals anything and prints counts only.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["TOKENBAR_LIVE_PAUSE_PLAN"] == "1"))
struct AgentPauseLivePlanTests {
    @Test
    func `the real allowlist selects only verified agent trees`() async {
        let inspector = SystemAgentProcessInspector()
        let finder = OrcaAgentLeaderFinder(
            allowlist: .orca(),
            verifier: SecurityCodeVerifier(),
            bootID: { KernelProcessTable.bootSessionID() })
        let snapshot = AgentProcessSnapshot(inspector.processes() ?? [])
        let leaders = finder.leaders(in: snapshot, inspector: inspector)
        let trees = AgentTreeBuilder.trees(
            leaders: leaders,
            snapshot: snapshot,
            inspector: inspector,
            guard: AgentPauseGuard.current(snapshot: snapshot))
        let selected = trees.flatMap(\.members)
        let mine = Set([getpid()] + snapshot.ancestors(of: getpid()).map(\.pid))
        let terminal = trees.count { $0.leader.isTerminal }
        let ownTreeSkipped = leaders.contains { mine.contains($0.leader.pid) }
        print("Live plan: \(leaders.count) verified leaders, \(trees.count) trees (\(terminal) terminal), "
            + "\(selected.count) processes; this test's own tree skipped: \(ownTreeSkipped)")
        for member in selected {
            #expect(member.process.pid > 1)
            #expect(!mine.contains(member.process.pid))
            let path = inspector.executablePath(member.process.pid) ?? ""
            #expect(!path.contains("/Orca.app/"), "An Orca process was selected")
        }
        let engine = AgentPauseEngine(
            store: PauseJournalStore(directory: pauseTestDirectory("live")),
            inspector: inspector,
            finder: finder,
            signals: RefusingSignals(),
            clock: SystemAgentPauseClock(),
            helper: nil,
            boot: { KernelProcessTable.bootSession() },
            measureInterval: 0.5)
        let plan = await engine.plan()
        print("Live plan: \(plan.targets.count) targets, \(Int(plan.totalCPUPercent))% CPU, "
            + "\(plan.totalResidentBytes / 1_048_576) MB, \(plan.midTurnCount) look mid-turn")
    }
}

/// Fails the test if anything tries to signal.
struct RefusingSignals: PauseSignalSending {
    func send(_ signal: PauseSignal, to pid: Int32) -> Int32 {
        Issue.record("The live plan test must never signal")
        return EPERM
    }
}
