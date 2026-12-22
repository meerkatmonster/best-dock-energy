import Darwin
import Foundation
import os
import Testing
import TokenBarPauseKit
@testable import TokenBarDock

struct AgentPauseSelectionTests {
    @Test
    func `only verified chat and terminal agents are selected`() throws {
        let fixture = OrcaFixture.makeListingLogin()
        let trees = fixture.trees()
        let ids = ["201-\(1_700_000_000_000_000 + 201)", "302-\(1_700_000_000_000_000 + 302)"]
        #expect(trees.map(\.id).sorted() == ids)

        let chat = try #require(trees.first { $0.leader.leader.pid == 201 })
        #expect(chat.leader.kind == .claude)
        #expect(!chat.leader.isTerminal)
        #expect(chat.leader.shell == nil)
        // Orca's watcher (202) and another user's process (206, 207) are left out; the rest is breadth-first.
        #expect(chat.members.map(\.process.pid) == [201, 203, 204, 205])
        #expect(chat.members.map(\.role) == [.leader, .member, .member, .member])

        let terminal = try #require(trees.first { $0.leader.leader.pid == 302 })
        #expect(terminal.leader.kind == .codex)
        #expect(terminal.leader.isTerminal)
        // The shell comes first, so it is stopped first and resumed last. Login is never included.
        #expect(terminal.members.map(\.process.pid) == [301, 302, 303])
        #expect(terminal.members.map(\.role) == [.shell, .leader, .member])
    }

    @Test
    func `no terminal agent is found today, because root's login is not listed`() throws {
        // `login` runs as root for the user, and the kernel call lists by effective user.
        let fixture = OrcaFixture.make()
        #expect(fixture.table.process(300)?.uid == 0)
        #expect(try !#require(fixture.table.processes()).contains { $0.uid != getuid() })
        #expect(fixture.trees().map(\.leader.leader.pid) == [201])
        #expect(try !#require(SystemAgentProcessInspector().processes()).contains { $0.uid != getuid() })
    }

    @Test
    func `processes that must never be paused are never selected`() {
        let fixture = OrcaFixture.makeListingLogin()
        let selected = Set(fixture.trees().flatMap(\.members).map(\.process.pid))
        // launchd, Orca and its helpers, caffeinate, the launcher and watcher, the idle terminal's login, zsh and
        // editor, the unsigned look-alike, the record mismatch, the non-Orca claude, and root-owned processes.
        for pid: Int32 in [1, 100, 101, 102, 200, 202, 206, 207, 300, 400, 401, 402, 500, 501, 600, 601, 700, 701] {
            #expect(!selected.contains(pid), "pid \(pid) must not be selected")
        }
    }

    @Test
    func `terminal agents can be left out`() {
        let fixture = OrcaFixture.makeListingLogin()
        let snapshot = AgentProcessSnapshot(fixture.table.processes() ?? [])
        let leaders = fixture.finder(includeTerminalAgents: false).leaders(in: snapshot, inspector: fixture.table)
        #expect(leaders.map(\.leader.pid) == [201])
    }

    @Test
    func `a chat leader needs a live record, an Orca parent and the record's owner above it`() {
        // The record is from another boot.
        var fixture = OrcaFixture.makeListingLogin()
        fixture.records = fixture.records.map { var record = $0; record.bootID = "other-boot"; return record }
        #expect(fixture.trees().map(\.leader.leader.pid) == [302])

        // The parent is not signed by Orca.
        fixture = OrcaFixture.makeListingLogin()
        fixture.trusted[200] = nil
        #expect(fixture.trees().map(\.leader.leader.pid) == [302])

        // The owner is not the Orca app (the terminal agent only needs an Orca-signed host).
        fixture = OrcaFixture.makeListingLogin()
        fixture.trusted[100] = [OrcaFixture.orcaTeamRequirement]
        #expect(fixture.trees().map(\.leader.leader.pid) == [302])

        // Without a boot ID nothing is trusted.
        fixture = OrcaFixture.makeListingLogin()
        let snapshot = AgentProcessSnapshot(fixture.table.processes() ?? [])
        var finder = fixture.finder()
        finder.bootID = { nil }
        #expect(finder.leaders(in: snapshot, inspector: fixture.table).isEmpty)

        // The runtime's signature is from the wrong team.
        fixture = OrcaFixture.makeListingLogin()
        fixture.trusted[201] = [.developerID(team: "ABCDE12345", identifier: "com.anthropic.claude-code")]
        #expect(fixture.trees().map(\.leader.leader.pid) == [302])
    }

