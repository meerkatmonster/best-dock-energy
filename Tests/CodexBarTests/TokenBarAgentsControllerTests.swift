import AppKit
import Foundation
import os
import Testing
import TokenBarDock
@testable import CodexBar

/// The app's Orca agents controller with a fake feed, pause engine, Orca and panel: no socket, no process, no signal,
/// no alert. Names are made up.
@MainActor
struct TokenBarAgentsControllerTests {
    // MARK: - Fakes

    @MainActor
    final class FakeFeed: OrcaAgentFeeding, OrcaAgentReadingProviding, OrcaSubagentPeakProviding {
        var reading: OrcaAgentMonitor.Reading = .none
        var subagentPeak: OrcaAgentsPeak = .none
        var starts = 0
        var stops = 0
        var refreshes = 0
        var signsOfUser = 0
        var onUpdate: (@MainActor (OrcaAgentsSnapshot, OrcaAgentsPeak) -> Void)?

        func start(onUpdate: @escaping @MainActor (OrcaAgentsSnapshot, OrcaAgentsPeak) -> Void) {
            self.starts += 1
            self.onUpdate = onUpdate
        }

        func stop() {
            self.stops += 1
            self.onUpdate = nil
        }

        func refreshNow() {
            self.refreshes += 1
        }

        func send(_ snapshot: OrcaAgentsSnapshot, peak: OrcaAgentsPeak = .none) {
            self.onUpdate?(snapshot, peak)
        }
    }

    class FakeEngine: AgentPausing, @unchecked Sendable {
        private let lock = NSLock()
        private var _calls: [String] = []
        private var _state: AgentPauseState
        private var _plan: AgentPausePlan
        let pauseFails: Bool
        /// Thrown by `pause(_:duration:)`, after moving to `stateAfterFailure` when set.
        var pauseError: (any Error)?
        var stateAfterFailure: AgentPauseState?
        /// What `resume()` ends in, and how long it takes.
        var resumeResult: AgentPauseState = .running
        var resumeDelay: Duration?
        /// Keeps `resume()` from ending until the test clears it.
        let resumeHold = OSAllocatedUnfairLock(initialState: false)

        init(
            state: AgentPauseState = .running,
            plan: AgentPausePlan = FakeEngine.samplePlan,
            pauseFails: Bool = false)
        {
            self._state = state
            self._plan = plan
            self.pauseFails = pauseFails
        }

        static let samplePlan = AgentPausePlan(
            targets: [AgentPauseTarget(
                id: "1-1",
                kind: .claude,
                workspaceName: "harbor-fix",
                isTerminalAgent: false,
                processCount: 3,
                cpuPercent: 120,
                residentBytes: 1_073_741_824)],
            takenAt: Date(timeIntervalSince1970: 1_800_000_000))

        var calls: [String] {
            self.lock.withLock { self._calls }
        }

        var state: AgentPauseState {
            get { self.lock.withLock { self._state } }
            set { self.lock.withLock { self._state = newValue } }
        }

        var planToReturn: AgentPausePlan {
            get { self.lock.withLock { self._plan } }
            set { self.lock.withLock { self._plan = newValue } }
        }

        func record(_ call: String) {
            self.lock.withLock { self._calls.append(call) }
        }

        func count(_ call: String) -> Int {
            self.calls.count { $0 == call }
        }

        func plan() async -> AgentPausePlan {
            self.record("plan")
            return self.planToReturn
        }

        func pause(_ plan: AgentPausePlan, duration: AgentPauseDuration) async throws -> AgentPauseState {
            self.record("pause \(duration) \(plan.targets.map(\.id).joined(separator: ","))")
            if self.pauseFails { throw CancellationError() }
            if let error = self.pauseError {
                if let failed = self.stateAfterFailure { self.state = failed }
                throw error
            }
            let state = AgentPauseState.paused(
                since: Date(timeIntervalSince1970: 1_800_000_000),
                resumesAt: nil,
                agentCount: plan.targets.count)
            self.state = state
            return state
        }

        func resume() async -> AgentPauseState {
            self.record("resume")
            if let delay = self.resumeDelay {
                try? await Task.sleep(for: delay)
            }
            await self.waitWhileHeld()
            let result = self.resumeResult
            self.state = result
            return result
        }

        func currentState() async -> AgentPauseState {
            self.record("currentState")
            return self.state
        }
    }

    final class QuitAwareEngine: FakeEngine, AgentPauseQuitHandling, @unchecked Sendable {
        var keepFails = false

        func keepPausedForQuit() async -> Bool {
            self.record("keepPausedForQuit")
            return !self.keepFails
        }
    }

    /// Reports its own state changes, like the real engine when a timed pause ends.
    final class ReportingEngine: FakeEngine, AgentPauseStateReporting, @unchecked Sendable {
        private let observerLock = NSLock()
        private var observer: (@Sendable (AgentPauseState) -> Void)?

        func setStateObserver(_ observer: (@Sendable (AgentPauseState) -> Void)?) async {
            self.record(observer == nil ? "observer off" : "observer on")
            self.observerLock.withLock { self.observer = observer }
        }

        /// Changes state behind the controller's back and reports it.
        func emit(_ state: AgentPauseState) {
            self.state = state
            let observer = self.observerLock.withLock { self.observer }
            observer?(state)
        }
    }

    /// Answers for a crash helper that can die while paused.
    final class HelperCheckingEngine: FakeEngine, AgentPauseHelperChecking, @unchecked Sendable {
        var health: AgentPauseHelperHealth = .running

        func checkHelper() async -> AgentPauseHelperHealth {
            self.record("checkHelper")
            return self.health
        }
    }

    @MainActor
    final class FakeOrca: TokenBarOrcaOpening {
        var isOrcaInstalled = true
        var isOrcaRunning = true
        var opened: [String] = []
        var orcaOpened = 0

        func openAgent(_ agent: OrcaAgent) {
            self.opened.append(agent.id)
        }

        func openOrca() {
            self.orcaOpened += 1
        }
    }

    @MainActor
    final class FakePanel: TokenBarAgentsPanel {
        var menus: [NSMenu] = []
        /// True leaves each menu "open" until the test closes it, as a user would by choosing or dismissing.
        var keepsMenusOpen = false
        /// Runs while the menu is up, before `popUp` returns.
        var whileOpen: ((NSMenu) -> Void)?

        func popUp(menu: NSMenu) -> DockMenuPopUpResult {
            self.menus.append(menu)
            self.whileOpen?(menu)
            return DockMenuPopUpResult(
                shown: self.keepsMenusOpen, choseItem: false, inputEvents: 0, itemChanges: 0, duration: 0)
        }

        func close(_ menu: NSMenu?) {
            guard let menu else { return }
            menu.delegate?.menuDidClose?(menu)
        }
    }

    @MainActor
    final class Harness {
        let feed = FakeFeed()
        let engine: FakeEngine
        let orca = FakeOrca()
        let panel = FakePanel()
        var settings = TokenBarAgentsSettings(showsAgents: true, includesEnded: true)
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var changes = 0
        var quitChoice: AgentQuitPrompt.Choice = .cancel
        var prompts = 0
        /// Runs while the quit question is open.
        var whileAsking: (@MainActor () -> Void)?
        /// What each quit held open came to, in order: true went ahead.
        var settled: [Bool] = []
        var terminations: Int {
            self.settled.count(where: { $0 })
        }

