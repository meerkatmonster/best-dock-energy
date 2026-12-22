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
    func `the charger's row comes and goes with the charger while the menu is open`() {
        let menu = SystemStatsMenu.make(snapshot: SystemStatsSnapshot(), processes: [])
        #expect(!Self.submenu("More Readings", of: menu).contains { $0.hasPrefix("Charger") })
        var pluggedIn = SystemStatsSnapshot()
        pluggedIn.chargerWatts = 67
        SystemStatsMenu.update(menu, snapshot: pluggedIn)
        #expect(Self.submenu("More Readings", of: menu).contains("Charger\t67 W"))
        SystemStatsMenu.update(menu, snapshot: SystemStatsSnapshot())
        #expect(!Self.submenu("More Readings", of: menu).contains { $0.hasPrefix("Charger") })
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

    // MARK: Memory by program

    private static func process(_ name: String, _ megabytes: UInt64, pid: Int32) -> SystemProcessUsage {
        SystemProcessUsage(name: name, cpuPercent: 0, memoryBytes: megabytes * 1_048_576, pid: pid)
    }

    @Test
    func `processes with one name are added up and the largest sum comes first`() {
        let processes = (1...28).map { Self.process("worker", 100, pid: $0) }
            + [Self.process("Editor", 900, pid: 50), Self.process("tiny", 1, pid: 51)]
        let programs = SystemProcessSampler.programsByMemory(processes, limit: 2) { _ in nil }
        #expect(programs == [
            SystemProgramUsage(name: "worker", memoryBytes: 2800 * 1_048_576, processCount: 28),
            SystemProgramUsage(name: "Editor", memoryBytes: 900 * 1_048_576, processCount: 1),
        ])
    }

    @Test
    func `a name the kernel cut is completed as far as its processes agree`() {
        func name(_ short: String, _ full: [String?]) -> String? {
            let processes = full.indices.map { Self.process(short, 10, pid: Int32($0 + 1)) }
            return SystemProcessSampler.programsByMemory(processes, limit: 1) { full[Int($0) - 1] }.first?.name
        }
        #expect(name("Fixture Browser ", ["Fixture Browser Helper (GPU)", "Fixture Browser Helper (Renderer)"])
            == "Fixture Browser Helper")
        #expect(name("Fixture Browser ", ["Fixture Browser Helper (Plugin)", "Fixture Browser Helper (Preview)"])
            == "Fixture Browser Helper")
        #expect(name("Fixture Browser ", ["Fixture Browser Helper (GPU)", nil]) == "Fixture Browser Helper (GPU)")
        #expect(name("com.fixture.web1", ["com.fixture.web1.Content", "com.fixture.web1.Network"])
            == "com.fixture.web1")
        // A process that ended and whose number was given to another program.
        #expect(name("Fixture Browser1", ["Other"]) == "Fixture Browser1")
        #expect(name("node", ["node-wrapper"]) == "node")
    }

    @Test
    func `the submenu says how many processes a sum covers`() {
        let processes = (1...3).map { Self.process("worker", 1024, pid: -$0) } + [Self.process("Editor", 512, pid: -9)]
        let menu = SystemStatsMenu.make(snapshot: SystemStatsSnapshot(), processes: processes)
        #expect(Self.submenu("Memory by Program", of: menu).prefix(2) == ["worker\tabout 3.0 GB (3)", "Editor\t512 MB"])
        // The note is wrapped to the menu's width.
        let note = Self.submenu("Memory by Program", of: menu).last?.replacingOccurrences(of: "\n", with: " ")
        #expect(note?.hasSuffix("Memory they share is counted more than once.") == true)
        SystemStatsMenu.update(menu, processes: .unavailable)
        #expect(Self.submenu("Memory by Program", of: menu) == ["Unavailable"])
        SystemStatsMenu.update(menu, processes: .loading)
        #expect(Self.submenu("Memory by Program", of: menu) == ["Loading…"])
    }
}

/// Not on the main actor, where the app never runs tools either. Waiting for a process on the main thread runs the main
/// loop inside this test's main-actor job, and what other suites put on that loop would run without their tasks.
struct SystemToolOutputTests {
    @Test
    func `a tool past its deadline is stopped and counts as failed`() {
        #expect(!Thread.isMainThread)
        let start = ContinuousClock.now
        // The limits are far apart, because a busy Mac runs the deadline many seconds late.
        #expect(SystemToolOutput.read("/bin/sleep", arguments: ["300"], timeout: 0.2) == nil)
        #expect(ContinuousClock.now - start < .seconds(200))
        #expect(SystemToolOutput.read("/usr/bin/false", arguments: [], timeout: 120) == nil)
        #expect(SystemToolOutput.read("/bin/echo", arguments: ["hi"], timeout: 120) == Data("hi\n".utf8))
    }
}
