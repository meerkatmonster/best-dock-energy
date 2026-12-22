import EventKit
import Foundation

/// One calendar event, reduced to what the calendar widget shows.
public struct DockCalendarEvent: Equatable, Sendable {
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool

    public init(title: String, start: Date, end: Date, isAllDay: Bool = false) {
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
    }
}

public enum DockCalendarAccess: Equatable, Sendable {
    /// The user has not been asked yet.
    case notDetermined
    case granted
    /// The user declined, or a policy forbids access.
    case denied
    /// This build cannot ask (it carries no calendar usage description).
    case unavailable
}

/// What the calendar widget draws: access state and the events still ahead.
public struct DockCalendarSnapshot: Equatable, Sendable {
    public var access: DockCalendarAccess
    /// Events that have not ended yet, soonest first, through the end of tomorrow.
    public var events: [DockCalendarEvent]

    public init(access: DockCalendarAccess = .notDetermined, events: [DockCalendarEvent] = []) {
        self.access = access
        self.events = events
    }

    /// The event to feature: one in progress, else the next to start. Timed events win over all-day
    /// ones, which describe the day rather than a moment in it.
    public func nextEvent(now: Date = Date()) -> DockCalendarEvent? {
        let upcoming = self.events.filter { $0.end > now }
        return upcoming.first { !$0.isAllDay } ?? upcoming.first
    }

    /// Timed events still to come today.
    public func remainingTodayCount(now: Date = Date(), calendar: Calendar = .current) -> Int {
        self.events.count { !$0.isAllDay && $0.end > now && calendar.isDate($0.start, inSameDayAs: now) }
    }

    /// Timed events other than `featured` that are not over and belong to the rest of today, for the widget's
    /// "+N more". An event that began yesterday and runs on counts; `featured` is left out once, so the count is
    /// right whether or not it started today.
    public func otherEventsTodayCount(
        besides featured: DockCalendarEvent,
        now: Date = Date(),
        calendar: Calendar = .current)
        -> Int
    {
        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now.addingTimeInterval(86400)
        var others = self.events.filter { !$0.isAllDay && $0.end > now && $0.start < endOfToday }
        if let index = others.firstIndex(of: featured) {
            others.remove(at: index)
        }
        return others.count
    }
}

public enum DockCalendarFormatting {
    /// Short caption above the event title: `NOW`, `UP NEXT`, `TOMORROW`.
    public static func caption(for event: DockCalendarEvent, now: Date = Date(), calendar: Calendar = .current)
        -> String
    {
        if event.isAllDay {
            return DockWidgetText.string(
                calendar.isDate(event.start, inSameDayAs: now) || event.start < now
                    ? "dock_widget_strip_today"
                    : "dock_widget_strip_tomorrow")
        }
        if event.start <= now {
            return DockWidgetText.string("dock_widget_strip_now")
        }
        return DockWidgetText.string(
            calendar.isDate(event.start, inSameDayAs: now) ? "dock_widget_strip_up_next" : "dock_widget_strip_tomorrow")
    }

    /// When the event happens, as short as is unambiguous.
    ///
    /// - An event in progress at `now` says only when it ends: `Until 8:00 PM`, or `Until Fri 8:00 PM` when that is
    ///   on a later day than `now`. Its start has passed, and a start time without its day read as a later one.
    /// - Otherwise the range: `11:00 – 11:45 AM`, with the day period written once when both times share it. One that
    ///   ends on a later day names that day (`11:30 PM – Wed 1:30 AM`), and names its start day too when that is not
    ///   today (`Wed 11:30 PM – Thu 1:30 AM`). A range within one day leaves the day to the caption ("TOMORROW").
    /// - A range either side of a clock change shows each time's zone (`1:30 AM EDT – 1:30 AM EST`), so it is never
    ///   mistaken for a shorter one.
    /// - `All day` for an all-day event.
    ///
    /// Without `now`, every event is read as not yet started and its start day as today.
    public static func timeRange(
        for event: DockCalendarEvent,
        now: Date? = nil,
        locale: Locale = .current,
        timeZone: TimeZone = .current)
        -> String
    {
        guard !event.isAllDay else { return DockWidgetText.string("dock_widget_strip_all_day") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        // An event that ends exactly at midnight ends with the day it started on.
        let lastMoment = event.end > event.start && event.end == calendar.startOfDay(for: event.end)
            ? event.end.addingTimeInterval(-1)
            : event.end
        func format(_ date: Date, template: String) -> String {
            FormatterCache.shared.string(from: date, template: template, locale: locale, timeZone: timeZone)
        }

        if let now, event.start <= now {
            let endsLaterDay = calendar.startOfDay(for: lastMoment) > calendar.startOfDay(for: now)
            let crossesClockChange = timeZone.secondsFromGMT(for: now) != timeZone.secondsFromGMT(for: event.end)
            let end = format(event.end, template: (endsLaterDay ? "EEE" : "") + "jmm" + (crossesClockChange ? "z" : ""))
            return DockWidgetText.format("dock_widget_strip_until", end)
        }

        let endsLaterDay = calendar.startOfDay(for: lastMoment) > calendar.startOfDay(for: event.start)
        let crossesClockChange = timeZone.secondsFromGMT(for: event.start) != timeZone.secondsFromGMT(for: event.end)
        guard endsLaterDay || crossesClockChange else {
            return FormatterCache.shared.timeRange(
                from: event.start,
                to: event.end,
                locale: locale,
                timeZone: timeZone)
        }
        let startsAnotherDay = now.map { !calendar.isDate(event.start, inSameDayAs: $0) } ?? false
        let zone = crossesClockChange ? "z" : ""
        let start = format(event.start, template: (endsLaterDay && startsAnotherDay ? "EEE" : "") + "jmm" + zone)
        let end = format(event.end, template: (endsLaterDay ? "EEE" : "") + "jmm" + zone)
        return "\(start) \u{2013} \(end)"
    }
}

/// Keeps the formatters behind ``DockCalendarFormatting/timeRange(for:now:locale:timeZone:)``: making one takes about
/// fifty times as long as using it.
private final class FormatterCache: @unchecked Sendable {
    static let shared = FormatterCache()