        var announcements: [String] = []
        var settingsOpened = 0
        var problems: [TokenBarAgentsController.QuitProblem] = []
        var quitAnyway = true
        var pauseErrors: [String] = []
        var canPause = true
        var lostHelperAlerts = 0
        var resumesAfterLostHelper = false
        var waitAlerts: [(alert: OrcaWaitAlerts.Alert, isCurrent: @MainActor () -> Bool)] = []
        /// Delayed actions neither run nor cancelled yet.
        var scheduled: [(id: Int, delay: TimeInterval, action: @MainActor () -> Void)] = []
        private var nextScheduledID = 0
        let power = FakePower()
        var clearedDefaults: UserDefaults?
        let workspaces = OrcaWorkspaceDirectory()
        lazy var controller = TokenBarAgentsController(
            feed: self.feed,
            engine: self.engine,
            workspaces: self.workspaces,
            canPause: self.canPause,
            orca: self.orca,
            panel: self.panel,
            settings: { [unowned self] in self.settings },
            setShowsAgents: { [unowned self] in self.settings.showsAgents = $0 },
            openSettings: { [unowned self] in self.settingsOpened += 1 },
            onChange: { [unowned self] in self.changes += 1 },
            now: { [unowned self] in self.now },
            askBeforeQuit: { [unowned self] _ in
                self.prompts += 1
                self.whileAsking?()
                return self.quitChoice
            },
            announce: { [unowned self] in self.announcements.append($0) },
            askAfterQuitProblem: { [unowned self] problem in
                self.problems.append(problem)
                return self.quitAnyway
            },
            scheduleAfterMenus: { action in Task { @MainActor in action() } },
            showPauseError: { [unowned self] in self.pauseErrors.append($0) },
            askAboutLostHelper: { [unowned self] in
                self.lostHelperAlerts += 1
                return self.resumesAfterLostHelper
            },
            postWaitAlert: { [unowned self] alert, isCurrent in self.waitAlerts.append((alert, isCurrent)) },
            schedule: { [unowned self] delay, action in
                let id = self.nextScheduledID
                self.nextScheduledID += 1
                self.scheduled.append((id, delay, action))
                return { [weak self] in self?.scheduled.removeAll { $0.id == id } }
            },
            awake: self.power.environment,
            clearedDefaults: self.clearedDefaults)

        init(engine: FakeEngine = FakeEngine()) {
            self.engine = engine
        }

        /// A quit request, as the app's `applicationShouldTerminate` makes it.
        func quit() -> NSApplication.TerminateReply? {
            self.controller.terminationReply { [unowned self] in self.settled.append($0) }
        }
    }

    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func agent(_ id: String, _ state: OrcaAgentState, unread: Bool = true) -> OrcaAgent {
        OrcaAgent(
            id: id,
            kind: .codex,
            state: state,
            since: self.now.addingTimeInterval(-120),
            unread: unread,
            surface: .chat,
            isOrchestrationWorker: false,
            workspace: OrcaWorkspaceRef(
                displayName: "harbor-fix",
                projectName: "Lighthouse",
                activationSelector: nil,
                isFolderWorkspace: false))
    }

    static func snapshot(_ agents: [OrcaAgent], status: OrcaFeedStatus = .ready) -> OrcaAgentsSnapshot {
        OrcaAgentsSnapshot(status: status, agents: agents, takenAt: self.now)
    }

    /// Lets the controller's engine tasks finish.
    static func settle(until condition: @MainActor () -> Bool) async {
        // Ends as soon as the condition holds; a busy machine can hold a task back for seconds.
        for _ in 0..<12000 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: - Summary

    @Test
    func `the summary merges counts, peak and attention into the usage snapshot`() {
        let harness = Harness()
        harness.controller.start()
        #expect(harness.feed.starts == 1)
        #expect(harness.controller.summary == nil)

        let peakAt = Self.now.addingTimeInterval(-3600)
        harness.feed.send(
            Self.snapshot([
                Self.agent("w", .working),
                Self.agent("q", .needsAnswer),
                Self.agent("f", .failed),
                Self.agent("s", .stopped, unread: false),
            ]),
            peak: OrcaAgentsPeak(count: 5, at: peakAt))
        let summary = harness.controller.summary

        #expect(summary?.status == .ready)
        #expect(summary?.activeCount == 2)
        #expect(summary?.peakToday == 5)
        #expect(summary?.peakAt == peakAt)
        #expect(summary?.attention.map(\.id) == ["q", "f"])
        #expect(summary?.pause == .running)
        #expect(harness.changes > 0)

        harness.settings.includesEnded = false
        #expect(harness.controller.summary?.attention.map(\.id) == ["q"])
    }

    @Test
    func `the section is hidden when switched off or orca is not installed`() {
        let harness = Harness()
        harness.settings.showsAgents = false
        harness.controller.start()
        #expect(harness.feed.starts == 0)
        #expect(harness.controller.summary == nil)

        harness.settings.showsAgents = true
        harness.controller.settingsChanged()
        harness.feed.send(.unavailable(.notInstalled, at: Self.now))
        #expect(harness.controller.summary == nil)

        harness.settings.showsAgents = false
        harness.controller.settingsChanged()
        #expect(harness.feed.stops == 1)
    }

    @Test
    func `a pause restored at launch shows even with the section off`() async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let harness = Harness(engine: FakeEngine(state: paused))
        harness.settings.showsAgents = false
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }

