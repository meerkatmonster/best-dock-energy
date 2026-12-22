import AppKit
import Darwin
import Foundation
import IOKit

/// Samples the readers the visible widgets need on a background queue and delivers snapshots on the main actor.
///
/// Every start begins a new run: the reader drops the previous run's baselines, so the first rates after a pause
/// never average over it, and a sample still in flight from the previous run is discarded on delivery.
@MainActor
public final class SystemStatsMonitor {
    public private(set) var snapshot = SystemStatsSnapshot()
    /// Recent readings, for widgets that draw a trend.
    public private(set) var history = SystemStatsHistory()
    public var onUpdate: ((SystemStatsSnapshot) -> Void)?

    /// The readers each sample runs. Changing it takes effect from the next sample.
    public var sources: SystemStatsSources = .all {
        didSet {
            guard self.sources != oldValue, let timer = self.timer else { return }
            self.installHandler(on: timer)
        }
    }

    /// Whether the user has the temperature switched on. While false, nothing touches the sensors, the widget
    /// menu's full reading included.
    public var readsTemperature = true

    private let reader: SystemStatsReader
    private let queue = DispatchQueue(label: "TokenBarDock.SystemStats", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let interval: TimeInterval
    /// Bumped by every start and stop; a delivery from another run is dropped.
    private var generation = 0

    public init(interval: TimeInterval = 2) {
        self.interval = max(0.5, interval)
        self.reader = SystemStatsReader(maximumRateInterval: max(10, self.interval * 3))
    }

    init(interval: TimeInterval = 2, reader: SystemStatsReader) {
        self.interval = max(0.5, interval)
        self.reader = reader
    }

    public var isRunning: Bool {
        self.timer != nil
    }

    public func start() {
        guard self.timer == nil else { return }
        self.generation &+= 1
        // A trend line drawn across a pause would join readings minutes apart.
        self.history = SystemStatsHistory()
        let timer = DispatchSource.makeTimerSource(queue: self.queue)
        timer.schedule(deadline: .now(), repeating: self.interval, leeway: .milliseconds(250))
        self.installHandler(on: timer)
        timer.resume()
        self.timer = timer
    }

    /// Stops sampling. ``snapshot`` then holds no readings, so nothing measured before the pause is shown as
    /// current; the panel keeps drawing what it last received until sampling resumes.
    public func stop() {
        guard let timer = self.timer else { return }
        self.generation &+= 1
        timer.cancel()
        self.timer = nil
        self.snapshot = SystemStatsSnapshot(sampledSources: [])
    }

    /// Takes a full reading now for the widget menu, which shows every reading whatever the strip shows.
    ///
    /// A rate needs two readings, so when the first finds no recent baseline for one, a second follows a second
    /// later. `completion` runs on the main actor once per reading. Nothing here touches ``snapshot`` or the
    /// history, which follow the strip's own cadence.
    public func sampleForMenu(_ completion: @escaping @MainActor (SystemStatsSnapshot) -> Void) {
        let generation = self.generation
        let deliver: @Sendable (SystemStatsSnapshot) -> Void = { snapshot in
            Task { @MainActor in completion(snapshot) }
        }
        let reader = self.reader
        let queue = self.queue
        let all = SystemStatsSources.all
        let sources = self.readsTemperature ? all : all.subtracting([.temperature, .batteryTemperature])
        queue.async {
            let first = reader.sample(sources: sources, generation: generation, readsDiskAfresh: true)
            deliver(first)
            guard first.needsSecondReading else { return }
            queue.asyncAfter(deadline: .now() + 1) {
                deliver(reader.sample(sources: sources, generation: generation))
            }
        }
    }

    /// Accepts a sample only from the current run.
    func deliver(_ snapshot: SystemStatsSnapshot, generation: Int) {
        guard self.timer != nil, generation == self.generation else { return }
        self.snapshot = snapshot
        self.history.append(snapshot)
        self.onUpdate?(snapshot)
    }

    var currentGeneration: Int {
        self.generation
    }

    private func installHandler(on timer: DispatchSourceTimer) {
        timer.setEventHandler(handler: Self.makeSampler(
            reader: self.reader,
            sources: self.sources,
            generation: self.generation)
        { [weak self] snapshot, generation in
            Task { @MainActor [weak self] in
                self?.deliver(snapshot, generation: generation)
            }
        })
    }

    /// Builds the timer's handler outside the main actor, since it runs on the sampling queue.
    private nonisolated static func makeSampler(
        reader: SystemStatsReader,
        sources: SystemStatsSources,
        generation: Int,
        deliver: @escaping @Sendable (SystemStatsSnapshot, Int) -> Void)
        -> @Sendable () -> Void
    {
        { deliver(reader.sample(sources: sources, generation: generation), generation) }
    }
}

extension SystemStatsSnapshot {
    /// True when a rate this full reading asked for is still waiting for a baseline.
    var needsSecondReading: Bool {
        (self.sampledSources.contains(.cpu) && self.cpuUsage == nil)
            || (self.sampledSources.contains(.network) && self.networkDownRate == nil
                && !self.isNetworkDownUnavailable && self.networkUpRate == nil && !self.isNetworkUpUnavailable)
    }
}

/// Whether anyone can see the screen: false while the displays sleep, the screen is locked, or another user has
/// the console. Sampling for the Dock pauses meanwhile.
@MainActor
public final class SystemActivityMonitor {
    public private(set) var isActive: Bool
    public var onChange: ((Bool) -> Void)?
    /// Called at each sign that the user may be back, whatever this monitor made of it, for others that keep a lock
    /// state of their own.
    public var onSignOfUser: (() -> Void)?

