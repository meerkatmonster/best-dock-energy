import AppKit

// MARK: - Agents menu

/// How current and complete the Agents menu's list is.
public struct OrcaAgentsMenuFreshness: Equatable, Sendable {
    /// What Orca left out (workspaces or agents), so the counts are a lower bound; nil when the list is complete.
    public var gap: OrcaListGap?
    /// True when the list is held over from an earlier answer (dated by the snapshot's `takenAt`).
    public var isHeldOver: Bool
    /// True when Orca's last poll timed out while its previous list still stands: it is slow, not gone.
    public var isSlow: Bool

    public init(gap: OrcaListGap? = nil, isHeldOver: Bool, isSlow: Bool = false) {
        self.gap = gap
        self.isHeldOver = isHeldOver
        self.isSlow = isSlow
    }

    /// False when Orca left workspaces or agents out.
    public var isComplete: Bool {
        self.gap == nil
    }

    public static let live = OrcaAgentsMenuFreshness(isHeldOver: false)
}

/// What the Agents menu knows about how much CPU and memory each agent uses.
public enum OrcaAgentsMenuUsage: Equatable, Sendable {
    /// Being measured now; `OrcaAgentsMenu.updateUsage(_:in:)` fills it in.
    case measuring
    case measured(AgentPausePlan)
}

/// What the Agents menu's commands do. The app supplies them; the menu itself never touches Orca or the pause engine.
public struct OrcaAgentsMenuActions {
    /// Opens the agent's exact terminal, or its workspace for a chat.
    public var open: @MainActor (OrcaAgent) -> Void
    /// Shows the pause menu, which lists what would be paused and asks for how long.
    public var pauseAll: @MainActor () -> Void
    public var resumeAll: @MainActor () -> Void
    public var openOrca: @MainActor () -> Void
    public var openSettings: @MainActor () -> Void
    /// Clears the failed and stopped agents the menu item counted. Without it the menu has no such item.
    public var clearEnded: (@MainActor ([OrcaAgent]) -> Void)?

    public init(
        open: @escaping @MainActor (OrcaAgent) -> Void,
        pauseAll: @escaping @MainActor () -> Void,
        resumeAll: @escaping @MainActor () -> Void,
        openOrca: @escaping @MainActor () -> Void,
        openSettings: @escaping @MainActor () -> Void,
        clearEnded: (@MainActor ([OrcaAgent]) -> Void)? = nil)
    {
        self.open = open
        self.pauseAll = pauseAll
        self.resumeAll = resumeAll
        self.openOrca = openOrca
        self.openSettings = openSettings
        self.clearEnded = clearEnded
    }
}

/// Builds the menu shown when the usage panel's AGENTS section is clicked: what is active, what needs the user, and
/// the commands to open Orca or pause every agent.
///
/// Rows are standard menu items, so VoiceOver reads their titles and subtitles. Only workspace and project names,
/// the agent's kind and a state word appear: Token Bar's model has no field for prompts or replies.
@MainActor
public enum OrcaAgentsMenu {
    /// Rows shown per section before the rest move into a "more" submenu, so the menu fits above the Dock.
    static let rowsPerSection = 6
    /// The same for the submenu of finished agents, which has the screen to itself.
    static let rowsPerSubmenu = 13

    public static var footer: String {
        DockAgentsText.string("dock_agents_menu_footer")
    }

    static var opensWorkspace: String {
        DockAgentsText.string("dock_agents_menu_opens_workspace")
    }

