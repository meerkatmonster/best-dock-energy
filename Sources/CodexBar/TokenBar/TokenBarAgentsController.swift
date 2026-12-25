import AppKit
import os
import TokenBarDock

// MARK: - Seams

/// The part of the usage panel the agents controller needs: somewhere to open its menus.
@MainActor
protocol TokenBarAgentsPanel: AnyObject {
    @discardableResult
    func popUp(menu: NSMenu) -> DockMenuPopUpResult
}

extension DockPanelController: TokenBarAgentsPanel {}

/// Opens Orca, or what an agent row points at.
@MainActor
protocol TokenBarOrcaOpening: AnyObject {
    var isOrcaInstalled: Bool { get }
    var isOrcaRunning: Bool { get }
    func openAgent(_ agent: OrcaAgent)
    func openOrca()
}

extension OrcaActions: TokenBarOrcaOpening {
    var isOrcaRunning: Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleIdentifier)
            .contains { !$0.isTerminated }
    }

    func openAgent(_ agent: OrcaAgent) {
        self.open(agent)
    }
}

/// A pause engine that reports the state changes it makes on its own: a timed pause ending at its deadline, or a
/// resume after the crash helper or `--resume-now` cleared the journal.
protocol AgentPauseStateReporting: AgentPausing {
    /// `observer` is called off the main thread, in order, on every change.
    func setStateObserver(_ observer: (@Sendable (AgentPauseState) -> Void)?) async
}

extension AgentPauseEngine: AgentPauseStateReporting {}

/// "Keep Paused and Quit" reaches the engine's `keepPausedForQuit()` through this.
extension AgentPauseEngine: AgentPauseQuitHandling {}

/// A feed that says what stands behind each snapshot: whether the list is complete and whether it is held over.
@MainActor
protocol OrcaAgentReadingProviding: AnyObject {
    var reading: OrcaAgentMonitor.Reading { get }
}

extension OrcaAgentMonitor: OrcaAgentReadingProviding {}

/// A feed that remembers each recent day's busiest moment.
@MainActor
protocol OrcaAgentHistoryProviding: AnyObject {
    func recentBusyDays() -> [OrcaAgentsBusyDay]
}

extension OrcaAgentMonitor: OrcaAgentHistoryProviding {}

/// A feed that also counts the subagents running inside the agents.
@MainActor
protocol OrcaSubagentPeakProviding: AnyObject {
    var subagentPeak: OrcaAgentsPeak { get }
}

extension OrcaAgentMonitor: OrcaSubagentPeakProviding {}

/// The Orca choices from Settings → Dock that the controller reads.
struct TokenBarAgentsSettings: Equatable {
    var showsAgents: Bool
    var includesEnded: Bool
    /// Notify when an agent has waited for the user for five minutes.
    var notifiesLongWaits = false
    /// Keep the Mac from idle sleep while agents work.
    var staysAwakeWhileWorking = false
    /// What the panel shows beside the counts.
    var extra = DockAgentsExtra.peaks
}

// MARK: - Controller

/// Runs Orca agent activity and Pause All Agents for the usage panel: owns the feed and the pause engine, turns their
/// output into the panel's AGENTS summary, opens the Agents and pause menus, and makes sure agents are never left
/// frozen without the panel or a prompt saying so.
@MainActor
final class TokenBarAgentsController {
    private let feed: OrcaAgentFeeding
    private let engine: AgentPausing
    /// The latest snapshot's workspace folders, which the engine reads to name the agents in a pause plan.
    private let workspaces: OrcaWorkspaceDirectory
    private let orca: TokenBarOrcaOpening
    private weak var panel: TokenBarAgentsPanel?
    private let settings: @MainActor () -> TokenBarAgentsSettings
    private let setShowsAgents: @MainActor (Bool) -> Void
    private let openSettings: @MainActor () -> Void
    /// The panel needs a new snapshot: counts, pause state, or the settings changed.
    private let onChange: @MainActor () -> Void
    private let now: @MainActor () -> Date
    /// Asks the user what to do about paused agents before a deliberate quit.
    private let askBeforeQuit: @MainActor (AgentPauseState) -> AgentQuitPrompt.Choice
    /// Tells VoiceOver users once that an untimed pause has run long.
    private let announce: @MainActor (String) -> Void
    /// Asks whether to quit anyway after the quit prompt's choice could not be carried out. True quits.
    private let askAfterQuitProblem: @MainActor (QuitProblem) -> Bool
    /// Says that the crash helper died while paused and could not be replaced. True when the user chose to resume.
    private let askAboutLostHelper: @MainActor () -> Bool
    /// Posts a notification: the alert, whether it still holds just before delivery, and what became of it.
    private let postWaitAlert: WaitAlertPoster
    private var waitAlerts = OrcaWaitAlerts()
    /// The agent of a clicked notification that came before the first list of agents, and what ends the wait for it.
    private var heldClick: (key: String, cancelLimit: @MainActor () -> Void)?
    /// How long that click waits for a list with its agent before Orca is just brought forward.
    static let heldClickLimit: TimeInterval = 15
    /// Runs an action after a delay; what it returns cancels it.
    private let schedule: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> @MainActor () -> Void
    private let awake: TokenBarAgentsAwake
    /// Runs work after menus close: the run loop in the app, a task in tests.
    private let scheduleAfterMenus: @MainActor (@escaping @MainActor () -> Void) -> Void

