import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import TokenBarDock

@MainActor
struct DockGeometryMonitorTests {
    /// Thread-safe record of the reads a fake Dock answered.
    private final class ReadLog: @unchecked Sendable {
        private let lock = NSLock()
        private var reads: [Bool] = []
        var bar = CGRect(x: 100, y: 5, width: 800, height: 72)

        func record(onMainThread: Bool) -> CGRect {
            self.lock.withLock {
                self.reads.append(onMainThread)
                return self.bar
            }
        }

        var count: Int {
            self.lock.withLock { self.reads.count }
        }

        var anyOnMainThread: Bool {
            self.lock.withLock { self.reads.contains(true) }
        }

        func setBar(_ bar: CGRect) {
            self.lock.withLock { self.bar = bar }
        }
    }

    /// Nothing but the test sets off a read: the poll is an hour away, and the notices come from centers of its own.
    private static func makeMonitor(
        log: ReadLog,
        gate: DispatchSemaphore? = nil,
        workspace: NotificationCenter = NotificationCenter()) -> DockGeometryMonitor
    {
        DockGeometryMonitor(
            read: {
                gate?.wait()
                return DockGeometryMonitor.Reading(
                    topLeftBar: log.record(onMainThread: Thread.isMainThread),
                    preferences: DockPreferences())
            },
            resolve: { reading in
                DockGeometry(
                    screenFrame: CGRect(x: 0, y: 0, width: 1000, height: 800),
                    visibleFrame: CGRect(x: 0, y: 80, width: 1000, height: 695),
                    preferences: reading.preferences,
                    dockBarFrame: reading.topLeftBar)
            },
            pollInterval: 3600,
            centers: self.quietCenters(workspace: workspace))
    }

    private static func quietCenters(
        workspace: NotificationCenter = NotificationCenter()) -> DockGeometryMonitor.NotificationCenters
    {
        DockGeometryMonitor.NotificationCenters(
            app: NotificationCenter(), workspace: workspace, distributed: NotificationCenter())
    }