    @Test
    func `a terminal agent needs a system shell under login under Orca`() {
        var fixture = OrcaFixture.makeListingLogin()
        fixture.trusted[300] = nil
        #expect(fixture.trees().map(\.leader.leader.pid) == [201])

        fixture = OrcaFixture.makeListingLogin()
        fixture.table.add(301, parent: 300, path: "/opt/homebrew/bin/fish")
        #expect(fixture.trees().map(\.leader.leader.pid) == [201])
    }

    @Test
    func `a tree that contains Token Bar itself is skipped whole`() {
        let fixture = OrcaFixture.makeListingLogin()
        fixture.table.add(800, parent: 204, path: "/Applications/Best Dock Energy.app/Contents/MacOS/CodexBar")
        let trees = fixture.trees(selfPID: 800)
        #expect(trees.map(\.leader.leader.pid) == [302])
    }

    @Test
    func `an agent started inside another agent's tree belongs to the outer tree`() throws {
        var fixture = OrcaFixture.makeListingLogin()
        // A verified chat leader whose launcher sits inside the first agent's tool shell.
        fixture.table.add(211, parent: 203, path: "/usr/libexec/fixture-launcher")
        let nested = fixture.table.add(212, parent: 211, path: "\(OrcaFixture.runtimes)/claude/9.9.9/claude")
        fixture.trust(211, [OrcaFixture.orcaTeamRequirement])
        fixture.trust(212, [OrcaFixture.claudeRequirement])
        let owner = try #require(fixture.table.process(100))
        fixture.records.append(OrcaProviderRecord(
            bootID: OrcaFixture.bootID,
            owner: owner.identity,
            leader: nested.identity,
            leaderParent: 211))
        let snapshot = AgentProcessSnapshot(fixture.table.processes() ?? [])
        #expect(fixture.finder().leaders(in: snapshot, inspector: fixture.table).map(\.leader.pid).contains(212))
        let trees = fixture.trees()
        #expect(trees.map(\.leader.leader.pid).sorted() == [201, 302])
        #expect(trees.first { $0.leader.leader.pid == 201 }?.members.map(\.process.pid).contains(212) == true)
    }

    @Test
    func `provider records decode only the fields the allowlist needs`() throws {
        let json = """
        {"version":1,"nonce":"n","hostname":"h","statePath":"/x","bootId":"boot-a",
         "owner":{"pid":672,"ppid":1,"pgid":672,"startedAt":"microsecond:1795893368:299020"},
         "leader":{"pid":98581,"ppid":98580,"pgid":98581,"startedAt":"microsecond:1795974839:000549"},
         "watcher":{"pid":98582,"ppid":98581,"pgid":98582,"startedAt":"microsecond:1795974839:961705"},
         "pgid":98581}
        """
        let record = try #require(OrcaProviderRecord.decode(Data(json.utf8)))
        #expect(record.bootID == "boot-a")
        #expect(record.owner == ProcessIdentity(pid: 672, startTime: 1_795_893_368_299_020))
        #expect(record.leader == ProcessIdentity(pid: 98581, startTime: 1_795_974_839_000_549))
        #expect(record.leaderParent == 98580)

        #expect(OrcaProviderRecord.startTime("second:1795893368") == nil)
        #expect(OrcaProviderRecord.startTime("microsecond:1795893368:1000000") == nil)
        #expect(OrcaProviderRecord.startTime("microsecond:-5:1") == nil)
        #expect(OrcaProviderRecord.decode(Data(#"{"bootId":"b","owner":{"pid":1}}"#.utf8)) == nil)
        #expect(OrcaProviderRecord.decode(Data("not json".utf8)) == nil)
    }

