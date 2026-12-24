import AppKit
import Testing
@testable import TokenBarDock

/// Long-lived panels go through random changes of the Dock, the displays, the settings and drags of both panels, and
/// must end exactly where the same choices put panels that were just launched, never covering each other on the way. A
/// panel let go over empty space stays there, and leaves the other one where it is.
@MainActor
struct DockPanelSequenceTests {
    private struct Generator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            self.state &+= 0x9E37_79B9_7F4A_7C15
            var value = self.state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    /// The Dock and the displays as a sequence has them.
    private struct Desk {
        var edge = DockEdge.bottom
        var length: CGFloat = 800
        var tileSize: CGFloat = 33
        var isHidden = false
        var hasExternal = false
        var isOnExternal = false
        var isUnreadable = false

        func push(to world: DockPanelPair.World) {
            let screen = self.hasExternal && self.isOnExternal ? DockPanelPair.external : DockPanelPair.builtIn
            world.screens = self.hasExternal ? [DockPanelPair.builtIn, DockPanelPair.external] : [DockPanelPair.builtIn]
            world.preferences = DockPreferences(tileSize: self.tileSize, edge: self.edge)
            let span = self.edge.isHorizontal ? screen.frame.width : screen.frame.height
            var bar = DockPanelPair.bar(
                self.edge, length: min(self.length, span - 30), tileSize: self.tileSize, on: screen)
            if self.isHidden {
                switch self.edge {
                case .bottom: bar.origin.y -= bar.height + 5
                case .left: bar.origin.x -= bar.width + 5
                case .right: bar.origin.x += bar.width + 5
                }
            }
            world.bar = self.isUnreadable ? nil : bar
        }
    }

    /// `DOCK_PANEL_SEQUENCES=400` runs more than the few every test run does, `DOCK_PANEL_FIRST_SEQUENCE` other ones.
    private nonisolated static var seeds: Range<Int> {
        let environment = ProcessInfo.processInfo.environment
        let first = environment["DOCK_PANEL_FIRST_SEQUENCE"].flatMap(Int.init) ?? 0
        return first..<(first + (environment["DOCK_PANEL_SEQUENCES"].flatMap(Int.init) ?? 15))
    }