    private let currentState: () -> OrcaAgentMonitor.SystemState
    private let uptime: () -> TimeInterval
    /// Runs an action after a delay; what it returns cancels it.
    private let schedule: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> @MainActor () -> Void
    /// Set while a sign of the user that came too soon after a sleep waits to be looked at once more.
    private var cancelSecondLook: (@MainActor () -> Void)?
    /// When the displays or the Mac were last reported going to sleep, on a clock that stops while the Mac sleeps.
    private var sleepReported: TimeInterval?
    /// The displays' own state can lag this far behind the report that it changed.
    static let displayStateLag: TimeInterval = 5
    private var screensAsleep: Bool
    private var systemAsleep = false
    private var screenLocked: Bool
    private var sessionInactive: Bool
    /// Written only in init; removing observers is thread-safe.
    private nonisolated(unsafe) var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    /// Posted to the distributed center when the screen locks and unlocks; there are no public constants.
    static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    static let screenUnlocked = Notification.Name("com.apple.screenIsUnlocked")

    public convenience init() {
        self.init(
            workspace: NSWorkspace.shared.notificationCenter,
            distributed: DistributedNotificationCenter.default(),
            currentState: { .live() })
    }

    private enum Event: Sendable {
        case screensSlept, screensWoke, systemSlept, systemWoke, sessionResigned, sessionActivated
        case screenLocked, screenUnlocked, spaceChanged
    }

