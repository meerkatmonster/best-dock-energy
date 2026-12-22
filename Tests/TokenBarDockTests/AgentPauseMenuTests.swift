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
        unpausable: Int? = 0,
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
        #expect(AgentPauseMenu.header(plan, unpausable: 0) == "Pause 2 agents · 661% CPU · 5.9 GB")
        #expect(AgentPauseMenu.header(Self.plan([Self.target(nil, cpu: 4, gigabytes: 0.25)]), unpausable: 0)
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
        #expect(AgentPauseMenu.header(Self.plan([]), unpausable: 0) == "No Orca agents are running")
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
        #expect(Self.notes(Self.menu(.running, plan: Self.plan([]), unpausable: 2)).first
            == "2 agents cannot be paused")
        #expect(Self.notes(Self.menu(.running, plan: Self.plan([]), unpausable: 1)).first
            == "1 agent cannot be paused")
        // Not known: say what was found, not that nothing runs.
        #expect(Self.notes(Self.menu(.running, plan: Self.plan([]), unpausable: nil)).first
            == "No running agents were found to pause.")
        #expect(Self.notes(Self.menu(.running, plan: Self.plan([]), unpausable: 0)).first
            == "No Orca agents are running")

        // Some can and some cannot.
        let some = Self.plan([Self.target("harbor-fix", cpu: 4, gigabytes: 1)])
        let notes = Self.notes(Self.menu(.running, plan: some, unpausable: 2))
        #expect(notes.first == "Pause 1 agent · 4% CPU · 1.0 GB")
        #expect(notes.contains("2 agents cannot be paused"))
        for unpausable in [0, nil] {
            let notes = Self.notes(Self.menu(.running, plan: some, unpausable: unpausable))
            #expect(!notes.contains { $0.contains("cannot be paused") })
        }
    }

    @Test
    func `agents that cannot be paused are counted from orca's list and its records`() {
        func agent(_ id: String, _ kind: OrcaAgentKind, _ state: OrcaAgentState) -> OrcaAgent {
            OrcaAgent(
                id: id,
                kind: kind,
                state: state,
                since: nil,
                unread: false,
                surface: .chat,
                isOrchestrationWorker: false,
                workspace: OrcaWorkspaceRef(
                    displayName: "ws",
                    projectName: "p",
                    activationSelector: nil,
                    isFolderWorkspace: false))
        }
        func list(_ agents: [OrcaAgent], _ status: OrcaFeedStatus = .ready) -> OrcaAgentsSnapshot {
            OrcaAgentsSnapshot(status: status, agents: agents, takenAt: Self.now)
        }
        let claude = Self.target("a", cpu: 1, gigabytes: 1)
        let busy = [
            agent("1", .claude, .working),
            agent("2", .claude, .needsAnswer),
            agent("3", .other, .working),
            agent("4", .codex, .finished),
        ]
        // One Claude agent and the agent of another kind; the finished one is not running.
        #expect(Self.plan([claude]).unpausableCount(in: list(busy)) == 2)
        #expect(Self.plan([]).unpausableCount(in: list(busy)) == 3)
        // Spare targets of one kind (idle agents) never cancel out another kind.
        #expect(Self.plan([claude, claude, claude]).unpausableCount(in: list(busy)) == 1)
        #expect(Self.plan([]).unpausableCount(in: list([busy[3]])) == 0)

        // The records see a missing agent that idle ones would hide. The two overlap, so they are not added up.
        let recorded = AgentPausePlan(targets: [claude, claude], takenAt: Self.now, leftOutCount: 1)
        #expect(recorded.unpausableCount(in: list(Array(busy.prefix(2)))) == 1)
        #expect(recorded.unpausableCount(in: list(busy)) == 1)

        // Without a usable list only the records count, and zero is not known to be zero.
        for snapshot in [nil, list([], .unreachable), list([], .formatChanged)] {
            #expect(Self.plan([]).unpausableCount(in: snapshot) == nil)
            #expect(recorded.unpausableCount(in: snapshot) == 1)
        }
        #expect(Self.plan([]).unpausableCount(in: list(busy), isHeldOver: true) == nil)
        #expect(Self.plan([]).unpausableCount(in: list([]), isComplete: false) == nil)
        #expect(Self.plan([]).unpausableCount(in: list(busy), isComplete: false) == 3)
        #expect(Self.plan([]).unpausableCount(in: list([], .notRunning)) == 0)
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
