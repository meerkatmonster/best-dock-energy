import AppKit
import Testing
@testable import TokenBarDock

/// Both panels beside one Dock, wired to the preferences as the app wires them, with every animation ending at once.
@MainActor
final class DockPanelPair {
    /// What the reads of the Dock answer. Read off the main thread, as the Dock is.
    final class World: @unchecked Sendable {
        private let lock = NSLock()
        private var storedBar: CGRect?
        private var storedPreferences = DockPreferences(tileSize: 33)
        private var storedScreens: [DockScreen] = [DockPanelPair.builtIn]
        private var storedNow: TimeInterval = 1000

        /// The Dock's bar in AppKit coordinates; nil while it cannot be read.
        var bar: CGRect? {
            get { self.lock.withLock { self.storedBar } }
            set { self.lock.withLock { self.storedBar = newValue } }
        }

        var preferences: DockPreferences {
            get { self.lock.withLock { self.storedPreferences } }
            set { self.lock.withLock { self.storedPreferences = newValue } }
        }

        var screens: [DockScreen] {
            get { self.lock.withLock { self.storedScreens } }
            set { self.lock.withLock { self.storedScreens = newValue } }
        }

        var now: TimeInterval {
            get { self.lock.withLock { self.storedNow } }
            set { self.lock.withLock { self.storedNow = newValue } }
        }

        @MainActor
        func makeMonitor() -> DockGeometryMonitor {
            let tracker = DockGeometryTracker()
            return DockGeometryMonitor(
                read: {
                    let height = self.screens[0].frame.height
                    return DockGeometryMonitor.Reading(
                        topLeftBar: self.bar.map {
                            CGRect(x: $0.minX, y: height - $0.maxY, width: $0.width, height: $0.height)
                        },
                        preferences: self.preferences)
                },
                resolve: { reading in
                    tracker.geometry(
                        observedTopLeftBar: reading.topLeftBar,
                        preferences: reading.preferences,
                        screens: self.screens,
                        now: self.now)
                },
                resumed: { tracker.skipTime($0) },
                now: { self.now },
                pollInterval: 3600,
                centers: DockGeometryMonitor.NotificationCenters(
                    app: NotificationCenter(), workspace: NotificationCenter(), distributed: NotificationCenter()))
        }
    }

    /// A 15-inch MacBook Air's screen.
    nonisolated static let builtIn = DockScreen(
        id: 1,
        frame: CGRect(x: 0, y: 0, width: 1710, height: 1107),
        visibleFrame: CGRect(x: 0, y: 0, width: 1710, height: 1074))
    nonisolated static let external = DockScreen(
        id: 2,
        frame: CGRect(x: 1710, y: -200, width: 2560, height: 1440),
        visibleFrame: CGRect(x: 1710, y: -200, width: 2560, height: 1415))

    let monitor: DockGeometryMonitor
    let usage: DockPanelController
    let widgets: DockPanelController
    var preferences: DockPanelPreferences {
        didSet { self.apply() }
    }

    init(_ world: World, preferences: DockPanelPreferences) {
        self.monitor = world.makeMonitor()
        self.preferences = preferences
        let group = DockPanelController.Group()
        self.usage = DockPanelController(
            content: .usage,
            configuration: preferences.usageConfiguration,
            geometryMonitor: self.monitor,
            group: group)
        self.widgets = DockPanelController(
            content: .widgets,
            configuration: preferences.widgetConfiguration,
            geometryMonitor: self.monitor,
            group: group)
        for panel in [self.usage, self.widgets] {
            panel.windowForTesting.alphaValue = 0
            panel.animate = { window, frame, completion in
                window.setFrame(frame, display: false)
                completion()
            }
        }
        self.usage.onPlacementChanged = { [weak self] in self?.preferences.usagePlacement = $0 }
        self.widgets.onPlacementChanged = { [weak self] in self?.preferences.placeWidgets(at: $0) }
    }

    func apply() {
        self.usage.configuration = self.preferences.usageConfiguration
        self.widgets.configuration = self.preferences.widgetConfiguration
        if self.preferences.showsUsagePanel { self.usage.show() } else { self.usage.hide() }
        if self.preferences.showsSystemStatsPanel { self.widgets.show() } else { self.widgets.hide() }
    }

    func hide() {
        self.usage.hide()
        self.widgets.hide()
    }

