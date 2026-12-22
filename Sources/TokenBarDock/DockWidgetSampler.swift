import AppKit

/// Reads only what the widgets on screen need, and nothing while nobody can see them: the strip is hidden, kept off a
/// full-screen Space, or the displays sleep or are locked. The widget menu takes its own readings when it opens.
@MainActor
public final class DockWidgetSampler {
    /// Runs after every ``update()``, once sampling and the calendar match what can be seen.
    public var onUpdate: (() -> Void)?

    /// Checks what can be seen, at once when a window comes into view or goes out of it and every two seconds, so
    /// sampling also resumes when the Dock shrinks and makes room. On while the strip is shown to an active session.
    public var isFollowing = false {
        didSet {
            guard self.isFollowing != oldValue else { return }
            if self.isFollowing { self.startFollowing() } else { self.stopFollowing() }
        }
    }

    private let panel: DockPanelController
    private let stats: SystemStatsMonitor
    private let calendar: DockCalendarMonitor
    private let activity: SystemActivityMonitor
    private let notificationCenter: NotificationCenter
    /// The strip is shown and no full-screen app or lock screen covers it. Tests replace it.
    private let isInView: @MainActor () -> Bool
    private var timer: Timer?
    private var occlusionObserver: (any NSObjectProtocol)?

    public convenience init(
        panel: DockPanelController,
        stats: SystemStatsMonitor,
        calendar: DockCalendarMonitor,
        activity: SystemActivityMonitor)
    {
        self.init(
            panel: panel,
            stats: stats,
            calendar: calendar,
            activity: activity,
            notificationCenter: .default,
            isInView: { panel.isVisible && !panel.isOccluded })
    }

    init(
        panel: DockPanelController,
        stats: SystemStatsMonitor,
        calendar: DockCalendarMonitor,
        activity: SystemActivityMonitor,
        notificationCenter: NotificationCenter,
        isInView: @escaping @MainActor () -> Bool)
    {
        self.panel = panel
        self.stats = stats
        self.calendar = calendar
        self.activity = activity
        self.notificationCenter = notificationCenter
        self.isInView = isInView
    }

    isolated deinit {
        self.stopFollowing()
    }

    public func update() {
        let visible = self.panel.isVisible ? self.panel.visibleWidgetKinds : []
        let isSeen = self.panel.isVisible && self.activity.isActive && self.isInView()
        let sources = isSeen
            ? SystemStatsSources.needed(enabled: self.panel.configuration.widgetKinds, visible: visible)
            : []
        self.stats.sources = sources
        if sources.isEmpty {
            self.stats.stop()
        } else {
            self.stats.start()
        }
        if !isSeen || !visible.contains(.calendar) {
            self.calendar.stop()
        } else if !self.calendar.isRunning {
            self.calendar.start()
            self.panel.calendar = self.calendar.snapshot
        }
        self.onUpdate?()
    }

    private func startFollowing() {
        // Leaving a full-screen app brings the strip back with an empty calendar and old figures until this runs.
        self.occlusionObserver = self.notificationCenter.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: nil,
            queue: .main)
        { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopFollowing() {
        self.timer?.invalidate()
        self.timer = nil
        self.occlusionObserver.map(self.notificationCenter.removeObserver)
        self.occlusionObserver = nil
    }
}