        #expect(harness.controller.pauseState == paused)
        #expect(harness.controller.summary?.pause == paused)
        // The feed runs while paused, so the panel can say what is frozen.
        #expect(harness.feed.starts == 1)
        #expect(harness.controller.contextMenuItems().map(\.title)
            == ["Show Orca Agents", "Resume All Agents", "Open Orca"])
    }

    // MARK: - Clicks

    @Test
    func `a click on the section refreshes and opens the agents menu`() {
        let harness = Harness()
        harness.controller.start()
        harness.feed.send(Self.snapshot([Self.agent("q", .needsAnswer)]))
        harness.controller.handleClick(.agents)

        #expect(harness.feed.refreshes == 1)
        #expect(harness.panel.menus.map(\.title) == ["Orca Agents"])
        let row = harness.panel.menus.first?.items.first { $0.title == "Lighthouse / harbor-fix" }
        if let row, let action = row.action, let target = row.target as? NSObject {
            target.perform(action, with: row)
        }
        #expect(harness.orca.opened == ["q"])
    }

    @Test
    func `the pause glyph opens the pause menu with a fresh plan`() async {
        let harness = Harness()
        harness.controller.start()
        harness.controller.handleClick(.pauseButton)
        await Self.settle { harness.engine.calls.contains("plan") }

        #expect(harness.engine.calls.contains("plan"))
        #expect(harness.panel.menus.map(\.title) == ["Pause All Agents"])
    }

    @Test
    func `choosing a duration pauses with the plan shown, and the resume control resumes at once`() async {
        let harness = Harness()
        harness.controller.start()
        harness.controller.pause(FakeEngine.samplePlan, duration: .minutes(45))
        #expect(harness.controller.pauseState == .pausing)
        await Self.settle { harness.controller.pauseState.isPaused }
        #expect(harness.engine.calls.contains("pause minutes(45) 1-1"))
        #expect(harness.controller.summary?.pause.isPaused == true)

        harness.controller.handleClick(.resumeButton)
        #expect(harness.controller.pauseState == .resuming)
        await Self.settle { harness.controller.pauseState == .running }
        #expect(harness.engine.calls.contains("resume"))
        #expect(harness.panel.menus.isEmpty)
    }

    @Test
    func `a pause that froze nothing stays running and says why`() async {
        let harness = Harness(engine: FakeEngine(pauseFails: true))
        harness.controller.start()
        harness.controller.pause(FakeEngine.samplePlan, duration: .untilResumed)
        await Self.settle { harness.controller.pauseState != .pausing }

        #expect(harness.controller.pauseState == .running)
        #expect(harness.pauseErrors == ["Agents could not be paused."])
        #expect(harness.quit() == nil)

        // The engine's own refusals are explained in its words, translated.
        let refusing = FakeEngine()
        refusing.pauseError = AgentPauseError.recoveryUnavailable
        let other = Harness(engine: refusing)
        other.controller.start()
        other.controller.pause(FakeEngine.samplePlan, duration: .untilResumed)
        await Self.settle { !other.pauseErrors.isEmpty }
        #expect(other.pauseErrors == [DockAgentsText.message(for: .recoveryUnavailable)])
        #expect(other.controller.pauseState == .running)
    }

    @Test
    func `a pause that froze some agents before failing shows the failure and offers resume`() async {
        let engine = FakeEngine()
        engine.pauseError = AgentPauseError.busy
        engine.stateAfterFailure = .failed(
            message: "Some agents could not be paused. Resume restarts the ones that were.")
        let harness = Harness(engine: engine)
        harness.controller.start()
        harness.controller.pause(FakeEngine.samplePlan, duration: .untilResumed)
        await Self.settle { harness.controller.pauseState != .pausing }

        #expect(harness.controller.pauseState
            == .failed(message: "Some agents could not be paused. Resume restarts the ones that were."))
        #expect(harness.pauseErrors.isEmpty)
        #expect(harness.controller.contextMenuItems().map(\.title).contains("Resume All Agents"))
    }

    @Test
    func `a build without the crash helper explains why it cannot pause`() async {
        let harness = Harness()
        harness.canPause = false
        harness.controller.start()
        harness.controller.pointerEnteredSection()
        await Self.settle { harness.controller.plan != nil }
        harness.controller.handleClick(.pauseButton)

        let menu = harness.panel.menus.first
        #expect(menu.map(Self.lines)?.contains { $0.hasPrefix("This build has no safety helper") } == true)
        #expect(menu?.items.first { $0.title == "Pause Until I Resume" }?.isEnabled == false)
    }

    @Test
    func `partial, held over and lost readings are shown honestly`() {
        let harness = Harness()
        harness.controller.start()
        harness.feed.reading = OrcaAgentMonitor.Reading(
            source: .socket, lastSuccessAt: Self.now, gap: .agents, isHeldOver: false)
        harness.feed.send(Self.snapshot([Self.agent("w", .working)]))
        var summary = harness.controller.summary
        #expect(summary?.isComplete == false)
        #expect(summary?.isDimmed == true)
        #expect(summary.map { DockAgentsFormatting.summary(for: $0, now: Self.now) }?
            .contains("Partial list: some agents could not be read") == true)
        harness.controller.handleClick(.agents)
        #expect(harness.panel.menus.last.map(Self.lines)?.contains("Partial list: some agents could not be read")
            == true)

        // A timeout while the last list stands is called slow, in the hover text and the menu.
        harness.feed.reading = OrcaAgentMonitor.Reading(
            source: .socket, lastSuccessAt: Self.now, isHeldOver: true, failure: .socket(.timedOut))
        harness.feed.send(OrcaAgentsSnapshot(
            status: .unreachable, agents: [Self.agent("w", .working)], takenAt: Self.now))
        summary = harness.controller.summary
        #expect(summary?.isSlow == true)
        #expect(summary.map { DockAgentsFormatting.summary(for: $0, now: Self.now) }?
            .hasPrefix("Orca was slow to answer.") == true)
        harness.controller.handleClick(.agents)
        #expect(harness.panel.menus.last.map(Self.lines)?.contains("Orca was slow to answer") == true)

        harness.feed.reading = OrcaAgentMonitor.Reading(
            source: .cli, lastSuccessAt: Self.now, isHeldOver: true)
        harness.feed.send(Self.snapshot([Self.agent("w", .working)]))
        summary = harness.controller.summary
        #expect(summary?.isHeldOver == true)
        #expect(summary?.isCountKnown == true)
        harness.controller.handleClick(.agents)
        #expect(harness.panel.menus.last.map(Self.lines)?.contains("Updated just now") == true)

        // Orca stopped answering and its last list was dropped: the count is unknown, not zero.
        harness.feed.reading = OrcaAgentMonitor.Reading(
            source: nil, lastSuccessAt: Self.now, isHeldOver: false, failure: .socket(.connectionClosed))
        harness.feed.send(.unavailable(.unreachable, at: Self.now))
        summary = harness.controller.summary
        #expect(summary?.isCountKnown == false)
    }

    @Test
    func `an empty plan pauses nothing`() {
        let harness = Harness()
        harness.controller.start()
        harness.controller.pause(AgentPausePlan(targets: [], takenAt: Self.now), duration: .untilResumed)
        #expect(harness.controller.pauseState == .running)
    }

    // MARK: - Context menu

    @Test
    func `the context menu offers the toggle, pause and open orca, and resume survives orca leaving`() async {
        let harness = Harness()
        harness.controller.start()
        let items = harness.controller.contextMenuItems()
        #expect(items.map(\.title) == ["Show Orca Agents", "Pause All Agents…", "Open Orca"])
        #expect(items.first?.state == .on)
        // Nothing is paused, so the widget strip's menu gains no agents items.
        #expect(harness.controller.contextMenuItems(resumeOnly: true).isEmpty)

        if let toggle = items.first, let action = toggle.action, let target = toggle.target as? NSObject {
            target.perform(action, with: toggle)
        }
        #expect(harness.settings.showsAgents == false)

        harness.controller.pause(FakeEngine.samplePlan, duration: .untilResumed)
        await Self.settle { harness.controller.pauseState.isPaused }
        // The widget strip's menu offers only Resume.
        #expect(harness.controller.contextMenuItems(resumeOnly: true).map(\.title) == ["Resume All Agents"])
        harness.orca.isOrcaInstalled = false
        #expect(harness.controller.contextMenuItems().map(\.title) == ["Resume All Agents"])
    }

    // MARK: - Reminder and deadline

    @Test
    func `an untimed pause announces the reminder once after forty five minutes`() async {
        let harness = Harness()
        harness.controller.start()
        harness.controller.pause(FakeEngine.samplePlan, duration: .untilResumed)
        await Self.settle { harness.controller.pauseState.isPaused }

        harness.now = Self.now.addingTimeInterval(44 * 60)
        harness.controller.tick()
        #expect(harness.announcements.isEmpty)

        harness.now = Self.now.addingTimeInterval(46 * 60)
        harness.controller.tick()
        harness.controller.tick()
        #expect(harness.announcements == ["Still paused after 46 min. Resume when you're ready."])
    }

    // MARK: - Quitting

    @Test
    func `quitting while running asks nothing`() {
        let harness = Harness()
        harness.controller.start()
        #expect(harness.quit() == nil)
        #expect(harness.prompts == 0)
    }

    @Test
    func `cancel keeps the app running and the agents paused`() async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let harness = Harness(engine: FakeEngine(state: paused))
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }

        harness.quitChoice = .cancel
        #expect(harness.quit() == .terminateCancel)
        #expect(harness.prompts == 1)
        #expect(!harness.engine.calls.contains("resume"))
        #expect(harness.terminations == 0)
    }

    @Test
    func `resume and quit resumes first, then quits through the normal path`() async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let harness = Harness(engine: FakeEngine(state: paused))
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }

        harness.quitChoice = .resumeAndQuit
        #expect(harness.quit() == .terminateLater)
        await Self.settle { harness.terminations > 0 }
        #expect(harness.engine.calls.contains("resume"))
        #expect(harness.terminations == 1)
        // The second pass through the quit path goes straight on.
        #expect(harness.quit() == nil)
        #expect(harness.prompts == 1)
    }

    @Test
    func `keep paused and quit tells an engine that cares, then quits`() async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let aware = Harness(engine: QuitAwareEngine(state: paused))
        aware.controller.start()
        await Self.settle { aware.controller.pauseState == paused }
        aware.quitChoice = .keepPausedAndQuit
        #expect(aware.quit() == .terminateLater)
        await Self.settle { aware.terminations > 0 }
        #expect(aware.engine.calls.contains("keepPausedForQuit"))
        #expect(!aware.engine.calls.contains("resume"))

        let plain = Harness(engine: FakeEngine(state: paused))
        plain.controller.start()
        await Self.settle { plain.controller.pauseState == paused }
        // An engine that cannot keep agents paused across a quit: the user decides, and Don't Quit stays.
        plain.quitChoice = .keepPausedAndQuit
        plain.quitAnyway = false
        #expect(plain.quit() == .terminateLater)
        await Self.settle { !plain.problems.isEmpty }
        #expect(plain.problems == [.keepPausedNotSaved])
        #expect(plain.settled == [false])
        #expect(!plain.engine.calls.contains("resume"))
    }

    // MARK: - End-to-end flows

    static func lines(_ menu: NSMenu) -> [String] {
        menu.items.map { $0.title.replacingOccurrences(of: "\n", with: " ") }
    }

    static func choose(_ title: String, in menu: NSMenu?) {
        guard let item = menu?.items.first(where: { $0.title == title }), let action = item.action,
              let target = item.target as? NSObject
        else {
            Issue.record("no item \(title)")
            return
        }
        target.perform(action, with: item)
    }

    @Test
    func `launch with a journal restores the pause, listens to the engine and keeps resume reachable`() async {
        let failed = AgentPauseState.failed(message: "Some agents could not be resumed.")
        let engine = ReportingEngine(state: failed)
        let harness = Harness(engine: engine)
        harness.settings.showsAgents = false
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == failed }

        #expect(engine.calls.contains("observer on"))
        #expect(harness.controller.summary?.pause == failed)
        #expect(harness.feed.starts == 1)
        #expect(harness.controller.contextMenuItems().map(\.title).contains("Resume All Agents"))
        // A quit now asks first.
        harness.quitChoice = .cancel
        #expect(harness.quit() == .terminateCancel)
        #expect(harness.prompts == 1)

        harness.controller.stop()
        await Self.settle { engine.calls.contains("observer off") }
        #expect(engine.calls.contains("observer off"))
    }

    @Test
    func `the pause glyph opens the menu at once and the plan fills it in while open`() async {
        let harness = Harness()
        harness.panel.keepsMenusOpen = true
        harness.controller.start()
        harness.controller.handleClick(.pauseButton)

        let menu = harness.panel.menus.first
        #expect(menu.map(Self.lines)?.first == "Checking agents…")
        #expect(menu?.items.first { $0.title == "Pause Until I Resume" }?.isEnabled == false)
        await Self.settle { menu.map(Self.lines)?.first?.hasPrefix("Pause 1 agent") == true }
        #expect(menu.map(Self.lines)?.first == "Pause 1 agent · 120% CPU · 1.0 GB")
        #expect(menu?.items.first { $0.title == "Pause Until I Resume" }?.isEnabled == true)

        // A second click while it is open opens nothing more.
        harness.controller.handleClick(.pauseButton)
        #expect(harness.panel.menus.count == 1)

        Self.choose("Pause Until I Resume", in: menu)
        harness.panel.close(menu)
        await Self.settle { harness.controller.pauseState.isPaused }
        #expect(harness.engine.calls.contains("pause untilResumed 1-1"))
        harness.controller.handleClick(.pauseButton)
        #expect(harness.panel.menus.count == 2)
    }

    @Test
    func `a measured plan opens the menu filled in, and the pointer measures ahead`() async {
        let harness = Harness()
        harness.controller.start()
        harness.controller.pointerEnteredSection()
        await Self.settle { harness.controller.plan != nil }
        // Passing over the section again soon after does not measure again.
        harness.controller.pointerEnteredSection()
        #expect(harness.engine.count("plan") == 1)

        harness.controller.handleClick(.pauseButton)
        #expect(harness.panel.menus.first.map(Self.lines)?.first == "Pause 1 agent · 120% CPU · 1.0 GB")
    }

    @Test
    func `pause all from the agents menu and from the context menu opens the pause menu`() async {
        let harness = Harness()
        harness.controller.start()
        harness.feed.send(Self.snapshot([Self.agent("w", .working)]))
        harness.controller.handleClick(.agents)
        // Opening the Agents menu measures the plan for the pause menu it leads to.
        await Self.settle { harness.engine.count("plan") == 1 }
        #expect(harness.engine.count("plan") == 1)
        Self.choose("Pause All Agents…", in: harness.panel.menus.first)
        await Self.settle { harness.panel.menus.count == 2 }
        #expect(harness.panel.menus.last?.title == "Pause All Agents")

        let pause = harness.controller.contextMenuItems().first { $0.title == "Pause All Agents…" }
        if let pause, let action = pause.action, let target = pause.target as? NSObject {
            target.perform(action, with: pause)
        }
        await Self.settle { harness.panel.menus.count == 3 }
        #expect(harness.panel.menus.last?.title == "Pause All Agents")
        Self.choose("Pause for 45 Minutes", in: harness.panel.menus.last)
        await Self.settle { harness.controller.pauseState.isPaused }
        #expect(harness.engine.calls.contains("pause minutes(45) 1-1"))
    }

    @Test
    func `a timed pause that ends by itself updates the panel`() async {
        let engine = ReportingEngine()
        let harness = Harness(engine: engine)
        harness.controller.start()
        await Self.settle { engine.calls.contains("observer on") }
        harness.feed.send(Self.snapshot([Self.agent("w", .working)]))
        harness.controller.pause(FakeEngine.samplePlan, duration: .minutes(15))
        await Self.settle { harness.controller.pauseState.isPaused }
        let changes = harness.changes

        // The engine's deadline passes: it resumes on its own and says so.
        engine.emit(.resuming)
        engine.emit(.running)
        await Self.settle { harness.controller.pauseState == .running }
        #expect(harness.controller.summary?.pause == .running)
        #expect(harness.changes > changes)
        #expect(!engine.calls.contains("resume"))
    }

    @Test
    func `the helper resuming behind the app's back is noticed on the next tick`() async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let harness = Harness(engine: FakeEngine(state: paused))
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }

        harness.engine.state = .running
        harness.controller.tick()
        await Self.settle { harness.controller.pauseState == .running }
        #expect(harness.controller.pauseState == .running)
        #expect(harness.quit() == nil)
    }

    @Test
    func `resume works from the panel and from the context menu, once`() async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let harness = Harness(engine: FakeEngine(state: paused))
        harness.engine.resumeDelay = .milliseconds(50)
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }

        harness.controller.handleClick(.resumeButton)
        // A second click while resuming does nothing.
        harness.controller.handleClick(.resumeButton)
        #expect(harness.controller.contextMenuItems().map(\.title).contains("Resuming Agents…"))
        await Self.settle { harness.controller.pauseState == .running }
        #expect(harness.engine.count("resume") == 1)

        harness.engine.state = paused
        harness.controller.reconcileWithEngine()
        await Self.settle { harness.controller.pauseState == paused }
        let resume = harness.controller.contextMenuItems().first { $0.title == "Resume All Agents" }
        if let resume, let action = resume.action, let target = resume.target as? NSObject {
            target.perform(action, with: resume)
        }
        await Self.settle { harness.controller.pauseState == .running }
        #expect(harness.engine.count("resume") == 2)
    }

    @Test
    func `orca quitting while agents are paused resumes them`() async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let harness = Harness(engine: FakeEngine(state: paused))
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }
        harness.feed.send(Self.snapshot([Self.agent("w", .working)]))
        #expect(!harness.engine.calls.contains("resume"))

        harness.feed.send(.unavailable(.notRunning, at: Self.now))
        await Self.settle { harness.controller.pauseState == .running }
        #expect(harness.engine.count("resume") == 1)

        // Orca not running at launch is not a quit: nothing is resumed.
        let later = Harness(engine: FakeEngine(state: paused))
        later.controller.start()
        await Self.settle { later.controller.pauseState == paused }
        later.feed.send(.unavailable(.notRunning, at: Self.now))
        #expect(!later.engine.calls.contains("resume"))
    }

    @Test
    func `resume and quit that leaves agents frozen asks before quitting`() async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let harness = Harness(engine: FakeEngine(state: paused))
        let partial = AgentPauseState.failed(message: "Some agents could not be resumed.")
        harness.engine.resumeResult = partial
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }

        harness.quitChoice = .resumeAndQuit
        harness.quitAnyway = false
        #expect(harness.quit() == .terminateLater)
        // A second quit while the first is being carried out neither asks nor quits.
        #expect(harness.quit() == .terminateLater)
        await Self.settle { !harness.problems.isEmpty }
        #expect(harness.problems == [.resumeIncomplete])
        #expect(harness.settled == [false])
        #expect(harness.prompts == 1)
        #expect(harness.controller.pauseState == partial)

        // Asked again, the user quits anyway.
        harness.quitAnyway = true
        #expect(harness.quit() == .terminateLater)
        await Self.settle { harness.terminations > 0 }
        #expect(harness.problems == [.resumeIncomplete, .resumeIncomplete])
        #expect(harness.quit() == nil)
    }

    @Test
    func `resume and quit that takes too long asks instead of quitting silently`() async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let harness = Harness(engine: FakeEngine(state: paused))
        harness.engine.resumeHold.withLock { $0 = true }
        harness.controller.resumeBeforeQuitTimeout = 0.05
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }

        harness.quitChoice = .resumeAndQuit
        #expect(harness.quit() == .terminateLater)
        await Self.settle { harness.terminations > 0 }
        harness.engine.resumeHold.withLock { $0 = false }
        #expect(harness.problems == [.resumeIncomplete])
        #expect(harness.terminations == 1)
    }

    @Test
    func `keep paused and quit that cannot be recorded asks before quitting`() async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let engine = QuitAwareEngine(state: paused)
        engine.keepFails = true
        let harness = Harness(engine: engine)
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }

        harness.quitChoice = .keepPausedAndQuit
        harness.quitAnyway = true
        #expect(harness.quit() == .terminateLater)
        await Self.settle { harness.terminations > 0 }
        #expect(harness.problems == [.keepPausedNotSaved])
        #expect(engine.calls.contains("keepPausedForQuit"))
        #expect(!engine.calls.contains("resume"))
    }

    @Test
    func `a quit while agents are resuming waits, then asks only if something stayed frozen`() async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let harness = Harness(engine: FakeEngine(state: paused))
        harness.engine.resumeDelay = .milliseconds(100)
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }

        harness.controller.resumeAll()
        #expect(harness.controller.pauseState == .resuming)
        #expect(harness.quit() == .terminateLater)
        await Self.settle { harness.terminations > 0 }
        // The resume finished, so the quit went on without a prompt.
        #expect(harness.terminations == 1)
        #expect(harness.prompts == 0)
    }

    @Test
    func `a result that arrives after stop is dropped`() async {
        let harness = Harness()
        harness.engine.resumeDelay = .milliseconds(100)
        harness.controller.start()
        harness.controller.pause(FakeEngine.samplePlan, duration: .untilResumed)
        await Self.settle { harness.controller.pauseState.isPaused }
        harness.controller.resumeAll()
        harness.controller.stop()
        try? await Task.sleep(for: .milliseconds(250))
        #expect(harness.controller.pauseState == .resuming)
    }

    @Test
    func `the feed's workspace folders name agents in the pause plan`() {
        let harness = Harness()
        harness.controller.start()
        var agent = Self.agent("w", .working)
        agent.workspace.path = OrcaWorkspaceFolder("/Users/example/harbor")
        harness.feed.send(Self.snapshot([agent]))
        #expect(harness.workspaces.name(forWorkingDirectory: "/Users/example/harbor/Sources") == "harbor-fix")
    }

    // MARK: - Settings

    @Test
    func `orca agents default on only when orca is installed, and a saved choice wins`() throws {
        let suite = "TokenBarAgentsControllerTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(TokenBarDockSettings(defaults: defaults, isOrcaInstalled: { true }).showsOrcaAgents)
        #expect(!TokenBarDockSettings(defaults: defaults, isOrcaInstalled: { false }).showsOrcaAgents)
        #expect(TokenBarDockSettings(defaults: defaults, isOrcaInstalled: { false }).includesEndedOrcaAgents)

        let settings = TokenBarDockSettings(defaults: defaults, isOrcaInstalled: { true })
        settings.showsOrcaAgents = false
        settings.includesEndedOrcaAgents = false
        let reloaded = TokenBarDockSettings(defaults: defaults, isOrcaInstalled: { true })
        #expect(!reloaded.showsOrcaAgents)
        #expect(!reloaded.includesEndedOrcaAgents)
    }

    @Test
    func `the attention highlight is on by default and a saved choice wins`() throws {
        let suite = "TokenBarAgentsControllerTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(TokenBarDockSettings(defaults: defaults, isOrcaInstalled: { true }).highlightsOrcaAttention)
        #expect(defaults.object(forKey: TokenBarDockSettings.highlightsOrcaAttentionKey) == nil)

        let settings = TokenBarDockSettings(defaults: defaults, isOrcaInstalled: { true })
        settings.highlightsOrcaAttention = false
        #expect(!TokenBarDockSettings(defaults: defaults, isOrcaInstalled: { true }).highlightsOrcaAttention)
    }
}

