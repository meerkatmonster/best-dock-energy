import Darwin
import Foundation
import TokenBarPauseKit

// MARK: - Which processes a pause may touch

// Selection is an allowlist built from verified facts, never a name pattern. A process is paused only when it is:
// - owned by this user, and
// - a verified agent leader, a descendant of one, or (for a terminal agent) the shell directly above one.
//
// A chat leader is verified when all of these hold:
// - Orca's own record of it in `provider-processes/*.json` is from this boot and names its pid with the kernel's
//   start time, to the microsecond;
// - its running code is signed by a known agent's maker, with that agent's signing identifier (`AgentRuntime`);
// - its parent is signed by Orca's team, and the record's owner is a live Orca app process (identifier and team)
//   above it.
//
// A terminal leader is verified when its signature passes the same check, and it runs in a system shell, under
// `/usr/bin/login`, under a process signed by Orca's team. Its shell is paused with it (first to stop,
// last to resume) only while the agent is the terminal's foreground job: then the shell is just waiting for it, and
// stopping the agent alone would let job control take the terminal back. When the agent runs in the background the
// shell may be busy with the user's own work, so only the agent's subtree is paused.
//
// Where an agent is installed says nothing either way: Orca starts the user's own copy when there is one
// (`~/.local/bin/claude`, Homebrew) and otherwise its managed copy, and the maker signs both alike. A path, a name or
// a signature alone never selects anything.
//
// Signature checks are the slow part, so they come last: only a process that Orca's record or an Orca-style terminal
// already points at is checked, never the rest of the process table.
//
// Processes already stopped (by the user's job control, for example) are never selected, so a resume never starts
// them. At stop time every process is checked again: its identity, its parent, its executable (outside the excluded
// bundles), and for leaders the code signature.
//
// Never selected, whatever the tree looks like: pid 1, this process and its ancestors (a tree that contains them is
// skipped whole), other users' processes, and anything inside Orca's app bundle (its helpers, renderers, daemon and the
// provider watcher) together with everything below it.

/// An agent runtime the allowlist trusts.
struct AgentRuntime: Sendable, Equatable {
    var kind: OrcaAgentKind
    /// The Developer ID team that signs it.
    var team: String
    /// The signing identifier its maker gives it. The team alone would also admit the maker's other programs.
    var identifier: String

    /// What the running process's signature must satisfy.
    var requirement: AgentCodeRequirement {
        .developerID(team: self.team, identifier: self.identifier)
    }
}

struct AgentPauseAllowlist: Sendable, Equatable {
    /// `~/Library/Application Support/orca`.
    var orcaDataDirectory: URL
    var orcaTeam: String
    var orcaIdentifier: String
    var runtimes: [AgentRuntime]
    var shells: Set<String>
    var loginPath: String
    var includeTerminalAgents: Bool

    static func orca(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self {
        Self(
            orcaDataDirectory: home.appendingPathComponent("Library/Application Support/orca", isDirectory: true),
            orcaTeam: "6CX3WHS9HZ",
            orcaIdentifier: "com.stablyai.orca",
            runtimes: [
                // Provider-specific by design: each runtime is matched by its maker's team and signing identifier.
                AgentRuntime(kind: .claude, team: "Q6L2SF6YDW", identifier: "com.anthropic.claude-code"),
                AgentRuntime(kind: .codex, team: "2DC432GLL2", identifier: "codex"),
            ],
            shells: ["/bin/zsh", "/bin/bash", "/bin/sh", "/bin/dash", "/bin/ksh", "/bin/tcsh", "/bin/csh"],
            loginPath: "/usr/bin/login",
            includeTerminalAgents: true)
    }

    var providerProcessesDirectory: URL {
        self.orcaDataDirectory.appendingPathComponent("provider-processes", isDirectory: true)
    }
}

/// A verified agent process: the root of one tree to pause.
struct AgentLeader: Sendable, Equatable {
    var leader: KernelProcess
    /// A terminal agent's shell, stopped first and resumed last. Nil for chats and background terminal agents.
    var shell: KernelProcess?
    var kind: OrcaAgentKind
    var isTerminal: Bool
    /// Path prefixes (app bundles) whose processes, and everything below them, are never paused.
    var excludedPathPrefixes: [String]

