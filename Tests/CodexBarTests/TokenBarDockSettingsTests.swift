import Foundation
import Testing
import TokenBarDock
@testable import CodexBar

/// What Settings → Dock says about this Mac and its Dock.
@MainActor
struct TokenBarDockSettingsTests {
    private static func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "TokenBarDockSettingsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test
    func `the Battery widget waits for room only on a Mac with a battery`() throws {
        try Self.withDefaults { defaults in
            let settings = TokenBarDockSettings(defaults: defaults, isOrcaInstalled: { false })
            settings.preferences.hiddenWidgets = [.worldClock]
            settings.visibleWidgets = [.cpu, .memory]
            // Not on screen: no room, or not read yet.
            #expect(settings.isWaitingForRoom(.battery))
            #expect(settings.isWaitingForRoom(.calendar))
            #expect(!settings.isWaitingForRoom(.cpu))
            #expect(!settings.isWaitingForRoom(.worldClock))

            settings.hasBattery = false
            #expect(!settings.isWaitingForRoom(.battery))
            #expect(settings.isWaitingForRoom(.calendar))

            settings.hasBattery = true
            settings.preferences.showsSystemStatsPanel = false
            #expect(DockWidgetKind.allCases.allSatisfy { !settings.isWaitingForRoom($0) })
        }
    }

    @Test
    func `the sides follow a Dock that moves to another edge`() throws {
        try Self.withDefaults { defaults in
            var edge = DockEdge.bottom
            let settings = TokenBarDockSettings(defaults: defaults, isOrcaInstalled: { false }, dockEdge: { edge })
            #expect(settings.dockEdge == .bottom)
            edge = .left
            settings.refreshDockEdge()
            #expect(settings.dockEdge == .left)
            #expect(TokenBarUsageSide.trailing.title(dockEdge: settings.dockEdge) == "Below the Dock")
        }
    }
}
