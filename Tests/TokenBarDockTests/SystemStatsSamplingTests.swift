import AppKit
import EventKit
import Foundation
import Testing
@testable import TokenBarDock

/// Stand-in sensors that count what is read and return values a test sets.
private final class FakeSensors: @unchecked Sendable {
    var uptime: TimeInterval = 1000
    var ticks = SystemStatsReader.CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
    var network: [NetworkCounterSource.InterfaceCounters] = [.init(name: "en0", received: 0, sent: 0)]
    var battery: SystemBatteryStatus? = SystemBatteryStatus(percent: 80, isCharging: false, isPluggedIn: false)
    var disk: (total: UInt64, available: UInt64)? = (total: 1_000_000_000_000, available: 400_000_000_000)
    var freeDisk: UInt64? = 390_000_000_000
    var charger: Int? = 67
    var reads: [String: Int] = [:]

    func count(_ name: String) {
        self.reads[name, default: 0] += 1
    }

    var sensors: SystemStatsReader.Sensors {
        SystemStatsReader.Sensors(
            cpuTicks: { self.count("cpu"); return self.ticks },
            memory: { self.count("memory"); return (app: 1, wired: 1, compressed: 1) },
            memoryPressure: { .normal },
            swapUsed: { 0 },
            thermal: { includingBattery in
                self.count("thermal")
                if includingBattery { self.count("battery sensors") }
                return ThermalSensors.Reading(hottestDie: 50, battery: includingBattery ? 30 : nil)
            },
            thermalState: { .nominal },
            gpu: { self.count("gpu"); return 10 },
            network: { self.count("network"); return self.network },
            battery: { self.count("battery"); return self.battery },
            charger: { self.count("charger"); return self.charger },
            disk: { self.count("disk"); return self.disk },
            freeDisk: { self.freeDisk },
            volume: { self.count("volume"); return (volume: 0.5, isMuted: false) },
            uptime: { self.uptime })
    }

    /// Advances the clock and the CPU counters by one busy-half interval.
    func advance(by seconds: TimeInterval = 2) {
        self.uptime += seconds
        self.ticks.user += 50
        self.ticks.idle += 50
    }
}

struct SystemStatsSourcesTests {
    @Test
    func `a strip of clocks and the calendar reads no sensor`() {
        #expect(SystemStatsSources.needed(enabled: [.clock, .calendar, .worldClock], visible: [
            .clock, .calendar, .worldClock,
        ]).isEmpty)
    }

    @Test
    func `only the readers of widgets on screen are needed`() {
        let sources = SystemStatsSources.needed(enabled: [.cpu, .memory, .disk], visible: [.cpu, .memory])
        #expect(sources == [.cpu, .memory])
    }

    @Test
    func `a battery waiting for a place keeps being read so it can come back`() {
        // Battery only: an unavailable reading takes it off the strip, and it must still be read.
        #expect(SystemStatsSources.needed(enabled: [.battery], visible: []) == [.battery])
        #expect(SystemStatsSources.needed(enabled: [.cpu, .battery], visible: [.cpu]) == [.cpu, .battery])
        // Ranked below a widget that did not fit: it would not get a place anyway.
        #expect(SystemStatsSources.needed(enabled: [.cpu, .disk, .battery], visible: [.cpu]) == [.cpu])
        #expect(!SystemStatsSources.needed(enabled: [.cpu], visible: [.cpu]).contains(.battery))
    }
}

struct BatterySensorSamplingTests {
    @Test
    func `the strip's temperature never reads the battery's sensors and the menu's full reading does`() {
        let sensors = FakeSensors()
        let reader = SystemStatsReader(sensors: sensors.sensors)
        let strip = reader.sample(sources: .needed(enabled: DockWidgetKind.allCases, visible: DockWidgetKind.allCases))
        #expect(strip.temperature == 50)
        #expect(strip.batteryTemperature == nil)
        #expect(sensors.reads["battery sensors"] == nil)

        let menu = reader.sample(sources: .all)
        #expect(menu.batteryTemperature == 30)
        #expect(sensors.reads["battery sensors"] == 1)
    }
}

struct ChargerSamplingTests {
    @Test
    func `the charger is read for the menu only, and only while the Mac is plugged in`() {
        let sensors = FakeSensors()
        let reader = SystemStatsReader(sensors: sensors.sensors)
        #expect(reader.sample(sources: .all).chargerWatts == nil)
        #expect(sensors.reads["charger"] == nil)

        sensors.battery = SystemBatteryStatus(percent: 80, isCharging: true, isPluggedIn: true)
        let strip = reader.sample(sources: .needed(enabled: DockWidgetKind.allCases, visible: DockWidgetKind.allCases))
        #expect(strip.battery?.isPluggedIn == true)
        #expect(strip.chargerWatts == nil)
        #expect(sensors.reads["charger"] == nil)
        #expect(reader.sample(sources: .all).chargerWatts == 67)
        #expect(sensors.reads["charger"] == 1)

        sensors.charger = nil
        #expect(reader.sample(sources: .all).chargerWatts == nil)
        // A Mac without a battery.
        sensors.battery = nil
        #expect(reader.sample(sources: .all).chargerWatts == nil)
        #expect(sensors.reads["charger"] == 2)
    }

    @Test
    func `only a charger that says what it can deliver counts`() {
        #expect(BatterySource.chargerWatts(from: ["Watts": 67, "Current": 3350]) == 67)
        #expect(BatterySource.chargerWatts(from: ["Watts": 0]) == nil)
        #expect(BatterySource.chargerWatts(from: ["Current": 3350]) == nil)
        #expect(BatterySource.chargerWatts(from: nil) == nil)
    }
}