    var id: String {
        "\(self.leader.pid)-\(self.leader.startTime)"
    }
}

/// Finds verified leaders. The real one checks Orca's records and code signatures; tests inject their own.
protocol AgentLeaderFinding: Sendable {
    func leaders(in snapshot: AgentProcessSnapshot, inspector: any AgentProcessInspecting) -> [AgentLeader]
    /// Checks again, right before the leader is stopped, that its running image is still the verified agent.
    func reverify(_ leader: AgentLeader, inspector: any AgentProcessInspecting) -> Bool
    /// The live processes Orca itself recorded as agents, verified or not, so a plan can say how many it leaves out.
    func recordedAgents(in snapshot: AgentProcessSnapshot) -> Set<ProcessIdentity>
}

extension AgentLeaderFinding {
    func reverify(_ leader: AgentLeader, inspector: any AgentProcessInspecting) -> Bool { true }

    func recordedAgents(in snapshot: AgentProcessSnapshot) -> Set<ProcessIdentity> { [] }
}

// MARK: - Orca's provider records

struct OrcaProviderRecord: Sendable, Equatable {
    var bootID: String
    var owner: ProcessIdentity
    var leader: ProcessIdentity
    var leaderParent: Int32

    /// Decodes only the fields the allowlist needs. Anything else in the file is ignored.
    static func decode(_ data: Data) -> Self? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let bootID = root["bootId"] as? String,
              let owner = root["owner"] as? [String: Any],
              let leader = root["leader"] as? [String: Any],
              let ownerIdentity = identity(owner),
              let leaderIdentity = identity(leader),
              let leaderParent = (leader["ppid"] as? NSNumber)?.int32Value
        else { return nil }
        return Self(bootID: bootID, owner: ownerIdentity, leader: leaderIdentity, leaderParent: leaderParent)
    }

    private static func identity(_ entry: [String: Any]) -> ProcessIdentity? {
        guard let pid = (entry["pid"] as? NSNumber)?.int32Value, pid > 1,
              let started = entry["startedAt"] as? String,
              let startTime = self.startTime(started)
        else { return nil }
        return ProcessIdentity(pid: pid, startTime: startTime)
    }

    /// Parses `microsecond:<seconds>:<microseconds>`. Any other resolution is rejected, so a format change makes the
    /// allowlist find nothing rather than guess.
    static func startTime(_ text: String) -> Int64? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "microsecond",
              let seconds = Int64(parts[1]), seconds > 0,
              let micros = Int64(parts[2]), (0..<1_000_000).contains(micros)
        else { return nil }
        return seconds * 1_000_000 + micros
    }

    /// Reads every record in `directory` from this boot. Skips unreadable or oversized files.
    static func load(from directory: URL, bootID: String?) -> [OrcaProviderRecord] {
        guard let bootID,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        else { return [] }
        var records: [OrcaProviderRecord] = []
        for name in names.sorted().prefix(2000) where name.hasSuffix(".json") {
            let url = directory.appendingPathComponent(name)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  (attributes[.size] as? NSNumber)?.intValue ?? .max <= 64 * 1024,
                  let data = try? Data(contentsOf: url),
                  let record = Self.decode(data), record.bootID == bootID
            else { continue }
            records.append(record)
        }
        return records
    }
}

// MARK: - The real leader finder

struct OrcaAgentLeaderFinder: AgentLeaderFinding {
    var allowlist: AgentPauseAllowlist
    var verifier: any AgentCodeVerifying
    var bootID: @Sendable () -> String?
    var records: @Sendable (URL, String?) -> [OrcaProviderRecord] = { OrcaProviderRecord.load(from: $0, bootID: $1) }

    func leaders(in snapshot: AgentProcessSnapshot, inspector: any AgentProcessInspecting) -> [AgentLeader] {
        guard let bootID = self.bootID() else { return [] }
        let recordsByLeader = self.recordsByLeader(bootID)
        var paths = PathCache(inspector: inspector)
        var leaders: [AgentLeader] = []
        for process in snapshot.byPID.values.sorted(by: { $0.pid < $1.pid }) where process.pid > 1 {
            guard let parent = snapshot.parent(of: process) else { continue }
            let leader = if let record = recordsByLeader[process.identity] {
                self.chatLeader(process, parent: parent, record: record, in: snapshot, paths: &paths)
            } else {
                self.terminalLeader(process, shell: parent, in: snapshot, paths: &paths)
            }
            if let leader { leaders.append(leader) }
        }
        return leaders
    }

