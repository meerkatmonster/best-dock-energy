import Foundation
import IOKit.pwr_mgt
import TokenBarDock

/// "Stay awake only while agents work": keeps the Mac from idle sleep exactly while Orca reports working agents.
///
/// Upstream's Stay Awake holds for as long as an agent process exists, idle or not. This one follows what the agents
/// do, and lets go in Low Power Mode and on a battery below 20%. The display may still sleep.
@MainActor
final class TokenBarAgentsAwake {
    /// The outside world, replaced in tests.
    struct Environment {
        var assertion: AgentSessionPowerAssertion = .orcaAgentsWork
        var power: @MainActor () -> SystemPowerState = SystemPowerState.current
        /// Calls back on every power change until the returned closure is called.
        var observePower: @MainActor (@escaping @MainActor () -> Void) -> @MainActor () -> Void = { onChange in
            let observation = SystemPowerState.observe(onChange)
            return { observation.cancel() }
        }

        /// Calls back every so many seconds until the returned closure is called.
        var every: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> @MainActor () -> Void = Self.timer

        private static func timer(
            every interval: TimeInterval,
            _ action: @escaping @MainActor () -> Void) -> @MainActor () -> Void
        {
            let timer = Timer(timeInterval: interval, repeats: true) { _ in
                MainActor.assumeIsolated { action() }
            }
            timer.tolerance = interval / 10
            RunLoop.main.add(timer, forMode: .common)
            return { timer.invalidate() }
        }
    }

    static let minimumBatteryPercent: Double = 20
    /// Orca's feed stops polling while the display sleeps or the screen is locked. While this keeps the Mac awake, it
    /// asks for a reading itself this often, or it would never learn that the work has ended.
    static let checkInterval: TimeInterval = 30
    /// Without any news from the feed for this long, whether agents still work is unknown, and the Mac may sleep.
    static let maximumSilence: TimeInterval = 180

    /// How long after any agent last worked an agent that only waits for a background job still counts as working.
    static let monitoringLimit: TimeInterval = 4 * 3600

    private let environment: Environment
    private let refresh: @MainActor () -> Void
    private let now: @MainActor () -> Date
    private var agentsWork = false
    private var lastNews: Date?
    /// When an agent was last seen working or, with none seen yet, when one was first seen waiting for its job.
    private var lastWorked: Date?
    private var power: SystemPowerState?
    private var assertionID: UInt32?
    private var stopObservingPower: (@MainActor () -> Void)?
    private var stopChecking: (@MainActor () -> Void)?

    /// - Parameter refresh: asks the feed for a new reading, even while it is not polling.
    init(environment: Environment, refresh: @escaping @MainActor () -> Void, now: @escaping @MainActor () -> Date) {
        self.environment = environment
        self.refresh = refresh
        self.now = now
    }

    var isHolding: Bool {
        self.assertionID != nil
    }

    /// The feed answered, whatever it said.
    func noteReading() {
        self.lastNews = self.now()
    }

    /// Working has no limit. Waiting for a background job has one: a server left running never ends. The limit does
    /// not use Orca's own time, which can say when the work before the wait began.
    func countsAsWork(_ agents: [OrcaAgent]) -> Bool {
        let now = self.now()
        if agents.contains(where: { $0.state == .working }) {
            self.lastWorked = now
            return true
        }
        guard agents.contains(where: { $0.state == .monitoring }) else { return false }
        let lastWorked = self.lastWorked ?? now
        self.lastWorked = lastWorked
        return now.timeIntervalSince(lastWorked) < Self.monitoringLimit
    }

    /// `agentsWork` is false whenever the setting is off, agents are paused, or the feed is not running.
    func update(agentsWork: Bool) {
        self.agentsWork = agentsWork
        if agentsWork {
            if self.stopObservingPower == nil {
                self.power = self.environment.power()
                self.stopObservingPower = self.environment.observePower { [weak self] in self?.powerChanged() }
            }
        } else {
            self.stopObservingPower?()
            self.stopObservingPower = nil
            self.power = nil
        }
        self.apply()
    }

    private func powerChanged() {
        self.power = self.environment.power()
        self.apply()
    }

    private func apply() {
        guard self.agentsWork, self.isInformed, let power, Self.allows(power) else {
            if let assertionID {
                self.environment.assertion.release(assertionID)
            }
            self.assertionID = nil
            self.stopChecking?()
            self.stopChecking = nil
            return
        }
        guard self.assertionID == nil else { return }
        // On failure the next reading tries again.
        self.assertionID = self.environment.assertion.acquire()
        guard self.assertionID != nil, self.stopChecking == nil else { return }
        self.stopChecking = self.environment.every(Self.checkInterval) { [weak self] in
            self?.refresh()
            self?.powerChanged()
        }
    }

    private var isInformed: Bool {
        guard let lastNews else { return false }
        return self.now().timeIntervalSince(lastNews) < Self.maximumSilence
    }

    static func allows(_ power: SystemPowerState) -> Bool {
        guard !power.isLowPowerMode else { return false }
        guard power.isOnBattery else { return true }
        // An unreadable battery counts as an empty one.
        return (power.batteryPercent ?? 0) >= self.minimumBatteryPercent
    }
}

extension AgentSessionPowerAssertion {
    /// Prevents idle system sleep only; the display still sleeps. macOS drops it if the app dies.
    static let orcaAgentsWork = Self(acquire: {
        var assertion: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertPreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "Best Dock Energy: Orca agents are working" as CFString,
            &assertion)
        return result == kIOReturnSuccess ? assertion : nil
    }, release: { _ = IOPMAssertionRelease($0) })
}
