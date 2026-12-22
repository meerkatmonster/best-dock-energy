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
}