// MARK: - The right-click Pause item

extension TokenBarAgentsControllerTests {
    @Test
    func `pause is disabled while orca is not running, and resume never is`() async {
        let harness = Harness()
        func pauseItem() -> NSMenuItem? {
            harness.controller.contextMenuItems().first { $0.title == "Pause All Agents…" }
        }
        // No reading yet: whether Orca runs decides.
        harness.orca.isOrcaRunning = false
        #expect(pauseItem()?.isEnabled == false)
        harness.orca.isOrcaRunning = true
        #expect(pauseItem()?.isEnabled == true)

        harness.controller.start()
        harness.feed.send(Self.snapshot([]))
        #expect(pauseItem()?.isEnabled == true)
        harness.feed.send(.unavailable(.notRunning, at: Self.now))
        #expect(pauseItem()?.isEnabled == false)
        harness.feed.send(.unavailable(.formatChanged, at: Self.now))
        #expect(pauseItem()?.isEnabled == false)
        harness.feed.send(.unavailable(.unreachable, at: Self.now))
        #expect(pauseItem()?.isEnabled == true)

        // The panel's menu keeps it disabled once it is up to date.
        harness.feed.send(.unavailable(.notRunning, at: Self.now))
        let menu = TokenBarDockContextMenu.make(
            for: .usage,
            preferences: DockPanelPreferences(),
            dockEdge: .bottom,
            items: (leading: [], agents: harness.controller.contextMenuItems(), showsExtra: true),
            actions: TokenBarDockContextMenu.Actions(refreshNow: {}, change: { _ in }, openSettings: {}, quit: {}))
        menu.update()
        #expect(menu.items.first { $0.title == "Pause All Agents…" }?.isEnabled == false)
        #expect(menu.items.first { $0.title == "Dock Settings…" }?.isEnabled == true)

        harness.controller.pause(FakeEngine.samplePlan, duration: .untilResumed)
        await Self.settle { harness.controller.pauseState.isPaused }
        harness.orca.isOrcaRunning = false
        let resume = harness.controller.contextMenuItems().first { $0.title == "Resume All Agents" }
        #expect(resume?.isEnabled == true)
    }
}