    public static func make(
        snapshot: OrcaAgentsSnapshot,
        peak: OrcaAgentsPeak,
        subagentPeak: OrcaAgentsPeak = .none,
        pause: AgentPauseState,
        freshness: OrcaAgentsMenuFreshness = .live,
        includesEnded: Bool = true,
        usage: OrcaAgentsMenuUsage? = nil,
        busiest: [OrcaAgentsBusyDay] = [],
        now: Date = Date(),
        actions: OrcaAgentsMenuActions)
        -> NSMenu
    {
        let menu = NSMenu(title: DockAgentsText.string("dock_agents_menu_title"))
        menu.autoenablesItems = false
        self.fill(
            menu,
            with: Content(
                snapshot: snapshot,
                peak: peak,
                subagentPeak: subagentPeak,
                pause: pause,
                freshness: freshness,
                includesEnded: includesEnded,
                usage: usage,
                busiest: busiest),
            now: now,
            actions: actions)
        return menu
    }

    /// Rebuilds an open menu with newer figures. Callers skip it when nothing shown has changed, so an open submenu is
    /// not closed for nothing.
    public static func update(
        _ menu: NSMenu,
        snapshot: OrcaAgentsSnapshot,
        peak: OrcaAgentsPeak,
        subagentPeak: OrcaAgentsPeak = .none,
        pause: AgentPauseState,
        freshness: OrcaAgentsMenuFreshness = .live,
        includesEnded: Bool = true,
        usage: OrcaAgentsMenuUsage? = nil,
        busiest: [OrcaAgentsBusyDay] = [],
        now: Date = Date(),
        actions: OrcaAgentsMenuActions)
    {
        menu.removeAllItems()
        self.fill(
            menu,
            with: Content(
                snapshot: snapshot,
                peak: peak,
                subagentPeak: subagentPeak,
                pause: pause,
                freshness: freshness,
                includesEnded: includesEnded,
                usage: usage,
                busiest: busiest),
            now: now,
            actions: actions)
    }

    /// What the menu shows.
    private struct Content {
        var snapshot: OrcaAgentsSnapshot
        var peak: OrcaAgentsPeak
        var subagentPeak: OrcaAgentsPeak
        var pause: AgentPauseState
        var freshness: OrcaAgentsMenuFreshness
        var includesEnded: Bool
        var usage: OrcaAgentsMenuUsage?
        var busiest: [OrcaAgentsBusyDay]
    }