    /// The latest reading, with the agents the user cleared marked as looked at.
    private(set) var snapshot: OrcaAgentsSnapshot?
    /// The failed and stopped agents the user cleared, and where they are remembered; nil keeps them in memory only.
    private var cleared: OrcaClearedAgents
    private let clearedDefaults: UserDefaults?
    /// What stands behind `snapshot`, for feeds that say.
    private(set) var reading: OrcaAgentMonitor.Reading = .none
    /// False in a build without the crash helper, where the engine refuses to pause; the pause menu says why.
    private let canPause: Bool
    /// Says why a pause was refused before anything was frozen.
    private let showPauseError: @MainActor (String) -> Void
    private(set) var peak: OrcaAgentsPeak = .none
    /// Today's peak of subagents running at once.
    private(set) var subagentPeak: OrcaAgentsPeak = .none
    /// The last hour's counts, kept whatever the panel shows, so the chart is there when it is chosen.
    private var lastHour = OrcaActivityHour()
    private(set) var pauseState: AgentPauseState = .running
    private(set) var isFeedRunning = false
    private var isStarted = false
    /// A deliberate quit while a pause may hold agents, from the prompt to the real quit.
    private var quit: QuitStage = .none
    /// Says whether the quit being held open goes ahead. Set exactly while `quit` is `.working`.
    private var quitSettled: (@MainActor (Bool) -> Void)?
    /// Counts pause and resume requests; a result arriving after a newer request, or after `stop()`, is dropped.
    private var generation = 0
    /// A pause or resume this controller started is still running. Its result, not the engine's own reports, sets
    /// the state until it ends.
    private var operationInFlight = false
    private var reminderAnnounced = false
    private var helperCheckInFlight = false
    /// The user knows about this pause's lost crash helper; cleared once a helper runs again or the pause ends.
    private var lostHelperReported = false
    private var pauseTimer: Timer?
    /// Delivers the engine's own state changes in order; finished by `stop()`.
    private var engineStates: AsyncStream<AgentPauseState>.Continuation?
    private var engineStatesTask: Task<Void, Never>?
    /// The last measured plan. The pause menu opens with it at once and acts on the newest one.
    private(set) var plan: AgentPausePlan?
    /// How many agents `plan` cannot freeze, by Orca's lists around the time it was measured; nil when not known.
    private(set) var planUnpausable: UnpausableAgents?
    private var planTask: Task<Void, Never>?
    /// The pause menu while it is open, so a newer plan can fill it in.
    private var pauseMenu: NSMenu?
    private var pauseMenuShowsPlan: AgentPausePlan?
    private var pauseMenuShowsUnpausable: UnpausableAgents?
    /// Clears `pauseMenu` when AppKit closes the menu.
    private var pauseMenuObserver: MenuCloseObserver?
    /// The Agents menu while it is open, so newer readings can reach it.
    private(set) var agentsMenu: NSMenu?
    private var agentsMenuContent: AgentsMenuContent?
    /// What the open Agents menu's usage submenu shows. A new plan fills in that submenu only.
    private var agentsMenuUsage: OrcaAgentsMenuUsage?

    /// Seconds between republishing a paused state, so the panel's elapsed time and reminder stay current.
    static let pausedTick: TimeInterval = 30
    /// How long a quit waits for agents to resume before quitting anyway. The crash helper still covers them.
    var resumeBeforeQuitTimeout: TimeInterval = 10
    /// A measured plan younger than this opens the pause menu without measuring again. Measuring takes over a second
    /// (code-signature checks plus a CPU sample), so the menu never waits for it.
    static let planFreshness: TimeInterval = 5
    /// A plan younger than this is not measured again just because the pointer passed over the section.
    static let hoverPrefetchInterval: TimeInterval = 20

    init(
        feed: OrcaAgentFeeding,
        engine: AgentPausing,
        workspaces: OrcaWorkspaceDirectory = OrcaWorkspaceDirectory(),
        canPause: Bool = true,
        orca: TokenBarOrcaOpening,
        panel: TokenBarAgentsPanel?,
        settings: @escaping @MainActor () -> TokenBarAgentsSettings,
        setShowsAgents: @escaping @MainActor (Bool) -> Void,
        openSettings: @escaping @MainActor () -> Void,
        onChange: @escaping @MainActor () -> Void,
        now: @escaping @MainActor () -> Date = Date.init,
        askBeforeQuit: @escaping @MainActor (AgentPauseState) -> AgentQuitPrompt.Choice = TokenBarAgentsController
            .runQuitAlert,
        announce: @escaping @MainActor (String) -> Void = TokenBarAgentsController.postAnnouncement,
        askAfterQuitProblem: @escaping @MainActor (QuitProblem) -> Bool = TokenBarAgentsController.runQuitProblemAlert,
        scheduleAfterMenus: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = TokenBarAgentsController
            .performOnRunLoop,
        showPauseError: @escaping @MainActor (String) -> Void = TokenBarAgentsController.runPauseErrorAlert,
        askAboutLostHelper: @escaping @MainActor () -> Bool = TokenBarAgentsController.runLostHelperAlert,
        postWaitAlert: @escaping WaitAlertPoster = TokenBarAgentsController.postWaitNotification,
        schedule: @escaping @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> @MainActor () -> Void =
            OrcaAgentMonitor.Environment.scheduleOnMain,
        awake: TokenBarAgentsAwake.Environment = TokenBarAgentsAwake.Environment(),
        clearedDefaults: UserDefaults? = nil)
    {
        self.clearedDefaults = clearedDefaults
        self.cleared = clearedDefaults.map(OrcaClearedAgents.load(from:)) ?? OrcaClearedAgents()
        self.feed = feed
        self.engine = engine
        self.workspaces = workspaces
        self.canPause = canPause
        self.showPauseError = showPauseError
        self.askAboutLostHelper = askAboutLostHelper
        self.postWaitAlert = postWaitAlert
        self.schedule = schedule
        self.awake = TokenBarAgentsAwake(environment: awake, refresh: { [weak feed] in feed?.refreshNow() }, now: now)
        self.orca = orca
        self.panel = panel
        self.settings = settings
        self.setShowsAgents = setShowsAgents
        self.openSettings = openSettings
        self.onChange = onChange
        self.now = now
        self.askBeforeQuit = askBeforeQuit
        self.announce = announce
        self.askAfterQuitProblem = askAfterQuitProblem
        self.scheduleAfterMenus = scheduleAfterMenus
    }

    // MARK: - Lifecycle

    /// Starts the feed when the setting allows it, listens for the engine's own state changes, and restores a pause
    /// that outlived the last run (a relaunch after a quit that kept agents paused, or a crash).
    func start() {
        guard !self.isStarted else { return }
        self.isStarted = true
        self.settingsChanged()
        let (states, continuation) = AsyncStream.makeStream(of: AgentPauseState.self)
        self.engineStates = continuation
        self.engineStatesTask = Task { @MainActor [weak self] in
            for await state in states {
                self?.engineReported(state)
            }
        }
        let engine = self.engine
        Task { @MainActor [weak self] in
            if let reporting = engine as? AgentPauseStateReporting {
                await reporting.setStateObserver { continuation.yield($0) }
            }
            let restored = await engine.currentState()
            // A pause or resume the user started meanwhile is newer than what the journal said.
            guard let self, self.isStarted, self.pauseState == .running else { return }
            self.setPauseState(restored)
        }
    }

