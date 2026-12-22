import Foundation

/// How worn the battery is, as System Settings → Battery reports it.
public struct SystemBatteryHealth: Equatable, Sendable {
    /// The charge it holds now as a share of what it held when new, `1...100`.
    public var maximumCapacity: Int?
    public var cycleCount: Int?

    /// What `system_profiler` answered about the battery.
    enum Answer: Equatable {
        case battery(SystemBatteryHealth)
        /// No battery, or one it says nothing about.
        case none
    }

    /// Reads the two figures out of `system_profiler -json SPPowerDataType`, or nil when that is not what `data` holds.
    /// The report also has the battery's serial number and the power settings; nothing else is decoded.
    static func answer(from data: Data) -> Answer? {
        guard let report = try? JSONDecoder().decode(Report.self, from: data) else { return nil }
        for section in report.sections {
            guard let health = section.health else { continue }
            let capacity = health.maximumCapacity
                .flatMap { $0.hasSuffix("%") ? Int($0.dropLast()) : nil }
                .flatMap { (1...100).contains($0) ? $0 : nil }
            let cycles = health.cycleCount.flatMap { $0 >= 0 ? $0 : nil }
            guard capacity != nil || cycles != nil else { continue }
            return .battery(SystemBatteryHealth(maximumCapacity: capacity, cycleCount: cycles))
        }
        return Answer.none
    }

    private struct Report: Decodable {
        var sections: [Section]

        enum CodingKeys: String, CodingKey {
            case sections = "SPPowerDataType"
        }
    }

    private struct Section: Decodable {
        var health: Health?

        enum CodingKeys: String, CodingKey {
            case health = "sppower_battery_health_info"
        }
    }

    private struct Health: Decodable {
        var maximumCapacity: String?
        var cycleCount: Int?

        enum CodingKeys: String, CodingKey {
            case maximumCapacity = "sppower_battery_health_maximum_capacity"
            case cycleCount = "sppower_battery_cycle_count"
        }

        /// A figure in an unexpected form is left out rather than costing the other.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.maximumCapacity = try? container.decode(String.self, forKey: .maximumCapacity)
            self.cycleCount = try? container.decode(Int.self, forKey: .cycleCount)
        }
    }
}

/// Reads the battery's health when the widget menu asks for it, at most once a day: it changes over weeks, and the
/// tool that knows it takes a moment to run.
@MainActor
public final class SystemBatteryHealthSource {
    /// Runs the tool off the main thread and hands over what it printed, or nil when it failed.
    typealias Runner = @Sendable (_ completion: @escaping @Sendable (Data?) -> Void) -> Void

    static let refreshInterval: TimeInterval = 86400
    nonisolated static let timeout: TimeInterval = 3

    private let run: Runner
    private let now: () -> Date
    private var known: (answer: SystemBatteryHealth.Answer, at: Date)?
    private var waiting: [@MainActor (SystemBatteryHealth?) -> Void] = []

    public convenience init() {
        self.init(run: { completion in
            DispatchQueue.global(qos: .userInitiated).async {
                completion(SystemToolOutput.read(
                    "/usr/sbin/system_profiler",
                    arguments: ["-json", "SPPowerDataType"],
                    timeout: Self.timeout))
            }
        })
    }

    init(run: @escaping Runner, now: @escaping () -> Date = Date.init) {
        self.run = run
        self.now = now
    }

    /// Passes the battery's health to `completion`, at once when it is known; nil without a battery or an answer. A
    /// failed reading is not kept, so the next menu tries again.
    func read(_ completion: @escaping @MainActor (SystemBatteryHealth?) -> Void) {
        if let known {
            let age = self.now().timeIntervalSince(known.at)
            if age >= 0, age < Self.refreshInterval {
                completion(Self.health(known.answer))
                return
            }
        }
        self.waiting.append(completion)
        guard self.waiting.count == 1 else { return }
        self.run { [weak self] data in
            let answer = data.flatMap(SystemBatteryHealth.answer(from:))
            Task { @MainActor in
                self?.finish(answer)
            }
        }
    }

    private func finish(_ answer: SystemBatteryHealth.Answer?) {
        self.known = answer.map { ($0, self.now()) }
        let waiting = self.waiting
        self.waiting = []
        for completion in waiting {
            completion(answer.flatMap(Self.health))
        }
    }

    private static func health(_ answer: SystemBatteryHealth.Answer) -> SystemBatteryHealth? {
        switch answer {
        case let .battery(health): health
        case .none: nil
        }
    }
}