    @Test
    func `provider records from disk are filtered by boot`() throws {
        let directory = pauseTestDirectory("records")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func record(_ boot: String, pid: Int) -> Data {
            Data("""
            {"bootId":"\(boot)","owner":{"pid":10,"startedAt":"microsecond:1:2"},
             "leader":{"pid":\(pid),"ppid":11,"startedAt":"microsecond:3:4"}}
            """.utf8)
        }
        try record("now", pid: 20).write(to: directory.appendingPathComponent("a.json"))
        try record("before", pid: 21).write(to: directory.appendingPathComponent("b.json"))
        try Data("{}".utf8).write(to: directory.appendingPathComponent("c.json"))
        try record("now", pid: 22).write(to: directory.appendingPathComponent("d.txt"))
        let records = OrcaProviderRecord.load(from: directory, bootID: "now")
        #expect(records.map(\.leader.pid) == [20])
        #expect(OrcaProviderRecord.load(from: directory, bootID: nil).isEmpty)
    }

    @Test
    func `the app bundle prefix comes from the executable path`() {
        #expect(OrcaAgentLeaderFinder.appBundlePrefix(OrcaFixture.orcaApp) == "/Applications/Orca.app/")
        #expect(OrcaAgentLeaderFinder.appBundlePrefix(OrcaFixture.orcaHelper) == "/Applications/Orca.app/")
        #expect(OrcaAgentLeaderFinder.appBundlePrefix("/usr/bin/login") == nil)
        #expect(OrcaAgentLeaderFinder.appBundlePrefix(nil) == nil)
    }

    @Test
    func `the developer ID requirement pins the team`() {
        let text = AgentCodeRequirement.developerID(team: "ABCDE12345", identifier: "com.example.app").text
        #expect(text.hasPrefix("identifier \"com.example.app\" and anchor apple generic"))
        #expect(text.hasSuffix("certificate leaf[subject.OU] = \"ABCDE12345\""))
        #expect(AgentCodeRequirement.apple.text == "anchor apple")
    }

    @Test
    func `the pause guard protects launchd, Token Bar and its ancestors`() {
        let snapshot = AgentProcessSnapshot([
            KernelProcess(pid: 50, ppid: 1, uid: getuid(), startTime: 1, name: "a"),
            KernelProcess(pid: 60, ppid: 50, uid: getuid(), startTime: 1, name: "b"),
            KernelProcess(pid: 70, ppid: 60, uid: getuid(), startTime: 1, name: "me"),
            KernelProcess(pid: 80, ppid: 1, uid: getuid(), startTime: 1, name: "other"),
        ])
        let limits = AgentPauseGuard.current(snapshot: snapshot, selfPID: 70)
        #expect(limits.protected.isSuperset(of: [0, 1, 50, 60, 70]))
        #expect(limits.allows(KernelProcess(pid: 80, ppid: 1, uid: getuid(), startTime: 1, name: "other")))
        #expect(!limits.allows(KernelProcess(pid: 80, ppid: 1, uid: getuid() &+ 1, startTime: 1, name: "other")))
        #expect(!limits.allows(KernelProcess(pid: 81, ppid: 1, uid: getuid(), realUID: 0, startTime: 1, name: "x")))
    }
}

struct AgentPauseSelectionStateTests {
    @Test
    func `a terminal agent's shell is selected only while the agent is in the foreground`() {
        let fixture = OrcaFixture.makeListingLogin()
        #expect(fixture.trees().first { $0.leader.isTerminal }?.leader.shell?.pid == 301)
        // The user moved the agent to the background: its shell now runs other work.
        fixture.table.add(301, parent: 300, path: "/bin/zsh", foregroundGroup: 999)
        fixture.table.add(
            302,
            parent: 301,
            path: "\(OrcaFixture.runtimes)/codex/1.0.0/bin/codex",
            foregroundGroup: 999)
        let terminal = fixture.trees().first { $0.leader.isTerminal }
        #expect(terminal?.leader.shell == nil)
        #expect(terminal?.members.map(\.process.pid) == [302, 303])
        #expect(terminal?.members.first?.parent == fixture.table.process(301)?.identity)
    }