    private static func fill(_ menu: NSMenu, with content: Content, now: Date, actions: OrcaAgentsMenuActions) {
        let snapshot = content.snapshot
        let pause = content.pause
        let freshness = content.freshness
        menu.addItem(.sectionHeader(title: DockAgentsText.string("dock_agents_menu_title")))
        for line in self.statusLines(
            snapshot: snapshot, peak: content.peak, isSlow: freshness.isSlow, isPaused: pause.isPaused, now: now)
        {
            menu.addItem(AgentMenuParts.note(line))
        }
        if let line = self.subagentLine(snapshot: snapshot, peak: content.subagentPeak, isPaused: pause.isPaused) {
            menu.addItem(AgentMenuParts.note(line))
        }
        for line in self.freshnessLines(freshness, status: snapshot.status, takenAt: snapshot.takenAt, now: now) {
            menu.addItem(AgentMenuParts.note(line, isDetail: true))
        }
        if let line = AgentPauseMenu.statusLine(pause, now: now) {
            menu.addItem(AgentMenuParts.note(line))
        }

        // A stale reading from before Orca stopped answering is still worth showing; nothing at all is not.
        let showsAgents = snapshot.status == .ready || (snapshot.status == .unreachable && !snapshot.agents.isEmpty)
        if showsAgents {
            let attention = snapshot.attention
            let needsYou = attention.filter(\.state.needsUser)
            let ended = content.includesEnded ? attention.filter(\.state.endedBadly) : []
            if !needsYou.isEmpty {
                menu.addItem(.separator())
                menu.addItem(.sectionHeader(title: DockAgentsText.format("dock_agents_menu_needs_you", needsYou.count)))
                self.addRows(for: needsYou, to: menu, now: now, actions: actions)
            }
            if !ended.isEmpty {
                menu.addItem(.separator())
                menu.addItem(.sectionHeader(title: DockAgentsText.format("dock_agents_menu_ended", ended.count)))
                if let clearEnded = actions.clearEnded {
                    let clear = DockMenuItem(title: DockAgentsClearText.title(for: ended)) { clearEnded(ended) }
                    clear.toolTip = DockAgentsClearText.tip
                    menu.addItem(clear)
                }
                self.addRows(for: ended, to: menu, now: now, actions: actions)
            }
            if needsYou.isEmpty, ended.isEmpty, snapshot.status == .ready {
                menu.addItem(AgentMenuParts.note(
                    DockAgentsText.string("dock_agents_menu_nothing_needs_you"),
                    isDetail: true))
            }

            let working = snapshot.agents.filter { $0.state == .working || $0.state == .monitoring }
            menu.addItem(.separator())
            menu.addItem(self.workingItem(working, now: now, actions: actions))
            let finished = snapshot.finishedUnread
            if !finished.isEmpty {
                menu.addItem(self.finishedItem(finished, now: now, actions: actions))
            }
            // Paused agents use no CPU, so there is nothing to rank.
            if let usage = content.usage, pause == .running, !snapshot.agents.isEmpty {
                menu.addItem(self.usageItem(usage))
            }
        }

        if content.busiest.contains(where: { $0.peak != nil }) {
            if !showsAgents { menu.addItem(.separator()) }
            menu.addItem(self.busiestItem(content.busiest, now: now))
        }

        menu.addItem(.separator())
        // With Orca closed or unreadable there is nothing a pause could be checked against.
        let canPause = snapshot.status == .ready || snapshot.status == .unreachable
        for item in self.pauseItems(pause, canPause: canPause, actions: actions) {
            menu.addItem(item)
        }
        menu.addItem(DockMenuItem(title: DockAgentsText.string("dock_agents_menu_open_orca")) {
            actions.openOrca()
        })
        menu.addItem(DockMenuItem(title: DockAgentsText.string("dock_agents_menu_settings")) {
            actions.openSettings()
        })
        menu.addItem(.separator())
        let footer = NSMenuItem(title: self.footer, action: nil, keyEquivalent: "")
        footer.isEnabled = false
        menu.addItem(footer)
        AgentMenuParts.layOutReadOnlyItems(in: menu)
    }

    // MARK: - Sections

    /// "7 active now · peak today 12 at 14:05", or why there is no count. While paused the active count is left
    /// out, as in the hover text: Orca still counts the paused agents as working.
    static func statusLines(
        snapshot: OrcaAgentsSnapshot,
        peak: OrcaAgentsPeak,
        isSlow: Bool = false,
        isPaused: Bool = false,
        now: Date) -> [String]
    {
        let peakText = self.peakText(peak)
        if isPaused, snapshot.status == .ready || snapshot.status == .unreachable {
            return [
                snapshot.status == .unreachable
                    ? DockAgentsText.string(isSlow ? "dock_agents_menu_slow" : "dock_agents_menu_not_answering") : nil,
                peak.hasAgents ? peakText.capitalizedFirst : nil,
            ].compactMap(\.self)
        }
        switch snapshot.status {
        case .ready:
            return [DockAgentsText.format("dock_agents_menu_active_now", snapshot.activeCount, peakText)]
        case .unreachable:
            let age = AgentMenuFormatting.ago(since: snapshot.takenAt, now: now)
            return [
                DockAgentsText.string(isSlow ? "dock_agents_menu_slow" : "dock_agents_menu_not_answering"),
                DockAgentsText.format("dock_agents_menu_last_reading", age, snapshot.activeCount, peakText),
            ]
        case .notRunning:
            return [
                DockAgentsText.string("dock_agents_menu_not_running"),
                peak.hasAgents ? peakText.capitalizedFirst : nil,
            ].compactMap(\.self)
        case .formatChanged:
            return [
                DockAgentsText.string("dock_agents_menu_format_changed"),
                DockAgentsText.string("dock_agents_menu_format_changed_detail"),
            ]
        case .notInstalled:
            return [DockAgentsText.string("dock_agents_menu_not_installed")]
        }
    }

