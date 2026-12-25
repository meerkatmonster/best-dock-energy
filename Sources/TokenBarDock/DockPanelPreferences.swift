import AppKit

/// How large the panels are drawn. Each is a smallest icon size to lay out for; a Dock with larger icons wins.
public enum DockPanelSize: Hashable, Sendable, CaseIterable {
    /// Readable beside a small Dock.
    case standard
    /// The Dock's own size, however small.
    case matchDock
    /// Bigger text, for more room beside the Dock.
    case large

    public var minimumTileSize: CGFloat {
        switch self {
        case .standard: DockPanelConfiguration.readableTileSize
        case .matchDock: 0
        case .large: DockPanelConfiguration.largeTileSize
        }
    }
}

/// The user's Dock panel choices, persisted in user defaults.
public struct DockPanelPreferences: Equatable, Sendable {
    public var showsUsagePanel: Bool
    /// The widget strip at the Dock's other end.
    public var showsSystemStatsPanel: Bool
    /// Every widget, in priority order. The first entries are kept longest when the Dock is crowded.
    public var widgetOrder: [DockWidgetKind]
    /// Widgets the user has switched off.
    public var hiddenWidgets: Set<DockWidgetKind>
    /// Preferred width of the usage panel, in Dock icons.
    public var usageWidthInTiles: Int
    /// Where the usage panel parks. ``placeUsage(at:)`` moves it.
    public internal(set) var usagePlacement: DockPanelPlacement
    /// The widget strip's own place. Nil until one is needed: it then takes the Dock's end the usage panel leaves.
    /// ``systemStatsPlacement`` is where it goes, and ``placeWidgets(at:)`` moves it.
    public internal(set) var widgetsPlacement: DockPanelPlacement?
    public var style: DockPanelStyle
    public var showsOverFullScreenApps: Bool
    public var shrinksWhenCrowded: Bool
    /// Follow the Dock's icon size exactly, even when the Dock is set very small.
    public var matchesDockSize: Bool
    /// The zone the world clock widget follows, as a `TimeZone` identifier.
    public var worldClockTimeZoneIdentifier: String
    /// Sample memory and disk use for the "Is this Mac enough?" advice. Turning it off keeps the stored history.
    public var recordsCapacityHistory: Bool
    /// Keep each day's peak temperature from the temperature widget's readings. Turning it off keeps what is stored.
    public var recordsTemperatureHistory: Bool
    /// Mark on each quota bar where an even pace would be by now.
    public var showsExpectedPace = false
    /// What the usage panel shows beside the counts of agents and subagents, where it is seven icons wide.
    public var agentsExtra = DockAgentsExtra.peaks
    /// Draw both panels larger. Stored apart from ``matchesDockSize``, which wins, so a version from before this
    /// setting still reads the size it knows.
    var usesLargeSize = false

    public var size: DockPanelSize {
        get { self.matchesDockSize ? .matchDock : self.usesLargeSize ? .large : .standard }
        set {
            self.matchesDockSize = newValue == .matchDock
            self.usesLargeSize = newValue == .large
        }
    }

    public init(
        showsUsagePanel: Bool = true,
        showsSystemStatsPanel: Bool = true,
        usageWidthInTiles: Int = 2,
        usagePlacement: DockPanelPlacement = .dockTrailing,
        style: DockPanelStyle = .glass,
        showsOverFullScreenApps: Bool = false,
        shrinksWhenCrowded: Bool = true,
        matchesDockSize: Bool = false,
        widgetOrder: [DockWidgetKind] = DockWidgetKind.defaultOrder,
        hiddenWidgets: Set<DockWidgetKind> = DockWidgetKind.hiddenByDefault.union(DockWidgetKind.offOnFreshInstall),
        worldClockTimeZoneIdentifier: String = DockWorldClock.defaultTimeZoneIdentifier,
        recordsCapacityHistory: Bool = true,
        recordsTemperatureHistory: Bool = true)
    {
        self.showsUsagePanel = showsUsagePanel
        self.showsSystemStatsPanel = showsSystemStatsPanel
        self.usageWidthInTiles = usageWidthInTiles
        self.usagePlacement = usagePlacement
        self.style = style
        self.showsOverFullScreenApps = showsOverFullScreenApps
        self.shrinksWhenCrowded = shrinksWhenCrowded
        self.matchesDockSize = matchesDockSize
        self.widgetOrder = Self.completeOrder(widgetOrder)
        self.hiddenWidgets = hiddenWidgets
        self.worldClockTimeZoneIdentifier = worldClockTimeZoneIdentifier
        self.recordsCapacityHistory = recordsCapacityHistory
        self.recordsTemperatureHistory = recordsTemperatureHistory
    }

