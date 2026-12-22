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

    /// Holds each animation until the test ends it. The window moves only then, as if AppKit had not begun yet.
    @MainActor
    private final class HeldAnimations {
        private(set) var targets: [CGRect] = []
        private var ends: [@MainActor () -> Void] = []

        func hold(_ window: NSWindow, _ target: CGRect, _ completion: @escaping @MainActor () -> Void) {
            self.targets.append(target)
            self.ends.append {
                window.setFrame(target, display: false)
                completion()
            }
        }

        func end(_ index: Int) {
            self.ends[index]()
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
            },
            pollInterval: 3600,
            centers: DockGeometryMonitor.NotificationCenters(
                app: NotificationCenter(), workspace: NotificationCenter(), distributed: NotificationCenter()))
        self.controller = DockPanelController(
            content: .usage,
            configuration: DockPanelConfiguration(minimumTileSize: 0),
            geometryMonitor: self.monitor,
            group: DockPanelController.Group())
    }

    private static func waitUntil(_ condition: @MainActor () -> Bool) async {
        // The limit only ends a wait that would never end; a slow Mac takes as long as it needs.
        let deadline = ContinuousClock.now + .seconds(60)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Shows the panel, waits for its first layout to settle and returns its frame.
    private func settledFrame() async -> CGRect {
        self.controller.show()
        await Self.waitUntil { !self.monitor.isReading && !self.controller.isAnimatingForTesting }
        return self.controller.frame
    }

    /// One more read of the same Dock, delivered.
    private func readAgain() async {
        self.monitor.refresh()
        await Self.waitUntil { !self.monitor.isReading }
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
    func `a drag whose mouse-up was lost ends when the panels are suspended`() async {
        let home = await self.settledFrame()
        defer { self.controller.hide() }
        var placements: [DockPanelPlacement] = []
        self.controller.onPlacementChanged = { placements.append($0) }
        let view = self.controller.contentViewForTesting
        view.onDragBegan?()
        view.onDragMoved?(CGSize(width: 200, height: 0))
        self.monitor.isSuspended = true
        // Dropped where it was, as a mouse-up there would have.
        #expect(placements.count == 1)
        #expect(self.controller.configuration.placement.isFree)
        self.monitor.isSuspended = false
        // Layout works again, and a mouse-up that comes after all changes nothing.
        view.onDragEnded?()
        #expect(placements.count == 1)
        self.controller.configuration.placement = .dockTrailing
        await Self.waitUntil { !self.controller.isAnimatingForTesting && self.controller.frame == home }
        #expect(self.controller.frame == home)
    }

    @Test
    func `a drag whose mouse-up was lost ends with the next press`() throws {
        let view = DockUsageContentView(frame: CGRect(x: 0, y: 0, width: 128, height: 72))
        var ended = 0
        view.onDragEnded = { ended += 1 }
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1))
        }
        try view.mouseDown(with: event(.leftMouseDown))
        #expect(ended == 0)
        view.beginDragForTesting()
        try view.mouseDown(with: event(.leftMouseDown))
        #expect(ended == 1)
        // The new press is a press, not a drag.
        try view.mouseDown(with: event(.leftMouseDown))
        #expect(ended == 1)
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
        let animations = HeldAnimations()
        self.controller.animate = animations.hold
        self.controller.uptime = { 0 }
        self.controller.configuration.widthInTiles = 4
        #expect(self.controller.isAnimatingForTesting)
        // The window has not moved yet, so comparing with its live frame would skip this.
        self.controller.configuration.widthInTiles = 2
        #expect(animations.targets.count == 2)
        #expect(animations.targets.last == home)
        // The end of the animation that was replaced is not the end of the one that replaced it.
        animations.end(0)
        #expect(self.controller.isAnimatingForTesting)
        animations.end(1)
        #expect(!self.controller.isAnimatingForTesting)
        #expect(self.controller.frame == home)
    }

    @Test
    func `a read during the panel's own animation does not cut it short`() async {
        let home = await self.settledFrame()
        defer { self.controller.hide() }
        let animations = HeldAnimations()
        self.controller.animate = animations.hold
        self.controller.uptime = { 0 }
        self.controller.configuration.widthInTiles = 4
        await self.readAgain()
        #expect(self.controller.isAnimatingForTesting)
        #expect(self.controller.frame == home)
        animations.end(0)
        #expect(!self.controller.isAnimatingForTesting)
        #expect(self.controller.frame.width > home.width)
        #expect(self.controller.frame.minX == home.minX)
        await self.readAgain()
        #expect(self.controller.frame == animations.targets.first)
    }

    @Test
    func `an animation that never ends counts as over in time, and the next read puts the panel in place`() async {
        let home = await self.settledFrame()
        defer { self.controller.hide() }
        let animations = HeldAnimations()
        var uptime: TimeInterval = 0
        self.controller.animate = animations.hold
        self.controller.uptime = { uptime }
        self.controller.configuration.widthInTiles = 4
        uptime = 1
        await self.readAgain()
        #expect(self.controller.frame == home)
        uptime = 2
        await self.readAgain()
        #expect(self.controller.frame == animations.targets.first)
        #expect(self.controller.frame.width > home.width)
    }

    // MARK: - Where a menu opens from

    @Test
    func `a menu opens from the panel while it is up, and from its place by the Dock while it is hidden`() async {
        let screen = CGRect(x: 0, y: 0, width: 1710, height: 1107)
        let shown = await self.settledFrame()
        let up = self.controller.menuAnchor(screenFrames: [screen], fallback: { nil })
        #expect(up.frame == shown)
        #expect(up.edge == .bottom)

        self.controller.hide()
        let hidden = self.controller.menuAnchor(screenFrames: [screen], fallback: { nil })
        #expect(hidden.frame.minX == shown.minX)
        #expect(hidden.frame.minY == shown.minY)
        #expect(hidden.screenFrame == screen)
        #expect(hidden.needsKeyWindow)
    }

    @Test
    func `with no Dock reading for a screen still here, a menu opens in the corner of the main screen`() async {
        _ = await self.settledFrame()
        self.controller.hide()
        let other = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let geometry = DockGeometry(
            screenFrame: other,
            visibleFrame: other,
            preferences: DockPreferences(tileSize: 48, edge: .left),
            dockBarFrame: nil)
        let anchor = self.controller.menuAnchor(screenFrames: [other], fallback: { geometry })
        #expect(anchor.edge == .left)
        #expect(anchor.screenFrame == other)
        #expect(other.contains(anchor.frame))
        #expect(anchor.needsKeyWindow)
    }

    @Test
    func `the window that holds a menu's key focus cannot be seen, clicked or found by VoiceOver`() {
        let window = DockPanelController.makeMenuKeyWindow()
        #expect(!window.canBecomeKey)
        window.acceptsKeyForMenu = true
        #expect(window.canBecomeKey)
        #expect(!window.canBecomeMain)
        #expect(window.ignoresMouseEvents)
        #expect(window.backgroundColor == .clear)
        #expect(!window.isAccessibilityElement())
        #expect(window.collectionBehavior.contains(.fullScreenAuxiliary))
    }
}
