import AppKit
import Foundation
import Testing
@testable import TokenBarDock

/// The widget menu's heat row, battery health and memory by program.
@MainActor
struct SystemStatsMenuAdditionsTests {
    private static func submenu(_ title: String, of menu: NSMenu) -> [String] {
        menu.items.first { $0.title == title }?.submenu?.items.filter { !$0.isSeparatorItem }.map(\.title) ?? []
    }

    // MARK: Heat

    @Test(arguments: [
        (ProcessInfo.ThermalState.nominal, nil),
        (.fair, nil),
        (.serious, "High: macOS may be slowing this Mac"),
        (.critical, "Critical: macOS is slowing this Mac"),
    ] as [(ProcessInfo.ThermalState, String?)])
    func `the menu says when heat limits the Mac, with the temperature off too`(
        state: ProcessInfo.ThermalState,
        text: String?)
    {
        for showsTemperature in [true, false] {
            let menu = SystemStatsMenu.make(
                snapshot: SystemStatsSnapshot(thermalState: state),
                processes: [],
                showsTemperature: showsTemperature)
            let rows = menu.items.compactMap { ($0 as? SystemStatsReadOnlyItem)?.row }.filter { $0.label == "Heat" }
            #expect(rows.map(\.value) == [text].compactMap(\.self))
            // Shown whole, not cut short.
            for row in rows {
                #expect(SystemStatsRowLayout(rows: [row]).value(for: row) == row.value)
            }
        }
    }

    @Test
    func `the row follows the state while the menu is open`() {
        let menu = SystemStatsMenu.make(snapshot: SystemStatsSnapshot(), processes: [])
        SystemStatsMenu.update(menu, snapshot: SystemStatsSnapshot(thermalState: .serious))
        #expect(menu.items.map(\.title).contains("Heat\tHigh: macOS may be slowing this Mac"))
        SystemStatsMenu.update(menu, snapshot: SystemStatsSnapshot())
        #expect(!menu.items.contains { $0.title.hasPrefix("Heat") })
    }

    @Test
    func `the strip's texts end with the heat line, unless nothing on it is sampled`() {
        let view = DockWidgetsContentView(frame: .zero)
        view.kinds = [.cpu, .clock]
        view.snapshot = SystemStatsSnapshot(cpuUsage: 90, thermalState: .serious)
        #expect(view.toolTip == "CPU: 90%\nHeat: high, macOS may be slowing this Mac")
        #expect(view.contentDescription.hasSuffix("\nHeat: high, macOS may be slowing this Mac"))
        view.snapshot.thermalState = .critical
        #expect(view.shortDescription.hasSuffix("\nHeat: critical, macOS is slowing this Mac"))
        view.snapshot.thermalState = .fair
        #expect(view.toolTip == "CPU: 90%")
        view.snapshot.thermalState = .critical
        view.kinds = [.clock]
        #expect(view.toolTip == nil)
    }

    // MARK: Battery health

    /// The shape `system_profiler -json SPPowerDataType` prints, with made-up values.
    private static func report(health: String) -> Data {
        Data("""
        {"SPPowerDataType": [
            {"_name": "spbattery_information",
             "sppower_battery_charge_info": {"sppower_battery_state_of_charge": 80},
             "sppower_battery_health_info": \(health),
             "sppower_battery_model_info": {"sppower_battery_serial_number": "FIXTURE-SERIAL"}},
            {"_name": "sppower_information", "AC Power": {"System Sleep Timer": 1}}
        ]}
        """.utf8)
    }

    private static let full = report(health: """
    {"sppower_battery_cycle_count": 93, "sppower_battery_health": "Good",
     "sppower_battery_health_maximum_capacity": "97%"}
    """)