// MARK: - A crash helper that died

extension TokenBarAgentsControllerTests {
    /// One tick and the helper check it starts.
    private static func tick(_ harness: Harness) async {
        let before = harness.engine.count("checkHelper")
        harness.controller.tick()
        await self.settle { harness.engine.count("checkHelper") > before }
        // The answer, and the alert it may schedule.
        try? await Task.sleep(for: .milliseconds(20))
    }

    @Test
    func `a lost crash helper is reported once, and only the user resumes`() async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let engine = HelperCheckingEngine(state: paused)
        let harness = Harness(engine: engine)
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }

        await Self.tick(harness)
        engine.health = .rearmed
        await Self.tick(harness)
        engine.health = .unknown
        await Self.tick(harness)
        #expect(harness.lostHelperAlerts == 0)

        engine.health = .failed
        await Self.tick(harness)
        await Self.tick(harness)
        #expect(harness.lostHelperAlerts == 1)
        #expect(harness.controller.pauseState == paused)
        #expect(engine.count("resume") == 0)

        // It came back and died again: worth saying again. This time the user resumes.
        engine.health = .rearmed
        await Self.tick(harness)
        engine.health = .failed
        harness.resumesAfterLostHelper = true
        await Self.tick(harness)
        await Self.settle { harness.controller.pauseState == .running }
        #expect(harness.lostHelperAlerts == 2)
        #expect(engine.count("resume") == 1)
    }

    @Test
    func `the crash helper is not checked while agents run`() async {
        let engine = HelperCheckingEngine()
        let harness = Harness(engine: engine)
        harness.controller.start()
        await Self.settle { engine.count("currentState") > 0 }
        harness.controller.tick()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(engine.count("checkHelper") == 0)
    }
}

// MARK: - Telling the panel