    private func recordsByLeader(_ bootID: String) -> [ProcessIdentity: OrcaProviderRecord] {
        let records = self.records(self.allowlist.providerProcessesDirectory, bootID).filter { $0.bootID == bootID }
        return Dictionary(records.map { ($0.leader, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Chat agent: Orca's record, an Orca-signed parent, and the record's owner above it.
    private func chatLeader(
        _ process: KernelProcess,
        parent: KernelProcess,
        record: OrcaProviderRecord,
        in snapshot: AgentProcessSnapshot,
        paths: inout PathCache)
        -> AgentLeader?
    {
        guard record.leaderParent == process.ppid,
              let owner = snapshot.process(record.owner.pid), owner.startTime == record.owner.startTime,
              snapshot.ancestors(of: process.pid).contains(owner),
              let bundle = Self.appBundlePrefix(paths[owner.pid]),
              self.verifier.process(parent.identity, satisfies: self.orcaTeam),
              self.verifier.process(owner.identity, satisfies: self.orcaApp),
              let runtime = self.runtime(of: process, outside: bundle, paths: &paths)
        else { return nil }
        return AgentLeader(
            leader: process,
            shell: nil,
            kind: runtime.kind,
            isTerminal: false,
            excludedPathPrefixes: [bundle])
    }

    /// Terminal agent: a system shell, under login, under an Orca-signed process.
    private func terminalLeader(
        _ process: KernelProcess,
        shell: KernelProcess,
        in snapshot: AgentProcessSnapshot,
        paths: inout PathCache)
        -> AgentLeader?
    {
        guard self.allowlist.includeTerminalAgents, !shell.isStopped,
              let shellPath = paths[shell.pid], self.allowlist.shells.contains(shellPath),
              let login = snapshot.parent(of: shell), paths[login.pid] == self.allowlist.loginPath,
              let host = snapshot.parent(of: login), host.pid > 1,
              let bundle = Self.appBundlePrefix(paths[host.pid]),
              self.verifier.process(host.identity, satisfies: self.orcaTeam),
              self.verifier.process(login.identity, satisfies: .apple),
              self.verifier.process(shell.identity, satisfies: .apple),
              let runtime = self.runtime(of: process, outside: bundle, paths: &paths)
        else { return nil }
        // The shell is paused only while the agent is its terminal's foreground job.
        let foreground = process.terminalForegroundGroup
        let isForeground = foreground > 0 && process.pgid == foreground
            && shell.terminalForegroundGroup == foreground
        return AgentLeader(
            leader: process,
            shell: isForeground ? shell : nil,
            kind: runtime.kind,
            isTerminal: true,
            excludedPathPrefixes: [bundle])
    }

    private var orcaTeam: AgentCodeRequirement {
        .developerID(team: self.allowlist.orcaTeam, identifier: nil)
    }

    private var orcaApp: AgentCodeRequirement {
        .developerID(team: self.allowlist.orcaTeam, identifier: self.allowlist.orcaIdentifier)
    }

    /// The agent `process` is, by its running code's team and signing identifier. Nil inside `bundle`, Orca's own app.
    private func runtime(
        of process: KernelProcess,
        outside bundle: String,
        paths: inout PathCache)
        -> AgentRuntime?
    {
        guard let path = paths[process.pid], !path.hasPrefix(bundle) else { return nil }
        // The path only says which to ask about first: a check that fails is not remembered, and each takes a while.
        let named = path.lowercased()
        let likely = self.allowlist.runtimes.filter { named.contains($0.kind.rawValue) }
        return (likely + self.allowlist.runtimes.filter { !likely.contains($0) })
            .first { self.verifier.process(process.identity, satisfies: $0.requirement) }
    }

    func reverify(_ leader: AgentLeader, inspector: any AgentProcessInspecting) -> Bool {
        guard let path = inspector.executablePath(leader.leader.pid),
              !leader.excludedPathPrefixes.contains(where: { path.hasPrefix($0) }),
              let runtime = self.allowlist.runtimes.first(where: { $0.kind == leader.kind })
        else { return false }
        return self.verifier.process(leader.leader.identity, satisfies: runtime.requirement)
    }

    func recordedAgents(in snapshot: AgentProcessSnapshot) -> Set<ProcessIdentity> {
        guard let bootID = self.bootID() else { return [] }
        return Set(self.recordsByLeader(bootID).keys.filter { identity in
            guard let process = snapshot.process(identity.pid) else { return false }
            return process.startTime == identity.startTime && !process.isZombie
        })
    }

    /// Executable paths, each read once per search.
    private struct PathCache {
        let inspector: any AgentProcessInspecting
        private var known: [Int32: String?] = [:]

        init(inspector: any AgentProcessInspecting) {
            self.inspector = inspector
        }

        subscript(pid: Int32) -> String? {
            mutating get {
                if let cached = self.known[pid] { return cached }
                let value = self.inspector.executablePath(pid)
                self.known[pid] = .some(value)
                return value
            }
        }
    }

    /// `/Applications/Orca.app/` for `/Applications/Orca.app/Contents/MacOS/Orca`; nil outside an app bundle.
    static func appBundlePrefix(_ path: String?) -> String? {
        guard let path, let range = path.range(of: ".app/Contents/") else { return nil }
        return String(path[..<range.lowerBound]) + ".app/"
    }
}

// MARK: - Trees

/// One agent's processes in stop order: the shell (terminal agents), the leader, then descendants breadth-first.
struct AgentTree: Sendable, Equatable {
    var leader: AgentLeader
    var members: [Member]

    struct Member: Sendable, Equatable {
        var process: KernelProcess
        var role: PausedProcess.Role
        /// The parent it must still have when it is stopped.
        var parent: ProcessIdentity?
        /// Ancestors below pid 1 when selected.
        var depth: Int
    }

    var id: String {
        self.leader.id
    }
}

/// Hard limits applied to every tree, whatever found the leader.
struct AgentPauseGuard: Sendable {
    var uid: UInt32
    /// This process and its ancestors.
    var protected: Set<Int32>

    static func current(snapshot: AgentProcessSnapshot, selfPID: Int32 = getpid(), uid: UInt32 = getuid()) -> Self {
        var protected: Set<Int32> = [0, 1, selfPID]
        for ancestor in snapshot.ancestors(of: selfPID) {
            protected.insert(ancestor.pid)
        }
        if selfPID == getpid() {
            // Covers a parent missing from the snapshot (another user's, for example).
            protected.insert(getppid())
        }
        return Self(uid: uid, protected: protected)
    }

    func allows(_ process: KernelProcess) -> Bool {
        process.pid > 1 && !self.protected.contains(process.pid) && process.uid == self.uid
            && process.realUID == self.uid
    }
}

enum AgentTreeBuilder {
    static func trees(
        leaders: [AgentLeader],
        snapshot: AgentProcessSnapshot,
        inspector: any AgentProcessInspecting,
        guard limits: AgentPauseGuard)
        -> [AgentTree]
    {
        var trees: [AgentTree] = []
        for var leader in leaders {
            // An agent someone else already stopped is left alone, and so is a stopped shell.
            guard limits.allows(leader.leader), !leader.leader.isStopped,
                  snapshot.process(leader.leader.pid) == leader.leader
            else { continue }
            if let shell = leader.shell, !limits.allows(shell) || shell.isStopped { leader.shell = nil }
            // Skip the whole tree if Token Bar itself runs inside it.
            let everything = snapshot.descendants(of: leader.leader) { _ in false }
            if everything.contains(where: { limits.protected.contains($0.pid) }) { continue }

            func member(_ process: KernelProcess, _ role: PausedProcess.Role) -> AgentTree.Member {
                AgentTree.Member(
                    process: process,
                    role: role,
                    parent: snapshot.parent(of: process)?.identity,
                    depth: snapshot.depth(of: process.pid))
            }
            var members: [AgentTree.Member] = []
            if let shell = leader.shell { members.append(member(shell, .shell)) }
            members.append(member(leader.leader, .leader))
            for process in self.descendants(of: leader, snapshot: snapshot, inspector: inspector, guard: limits) {
                members.append(member(process, .member))
            }
            trees.append(AgentTree(leader: leader, members: members))
        }
        // A leader inside another leader's tree (an agent started by an agent's tool) belongs to the outer tree.
        let nested = Set(trees.flatMap { tree in tree.members.dropFirst(tree.leader.shell == nil ? 1 : 2) }
            .map(\.process.pid))
        return trees.filter { !nested.contains($0.leader.leader.pid) }
    }

    /// The leader's descendants that may be paused, parents before children. Processes that are already stopped are
    /// left out (their children are still considered).
    static func descendants(
        of leader: AgentLeader,
        snapshot: AgentProcessSnapshot,
        inspector: any AgentProcessInspecting,
        guard limits: AgentPauseGuard)
        -> [KernelProcess]
    {
        snapshot.descendants(of: leader.leader) { process in
            !self.mayPause(process, leader: leader, inspector: inspector, guard: limits)
        }
        .filter { !$0.isStopped }
    }

    /// Whether `process` may be paused as part of `leader`'s tree: allowed by the guard and not inside an excluded
    /// bundle. Checked at selection and again right before each stop, since an `exec` can change the image.
    static func mayPause(
        _ process: KernelProcess,
        leader: AgentLeader,
        inspector: any AgentProcessInspecting,
        guard limits: AgentPauseGuard)
        -> Bool
    {
        guard limits.allows(process), !process.isZombie else { return false }
        guard !leader.excludedPathPrefixes.isEmpty else { return true }
        // A process whose executable cannot be read is kept only when nothing is excluded by path.
        guard let path = inspector.executablePath(process.pid) else { return false }
        return !leader.excludedPathPrefixes.contains { path.hasPrefix($0) }
    }
}