    /// The switched-on widgets in priority order.
    public var enabledWidgets: [DockWidgetKind] {
        self.widgetOrder.filter { !self.hiddenWidgets.contains($0) }
    }

    /// Whether the CPU temperature is read and shown: the temperature widget's switch.
    public var showsTemperature: Bool {
        get { !self.hiddenWidgets.contains(.temperature) }
        set {
            if newValue {
                self.hiddenWidgets.remove(.temperature)
            } else {
                self.hiddenWidgets.insert(.temperature)
            }
        }
    }

    /// Removes duplicates and appends any widget missing from a stored order, so a widget introduced
    /// in a later version appears instead of vanishing. It joins at the lowest priority: the user's
    /// own ranking is never reshuffled on their behalf.
    static func completeOrder(_ order: [DockWidgetKind]) -> [DockWidgetKind] {
        var seen = Set<DockWidgetKind>()
        let unique = order.filter { seen.insert($0).inserted }
        return unique + DockWidgetKind.defaultOrder.filter { !seen.contains($0) }
    }

    private enum Key {
        static let showsUsagePanel = "tokenBarDockShowsUsagePanel"
        static let showsSystemStatsPanel = "tokenBarDockShowsSystemStatsPanel"
        static let usageWidthInTiles = "tokenBarDockUsageWidthInTiles"
        static let usagePlacement = "tokenBarDockUsagePlacement"
        static let widgetsPlacement = "tokenBarDockWidgetsPlacement"
        static let style = "tokenBarDockStyle"
        static let showsOverFullScreenApps = "tokenBarDockShowsOverFullScreenApps"
        static let shrinksWhenCrowded = "tokenBarDockShrinksWhenCrowded"
        static let matchesDockSize = "tokenBarDockMatchesDockSize"
        static let usesLargeSize = "tokenBarDockUsesLargeSize"
        static let widgetOrder = "tokenBarDockWidgetOrder"
        static let hiddenWidgets = "tokenBarDockHiddenWidgets"
        static let worldClockTimeZone = "tokenBarDockWorldClockTimeZone"
        static let recordsCapacityHistory = "tokenBarDockRecordsCapacityHistory"
        static let recordsTemperatureHistory = "tokenBarDockRecordsTemperatureHistory"
        static let showsExpectedPace = "tokenBarDockShowsExpectedPace"
        static let agentsExtra = "tokenBarDockAgentsExtra"
    }

