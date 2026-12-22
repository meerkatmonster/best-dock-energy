import AppKit
import Testing
@testable import TokenBarDock

/// Sampling and the calendar run only while the strip can be seen, and are back the moment it is.
@MainActor
struct DockWidgetSamplerTests {
    /// The strip, what it samples, and everything that decides whether it may.
    @MainActor
    private final class Harness {
        let pair: DockPanelPair
        let stats = SystemStatsMonitor(interval: 3600, reader: SystemStatsReader(sensors: Harness.sensors))
        let calendar: DockCalendarMonitor
        let activity: SystemActivityMonitor
        let sampler: DockWidgetSampler
        let app = NotificationCenter()
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        /// Whether macOS says the strip's window can be seen.
        var isInView = true {
            didSet { self.view.isInView = self.isInView }
        }

        private let view = View()

        private final class View {
            var isInView = true
        }

        static let event = DockCalendarEvent(
            title: "Sample event",
            start: Date(timeIntervalSinceNow: 600),
            end: Date(timeIntervalSinceNow: 1200))

        private static var sensors: SystemStatsReader.Sensors {
            SystemStatsReader.Sensors(
                cpuTicks: { nil },
                memory: { nil },
                memoryPressure: { .normal },
                swapUsed: { nil },
                thermal: { _ in ThermalSensors.Reading() },
                thermalState: { .nominal },
                gpu: { nil },
                network: { nil },
                battery: { nil },
                disk: { nil },
                volume: { nil },
                uptime: { 0 })
        }

        init() async {
            (_, self.pair) = await DockPanelPair.shown()
            self.pair.preferences.widgetOrder = [.calendar, .cpu]
            self.calendar = DockCalendarMonitor(
                source: DockCalendarSource(
                    access: { .granted },
                    events: { _ in [Self.event] },
                    requestAccess: { $0() },
                    changeNotificationObject: nil),
                notificationCenter: NotificationCenter())
            self.activity = SystemActivityMonitor(
                workspace: self.workspace, distributed: self.distributed, currentState: { .init() })
            let view = self.view
            self.sampler = DockWidgetSampler(
                panel: self.pair.widgets,
                stats: self.stats,
                calendar: self.calendar,
                activity: self.activity,
                notificationCenter: self.app,
                isInView: { view.isInView })
            let widgets = self.pair.widgets
            self.calendar.onUpdate = { widgets.calendar = $0 }
            self.sampler.isFollowing = true
            self.sampler.update()
        }

        func occlusionChanged() {
            self.app.post(name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        }

        var isSampling: Bool {
            self.stats.isRunning || self.calendar.isRunning
        }

        func end() {
            self.sampler.isFollowing = false
            self.stats.stop()
            self.calendar.stop()
            self.pair.hide()
        }
    }

    @Test
    func `the strip coming back into view shows its events at once`() async {
        let harness = await Harness()
        defer { harness.end() }
        #expect(harness.stats.isRunning)
        #expect(harness.pair.widgets.calendar.events == [Harness.event])

        // A full-screen app covers it.
        harness.isInView = false
        harness.occlusionChanged()
        #expect(!harness.isSampling)
        #expect(harness.pair.widgets.calendar.events.isEmpty)

        harness.isInView = true
        // Nothing ran since: only the notification can have brought it back.
        #expect(!harness.isSampling)
        harness.occlusionChanged()
        #expect(harness.stats.isRunning)
        #expect(harness.pair.widgets.calendar.events == [Harness.event])
    }

    @Test
    func `nothing samples while the strip is hidden, the screen locked or the display asleep`() async {
        let harness = await Harness()
        defer { harness.end() }
        let leave: [(String, @MainActor () -> Void, @MainActor () -> Void)] = [
            (
                "hidden",
                { harness.pair.preferences.showsSystemStatsPanel = false },
                { harness.pair.preferences.showsSystemStatsPanel = true }),
            (
                "locked",
                { harness.distributed.post(name: SystemActivityMonitor.screenLocked, object: nil) },
                { harness.distributed.post(name: SystemActivityMonitor.screenUnlocked, object: nil) }),
            (
                "display asleep",
                { harness.workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil) },
                { harness.workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil) }),
            (
                "asleep",
                { harness.workspace.post(name: NSWorkspace.willSleepNotification, object: nil) },
                { harness.workspace.post(name: NSWorkspace.didWakeNotification, object: nil) }),
        ]
        for (state, begin, end) in leave {
            begin()
            // A window coming into view, the timer and a setting changing all end up here.
            harness.occlusionChanged()
            harness.sampler.update()
            #expect(!harness.isSampling, "\(state)")
            #expect(harness.stats.sources.isEmpty, "\(state)")
            #expect(harness.calendar.snapshot.events.isEmpty, "\(state)")
            end()
            harness.occlusionChanged()
            #expect(harness.stats.isRunning && harness.calendar.isRunning, "\(state)")
        }
    }

    @Test
    func `a sampler that stopped following ignores windows`() async {
        let harness = await Harness()
        defer { harness.end() }
        harness.isInView = false
        harness.sampler.update()
        harness.sampler.isFollowing = false
        harness.isInView = true
        harness.occlusionChanged()
        #expect(!harness.isSampling)
    }
}