    private static func waitUntil(_ condition: @MainActor () -> Bool) async {
        // The limit only ends a wait that would never end; a slow Mac takes as long as it needs.
        let deadline = ContinuousClock.now + .seconds(60)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test
    func `the Dock is read off the main thread and delivered on the main actor`() async {
        let log = ReadLog()
        let monitor = Self.makeMonitor(log: log)
        var deliveries = 0
        let token = monitor.addObserver {
            MainActor.preconditionIsolated()
            deliveries += 1
        }
        defer { monitor.removeObserver(token) }

        await Self.waitUntil { deliveries > 0 }
        #expect(deliveries == 1)
        #expect(log.count >= 1)
        #expect(!log.anyOnMainThread)
        #expect(monitor.geometry?.dockBarFrame == log.bar)
    }

    @Test
    func `two panels share one reader and one poll`() async {
        let log = ReadLog()
        let gate = DispatchSemaphore(value: 0)
        let monitor = Self.makeMonitor(log: log, gate: gate)
        var first = 0
        var second = 0
        let firstToken = monitor.addObserver { first += 1 }
        // Joining while the first read is still in flight queues one follow-up read, not a second reader.
        let secondToken = monitor.addObserver { second += 1 }
        defer {
            monitor.removeObserver(firstToken)
            monitor.removeObserver(secondToken)
        }
        gate.signal()
        gate.signal()

        await Self.waitUntil { !monitor.isReading }
        #expect(log.count == 2)
        #expect(first == 1)
        #expect(second == 1)
    }

    @Test
    func `refresh requests during a slow read fold into one more read`() async {
        let log = ReadLog()
        let gate = DispatchSemaphore(value: 0)
        let monitor = Self.makeMonitor(log: log, gate: gate)
        let token = monitor.addObserver {}
        defer { monitor.removeObserver(token) }
        for _ in 0..<5 {
            monitor.refresh()
        }
        gate.signal()
        gate.signal()
        await Self.waitUntil { !monitor.isReading }
        #expect(log.count == 2)
    }

    @Test
    func `observers hear about changes, not about every read`() async {
        let log = ReadLog()
        let monitor = Self.makeMonitor(log: log)
        var deliveries = 0
        let token = monitor.addObserver { deliveries += 1 }
        defer { monitor.removeObserver(token) }
        await Self.waitUntil { deliveries == 1 }

        monitor.refresh()
        await Self.waitUntil { !monitor.isReading }
        #expect(log.count == 2)
        #expect(deliveries == 1)

        log.setBar(CGRect(x: 60, y: 5, width: 880, height: 72))
        monitor.refresh()
        await Self.waitUntil { deliveries == 2 }
        #expect(deliveries == 2)
        #expect(monitor.geometry?.dockBarFrame?.width == 880)
    }

    @Test
    func `watching stops with the last observer`() {
        let monitor = Self.makeMonitor(log: ReadLog())
        let first = monitor.addObserver {}
        let second = monitor.addObserver {}
        #expect(monitor.isWatching)
        monitor.removeObserver(first)
        #expect(monitor.isWatching)
        monitor.removeObserver(second)
        #expect(!monitor.isWatching)
    }

    @Test
    func `a read still running when watching stops is dropped without a follow up read`() async {
        let log = ReadLog()
        let gate = DispatchSemaphore(value: 0)
        let monitor = Self.makeMonitor(log: log, gate: gate)
        var deliveries = 0
        let token = monitor.addObserver { deliveries += 1 }
        monitor.refresh()
        monitor.removeObserver(token)
        gate.signal()
        gate.signal()

        await Self.waitUntil { !monitor.isReading }
        #expect(log.count == 1)
        #expect(deliveries == 0)
        #expect(monitor.geometry == nil)
    }

    @Test
    func `a new watching session never hears a read from the previous one`() async {
        // Answers each read with the next bar in line.
        final class Bars: @unchecked Sendable {
            private let lock = NSLock()
            private var queue = [
                CGRect(x: 100, y: 5, width: 800, height: 72),
                CGRect(x: 60, y: 5, width: 880, height: 72),
            ]
            private(set) var reads = 0

            func next() -> CGRect {
                self.lock.withLock {
                    self.reads += 1
                    return self.queue.count > 1 ? self.queue.removeFirst() : self.queue[0]
                }
            }

            var count: Int {
                self.lock.withLock { self.reads }
            }
        }
        let bars = Bars()
        let gate = DispatchSemaphore(value: 0)
        let monitor = DockGeometryMonitor(
            read: {
                gate.wait()
                return DockGeometryMonitor.Reading(topLeftBar: bars.next(), preferences: DockPreferences())
            },
            resolve: { reading in
                DockGeometry(
                    screenFrame: CGRect(x: 0, y: 0, width: 1000, height: 800),
                    visibleFrame: CGRect(x: 0, y: 80, width: 1000, height: 695),
                    preferences: reading.preferences,
                    dockBarFrame: reading.topLeftBar)
            },
            pollInterval: 3600,
            centers: Self.quietCenters())
        let old = monitor.addObserver {}
        monitor.removeObserver(old)
        var seen: [CGFloat] = []
        let token = monitor.addObserver { seen.append(monitor.geometry?.dockBarFrame?.width ?? 0) }
        defer { monitor.removeObserver(token) }
        gate.signal()
        gate.signal()

        await Self.waitUntil { !monitor.isReading }
        #expect(bars.count == 2)
        #expect(seen == [880])
    }

    @Test
    func `an observer whose owner is released stops the watching`() async {
        let log = ReadLog()
        let monitor = Self.makeMonitor(log: log)
        var owner: NSObject? = NSObject()
        _ = monitor.addObserver(owner: owner) {}
        #expect(monitor.isWatching)
        owner = nil
        monitor.refresh()
        await Self.waitUntil { !monitor.isWatching }
        #expect(!monitor.isWatching)
    }

    @Test
    func `a panel controller released while shown stops observing the Dock`() async {
        let gate = DispatchSemaphore(value: 0)
        let monitor = Self.makeMonitor(log: ReadLog(), gate: gate)
        var controller: DockPanelController? = DockPanelController(content: .usage, geometryMonitor: monitor)
        controller?.show()
        #expect(monitor.isWatching)
        controller = nil
        #expect(!monitor.isWatching)
        // The read started by `show()` finishes for nobody.
        gate.signal()
        await Self.waitUntil { !monitor.isReading }
        #expect(monitor.geometry == nil)
    }

    // MARK: - Nobody looking

    @Test
    func `nothing is read while suspended, and resuming reads at once`() async {
        let log = ReadLog()
        let workspace = NotificationCenter()
        let monitor = Self.makeMonitor(log: log, workspace: workspace)
        var deliveries = 0
        let token = monitor.addObserver { deliveries += 1 }
        defer { monitor.removeObserver(token) }
        await Self.waitUntil { !monitor.isReading }
        #expect(deliveries == 1)

        monitor.isSuspended = true
        #expect(monitor.isWatching)
        #expect(!monitor.isPolling)
        let before = log.count
        log.setBar(CGRect(x: 60, y: 5, width: 880, height: 72))
        monitor.refresh()
        #expect(!monitor.isReading)
        // An app launching behind the lock screen asks for a burst of reads.
        workspace.post(name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(log.count == before)
        #expect(deliveries == 1)

        // The poll is an hour away, so resuming itself reads.
        monitor.isSuspended = false
        #expect(monitor.isPolling)
        await Self.waitUntil { deliveries == 2 }
        #expect(deliveries == 2)
        #expect(monitor.geometry?.dockBarFrame?.width == 880)
    }

    @Test
    func `a read still running when suspension starts is dropped, and resuming reads again`() async {
        let log = ReadLog()
        let gate = DispatchSemaphore(value: 0)
        let monitor = Self.makeMonitor(log: log, gate: gate)
        var deliveries = 0
        let token = monitor.addObserver { deliveries += 1 }
        defer { monitor.removeObserver(token) }
        monitor.isSuspended = true
        gate.signal()
        await Self.waitUntil { !monitor.isReading }
        #expect(log.count == 1)
        #expect(deliveries == 0)
        #expect(monitor.geometry == nil)

        // Enough for every read the resume asks for.
        for _ in 0..<10 {
            gate.signal()
        }
        monitor.isSuspended = false
        await Self.waitUntil { deliveries == 1 }
        #expect(deliveries == 1)
    }

    @Test
    func `a panel shown while suspended is placed on resume`() async {
        let log = ReadLog()
        let monitor = Self.makeMonitor(log: log)
        monitor.isSuspended = true
        var deliveries = 0
        let token = monitor.addObserver { deliveries += 1 }
        #expect(monitor.isWatching)
        #expect(!monitor.isPolling)
        #expect(!monitor.isReading)
        #expect(monitor.geometry == nil)
        monitor.isSuspended = false
        await Self.waitUntil { deliveries == 1 }
        #expect(deliveries == 1)
        monitor.removeObserver(token)
        #expect(!monitor.isPolling)
        // With nobody watching, resuming starts nothing.
        monitor.isSuspended = true
        monitor.isSuspended = false
        #expect(!monitor.isPolling)
    }

    @Test
    func `unlocking the screen reads the Dock`() async {
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        let activity = SystemActivityMonitor(
            workspace: workspace,
            distributed: distributed,
            currentState: { .init(displayAsleep: false, sessionLocked: false, sessionInactive: false) })
        let log = ReadLog()
        let monitor = Self.makeMonitor(log: log)
        activity.onChange = { monitor.isSuspended = !$0 }
        let token = monitor.addObserver {}
        defer { monitor.removeObserver(token) }
        await Self.waitUntil { monitor.geometry != nil }

        distributed.post(name: SystemActivityMonitor.screenLocked, object: nil)
        await Self.waitUntil { monitor.isSuspended }
        #expect(monitor.isSuspended)
        let before = log.count
        distributed.post(name: SystemActivityMonitor.screenUnlocked, object: nil)
        await Self.waitUntil { log.count > before }
        #expect(log.count > before)
        #expect(!monitor.isSuspended)
    }

    @Test
    func `the time spent suspended does not use up the grace period`() async {
        final class Clock {
            var now: TimeInterval = 100
        }
        let clock = Clock()
        let screen = DockLoginSequenceTests.screen
        let preferences = DockLoginSequenceTests.preferences
        let tracker = DockGeometryTracker()
        let log = ReadLog()
        log.setBar(DockLoginSequenceTests.finalBar)
        // Reads fail once the log's bar is empty, as Accessibility does while the Dock wakes up.
        let monitor = DockGeometryMonitor(
            read: {
                let bar = log.record(onMainThread: Thread.isMainThread)
                return DockGeometryMonitor.Reading(
                    topLeftBar: bar.isEmpty ? nil : bar, preferences: preferences)
            },
            resolve: { reading in
                tracker.geometry(
                    observedTopLeftBar: reading.topLeftBar,
                    preferences: reading.preferences,
                    screens: [screen],
                    now: clock.now)
            },
            resumed: { tracker.skipTime($0) },
            now: { clock.now },
            pollInterval: 3600,
            centers: Self.quietCenters())
        let token = monitor.addObserver {}
        defer { monitor.removeObserver(token) }
        await Self.waitUntil { monitor.geometry != nil }
        let frame = monitor.geometry?.dockBarFrame
        #expect(frame != nil)

        monitor.isSuspended = true
        clock.now += 3600
        log.setBar(.zero)
        let before = log.count
        monitor.isSuspended = false
        await Self.waitUntil { log.count >= before + 2 }
        #expect(monitor.geometry?.dockBarFrame == frame)
        // The ordinary ten seconds still apply from there.
        clock.now += DockGeometryTracker.accessibilityGracePeriod + 1
        monitor.refresh()
        await Self.waitUntil { monitor.geometry?.dockBarFrame == nil }
        #expect(monitor.geometry?.dockBarFrame == nil)
    }
}
