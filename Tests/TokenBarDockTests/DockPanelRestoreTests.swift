import AppKit
import Testing
@testable import TokenBarDock

/// A panel something else moved goes back where it was laid out, and quick changes end at the last one.
@MainActor
struct DockPanelRestoreTests {
    /// Answers every read with the bar it currently holds.
    private final class FakeDock: @unchecked Sendable {
        private let lock = NSLock()
        private var bar = CGRect(x: 499, y: 5, width: 712, height: 44)
        private var reads = 0

        func read() -> CGRect {
            self.lock.withLock {
                self.reads += 1
                return self.bar
            }
        }

        func set(_ bar: CGRect) {
            self.lock.withLock { self.bar = bar }
        }

        var count: Int {
            self.lock.withLock { self.reads }
        }
    }

    private let dock = FakeDock()
    private let monitor: DockGeometryMonitor
    private let controller: DockPanelController

    init() {
        let dock = self.dock
        self.monitor = DockGeometryMonitor(
            read: {
                DockGeometryMonitor.Reading(topLeftBar: dock.read(), preferences: DockPreferences(tileSize: 30))
            },
            resolve: { reading in
                DockGeometry(
                    screenFrame: CGRect(x: 0, y: 0, width: 1710, height: 1107),
                    visibleFrame: CGRect(x: 0, y: 59, width: 1710, height: 1015),
                    preferences: reading.preferences,
                    dockBarFrame: reading.topLeftBar)
            })
        self.controller = DockPanelController(
            content: .usage,
            configuration: DockPanelConfiguration(minimumTileSize: 0),
            geometryMonitor: self.monitor)
    }

    private static func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<600 where !condition() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Shows the panel, waits for its first layout to settle and returns its frame.
    private func settledFrame() async -> CGRect {
        self.controller.show()
        await Self.waitUntil { self.monitor.geometry != nil && !self.controller.isAnimatingForTesting }
        return self.controller.frame
    }

    /// One more read of the same Dock, delivered.
    private func readAgain() async {
        let before = self.dock.count
        self.monitor.refresh()
        await Self.waitUntil { self.dock.count > before }
        try? await Task.sleep(for: .milliseconds(40))
    }

    @Test
    func `a panel moved behind the app's back returns with the next read of an unchanged Dock`() async {
        let home = await self.settledFrame()
        defer { self.controller.hide() }
        #expect(home.minX == 1219)
        self.controller.windowForTesting.setFrame(home.offsetBy(dx: -300, dy: 40), display: false)
        await self.readAgain()
        #expect(self.controller.frame == home)
        // Within half a point is in place: rounding to pixels must not set off a move every two seconds.
        let nudged = home.offsetBy(dx: 0.4, dy: 0)
        self.controller.windowForTesting.setFrame(nudged, display: false)
        let kept = self.controller.frame
        await self.readAgain()
        #expect(self.controller.frame == kept)
    }

    @Test
    func `a drag is never fought`() async {
        let home = await self.settledFrame()
        defer { self.controller.hide() }
        let view = self.controller.contentViewForTesting
        view.onDragBegan?()
        view.onDragMoved?(CGSize(width: 200, height: 0))
        let held = self.controller.frame
        #expect(held.minX == home.minX + 200)
        await self.readAgain()
        #expect(self.controller.frame == held)
        // Dropped away from the Dock, it stays there: the drop is its new place.
        view.onDragEnded?()
        await self.readAgain()
        #expect(self.controller.configuration.placement.isFree)
        await Self.waitUntil { !self.controller.isAnimatingForTesting }
        #expect(abs(self.controller.frame.minX - held.minX) <= 1)
    }

    @Test
    func `a hidden panel is left alone`() async {
        let home = await self.settledFrame()
        self.controller.hide()
        let other = self.monitor.addObserver {}
        defer { self.monitor.removeObserver(other) }
        self.controller.windowForTesting.setFrame(home.offsetBy(dx: -300, dy: 0), display: false)
        await self.readAgain()
        #expect(self.controller.frame == home.offsetBy(dx: -300, dy: 0))
    }

    @Test
    func `a change and back within one animation ends where it started`() async {
        let home = await self.settledFrame()
        defer { self.controller.hide() }
        self.controller.configuration.widthInTiles = 4
        #expect(self.controller.isAnimatingForTesting)
        // The window has hardly moved yet, so comparing with its live frame would skip this.
        self.controller.configuration.widthInTiles = 2
        await Self.waitUntil { !self.controller.isAnimatingForTesting }
        #expect(self.controller.frame == home)
    }

    @Test
    func `a read during the panel's own animation does not cut it short`() async {
        let home = await self.settledFrame()
        defer { self.controller.hide() }
        self.controller.configuration.widthInTiles = 4
        let before = self.dock.count
        self.monitor.refresh()
        await Self.waitUntil { self.dock.count > before }
        await Self.waitUntil { !self.controller.isAnimatingForTesting }
        #expect(self.controller.frame.width > home.width)
        #expect(self.controller.frame.minX == home.minX)
    }
}