struct CapacityDiskMeterTests {
    @Test
    func `free disk space is read every ten minutes and again right after a failure`() {
        var time: TimeInterval = 5000
        var reads = 0
        var available: UInt64? = 400
        let meter = CapacityRecorder.DiskMeter(
            read: { reads += 1; return available.map { (total: 1000, available: $0) } },
            clock: { time })
        // Twenty-one readings a minute apart: at 0, 10 and 20 minutes.
        for minute in 0...20 {
            time = 5000 + Double(minute) * 60
            #expect(meter.next()?.available == 400)
        }
        #expect(reads == 3)

        // The clock counts time asleep: a reading from before is not repeated.
        available = 300
        time += 8 * 3600
        #expect(meter.next()?.available == 300)
        #expect(reads == 4)

        available = nil
        time += 600
        #expect(meter.next() == nil)
        time += 60
        available = 200
        #expect(meter.next()?.available == 200)
        #expect(reads == 6)
    }
}

struct NetworkRatePeakTests {
    @Test(arguments: [nil, -1, Double.infinity, Double.nan] as [Double?])
    func `unknown or invalid readings clear a peak without inventing a zero`(rate: Double?) {
        var peak = NetworkRatePeak()
        #expect(peak.record(500, at: 1) == 500)
        #expect(peak.record(rate, at: 2) == nil)
        #expect(peak.record(0, at: 3) == 0)
    }

    @Test
    func `independent peaks expire at sixty seconds even with irregular sampling`() {
        let fake = FakeSensors()
        let reader = SystemStatsReader(sensors: fake.sensors)
        func sample(after seconds: TimeInterval, received: UInt64, sent: UInt64) -> SystemStatsSnapshot {
            fake.advance(by: seconds)
            fake.network[0].received += received
            fake.network[0].sent += sent
            return reader.sample(sources: [.network])
        }
        #expect(reader.sample(sources: [.network]).networkDownPeak == nil)
        _ = sample(after: 2, received: 800, sent: 100)
        _ = sample(after: 3, received: 120, sent: 900)
        for _ in 0..<5 {
            _ = sample(after: 10, received: 10, sent: 10)
        }
        let before = sample(after: 6, received: 6, sent: 6)
        #expect(before.networkDownPeak == 400)
        #expect(before.networkUpPeak == 300)
        let boundary = sample(after: 1, received: 0, sent: 0)
        #expect(boundary.networkDownPeak == 40)
        #expect(boundary.networkUpPeak == 300)
        let later = sample(after: 3, received: 0, sent: 0)
        #expect(later.networkDownPeak == 1)
        #expect(later.networkUpPeak == 1)
        #expect(fake.reads == ["network": 11])
    }

    @Test
    func `a gap, restart or failed counter read discards peaks and starts a fresh baseline`() {
        let fake = FakeSensors()
        var sensors = fake.sensors
        sensors.network = { fake.network.isEmpty ? nil : fake.network }
        let reader = SystemStatsReader(sensors: sensors)
        func sample(_ seconds: TimeInterval = 2, generation: Int = 0) -> SystemStatsSnapshot {
            fake.advance(by: seconds)
            return reader.sample(sources: [.network], generation: generation)
        }
        _ = sample()
        fake.network[0].received = 400
        #expect(sample().networkDownPeak == 200)
        #expect(sample(11).networkDownPeak == nil)
        #expect(sample().networkDownPeak == 0)
        let interfaces = fake.network
        fake.network = []
        #expect(sample().networkDownPeak == nil)
        fake.network = interfaces
        #expect(sample().networkDownPeak == nil)
        fake.network[0].sent = 200
        #expect(sample().networkUpPeak == 100)
        #expect(sample(generation: 1).networkUpPeak == nil)
        #expect(sample(generation: 1).networkUpPeak == 0)
    }
}

struct SystemStatsReaderTests {
    @Test
    func `a sample reads only the sources asked for`() {
        let fake = FakeSensors()
        let reader = SystemStatsReader(sensors: fake.sensors)
        let none = reader.sample(sources: [])
        #expect(fake.reads.isEmpty)
        #expect(none.sampledSources.isEmpty)

        let snapshot = reader.sample(sources: [.memory, .battery])
        #expect(fake.reads == ["memory": 1, "battery": 1])
        #expect(snapshot.memoryUsedBytes == 3)
        #expect(snapshot.battery?.percent == 80)
        #expect(snapshot.temperature == nil)
        #expect(snapshot.sampledSources == [.memory, .battery])
    }

    @Test
    func `a new run starts without the previous run's baselines or disk reading`() {
        let fake = FakeSensors()
        let reader = SystemStatsReader(sensors: fake.sensors)
        _ = reader.sample(sources: .all, generation: 1)
        fake.advance()
        let running = reader.sample(sources: .all, generation: 1)
        #expect(running.cpuUsage == 50)
        #expect(running.networkDownRate == 0)
        #expect(fake.reads["disk"] == 1)

        // Restarted a moment later: nothing is averaged over the pause and the disk is read again.
        fake.advance()
        let restarted = reader.sample(sources: .all, generation: 2)
        #expect(restarted.cpuUsage == nil)
        #expect(restarted.networkDownRate == nil)
        #expect(fake.reads["disk"] == 2)
        fake.advance()
        #expect(reader.sample(sources: .all, generation: 2).cpuUsage == 50)
    }

