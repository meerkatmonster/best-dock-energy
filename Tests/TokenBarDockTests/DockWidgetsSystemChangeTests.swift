import AppKit
import Foundation
import Testing
@testable import TokenBarDock

/// The widget strip follows a wake and changed system settings at once.
@MainActor
struct DockWidgetsSystemChangeTests {
    private static func window(_ view: NSView) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 300, height: 72),
            styleMask: .borderless,
            backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        return window
    }

    /// Seconds past the start of a minute.
    private static func offset(_ timer: Timer?) throws -> Double {
        try #require(timer).fireDate.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
    }

    @Test(arguments: [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification])
    func `a wake realigns the clock to the minute`(wake: Notification.Name) throws {
        let workspace = NotificationCenter()
        let view = DockWidgetsContentView(
            frame: .zero,
            notifications: NotificationCenter(),
            workspaceNotifications: workspace)
        let window = Self.window(view)
        defer { window.contentView = nil }
        view.kinds = [.clock]
        #expect(try Self.offset(view.minuteTimer) < 1)

        // What a sleep leaves: a timer that fires in the middle of a minute.
        let drifted = try #require(view.minuteTimer)
        drifted.fireDate = Date(timeIntervalSinceReferenceDate: 60 * 100_000_000 + 37)
        workspace.post(name: wake, object: nil)
        #expect(!drifted.isValid)
        #expect(try Self.offset(view.minuteTimer) < 1)
        #expect(try #require(view.minuteTimer).fireDate.timeIntervalSinceNow <= 61)
    }

    @Test
    func `a wake starts no timer on a strip without a clock`() {
        let workspace = NotificationCenter()
        let view = DockWidgetsContentView(
            frame: .zero,
            notifications: NotificationCenter(),
            workspaceNotifications: workspace)
        let window = Self.window(view)
        defer { window.contentView = nil }
        view.kinds = [.cpu]
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(view.minuteTimer == nil)
    }

    @Test(arguments: [[DockWidgetKind.temperature], [.temperature, .clock]])
    func `a changed locale changes the temperature unit, with or without a clock`(kinds: [DockWidgetKind]) {
        let notifications = NotificationCenter()
        var unit = SystemTemperatureUnit.celsius
        let view = DockWidgetsContentView(
            frame: .zero,
            notifications: notifications,
            workspaceNotifications: NotificationCenter(),
            temperatureUnit: { unit })
        view.kinds = kinds
        view.snapshot = SystemStatsSnapshot(temperature: 50)
        #expect(view.gaugeReading(.temperature)?.value == "50")
        unit = .fahrenheit
        notifications.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
        #expect(view.gaugeReading(.temperature)?.value == "122")
        #expect(view.shortDescription.contains("122°F"))
    }

    @Test
    func `the unit chosen in System Settings applies without a locale change`() async throws {
        let suite = "DockWidgetsSystemChangeTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("Celsius", forKey: SystemTemperatureUnit.defaultsKey)
        let view = DockWidgetsContentView(
            frame: .zero,
            notifications: NotificationCenter(),
            workspaceNotifications: NotificationCenter(),
            temperatureUnit: { .current(defaults: defaults) },
            defaults: defaults)
        #expect(view.temperatureUnit == .celsius)
        defaults.set("Fahrenheit", forKey: SystemTemperatureUnit.defaultsKey)
        // The change is reported from the defaults system and applied on the next turn of the main queue.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(view.temperatureUnit == .fahrenheit)
    }
}