    @Test
    func `panels end where a relaunch would put them after any mix of changes and drags`() async throws {
        var counts: [String: Int] = [:]
        for seed in Self.seeds {
            try await self.run(seed: seed, counts: &counts)
        }
        // Each kind of drag happened, so none of this passed by doing nothing.
        #expect(counts["compared", default: 0] > 0)
        #expect(counts["usage dropped", default: 0] > 0)
        #expect(counts["widgets dropped", default: 0] > 0)
        #expect(counts["left where dropped", default: 0] > 0)
        print("Dock panel sequences \(Self.seeds): \(counts.sorted { $0.key < $1.key })")
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func run(seed: Int, counts: inout [String: Int]) async throws {
        var random = Generator(state: UInt64(seed) &* 7919 &+ 13)
        let world = DockPanelPair.World()
        var desk = Desk()
        desk.push(to: world)
        let pair = DockPanelPair(world, preferences: DockPanelPreferences(usageWidthInTiles: 6, matchesDockSize: true))
        defer { pair.hide() }
        pair.apply()
        await pair.settle()
        var stats = SystemStatsSnapshot()
        var dragged: DockPanelController?
        var log: [String] = []

        func release() {
            guard let panel = dragged else { return }
            dragged = nil
            let other = panel === pair.usage ? pair.widgets : pair.usage
            let drop = Self.dropInEmptySpace(panel, beside: other)
            panel.contentViewForTesting.onDragEnded?()
            counts["\(panel.content) dropped", default: 0] += 1
            log.append("drop \(panel.content) \(panel.configuration.placement)")
            guard let drop else { return }
            let steps = "seed \(seed): \(log.joined(separator: ", "))"
            Self.checkStayed(panel, beside: other, drop: drop, counts: &counts, steps: steps)
        }

        for _ in 0..<16 {
            switch Int.random(in: 0..<17, using: &random) {
            case 0: desk.edge = [.bottom, .left, .right].randomElement(using: &random) ?? .bottom
                log.append("edge \(desk.edge)")
            case 1: desk.length = CGFloat(Int.random(in: 300...1650, using: &random))
                log.append("length \(desk.length)")
            case 2: desk.tileSize = CGFloat(Int.random(in: 24...80, using: &random))
                log.append("icons \(desk.tileSize)")
            case 3: desk.isHidden.toggle()
                log.append("hidden \(desk.isHidden)")
            case 4: desk.hasExternal.toggle()
                log.append("external \(desk.hasExternal)")
            case 5: desk.isOnExternal.toggle()
                log.append("on external \(desk.isOnExternal)")
            case 6: pair.monitor.isSuspended.toggle()
                // As the app has it: suspending ends a drag.
                if dragged?.isVisible == true, pair.monitor.isSuspended { release() }
                log.append("suspended \(pair.monitor.isSuspended)")
            case 7: pair.preferences.showsUsagePanel.toggle()
                log.append("usage \(pair.preferences.showsUsagePanel)")
            case 8: pair.preferences.showsSystemStatsPanel.toggle()
                log.append("widgets \(pair.preferences.showsSystemStatsPanel)")
            case 9: pair.preferences.size = DockPanelSize.allCases.randomElement(using: &random) ?? .standard
                log.append("size \(pair.preferences.size)")
            case 10:
                pair.preferences.usageWidthInTiles = Int.random(
                    in: DockPanelConfiguration.widthRange, using: &random)
                pair.preferences.shrinksWhenCrowded.toggle()
                log.append("width \(pair.preferences.usageWidthInTiles) \(pair.preferences.shrinksWhenCrowded)")
            case 11: stats.battery = stats.battery == nil
                ? SystemBatteryStatus(percent: 50, isCharging: false, isPluggedIn: false)
                : nil
                pair.widgets.systemStats = stats
                log.append("battery \(stats.battery != nil)")
            case 12: desk.isUnreadable.toggle()
                world.now += 4
                log.append("unreadable \(desk.isUnreadable)")
            case 13: pair.preferences.placeUsage(at: [.dockLeading, .dockTrailing, .free(fraction: 0.2)]
                    .randomElement(using: &random) ?? .dockTrailing)
                log.append("usage side \(pair.preferences.usagePlacement)")
            default:
                if dragged != nil {
                    release()
                } else {
                    let panel = Bool.random(using: &random) ? pair.usage : pair.widgets
                    guard panel.isVisible, panel.windowForTesting.isVisible else { break }
                    dragged = panel
                    let distance = CGFloat(Int.random(in: -1500...1500, using: &random))
                    panel.contentViewForTesting.onDragBegan?()
                    panel.contentViewForTesting.onDragMoved?(CGSize(width: distance, height: distance))
                    log.append("drag \(panel.content) \(distance)")
                }
            }
            desk.push(to: world)
            if Bool.random(using: &random) { await pair.settle() }
            if dragged == nil {
                #expect(!pair.overlaps, "seed \(seed): \(log.joined(separator: ", "))")
            }
        }

        release()
        pair.monitor.isSuspended = false
        desk.isUnreadable = false
        desk.isHidden = false
        desk.push(to: world)
        await pair.settle()
        await pair.settle()
        #expect(!pair.overlaps, "seed \(seed): \(log.joined(separator: ", "))")

        let name = "DockPanelSequenceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        pair.preferences.save(to: defaults)
        let fresh = DockPanelPair(world, preferences: DockPanelPreferences.load(from: defaults))
        defer { fresh.hide() }
        fresh.widgets.systemStats = stats
        fresh.apply()
        await fresh.settle()
        await fresh.settle()
        for (panel, expected) in [(pair.usage, fresh.usage), (pair.widgets, fresh.widgets)] {
            let isShown = panel.windowForTesting.isVisible
            #expect(isShown == expected.windowForTesting.isVisible, "seed \(seed): \(log.joined(separator: ", "))")
            guard isShown else { continue }
            counts["compared", default: 0] += 1
            #expect(
                Self.isNear(panel.frame, expected.frame)
                    && panel.visibleWidgetKinds == expected.visibleWidgetKinds
                    && panel.contentViewForTesting.metrics == expected.contentViewForTesting.metrics,
                "seed \(seed) \(panel.content) \(panel.frame) \(expected.frame): \(log.joined(separator: ", "))")
        }
    }