    @Test
    func `a baseline older than the longest rate interval gives no rate`() {
        let fake = FakeSensors()
        let reader = SystemStatsReader(sensors: fake.sensors, maximumRateInterval: 10)
        _ = reader.sample(sources: [.cpu, .network])
        fake.advance(by: 60)
        let late = reader.sample(sources: [.cpu, .network])
        #expect(late.cpuUsage == nil)
        #expect(late.networkDownRate == nil)
        #expect(!late.isNetworkDownUnavailable)
        fake.advance()
        #expect(reader.sample(sources: [.cpu, .network]).cpuUsage == 50)
    }

    /// The free space shown after each of `seconds` more, read every two seconds as the strip does.
    private static func watch(_ reader: SystemStatsReader, _ fake: FakeSensors, seconds: Int) -> SystemStatsSnapshot {
        var snapshot = SystemStatsSnapshot()
        for _ in 0..<(seconds / 2) {
            fake.advance()
            snapshot = reader.sample(sources: [.disk])
        }
        return snapshot
    }

    @Test
    func `free disk space is read again after ten minutes, or once the free blocks have moved`() {
        let fake = FakeSensors()
        let reader = SystemStatsReader(sensors: fake.sensors)
        #expect(reader.sample(sources: [.disk]).diskAvailableBytes == 400_000_000_000)
        fake.disk?.available = 399_600_000_000
        fake.freeDisk = 389_600_000_000
        #expect(Self.watch(reader, fake, seconds: 598).diskAvailableBytes == 400_000_000_000)
        #expect(fake.reads["disk"] == 1)
        #expect(Self.watch(reader, fake, seconds: 2).diskAvailableBytes == 399_600_000_000)
        #expect(fake.reads["disk"] == 2)

        // Half a gigabyte either way shows as soon as it did before.
        for change in [-500_000_000, 500_000_000] {
            let reads = fake.reads["disk"] ?? 0
            fake.disk?.available = UInt64(400_000_000_000 + change)
            fake.freeDisk = UInt64(Int(fake.freeDisk ?? 0) + change)
            #expect(Self.watch(reader, fake, seconds: 30).diskAvailableBytes == UInt64(400_000_000_000 + change))
            #expect(fake.reads["disk"] == reads + 1)
        }
    }

    @Test
    func `a failed disk reading and unknown free blocks are tried again every thirty seconds`() {
        let fake = FakeSensors()
        fake.disk = nil
        let reader = SystemStatsReader(sensors: fake.sensors)
        #expect(reader.sample(sources: [.disk]).diskAvailableBytes == nil)
        fake.disk = (total: 1000, available: 900)
        fake.freeDisk = nil
        #expect(Self.watch(reader, fake, seconds: 28).diskAvailableBytes == nil)
        #expect(Self.watch(reader, fake, seconds: 2).diskAvailableBytes == 900)
        _ = Self.watch(reader, fake, seconds: 60)
        #expect(fake.reads["disk"] == 4)
    }

    /// The space macOS could reclaim shrinks while the free blocks stay put: the warning shows within 30 seconds.
    @Test(arguments: [
        // Free blocks alone, and with what could be reclaimed before and after, in percent.
        (free: 19.0, before: 27.0, after: 24.0, level: DockUsageLevel.low),
        (free: 25.5, before: 40.0, after: 25.0, level: .low),
        (free: 9.0, before: 24.0, after: 10.0, level: .critical),
        (free: 4.0, before: 60.0, after: 4.0, level: .critical),
    ])
    func `a nearly full disk is coloured as soon as before`(
        free: Double, before: Double, after: Double, level: DockUsageLevel)
    {
        let fake = FakeSensors()
        fake.freeDisk = UInt64(free * 10_000_000_000)
        fake.disk?.available = UInt64(before * 10_000_000_000)
        let reader = SystemStatsReader(sensors: fake.sensors)
        let first = reader.sample(sources: [.disk]).diskLevel
        #expect(first != level)
        _ = Self.watch(reader, fake, seconds: 60)
        fake.disk?.available = UInt64(after * 10_000_000_000)
        #expect(Self.watch(reader, fake, seconds: 30).diskLevel == level)
        // Once coloured, and no worse to come from the free blocks alone, it is read as seldom as anywhere else.
        if free > 11 {
            let reads = fake.reads["disk"]
            _ = Self.watch(reader, fake, seconds: 300)
            #expect(fake.reads["disk"] == reads)
        }
    }

    @Test
    @MainActor
    func `the widget menu reads free disk space afresh`() async {
        let fake = FakeSensors()
        let reader = SystemStatsReader(sensors: fake.sensors)
        let monitor = SystemStatsMonitor(interval: 1000, reader: reader)
        _ = reader.sample(sources: [.disk])
        fake.disk?.available = 399_900_000_000
        let menu = await withCheckedContinuation { continuation in
            var isFirst = true
            monitor.sampleForMenu { snapshot in
                if isFirst { continuation.resume(returning: snapshot) }
                isFirst = false
            }
        }
        #expect(menu.diskAvailableBytes == 399_900_000_000)
        #expect(fake.reads["disk"] == 2)
    }

