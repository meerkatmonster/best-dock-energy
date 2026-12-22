import EventKit
import Foundation
import Testing
@testable import TokenBarDock

@MainActor
struct DockCalendarMonitorTests {
    /// A calendar with fictitious events and a permission prompt the test answers by hand.
    @MainActor
    private final class FakeCalendar {
        var access = DockCalendarAccess.granted
        var events = [
            DockCalendarEvent(
                title: "Sample event",
                start: Date().addingTimeInterval(600),
                end: Date().addingTimeInterval(1200)),
        ]
        var pendingReply: (@Sendable () -> Void)?

        var source: DockCalendarSource {
            DockCalendarSource(
                access: { [unowned self] in self.access },
                events: { [unowned self] _ in self.events },
                requestAccess: { [unowned self] completion in self.pendingReply = completion },
                changeNotificationObject: nil)
        }
    }

    private static func settle() async {
        // The permission reply hops to the main actor through a Task.
        for _ in 0..<20 {
            await Task.yield()
        }
        try? await Task.sleep(for: .milliseconds(20))
    }

    @Test
    func `stopping clears the events and publishes the cleared snapshot`() {
        let calendar = FakeCalendar()
        let monitor = DockCalendarMonitor(source: calendar.source)
        var published: [DockCalendarSnapshot] = []
        monitor.onUpdate = { published.append($0) }

        monitor.start()
        #expect(monitor.snapshot.events.count == 1)

        monitor.stop()
        #expect(monitor.snapshot.events.isEmpty)
        #expect(published.last == DockCalendarSnapshot(access: .granted, events: []))
        #expect(!monitor.isRunning)
    }

    @Test
    func `a stopped monitor ignores refreshes`() {
        let calendar = FakeCalendar()
        let monitor = DockCalendarMonitor(source: calendar.source)
        monitor.refresh()
        #expect(monitor.snapshot.events.isEmpty)
    }

    @Test
    func `a permission reply after stop does not bring the events back`() async {
        let calendar = FakeCalendar()
        calendar.access = .notDetermined
        let monitor = DockCalendarMonitor(source: calendar.source)
        var published: [DockCalendarSnapshot] = []
        monitor.onUpdate = { published.append($0) }

        monitor.start()
        monitor.requestAccess()
        let reply = calendar.pendingReply
        #expect(reply != nil)
        monitor.stop()
        let countAfterStop = published.count

        calendar.access = .granted
        reply?()
        await Self.settle()
        #expect(monitor.snapshot.events.isEmpty)
        #expect(published.count == countAfterStop)
    }

    /// Turning the strip on asks before its window counts as visible; the calendar starts, or starts again, while the
    /// prompt is up.
    @Test
    func `a permission reply after a restart loads the events`() async {
        let calendar = FakeCalendar()
        calendar.access = .notDetermined
        let monitor = DockCalendarMonitor(source: calendar.source)

        monitor.requestAccess()
        let reply = calendar.pendingReply
        #expect(reply != nil)
        monitor.start()
        monitor.stop()
        monitor.start()
        #expect(monitor.snapshot.access == .notDetermined)

        await withCheckedContinuation { continuation in
            monitor.onUpdate = { _ in continuation.resume() }
            calendar.access = .granted
            reply?()
        }
        #expect(monitor.snapshot.access == .granted)
        #expect(monitor.snapshot.events.count == 1)
        monitor.onUpdate = nil
        monitor.stop()
    }

    @Test
    func `a permission reply while running loads the events`() async {
        let calendar = FakeCalendar()
        calendar.access = .notDetermined
        let monitor = DockCalendarMonitor(source: calendar.source)

        monitor.start()
        monitor.requestAccess()
        calendar.access = .granted
        calendar.pendingReply?()
        await Self.settle()
        #expect(monitor.snapshot.access == .granted)
        #expect(monitor.snapshot.events.count == 1)
        monitor.stop()
    }

    // MARK: - The minute