    @Test
    func `already-stopped agents and processes are never selected`() {
        let fixture = OrcaFixture.makeListingLogin()
        fixture.table.setStopped(302, true)
        fixture.table.setStopped(204, true)
        let trees = fixture.trees()
        #expect(trees.map(\.leader.leader.pid) == [201])
        // The stopped build is left out, but its running child is still part of the tree.
        #expect(trees.first?.members.map(\.process.pid) == [201, 203, 205])
    }

    @Test
    func `members carry their parent and depth for the stop-time checks`() throws {
        let fixture = OrcaFixture.makeListingLogin()
        let chat = try #require(fixture.trees().first { $0.leader.leader.pid == 201 })
        #expect(chat.members.map(\.depth) == [2, 3, 4, 5])
        #expect(chat.members.map { $0.parent?.pid } == [200, 201, 203, 204])
    }
}

/// Where an agent is installed neither selects it nor rules it out; everything else that ruled one out still does.
struct AgentPauseInstallLocationTests {
    /// The fixture with both agents running from where their makers' own installers put them.
    static func userInstalled() -> OrcaFixture {
        let fixture = OrcaFixture.makeListingLogin()
        fixture.table.setPath(201, OrcaFixture.userClaude)
        fixture.table.setPath(302, OrcaFixture.userCodex)
        return fixture
    }

    @Test
    func `the user's own copy of an agent is selected like Orca's managed one`() {
        let fixture = Self.userInstalled()
        let trees = fixture.trees()
        #expect(trees.map(\.leader.leader.pid) == [201, 302])
        #expect(trees.map(\.leader.kind) == [.claude, .codex])
        #expect(trees == OrcaFixture.makeListingLogin().trees())
        for tree in trees {
            #expect(fixture.finder().reverify(tree.leader, inspector: fixture.table))
        }
    }

    /// One reason an agent is left alone.
    struct Exclusion: CustomTestStringConvertible, Sendable {
        var testDescription: String
        /// The agents still selected.
        var expected: [Int32]
        var apply: @Sendable (inout OrcaFixture) -> Void

        init(_ name: String, leaves expected: [Int32], _ apply: @escaping @Sendable (inout OrcaFixture) -> Void) {
            self.testDescription = name
            self.expected = expected
            self.apply = apply
        }
    }

    static let chatExclusions: [Exclusion] = [
        Exclusion("Orca has no record of it", leaves: [302]) { $0.records = [] },
        Exclusion("the record is from another boot", leaves: [302]) { $0.records[0].bootID = "other-boot" },
        Exclusion("the record is about an earlier process with this pid", leaves: [302]) {
            $0.records[0].leader.startTime -= 1
        },
        Exclusion("the record names another parent", leaves: [302]) { $0.records[0].leaderParent = 199 },
        Exclusion("its parent is not signed by Orca", leaves: [302]) { $0.trusted[200] = nil },
        Exclusion("the record's owner is gone", leaves: [302]) { $0.records[0].owner.pid = 99 },
        Exclusion("the owner's pid was reused", leaves: [302]) { $0.records[0].owner.startTime -= 1 },
        Exclusion("the owner is not above it", leaves: [302]) {
            let other = $0.table.add(110, parent: 1, path: OrcaFixture.orcaApp)
            $0.trust(110, [OrcaFixture.orcaTeamRequirement, OrcaFixture.orcaAppRequirement])
            $0.records[0].owner = other.identity
        },
        Exclusion("the owner is another program of Orca's team", leaves: [302]) {
            $0.trusted[100] = [OrcaFixture.orcaTeamRequirement]
        },
        Exclusion("it is unsigned", leaves: [302]) { $0.trusted[201] = nil },
        Exclusion("another team signed it", leaves: [302]) {
            $0.trusted[201] = [.developerID(team: "ABCDE12345", identifier: "com.anthropic.claude-code")]
        },
        Exclusion("it is another program of the agent's maker", leaves: [302]) {
            $0.trusted[201] = [
                .developerID(team: "Q6L2SF6YDW", identifier: nil),
                .developerID(team: "Q6L2SF6YDW", identifier: "com.example.other-tool"),
            ]
        },
        Exclusion("its executable cannot be read", leaves: [302]) { $0.table.setPath(201, nil) },
        Exclusion("it runs from Orca's own app", leaves: [302]) { $0.table.setPath(201, OrcaFixture.orcaHelper) },
        Exclusion("it is already stopped", leaves: [302]) { $0.table.setStopped(201, true) },
        Exclusion("it belongs to another user", leaves: [302]) {
            $0.table.add(201, parent: 200, path: OrcaFixture.userClaude, uid: 0)
        },
    ]