    /// - Parameter currentState: The system's state now. Notifications report changes only, so it is read at the
    ///   start, the lock and session again after each wake, and all of it at each sign of the user
    ///   (``noteUserPresence()``) in case the notification for one was missed.
    init(
        workspace: NotificationCenter,
        distributed: NotificationCenter,
        currentState: @escaping () -> OrcaAgentMonitor.SystemState,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        schedule: @escaping @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> @MainActor () -> Void =
            OrcaAgentMonitor.Environment.scheduleOnMain)
    {
        self.currentState = currentState
        self.uptime = uptime
        self.schedule = schedule
        let state = currentState()
        self.screensAsleep = state.displayAsleep
        self.screenLocked = state.sessionLocked
        self.sessionInactive = state.sessionInactive
        self.isActive = !state.displayAsleep && !state.sessionLocked && !state.sessionInactive
        let workspaceEvents: [(Notification.Name, Event)] = [
            (NSWorkspace.screensDidSleepNotification, .screensSlept),
            (NSWorkspace.screensDidWakeNotification, .screensWoke),
            (NSWorkspace.willSleepNotification, .systemSlept),
            (NSWorkspace.didWakeNotification, .systemWoke),
            (NSWorkspace.sessionDidResignActiveNotification, .sessionResigned),
            (NSWorkspace.sessionDidBecomeActiveNotification, .sessionActivated),
            (NSWorkspace.activeSpaceDidChangeNotification, .spaceChanged),
        ]
        let distributedEvents: [(Notification.Name, Event)] = [
            (Self.screenLocked, .screenLocked),
            (Self.screenUnlocked, .screenUnlocked),
        ]
        for (center, events) in [(workspace, workspaceEvents), (distributed, distributedEvents)] {
            for (name, event) in events {
                // Both centers post on the main thread; `.main` keeps the delivery there regardless.
                let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handle(event)
                    }
                }
                self.observers.append((center, token))
            }
        }
    }

    private func handle(_ event: Event) {
        switch event {
        case .screensSlept:
            self.screensAsleep = true
            self.noteSleepReport()
        case .screensWoke:
            self.screensAsleep = false
            self.readSession()
            // The Mac's own wake may not have been reported.
            self.clearMissedReturn()
        case .systemSlept:
            self.systemAsleep = true
            self.noteSleepReport()
        case .systemWoke:
            self.systemAsleep = false
            self.readSession()
        case .sessionResigned: self.sessionInactive = true
        case .sessionActivated:
            self.sessionInactive = false
            self.clearMissedReturn()
        case .screenLocked: self.screenLocked = true
        case .screenUnlocked:
            self.screenLocked = false
            self.clearMissedReturn()
        case .spaceChanged: self.clearMissedReturn()
        }
        self.update()
        switch event {
        case .screensWoke, .systemWoke, .sessionActivated, .screenUnlocked, .spaceChanged: self.onSignOfUser?()
        case .screensSlept, .systemSlept, .sessionResigned, .screenLocked: break
        }
    }

    private func noteSleepReport() {
        self.sleepReported = self.uptime()
        self.dropSecondLook()
    }

    private func dropSecondLook() {
        self.cancelSecondLook?()
        self.cancelSecondLook = nil
    }

    /// Not the displays' state: around a wake it can still read asleep after the notification that they woke.
    private func readSession() {
        let state = self.currentState()
        self.screenLocked = state.sessionLocked
        self.sessionInactive = state.sessionInactive
    }

    /// The user is here: a panel was shown or clicked, or came into view. Undoes a lock, a session switch or a sleep
    /// whose end was never reported, so the panels do not stay paused in front of the user.
    public func noteUserPresence() {
        self.clearMissedReturn()
        self.update()
        self.onSignOfUser?()
    }

    /// Reads the state again, but only to clear it: a reading that lags behind must not pause anything.
    private func clearMissedReturn() {
        guard self.screenLocked || self.sessionInactive || self.screensAsleep || self.systemAsleep else { return }
        let state = self.currentState()
        self.screenLocked = self.screenLocked && state.sessionLocked
        self.sessionInactive = self.sessionInactive && state.sessionInactive
        guard self.screensAsleep || self.systemAsleep else { return }
        // A display just reported asleep can still read awake. Believing it would sample until the next wake. The clock
        // stands still while the Mac sleeps, so this can also be hours later: the sign is looked at once more.
        let elapsed = self.sleepReported.map { self.uptime() - $0 } ?? .infinity
        if elapsed >= Self.displayStateLag {
            self.clearMissedWake(state)
        } else if self.cancelSecondLook == nil, !state.displayAsleep || !self.screensAsleep {
            self.cancelSecondLook = self.schedule(Self.displayStateLag - elapsed) { [weak self] in
                guard let self else { return }
                self.cancelSecondLook = nil
                self.clearMissedWake(self.currentState())
                self.update()
            }
        }
    }

    private func clearMissedWake(_ state: OrcaAgentMonitor.SystemState) {
        guard !state.displayAsleep else { return }
        self.screensAsleep = false
        self.systemAsleep = false
    }

    deinit {
        for observer in self.observers {
            observer.center.removeObserver(observer.token)
        }
    }

    private func update() {
        if !self.screensAsleep, !self.systemAsleep { self.dropSecondLook() }
        let active = !self.screensAsleep && !self.systemAsleep && !self.screenLocked && !self.sessionInactive
        guard active != self.isActive else { return }
        self.isActive = active
        self.onChange?(active)
    }
}

/// The host port, acquired once for the process.
///
/// Every `mach_host_self()` call adds a user reference to the host send right, and nothing here would
/// release it; calling it per sample leaked a reference several times every two seconds. Readers use
/// this one right instead, which lives as long as the process.
enum MachHost {
    static let port: mach_port_t = mach_host_self()
}