    private struct Key: Hashable {
        /// Nil for the formatter of a range of times.
        var template: String?
        var locale: Locale
        var timeZone: TimeZone
    }

    /// More than any strip and its menu use at once.
    private static let limit = 16

    private let lock = NSLock()
    private var dates: [Key: DateFormatter] = [:]
    private var ranges: [Key: DateIntervalFormatter] = [:]

    private init() {
        // The 12- or 24-hour choice changes what a formatter writes, but not the locale's identifier. Never removed:
        // the cache lives as long as the process.
        for name in [NSLocale.currentLocaleDidChangeNotification, .NSSystemTimeZoneDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.reset()
            }
        }
    }

    func string(from date: Date, template: String, locale: Locale, timeZone: TimeZone) -> String {
        let key = Key(template: template, locale: locale, timeZone: timeZone)
        return self.lock.withLock {
            if let formatter = self.dates[key] { return formatter.string(from: date) }
            let formatter = DateFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.setLocalizedDateFormatFromTemplate(template)
            if self.dates.count >= Self.limit { self.dates.removeAll() }
            self.dates[key] = formatter
            return formatter.string(from: date)
        }
    }

    func timeRange(from start: Date, to end: Date, locale: Locale, timeZone: TimeZone) -> String {
        let key = Key(locale: locale, timeZone: timeZone)
        return self.lock.withLock {
            if let formatter = self.ranges[key] { return formatter.string(from: start, to: end) }
            let formatter = DateIntervalFormatter()
            formatter.locale = locale
            formatter.timeZone = timeZone
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            if self.ranges.count >= Self.limit { self.ranges.removeAll() }
            self.ranges[key] = formatter
            return formatter.string(from: start, to: end)
        }
    }

    private func reset() {
        self.lock.withLock {
            self.dates.removeAll()
            self.ranges.removeAll()
        }
    }
}

/// Where the calendar monitor gets its data: EventKit in the app, a stand-in in tests.
@MainActor
struct DockCalendarSource {
    var access: () -> DockCalendarAccess
    /// Events that have not ended by `now`, through the end of tomorrow, soonest first.
    var events: (_ now: Date) -> [DockCalendarEvent]
    /// Shows the permission prompt; `completion` runs on an arbitrary queue once the user answers.
    var requestAccess: (_ completion: @escaping @Sendable () -> Void) -> Void
    /// Object whose `.EKEventStoreChanged` notifications mean the events changed.
    var changeNotificationObject: AnyObject?

    static func eventKit() -> DockCalendarSource {
        let store = EKEventStore()
        return DockCalendarSource(
            access: { DockCalendarMonitor.currentAccess() },
            events: { now in
                let calendar = Calendar.current
                let startOfToday = calendar.startOfDay(for: now)
                let endOfTomorrow = calendar.date(byAdding: .day, value: 2, to: startOfToday)
                    ?? now.addingTimeInterval(172_800)
                let predicate = store.predicateForEvents(withStart: startOfToday, end: endOfTomorrow, calendars: nil)
                return store.events(matching: predicate)
                    .filter { event in
                        let me = event.attendees?.first { $0.isCurrentUser }
                        return event.endDate > now
                            && DockCalendarSource.isShown(status: event.status, myStatus: me?.participantStatus)
                    }
                    .sorted { $0.startDate < $1.startDate }
                    .map { event in
                        DockCalendarEvent(
                            title: event.title?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
                                ?? "Untitled event",
                            start: event.startDate,
                            end: event.endDate,
                            isAllDay: event.isAllDay)
                    }
            },
            requestAccess: { completion in
                store.requestFullAccessToEvents { _, _ in completion() }
            },
            changeNotificationObject: store)
    }

    /// Whether an event belongs on the widget: not cancelled, and not an invitation the user declined. Events
    /// with no attendees (the user's own) have no status of the user's and always count.
    nonisolated static func isShown(status: EKEventStatus, myStatus: EKParticipantStatus?) -> Bool {
        status != .canceled && myStatus != .declined
    }
}