    @Test
    func `a receive counter that never moves while uploading reads as unavailable, not zero`() {
        let fake = FakeSensors()
        let reader = SystemStatsReader(sensors: fake.sensors)
        _ = reader.sample(sources: [.network])
        var snapshots: [SystemStatsSnapshot] = []
        for _ in 0..<NetworkStallDetector.samplesToStall {
            fake.advance()
            fake.network[0].sent += 20000
            snapshots.append(reader.sample(sources: [.network]))
        }
        // Until the pattern holds for a few samples, zero is still a plausible reading.
        #expect(snapshots.first?.networkDownRate == 0)
        let stalled = try? #require(snapshots.last)
        #expect(stalled?.networkDownRate == nil)
        #expect(stalled?.isNetworkDownUnavailable == true)
        #expect(stalled?.networkUpRate == 10000)
        #expect(stalled?.networkDownPeak == nil)
        #expect(stalled?.networkUpPeak == 10000)
        let description = SystemStatsFormatting.networkDescription(stalled ?? SystemStatsSnapshot())
        #expect(description == "unavailable down, 10 KB/s up")

        // One sample that moves clears it.
        fake.advance()
        fake.network[0].sent += 20000
        fake.network[0].received += 4096
        let moving = reader.sample(sources: [.network])
        #expect(moving.networkDownRate == 2048)
        #expect(!moving.isNetworkDownUnavailable)
        #expect(moving.networkDownPeak == 2048)
    }

    @Test
    func `idle chatter in one direction does not mark the other unavailable`() {
        var detector = NetworkStallDetector()
        for _ in 0..<10 {
            let stalled = detector.record(.init(received: 0, sent: 300))
            #expect(stalled == (received: false, sent: false))
        }
    }

    @Test
    func `a recreated interface with the same name is not compared with the old one`() {
        let before: [NetworkCounterSource.InterfaceCounters] = [
            .init(name: "utun3", received: 10, sent: 10, index: 20),
        ]
        let after: [NetworkCounterSource.InterfaceCounters] = [
            .init(name: "utun3", received: 9000, sent: 9000, index: 21),
        ]
        #expect(NetworkCounterSource.transferred(from: before, to: after) == .init(received: 0, sent: 0))
    }
}

@MainActor
struct SystemStatsMonitorTests {
    @Test
    func `a sample from an earlier run is not published into a new one`() {
        let fake = FakeSensors()
        let monitor = SystemStatsMonitor(interval: 1000, reader: SystemStatsReader(sensors: fake.sensors))
        monitor.sources = []
        var published: [SystemStatsSnapshot] = []
        monitor.onUpdate = { published.append($0) }

        monitor.start()
        let firstRun = monitor.currentGeneration
        monitor.stop()
        monitor.start()
        monitor.deliver(SystemStatsSnapshot(cpuUsage: 99), generation: firstRun)
        #expect(published.isEmpty)
        #expect(monitor.snapshot.cpuUsage == nil)

        monitor.deliver(SystemStatsSnapshot(cpuUsage: 12), generation: monitor.currentGeneration)
        #expect(published.map(\.cpuUsage) == [12])

        #expect(monitor.history.cpu == [12])

        monitor.stop()
        monitor.deliver(SystemStatsSnapshot(cpuUsage: 34), generation: monitor.currentGeneration)
        #expect(published.count == 1)
        // A stopped monitor offers no reading as current, and a restart starts a new trend.
        #expect(monitor.snapshot.cpuUsage == nil)
        #expect(monitor.snapshot.sampledSources.isEmpty)
        monitor.start()
        #expect(monitor.history.cpu.isEmpty)
        monitor.stop()
    }

    @Test
    func `the menu gets a full reading even when the strip samples nothing`() async throws {
        let fake = FakeSensors()
        var sensors = fake.sensors
        // Each sample reads the clock once, first. Advancing it there, on the sampling queue, puts two seconds
        // between the samples whenever they run; advancing it from the main actor raced the second one.
        sensors.uptime = {
            fake.advance()
            return fake.uptime
        }
        let monitor = SystemStatsMonitor(interval: 1000, reader: SystemStatsReader(sensors: sensors))
        let readings = try await withCheckedThrowingContinuation { continuation in
            var collected: [SystemStatsSnapshot] = []
            monitor.sampleForMenu { snapshot in
                collected.append(snapshot)
                // The first has no CPU baseline, so a second follows.
                if collected.count == 2 {
                    continuation.resume(returning: collected)
                }
            }
        }
        #expect(readings.allSatisfy { $0.sampledSources == .all })
        #expect(readings[0].cpuUsage == nil)
        #expect(readings[1].cpuUsage == 50)
        #expect(readings[1].diskTotalBytes == 1_000_000_000_000)
        // The strip's own snapshot is left alone.
        #expect(monitor.snapshot == SystemStatsSnapshot())
    }
}

@MainActor
struct SystemActivityMonitorTests {
    @Test
    func `sampling pauses while the displays sleep, the screen is locked, or the session is away`() {
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        var state = OrcaAgentMonitor.SystemState()
        let activity = SystemActivityMonitor(
            workspace: workspace,
            distributed: distributed,
            currentState: { state })
        var changes: [Bool] = []
        activity.onChange = { changes.append($0) }
        #expect(activity.isActive)

        workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        #expect(!activity.isActive)
        distributed.post(name: SystemActivityMonitor.screenLocked, object: nil)
        state.sessionLocked = true
        workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        // Awake, but still locked.
        #expect(!activity.isActive)
        distributed.post(name: SystemActivityMonitor.screenUnlocked, object: nil)
        #expect(activity.isActive)

        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        #expect(!activity.isActive)
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        #expect(activity.isActive)
        #expect(changes == [false, true, false, true])
    }