    /// Stops polling. Never resumes agents: the quit prompt or the crash helper decides that.
    func stop() {
        self.isStarted = false
        self.dropHeldClick()
        self.awake.update(agentsWork: false)
        self.generation += 1
        self.operationInFlight = false
        self.stopFeed()
        self.pauseTimer?.invalidate()
        self.pauseTimer = nil
        self.planTask?.cancel()
        self.planTask = nil
        self.engineStates?.finish()
        self.engineStates = nil
        self.engineStatesTask = nil
        if let reporting = self.engine as? AgentPauseStateReporting {
            Task { await reporting.setStateObserver(nil) }
        }
    }

    /// A state change the engine made by itself, such as a timed pause ending. The controller sets the in-between
    /// states (pausing, resuming) itself, so only settled states are taken from here.
    func engineReported(_ state: AgentPauseState) {
        guard self.isStarted, !self.operationInFlight else { return }
        switch state {
        case .pausing, .resuming: return
        case .running, .paused, .failed: break
        }
        guard DockAgentsText.localized(state) != self.pauseState else { return }
        self.setPauseState(state)
    }

    /// Applies Settings → Dock. The feed also runs while agents are paused, so the panel can say so even with the
    /// section switched off.
    func settingsChanged() {
        guard self.isStarted else { return }
        if !self.settings().showsAgents { self.dropHeldClick() }
        if self.settings().showsAgents || self.pauseState != .running {
            self.startFeed()
        } else {
            self.stopFeed()
            self.snapshot = nil
        }
        self.updateAwake()
        self.onChange()
    }

    private func startFeed() {
        guard !self.isFeedRunning else { return }
        self.isFeedRunning = true
        self.feed.start { [weak self] snapshot, peak in
            self?.receive(snapshot, peak: peak)
        }
    }

    private func stopFeed() {
        guard self.isFeedRunning else { return }
        self.isFeedRunning = false
        self.feed.stop()
    }

    func receive(_ snapshot: OrcaAgentsSnapshot, peak: OrcaAgentsPeak) {
        guard self.isFeedRunning else { return }
        let orcaWasRunning = self.snapshot.map { Self.isOrcaRunning($0.status) } ?? false
        let shown = self.summary.map(Self.withoutHiddenAge)
        self.peak = peak
        self.subagentPeak = (self.feed as? OrcaSubagentPeakProviding)?.subagentPeak ?? .none
        self.reading = (self.feed as? OrcaAgentReadingProviding)?.reading ?? .none
        self.pruneCleared(against: snapshot)
        self.snapshot = self.cleared.applied(to: snapshot)
        if snapshot.status == .ready, !self.reading.isHeldOver {
            self.lastHour.record(snapshot.activeCount + snapshot.subagentCount, at: snapshot.takenAt)
        }
        self.workspaces.update(from: snapshot)
        self.refreshOpenAgentsMenu()
        self.openHeldClick()
        self.checkLongWaits()
        self.awake.noteReading()
        self.updateAwake()
        // Orca is read every few seconds and mostly says the same: redrawing the panel for that is wasted work.
        if self.summary.map(Self.withoutHiddenAge) != shown {
            self.onChange()
        }
        if orcaWasRunning, !Self.isOrcaRunning(snapshot.status) {
            self.orcaQuit()
        }
    }

    typealias WaitAlertPoster = @MainActor (
        _ alert: OrcaWaitAlerts.Alert,
        _ isCurrent: @escaping @MainActor () -> Bool) -> Void

    private var notifiesLongWaits: Bool {
        let settings = self.settings()
        return settings.notifiesLongWaits && settings.showsAgents && self.isFeedRunning
    }

    /// Notifies when agents have waited for the user long enough. A paused agent cannot be answered, so nothing is
    /// said until agents run again.
    private func checkLongWaits() {
        guard self.notifiesLongWaits else {
            self.waitAlerts = OrcaWaitAlerts()
            return
        }
        guard self.pauseState == .running, let snapshot = self.snapshot,
              let alert = self.waitAlerts.alert(
                  for: snapshot,
                  isComplete: self.reading.gap == nil,
                  isHeldOver: self.reading.isHeldOver)
        else { return }
        self.postWaitAlert(alert) { [weak self] in
            guard let self else { return false }
            if self.notifiesLongWaits, self.pauseState == .running, self.waitAlerts.isCurrent(alert) { return true }
            // Answered meanwhile. Any others in the same alert still wait, and get one of their own.
            self.waitAlerts.withdraw(alert)
            return false
        }
    }

    /// Keeps the Mac awake while agents work, when the user asked for that. Paused agents do not work, whatever Orca
    /// still says about them.
    private func updateAwake() {
        let settings = self.settings()
        let wanted = settings.staysAwakeWhileWorking && settings.showsAgents && self.isFeedRunning
            && self.pauseState == .running
        // Read whether or not it is wanted, so switching the option on does not start the limit afresh.
        let agentsWork = self.pauseState == .running && self.awake.countsAsWork(self.snapshot?.agents ?? [])
        self.awake.update(agentsWork: wanted && agentsWork)
    }

    /// `summary` without the reading's time where the panel does not show it: a fresh, complete answer. Every other
    /// state shows how old its figures are.
    private static func withoutHiddenAge(_ summary: DockAgentsSummary) -> DockAgentsSummary {
        guard summary.status == .ready, !summary.isHeldOver else { return summary }
        var summary = summary
        summary.takenAt = .distantPast
        return summary
    }

    private static func isOrcaRunning(_ status: OrcaFeedStatus) -> Bool {
        status != .notRunning && status != .notInstalled
    }

    /// Orca quit while agents were frozen. Quitting Orca ends its agents, but a frozen process cannot act on the
    /// signal that ends it until it is resumed, so it would hold its memory, frozen, for nothing. Resuming exactly the
    /// journal lets each one finish quitting; processes that already ended are skipped.
    private func orcaQuit() {
        switch self.pauseState {
        case .paused, .failed: self.resumeAll()
        case .running, .pausing, .resuming: break
        }
    }

    // MARK: - Panel

