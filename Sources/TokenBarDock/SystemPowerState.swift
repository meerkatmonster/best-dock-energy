import Foundation
import IOKit.ps

// MARK: - Power, for deciding whether to keep the Mac awake

/// What the Mac runs on right now.
public struct SystemPowerState: Equatable, Sendable {
    public var isLowPowerMode: Bool
    /// True on battery or a UPS.
    public var isOnBattery: Bool
    /// The battery's charge, `0...100`; nil when it could not be read.
    public var batteryPercent: Double?

    public init(isLowPowerMode: Bool, isOnBattery: Bool, batteryPercent: Double?) {
        self.isLowPowerMode = isLowPowerMode
        self.isOnBattery = isOnBattery
        self.batteryPercent = batteryPercent
    }

    public static func current() -> SystemPowerState {
        let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        let source = info.flatMap { IOPSGetProvidingPowerSourceType($0)?.takeUnretainedValue() as String? }
        return SystemPowerState(
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            isOnBattery: source != nil && source != kIOPSACPowerValue,
            batteryPercent: BatterySource.read()?.percent)
    }

    /// Calls `onChange` on the main actor whenever Low Power Mode, the power source or the charge changes, until the
    /// returned observation is cancelled. Nothing is polled.
    @MainActor
    public static func observe(_ onChange: @escaping @MainActor () -> Void) -> SystemPowerObservation {
        SystemPowerObservation(onChange)
    }
}

@MainActor
public final class SystemPowerObservation {
    private let onChange: @MainActor () -> Void
    private var lowPowerObserver: (any NSObjectProtocol)?
    private var source: CFRunLoopSource?
    /// Keeps this object alive for as long as the system may call back with it.
    private var retained: Unmanaged<SystemPowerObservation>?

    fileprivate init(_ onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        self.lowPowerObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main)
        { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange() }
        }
        let retained = Unmanaged.passRetained(self)
        self.retained = retained
        self.source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let observation = Unmanaged<SystemPowerObservation>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { observation.onChange() }
        }, retained.toOpaque())?.takeRetainedValue()
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }

    public func cancel() {
        if let lowPowerObserver {
            NotificationCenter.default.removeObserver(lowPowerObserver)
        }
        self.lowPowerObserver = nil
        if let source {
            CFRunLoopSourceInvalidate(source)
        }
        self.source = nil
        self.retained?.release()
        self.retained = nil
    }
}