    @Test(arguments: [
        OrcaAgentMonitor.SystemState(displayAsleep: true),
        OrcaAgentMonitor.SystemState(sessionLocked: true),
        OrcaAgentMonitor.SystemState(sessionInactive: true),
    ])
    func `a start behind the lock screen, a sleeping display or another session is paused`(
        state: OrcaAgentMonitor.SystemState)
    {
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        let activity = SystemActivityMonitor(
            workspace: workspace,
            distributed: distributed,
            currentState: { state })
        #expect(!activity.isActive)
        if state.displayAsleep {
            workspace.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        } else if state.sessionLocked {
            distributed.post(name: SystemActivityMonitor.screenUnlocked, object: nil)
        } else {
            workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        }
        #expect(activity.isActive)
    }

    @Test(arguments: [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification])
    func `a wake reads the lock again, so a missed notification does not freeze or waste sampling`(
        wake: Notification.Name)
    {
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        var state = OrcaAgentMonitor.SystemState()
        let activity = SystemActivityMonitor(
            workspace: workspace,
            distributed: distributed,
            currentState: { state })
        distributed.post(name: SystemActivityMonitor.screenLocked, object: nil)
        #expect(!activity.isActive)
        // Unlocked, but the notification never came.
        workspace.post(name: wake, object: nil)
        #expect(activity.isActive)
        // Locked, but the notification never came.
        state.sessionLocked = true
        workspace.post(name: wake, object: nil)
        #expect(!activity.isActive)
    }

    @Test
    func `a sign of the user ends a lock or a session switch whose end was never reported`() {
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        var state = OrcaAgentMonitor.SystemState()
        let activity = SystemActivityMonitor(
            workspace: workspace,
            distributed: distributed,
            currentState: { state })
        var changes: [Bool] = []
        activity.onChange = { changes.append($0) }
        var signs = 0
        activity.onSignOfUser = { signs += 1 }
        func leave() {
            state = .init(sessionLocked: true, sessionInactive: true)
            distributed.post(name: SystemActivityMonitor.screenLocked, object: nil)
            workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
            #expect(!activity.isActive)
        }
        for sign in [
            { activity.noteUserPresence() },
            { workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil) },
            { workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil) },
            { distributed.post(name: SystemActivityMonitor.screenUnlocked, object: nil) },
        ] {
            leave()
            state = .init()
            sign()
            #expect(activity.isActive)
        }
        #expect(changes == [false, true, false, true, false, true, false, true])
        // Passed on once each, and never for leaving.
        #expect(signs == 4)

        // Still locked as far as macOS says: nothing resumes. And a sign of the user never pauses anything.
        leave()
        activity.noteUserPresence()
        #expect(!activity.isActive)
        state = .init()
        activity.noteUserPresence()
        #expect(activity.isActive)
        state = .init(sessionLocked: true)
        activity.noteUserPresence()
        #expect(activity.isActive)
    }
}

@MainActor
struct SystemActivityMissedWakeTests {
    @Test(arguments: [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification])
    func `a sign of the user ends a sleep whose end was never reported, once the display reads awake`(
        sleep: Notification.Name)
    {
        let workspace = NotificationCenter()
        var state = OrcaAgentMonitor.SystemState()
        var uptime: TimeInterval = 100
        let activity = SystemActivityMonitor(
            workspace: workspace,
            distributed: NotificationCenter(),
            currentState: { state },
            uptime: { uptime })
        workspace.post(name: sleep, object: nil)
        // Only just reported: the display can still read awake while it goes to sleep.
        uptime += 1
        activity.noteUserPresence()
        workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        #expect(!activity.isActive)

        state.displayAsleep = true
        uptime += 60
        activity.noteUserPresence()
        #expect(!activity.isActive)

        // Awake but locked: still nobody to draw for.
        state = .init(sessionLocked: true)
        uptime += 60
        let locked = SystemActivityMonitor(
            workspace: workspace,
            distributed: NotificationCenter(),
            currentState: { state },
            uptime: { uptime })
        workspace.post(name: sleep, object: nil)
        uptime += 60
        locked.noteUserPresence()
        #expect(!locked.isActive)

        state = .init()
        uptime += 60
        activity.noteUserPresence()
        #expect(activity.isActive)
    }

    /// A monitor with its own clock, whose delayed actions run when the test says so.
    @MainActor
    private final class Mac {
        let workspace = NotificationCenter()
        let distributed = NotificationCenter()
        var state = OrcaAgentMonitor.SystemState()
        var uptime: TimeInterval = 100
        private(set) var waiting: [(id: Int, due: TimeInterval, action: @MainActor () -> Void)] = []
        private var scheduled = 0
        private(set) lazy var activity = SystemActivityMonitor(
            workspace: self.workspace,
            distributed: self.distributed,
            currentState: { [unowned self] in self.state },
            uptime: { [unowned self] in self.uptime },
            schedule: { [unowned self] delay, action in
                self.scheduled += 1
                let id = self.scheduled
                self.waiting.append((id, self.uptime + delay, action))
                return { [weak self] in self?.waiting.removeAll { $0.id == id } }
            })

        init() {
            _ = self.activity
        }

        func report(_ name: Notification.Name) {
            self.workspace.post(name: name, object: nil)
        }

        func wait(_ seconds: TimeInterval) {
            self.uptime += seconds
            let due = self.waiting.filter { $0.due <= self.uptime }
            self.waiting.removeAll { $0.due <= self.uptime }
            due.forEach { $0.action() }
        }
    }