    /// What the AGENTS section draws, or nil to hide it: the setting is off, or Orca is not installed. A pause that
    /// may still hold agents always shows, whatever the setting says.
    var summary: DockAgentsSummary? {
        let pauseMatters = self.pauseState != .running
        let settings = self.settings()
        guard settings.showsAgents || pauseMatters else { return nil }
        let snapshot = self.snapshot ?? .unavailable(.unreachable, at: self.now())
        guard snapshot.status != .notInstalled || pauseMatters else { return nil }
        // Before the first reading there is nothing to draw yet; the first one arrives within a poll.
        guard self.snapshot != nil || pauseMatters else { return nil }
        let attention = settings.includesEnded ? snapshot.attention : snapshot.attention.filter(\.state.needsUser)
        var summary = DockAgentsSummary(
            status: snapshot.status,
            activeCount: snapshot.activeCount,
            peakToday: self.peak.count,
            peakAt: self.peak.at,
            subagentCount: snapshot.subagentCount,
            subagentPeakToday: self.subagentPeak.count,
            attention: attention,
            pause: self.pauseState,
            takenAt: snapshot.takenAt,
            gap: self.reading.gap,
            // Orca stopped answering long enough ago that its last list was dropped: the count is unknown.
            isCountKnown: !(snapshot.status == .unreachable && snapshot.agents.isEmpty && !self.reading.isHeldOver
                && self.reading.source == nil),
            isHeldOver: self.reading.isHeldOver,
            isSlow: self.reading.isSlow)
        summary.show(settings.extra, from: snapshot, lastHour: self.lastHour, now: self.now())
        return summary
    }

    /// Routes a click on the AGENTS section (`DockPanelController.onAgentsClick`).
    func handleClick(_ target: DockAgentsHitTarget) {
        switch target {
        case .agents: self.presentAgentsMenu()
        case .pauseButton: self.presentPauseMenu()
        case .resumeButton: self.resumeAll()
        case let .clearButton(agents): self.clear(agents)
        }
    }

    // MARK: - Clearing failed agents

    /// Stops showing `agents`, the failed and stopped ones a control was showing when it was used. Nothing is sent to
    /// Orca. One that has ended again since then is a new event and keeps showing.
    func clear(_ agents: [OrcaAgent]) {
        let count = self.cleared.clear(agents, now: self.now())
        guard count > 0 else { return }
        self.saveCleared()
        self.snapshot = self.snapshot.map(self.cleared.applied(to:))
        self.refreshOpenAgentsMenu()
        self.onChange()
        self.announce(DockAgentsText.plural("dock_agents_cleared_count", count: count))
    }

    /// Forgets cleared agents that have moved on or are long gone, going only by a complete reading of this poll.
    private func pruneCleared(against snapshot: OrcaAgentsSnapshot) {
        guard self.reading.isComplete, !self.reading.isHeldOver, self.reading.failure == nil else { return }
        let before = self.cleared
        self.cleared.prune(against: snapshot, now: self.now())
        if self.cleared != before { self.saveCleared() }
    }

    private func saveCleared() {
        self.clearedDefaults.map(self.cleared.save(to:))
    }

    // MARK: - Agents menu

    func presentAgentsMenu() {
        // Ask for a fresh reading; it reaches the menu while open if anything changed.
        if self.isFeedRunning {
            self.feed.refreshNow()
        }
        // The Agents menu leads to Pause All Agents…; measure now so that menu opens filled in.
        self.prefetchPlan(maximumAge: Self.planFreshness)
        self.agentsMenuUsage = self.plan.map { plan in
            self.now().timeIntervalSince(plan.takenAt) < Self.planFreshness ? .measured(plan) : .measuring
        } ?? .measuring
        let content = self.currentMenuContent
        let menu = OrcaAgentsMenu.make(
            snapshot: content.snapshot,
            peak: content.peak,
            subagentPeak: content.subagentPeak,
            pause: content.pause,
            freshness: content.freshness,
            includesEnded: content.includesEnded,
            usage: self.agentsMenuUsage,
            busiest: content.busiest,
            now: self.now(),
            actions: self.agentsMenuActions)
        self.agentsMenu = menu
        self.agentsMenuContent = content
        defer {
            self.agentsMenu = nil
            self.agentsMenuContent = nil
            self.agentsMenuUsage = nil
        }
        self.panel?.popUp(menu: menu)
    }

    private var currentMenuContent: AgentsMenuContent {
        AgentsMenuContent(
            snapshot: self.snapshot ?? .unavailable(
                self.orca.isOrcaInstalled ? .notRunning : .notInstalled,
                at: self.now()),
            peak: self.peak,
            subagentPeak: self.subagentPeak,
            pause: self.pauseState,
            freshness: OrcaAgentsMenuFreshness(
                gap: self.reading.gap,
                isHeldOver: self.reading.isHeldOver,
                isSlow: self.reading.isSlow),
            includesEnded: self.settings().includesEnded,
            busiest: (self.feed as? OrcaAgentHistoryProviding)?.recentBusyDays() ?? [])
    }

    private func refreshOpenAgentsMenu() {
        guard let menu = self.agentsMenu else { return }
        let content = self.currentMenuContent
        guard content != self.agentsMenuContent else { return }
        if content.pause != self.agentsMenuContent?.pause {
            // What was measured before a pause says nothing about what runs after it.
            self.agentsMenuUsage = .measuring
            self.prefetchPlan(maximumAge: Self.planFreshness)
        }
        self.agentsMenuContent = content
        OrcaAgentsMenu.update(
            menu,
            snapshot: content.snapshot,
            peak: content.peak,
            subagentPeak: content.subagentPeak,
            pause: content.pause,
            freshness: content.freshness,
            includesEnded: content.includesEnded,
            usage: self.agentsMenuUsage,
            busiest: content.busiest,
            now: self.now(),
            actions: self.agentsMenuActions)
    }

    private var agentsMenuActions: OrcaAgentsMenuActions {
        OrcaAgentsMenuActions(
            open: { [weak self] agent in
                self?.orca.openAgent(agent)
            },
            pauseAll: { [weak self] in
                // Opens after the Agents menu has closed.
                self?.afterMenusClose { [weak self] in
                    self?.presentPauseMenu()
                }
            },
            resumeAll: { [weak self] in
                self?.resumeAll()
            },
            openOrca: { [weak self] in
                self?.orca.openOrca()
            },
            openSettings: { [weak self] in
                self?.openSettings()
            },
            clearEnded: { [weak self] agents in
                self?.clear(agents)
            })
    }

    // MARK: - Pause menu

    /// The pointer reached the AGENTS section: measure the plan ahead of a click on the pause glyph.
    func pointerEnteredSection() {
        self.prefetchPlan(maximumAge: Self.hoverPrefetchInterval)
    }

