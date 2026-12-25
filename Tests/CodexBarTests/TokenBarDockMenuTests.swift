import AppKit
import Foundation
import Testing
import TokenBarDock
@testable import CodexBar

/// What the panels' right-click menus offer, and the words they share with Settings → Dock.
@MainActor
struct TokenBarDockMenuTests {
    // MARK: - Right-click menus

    private final class Recorder {
        var preferences = DockPanelPreferences()
        var calls: [String] = []
    }

    private static func menu(
        _ content: DockPanelContent,
        recorder: Recorder,
        edge: DockEdge = .bottom,
        leading: [NSMenuItem] = [],
        agents: [NSMenuItem] = [],
        showsExtra: Bool = false) -> NSMenu
    {
        TokenBarDockContextMenu.make(
            for: content,
            preferences: recorder.preferences,
            dockEdge: edge,
            items: (leading: leading, agents: agents, showsExtra: showsExtra),
            actions: TokenBarDockContextMenu.Actions(
                refreshNow: { recorder.calls.append("refresh") },
                change: { change in change(&recorder.preferences) },
                openSettings: { recorder.calls.append("settings") },
                quit: { recorder.calls.append("quit") }))
    }

    private static func titles(_ menu: NSMenu?) -> [String] {
        (menu?.items ?? []).map { $0.isSeparatorItem ? "—" : $0.title }
    }

    private static func choose(_ item: NSMenuItem?) {
        guard let item, let action = item.action, let target = item.target as? NSObject else {
            Issue.record("no such item")
            return
        }
        target.perform(action, with: item)
    }

    private static func submenu(_ menu: NSMenu, _ title: String) -> NSMenu? {
        menu.items.first { $0.title == title }?.submenu
    }