    @Test
    func `a wake reported within five seconds of the sleep resumes when they end`() {
        // The clock stands still while the Mac sleeps, so this can be after a night. The Mac's own wake is not
        // reported.
        let mac = Mac()
        mac.report(NSWorkspace.screensDidSleepNotification)
        mac.report(NSWorkspace.willSleepNotification)
        mac.distributed.post(name: SystemActivityMonitor.screenLocked, object: nil)
        mac.state = .init(displayAsleep: true, sessionLocked: true)
        mac.wait(3)
        // Just after the report the display can still read asleep.
        mac.report(NSWorkspace.screensDidWakeNotification)
        mac.state = .init()
        mac.distributed.post(name: SystemActivityMonitor.screenUnlocked, object: nil)
        #expect(!mac.activity.isActive)
        #expect(mac.waiting.map(\.due) == [105])
        mac.wait(2)
        #expect(mac.activity.isActive)
        #expect(mac.waiting.isEmpty)
    }

    @Test
    func `the second look happens once, and none is left while the display sleeps`() {
        let mac = Mac()
        // A sign while the display is going to sleep but still reads awake.
        mac.report(NSWorkspace.screensDidSleepNotification)
        mac.wait(1)
        mac.activity.noteUserPresence()
        mac.activity.noteUserPresence()
        #expect(mac.waiting.count == 1)
        mac.state.displayAsleep = true
        mac.wait(4)
        #expect(!mac.activity.isActive)
        #expect(mac.waiting.isEmpty)
        // Once it reads asleep there is nothing to look at again.
        mac.report(NSWorkspace.screensDidSleepNotification)
        mac.activity.noteUserPresence()
        #expect(mac.waiting.isEmpty)

        // A sleep reported anew, or a wake that is, ends the wait.
        mac.state.displayAsleep = false
        mac.activity.noteUserPresence()
        #expect(mac.waiting.count == 1)
        mac.report(NSWorkspace.willSleepNotification)
        #expect(mac.waiting.isEmpty)
        mac.activity.noteUserPresence()
        #expect(mac.waiting.count == 1)
        mac.report(NSWorkspace.screensDidWakeNotification)
        #expect(!mac.activity.isActive)
        mac.report(NSWorkspace.didWakeNotification)
        #expect(mac.activity.isActive)
        #expect(mac.waiting.isEmpty)
    }
}

struct SystemStatsAccuracyTests {
    @Test
    func `disk sizes use the decimal units Finder shows`() {
        #expect(SystemStatsFormatting.diskSize(494_384_795_648) == "494 GB")
        #expect(SystemStatsFormatting.diskSize(8_500_000_000) == "8.5 GB")
        #expect(SystemStatsFormatting.diskSize(999_600_000_000) == "1.0 TB")
        #expect(SystemStatsFormatting.diskSize(1_000_000_000_000) == "1.0 TB")
        #expect(SystemStatsFormatting.diskSize(12_000_000_000_000) == "12 TB")
        let snapshot = SystemStatsSnapshot(diskTotalBytes: 494_384_795_648, diskAvailableBytes: 143_000_000_000)
        let lines = SystemStatsFormatting.detailLines(for: snapshot, unit: .celsius)
        #expect(lines.contains("Disk: 143 GB free of 494 GB"))
    }

    @Test
    func `the network line waits for both directions and names an unavailable one`() {
        #expect(SystemStatsFormatting.networkDescription(SystemStatsSnapshot()) == nil)
        #expect(SystemStatsFormatting.networkDescription(SystemStatsSnapshot(networkUpRate: 2048)) == nil)
        let both = SystemStatsSnapshot(networkDownRate: 0, networkUpRate: 2048)
        #expect(SystemStatsFormatting.networkDescription(both) == "0 KB/s down, 2 KB/s up")
        let stuck = SystemStatsSnapshot(networkUpRate: 2048, isNetworkDownUnavailable: true)
        #expect(SystemStatsFormatting.networkDescription(stuck) == "unavailable down, 2 KB/s up")
    }
}

@MainActor
struct SystemStatsMenuRefreshTests {
    private static func titles(_ menu: NSMenu) -> [String] {
        menu.items.map(\.title)
    }

    private static func submenu(_ menu: NSMenu, _ title: String) -> [String] {
        menu.items.first { $0.title == title }?.submenu?.items.map(\.title) ?? []
    }

    @Test
    func `network peaks follow the current rates and refresh independently`() {
        let menu = SystemStatsMenu.make(snapshot: SystemStatsSnapshot(), processes: [])
        #expect(Self.titles(menu).contains("Peak (last 60 s)\t↓ measuring…  ↑ measuring…"))
        var snapshot = SystemStatsSnapshot(networkDownRate: 0, networkUpRate: 1024)
        snapshot.networkDownPeak = 4096
        snapshot.networkUpPeak = 2048
        SystemStatsMenu.update(menu, snapshot: snapshot)
        #expect(Self.titles(menu).contains("Network\t↓ 0 KB/s  ↑ 1 KB/s"))
        #expect(Self.titles(menu).contains("Peak (last 60 s)\t↓ 4 KB/s  ↑ 2 KB/s"))
        snapshot.networkDownRate = nil
        snapshot.networkDownPeak = nil
        snapshot.isNetworkDownUnavailable = true
        SystemStatsMenu.update(menu, snapshot: snapshot)
        #expect(Self.titles(menu).contains("Peak (last 60 s)\t↓ unavailable  ↑ 2 KB/s"))
    }