/// Watches the user's calendars and publishes the events still ahead.
///
/// Event titles are held only while the monitor runs: ``stop()`` clears them and publishes the
/// cleared snapshot, so nothing that drew them keeps a copy.
@MainActor
public final class DockCalendarMonitor {
    public private(set) var snapshot = DockCalendarSnapshot()
    public var onUpdate: ((DockCalendarSnapshot) -> Void)?

    private let source: DockCalendarSource
    private let notificationCenter: NotificationCenter
    private var changeObserver: NSObjectProtocol?
    /// Time-zone, clock and day changes move "today" and "tomorrow" under the events.
    private var timeObservers: [NSObjectProtocol] = []
    private var timer: Timer?
    /// When the calendars were last read. A wall clock, so time asleep counts.
    private var lastRead: Date?
    private let now: () -> Date

    /// macOS terminates an app that asks for calendar access without declaring why.
    private static let usageDescriptionKey = "NSCalendarsFullAccessUsageDescription"
    private static let refreshInterval: TimeInterval = 60
    /// The longest a missed change notification can go unnoticed.
    static let fullReadInterval: TimeInterval = 15 * 60

    public convenience init() {
        self.init(source: .eventKit())
    }

    init(
        source: DockCalendarSource,
        notificationCenter: NotificationCenter = .default,
        now: @escaping () -> Date = Date.init)
    {
        self.source = source
        self.notificationCenter = notificationCenter
        self.now = now
    }

    /// Changes after which the events through tomorrow have to be read again.
    static let timeChangeNotifications: [Notification.Name] = [
        .NSSystemTimeZoneDidChange,
        .NSSystemClockDidChange,
        .NSCalendarDayChanged,
    ]

    public var isRunning: Bool {
        self.timer != nil
    }

    public func start() {
        guard self.timer == nil else { return }
        self.changeObserver = self.notificationCenter.addObserver(
            forName: .EKEventStoreChanged,
            object: self.source.changeNotificationObject,
            queue: .main)
        { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
        self.timeObservers = Self.timeChangeNotifications.map { name in
            self.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if name == .NSSystemTimeZoneDidChange {
                        // `TimeZone.current` and `Calendar.current` are cached until this is called.
                        NSTimeZone.resetSystemTimeZone()
                    }
                    self?.refresh()
                }
            }
        }
        // Events also age out as time passes, with no notification.
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.minutePassed()
            }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        self.refresh()
    }

    /// Stops watching and drops the events, publishing the cleared snapshot.
    public func stop() {
        self.timer?.invalidate()
        self.timer = nil
        for observer in [self.changeObserver].compactMap(\.self) + self.timeObservers {
            self.notificationCenter.removeObserver(observer)
        }
        self.changeObserver = nil
        self.timeObservers = []
        self.publish(DockCalendarSnapshot(access: self.snapshot.access))
    }

    /// Shows the system's calendar permission prompt if the user has not answered it yet.
    public func requestAccess() {
        guard self.source.access() == .notDetermined else {
            self.refresh()
            return
        }
        self.source.requestAccess { [weak self] in
            Task { @MainActor [weak self] in
                // Does nothing after stop(), so a late reply cannot bring events back. After a restart it reads what
                // is allowed now: the strip often comes into view, and starts this, while the prompt is up.
                self?.refresh()
            }
        }
    }

    /// Drops the events that have ended. Reading the calendars holds up the main thread for some 50 ms, and what was
    /// read reaches through tomorrow, so they are read again only when access or the day changed, or after a while.
    func minutePassed() {
        guard self.isRunning else { return }
        let now = self.now()
        guard self.snapshot.access == .granted, self.source.access() == .granted,
              let lastRead = self.lastRead, (0..<Self.fullReadInterval).contains(now.timeIntervalSince(lastRead)),
              Calendar.current.isDate(lastRead, inSameDayAs: now)
        else {
            self.refresh()
            return
        }
        self.publish(DockCalendarSnapshot(access: .granted, events: self.snapshot.events.filter { $0.end > now }))
    }

    /// Reads the calendars again. Does nothing while stopped.
    public func refresh() {
        guard self.isRunning else { return }
        let access = self.source.access()
        let now = self.now()
        self.lastRead = now
        let events = access == .granted ? self.source.events(now) : []
        self.publish(DockCalendarSnapshot(access: access, events: events))
    }

    private func publish(_ updated: DockCalendarSnapshot) {
        guard updated != self.snapshot else { return }
        self.snapshot = updated
        self.onUpdate?(updated)
    }

    static func currentAccess(bundle: Bundle = .main) -> DockCalendarAccess {
        guard bundle.object(forInfoDictionaryKey: self.usageDescriptionKey) != nil else { return .unavailable }
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined: return .notDetermined
        case .denied, .restricted, .writeOnly: return .denied
        @unknown default: return .denied
        }
    }
}

extension String {
    fileprivate var nonEmpty: String? {
        self.isEmpty ? nil : self
    }
}