    /// Opens the pause menu at once. While running it shows the last plan, or "Checking agents…" before the first
    /// one, and measures a fresh plan that fills the open menu in. While paused it offers Resume.
    func presentPauseMenu() {
        guard self.isStarted, self.pauseMenu == nil else { return }
        var plan: AgentPausePlan?
        if self.pauseState == .running {
            plan = self.plan
            self.prefetchPlan(maximumAge: Self.planFreshness)
        }
        let menu = AgentPauseMenu.make(
            state: self.pauseState,
            plan: plan,
            unpausable: self.planUnpausable,
            now: self.now(),
            unavailableReason: self.canPause ? nil : DockAgentsText.string("dock_agents_pause_no_helper"),
            actions: self.pauseMenuActions)
        self.pauseMenu = menu
        self.pauseMenuShowsUnpausable = self.planUnpausable
        self.pauseMenuShowsPlan = plan
        let observer = MenuCloseObserver { [weak self, weak menu] in
            guard let self, self.pauseMenu === menu else { return }
            self.pauseMenuClosed()
        }
        menu.delegate = observer
        self.pauseMenuObserver = observer
        // Blocks while the menu tracks; a plan that arrives meanwhile fills it in through `refreshOpenPauseMenu`.
        let result = self.panel?.popUp(menu: menu)
        if result?.shown != true, self.pauseMenu === menu {
            self.pauseMenuClosed()
        }
    }

    private func pauseMenuClosed() {
        self.pauseMenu = nil
        self.pauseMenuShowsPlan = nil
        self.pauseMenuShowsUnpausable = nil
        self.pauseMenuObserver = nil
    }

    /// Measures a new plan unless one younger than `maximumAge` exists or one is being measured. Never blocks: the
    /// engine works off the main thread.
    func prefetchPlan(maximumAge: TimeInterval) {
        guard self.isStarted, self.pauseState == .running, self.planTask == nil else { return }
        if let plan = self.plan, self.now().timeIntervalSince(plan.takenAt) < maximumAge { return }
        let engine = self.engine
        let before = self.unpausableCounter
        self.planTask = Task { @MainActor [weak self] in
            let plan = await engine.plan()
            guard let self, !Task.isCancelled else { return }
            self.planTask = nil
            self.plan = plan
            self.planUnpausable = .settled(before: before(plan), after: self.unpausableCounter(plan))
            self.refreshOpenPauseMenu()
            if let menu = self.agentsMenu {
                self.agentsMenuUsage = .measured(plan)
                OrcaAgentsMenu.updateUsage(.measured(plan), in: menu)
            }
        }
    }

    /// Fills the open pause menu in with the newest plan when what it would show changed. Figures that only moved a
    /// little do not rebuild it under the pointer.
    private func refreshOpenPauseMenu() {
        guard let menu = self.pauseMenu else { return }
        let plan = self.pauseState == .running ? self.plan : nil
        if let plan, let shown = self.pauseMenuShowsPlan, shown.targets.map(\.id) == plan.targets.map(\.id),
           shown.midTurnCount == plan.midTurnCount, self.pauseMenuShowsUnpausable == self.planUnpausable
        {
            return
        }
        AgentPauseMenu.update(
            menu,
            state: self.pauseState,
            plan: plan,
            unpausable: self.planUnpausable,
            now: self.now(),
            unavailableReason: self.canPause ? nil : DockAgentsText.string("dock_agents_pause_no_helper"),
            actions: self.pauseMenuActions)
        self.pauseMenuShowsPlan = plan
        self.pauseMenuShowsUnpausable = self.planUnpausable
    }

    // MARK: - Pausing

    func pause(_ plan: AgentPausePlan, duration: AgentPauseDuration) {
        guard self.pauseState == .running, !plan.targets.isEmpty else { return }
        let generation = self.beginOperation(.pausing)
        let engine = self.engine
        Task { @MainActor [weak self] in
            let state: AgentPauseState
            do {
                state = try await engine.pause(plan, duration: duration)
            } catch {
                // The engine knows what, if anything, it froze before failing.
                let current = await engine.currentState()
                guard current == .running else {
                    self?.finishOperation(generation, state: current)
                    return
                }
                // Nothing is frozen: stay running, and say why.
                guard let self, self.finishOperation(generation, state: .running) else { return }
                self.showPauseError(Self.pauseFailedMessage(error))
                return
            }
            self?.finishOperation(generation, state: state)
        }
    }

    /// Resumes everything the pause journal holds. Available whenever a pause may hold agents, Orca running or not.
    /// Safe to repeat: a second request while one runs does nothing.
    func resumeAll() {
        switch self.pauseState {
        case .running, .resuming: return
        case .paused, .pausing, .failed: break
        }
        let generation = self.beginOperation(.resuming)
        let engine = self.engine
        Task { @MainActor [weak self] in
            let state = await engine.resume()
            self?.finishOperation(generation, state: state)
        }
    }

    private func beginOperation(_ state: AgentPauseState) -> Int {
        self.generation += 1
        self.operationInFlight = true
        self.setPauseState(state)
        return self.generation
    }

    /// Applies an operation's result, unless a newer request or `stop()` came after it. True when applied.
    @discardableResult
    private func finishOperation(_ generation: Int, state: AgentPauseState) -> Bool {
        guard self.isStarted, generation == self.generation else { return false }
        self.operationInFlight = false
        self.setPauseState(state)
        return true
    }

    /// Why a pause was refused, in the app's language; never names agents or workspaces.
    private static func pauseFailedMessage(_ error: any Error) -> String {
        (error as? AgentPauseError).map(DockAgentsText.message(for:))
            ?? DockAgentsText.string("dock_agents_pause_failed")
    }

    private func setPauseState(_ state: AgentPauseState) {
        let state = DockAgentsText.localized(state)
        let wasPaused = self.pauseState.isPaused
        self.pauseState = state
        if !state.isPaused || !wasPaused {
            self.reminderAnnounced = false
        }
        if !self.mayHoldAgents {
            self.lostHelperReported = false
        }
        if state != .running {
            // What was measured before a pause says nothing about what runs after it.
            self.plan = nil
            self.planUnpausable = nil
            self.planTask?.cancel()
            self.planTask = nil
        }
        self.updatePauseTimer()
        self.refreshOpenAgentsMenu()
        self.refreshOpenPauseMenu()
        // Starts or stops the feed, which runs while paused, and publishes the new state.
        self.settingsChanged()
    }

