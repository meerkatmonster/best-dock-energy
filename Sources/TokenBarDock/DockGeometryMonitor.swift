import AppKit
import TokenBarPauseKit

/// Reads the Dock for every panel, so two panels cost one read rather than two.
///
/// The Accessibility read is a blocking round trip to the Dock process, so it runs on a background
/// queue and the result is delivered on the main actor. Reads follow notifications where macOS sends
/// one (app launch and quit, the Dock itself relaunching, screen and Space changes, Dock preference
/// changes, wake); a slow poll catches the rest (minimised windows, dragged Dock items, recents), which
/// have no notification. The poll also means nothing read at login is final: the panels follow the
/// next good reading within two seconds, whatever order the Dock and this app started in.
///
/// While nobody can look (``isSuspended``) nothing is read at all, and coming back reads at once.
@MainActor
public final class DockGeometryMonitor {
    public static let shared = DockGeometryMonitor()

    /// What a background read returns: the Dock bar as Accessibility reports it (top-left origin,
    /// nil without access) and the Dock's preferences.
    struct Reading: Sendable {
        var topLeftBar: CGRect?
        var preferences: DockPreferences
        /// Why `topLeftBar` is nil, when known.
        var failure: DockBarReadFailure?

        init(topLeftBar: CGRect?, preferences: DockPreferences, failure: DockBarReadFailure? = nil) {
            self.topLeftBar = topLeftBar
            self.preferences = preferences
            self.failure = failure
        }
    }

    /// The Dock as last read; nil until the first read finishes.
    public private(set) var geometry: DockGeometry?

    private let read: @Sendable () -> Reading
    private let resolve: @MainActor (Reading) -> DockGeometry?
    /// Releases what reading holds (a helper process) once watching stops; runs on the read queue.
    private let stopReading: @Sendable () -> Void
    /// What last asked for a read, for the log; each read takes it along when it starts.
    private var trigger = "start"
    private let queue = DispatchQueue(label: TokenBarProduct.queueLabel("dock-geometry"), qos: .utility)

    private struct Observer {
        var token: Int
        /// When set, the observer goes away with this object even if nobody removes it.
        weak var owner: AnyObject?
        var hasOwner: Bool
        var handler: @MainActor () -> Void
        /// Runs after a read that changed nothing.
        var onUnchangedRead: (@MainActor () -> Void)?
        var onSuspend: (@MainActor () -> Void)?

        var isAlive: Bool {
            !self.hasOwner || self.owner != nil
        }
    }

    private var observers: [Observer] = []
    private var nextToken = 0
    /// Changes whenever watching starts or stops, so a read from an earlier watching session is dropped.
    private var session = 0
    private var notificationTokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    private var pollTimer: Timer?
    /// Watching for observers; the poll itself also stops while suspended.
    private(set) var isWatching = false
    private let now: @MainActor () -> TimeInterval
    private let pollInterval: TimeInterval
    private let centers: NotificationCenters
    /// Told how long reading was suspended, once it resumes.
    private let resumed: @MainActor (TimeInterval) -> Void
    private var suspendedAt: TimeInterval?
    /// A read is running or its result is on its way here.
    private(set) var isReading = false
    private var needsAnotherRead = false
    private var burstGeneration = 0

    /// Delays that follow the Dock's own resize animation after an app launches or quits.
    private static let burstDelays: [Duration] = [
        .milliseconds(0), .milliseconds(120), .milliseconds(350), .milliseconds(700), .milliseconds(1300),
    ]
    static let pollInterval: TimeInterval = 2

    /// Where the notices that call for a read come from. Tests pass their own, so nothing else on the Mac sets one off.
    struct NotificationCenters {
        var app = NotificationCenter.default
        var workspace = NSWorkspace.shared.notificationCenter
        var distributed: NotificationCenter = DistributedNotificationCenter.default()
    }

    public convenience init() {
        self.init(reader: DockBarReader())
    }

    convenience init(reader: DockBarReader, tracker: DockGeometryTracker = DockGeometryTracker()) {
        self.init(
            read: {
                let result = reader.read()
                return Reading(topLeftBar: result.read.frame, preferences: .current(), failure: result.read.failure)
            },
            resolve: { tracker.geometry(observedTopLeftBar: $0.topLeftBar, preferences: $0.preferences) },
            stopReading: { reader.stop() },
            resumed: { tracker.skipTime($0) })
    }