    /// "11 subagents · peak today 17 at 14:05" under the agents' own line. Nil on a day without any, and while paused,
    /// when Orca still counts the paused ones as working.
    static func subagentLine(snapshot: OrcaAgentsSnapshot, peak: OrcaAgentsPeak, isPaused: Bool = false) -> String? {
        guard !isPaused, snapshot.status == .ready || (snapshot.status == .unreachable && !snapshot.agents.isEmpty),
              snapshot.subagentCount > 0 || peak.hasAgents
        else { return nil }
        let count = DockAgentsText.plural("dock_agents_subagents_count", count: snapshot.subagentCount)
        return "\(count) · \(self.peakText(peak))"
    }

    /// "Updated 2 min ago" for a list held over from an earlier answer, and "Partial list…" when Orca left some out.
    static func freshnessLines(
        _ freshness: OrcaAgentsMenuFreshness,
        status: OrcaFeedStatus,
        takenAt: Date,
        now: Date) -> [String]
    {
        var lines: [String] = []
        if freshness.isHeldOver, status == .ready {
            let age = AgentMenuFormatting.ago(since: takenAt, now: now)
            lines.append(DockAgentsText.format("dock_agents_menu_updated", age))
        }
        if let gap = freshness.gap, status == .ready || status == .unreachable {
            lines.append(DockAgentsText.string(gap == .agents ? "dock_agents_menu_partial_agents"
                    : "dock_agents_menu_partial"))
        }
        return lines
    }

    static func peakText(_ peak: OrcaAgentsPeak) -> String {
        guard let at = peak.at, peak.hasAgents else {
            return DockAgentsText.format("dock_agents_menu_peak", peak.count)
        }
        return DockAgentsText.format("dock_agents_menu_peak_at", peak.count, AgentMenuFormatting.time(at))
    }

    private static func addRows(
        for agents: [OrcaAgent],
        to menu: NSMenu,
        limit: Int = OrcaAgentsMenu.rowsPerSection,
        now: Date,
        actions: OrcaAgentsMenuActions)
    {
        let shown = agents.count > limit ? Array(agents.prefix(limit - 1)) : agents
        for agent in shown {
            menu.addItem(self.row(for: agent, now: now, actions: actions))
        }
        let rest = agents.dropFirst(shown.count)
        guard !rest.isEmpty else { return }
        let more = NSMenuItem(
            title: DockAgentsText.format("dock_agents_menu_more", rest.count),
            action: nil,
            keyEquivalent: "")
        let submenu = NSMenu(title: more.title)
        submenu.autoenablesItems = false
        for agent in rest {
            submenu.addItem(self.row(for: agent, now: now, actions: actions))
        }
        more.submenu = submenu
        menu.addItem(more)
    }

    /// The Working submenu, its agents grouped under their workspace.
    private static func workingItem(_ agents: [OrcaAgent], now: Date, actions: OrcaAgentsMenuActions) -> NSMenuItem {
        let item = NSMenuItem(
            title: DockAgentsText.format("dock_agents_menu_working", agents.count),
            action: nil,
            keyEquivalent: "")
        guard !agents.isEmpty else {
            item.isEnabled = false
            return item
        }
        let submenu = NSMenu(title: DockAgentsText.string("dock_agents_menu_working_title"))
        submenu.autoenablesItems = false
        for group in self.groupedByWorkspace(agents) {
            if submenu.numberOfItems > 0 {
                submenu.addItem(.separator())
            }
            submenu.addItem(.sectionHeader(title: Self.location(group.workspace)))
            for agent in group.agents {
                submenu.addItem(self.row(for: agent, now: now, includesLocation: false, actions: actions))
            }
        }
        item.submenu = submenu
        return item
    }