    @Test
    func `readings the strip did not take say measuring and are filled in while the menu is open`() {
        let partial = SystemStatsSnapshot(cpuUsage: 30, sampledSources: [.cpu])
        let menu = SystemStatsMenu.make(snapshot: partial, processes: [], unit: .celsius)
        let before = Self.titles(menu)
        #expect(before.contains("CPU\t30%"))
        #expect(before.contains("GPU\tmeasuring…"))
        #expect(before.contains("Temperature\tmeasuring…"))
        #expect(before.contains("Network\t↓ measuring…  ↑ measuring…"))
        #expect(before.contains("Disk free\tmeasuring…"))

        let full = SystemStatsSnapshot(
            cpuUsage: 31,
            memoryUsedBytes: 12 * 1_073_741_824,
            memoryTotalBytes: 24 * 1_073_741_824,
            temperature: 50,
            gpuUsage: 12,
            networkDownRate: 1024,
            networkUpRate: 2048,
            diskTotalBytes: 1_000_000_000_000,
            diskAvailableBytes: 400_000_000_000,
            uptime: 7200)
        SystemStatsMenu.update(menu, snapshot: full, unit: .celsius)
        let after = Self.titles(menu)
        #expect(after.contains("CPU\t31%"))
        #expect(after.contains("GPU\t12%"))
        #expect(after.contains("Temperature\t50°C"))
        #expect(after.contains("Network\t↓ 1 KB/s  ↑ 2 KB/s"))
        #expect(after.contains("Disk free\t400 GB of 1.0 TB"))
        #expect(!after.contains { $0.contains("measuring") })
        // The readings stay under their header, and nothing else moves.
        #expect(after.firstIndex(of: "System").map { after[$0 + 1] } == "CPU\t31%")
        #expect(after.filter { !$0.contains("\t") } == before.filter { !$0.contains("\t") })
        #expect(Self.submenu(menu, "More Readings").contains("Uptime\t2 hr"))
    }

    @Test
    func `the process lists load in the background and say so when they cannot`() {
        let menu = SystemStatsMenu.make(snapshot: SystemStatsSnapshot(), unit: .celsius)
        #expect(Self.submenu(menu, "Top Processes by CPU") == ["Loading…"])
        #expect(Self.submenu(menu, "Top Processes by Memory") == ["Loading…"])

        SystemStatsMenu.update(menu, processes: .unavailable)
        #expect(Self.submenu(menu, "Top Processes by CPU") == ["Unavailable"])

        SystemStatsMenu.update(menu, processes: .init(processes: [
            SystemProcessUsage(name: "fixture-busy", cpuPercent: 40, memoryBytes: 200 * 1_048_576),
        ]))
        #expect(Self.submenu(menu, "Top Processes by CPU") == ["fixture-busy\t40.0%"])
        #expect(Self.submenu(menu, "Top Processes by Memory") == ["fixture-busy\t200 MB"])
    }

    @Test
    func `an open menu drops event titles when the calendar goes away`() {
        let now = Date(timeIntervalSince1970: 1_781_000_000)
        let event = DockCalendarEvent(
            title: "Fixture review",
            start: now.addingTimeInterval(600),
            end: now.addingTimeInterval(1200))
        let menu = SystemStatsMenu.make(
            snapshot: SystemStatsSnapshot(),
            processes: [],
            unit: .celsius,
            calendar: DockCalendarSnapshot(access: .granted, events: [event]),
            now: now)
        #expect(Self.titles(menu).contains { $0.hasPrefix("Fixture review\t") })

        SystemStatsMenu.update(menu, calendar: DockCalendarSnapshot(access: .denied), now: now)
        #expect(!Self.titles(menu).contains { $0.hasPrefix("Fixture review") })
        #expect(Self.titles(menu).first == "Calendar")
        #expect(Self.titles(menu).contains("Calendar access is off"))

        SystemStatsMenu.update(menu, calendar: nil, now: now)
        #expect(!Self.titles(menu).contains("Calendar"))
        #expect(Self.titles(menu).first == "System")
    }
}

struct DockCalendarAccuracyTests {
    private static let locale = Locale(identifier: "en_US")

    private static func date(_ text: String) throws -> Date {
        try #require(ISO8601DateFormatter().date(from: text))
    }

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    @Test
    func `declined invitations and cancelled events are left out`() {
        #expect(DockCalendarSource.isShown(status: .confirmed, myStatus: nil))
        #expect(DockCalendarSource.isShown(status: .none, myStatus: .accepted))
        #expect(DockCalendarSource.isShown(status: .tentative, myStatus: .pending))
        #expect(!DockCalendarSource.isShown(status: .confirmed, myStatus: .declined))
        #expect(!DockCalendarSource.isShown(status: .canceled, myStatus: nil))
    }

