import AppKit
import Foundation
import Testing
@testable import TokenBarDock

/// Fixtures use made-up workspace names only.
@MainActor
struct AgentPauseMenuTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Menu subtitles exist from macOS 14.4; the menu folds them into the title before that.
    static func subtitle(_ item: NSMenuItem?) -> String? {
        guard let item else { return nil }
        if #available(macOS 14.4, *) { return item.subtitle }
        return nil
    }

    static let gigabyte: UInt64 = 1_073_741_824

    static func target(_ name: String?, cpu: Double, gigabytes: Double, terminal: Bool = false) -> AgentPauseTarget {
        AgentPauseTarget(
            id: "\(name ?? "none")-\(cpu)",
            kind: terminal ? .codex : .claude,
            workspaceName: name,
            isTerminalAgent: terminal,
            processCount: 4,
            cpuPercent: cpu,
            residentBytes: UInt64(gigabytes * Double(self.gigabyte)))
    }

    final class Recorder {
        var paused: [AgentPauseDuration] = []
        var resumed = 0
    }

    static func menu(
        _ state: AgentPauseState,
        plan: AgentPausePlan,
        unpausable: UnpausableAgents? = UnpausableAgents(count: 0),
        recorder: Recorder = Recorder()) -> NSMenu
    {
        AgentPauseMenu.make(
            state: state,
            plan: plan,
            unpausable: unpausable,
            now: self.now,
            actions: AgentPauseMenuActions(
                pause: { recorder.paused.append($0) },
                resume: { recorder.resumed += 1 }))
    }

    static func choose(_ item: NSMenuItem) {
        guard let action = item.action, let target = item.target as? NSObject else { return }
        target.perform(action, with: item)
    }

    static func plan(_ targets: [AgentPauseTarget]) -> AgentPausePlan {
        AgentPausePlan(targets: targets, takenAt: self.now)
    }

    @Test
    func `the plan header totals agents, cpu and memory`() {
        let plan = Self.plan([
            Self.target("harbor-fix", cpu: 330, gigabytes: 3),
            Self.target("track-b", cpu: 331, gigabytes: 2.9),
        ])
        #expect(AgentPauseMenu
            .header(plan, unpausable: UnpausableAgents(count: 0)) == "Pause 2 agents · 661% CPU · 5.9 GB")
        #expect(AgentPauseMenu.header(
            Self.plan([Self.target(nil, cpu: 4, gigabytes: 0.25)]),
            unpausable: UnpausableAgents(count: 0))
            == "Pause 1 agent · 4% CPU · 256 MB")
    }

    @Test
    func `targets are listed busiest first and more than six collapse into a count`() {
        let targets = (0..<9).map { Self.target("ws-\($0)", cpu: Double($0 * 10), gigabytes: 1) }
        let rows = AgentPauseMenu.targetRows(Self.plan(targets))

        #expect(rows.count == AgentPauseMenu.maximumTargetRows)
        #expect(rows.first?.label == "ws-8 · Claude")
        #expect(rows.first?.value == "80% CPU · 1.0 GB")
        #expect(rows.last?.label == "… 4 more")

        let six = AgentPauseMenu.targetRows(Self.plan(Array(targets.prefix(6))))
        #expect(six.count == 6)
        #expect(!six.contains { $0.label.hasPrefix("…") })
    }

    @Test
    func `terminal agents and unmatched trees are labelled plainly`() {
        #expect(AgentPauseMenu.label(for: Self.target("track-a", cpu: 1, gigabytes: 1, terminal: true))
            == "track-a · Codex in a terminal")
        #expect(AgentPauseMenu.label(for: Self.target(nil, cpu: 1, gigabytes: 1)) == "Claude")
    }

    @Test
    func `until i resume comes first, then the timed pauses shortest first, with no subtitles`() throws {
        let recorder = Recorder()
        let plan = Self.plan([Self.target("harbor-fix", cpu: 50, gigabytes: 1)])
        let menu = Self.menu(.running, plan: plan, recorder: recorder)
        let choices = menu.items.filter { $0.title.hasPrefix("Pause ") && $0.action != nil }

        #expect(choices.map(\.title) == [
            "Pause Until I Resume",
            "Pause for 15 Minutes",
            "Pause for 45 Minutes",
            "Pause for 90 Minutes",
        ])
        #expect(choices.allSatisfy { (Self.subtitle($0) ?? "").isEmpty })
        let allChoicesEnabled = choices.allSatisfy(\.isEnabled)
        #expect(allChoicesEnabled)

        let first = try #require(choices.first)
        Self.choose(first)
        #expect(recorder.paused == [.untilResumed])
    }

    @Test
    func `the menu explains what pausing frees and what a long pause can cost`() {
        let menu = Self.menu(.running, plan: Self.plan([Self.target("a", cpu: 1, gigabytes: 1)]))
        let notes = menu.items.compactMap { item -> String? in
            guard let item = item as? SystemStatsReadOnlyItem, case let .note(text, _) = item.content else {
                return nil
            }
            return text.replacingOccurrences(of: "\n", with: " ")
        }
        #expect(notes.contains(AgentPauseMenu.explanation))
        #expect(AgentPauseMenu.explanation.contains("Frees CPU now"))
        #expect(AgentPauseMenu.explanation.contains("as macOS needs it"))
        // The known costs of a long pause.
        #expect(AgentPauseMenu.explanation.contains("interrupt a streaming reply or time out a command"))
    }

    @Test
    func `with nothing to pause the durations are disabled`() {
        let menu = Self.menu(.running, plan: Self.plan([]))
        let choices = menu.items.filter { $0.title.hasPrefix("Pause ") && $0.action != nil }
        #expect(!choices.isEmpty)
        #expect(choices.allSatisfy { !$0.isEnabled })
        #expect(AgentPauseMenu
            .header(Self.plan([]), unpausable: UnpausableAgents(count: 0)) == "No Orca agents are running")
    }

    static func notes(_ menu: NSMenu) -> [String] {
        menu.items.compactMap { item in
            guard let item = item as? SystemStatsReadOnlyItem, case let .note(text, _) = item.content else {
                return nil
            }
            return text
        }
    }

    @Test
    func `agents that cannot be paused are said to be, and none running only when none are`() {
        // Nothing can be paused, but agents run.
        #expect(Self.notes(Self.menu(.running, plan: Self.plan([]), unpausable: UnpausableAgents(count: 2))).first
            == "2 agents cannot be paused")
        #expect(Self.notes(Self.menu(.running, plan: Self.plan([]), unpausable: UnpausableAgents(count: 1))).first
            == "1 agent cannot be paused")
        // Not known: say what was found, not that nothing runs.
        #expect(Self.notes(Self.menu(.running, plan: Self.plan([]), unpausable: nil)).first
            == "No running agents were found to pause.")
        #expect(Self.notes(Self.menu(.running, plan: Self.plan([]), unpausable: UnpausableAgents(count: 0))).first
            == "No Orca agents are running")

        // Some can and some cannot.
        let some = Self.plan([Self.target("harbor-fix", cpu: 4, gigabytes: 1)])
        let notes = Self.notes(Self.menu(.running, plan: some, unpausable: UnpausableAgents(count: 2)))
        #expect(notes.first == "Pause 1 agent · 4% CPU · 1.0 GB")
        #expect(notes.contains("2 agents cannot be paused"))
        let more = UnpausableAgents(count: 2, isAtLeast: true)
        #expect(Self.notes(Self.menu(.running, plan: some, unpausable: more))
            .contains("At least 2 agents cannot be paused"))
        for unpausable in [UnpausableAgents(count: 0), nil] {
            let notes = Self.notes(Self.menu(.running, plan: some, unpausable: unpausable))
            #expect(!notes.contains { $0.contains("cannot be paused") })
        }
    }

    @Test
    func `while paused the menu offers resume and the elapsed time`() throws {
        let recorder = Recorder()
        let state = AgentPauseState.paused(since: Self.now.addingTimeInterval(-50 * 60), resumesAt: nil, agentCount: 3)
        let menu = Self.menu(state, plan: Self.plan([]), recorder: recorder)
        let resume = try #require(menu.items.first { $0.title == "Resume All Agents" })

        #expect(AgentPauseMenu.statusLine(state, now: Self.now) == "3 agents paused for 50 min")
        #expect(!menu.items.contains { $0.title.hasPrefix("Pause for") })
        Self.choose(resume)
        #expect(recorder.resumed == 1)
    }

    @Test
    func `a long untimed pause says how long once`() {
        let state = AgentPauseState.paused(since: Self.now.addingTimeInterval(-52 * 60), resumesAt: nil, agentCount: 2)
        let menu = Self.menu(state, plan: Self.plan([]))
        let notes = menu.items.compactMap { item -> String? in
            guard let item = item as? SystemStatsReadOnlyItem, case let .note(text, _) = item.content else {
                return nil
            }
            return text
        }
        #expect(notes == ["2 agents paused for 52 min"])
    }

    @Test
    func `duration titles read naturally`() {
        #expect(AgentPauseMenu.title(for: .minutes(1)) == "Pause for 1 Minute")
        #expect(AgentPauseMenu.title(for: .minutes(60)) == "Pause for 1 Hour")
        #expect(AgentPauseMenu.title(for: .minutes(120)) == "Pause for 2 Hours")
    }

    // MARK: - Reminder

    @Test
    func `only an untimed pause reminds, and only after forty five minutes`() {
        let since = Self.now.addingTimeInterval(-AgentPauseDuration.reminderAfter)
        let untimed = AgentPauseState.paused(since: since, resumesAt: nil, agentCount: 2)
        let timed = AgentPauseState.paused(since: since, resumesAt: Self.now.addingTimeInterval(600), agentCount: 2)

        #expect(AgentPauseReminder.isDue(untimed, now: Self.now))
        #expect(!AgentPauseReminder.isDue(untimed, now: Self.now.addingTimeInterval(-1)))
        #expect(!AgentPauseReminder.isDue(timed, now: Self.now))
        #expect(!AgentPauseReminder.isDue(.running, now: Self.now))
        #expect(AgentPauseReminder.dueDate(untimed) == Self.now)
        #expect(AgentPauseReminder.dueDate(timed) == nil)
    }

    // MARK: - Quit prompt

    @Test
    func `quitting asks whenever a pause may still hold agents`() {
        #expect(AgentQuitPrompt.isNeeded(for: .paused(since: Self.now, resumesAt: nil, agentCount: 1)))
        #expect(AgentQuitPrompt.isNeeded(for: .pausing))
        #expect(AgentQuitPrompt.isNeeded(for: .failed(message: "")))
        #expect(!AgentQuitPrompt.isNeeded(for: .running))
        #expect(!AgentQuitPrompt.isNeeded(for: .resuming))
    }

    @Test
    func `the quit alert's buttons map to resume, keep paused and cancel`() {
        #expect(AgentQuitPrompt.choice(for: .alertFirstButtonReturn) == .resumeAndQuit)
        #expect(AgentQuitPrompt.choice(for: .alertSecondButtonReturn) == .keepPausedAndQuit)
        #expect(AgentQuitPrompt.choice(for: .alertThirdButtonReturn) == .cancel)
        #expect(AgentQuitPrompt.choice(for: .abort) == .cancel)
    }
}