    /// The submenu of finished agents, newest first.
    private static func finishedItem(_ agents: [OrcaAgent], now: Date, actions: OrcaAgentsMenuActions) -> NSMenuItem {
        let item = NSMenuItem(
            title: DockAgentsText.format("dock_agents_menu_finished", agents.count),
            action: nil,
            keyEquivalent: "")
        let submenu = NSMenu(title: item.title)
        submenu.autoenablesItems = false
        self.addRows(for: agents, to: submenu, limit: self.rowsPerSubmenu, now: now, actions: actions)
        item.submenu = submenu
        return item
    }

    private static let usageItemIdentifier = NSUserInterfaceItemIdentifier("orca-agents-usage")

    /// The submenu of the agents using the most CPU and memory, with the pause menu's figures.
    private static func usageItem(_ usage: OrcaAgentsMenuUsage) -> NSMenuItem {
        let item = NSMenuItem(
            title: DockAgentsText.string("dock_agents_menu_usage"),
            action: nil,
            keyEquivalent: "")
        item.identifier = self.usageItemIdentifier
        let submenu = NSMenu(title: item.title)
        submenu.autoenablesItems = false
        item.submenu = submenu
        self.fill(item, with: usage)
        return item
    }

    /// Fills the open menu's usage submenu in, leaving every other item alone, so nothing closes under the pointer.
    public static func updateUsage(_ usage: OrcaAgentsMenuUsage, in menu: NSMenu) {
        guard let item = menu.items.first(where: { $0.identifier == self.usageItemIdentifier }) else { return }
        self.fill(item, with: usage)
    }

    private static func fill(_ item: NSMenuItem, with usage: OrcaAgentsMenuUsage) {
        guard let submenu = item.submenu else { return }
        submenu.removeAllItems()
        switch usage {
        case .measuring:
            submenu.addItem(AgentMenuParts.note(DockAgentsText.string("dock_agents_pause_checking")))
            item.isHidden = false
        case let .measured(plan):
            for (label, value) in AgentPauseMenu.targetRows(plan) {
                submenu.addItem(AgentMenuParts.row(label, value))
            }
            item.isHidden = plan.targets.isEmpty
        }
        AgentMenuParts.layOutReadOnlyItems(in: submenu)
    }

    /// The submenu of recent days: "Today" with "12 agents at 2:05 PM".
    private static func busiestItem(_ days: [OrcaAgentsBusyDay], now: Date) -> NSMenuItem {
        let formatting = TemperatureFormatting(unit: .celsius, calendar: .autoupdatingCurrent)
        let item = NSMenuItem(
            title: DockAgentsText.string("dock_agents_menu_busiest"),
            action: nil,
            keyEquivalent: "")
        let submenu = NSMenu(title: item.title)
        submenu.autoenablesItems = false
        for day in days {
            submenu.addItem(AgentMenuParts.row(formatting.dayName(day.date, now: now), self.busiestText(day.peak)))
        }
        submenu.addItem(.separator())
        submenu.addItem(AgentMenuParts.note(DockAgentsText.string("dock_agents_menu_busiest_note"), isDetail: true))
        AgentMenuParts.layOutReadOnlyItems(in: submenu)
        item.submenu = submenu
        return item
    }

    static func busiestText(_ peak: OrcaAgentsPeak?) -> String {
        guard let peak else { return DockAgentsText.string("dock_agents_menu_busiest_none") }
        let count = DockAgentsText.plural("dock_agents_frozen_count", count: peak.count)
        guard let at = peak.at else { return count }
        return DockAgentsText.format("dock_agents_menu_busiest_at", count, AgentMenuFormatting.time(at))
    }