/// Reads the kernel counters and sensors. Confined to the monitor's serial queue.
final class SystemStatsReader: @unchecked Sendable {
    /// Where readings come from: the system in the app, stand-ins in tests.
    struct Sensors {
        var cpuTicks: () -> CPUTicks?
        var memory: () -> (app: UInt64, wired: UInt64, compressed: UInt64)?
        var memoryPressure: () -> SystemMemoryPressure
        var swapUsed: () -> UInt64?
        /// The chip's sensors, and the battery's when asked for.
        var thermal: (_ includingBattery: Bool) -> ThermalSensors.Reading
        var thermalState: () -> ProcessInfo.ThermalState
        var gpu: () -> Double?
        var network: () -> [NetworkCounterSource.InterfaceCounters]?
        var battery: () -> SystemBatteryStatus?
        var charger: () -> Int? = { nil }
        var disk: () -> (total: UInt64, available: UInt64)?
        /// Nil, unknown, has the full figure read at every check.
        var freeDisk: () -> UInt64? = { nil }
        var volume: () -> (volume: Double, isMuted: Bool)?
        var uptime: () -> TimeInterval

        static func live() -> Sensors {
            // Opening the HID sensors costs something, so a strip that never shows a temperature never does.
            let thermal = LazyThermalSensors()
            return Sensors(
                cpuTicks: SystemStatsReader.readCPUTicks,
                memory: SystemStatsReader.readMemory,
                memoryPressure: SystemStatsReader.readMemoryPressure,
                swapUsed: SystemStatsReader.readSwapUsed,
                thermal: { thermal.read(includingBattery: $0) },
                thermalState: { ProcessInfo.processInfo.thermalState },
                gpu: GPUUsageSource.read,
                network: NetworkCounterSource.read,
                battery: BatterySource.read,
                charger: BatterySource.readChargerWatts,
                disk: DiskSource.read,
                freeDisk: DiskSource.readFree,
                volume: OutputVolumeSource.read,
                uptime: { ProcessInfo.processInfo.systemUptime })
        }
    }

    private let sensors: Sensors
    /// A rate over a longer interval than this is an average over a pause (a sleep, a stall), not a reading.
    private let maximumRateInterval: TimeInterval
    private var generation: Int?
    private var previousTicks: (ticks: CPUTicks, time: TimeInterval)?
    private var previousNetwork: (interfaces: [NetworkCounterSource.InterfaceCounters], time: TimeInterval)?
    private var networkStall = NetworkStallDetector()
    private var downPeak = NetworkRatePeak()
    private var upPeak = NetworkRatePeak()
    private var disk: DiskReading?

    private struct DiskReading {
        var space: (total: UInt64, available: UInt64)?
        /// Free blocks at the time, and when they were last compared.
        var free: UInt64?
        var checkedAt: TimeInterval
        var time: TimeInterval
    }

    /// Free disk space moves slowly and is by far the costliest reading. Every `diskCheckInterval` the free blocks,
    /// which cost nothing, say whether it is worth taking again; it is after `diskRefreshInterval` in any case.
    static let diskCheckInterval: TimeInterval = 30
    static let diskRefreshInterval: TimeInterval = 600
    static let diskChange: UInt64 = 500_000_000

    init(sensors: Sensors = .live(), maximumRateInterval: TimeInterval = 10) {
        self.sensors = sensors
        self.maximumRateInterval = maximumRateInterval
    }

    struct CPUTicks {
        var user: UInt64
        var system: UInt64
        var idle: UInt64
        var nice: UInt64
    }