    /// Both panels dragged again and again beside one Dock, which is how two swaps in a row come up.
    @Test(arguments: [DockEdge.bottom, .left, .right])
    func `a panel dropped over empty space stays there, whatever was dragged before`(edge: DockEdge) async {
        var random = Generator(state: 41)
        var counts: [String: Int] = [:]
        let span = edge.isHorizontal ? DockPanelPair.builtIn.frame.width : DockPanelPair.builtIn.frame.height
        for length in edge.isHorizontal ? [500, 700, 900, 1300] : [300, 500] as [CGFloat] {
            let (_, pair) = await DockPanelPair.shown(edge, length: length)
            defer { pair.hide() }
            var log = ["Dock \(length)"]
            for _ in 0..<150 {
                let (panel, other) = Bool.random(using: &random)
                    ? (pair.usage, pair.widgets)
                    : (pair.widgets, pair.usage)
                let distance = CGFloat(Int.random(in: -Int(span)...Int(span), using: &random))
                panel.contentViewForTesting.onDragBegan?()
                panel.contentViewForTesting.onDragMoved?(CGSize(width: distance, height: distance))
                let drop = Self.dropInEmptySpace(panel, beside: other)
                panel.contentViewForTesting.onDragEnded?()
                log.append("\(panel.content) \(panel.configuration.placement)")
                #expect(!pair.overlaps, "\(log.suffix(6))")
                guard let drop else { continue }
                Self.checkStayed(panel, beside: other, drop: drop, counts: &counts, steps: "\(log.suffix(6))")
            }
        }
        // Enough of them to mean something. How many depends on the panels' lengths, which differ between macOS
        // versions.
        #expect(counts["left where dropped", default: 0] > 20, "\(counts)")
    }

    private typealias Drop = (frame: CGRect, geometry: DockGeometry, otherFrame: CGRect?)

    private static func checkStayed(
        _ panel: DockPanelController,
        beside other: DockPanelController,
        drop: Drop,
        counts: inout [String: Int],
        steps: String)
    {
        // Near an end it attaches. A changed Dock or another length is a layout of its own.
        guard panel.configuration.placement.isFree, panel.geometry == drop.geometry,
              abs(panel.frame.width - drop.frame.width) <= 1.01, abs(panel.frame.height - drop.frame.height) <= 1.01
        else { return }
        counts["left where dropped", default: 0] += 1
        #expect(self.isNear(panel.frame, drop.frame), "\(panel.frame), let go at \(drop.frame), \(steps)")
        if let otherFrame = drop.otherFrame {
            #expect(
                other.frame == otherFrame,
                "\(other.content) moved from \(otherFrame) to \(other.frame), \(steps)")
        }
    }

    /// Where a dragged panel is about to be let go, when that is clear of the Dock and of the other panel. Nil too
    /// while the other panel stands aside from its own place, which it may take back as this one leaves.
    private static func dropInEmptySpace(_ panel: DockPanelController, beside other: DockPanelController) -> Drop? {
        guard panel.isVisible, let geometry = panel.geometry, let bar = geometry.dockBarFrame else { return nil }
        let room = panel.frame.insetBy(
            dx: -DockPanelPlacementResolver.dockGap - 1, dy: -DockPanelPlacementResolver.dockGap - 1)
        guard !room.intersects(bar) else { return nil }
        guard other.windowForTesting.isVisible else { return (panel.frame, geometry, nil) }
        let isHorizontal = geometry.preferences.edge.isHorizontal
        let ownPlace = DockPanelPlacementResolver.frame(
            length: isHorizontal ? other.frame.width : other.frame.height,
            placement: other.configuration.placement,
            allowsAlternateEnd: other.configuration.allowsAlternateEnd,
            geometry: geometry)
        guard other.geometry == geometry, self.isNear(other.frame, ownPlace), !room.intersects(other.frame)
        else { return nil }
        return (panel.frame, geometry, other.frame)
    }

    /// Window frames are whole points.
    private static func isNear(_ one: CGRect, _ other: CGRect) -> Bool {
        abs(one.minX - other.minX) <= 1.01 && abs(one.minY - other.minY) <= 1.01
            && abs(one.width - other.width) <= 1.01 && abs(one.height - other.height) <= 1.01
    }
}