    private func updatePauseTimer() {
        let needsTick = switch self.pauseState {
        case .paused, .failed: true
        case .running, .pausing, .resuming: false
        }
        guard self.isStarted, needsTick else {
            self.pauseTimer?.invalidate()
            self.pauseTimer = nil
            return
        }
        guard self.pauseTimer == nil else { return }
        let timer = Timer(timeInterval: Self.pausedTick, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.pauseTimer = timer
    }

    /// While paused: republishes so the elapsed time stays current, and announces the reminder once. While paused or
    /// after a failure, it also asks the engine for the truth, since the crash helper or `--resume-now` can resume
    /// agents behind the app's back. The engine ends a timed pause that is past its end when asked: only it knows, by
    /// the boot clock. `resumesAt` is a wall-clock time for display, which a clock change makes wrong.
    func tick() {
        if case let .paused(since, _, _) = self.pauseState {
            let now = self.now()
            if AgentPauseReminder.isDue(self.pauseState, now: now), !self.reminderAnnounced {
                self.reminderAnnounced = true
                self.announce(AgentPauseReminder.text(since: since, now: now))
            }
            self.onChange()
        }
        self.reconcileWithEngine()
        self.checkHelper()
    }

    /// Paused, or failed in a way that may have left agents frozen, with nothing being done about it right now.
    private var mayHoldAgents: Bool {
        switch self.pauseState {
        case .paused, .failed: true
        case .running, .pausing, .resuming: false
        }
    }

    /// Makes sure a crash helper still covers the pause, starting a new one when it died. When that fails, says so
    /// once and keeps trying on later ticks. The agents stay paused unless the user chooses to resume them.
    func checkHelper() {
        guard let checking = self.engine as? AgentPauseHelperChecking, self.isStarted, self.mayHoldAgents,
              !self.helperCheckInFlight, !self.operationInFlight, case .none = self.quit
        else { return }
        self.helperCheckInFlight = true
        let generation = self.generation
        Task { @MainActor [weak self] in
            let health = await checking.checkHelper()
            guard let self else { return }
            self.helperCheckInFlight = false
            guard generation == self.generation else { return }
            switch health {
            case .running, .rearmed: self.lostHelperReported = false
            case .failed: self.reportLostHelper()
            case .notNeeded, .unknown: break
            }
        }
    }

    private func reportLostHelper() {
        guard !self.lostHelperReported, self.mayHoldAgents else { return }
        self.lostHelperReported = true
        // Never on top of an open menu.
        self.afterMenusClose { [weak self] in
            guard let self, self.isStarted, self.mayHoldAgents, case .none = self.quit else { return }
            if self.askAboutLostHelper() {
                self.resumeAll()
            }
        }
    }

    /// Runs `action` once AppKit has left every menu's tracking loop, from the run loop rather than from a Swift task:
    /// a menu opened inside a task would block other main-actor work (such as a plan arriving) while it tracks.
    private func afterMenusClose(_ action: @escaping @MainActor () -> Void) {
        self.scheduleAfterMenus(action)
    }

    /// Takes the engine's current state when no request of the controller's own is running.
    func reconcileWithEngine() {
        guard !self.operationInFlight else { return }
        let engine = self.engine
        let generation = self.generation
        Task { @MainActor [weak self] in
            let state = await engine.currentState()
            guard let self, generation == self.generation else { return }
            self.engineReported(state)
        }
    }

    // MARK: - Context menu

    /// Whether there is anything to check a pause against, by the Agents menu's rule: not while Orca is closed or
    /// unreadable. Without a reading (the section is off, or the first one is still due), whether Orca is running.
    private var canCheckPause: Bool {
        guard let status = self.snapshot?.status else { return self.orca.isOrcaRunning }
        return status == .ready || status == .unreachable
    }

    /// Items for the panels' right-click menu: the section toggle, Pause or Resume, and Open Orca. Resume stays
    /// whenever a pause may hold agents, even when Orca is gone or the section is off. Pause is disabled while Orca
    /// is not running; the menu must not enable its items automatically.
    ///
    /// `resumeOnly` is the widget strip's menu: nothing while agents run, and otherwise only Resume, so a pause can
    /// be ended from whichever panel is showing.
    func contextMenuItems(resumeOnly: Bool = false) -> [NSMenuItem] {
        let installed = self.orca.isOrcaInstalled && !resumeOnly
        var items: [NSMenuItem] = []
        if installed {
            let showsAgents = self.settings().showsAgents
            items.append(DockMenuItem(title: DockAgentsText.string("dock_agents_menu_show_agents"), isOn: showsAgents)
                { [weak self] in
                    self?.setShowsAgents(!showsAgents)
                })
        }
        switch self.pauseState {
        case .running:
            if installed {
                let pause = DockMenuItem(title: DockAgentsText.string("dock_agents_menu_pause_all")) { [weak self] in
                    // Opens after the context menu has closed.
                    self?.afterMenusClose { [weak self] in
                        self?.presentPauseMenu()
                    }
                }
                pause.isEnabled = self.canCheckPause
                items.append(pause)
            }
        case .paused, .pausing, .failed:
            items.append(DockMenuItem(title: DockAgentsText.string("dock_agents_menu_resume_all")) { [weak self] in
                self?.resumeAll()
            })
        case .resuming:
            let item = NSMenuItem(
                title: DockAgentsText.string("dock_agents_menu_resuming"),
                action: nil,
                keyEquivalent: "")
            item.isEnabled = false
            items.append(item)
        }
        if installed {
            items.append(DockMenuItem(title: DockAgentsText.string("dock_agents_menu_open_orca")) { [weak self] in
                self?.orca.openOrca()
            })
        }
        return items
    }

    // MARK: - Quitting

    enum QuitStage {
        case none
        /// The user's choice is being carried out; another quit request waits for it.
        case working
        /// Done: the next pass through the quit path goes straight on.
        case approved
    }

    /// Why the quit prompt's choice could not be carried out.
    enum QuitProblem: Equatable {
        /// Some agents did not resume, or resuming took too long. Quitting leaves them to the crash helper.
        case resumeIncomplete
        /// Token Bar could not record that the agents should stay paused, so the crash helper would resume them.
        case keepPausedNotSaved
    }

    /// Called from the app's `applicationShouldTerminate`. Nil lets the quit go on at once; otherwise the reply to
    /// give.
    ///
    /// While a pause may hold agents, asks first. "Resume and Quit" resumes the agents; "Keep Paused and Quit" tells
    /// the engine the quit is deliberate, so its crash helper leaves them paused. Either way the reply is
    /// `.terminateLater`: AppKit holds this very quit open, so a restart, shutdown or logout that asked for it goes on
    /// afterwards. Only Cancel, or Don't Quit after a problem, cancels it.
    ///
    /// `whenSettled` is called exactly once for each quit held open, never before this returns: true to go ahead,
    /// false to cancel. Asking again meanwhile returns `.terminateLater` without a second call.
    ///
    /// While a resume is still running, the quit waits for it and then asks if anything stayed frozen.
    func terminationReply(whenSettled: @escaping @MainActor (Bool) -> Void) -> NSApplication.TerminateReply? {
        self.dropHeldClick()
        switch self.quit {
        case .approved: return nil
        case .working: return .terminateLater
        case .none: break
        }
        if self.pauseState == .resuming {
            self.holdQuit(whenSettled)
            self.finishResumingThenQuit()
            return .terminateLater
        }
        guard AgentQuitPrompt.isNeeded(for: self.pauseState) else { return nil }
        let choice = self.askBeforeQuit(self.pauseState)
        guard choice != .cancel else { return .terminateCancel }
        self.holdQuit(whenSettled)
        self.carryOut(choice)
        return .terminateLater
    }

    private func holdQuit(_ whenSettled: @escaping @MainActor (Bool) -> Void) {
        self.quit = .working
        self.quitSettled = whenSettled
    }

    private func carryOut(_ choice: AgentQuitPrompt.Choice) {
        switch choice {
        case .cancel: self.settleQuit(false)
        case .resumeAndQuit: self.resumeThenQuit()
        case .keepPausedAndQuit: self.keepPausedThenQuit()
        }
    }

    private func resumeThenQuit() {
        self.resumeForQuit { [weak self] state in
            if state == .running {
                self?.settleQuit(true)
            } else {
                // Partial or too slow: the journal still holds what is frozen. Say so before going on.
                self?.quitHitProblem(.resumeIncomplete)
            }
        }
    }

    /// The user had already asked to resume. Nothing left frozen: quit without a word. Otherwise ask as usual.
    private func finishResumingThenQuit() {
        self.resumeForQuit { [weak self] state in
            guard let self else { return }
            switch state {
            case .running: self.settleQuit(true)
            case nil: self.quitHitProblem(.resumeIncomplete)
            case .paused, .pausing, .resuming, .failed: self.carryOut(self.askBeforeQuit(self.pauseState))
            }
        }
    }

    /// Resumes, then hands over the state, or nil when it took too long. Safe while another resume runs: the engine
    /// does one at a time, and the second finds nothing left to do.
    private func resumeForQuit(_ done: @escaping @MainActor (AgentPauseState?) -> Void) {
        let generation = self.beginOperation(.resuming)
        let engine = self.engine
        self.whileQuitting {
            await engine.resume()
        } then: { [weak self] state in
            if let state {
                self?.finishOperation(generation, state: state)
            }
            done(state)
        } late: { [weak self] state in
            // After Don't Quit the panel still has to show how the resume ended.
            self?.finishOperation(generation, state: state)
        }
    }

    private func keepPausedThenQuit() {
        let handler = self.engine as? AgentPauseQuitHandling
        let engine = self.engine
        self.whileQuitting {
            if await handler?.keepPausedForQuit() == true { return true }
            // The pause may have ended while the question was open: nothing is left to keep. The engine is asked,
            // because its reports may not reach the main actor while an alert is up.
            return await engine.currentState() == .running
        } then: { [weak self] saved in
            if saved == true {
                self?.settleQuit(true)
            } else {
                self?.quitHitProblem(.keepPausedNotSaved)
            }
        }
    }

    /// Runs `work` off the main actor and hands its result, or nil after `resumeBeforeQuitTimeout`, to `done`. A
    /// result that comes after that nil goes to `late`.
    ///
    /// AppKit waits for the reply inside a modal loop that may have been entered from the main dispatch queue. A
    /// main-actor task cannot run there, so nothing on this path may need one: `done` comes through the run loop.
    private func whileQuitting<T: Sendable>(
        _ work: @escaping @Sendable () async -> T,
        then done: @escaping @MainActor (T?) -> Void,
        late: @escaping @MainActor (T) -> Void = { _ in })
    {
        let timeout = self.resumeBeforeQuitTimeout
        let done = MainRunLoopCallback(done)
        let late = MainRunLoopCallback(late)
        Task.detached {
            await done.deliver(Self.value(within: timeout, of: work, late: { late.deliver($0) }))
        }
    }

    private func quitHitProblem(_ problem: QuitProblem) {
        let quits = self.askAfterQuitProblem(problem)
        self.settleQuit(quits)
        if !quits {
            // A resume that is still running no longer holds the panel at "Resuming"; its result comes later.
            if problem == .resumeIncomplete { self.operationInFlight = false }
            // Show whatever the engine now knows, for example a partial resume.
            self.reconcileWithEngine()
        }
    }

    private func settleQuit(_ approved: Bool) {
        self.quit = approved ? .approved : .none
        let settled = self.quitSettled
        self.quitSettled = nil
        settled?(approved)
    }

    /// `work`'s result, or nil when it takes longer than `timeout`. The work itself keeps running, and `late` gets
    /// the result it then ends with.
    nonisolated static func value<T: Sendable>(
        within timeout: TimeInterval,
        of work: @escaping @Sendable () async -> T,
        late: @escaping @Sendable (T) -> Void = { _ in }) async -> T?
    {
        let finished = OSAllocatedUnfairLock(initialState: false)
        return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            @Sendable func finish(_ value: T?) {
                let first = finished.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first {
                    continuation.resume(returning: value)
                } else if let value {
                    late(value)
                }
            }
            Task.detached { await finish(work()) }
            Task.detached {
                try? await Task.sleep(for: .seconds(timeout))
                finish(nil)
            }
        }
    }
}