    @Test
    func `the more count includes an event that began yesterday and leaves out the featured one`() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let overnight = try DockCalendarEvent(
            title: "Overnight", start: Self.date("2026-06-09T23:30:00Z"), end: Self.date("2026-06-10T01:30:00Z"))
        let morning = try DockCalendarEvent(
            title: "Morning", start: Self.date("2026-06-10T09:00:00Z"), end: Self.date("2026-06-10T10:00:00Z"))
        let tomorrow = try DockCalendarEvent(
            title: "Tomorrow", start: Self.date("2026-06-11T09:00:00Z"), end: Self.date("2026-06-11T10:00:00Z"))
        let snapshot = DockCalendarSnapshot(access: .granted, events: [overnight, morning, tomorrow])
        let now = try Self.date("2026-06-10T00:30:00Z")
        let featured = try #require(snapshot.nextEvent(now: now))
        #expect(featured == overnight)
        #expect(snapshot.otherEventsTodayCount(besides: featured, now: now, calendar: Self.calendar(utc)) == 1)
        // Once it is over, the morning event is featured and nothing else is left today.
        let later = try Self.date("2026-06-10T02:00:00Z")
        #expect(snapshot.otherEventsTodayCount(besides: morning, now: later, calendar: Self.calendar(utc)) == 0)
    }

    @Test
    func `a range that ends on a later day names that day`() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let overnight = try DockCalendarEvent(
            title: "Overnight", start: Self.date("2026-06-09T23:30:00Z"), end: Self.date("2026-06-10T01:30:00Z"))
        let range = DockCalendarFormatting.timeRange(for: overnight, locale: Self.locale, timeZone: utc)
        #expect(Self.plain(range) == "11:30 PM – Wed 1:30 AM")

        // Ending exactly at midnight is still the same evening.
        let late = try DockCalendarEvent(
            title: "Late", start: Self.date("2026-06-09T23:00:00Z"), end: Self.date("2026-06-10T00:00:00Z"))
        #expect(!DockCalendarFormatting.timeRange(for: late, locale: Self.locale, timeZone: utc).contains("Wed"))
    }

    @Test
    func `a range across the spring clock change shows both zones`() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let event = try DockCalendarEvent(
            title: "Fixture", start: Self.date("2026-03-08T06:30:00Z"), end: Self.date("2026-03-08T07:30:00Z"))
        let range = Self.plain(DockCalendarFormatting.timeRange(for: event, locale: Self.locale, timeZone: zone))
        #expect(range == "1:30 AM EST – 3:30 AM EDT")
    }

    private static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{2009}", with: " ")
    }
}

@MainActor
struct DockCalendarTimeChangeTests {
    @Test
    func `a time zone change reads the events again`() {
        let center = NotificationCenter()
        var reads = 0
        let source = DockCalendarSource(
            access: { .granted },
            events: { _ in
                reads += 1
                return [DockCalendarEvent(
                    title: "Fixture \(reads)",
                    start: Date().addingTimeInterval(600),
                    end: Date().addingTimeInterval(1200))]
            },
            requestAccess: { _ in },
            changeNotificationObject: nil)
        let monitor = DockCalendarMonitor(source: source, notificationCenter: center)
        monitor.start()
        #expect(reads == 1)
        center.post(name: .NSSystemClockDidChange, object: nil)
        center.post(name: .NSCalendarDayChanged, object: nil)
        #expect(reads == 3)
        #expect(monitor.snapshot.events.first?.title == "Fixture 3")
        monitor.stop()
        center.post(name: .NSSystemClockDidChange, object: nil)
        #expect(reads == 3)
    }
}

@MainActor
struct DockWidgetsDescriptionTests {
    private static func view(kinds: [DockWidgetKind]) -> DockWidgetsContentView {
        let view = DockWidgetsContentView(frame: .zero)
        view.temperatureUnit = .fahrenheit
        view.snapshot = SystemStatsSnapshot(
            cpuUsage: 40,
            memoryUsedBytes: 12 * 1_073_741_824,
            memoryTotalBytes: 24 * 1_073_741_824,
            memoryPressure: .warning,
            temperature: 70,
            networkDownRate: 0,
            networkUpRate: 2048,
            diskTotalBytes: 1_000_000_000_000,
            diskAvailableBytes: 400_000_000_000)
        view.kinds = kinds
        return view
    }

    @Test
    func `the accessible text follows the widgets on screen in their order`() throws {
        let view = Self.view(kinds: [.temperature, .cpu, .clock])
        let value = try #require(view.accessibilityValue() as? String)
        let lines = value.split(separator: "\n").map(String.init)
        #expect(lines.count == 3)
        #expect(lines[0] == "Temperature: 158°F hottest")
        #expect(lines[1] == "CPU: 40%")
        #expect(lines[2].hasPrefix("Time: "))
        // Widgets that are off or did not fit are not described.
        #expect(!value.contains("Network"))
        #expect(!value.contains("Memory"))
        #expect(!value.contains("Disk"))
    }

    @Test
    func `the tooltip is shorter than the accessible text and not read as help`() throws {
        let view = Self.view(kinds: [.memory, .disk, .clock])
        let value = try #require(view.accessibilityValue() as? String)
        let tooltip = try #require(view.toolTip)
        #expect(value.contains("Memory: 50% used, pressure elevated"))
        #expect(value.contains("Disk: 60% used, 400 GB free of 1.0 TB"))
        #expect(tooltip == "Memory: 50%\nDisk: 400 GB free")
        #expect(tooltip.count < value.count)
        #expect(view.accessibilityHelp() == "Click for details")
    }

    @Test
    func `the calendar line says how many more events are left today`() throws {
        let view = Self.view(kinds: [.calendar])
        let now = Date()
        view.now = { now }
        view.calendar = DockCalendarSnapshot(access: .granted, events: [
            DockCalendarEvent(
                title: "Fixture one", start: now.addingTimeInterval(60), end: now.addingTimeInterval(120)),
            DockCalendarEvent(
                title: "Fixture two", start: now.addingTimeInterval(180), end: now.addingTimeInterval(240)),
        ])
        let value = try #require(view.accessibilityValue() as? String)
        #expect(value.contains("Fixture one"))
        // Near midnight the second event may fall on tomorrow, where it does not count.
        let sameDay = Calendar.current.isDate(now.addingTimeInterval(180), inSameDayAs: now)
        #expect(value.contains(", 1 more today") == sameDay)
        #expect(!value.contains("+1 more today"))
        #expect(!value.contains("+1,"))
    }
}