    /// Workspaces in name order; agents within one keep the order they started in their current state.
    static func groupedByWorkspace(_ agents: [OrcaAgent]) -> [(workspace: OrcaWorkspaceRef, agents: [OrcaAgent])] {
        var order: [OrcaWorkspaceRef] = []
        var groups: [OrcaWorkspaceRef: [OrcaAgent]] = [:]
        for agent in agents {
            if groups[agent.workspace] == nil {
                order.append(agent.workspace)
            }
            groups[agent.workspace, default: []].append(agent)
        }
        return order
            .sorted { self.location($0).localizedStandardCompare(self.location($1)) == .orderedAscending }
            .map { workspace in
                let agents = (groups[workspace] ?? []).sorted {
                    ($0.since ?? .distantFuture) < ($1.since ?? .distantFuture)
                }
                return (workspace, agents)
            }
    }

    private static func pauseItems(
        _ pause: AgentPauseState,
        canPause: Bool,
        actions: OrcaAgentsMenuActions) -> [NSMenuItem]
    {
        switch pause {
        case .running:
            let item = DockMenuItem(title: DockAgentsText.string("dock_agents_menu_pause_all")) { actions.pauseAll() }
            item.isEnabled = canPause
            return [item]
        case .paused, .failed:
            // A failed pause or resume may have left some agents frozen; resuming is always safe.
            return [DockMenuItem(title: DockAgentsText.string("dock_agents_menu_resume_all")) { actions.resumeAll() }]
        case .pausing, .resuming:
            let item = NSMenuItem(
                title: DockAgentsText.string(
                    pause == .pausing ? "dock_agents_menu_pausing" : "dock_agents_menu_resuming"),
                action: nil,
                keyEquivalent: "")
            item.isEnabled = false
            return [item]
        }
    }

    // MARK: - Rows

    /// One agent: where it runs as the title, then its kind, state and how long ago that began. A chat's tooltip also
    /// says that the click opens its workspace, since Orca has no external route to the chat tab itself yet.
    static func row(
        for agent: OrcaAgent,
        now: Date,
        includesLocation: Bool = true,
        actions: OrcaAgentsMenuActions)
        -> NSMenuItem
    {
        let detail = self.detail(for: agent, now: now)
        let title = includesLocation ? self.location(agent.workspace) : detail
        let item = DockMenuItem(title: title) {
            actions.open(agent)
        }
        let opensWorkspace = agent.surface == .chat ? [Self.opensWorkspace] : []
        if includesLocation {
            AgentMenuParts.setSubtitle(detail, of: item)
        }
        item.image = self.marker(for: agent.state)
        item.toolTip = ([self.location(agent.workspace), detail] + opensWorkspace).joined(separator: " — ")
        item.representedObject = agent.id
        return item
    }

    /// "Claude asks a question · 3 min ago", and " · 11 subagents" while it runs any.
    static func detail(for agent: OrcaAgent, now: Date) -> String {
        var text = DockAgentsText.format("dock_agents_kind_state", self.kindName(agent), self.stateWords(agent.state))
        if let since = agent.since {
            text += " · \(AgentMenuFormatting.ago(since: since, now: now))"
        }
        if agent.subagents > 0 {
            text += " · " + DockAgentsText.plural("dock_agents_subagents_count", count: agent.subagents)
        }
        return text
    }

    /// "Project / workspace", or just one of them when they are the same (a project's main checkout).
    static func location(_ workspace: OrcaWorkspaceRef) -> String {
        let project = workspace.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = workspace.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if project.isEmpty || project == name {
            return name.isEmpty ? DockAgentsText.string("dock_agents_workspace") : name
        }
        if name.isEmpty { return project }
        return "\(project) / \(name)"
    }

    static func kindName(_ agent: OrcaAgent) -> String {
        let kind = DockAgentsFormatting.kindName(agent.kind)
        return agent.isOrchestrationWorker ? DockAgentsText.format("dock_agents_kind_worker", kind) : kind
    }

    static func stateWords(_ state: OrcaAgentState) -> String {
        let key = switch state {
        case .working: "dock_agents_menu_state_working"
        case .monitoring: "dock_agents_menu_state_monitoring"
        case .needsApproval: "dock_agents_state_approval"
        case .needsAnswer: "dock_agents_state_asks"
        case .failed: "dock_agents_state_failed"
        case .stopped: "dock_agents_state_stopped"
        case .finished: "dock_agents_state_finished"
        case .unknown: "dock_agents_menu_state_unknown"
        }
        return DockAgentsText.string(key)
    }