extension TokenBarAgentsControllerTests {
    @Test
    func `an unchanged reading does not redraw the panel, and every visible change does`() {
        let harness = Harness()
        harness.controller.start()
        /// How many times the panel was told about one more reading.
        func changes(
            _ agents: [OrcaAgent],
            status: OrcaFeedStatus = .ready,
            at seconds: TimeInterval,
            peak: OrcaAgentsPeak = .none,
            reading: OrcaAgentMonitor.Reading = .none) -> Int
        {
            let before = harness.changes
            harness.feed.reading = reading
            harness.feed.send(
                OrcaAgentsSnapshot(status: status, agents: agents, takenAt: Self.now.addingTimeInterval(seconds)),
                peak: peak)
            return harness.changes - before
        }
        let working = Self.agent("w", .working)
        let asking = Self.agent("q", .needsAnswer)
        #expect(changes([working], at: 0) == 1)
        // Only the reading's time moved, which a fresh answer does not show.
        #expect(changes([working], at: 3) == 0)
        #expect(changes([working, Self.agent("w2", .working)], at: 6) == 1)
        #expect(changes([working, asking], at: 9) == 1)
        let peak = OrcaAgentsPeak(count: 4, at: Self.now)
        #expect(changes([working, asking], at: 12, peak: peak) == 1)
        #expect(changes([working, asking], at: 15, peak: peak) == 0)
        let partial = OrcaAgentMonitor.Reading(source: .socket, lastSuccessAt: nil, gap: .agents, isHeldOver: false)
        #expect(changes([working, asking], at: 18, peak: peak, reading: partial) == 1)
        // Held over: the panel says how old the list is, so a new date matters.
        let heldOver = OrcaAgentMonitor.Reading(source: .cli, lastSuccessAt: nil, isHeldOver: true)
        #expect(changes([working, asking], at: 21, peak: peak, reading: heldOver) == 1)
        #expect(changes([working, asking], at: 21, peak: peak, reading: heldOver) == 0)
        #expect(changes([working, asking], at: 81, peak: peak, reading: heldOver) == 1)
        #expect(changes([], status: .unreachable, at: 90, peak: peak) == 1)
        #expect(changes([], status: .unreachable, at: 93, peak: peak) == 1)
    }
}

// MARK: - A quit held open

extension TokenBarAgentsControllerTests {
    @Test
    func `a quit while agents are resuming can still be cancelled when some stayed frozen`() async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let harness = Harness(engine: FakeEngine(state: paused))
        harness.engine.resumeResult = .failed(message: "Some agents could not be resumed.")
        harness.engine.resumeDelay = .milliseconds(50)
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }

        harness.controller.resumeAll()
        harness.quitChoice = .cancel
        #expect(harness.quit() == .terminateLater)
        #expect(harness.settled.isEmpty)
        await Self.settle { !harness.settled.isEmpty }
        #expect(harness.settled == [false])
        #expect(harness.prompts == 1)
        // Cancelled for good: the next quit asks again.
        #expect(harness.quit() == .terminateCancel)
        #expect(harness.prompts == 2)
    }

    @Test(arguments: [AgentPauseState.running, .failed(message: "Some agents could not be resumed.")])
    func `don't quit after a slow resume leaves resuming, and the late result still arrives`(
        _ result: AgentPauseState) async
    {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let harness = Harness(engine: FakeEngine(state: paused))
        harness.engine.resumeHold.withLock { $0 = true }
        harness.engine.resumeResult = result
        harness.controller.resumeBeforeQuitTimeout = 0.05
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }

        harness.quitChoice = .resumeAndQuit
        harness.quitAnyway = false
        #expect(harness.quit() == .terminateLater)
        await Self.settle { harness.settled == [false] }
        #expect(harness.problems == [.resumeIncomplete])
        // The engine's own word replaces "Resuming" at once, so Resume is offered again.
        await Self.settle { harness.controller.pauseState == paused }
        #expect(harness.controller.pauseState == paused)
        // Nothing asks the engine again before the late result does its work.
        harness.engine.resumeHold.withLock { $0 = false }
        await Self.settle { harness.controller.pauseState == result }
        #expect(harness.controller.pauseState == result)
        #expect(harness.engine.count("resume") == 1)
    }

    @Test
    func `keep paused and quit goes on when the pause ended while the question was open`() async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let engine = QuitAwareEngine(state: paused)
        engine.keepFails = true
        let harness = Harness(engine: engine)
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }

        harness.quitChoice = .keepPausedAndQuit
        harness.whileAsking = { engine.state = .running }
        #expect(harness.quit() == .terminateLater)
        await Self.settle { !harness.settled.isEmpty }
        #expect(harness.settled == [true])
        #expect(harness.problems.isEmpty)
    }

    /// AppKit waits for the reply in a modal loop. When the quit came in on the main dispatch queue, as this test
    /// body does, no main-actor task runs until that loop ends, so the choice must be carried out without one.
    @Test(arguments: [AgentQuitPrompt.Choice.resumeAndQuit, .keepPausedAndQuit])
    func `a quit settles inside the modal loop that waits for it`(_ choice: AgentQuitPrompt.Choice) async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 2)
        let harness = Harness(engine: QuitAwareEngine(state: paused))
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }

        harness.quitChoice = choice
        #expect(harness.quit() == .terminateLater)
        #expect(harness.settled.isEmpty, "The answer must never come before the reply")
        Self.runModalLoop { !harness.settled.isEmpty }
        #expect(harness.settled == [true])
    }

    /// Spins the main run loop the way AppKit does while a quit is held open.
    static func runModalLoop(until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        while !condition(), Date() < deadline {
            RunLoop.main.run(mode: .modalPanel, before: Date().addingTimeInterval(0.05))
        }
    }
}

// MARK: - Staying awake while agents work

extension TokenBarAgentsControllerTests {
    /// A power assertion, a battery and a timer that only the test moves.
    @MainActor
    final class FakePower {
        private final class Assertions: @unchecked Sendable {
            var held: Set<UInt32> = []
            var acquired: UInt32 = 0
        }

        private let assertions = Assertions()
        var state = SystemPowerState(isLowPowerMode: false, isOnBattery: false, batteryPercent: 80)
        private var onChange: (@MainActor () -> Void)?
        private var onCheck: (@MainActor () -> Void)?

        var isHeld: Bool {
            !self.assertions.held.isEmpty
        }

        var acquisitions: UInt32 {
            self.assertions.acquired
        }

        var isObserving: Bool {
            self.onChange != nil
        }

        var isChecking: Bool {
            self.onCheck != nil
        }

        func change(_ state: SystemPowerState) {
            self.state = state
            self.onChange?()
        }

        func check() {
            self.onCheck?()
        }

        var environment: TokenBarAgentsAwake.Environment {
            let assertions = self.assertions
            return TokenBarAgentsAwake.Environment(
                assertion: AgentSessionPowerAssertion(
                    acquire: {
                        assertions.acquired += 1
                        assertions.held.insert(assertions.acquired)
                        return assertions.acquired
                    },
                    release: { assertions.held.remove($0) }),
                power: { self.state },
                observePower: { onChange in
                    self.onChange = onChange
                    return { self.onChange = nil }
                },
                every: { _, action in
                    self.onCheck = action
                    return { self.onCheck = nil }
                })
        }
    }

    private static func awakeHarness(engine: FakeEngine = FakeEngine()) -> Harness {
        let harness = Harness(engine: engine)
        harness.settings.staysAwakeWhileWorking = true
        harness.controller.start()
        return harness
    }

    @Test
    func `the mac stays awake exactly while agents work`() {
        let harness = Self.awakeHarness()
        #expect(!harness.power.isHeld)
        harness.feed.send(Self.snapshot([Self.agent("w", .working)]))
        #expect(harness.power.isHeld)
        harness.feed.send(Self.snapshot([Self.agent("w", .monitoring)]))
        #expect(harness.power.isHeld)
        #expect(harness.power.acquisitions == 1)

        // Waiting for the user is not work, and neither is an agent that merely exists.
        harness.feed.send(Self.snapshot([Self.agent("w", .needsAnswer), Self.agent("f", .finished)]))
        #expect(!harness.power.isHeld)
        #expect(!harness.power.isChecking)
        #expect(!harness.power.isObserving)

        harness.feed.send(Self.snapshot([Self.agent("w", .working)]))
        #expect(harness.power.isHeld)
        harness.feed.send(.unavailable(.unreachable, at: Self.now))
        #expect(!harness.power.isHeld)
    }