    @Test
    func `the usage panel's menu offers refresh, width, side, agents, settings and quit`() {
        let recorder = Recorder()
        let agents = [NSMenuItem(title: "Show Orca Agents", action: nil, keyEquivalent: "")]
        let menu = Self.menu(.usage, recorder: recorder, agents: agents)

        #expect(Self.titles(menu)
            == [
                "Refresh Now", "Width", "Side", "—", "Show Orca Agents", "—", "Dock Settings…",
                "Quit Best Dock Energy",
            ])
        // Without agents items there is one separator, not two.
        #expect(Self.titles(Self.menu(.usage, recorder: recorder))
            == ["Refresh Now", "Width", "Side", "—", "Dock Settings…", "Quit Best Dock Energy"])
        Self.choose(menu.items.first)
        Self.choose(menu.items.first { $0.title == "Dock Settings…" })
        Self.choose(menu.items.last)
        #expect(recorder.calls == ["refresh", "settings", "quit"])
    }

    @Test
    func `width and side choose what Settings chooses`() {
        let recorder = Recorder()
        recorder.preferences.usageWidthInTiles = 3
        let menu = Self.menu(.usage, recorder: recorder)
        let width = Self.submenu(menu, "Width")
        #expect(width?.items.map(\.title) == DockPanelConfiguration.widthRange.map { L("dock_usage_width_tiles", $0) })
        #expect(width?.items.filter { $0.state == .on }.map(\.title) == [L("dock_usage_width_tiles", 3)])
        Self.choose(width?.items.last)
        #expect(recorder.preferences.usageWidthInTiles == DockPanelConfiguration.widthRange.upperBound)

        let side = Self.submenu(menu, "Side")
        #expect(side?.items.map(\.title) == ["Right of the Dock", "Left of the Dock"])
        #expect(side?.items.first?.state == .on)
        Self.choose(side?.items.last)
        #expect(recorder.preferences.usagePlacement == .dockLeading)

        // At the strip's end the strip moves for good, so it stays when the usage panel is dragged away again.
        recorder.preferences.placeWidgets(at: .dockTrailing)
        Self.choose(Self.submenu(Self.menu(.usage, recorder: recorder), "Side")?.items.first)
        #expect(recorder.preferences.usagePlacement == .dockTrailing)
        recorder.preferences.placeUsage(at: .free(fraction: 0.9))
        #expect(recorder.preferences.systemStatsPlacement == .dockLeading)
    }

    @Test
    func `what shows beside the counts is offered only where the panel shows it`() {
        let recorder = Recorder()
        recorder.preferences.usageWidthInTiles = 7
        let title = L("dock_agents_extra_title")
        #expect(Self.submenu(Self.menu(.usage, recorder: recorder), title) == nil)
        let choices = Self.submenu(Self.menu(.usage, recorder: recorder, showsExtra: true), title)
        #expect(choices?.items.map(\.title) == DockAgentsExtra.allCases.map(\.localizedTitle))
        #expect(Set(choices?.items.map(\.title) ?? []).count == 7)
        #expect(choices?.items.map { $0.state == .on } == [true] + Array(repeating: false, count: 6))
        Self.choose(choices?.items.first { $0.title == L("dock_agents_extra_choice_spent") })
        #expect(recorder.preferences.agentsExtra == .spentToday)
        recorder.preferences.usageWidthInTiles = 6
        #expect(Self.submenu(Self.menu(.usage, recorder: recorder, showsExtra: true), title) == nil)
    }

    @Test(arguments: [DockEdge.left, .right])
    func `on a side Dock the sides are below and above`(edge: DockEdge) {
        let recorder = Recorder()
        recorder.preferences.placeUsage(at: .free(fraction: 0.5))
        let side = Self.submenu(Self.menu(.usage, recorder: recorder, edge: edge), "Side")
        #expect(side?.items.map(\.title) == ["Below the Dock", "Above the Dock"])
        // Dragged somewhere else, the panel is on neither.
        #expect(side?.items.allSatisfy { $0.state == .off } == true)
    }

    @Test
    func `the widget strip's menu offers its widgets, hiding, settings and quit`() {
        let recorder = Recorder()
        recorder.preferences.showsSystemStatsPanel = true
        recorder.preferences.hiddenWidgets = [.worldClock]
        let menu = Self.menu(.widgets, recorder: recorder)

        #expect(Self.titles(menu)
            == ["Widgets", "Side", "Hide Widgets", "—", "Dock Settings…", "Quit Best Dock Energy"])
        let widgets = Self.submenu(menu, "Widgets")
        #expect(Self.titles(widgets).suffix(2) == ["—", "Reorder in Settings…"])
        #expect(widgets?.items.count == recorder.preferences.widgetOrder.count + 2)
        #expect(widgets?.items.first { $0.title == "World Clock" }?.state == .off)
        Self.choose(widgets?.items.first { $0.title == "World Clock" })
        #expect(!recorder.preferences.hiddenWidgets.contains(.worldClock))
        let cpu = widgets?.items.first { $0.title == "CPU" }
        #expect(cpu?.state == .on)
        Self.choose(cpu)
        #expect(recorder.preferences.hiddenWidgets.contains(.cpu))
        Self.choose(widgets?.items.last)
        Self.choose(menu.items.first { $0.title == "Hide Widgets" })
        #expect(!recorder.preferences.showsSystemStatsPanel)
        #expect(recorder.calls == ["settings"])
    }

    @Test
    func `the widget strip's side puts it back after a drag, or swaps the panels`() {
        let recorder = Recorder()
        func side() -> NSMenu? { Self.submenu(Self.menu(.widgets, recorder: recorder), "Side") }
        #expect(side()?.items.map(\.title) == ["Right of the Dock", "Left of the Dock"])
        #expect(side()?.items.map { $0.state == .on } == [false, true])

        recorder.preferences.placeWidgets(at: .free(fraction: 0.1))
        #expect(side()?.items.map { $0.state == .on } == [false, false])
        Self.choose(side()?.items.last)
        #expect(recorder.preferences.systemStatsPlacement == .dockLeading)
        #expect(recorder.preferences.usagePlacement == .dockTrailing)

        Self.choose(side()?.items.first)
        #expect(recorder.preferences.systemStatsPlacement == .dockTrailing)
        #expect(recorder.preferences.usagePlacement == .dockLeading)
        #expect(side()?.items.map { $0.state == .on } == [true, false])
    }

    @Test
    func `the Accessibility request stays first in both menus`() {
        for content in [DockPanelContent.usage, .widgets] {
            let allow = NSMenuItem(title: "Allow Accessibility…", action: nil, keyEquivalent: "")
            let menu = Self.menu(content, recorder: Recorder(), leading: [allow, .separator()])
            #expect(Self.titles(menu).prefix(2) == ["Allow Accessibility…", "—"])
        }
    }

    // MARK: - Side in Settings

    @Test
    func `Settings names the panel's real side, and says so while it is where it was dragged`() {
        #expect(TokenBarUsageSide(.dockTrailing) == .trailing)
        #expect(TokenBarUsageSide(.dockLeading) == .leading)
        #expect(TokenBarUsageSide(.free(fraction: 0.9)) == .dragged)
        for placement in [DockPanelPlacement.dockTrailing, .dockLeading] {
            #expect(TokenBarUsageSide.choices(for: placement) == [.trailing, .leading])
        }
        let dragged = TokenBarUsageSide.choices(for: .free(fraction: 0.5))
        #expect(dragged.map { $0.title(dockEdge: .bottom) }
            == ["Right of the Dock", "Left of the Dock", "Where you dragged it"])
        #expect(dragged.map { $0.title(dockEdge: .left) }
            == ["Below the Dock", "Above the Dock", "Where you dragged it"])
    }

    @Test
    func `choosing a side puts a dragged panel back, and choosing where it was dragged leaves it there`() {
        #expect(TokenBarUsageSide.trailing.placement == .dockTrailing)
        #expect(TokenBarUsageSide.leading.placement == .dockLeading)
        #expect(TokenBarUsageSide.dragged.placement == nil)
    }

    // MARK: - Words

    @Test
    func `every language has the menu and side words`() {
        let keys = [
            "dock_menu_refresh_now", "dock_menu_reorder_widgets", "dock_menu_hide_widgets", "dock_menu_settings",
            "dock_menu_quit", "dock_side_below", "dock_side_above", "dock_usage_side_after",
            "dock_usage_side_before", "dock_usage_side_dragged", "dock_size_large", "dock_size_large_footer",
        ]
        for language in TokenBarAgentsTextTests.locales {
            for key in keys {
                let text = L(key, language: language)
                #expect(!text.isEmpty && text != key && text != L(key, language: "en"), "\(language) \(key)")
            }
        }
    }

    @Test
    func `the Settings agents footer calls pausing what the pause menu calls it`() {
        let footer = L("dock_orca_agents_footer", language: "en")
        #expect(footer.contains("Pause All Agents frees CPU now and memory as macOS needs it."))
        #expect(!footer.contains("freez") && !footer.contains("frozen"))
    }

    @Test
    func `the Settings words say colored, Standard, and which side of the Dock`() {
        #expect(L("dock_widget_memory_summary", language: "en") == "Memory in use, colored by memory pressure")
        #expect(L("dock_size_readable", language: "en") == "Standard")
        #expect(L("dock_appearance_footer", language: "en").hasPrefix("Standard keeps"))
        #expect(L("dock_usage_side_after", language: "en") == "Right of the Dock")
        #expect(L("dock_usage_side_before", language: "en") == "Left of the Dock")
    }
}