    /// - Parameters:
    ///   - read: Runs on a background queue.
    ///   - resolve: Turns a reading into screen geometry on the main actor.
    ///   - stopReading: Runs on the background queue when watching stops.
    ///   - resumed: Told how long reading was suspended, before the first read after it.
    init(
        read: @escaping @Sendable () -> Reading,
        resolve: @escaping @MainActor (Reading) -> DockGeometry?,
        stopReading: @escaping @Sendable () -> Void = {},
        resumed: @escaping @MainActor (TimeInterval) -> Void = { _ in },
        now: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        pollInterval: TimeInterval = DockGeometryMonitor.pollInterval,
        centers: NotificationCenters = NotificationCenters())
    {
        self.read = read
        self.resolve = resolve
        self.stopReading = stopReading
        self.resumed = resumed
        self.now = now
        self.pollInterval = pollInterval
        self.centers = centers
    }

    /// Set while the displays sleep, the screen is locked or the session is switched away: the Dock is not read,
    /// whatever asks. Clearing it reads at once and then follows the Dock's own animation, as any other change does.
    public var isSuspended = false {
        didSet {
            guard self.isSuspended != oldValue else { return }
            if self.isSuspended {
                self.suspendedAt = self.now()
                self.stopPolling()
                self.burstGeneration &+= 1
                self.needsAnotherRead = false
                for observer in self.observers {
                    observer.onSuspend?()
                }
                return
            }
            if let suspendedAt {
                self.resumed(max(0, self.now() - suspendedAt))
            }
            self.suspendedAt = nil
            guard self.isWatching else { return }
            self.startPolling()
            self.trigger = "resume"
            self.scheduleBurst()
        }
    }

    /// Calls `handler` on the main actor whenever the Dock's geometry changes. Watching starts with the
    /// first observer and stops with the last. Returns a token for ``removeObserver(_:)``.
    ///
    /// - Parameter owner: When given, the observer is also dropped once `owner` is released, so a
    ///   forgotten ``removeObserver(_:)`` cannot keep the monitor watching forever.
    /// - Parameter onUnchangedRead: Called after each read that found the Dock where it was, so a panel can check
    ///   its own place without a timer of its own.
    /// - Parameter onSuspend: Called when ``isSuspended`` turns on.
    public func addObserver(
        owner: AnyObject? = nil,
        onUnchangedRead: (@MainActor () -> Void)? = nil,
        onSuspend: (@MainActor () -> Void)? = nil,
        _ handler: @escaping @MainActor () -> Void) -> Int
    {
        self.nextToken += 1
        let token = self.nextToken
        self.observers.append(Observer(
            token: token,
            owner: owner,
            hasOwner: owner != nil,
            handler: handler,
            onUnchangedRead: onUnchangedRead,
            onSuspend: onSuspend))
        self.startWatching()
        self.refresh()
        return token
    }

    public func removeObserver(_ token: Int) {
        self.observers.removeAll { $0.token == token }
        self.stopWatchingIfUnobserved()
    }

    /// Drops observers whose owner is gone, and stops watching once none are left.
    private func stopWatchingIfUnobserved() {
        self.observers.removeAll { !$0.isAlive }
        if self.observers.isEmpty {
            self.stopWatching()
        }
    }

    /// Whether the slow poll is running, for tests.
    var isPolling: Bool {
        self.pollTimer != nil
    }