    public static func load(from defaults: UserDefaults = .standard) -> DockPanelPreferences {
        var preferences = DockPanelPreferences()
        func bool(_ key: String, default fallback: Bool) -> Bool {
            defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
        }
        preferences.showsUsagePanel = bool(Key.showsUsagePanel, default: preferences.showsUsagePanel)
        preferences.showsSystemStatsPanel = bool(
            Key.showsSystemStatsPanel,
            default: preferences.showsSystemStatsPanel)
        preferences.showsOverFullScreenApps = bool(
            Key.showsOverFullScreenApps,
            default: preferences.showsOverFullScreenApps)
        preferences.shrinksWhenCrowded = bool(Key.shrinksWhenCrowded, default: preferences.shrinksWhenCrowded)
        preferences.matchesDockSize = bool(Key.matchesDockSize, default: preferences.matchesDockSize)
        preferences.usesLargeSize = bool(Key.usesLargeSize, default: preferences.usesLargeSize)
        preferences.recordsCapacityHistory = bool(
            Key.recordsCapacityHistory,
            default: preferences.recordsCapacityHistory)
        preferences.recordsTemperatureHistory = bool(
            Key.recordsTemperatureHistory,
            default: preferences.recordsTemperatureHistory)
        preferences.showsExpectedPace = bool(Key.showsExpectedPace, default: preferences.showsExpectedPace)
        if let extra = defaults.string(forKey: Key.agentsExtra).flatMap(DockAgentsExtra.init(rawValue:)) {
            preferences.agentsExtra = extra
        }
        if defaults.object(forKey: Key.usageWidthInTiles) != nil {
            let range = DockPanelConfiguration.widthRange
            preferences.usageWidthInTiles = min(
                range.upperBound,
                max(range.lowerBound, defaults.integer(forKey: Key.usageWidthInTiles)))
        }
        if let stored = defaults.string(forKey: Key.usagePlacement),
           let placement = DockPanelPlacement(storageValue: stored)
        {
            preferences.usagePlacement = placement
        }
        preferences.widgetsPlacement = defaults.string(forKey: Key.widgetsPlacement)
            .flatMap(DockPanelPlacement.init(storageValue:))
        if let stored = defaults.string(forKey: Key.style), let style = DockPanelStyle(rawValue: stored) {
            preferences.style = style
        }
        // An install that never saved its widget choices has been showing the ones now off for fresh installs.
        if defaults.object(forKey: Key.widgetOrder) == nil, defaults.object(forKey: Key.hiddenWidgets) == nil,
           self.ranBefore(defaults)
        {
            preferences.hiddenWidgets.subtract(DockWidgetKind.offOnFreshInstall)
        }
        // Widgets the stored order already knew about. The rest are new since that order was saved.
        var storedKinds = Set<DockWidgetKind>()
        if let stored = defaults.stringArray(forKey: Key.widgetOrder) {
            let kinds = stored.compactMap(DockWidgetKind.init(rawValue:))
            storedKinds = Set(kinds)
            preferences.widgetOrder = Self.completeOrder(kinds)
        }
        if let stored = defaults.stringArray(forKey: Key.hiddenWidgets) {
            preferences.hiddenWidgets = Set(stored.compactMap(DockWidgetKind.init(rawValue:)))
        }
        // A stored hidden list predates any widget it does not mention. Off-by-default widgets the
        // user has never seen stay off until they turn them on.
        preferences.hiddenWidgets.formUnion(DockWidgetKind.hiddenByDefault.subtracting(storedKinds))
        if let stored = defaults.string(forKey: Key.worldClockTimeZone), DockWorldClock.isValid(stored) {
            preferences.worldClockTimeZoneIdentifier = stored
        }
        return preferences
    }