// MARK: - Pause menu contents

extension TokenBarAgentsController {
    var isMeasuringPlan: Bool {
        self.planTask != nil
    }

    /// Counts what a plan leaves out against Orca's list as it stands now.
    private var unpausableCounter: (AgentPausePlan) -> UnpausableAgents? {
        let snapshot = self.snapshot
        let reading = self.reading
        return { plan in
            plan.unpausable(in: snapshot, isHeldOver: reading.isHeldOver, isComplete: reading.gap == nil)
        }
    }

    private var pauseMenuActions: AgentPauseMenuActions {
        AgentPauseMenuActions(
            pause: { [weak self] duration in
                // The newest plan, which may have arrived after the menu opened.
                guard let self, let plan = self.plan else { return }
                self.pause(plan, duration: duration)
            },
            resume: { [weak self] in
                self?.resumeAll()
            })
    }
}

// MARK: - Alerts, notifications and announcements

extension TokenBarAgentsController {
    /// The feed keeps its own lock state, which can miss an unlock too.
    func noteUserPresence() {
        self.feed.noteUserPresence()
    }

    /// A click on the notification about a long wait: opens its agent as the Agents menu does. Brings Orca forward when
    /// it spoke of several agents, and when the agent no longer waits or cannot be found in a current list. A click
    /// that started the app waits for the first list. The latest click counts.
    func openWaitingAgent(key: String?) {
        let awaitsFirstList = self.isFeedRunning && self.settings().showsAgents
            && (self.snapshot == nil || self.heldClick != nil)
        self.dropHeldClick()
        guard let key, awaitsFirstList else {
            self.open(waitingAgent: key)
            return
        }
        self.heldClick = (key, self.schedule(Self.heldClickLimit) { [weak self] in
            self?.heldClick = nil
            self?.orca.openOrca()
        })
    }