    /// Reads the Dock again. A request made while a read is running is folded into one more read
    /// after it, so reads never pile up behind a slow Dock. Does nothing while suspended.
    public func refresh() {
        guard !self.isSuspended else { return }
        guard !self.isReading else {
            self.needsAnotherRead = true
            return
        }
        self.isReading = true
        let read = self.read
        let session = self.session
        let trigger = self.trigger
        self.queue.async { [weak self] in
            let reading = read()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.finish(reading, session: session, trigger: trigger)
                }
            }
        }
    }

    private func finish(_ reading: Reading, session: Int, trigger: String) {
        self.isReading = false
        guard session == self.session else {
            // Watching stopped while this read was running. Its result belongs to observers that
            // are gone; a session that started since then gets a read of its own.
            self.needsAnotherRead = false
            if self.isWatching {
                self.refresh()
            }
            return
        }
        // Begun before the suspension, it may have seen a Dock that was going away. Resuming reads again.
        guard !self.isSuspended else {
            self.needsAnotherRead = false
            return
        }
        self.stopWatchingIfUnobserved()
        let updated = self.resolve(reading)
        if updated != self.geometry {
            self.logTransition(from: self.geometry, to: updated, reading: reading, trigger: trigger)
            self.geometry = updated
            for observer in self.observers {
                observer.handler()
            }
        } else {
            for observer in self.observers {
                observer.onUnchangedRead?()
            }
        }
        if self.needsAnotherRead {
            self.needsAnotherRead = false
            self.refresh()
        }
    }

    /// Logs the changes that matter when panels look wrong: the Dock frame appearing or going away, and
    /// the panel size changing. Moves along the edge as the Dock grows are routine and not logged.
    private func logTransition(from old: DockGeometry?, to new: DockGeometry?, reading: Reading, trigger: String) {
        let hadFrame = old?.dockBarFrame != nil
        let hasFrame = new?.dockBarFrame != nil
        let tileChanged = old?.preferences.tileSize != new?.preferences.tileSize
        let displayChanged = old?.screenFrame != new?.screenFrame
        guard hadFrame != hasFrame || tileChanged || displayChanged || old == nil else { return }
        let frame = DockGeometryLog.describe(new?.dockBarFrame)
        let tile = new.map { Double($0.preferences.tileSize) } ?? 0
        let screen = DockGeometryLog.describe(new?.screenFrame)
        if hasFrame {
            DockGeometryLog.logger.notice("""
            Dock geometry after \(trigger, privacy: .public): bar \(frame, privacy: .public), \
            icon size \(tile, privacy: .public)pt, screen \(screen, privacy: .public)
            """)
        } else {
            let why = reading.failure?.description ?? (reading.topLeftBar == nil ? "no frame" : "frame not usable")
            DockGeometryLog.logger.notice("""
            Dock frame unknown after \(trigger, privacy: .public) (\(why, privacy: .public)): panels park in the \
            screen corners at their narrowest, screen \(screen, privacy: .public)
            """)
        }
    }

    // MARK: - Watching

    private func startWatching() {
        guard !self.isWatching else { return }
        self.isWatching = true
        func observe(_ center: NotificationCenter, _ name: Notification.Name) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.trigger = name.rawValue
                    self?.scheduleBurst()
                }
            }
            self.notificationTokens.append((center, token))
        }
        observe(self.centers.app, NSApplication.didChangeScreenParametersNotification)
        let workspace = self.centers.workspace
        // Launching or quitting an app changes the Dock's length. The Dock relaunching is one of these
        // launches, so a restarted Dock is read again at once.
        observe(workspace, NSWorkspace.didLaunchApplicationNotification)
        observe(workspace, NSWorkspace.didTerminateApplicationNotification)
        observe(workspace, NSWorkspace.activeSpaceDidChangeNotification)
        // Displays and the session coming back can bring a Dock that changed while nobody looked.
        observe(workspace, NSWorkspace.didWakeNotification)
        observe(workspace, NSWorkspace.screensDidWakeNotification)
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification)
        observe(self.centers.distributed, DockPreferences.changedNotification)
        self.session &+= 1
        self.startPolling()
    }

    private func startPolling() {
        guard self.pollTimer == nil, !self.isSuspended else { return }
        let timer = Timer(timeInterval: self.pollInterval, repeats: true) { [weak self] timer in
            guard self != nil else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.stopWatchingIfUnobserved()
                if self.isWatching {
                    self.trigger = "poll"
                    self.refresh()
                }
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        self.pollTimer = timer
    }

    private func stopPolling() {
        self.pollTimer?.invalidate()
        self.pollTimer = nil
    }

    private func stopWatching() {
        for observer in self.notificationTokens {
            observer.center.removeObserver(observer.token)
        }
        self.notificationTokens.removeAll()
        self.stopPolling()
        let wasWatching = self.isWatching
        self.isWatching = false
        self.burstGeneration &+= 1
        self.session &+= 1
        self.needsAnotherRead = false
        if wasWatching {
            // After any read still running, so a helper it started is stopped too.
            self.queue.async(execute: self.stopReading)
        }
    }

    isolated deinit {
        self.stopWatching()
    }

    /// Reads several times over the next second and a half, following the Dock's resize animation.
    private func scheduleBurst() {
        guard !self.isSuspended else { return }
        self.burstGeneration &+= 1
        let generation = self.burstGeneration
        Task { @MainActor [weak self] in
            var elapsed: Duration = .zero
            for delay in Self.burstDelays {
                if delay > elapsed {
                    try? await Task.sleep(for: delay - elapsed)
                    elapsed = delay
                }
                guard let self, self.burstGeneration == generation else { return }
                self.refresh()
            }
        }
    }
}