    @Test
    func `only believable figures are read from the report`() {
        #expect(SystemBatteryHealth.answer(from: Self.full)
            == .battery(SystemBatteryHealth(maximumCapacity: 97, cycleCount: 93)))
        #expect(SystemBatteryHealth.answer(from: Self.report(health: #"{"sppower_battery_cycle_count": 5}"#))
            == .battery(SystemBatteryHealth(cycleCount: 5)))
        #expect(SystemBatteryHealth.answer(from: Self.report(health: """
        {"sppower_battery_cycle_count": "many", "sppower_battery_health_maximum_capacity": "88%"}
        """)) == .battery(SystemBatteryHealth(maximumCapacity: 88)))
        #expect(SystemBatteryHealth.answer(from: Self.report(health: """
        {"sppower_battery_cycle_count": -1, "sppower_battery_health_maximum_capacity": "970%"}
        """)) == SystemBatteryHealth.Answer.none)
        // A desktop Mac reports no battery.
        #expect(SystemBatteryHealth.answer(from: Data(#"{"SPPowerDataType": [{"_name": "x"}]}"#.utf8))
            == SystemBatteryHealth.Answer.none)
        #expect(SystemBatteryHealth.answer(from: Data("not json".utf8)) == nil)
        #expect(SystemBatteryHealth.answer(from: Data("{}".utf8)) == nil)
    }

    /// Answers each run when the test says so.
    private final class Tool: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: [@Sendable (Data?) -> Void] = []
        private var count = 0

        var runs: Int {
            self.lock.withLock { self.count }
        }

        func run(_ completion: @escaping @Sendable (Data?) -> Void) {
            self.lock.withLock {
                self.count += 1
                self.pending.append(completion)
            }
        }

        func answer(_ data: Data?) {
            let pending = self.lock.withLock {
                defer { self.pending = [] }
                return self.pending
            }
            for completion in pending {
                completion(data)
            }
        }
    }

    @Test
    func `the battery's health is read once a day, and again after a failure`() async {
        let tool = Tool()
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let source = SystemBatteryHealthSource(run: tool.run, now: { now })
        /// Asks, lets the tool answer, and waits for the reply.
        func read(_ data: Data?) async -> SystemBatteryHealth? {
            await withCheckedContinuation { continuation in
                source.read { continuation.resume(returning: $0) }
                tool.answer(data)
            }
        }
        let expected = SystemBatteryHealth(maximumCapacity: 97, cycleCount: 93)
        #expect(await read(nil) == nil)
        #expect(await read(Self.full) == expected)
        #expect(tool.runs == 2)
        now += SystemBatteryHealthSource.refreshInterval - 1
        #expect(await read(nil) == expected)
        #expect(tool.runs == 2)
        now += 1
        #expect(await read(Self.full) == expected)
        #expect(tool.runs == 3)
    }

    @Test
    func `the battery rows appear when the answer arrives and stay as readings refresh`() async {
        let tool = Tool()
        let source = SystemBatteryHealthSource(run: tool.run)
        let menu = SystemStatsMenu.make(
            snapshot: SystemStatsSnapshot(), processes: [], unit: .celsius, batteryHealth: source)
        #expect(!Self.submenu("More Readings", of: menu).contains { $0.hasPrefix("Battery") })
        await withCheckedContinuation { continuation in
            // Runs after the menu's own request, which waits for the same answer.
            source.read { _ in continuation.resume() }
            tool.answer(Self.full)
        }
        #expect(tool.runs == 1)
        let rows = ["Battery health\t97% of original capacity", "Battery cycles\t93", "Thermal state\tNominal"]
        #expect(Self.submenu("More Readings", of: menu).suffix(3) == rows[...])
        SystemStatsMenu.update(menu, snapshot: SystemStatsSnapshot(uptime: 60), unit: .celsius)
        #expect(Self.submenu("More Readings", of: menu).starts(with: rows))
    }

    @Test
    func `a Mac without a battery gets no battery rows`() async {
        let tool = Tool()
        let source = SystemBatteryHealthSource(run: tool.run)
        let menu = SystemStatsMenu.make(snapshot: SystemStatsSnapshot(), processes: [], batteryHealth: source)
        await withCheckedContinuation { continuation in
            source.read { _ in continuation.resume() }
            tool.answer(Data(#"{"SPPowerDataType": []}"#.utf8))
        }
        #expect(!Self.submenu("More Readings", of: menu).contains { $0.hasPrefix("Battery") })
    }

    @Test
    func `a tool past its deadline is stopped and counts as failed`() {
        let start = ContinuousClock.now
        #expect(SystemToolOutput.read("/bin/sleep", arguments: ["30"], timeout: 0.2) == nil)
        #expect(ContinuousClock.now - start < .seconds(20))
        #expect(SystemToolOutput.read("/usr/bin/false", arguments: [], timeout: 5) == nil)
        #expect(SystemToolOutput.read("/bin/echo", arguments: ["hi"], timeout: 5) == Data("hi\n".utf8))
    }
}