    @Test
    func `it is off by default, and lets go when switched off or when the app quits`() throws {
        let off = Harness()
        off.controller.start()
        off.feed.send(Self.snapshot([Self.agent("w", .working)]))
        #expect(off.power.acquisitions == 0)

        for change in [
            { $0.settings.staysAwakeWhileWorking = false; $0.controller.settingsChanged() },
            { $0.settings.showsAgents = false; $0.controller.settingsChanged() },
            { $0.controller.stop() },
        ] as [@MainActor (Harness) -> Void] {
            let harness = Self.awakeHarness()
            harness.feed.send(Self.snapshot([Self.agent("w", .working)]))
            #expect(harness.power.isHeld)
            change(harness)
            #expect(!harness.power.isHeld)
        }

        let suite = "TokenBarAgentsControllerTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = TokenBarDockSettings(defaults: defaults, isOrcaInstalled: { true })
        #expect(!settings.staysAwakeWhileOrcaAgentsWork)
        settings.staysAwakeWhileOrcaAgentsWork = true
        #expect(TokenBarDockSettings(defaults: defaults, isOrcaInstalled: { true }).staysAwakeWhileOrcaAgentsWork)
    }

    @Test
    func `low power mode and a low battery let the mac sleep at once`() {
        let harness = Self.awakeHarness()
        harness.feed.send(Self.snapshot([Self.agent("w", .working)]))
        func isHeld(lowPower: Bool = false, onBattery: Bool = true, percent: Double?) -> Bool {
            harness.power.change(SystemPowerState(
                isLowPowerMode: lowPower, isOnBattery: onBattery, batteryPercent: percent))
            return harness.power.isHeld
        }
        #expect(isHeld(percent: 20))
        #expect(!isHeld(percent: 19.9))
        #expect(isHeld(onBattery: false, percent: 5))
        #expect(!isHeld(lowPower: true, onBattery: false, percent: 100))
        #expect(isHeld(percent: 80))
        // A battery that cannot be read counts as an empty one; a desktop Mac has none and is not on one.
        #expect(!isHeld(percent: nil))
        #expect(isHeld(onBattery: false, percent: nil))
    }

    @Test
    func `pausing agents lets the mac sleep, and resuming them keeps it awake again`() async {
        let harness = Self.awakeHarness()
        harness.feed.send(Self.snapshot([Self.agent("w", .working)]))
        harness.controller.pause(FakeEngine.samplePlan, duration: .untilResumed)
        #expect(!harness.power.isHeld)
        await Self.settle { harness.controller.pauseState.isPaused }
        // Orca still calls paused agents working.
        harness.feed.send(Self.snapshot([Self.agent("w", .working)]))
        #expect(!harness.power.isHeld)
        harness.controller.resumeAll()
        await Self.settle { harness.controller.pauseState == .running }
        #expect(harness.power.isHeld)
    }

    @Test
    func `an agent waiting for its job counts for four hours after any agent last worked`() {
        let limit = TokenBarAgentsAwake.monitoringLimit
        #expect(limit == 4 * 3600)
        let harness = Self.awakeHarness()
        let both = Self.snapshot([Self.agent("w", .working), Self.agent("m", .monitoring)])
        let waiting = Self.snapshot([Self.agent("w", .finished), Self.agent("m", .monitoring)])
        // Working has no limit.
        harness.feed.send(both)
        harness.now.addTimeInterval(3 * limit)
        harness.feed.send(both)
        #expect(harness.power.isHeld)

        harness.now.addTimeInterval(limit - 1)
        harness.feed.send(waiting)
        #expect(harness.power.isHeld)
        harness.now.addTimeInterval(1)
        harness.feed.send(waiting)
        #expect(!harness.power.isHeld)
        // Switching the option off and on does not start the limit afresh; work does.
        harness.settings.staysAwakeWhileWorking = false
        harness.controller.settingsChanged()
        harness.settings.staysAwakeWhileWorking = true
        harness.controller.settingsChanged()
        #expect(!harness.power.isHeld)
        harness.feed.send(both)
        harness.feed.send(waiting)
        #expect(harness.power.isHeld)
    }

    @Test
    func `with no work seen yet, the four hours start at the first reading that shows the wait`() {
        let harness = Self.awakeHarness()
        let waiting = Self.snapshot([Self.agent("m", .monitoring)])
        harness.feed.send(waiting)
        harness.now.addTimeInterval(TokenBarAgentsAwake.monitoringLimit - 1)
        harness.feed.send(waiting)
        #expect(harness.power.isHeld)
        harness.now.addTimeInterval(1)
        harness.feed.send(waiting)
        #expect(!harness.power.isHeld)
    }

    /// The feed does not poll while the display sleeps, which this option allows.
    @Test
    func `while holding, it asks for readings itself and gives up without any`() {
        let harness = Self.awakeHarness()
        harness.feed.send(Self.snapshot([Self.agent("w", .working)]))
        let before = harness.feed.refreshes
        harness.now.addTimeInterval(30)
        harness.power.check()
        #expect(harness.feed.refreshes == before + 1)
        #expect(harness.power.isHeld)

        harness.now.addTimeInterval(180)
        harness.power.check()
        #expect(!harness.power.isHeld)
        harness.feed.send(Self.snapshot([Self.agent("w", .working)]))
        #expect(harness.power.isHeld)
    }
}