    private func open(waitingAgent key: String?) {
        guard let key, !self.reading.isHeldOver, let agent = self.snapshot?.waitingAgent(withKey: key) else {
            self.orca.openOrca()
            return
        }
        self.orca.openAgent(agent)
    }

    /// Carries out a held click once Orca has answered, if only that it is not running. Until then the limit runs on.
    private func openHeldClick() {
        guard let key = self.heldClick?.key, !self.reading.isHeldOver else { return }
        switch self.snapshot?.status {
        case .ready, .notRunning, .notInstalled:
            self.dropHeldClick()
            self.open(waitingAgent: key)
        case .unreachable, .formatChanged, nil: break
        }
    }

    private func dropHeldClick() {
        self.heldClick?.cancelLimit()
        self.heldClick = nil
    }

    static func runQuitAlert(_ state: AgentPauseState) -> AgentQuitPrompt.Choice {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("dock_agents_quit_title")
        alert.informativeText = L("dock_agents_quit_message")
        alert.addButton(withTitle: L("dock_agents_quit_resume"))
        alert.addButton(withTitle: L("dock_agents_quit_keep"))
        let cancel = alert.addButton(withTitle: L("dock_agents_quit_cancel"))
        cancel.keyEquivalent = "\u{1b}"
        NSApp.activate()
        return AgentQuitPrompt.choice(for: alert.runModal())
    }

    static func runQuitProblemAlert(_ problem: QuitProblem) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch problem {
        case .resumeIncomplete:
            alert.messageText = L("dock_agents_quit_resume_failed_title")
            alert.informativeText = L("dock_agents_quit_resume_failed_message")
        case .keepPausedNotSaved:
            alert.messageText = L("dock_agents_quit_keep_failed_title")
            alert.informativeText = L("dock_agents_quit_keep_failed_message")
        }
        alert.addButton(withTitle: L("dock_agents_quit_anyway"))
        let stay = alert.addButton(withTitle: L("dock_agents_quit_dont"))
        stay.keyEquivalent = "\u{1b}"
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func runPauseErrorAlert(_ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = DockAgentsText.string("dock_agents_pause_error_title")
        alert.informativeText = message
        NSApp.activate()
        alert.runModal()
    }

    static func runLostHelperAlert() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = DockAgentsText.string("dock_agents_helper_lost_title")
        alert.informativeText = DockAgentsText.string("dock_agents_helper_lost_message")
        alert.addButton(withTitle: DockAgentsText.string("dock_agents_helper_lost_keep"))
        alert.addButton(withTitle: DockAgentsText.string("dock_agents_menu_resume_all"))
        NSApp.activate()
        return alert.runModal() == .alertSecondButtonReturn
    }

    static func postWaitNotification(
        _ alert: OrcaWaitAlerts.Alert,
        isCurrent: @escaping @MainActor () -> Bool)
    {
        AppNotifications.shared.post(
            idPrefix: "orca-agent-waiting",
            title: alert.title,
            body: alert.body,
            identifier: TokenBarAgentWaitNotification.requestIdentifier(for: alert),
            categoryIdentifier: TokenBarAgentWaitNotification.categoryIdentifier,
            isCurrent: isCurrent)
    }

    static func performOnRunLoop(_ action: @escaping @MainActor () -> Void) {
        RunLoop.main.perform(inModes: [.default]) {
            MainActor.assumeIsolated { action() }
        }
    }

    static func postAnnouncement(_ text: String) {
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ])
    }
}

/// A main-actor callback that background work can call. It goes through the main run loop rather than the main
/// dispatch queue, so it also arrives while AppKit waits in a modal loop for the reply to a quit.
private struct MainRunLoopCallback<Value: Sendable>: @unchecked Sendable {
    private let body: @MainActor (Value) -> Void

    init(_ body: @escaping @MainActor (Value) -> Void) {
        self.body = body
    }

    func deliver(_ value: Value) {
        RunLoop.main.perform(inModes: [.default, .modalPanel]) {
            MainActor.assumeIsolated { self.body(value) }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }
}

/// Tells its owner when AppKit closes a menu.
@MainActor
private final class MenuCloseObserver: NSObject, NSMenuDelegate {
    private let onClose: @MainActor () -> Void

    init(onClose: @escaping @MainActor () -> Void) {
        self.onClose = onClose
    }

    nonisolated func menuDidClose(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            self.onClose()
        }
    }
}

// MARK: - What the open menu shows

extension TokenBarAgentsController {
    /// Everything the Agents menu shows, so an open menu is rebuilt only when some of it changed.
    struct AgentsMenuContent: Equatable {
        var snapshot: OrcaAgentsSnapshot
        var peak: OrcaAgentsPeak
        var subagentPeak: OrcaAgentsPeak
        var pause: AgentPauseState
        var freshness: OrcaAgentsMenuFreshness
        var includesEnded: Bool
        var busiest: [OrcaAgentsBusyDay]

        static func == (lhs: Self, rhs: Self) -> Bool {
            // The reading's time alone changes on every poll; ignore it unless the menu shows it.
            lhs.snapshot.status == rhs.snapshot.status && lhs.snapshot.agents == rhs.snapshot.agents
                && (lhs.snapshot.status != .unreachable || lhs.snapshot.takenAt == rhs.snapshot.takenAt)
                && lhs.peak == rhs.peak && lhs.subagentPeak == rhs.subagentPeak && lhs.pause == rhs.pause
                && lhs.includesEnded == rhs.includesEnded
                && lhs.freshness == rhs.freshness && lhs.busiest == rhs.busiest
        }
    }
}