    /// Every earlier launch of the panels recorded Accessibility trust; the first builds, only when they asked for
    /// it, which a first launch did.
    private static func ranBefore(_ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: DockAccessibilityRecord.hasAskedKey) != nil
    }

    /// Writes down the widgets this install starts with, once. Call it before the panels first run: after that,
    /// a fresh install and an older one look alike.
    public static func recordWidgetChoices(in defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: Key.widgetOrder) == nil else { return }
        let preferences = self.load(from: defaults)
        defaults.set(preferences.widgetOrder.map(\.rawValue), forKey: Key.widgetOrder)
        defaults.set(preferences.hiddenWidgets.map(\.rawValue).sorted(), forKey: Key.hiddenWidgets)
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(self.showsUsagePanel, forKey: Key.showsUsagePanel)
        defaults.set(self.showsSystemStatsPanel, forKey: Key.showsSystemStatsPanel)
        defaults.set(self.usageWidthInTiles, forKey: Key.usageWidthInTiles)
        defaults.set(self.usagePlacement.storageValue, forKey: Key.usagePlacement)
        // Nil removes it.
        defaults.set(self.widgetsPlacement?.storageValue, forKey: Key.widgetsPlacement)
        defaults.set(self.style.rawValue, forKey: Key.style)
        defaults.set(self.showsOverFullScreenApps, forKey: Key.showsOverFullScreenApps)
        defaults.set(self.shrinksWhenCrowded, forKey: Key.shrinksWhenCrowded)
        defaults.set(self.matchesDockSize, forKey: Key.matchesDockSize)
        defaults.set(self.usesLargeSize, forKey: Key.usesLargeSize)
        defaults.set(self.widgetOrder.map(\.rawValue), forKey: Key.widgetOrder)
        defaults.set(self.hiddenWidgets.map(\.rawValue).sorted(), forKey: Key.hiddenWidgets)
        defaults.set(self.worldClockTimeZoneIdentifier, forKey: Key.worldClockTimeZone)
        defaults.set(self.recordsCapacityHistory, forKey: Key.recordsCapacityHistory)
        defaults.set(self.recordsTemperatureHistory, forKey: Key.recordsTemperatureHistory)
        defaults.set(self.showsExpectedPace, forKey: Key.showsExpectedPace)
        defaults.set(self.agentsExtra.rawValue, forKey: Key.agentsExtra)
    }

    /// Where the widget strip parks: its own place, unless that is the end the usage panel hugs, as a stored one can
    /// be. It keeps to the other end then.
    public var systemStatsPlacement: DockPanelPlacement {
        if let widgetsPlacement, widgetsPlacement.isFree || widgetsPlacement != self.usagePlacement {
            return widgetsPlacement
        }
        return self.usagePlacement == .dockLeading ? .dockTrailing : .dockLeading
    }

    /// The user put the usage panel at `placement`, by dropping it there, in its menu or in Settings. The widget strip
    /// moves only when that is its end of the Dock: it then goes to the other one, for good.
    public mutating func placeUsage(at placement: DockPanelPlacement) {
        var strip = self.systemStatsPlacement
        self.usagePlacement = placement
        if !placement.isFree, placement == strip {
            strip = placement == .dockLeading ? .dockTrailing : .dockLeading
        }
        // A strip that never had a place of its own gets one only if it would move without it.
        if self.widgetsPlacement != nil || self.systemStatsPlacement != strip {
            self.widgetsPlacement = strip
        }
    }

    /// The same for the widget strip.
    public mutating func placeWidgets(at placement: DockPanelPlacement) {
        self.widgetsPlacement = placement
        guard !placement.isFree, placement == self.usagePlacement else { return }
        self.usagePlacement = placement == .dockLeading ? .dockTrailing : .dockLeading
    }

    public var usageConfiguration: DockPanelConfiguration {
        DockPanelConfiguration(
            widthInTiles: self.usageWidthInTiles,
            placement: self.usagePlacement,
            style: self.style,
            showsOverFullScreenApps: self.showsOverFullScreenApps,
            // With both panels up, each keeps to its own end of the Dock.
            allowsAlternateEnd: !self.showsSystemStatsPanel,
            shrinksWhenCrowded: self.shrinksWhenCrowded,
            minimumTileSize: self.size.minimumTileSize)
    }

    public var widgetConfiguration: DockPanelConfiguration {
        DockPanelConfiguration(
            placement: self.systemStatsPlacement,
            style: self.style,
            showsOverFullScreenApps: self.showsOverFullScreenApps,
            // The strip never jumps ends: it drops widgets instead.
            allowsAlternateEnd: false,
            shrinksWhenCrowded: self.shrinksWhenCrowded,
            minimumTileSize: self.size.minimumTileSize,
            widgetKinds: self.enabledWidgets,
            worldClockTimeZoneIdentifier: self.worldClockTimeZoneIdentifier)
    }
}

/// A menu item that runs a closure, for menus built in code.
@MainActor
public final class DockMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    public init(title: String, isOn: Bool = false, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(self.runHandler), keyEquivalent: "")
        self.target = self
        self.state = isOn ? .on : .off
    }

    @available(*, unavailable)
    public required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func runHandler() {
        self.handler()
    }
}