    /// A small dot in the panel's colours. The row's words carry the meaning, so the dot is decoration only.
    private static func marker(for state: OrcaAgentState) -> NSImage? {
        let color: NSColor = switch state {
        case .needsApproval, .needsAnswer: .systemOrange
        case .failed: .systemRed
        case .stopped, .finished, .unknown: .tertiaryLabelColor
        case .working, .monitoring: .systemGreen
        }
        let configuration = NSImage.SymbolConfiguration(pointSize: 8, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
    }
}

// MARK: - Shared menu parts

/// Read-only lines drawn at full contrast, shared by the Agents and pause menus. They reuse the widget menu's
/// read-only items, so both menus look the same as the one beside the widgets.
@MainActor
enum AgentMenuParts {
    /// A full-width line of text, wrapped so a sentence does not stretch the menu.
    static func note(_ text: String, isDetail: Bool = false) -> NSMenuItem {
        SystemStatsReadOnlyItem(.note(SystemStatsMenu.wrapped(text), isDetail: isDetail))
    }

    /// A label with its value right-aligned in the menu's value column.
    static func row(_ label: String, _ value: String, isDetail: Bool = false) -> NSMenuItem {
        SystemStatsReadOnlyItem(.row(SystemStatsMenuRow(label: label, value: value, isDetail: isDetail)))
    }

    /// The second line of a command row. Before macOS 14.4, which has no menu subtitles, it joins the title.
    static func setSubtitle(_ subtitle: String, of item: NSMenuItem) {
        guard !subtitle.isEmpty else { return }
        if #available(macOS 14.4, *) {
            item.subtitle = subtitle
        } else {
            item.title += " — " + subtitle.replacingOccurrences(of: "\n", with: " · ")
        }
    }

    static func layOutReadOnlyItems(in menu: NSMenu) {
        let items = menu.items.compactMap { $0 as? SystemStatsReadOnlyItem }
        let layout = SystemStatsRowLayout(rows: items.compactMap(\.row))
        for item in items {
            item.view = switch item.content {
            case let .row(row): SystemStatsReadOnlyView(row: row, layout: layout)
            case let .note(text, isDetail): SystemStatsReadOnlyView(note: text, isDetail: isDetail)
            }
        }
    }
}

// MARK: - Formatting

enum AgentMenuFormatting {
    /// "just now", "3 min ago", "2 hr ago", "3 days ago". Spelled out, so VoiceOver does not read "3m" as metres.
    static func ago(since: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(since))
        if seconds < 60 { return DockAgentsText.string("dock_agents_just_now") }
        return DockAgentsText.format("dock_agents_ago", self.duration(seconds))
    }

    /// "less than a minute", "12 min", "1 hr 5 min", "2 hr", "3 days".
    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds >= 60 else { return DockAgentsText.string("dock_agents_less_than_a_minute") }
        return DockAgentsFormatting.wordDuration(seconds)
    }

    /// The user's own short time format, such as "14:05" or "2:05 PM".
    static func time(_ date: Date, timeZone: TimeZone = .current) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = timeZone
        return date.formatted(style)
    }

    /// "720% CPU", "3.0 GB".
    static func cpu(_ percent: Double) -> String {
        DockAgentsText.format("dock_agents_pause_cpu", Int(max(0, percent).rounded()))
    }

    static func memory(_ bytes: UInt64) -> String {
        let megabytes = Double(bytes) / 1_048_576
        if megabytes >= 1024 { return DockAgentsText.format("dock_agents_gb", megabytes / 1024) }
        return DockAgentsText.format("dock_agents_mb", megabytes)
    }
}

extension String {
    fileprivate var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + self.dropFirst()
    }
}