    static let terminalExclusions: [Exclusion] = [
        Exclusion("its shell is not a system shell", leaves: [201]) { $0.table.setPath(301, "/opt/homebrew/bin/fish") },
        Exclusion("its shell is not Apple's", leaves: [201]) { $0.trusted[301] = nil },
        Exclusion("its shell is stopped", leaves: [201]) { $0.table.setStopped(301, true) },
        Exclusion("there is no login above the shell", leaves: [201]) { $0.table.reparent(301, to: 100) },
        Exclusion("login is another program", leaves: [201]) { $0.table.setPath(300, "/usr/local/bin/login") },
        Exclusion("login is not Apple's", leaves: [201]) { $0.trusted[300] = nil },
        Exclusion("the terminal is not Orca's", leaves: [201]) {
            $0.table.add(120, parent: 1, path: "/Applications/Other Terminal.app/Contents/MacOS/Terminal")
            $0.table.reparent(300, to: 120)
        },
        Exclusion("it is unsigned", leaves: [201]) { $0.trusted[302] = nil },
        Exclusion("it is another program of the agent's maker", leaves: [201]) {
            $0.trusted[302] = [.developerID(team: "2DC432GLL2", identifier: "codex-helper")]
        },
        Exclusion("it is already stopped", leaves: [201]) { $0.table.setStopped(302, true) },
        Exclusion("it belongs to another user", leaves: [201]) {
            $0.table.add(302, parent: 301, path: OrcaFixture.userCodex, uid: 0)
        },
    ]

    @Test(arguments: chatExclusions + terminalExclusions)
    func `an agent is left alone wherever it is installed when`(_ exclusion: Exclusion) {
        for make in [OrcaFixture.makeListingLogin, Self.userInstalled] {
            var fixture = make()
            exclusion.apply(&fixture)
            #expect(fixture.trees().map(\.leader.leader.pid) == exclusion.expected)
        }
    }

    @Test
    func `the check before a stop is as strict as the plan's`() throws {
        let fixture = Self.userInstalled()
        let leader = try #require(fixture.trees().first { $0.leader.leader.pid == 201 }).leader
        func reverify(_ change: (inout OrcaFixture) -> Void) -> Bool {
            var fixture = Self.userInstalled()
            change(&fixture)
            return fixture.finder().reverify(leader, inspector: fixture.table)
        }
        #expect(reverify { _ in })
        // The team alone, the other agent's signature, and no signature.
        #expect(!reverify { $0.trusted[201] = [.developerID(team: "Q6L2SF6YDW", identifier: nil)] })
        #expect(!reverify { $0.trusted[201] = [OrcaFixture.codexRequirement] })
        #expect(!reverify { $0.trusted[201] = nil })
        #expect(!reverify { $0.table.setPath(201, OrcaFixture.orcaHelper) })
        #expect(!reverify { $0.table.setPath(201, nil) })
        #expect(!reverify { $0.table.remove(201) })
    }

