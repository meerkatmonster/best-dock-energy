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
        self.usage.onPlacementChanged = { [weak self] in self?.preferences.placeUsage(at: $0) }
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

    // MARK: - The widget strip where the user dropped it

    /// The place along the Dock's edge a panel starts at.
    private static func start(_ panel: DockPanelController) -> CGFloat {
        panel.geometry?.preferences.edge.isHorizontal == false ? panel.frame.minY : panel.frame.minX
    }

    private static func defaults() throws -> (UserDefaults, String) {
        let name = "DockPanelPairTests.\(UUID().uuidString)"
        return try (#require(UserDefaults(suiteName: name)), name)
    }

    @Test(arguments: Self.edges)
    func `the widget strip stays where it was dropped through settings, Dock changes and a relaunch`(
        edge: DockEdge) async throws
    {
        // Short enough a Dock that the strip has room to move on its own side.
        let (world, pair) = await DockPanelPair.shown(edge, length: edge.isHorizontal ? 600 : 300)
        defer { pair.hide() }
        if !edge.isHorizontal {
            pair.preferences.hiddenWidgets = Set(DockWidgetKind.allCases).subtracting([.cpu, .memory, .gpu])
        }
        let kinds = pair.widgets.visibleWidgetKinds
        let spot = Self.start(pair.widgets) + (edge.isHorizontal ? -60 : 60)
        pair.drop(pair.widgets, at: spot)
        #expect(pair.preferences.systemStatsPlacement.isFree)
        // Window frames are whole points.
        #expect(abs(Self.start(pair.widgets) - spot) <= 1)
        #expect(pair.widgets.visibleWidgetKinds == kinds)
        let dropped = pair.widgets.frame

        pair.preferences.showsExpectedPace.toggle()
        pair.preferences.usageWidthInTiles = 4
        #expect(pair.widgets.frame == dropped)

        // A Dock over the spot moves the strip aside, on its own row, until the Dock is shorter again.
        let bar = world.bar
        world.bar = DockPanelPair.bar(edge, length: edge.isHorizontal ? 1000 : 640)
        await pair.settle()
        let crowded = try #require(world.bar)
        #expect(!pair.widgets.frame.intersects(crowded))
        #expect(!pair.overlaps)
        world.bar = bar
        await pair.settle()
        #expect(pair.widgets.frame == dropped)

        let (defaults, name) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        pair.preferences.save(to: defaults)
        let relaunched = DockPanelPair(world, preferences: DockPanelPreferences.load(from: defaults))
        defer { relaunched.hide() }
        relaunched.apply()
        await relaunched.settle()
        #expect(relaunched.widgets.frame == dropped)
        #expect(relaunched.usage.frame == pair.usage.frame)

        // The way back.
        pair.preferences.placeWidgets(at: .dockLeading)
        #expect(pair.widgets.configuration.placement == .dockLeading)
        #expect(pair.preferences.usagePlacement == .dockTrailing)
    }

    @Test(arguments: Self.edges)
    func `the panels never cover each other, whichever is dropped last and wherever`(edge: DockEdge) async {
        let (world, pair) = await DockPanelPair.shown(edge)
        defer { pair.hide() }
        let screen = DockPanelPair.builtIn.frame
        let span = edge.isHorizontal ? screen.width : screen.height
        for first in stride(from: 0, through: span, by: span / 9) {
            for second in stride(from: 0, through: span, by: span / 9) {
                for (one, other) in [(pair.usage, pair.widgets), (pair.widgets, pair.usage)] {
                    pair.drop(one, at: first)
                    #expect(!pair.overlaps, "\(one.content) at \(first)")
                    pair.drop(other, at: second)
                    #expect(!pair.overlaps, "\(one.content) at \(first), then \(other.content) at \(second)")
                    for panel in [one, other] {
                        #expect(world.bar.map(panel.frame.intersects) == false)
                        #expect(screen.contains(panel.frame))
                    }
                }
            }
        }
    }

    @Test
    func `the widget strip returns to where it was dropped once the usage panel leaves`() async {
        let (_, pair) = await DockPanelPair.shown()
        defer { pair.hide() }
        pair.drop(pair.widgets, at: 20)
        let dropped = pair.widgets.frame
        let placement = pair.preferences.widgetsPlacement
        pair.drop(pair.usage, at: 100)
        #expect(pair.usage.configuration.placement.isFree)
        #expect(!pair.overlaps)
        #expect(pair.widgets.frame != dropped)
        #expect(pair.preferences.widgetsPlacement == placement)
        pair.drop(pair.usage, at: DockPanelPlacement.dockTrailing)
        #expect(pair.widgets.frame == dropped)
    }

    @Test(arguments: [500, 700, 900] as [CGFloat])
    func `after two swaps the usage panel goes where it is dropped and the widget strip stays`(
        length: CGFloat) async throws
    {
        let (world, pair) = await DockPanelPair.shown(length: length)
        defer { pair.hide() }
        pair.drop(pair.widgets, at: DockPanelPlacement.dockTrailing)
        #expect(pair.preferences.usagePlacement == .dockLeading)
        pair.drop(pair.usage, at: DockPanelPlacement.dockTrailing)
        #expect(pair.preferences.usagePlacement == .dockTrailing)
        #expect(pair.preferences.systemStatsPlacement == .dockLeading)
        let strip = pair.widgets.frame

        let spot = pair.usage.frame.minX + 60
        pair.drop(pair.usage, at: spot)
        #expect(pair.preferences.usagePlacement.isFree)
        #expect(abs(pair.usage.frame.minX - spot) <= 1)
        #expect(pair.widgets.frame == strip)

        let (defaults, name) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        pair.preferences.save(to: defaults)
        let relaunched = DockPanelPair(world, preferences: DockPanelPreferences.load(from: defaults))
        defer { relaunched.hide() }
        relaunched.apply()
        await relaunched.settle()
        #expect(relaunched.usage.frame == pair.usage.frame)
        #expect(relaunched.widgets.frame == strip)
    }

    @Test(arguments: [1000, 1200, 1300, 1400] as [CGFloat])
    func `beside a long Dock a usage panel dragged off its end can be dropped back there`(length: CGFloat) async {
        let (world, pair) = await DockPanelPair.shown(length: length)
        defer { pair.hide() }
        let attached = pair.usage.frame
        let strip = pair.widgets.frame
        for end in [DockPanelPlacement.dockTrailing, .dockLeading] {
            // Off the end, into the space above the Dock: wide again.
            pair.drop(pair.usage, at: 700)
            #expect(pair.preferences.usagePlacement.isFree)
            #expect(pair.usage.frame.width > attached.width || length <= 1200)
            pair.drop(pair.usage, at: end)
            #expect(pair.preferences.usagePlacement == end)
            #expect(pair.usage.frame.width == attached.width)
            #expect(pair.usage.frame.minY == attached.minY)
            #expect(world.bar.map(pair.usage.frame.intersects) == false)
            #expect(!pair.overlaps)
        }
        // At the strip's end the two swapped, and swap back.
        pair.drop(pair.usage, at: DockPanelPlacement.dockTrailing)
        #expect(pair.usage.frame == attached)
        #expect(pair.widgets.frame == strip)
    }

    @Test
    func `beside a long Dock a usage panel attaches only near its end`() async {
        let (_, pair) = await DockPanelPair.shown(length: 1300)
        defer { pair.hide() }
        pair.drop(pair.usage, at: 700)
        let corner = DockPanelPair.builtIn.frame.maxX - DockPanelPlacementResolver.screenMargin - pair.usage.frame.width
        pair.drop(pair.usage, at: corner - DockPanelPlacementResolver.snapDistance - 5)
        #expect(pair.preferences.usagePlacement.isFree)
        pair.drop(pair.usage, at: corner - DockPanelPlacementResolver.snapDistance + 5)
        #expect(pair.preferences.usagePlacement == .dockTrailing)
    }

    @Test
    func `an end of the Dock with no room for the usage panel still refuses it`() async {
        // Fourteen points beside the Dock: not one icon fits.
        let (_, crowded) = await DockPanelPair.shown(length: 1650)
        defer { crowded.hide() }
        crowded.drop(crowded.usage, at: 700)
        crowded.drop(crowded.usage, at: 1710)
        #expect(crowded.preferences.usagePlacement.isFree)

        // Room for some of it, but the user chose that it keeps its width.
        let (_, wide) = await DockPanelPair.shown(length: 1300)
        defer { wide.hide() }
        wide.preferences.shrinksWhenCrowded = false
        wide.drop(wide.usage, at: 700)
        wide.drop(wide.usage, at: 1710)
        #expect(wide.preferences.usagePlacement.isFree)
    }

    @Test
    func `the panel moved last wins an end, and the other moves only when its place is needed`() {
        var preferences = DockPanelPreferences(usagePlacement: .free(fraction: 0.1))
        #expect(preferences.systemStatsPlacement == .dockLeading)
        preferences.placeWidgets(at: .dockTrailing)
        #expect(preferences.systemStatsPlacement == .dockTrailing)
        #expect(preferences.usagePlacement == .free(fraction: 0.1))
        // The usage panel needs that end, so the strip goes to the other and stays there.
        preferences.placeUsage(at: .dockTrailing)
        #expect(preferences.systemStatsPlacement == .dockLeading)
        preferences.placeUsage(at: .free(fraction: 0.1))
        #expect(preferences.systemStatsPlacement == .dockLeading)
        // A strip dragged elsewhere is in nobody's way.
        preferences.placeWidgets(at: .free(fraction: 0.8))
        preferences.placeUsage(at: .dockLeading)
        preferences.placeUsage(at: .dockTrailing)
        #expect(preferences.systemStatsPlacement == .free(fraction: 0.8))
    }

    @Test
    func `a widget strip that was never moved stays too when the usage panel leaves its end`() {
        var preferences = DockPanelPreferences()
        // Swapping ends stores nothing: the strip takes the end that is left.
        preferences.placeUsage(at: .dockLeading)
        #expect(preferences.widgetsPlacement == nil)
        #expect(preferences.systemStatsPlacement == .dockTrailing)
        preferences.placeUsage(at: .free(fraction: 0.2))
        #expect(preferences.systemStatsPlacement == .dockTrailing)

        preferences = DockPanelPreferences()
        preferences.placeUsage(at: .free(fraction: 0.9))
        #expect(preferences.widgetsPlacement == nil)
        #expect(preferences.systemStatsPlacement == .dockLeading)
    }

    @Test
    func `an end stored for both panels by an earlier build is put right by the next move`() throws {
        let (defaults, name) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("trailing", forKey: "tokenBarDockUsagePlacement")
        defaults.set("trailing", forKey: "tokenBarDockWidgetsPlacement")
        var preferences = DockPanelPreferences.load(from: defaults)
        #expect(preferences.systemStatsPlacement == .dockLeading)
        preferences.placeUsage(at: .free(fraction: 0.9))
        #expect(preferences.systemStatsPlacement == .dockLeading)
    }

    @Test
    func `without a stored place the widget strip takes the end the usage panel leaves`() throws {
        let (defaults, name) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        for (usage, widgets) in [
            ("leading", DockPanelPlacement.dockTrailing),
            ("trailing", .dockLeading),
            ("free:0.1", .dockLeading),
            ("free:0.9", .dockLeading),
        ] {
            defaults.set(usage, forKey: "tokenBarDockUsagePlacement")
            #expect(DockPanelPreferences.load(from: defaults).widgetsPlacement == nil)
            #expect(DockPanelPreferences.load(from: defaults).systemStatsPlacement == widgets)
        }
        // Saving other settings does not store one, and an unreadable one counts as none.
        DockPanelPreferences().save(to: defaults)
        #expect(defaults.object(forKey: "tokenBarDockWidgetsPlacement") == nil)
        defaults.set("sideways", forKey: "tokenBarDockWidgetsPlacement")
        #expect(DockPanelPreferences.load(from: defaults).widgetsPlacement == nil)
        defaults.set("free:0.25", forKey: "tokenBarDockWidgetsPlacement")
        #expect(DockPanelPreferences.load(from: defaults).systemStatsPlacement == .free(fraction: 0.25))
    }

    @Test
    func `without the Dock's frame a dropped widget strip waits in the nearer corner`() async {
        let (world, pair) = await DockPanelPair.shown()
        defer { pair.hide() }
        pair.drop(pair.widgets, at: 40)
        let dropped = pair.widgets.frame
        world.bar = nil
        // Past the seconds a failed read may keep the last frame.
        for _ in 0..<2 {
            world.now += 60
            await pair.settle()
        }
        #expect(pair.widgets.geometry?.dockBarFrame == nil)
        #expect(pair.widgets.frame.minX == 8)
        #expect(pair.widgets.frame.width < DockPanelPair.builtIn.frame.width / 4)
        #expect(!pair.overlaps)
        world.bar = DockPanelPair.bar(.bottom, length: 700)
        await pair.settle()
        #expect(pair.widgets.frame == dropped)
    }
}