    /// Calendars that count how often they are read, a clock the test sets, and the notifications of both.
    @MainActor
    private final class CountedCalendar {
        /// Noon, so a quarter of an hour never reaches midnight.
        var now = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_780_000_000)).addingTimeInterval(43200)
        var access = DockCalendarAccess.granted
        var events: [DockCalendarEvent] = []
        var reads = 0
        let notifications = NotificationCenter()
        private(set) lazy var monitor = DockCalendarMonitor(
            source: DockCalendarSource(
                access: { [unowned self] in self.access },
                // As EventKit's source does: only what has not ended.
                events: { [unowned self] now in
                    self.reads += 1
                    return self.events.filter { $0.end > now }
                },
                requestAccess: { _ in },
                changeNotificationObject: nil),
            notificationCenter: self.notifications,
            now: { [unowned self] in self.now })

        func event(_ title: String, from start: TimeInterval, to end: TimeInterval, isAllDay: Bool = false)
            -> DockCalendarEvent
        {
            let start = self.now.addingTimeInterval(start)
            return DockCalendarEvent(
                title: title, start: start, end: self.now.addingTimeInterval(end), isAllDay: isAllDay)
        }

        func passMinutes(_ count: Int) {
            for _ in 0..<count {
                self.now += 60
                self.monitor.minutePassed()
            }
        }

        var titles: [String] {
            self.monitor.snapshot.events.map(\.title)
        }
    }

    @Test
    func `an ended event leaves on the minute without reading the calendars`() {
        let calendar = CountedCalendar()
        calendar.events = [
            calendar.event("Whole day", from: -43200, to: 43200, isAllDay: true),
            calendar.event("Ending", from: -600, to: 120),
            calendar.event("Later", from: 3600, to: 7200),
        ]
        calendar.monitor.start()
        defer { calendar.monitor.stop() }
        var published = 0
        calendar.monitor.onUpdate = { _ in published += 1 }
        calendar.passMinutes(1)
        #expect(calendar.titles == ["Whole day", "Ending", "Later"])
        #expect(published == 0)
        calendar.passMinutes(1)
        #expect(calendar.titles == ["Whole day", "Later"])
        calendar.passMinutes(12)
        #expect(published == 1)
        #expect(calendar.reads == 1)
        // A notification that never came is made up for.
        calendar.events.append(calendar.event("Missed", from: 600, to: 1200))
        calendar.passMinutes(1)
        #expect(calendar.reads == 2)
        #expect(calendar.titles == ["Whole day", "Later", "Missed"])
    }

    @Test(arguments: [
        Notification.Name.EKEventStoreChanged, .NSSystemTimeZoneDidChange, .NSSystemClockDidChange,
        .NSCalendarDayChanged,
    ])
    func `changed calendars and a changed clock are read at once`(name: Notification.Name) {
        let calendar = CountedCalendar()
        calendar.events = [calendar.event("Work", from: 600, to: 1200)]
        calendar.monitor.start()
        defer { calendar.monitor.stop() }
        // Another set of calendars: one gone, one new.
        calendar.events = [calendar.event("Home", from: 900, to: 1200)]
        calendar.notifications.post(name: name, object: nil)
        #expect(calendar.reads == 2)
        #expect(calendar.titles == ["Home"])
    }

    @Test
    func `revoked access clears the events within the minute and granted access reads them`() {
        let calendar = CountedCalendar()
        calendar.events = [calendar.event("Private", from: 600, to: 1200)]
        calendar.monitor.start()
        defer { calendar.monitor.stop() }
        calendar.access = .denied
        calendar.passMinutes(1)
        #expect(calendar.monitor.snapshot == DockCalendarSnapshot(access: .denied))
        #expect(calendar.reads == 1)
        calendar.access = .granted
        calendar.passMinutes(1)
        #expect(calendar.titles == ["Private"])
        #expect(calendar.reads == 2)
    }

    @Test
    func `a new day, a long sleep and a clock set back read the calendars again`() {
        for change: TimeInterval in [
            // Ten minutes across midnight, with no notification of it; eight hours asleep; an hour back.
            600, 8 * 3600, -3600,
        ] {
            let calendar = CountedCalendar()
            if change == 600 { calendar.now += 43200 - 300 }
            calendar.monitor.start()
            calendar.events = [calendar.event("New", from: change + 600, to: change + 1200)]
            calendar.now += change
            calendar.monitor.minutePassed()
            #expect(calendar.reads == 2, "\(change)")
            #expect(calendar.titles == ["New"], "\(change)")
            calendar.monitor.stop()
            calendar.monitor.minutePassed()
            #expect(calendar.reads == 2)
        }
    }
}