    @Test
    func `signatures are checked only where a record or an Orca terminal points`() {
        var fixture = Self.userInstalled()
        // A hundred chat agents, each with its launcher, and a busy Mac around them.
        let owner = fixture.records[0].owner
        for index in 0..<100 {
            let launcher = Int32(2000 + index * 2)
            fixture.table.add(launcher, parent: 100, path: OrcaFixture.providerExec)
            let agent = fixture.table.add(launcher + 1, parent: launcher, path: OrcaFixture.userClaude)
            fixture.trust(launcher, [OrcaFixture.orcaTeamRequirement])
            fixture.trust(launcher + 1, [OrcaFixture.claudeRequirement])
            fixture.records.append(OrcaProviderRecord(
                bootID: OrcaFixture.bootID,
                owner: owner,
                leader: agent.identity,
                leaderParent: launcher))
        }
        for index in 0..<2000 {
            fixture.table.add(Int32(5000 + index), parent: index % 2 == 0 ? 1 : 203, path: OrcaFixture.userClaude)
        }
        let checked = OSAllocatedUnfairLock(initialState: [Int32]())
        var finder = fixture.finder()
        finder.verifier = FakeVerifier(trusted: fixture.trusted) { pid, _ in checked.withLock { $0.append(pid) } }
        let snapshot = AgentProcessSnapshot(fixture.table.processes() ?? [])
        #expect(finder.leaders(in: snapshot, inspector: fixture.table).count == 102)

        let pids = checked.withLock { $0 }
        #expect(!pids.contains { $0 >= 5000 })
        // Launcher, owner and agent for each chat, and a few for the two terminals.
        #expect(pids.count <= 101 * 3 + 12)
    }

    @Test
    func `an agent's path decides only which signature is asked about first`() throws {
        // Codex in the terminal, at a path that names it, and at one that names the other agent.
        for (path, asked) in [(OrcaFixture.userCodex, 1), ("/Users/fixture-user/claude/bin/tool", 2)] {
            var fixture = OrcaFixture.makeListingLogin()
            fixture.table.setPath(302, path)
            let checked = OSAllocatedUnfairLock(initialState: 0)
            var finder = fixture.finder()
            finder.verifier = FakeVerifier(trusted: fixture.trusted) { pid, _ in
                if pid == 302 { checked.withLock { $0 += 1 } }
            }
            let snapshot = AgentProcessSnapshot(fixture.table.processes() ?? [])
            let leaders = finder.leaders(in: snapshot, inspector: fixture.table)
            #expect(try #require(leaders.first { $0.leader.pid == 302 }).kind == .codex)
            #expect(checked.withLock { $0 } == asked)
        }
    }

    @Test
    func `only a passed signature check is remembered`() throws {
        let me = try #require(KernelProcessTable.process(getpid())).identity
        let asked = OSAllocatedUnfairLock(initialState: 0)
        // Fails once, as when the Security framework cannot answer.
        let verifier = SecurityCodeVerifier { _, _ in asked.withLock { $0 += 1
            return $0 > 1
        } }
        #expect(!verifier.process(me, satisfies: .apple))
        #expect(verifier.process(me, satisfies: .apple))
        #expect(verifier.process(me, satisfies: .apple))
        #expect(asked.withLock { $0 } == 2)
        // Another requirement, and another process with this pid, are questions of their own.
        #expect(verifier.process(me, satisfies: .developerID(team: "ABCDE12345", identifier: nil)))
        #expect(asked.withLock { $0 } == 3)
        #expect(!verifier.process(ProcessIdentity(pid: me.pid, startTime: 1), satisfies: .apple))
    }

    @Test
    func `a plan counts the recorded agents it leaves out`() async {
        func leftOut(_ change: (inout OrcaFixture) -> Void) async -> Int {
            var fixture = Self.userInstalled()
            change(&fixture)
            let store = PauseJournalStore(directory: pauseTestDirectory("left-out"))
            let engine = fixture.engine(store: store, signals: RecordingSignals(table: fixture.table))
            let plan = await engine.plan()
            #expect(plan.alreadyStoppedCount == (fixture.table.process(201)?.isStopped == true ? 1 : 0))
            return plan.leftOutCount
        }
        #expect(await leftOut { _ in } == 0)
        #expect(await leftOut { $0.trusted[201] = nil } == 1)
        // Stopped by the user: it is not running, so nothing is said about it.
        #expect(await leftOut { $0.table.setStopped(201, true) } == 0)
        // Not running any more, or a record from before the last restart.
        #expect(await leftOut { $0.table.remove(201) } == 0)
        #expect(await leftOut { $0.trusted[201] = nil
            $0.records[0].bootID = "other-boot"
        } == 0)
    }
}