// MARK: - Agents a pause leaves running

struct UnpausableAgentsTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func agent(
        _ id: String,
        _ kind: OrcaAgentKind,
        _ state: OrcaAgentState,
        surface: OrcaAgentSurface = .chat,
        pane: String? = nil)
        -> OrcaAgent
    {
        var agent = OrcaAgent(
            id: id,
            kind: kind,
            state: state,
            since: nil,
            unread: false,
            surface: surface,
            isOrchestrationWorker: false,
            workspace: OrcaWorkspaceRef(
                displayName: "ws",
                projectName: "p",
                activationSelector: nil,
                isFolderWorkspace: false))
        agent.paneID = pane
        return agent
    }

    /// `count` agents of one sort.
    private static func agents(
        _ count: Int,
        _ kind: OrcaAgentKind,
        _ state: OrcaAgentState,
        inTerminal: Bool = false)
        -> [OrcaAgent]
    {
        (0..<count).map {
            let id = "\(kind)-\(state)-\(inTerminal)-\($0)"
            return self.agent(id, kind, state, surface: inTerminal ? .terminal(handle: "term_\(id)") : .chat)
        }
    }

    private static func list(_ agents: [OrcaAgent], _ status: OrcaFeedStatus = .ready) -> OrcaAgentsSnapshot {
        OrcaAgentsSnapshot(status: status, agents: agents, takenAt: self.now)
    }

    private static func plan(chats: Int = 0, terminals: Int = 0, leftOut: Int = 0) -> AgentPausePlan {
        let targets = (0..<chats + terminals).map {
            AgentPauseTarget(
                id: "\($0)",
                kind: .claude,
                workspaceName: nil,
                isTerminalAgent: $0 >= chats,
                processCount: 1,
                cpuPercent: 0,
                residentBytes: 0)
        }
        return AgentPausePlan(targets: targets, takenAt: self.now, leftOutCount: leftOut)
    }

    private static func atLeast(_ count: Int) -> UnpausableAgents {
        UnpausableAgents(count: count, isAtLeast: true)
    }

    @Test
    func `idle chats do not hide agents working in terminals`() {
        let terminals = Self.agents(4, .claude, .working, inTerminal: true)
        let list = Self.list(Self.agents(5, .claude, .finished) + terminals)
        #expect(Self.plan(chats: 5).unpausable(in: list) == UnpausableAgents(count: 4))
        // A parked terminal without a session ID is one too.
        let parked = Self.agent("pane:p1", .claude, .working, pane: "pane:p1")
        #expect(Self.plan(chats: 5).unpausable(in: Self.list(Self.agents(5, .claude, .finished) + [parked]))
            == UnpausableAgents(count: 1))
        // The chats are at work as well, and all are targets.
        #expect(Self.plan(chats: 5).unpausable(in: Self.list(Self.agents(5, .claude, .working) + terminals))
            == UnpausableAgents(count: 4))
        // Some terminal agents are targets, some are not.
        #expect(Self.plan(chats: 5, terminals: 3).unpausable(in: list) == UnpausableAgents(count: 1))
    }

    @Test
    func `it says at least where an idle agent may hide a working one`() {
        // Two chats work and one is idle; one of the two targets may be the idle one.
        let list = Self.list(Self.agents(2, .claude, .working) + Self.agents(1, .claude, .finished))
        #expect(Self.plan(chats: 2).unpausable(in: list) == nil)
        #expect(Self.plan(chats: 1).unpausable(in: list) == Self.atLeast(1))
        // Without targets nothing is hidden.
        #expect(Self.plan().unpausable(in: list) == UnpausableAgents(count: 2))
        // With terminal agents beside them, whose number is certain.
        let mixed = Self.list(list.agents + Self.agents(3, .claude, .working, inTerminal: true))
        #expect(Self.plan(chats: 2).unpausable(in: mixed) == Self.atLeast(3))
    }

    @Test
    func `a target that Orca lists on the other surface is not counted as missing`() {
        // One chat, also open in a terminal, is listed there.
        #expect(Self.plan(chats: 1)
            .unpausable(in: Self.list(Self.agents(1, .claude, .working, inTerminal: true))) == nil)
        #expect(Self.plan(chats: 1).unpausable(in: Self.list(Self.agents(3, .claude, .working, inTerminal: true)))
            == Self.atLeast(2))
        // A parked terminal agent with a session ID looks like a chat.
        #expect(Self.plan(terminals: 1).unpausable(in: Self.list(Self.agents(1, .claude, .working))) == nil)
        // The same for a chat that Orca has on record and that could not be verified.
        #expect(Self.plan(leftOut: 1).unpausable(in: Self.list(Self.agents(1, .claude, .working, inTerminal: true)))
            == Self.atLeast(1))
    }

    @Test
    func `kinds are counted apart, and the ones that never can be paused always count`() {
        let list = Self.list(Self.agents(2, .claude, .working) + Self.agents(1, .other, .working)
            + Self.agents(1, .codex, .finished))
        #expect(Self.plan(chats: 1).unpausable(in: list) == UnpausableAgents(count: 2))
        #expect(Self.plan(chats: 2).unpausable(in: list) == UnpausableAgents(count: 1))
        #expect(Self.plan().unpausable(in: list) == UnpausableAgents(count: 3))
        #expect(Self.plan().unpausable(in: Self.list(Self.agents(1, .codex, .finished))) == UnpausableAgents(count: 0))
    }

    @Test
    func `orca's records and its list overlap, so they are not added up`() {
        #expect(Self.plan(chats: 1, leftOut: 1).unpausable(in: Self.list(Self.agents(2, .claude, .working)))
            == UnpausableAgents(count: 1))
        // The record is of an idle agent, or of the one that idle targets hide.
        #expect(Self.plan(chats: 2, leftOut: 1)
            .unpausable(in: Self.list(Self.agents(2, .claude, .working) + Self.agents(1, .claude, .finished))) == Self
            .atLeast(1))
        // Records are of chats: agents in terminals come on top.
        let list = Self.list(Self.agents(2, .claude, .finished) + Self.agents(3, .claude, .working, inTerminal: true))
        #expect(Self.plan(chats: 1, leftOut: 1).unpausable(in: list) == UnpausableAgents(count: 4))
    }

    @Test
    func `an agent the user stopped is not one that keeps running`() {
        var plan = Self.plan(chats: 1)
        plan.alreadyStoppedCount = 1
        // Orca may list it as idle or as working.
        #expect(plan.unpausable(in: Self.list(Self.agents(1, .claude, .working) + Self.agents(1, .claude, .finished)))
            ?? UnpausableAgents(count: 0) == UnpausableAgents(count: 0))
        #expect(plan.unpausable(in: Self.list(Self.agents(2, .claude, .working))) == nil)
        #expect(plan.unpausable(in: Self.list(Self.agents(3, .claude, .working))) == Self.atLeast(1))
        #expect(plan.unpausable(in: Self.list([], .notRunning)) == UnpausableAgents(count: 0))
    }

    @Test
    func `without a usable list only the records count, and zero is not known to be zero`() {
        let recorded = Self.plan(chats: 2, leftOut: 1)
        for snapshot in [nil, Self.list([], .unreachable), Self.list([], .formatChanged)] {
            #expect(Self.plan().unpausable(in: snapshot) == nil)
            #expect(recorded.unpausable(in: snapshot) == Self.atLeast(1))
        }
        let busy = Self.list(Self.agents(3, .claude, .working))
        #expect(Self.plan().unpausable(in: busy, isHeldOver: true) == nil)
        #expect(Self.plan().unpausable(in: Self.list([]), isComplete: false) == nil)
        #expect(Self.plan().unpausable(in: busy, isComplete: false) == Self.atLeast(3))
        #expect(Self.plan().unpausable(in: Self.list([], .notRunning)) == UnpausableAgents(count: 0))
    }

    @Test
    func `the counts before and after measuring settle on what is true of both`() {
        func settled(_ before: UnpausableAgents?, _ after: UnpausableAgents?) -> UnpausableAgents? {
            .settled(before: before, after: after)
        }
        #expect(settled(UnpausableAgents(count: 2), UnpausableAgents(count: 2)) == UnpausableAgents(count: 2))
        #expect(settled(UnpausableAgents(count: 2), Self.atLeast(2)) == Self.atLeast(2))
        #expect(settled(UnpausableAgents(count: 2), UnpausableAgents(count: 1)) == UnpausableAgents(count: 1))
        #expect(settled(UnpausableAgents(count: 1), UnpausableAgents(count: 2)) == Self.atLeast(1))
        // One has just started: it is no longer true that none run.
        #expect(settled(UnpausableAgents(count: 0), UnpausableAgents(count: 1)) == nil)
        #expect(settled(nil, UnpausableAgents(count: 1)) == nil)
        #expect(settled(UnpausableAgents(count: 1), nil) == nil)
    }
}