    /// Reads the Dock until what the panels show follows from it: a thickness counts from its second reading.
    func settle() async {
        for _ in 0..<2 {
            self.monitor.refresh()
            // The limit only ends a wait that would never end; a slow Mac takes as long as it needs.
            let deadline = ContinuousClock.now + .seconds(60)
            while self.monitor.isReading, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
    }

    /// Drags a panel so its start along the Dock's axis lands at `origin`, and lets go.
    func drop(_ panel: DockPanelController, at origin: CGFloat) {
        let isHorizontal = panel.geometry?.preferences.edge.isHorizontal ?? true
        let distance = origin - (isHorizontal ? panel.frame.minX : panel.frame.minY)
        let view = panel.contentViewForTesting
        view.onDragBegan?()
        view.onDragMoved?(CGSize(width: distance, height: distance))
        view.onDragEnded?()
    }

    /// Drags a panel to about where `placement` would put it, and lets go.
    func drop(_ panel: DockPanelController, at placement: DockPanelPlacement) {
        guard let geometry = panel.geometry else { return }
        let isHorizontal = geometry.preferences.edge.isHorizontal
        let length = isHorizontal ? panel.frame.width : panel.frame.height
        let target = DockPanelPlacementResolver.frame(
            length: length, placement: placement, allowsAlternateEnd: false, geometry: geometry)
        self.drop(panel, at: (isHorizontal ? target.minX : target.minY) + 10)
    }

    var overlaps: Bool {
        self.usage.windowForTesting.isVisible && self.widgets.windowForTesting.isVisible
            && self.usage.frame.intersects(self.widgets.frame)
    }

    /// A Dock of 33 pt icons centered on an edge of `screen`.
    nonisolated static func bar(
        _ edge: DockEdge,
        length: CGFloat,
        tileSize: CGFloat = 33,
        on screen: DockScreen = DockPanelPair.builtIn) -> CGRect
    {
        let thickness = DockPanelMetrics(tileSize: tileSize).thickness
        let frame = screen.frame
        return switch edge {
        case .bottom: CGRect(x: frame.midX - length / 2, y: frame.minY + 5, width: length, height: thickness)
        case .left: CGRect(x: frame.minX + 5, y: frame.midY - length / 2, width: thickness, height: length)
        case .right:
            CGRect(x: frame.maxX - 5 - thickness, y: frame.midY - length / 2, width: thickness, height: length)
        }
    }

    /// 33 pt icons, Match Dock size, a usage panel six icons wide, and room for both panels beside the Dock.
    static func shown(_ edge: DockEdge = .bottom, length: CGFloat? = nil) async -> (World, DockPanelPair) {
        let world = World()
        world.preferences = DockPreferences(tileSize: 33, edge: edge)
        world.bar = Self.bar(edge, length: length ?? (edge.isHorizontal ? 700 : 500))
        let pair = DockPanelPair(world, preferences: DockPanelPreferences(usageWidthInTiles: 6, matchesDockSize: true))
        pair.apply()
        await pair.settle()
        return (world, pair)
    }
}

@MainActor
struct DockPanelPairTests {
    private nonisolated static let edges: [DockEdge] = [.bottom, .left, .right]

    @Test(arguments: Self.edges)
    func `a widget strip dropped on the usage panel's end swaps the two`(edge: DockEdge) async {
        let (_, pair) = await DockPanelPair.shown(edge)
        defer { pair.hide() }
        #expect(!pair.overlaps)
        for (widgets, usage) in [
            (DockPanelPlacement.dockTrailing, DockPanelPlacement.dockLeading),
            (.dockLeading, .dockTrailing),
        ] {
            pair.drop(pair.widgets, at: widgets)
            #expect(pair.widgets.configuration.placement == widgets)
            #expect(pair.preferences.usagePlacement == usage)
            #expect(pair.usage.configuration.placement == usage)
            #expect(!pair.overlaps)
            await pair.settle()
            #expect(!pair.overlaps)
        }
    }

    @Test
    func `a widget strip dropped back on its own end changes nothing`() async {
        let (_, pair) = await DockPanelPair.shown()
        defer { pair.hide() }
        let before = (pair.usage.frame, pair.widgets.frame)
        pair.drop(pair.widgets, at: pair.widgets.frame.minX - 20)
        #expect(pair.usage.frame == before.0)
        #expect(pair.widgets.frame == before.1)
        #expect(pair.preferences.usagePlacement == .dockTrailing)
        #expect(pair.preferences.systemStatsPlacement == .dockLeading)
    }
}