extension TokenBarAgentsControllerTests.FakeEngine {
    func waitWhileHeld() async {
        while self.resumeHold.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

// MARK: - A sign of the user

extension TokenBarAgentsControllerTests.FakeFeed {
    func noteUserPresence() {
        self.signsOfUser += 1
    }
}

// MARK: - Notifying about a long wait

extension TokenBarAgentsControllerTests {
    /// A reading this many seconds after `now`. `agent(_:_:)` has been in its state since two minutes before it.
    private static func send(_ agents: [OrcaAgent], after seconds: TimeInterval, to harness: Harness) {
        harness.feed.send(OrcaAgentsSnapshot(
            status: .ready, agents: agents, takenAt: self.now.addingTimeInterval(seconds)))
    }

    @Test
    func `subagents reach the panel and the open menu apart from the agents`() {
        let harness = Harness()
        harness.controller.start()
        var agent = Self.agent("a", .working)
        agent.subagents = 11
        harness.feed.subagentPeak = OrcaAgentsPeak(count: 17, at: nil)
        Self.send([agent], after: 0, to: harness)
        #expect(harness.controller.summary?.activeCount == 1)
        #expect(harness.controller.summary?.subagentCount == 11)
        #expect(harness.controller.summary?.subagentPeakToday == 17)

        // A subagent that ends is a change worth drawing.
        agent.subagents = 10
        Self.send([agent], after: 3, to: harness)
        #expect(harness.controller.summary?.subagentCount == 10)
    }

    @Test
    func `only the figure the user chose is worked out, and only its changes redraw the panel`() {
        let harness = Harness()
        harness.controller.start()
        var working = Self.agent("a", .working)
        working.since = harness.now.addingTimeInterval(-3000)
        working.subagents = 2
        var done = Self.agent("b", .finished)
        done.unread = true
        Self.send([working, done], after: 0, to: harness)
        #expect(harness.controller.summary?.extra == .peaks)
        #expect(harness.controller.summary?.finishedCount == 0)
        #expect(harness.controller.summary?.longestWorking == nil)
        #expect(harness.controller.summary?.families.isEmpty == true)
        #expect(harness.controller.summary?.lastHour.isEmpty == true)

        harness.settings.extra = .finished
        #expect(harness.controller.summary?.finishedCount == 1)
        harness.settings.extra = .oldest
        #expect(harness.controller.summary?.longestWorking?.id == "a")
        harness.settings.extra = .dots
        #expect(harness.controller.summary?.families == [DockAgentFamily(isActive: true, subagents: 2)])
        // The hour was kept while something else showed.
        harness.settings.extra = .lastHour
        #expect(harness.controller.summary?.lastHour.last == 3)
        #expect(harness.controller.summary?.lastHour.compactMap(\.self).count == 1)

        // An agent looked at in Orca matters to one choice only.
        for (extra, redraws) in [(DockAgentsExtra.finished, 1), (.peaks, 0)] {
            harness.settings.extra = extra
            done.unread = true
            Self.send([working, done], after: 3, to: harness)
            let before = harness.changes
            done.unread = false
            Self.send([working, done], after: 3, to: harness)
            #expect(harness.changes - before == redraws)
        }
    }

    @Test
    func `a sign of the user reaches the feed`() {
        let harness = Harness()
        harness.controller.start()
        harness.controller.noteUserPresence()
        #expect(harness.feed.signsOfUser == 1)
    }

    @Test
    func `a long wait is announced only when switched on, and only while the section shows`() {
        let harness = Harness()
        harness.controller.start()
        let asking = Self.agent("q", .needsAnswer)
        Self.send([asking], after: 600, to: harness)
        #expect(harness.waitAlerts.isEmpty)

        harness.settings.notifiesLongWaits = true
        harness.settings.showsAgents = false
        Self.send([asking], after: 603, to: harness)
        #expect(harness.waitAlerts.isEmpty)

        harness.settings.showsAgents = true
        Self.send([asking], after: 606, to: harness)
        Self.send([asking], after: 609, to: harness)
        #expect(harness.waitAlerts.map(\.alert.body) == ["Codex asks a question. Waiting 12 min."])
        #expect(harness.waitAlerts.first?.isCurrent() == true)
    }

    @Test
    func `nothing is announced for held-over readings or while agents are paused`() async {
        let paused = AgentPauseState.paused(since: Self.now, resumesAt: nil, agentCount: 1)
        let harness = Harness(engine: FakeEngine(state: paused))
        harness.settings.notifiesLongWaits = true
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == paused }
        let asking = Self.agent("q", .needsAnswer)
        Self.send([asking], after: 600, to: harness)
        #expect(harness.waitAlerts.isEmpty)

        harness.controller.resumeAll()
        await Self.settle { harness.controller.pauseState == .running }
        harness.feed.reading = OrcaAgentMonitor.Reading(source: .cli, lastSuccessAt: nil, isHeldOver: true)
        Self.send([asking], after: 603, to: harness)
        #expect(harness.waitAlerts.isEmpty)
        harness.feed.reading = .none
        Self.send([asking], after: 606, to: harness)
        #expect(harness.waitAlerts.count == 1)
    }

    @Test
    func `an answer before delivery drops the notification, and the rest are announced again`() {
        let harness = Harness()
        harness.settings.notifiesLongWaits = true
        harness.controller.start()
        let first = Self.agent("q1", .needsAnswer)
        let second = Self.agent("q2", .needsApproval)
        Self.send([first, second], after: 600, to: harness)
        #expect(harness.waitAlerts.first?.alert.title == "2 agents are waiting for you")
        Self.send([second], after: 603, to: harness)
        #expect(harness.waitAlerts.first?.isCurrent() == false)
        Self.send([second], after: 606, to: harness)
        #expect(harness.waitAlerts.map(\.alert.waits.count) == [2, 1])
        // Switched off before delivery.
        harness.settings.notifiesLongWaits = false
        #expect(harness.waitAlerts.last?.isCurrent() == false)
    }

    @Test
    func `the wait notification is off until switched on, and the choice is saved`() throws {
        let suite = "TokenBarAgentsControllerTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = TokenBarDockSettings(defaults: defaults, isOrcaInstalled: { true })
        #expect(!settings.notifiesLongOrcaWaits)
        settings.notifiesLongOrcaWaits = true
        #expect(TokenBarDockSettings(defaults: defaults, isOrcaInstalled: { true }).notifiesLongOrcaWaits)
    }
}

// MARK: - The Agents menu's usage submenu

extension TokenBarAgentsControllerTests {
    @Test
    func `the open agents menu starts with usage being measured, and with fresh figures when there are some`() async {
        let harness = Harness()
        harness.controller.start()
        harness.feed.send(Self.snapshot([Self.agent("w", .working)]))
        func usage() -> [String] {
            let submenu = harness.panel.menus.last?.items.first { $0.title == "Using This Mac Most" }?.submenu
            return submenu?.items.map(\.title) ?? []
        }
        harness.controller.presentAgentsMenu()
        #expect(usage() == ["Checking agents…"])
        await Self.settle { harness.controller.plan != nil }
        #expect(harness.engine.count("plan") == 1)

        // Within five seconds the same plan is used again, and nothing is measured.
        harness.controller.presentAgentsMenu()
        #expect(usage().first?.contains("harbor-fix · Claude") == true)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(harness.engine.count("plan") == 1)
        // Older figures are not shown as current.
        harness.now.addTimeInterval(60)
        harness.controller.presentAgentsMenu()
        #expect(usage() == ["Checking agents…"])
        await Self.settle { harness.engine.count("plan") == 2 }
        #expect(harness.engine.count("plan") == 2)
    }
}

// MARK: - Agents a pause leaves out

extension TokenBarAgentsControllerTests {
    @Test
    func `the pause menu says how many running agents it cannot pause`() async {
        // The plan has one Claude agent; Orca lists two Codex agents at work and one that finished.
        let harness = Harness()
        harness.panel.keepsMenusOpen = true
        harness.controller.start()
        harness.feed.send(Self.snapshot([
            Self.agent("a", .working), Self.agent("b", .needsAnswer), Self.agent("c", .finished),
        ]))
        harness.controller.handleClick(.pauseButton)
        let menu = harness.panel.menus.first
        await Self.settle { menu.map(Self.lines)?.first?.hasPrefix("Pause 1 agent") == true }
        #expect(menu.map(Self.lines)?.contains("2 agents cannot be paused") == true)
        harness.panel.close(menu)

        // One that ended while the plan was measured was never left out.
        harness.controller.prefetchPlan(maximumAge: -1)
        harness.feed.send(Self.snapshot([Self.agent("a", .working), Self.agent("b", .finished)]))
        await Self.settle { harness.controller.planUnpausable?.count == 1 }
        #expect(harness.controller.planUnpausable == UnpausableAgents(count: 1))
    }

    @Test
    func `the pause menu says no agents run only when orca says so`() async {
        let harness = Harness(engine: FakeEngine(plan: AgentPausePlan(targets: [], takenAt: Self.now)))
        harness.controller.start()
        func header() async -> String? {
            let plans = harness.engine.count("plan")
            harness.controller.prefetchPlan(maximumAge: -1)
            await Self.settle { harness.engine.count("plan") > plans && !harness.controller.isMeasuringPlan }
            harness.controller.handleClick(.pauseButton)
            return harness.panel.menus.last.map(Self.lines)?.first
        }
        // No reading yet.
        #expect(await header() == "No running agents were found to pause.")
        harness.feed.send(Self.snapshot([Self.agent("a", .working)]))
        #expect(await header() == "1 agent cannot be paused")
        harness.feed.send(Self.snapshot([]))
        #expect(await header() == "No Orca agents are running")
        harness.feed.send(Self.snapshot([], status: .unreachable))
        #expect(await header() == "No running agents were found to pause.")
    }
}

// MARK: - Timed pauses

extension TokenBarAgentsControllerTests {
    @Test
    func `the engine ends a timed pause, not the Mac's clock`() async {
        let timed = AgentPauseState.paused(
            since: Self.now,
            resumesAt: Self.now.addingTimeInterval(15 * 60),
            agentCount: 1)
        let harness = Harness(engine: FakeEngine(state: timed))
        harness.controller.start()
        await Self.settle { harness.controller.pauseState == timed }

        // The clock was set forward: only the engine knows how long the pause has lasted.
        harness.now = Self.now.addingTimeInterval(3 * 3600)
        let asked = harness.engine.count("currentState")
        harness.controller.tick()
        await Self.settle { harness.engine.count("currentState") > asked }
        #expect(harness.controller.pauseState == timed)

        // Asked once more, it says the pause is over.
        harness.engine.state = .running
        harness.controller.tick()
        await Self.settle { harness.controller.pauseState == .running }
        #expect(harness.controller.pauseState == .running)
        #expect(!harness.engine.calls.contains("resume"))
    }
}