    /// Reads `sources`. A new `generation` starts afresh: no baseline or cached reading from an earlier run is
    /// used, so nothing measured before a pause is published after it.
    func sample(
        sources: SystemStatsSources = .all,
        generation: Int = 0,
        readsDiskAfresh: Bool = false) -> SystemStatsSnapshot
    {
        if generation != self.generation {
            self.generation = generation
            self.previousTicks = nil
            self.resetNetwork()
            self.disk = nil
        }
        let now = self.sensors.uptime()
        var snapshot = SystemStatsSnapshot(memoryTotalBytes: ProcessInfo.processInfo.physicalMemory)
        snapshot.uptime = now
        snapshot.sampledSources = sources
        snapshot.thermalState = self.sensors.thermalState()

        if sources.contains(.cpu), let ticks = self.sensors.cpuTicks() {
            if let previous = self.previousTicks, self.isRateInterval(now - previous.time),
               let usage = Self.usage(from: previous.ticks, to: ticks)
            {
                snapshot.cpuUsage = usage.total
                snapshot.cpuUser = usage.user
                snapshot.cpuSystem = usage.system
            }
            self.previousTicks = (ticks, now)
        }

        if sources.contains(.memory) {
            if let memory = self.sensors.memory() {
                snapshot.memoryAppBytes = memory.app
                snapshot.memoryWiredBytes = memory.wired
                snapshot.memoryCompressedBytes = memory.compressed
                snapshot.memoryUsedBytes = memory.app + memory.wired + memory.compressed
            }
            snapshot.memoryPressure = self.sensors.memoryPressure()
            snapshot.swapUsedBytes = self.sensors.swapUsed()
        }

        if sources.contains(.temperature) {
            let thermal = self.sensors.thermal(sources.contains(.batteryTemperature))
            snapshot.temperature = thermal.hottestDie
            snapshot.averageTemperature = thermal.averageDie
            snapshot.batteryTemperature = thermal.battery
        }

        if sources.contains(.gpu) {
            snapshot.gpuUsage = self.sensors.gpu()
        }
        if sources.contains(.network) {
            self.sampleNetwork(into: &snapshot, at: now)
        }
        if sources.contains(.battery) {
            snapshot.battery = self.sensors.battery()
            if sources.contains(.charger), snapshot.battery?.isPluggedIn == true {
                snapshot.chargerWatts = self.sensors.charger()
            }
        }
        if sources.contains(.disk) {
            if readsDiskAfresh || self.needsDiskReading(at: now) {
                let free = self.sensors.freeDisk()
                self.disk = DiskReading(space: self.sensors.disk(), free: free, checkedAt: now, time: now)
            }
            snapshot.diskTotalBytes = self.disk?.space?.total
            snapshot.diskAvailableBytes = self.disk?.space?.available
        }
        if sources.contains(.volume), let output = self.sensors.volume() {
            snapshot.outputVolume = output.volume
            snapshot.isOutputMuted = output.isMuted
        }
        return snapshot
    }

    private func needsDiskReading(at now: TimeInterval) -> Bool {
        guard let disk = self.disk, now >= disk.time, now - disk.time < Self.diskRefreshInterval else { return true }
        guard now - disk.checkedAt >= Self.diskCheckInterval else { return false }
        self.disk?.checkedAt = now
        guard let space = disk.space, let before = disk.free, let free = self.sensors.freeDisk() else { return true }
        if max(free, before) - min(free, before) >= Self.diskChange { return true }
        /// The space macOS could reclaim can shrink without the free blocks moving. While they alone would give
        /// another warning colour, or nearly, only the full figure can tell, so a warning never appears late. One that
        /// shows can stay until the next full figure when only the reclaimable space grew.
        func level(_ available: UInt64) -> DockUsageLevel {
            SystemStatsSnapshot(diskTotalBytes: space.total, diskAvailableBytes: available).diskLevel
        }
        return level(free - min(free, space.total / 100)) != level(space.available)
    }

    private func resetNetwork() {
        self.previousNetwork = nil
        self.networkStall = NetworkStallDetector()
        self.downPeak = NetworkRatePeak()
        self.upPeak = NetworkRatePeak()
    }

    private func sampleNetwork(into snapshot: inout SystemStatsSnapshot, at now: TimeInterval) {
        guard let interfaces = self.sensors.network() else {
            self.resetNetwork()
            return
        }
        defer { self.previousNetwork = (interfaces, now) }
        guard let previous = self.previousNetwork, self.isRateInterval(now - previous.time) else {
            self.resetNetwork()
            return
        }
        let interval = now - previous.time
        let moved = NetworkCounterSource.transferred(from: previous.interfaces, to: interfaces)
        let stalled = self.networkStall.record(moved)
        if stalled.received {
            snapshot.isNetworkDownUnavailable = true
        } else {
            snapshot.networkDownRate = NetworkCounterSource.rate(bytes: moved.received, interval: interval)
        }
        if stalled.sent {
            snapshot.isNetworkUpUnavailable = true
        } else {
            snapshot.networkUpRate = NetworkCounterSource.rate(bytes: moved.sent, interval: interval)
        }
        snapshot.networkDownPeak = self.downPeak.record(snapshot.networkDownRate, at: now)
        snapshot.networkUpPeak = self.upPeak.record(snapshot.networkUpRate, at: now)
    }

    private func isRateInterval(_ interval: TimeInterval) -> Bool {
        interval > 0 && interval <= self.maximumRateInterval
    }

    // MARK: - CPU

    static func usage(from previous: CPUTicks, to current: CPUTicks) -> (total: Double, user: Double, system: Double)? {
        // Counters are 32-bit in the kernel and wrap; a wrapped interval is skipped rather than misread.
        guard current.user >= previous.user, current.system >= previous.system,
              current.idle >= previous.idle, current.nice >= previous.nice
        else { return nil }
        let user = Double(current.user - previous.user) + Double(current.nice - previous.nice)
        let system = Double(current.system - previous.system)
        let idle = Double(current.idle - previous.idle)
        let total = user + system + idle
        guard total > 0 else { return nil }
        return ((user + system) / total * 100, user / total * 100, system / total * 100)
    }

    static func readCPUTicks() -> CPUTicks? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(MachHost.port, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        // cpu_ticks is indexed by CPU_STATE_USER, _SYSTEM, _IDLE, _NICE.
        return CPUTicks(
            user: UInt64(info.cpu_ticks.0),
            system: UInt64(info.cpu_ticks.1),
            idle: UInt64(info.cpu_ticks.2),
            nice: UInt64(info.cpu_ticks.3))
    }

    // MARK: - Memory

    /// Activity Monitor's "Memory Used": app memory + wired + compressed.
    static func readMemory() -> (app: UInt64, wired: UInt64, compressed: UInt64)? {
        var statistics = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(MachHost.port, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        var pageSize: vm_size_t = 0
        guard host_page_size(MachHost.port, &pageSize) == KERN_SUCCESS else { return nil }
        let page = UInt64(pageSize)
        let internalPages = UInt64(statistics.internal_page_count)
        let purgeablePages = UInt64(statistics.purgeable_count)
        return (
            app: (internalPages > purgeablePages ? internalPages - purgeablePages : 0) * page,
            wired: UInt64(statistics.wire_count) * page,
            compressed: UInt64(statistics.compressor_page_count) * page)
    }

    /// Bytes of memory currently pushed out to swap files on disk.
    static func readSwapUsed() -> UInt64? {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        guard sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 else { return nil }
        return usage.xsu_used
    }

    static func readMemoryPressure() -> SystemMemoryPressure {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return .normal
        }
        return SystemMemoryPressure(kernelLevel: level)
    }
}

/// Opens the thermal sensors on first use.
private final class LazyThermalSensors {
    private lazy var sensors = ThermalSensors()

    func read(includingBattery: Bool) -> ThermalSensors.Reading {
        self.sensors.read(includingBattery: includingBattery)
    }
}

/// Spots a network counter that has stopped counting: traffic keeps moving one way while the other direction
/// reads exactly zero for several samples in a row. Real traffic always flows both ways (a download is
/// acknowledged, an upload answered), so that pattern is a driver that does not count, and its zero is unknown,
/// not idle. One sample that moves clears it.
struct NetworkStallDetector {
    /// Consecutive one-sided samples before a direction counts as stalled.
    static let samplesToStall = 3
    /// Traffic in the other direction must be at least this large to count; idle chatter such as a multicast
    /// announcement can go unanswered.
    static let minimumOtherDirectionBytes: UInt64 = 4096

    private var receivedQuiet = 0
    private var sentQuiet = 0

    mutating func record(_ moved: NetworkCounterSource.Counters) -> (received: Bool, sent: Bool) {
        self.receivedQuiet = Self.next(self.receivedQuiet, quiet: moved.received, other: moved.sent)
        self.sentQuiet = Self.next(self.sentQuiet, quiet: moved.sent, other: moved.received)
        return (self.receivedQuiet >= Self.samplesToStall, self.sentQuiet >= Self.samplesToStall)
    }

    private static func next(_ count: Int, quiet: UInt64, other: UInt64) -> Int {
        if quiet > 0 { return 0 }
        return other >= self.minimumOtherDirectionBytes ? count + 1 : count
    }
}
