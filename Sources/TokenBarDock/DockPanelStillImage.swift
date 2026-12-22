import AppKit

/// The panels' own drawing without a window, a Dock or a screen: for the demo's README picture.
/// `package`: the app does not use it.
@MainActor
package enum DockPanelStillImage {
    package static func usage(_ snapshot: DockPanelSnapshot, tiles: Int, metrics: DockPanelMetrics, now: Date)
        -> NSView
    {
        let view = DockUsageContentView(frame: CGRect(origin: .zero, size: metrics.size(tiles: tiles, edge: .bottom)))
        view.metrics = metrics
        view.now = { now }
        view.snapshot = snapshot
        return view
    }

    package static func widgets(
        _ kinds: [DockWidgetKind],
        readings: [SystemStatsSnapshot],
        calendar: DockCalendarSnapshot,
        metrics: DockPanelMetrics,
        now: Date) -> NSView
    {
        let width = DockWidgetLayout.length(for: kinds, metrics: metrics)
        let view = DockWidgetsContentView(frame: CGRect(x: 0, y: 0, width: width, height: metrics.thickness))
        view.metrics = metrics
        view.now = { now }
        view.kinds = kinds
        view.history = readings.reduce(into: SystemStatsHistory()) { $0.append($1) }
        view.snapshot = readings.last ?? SystemStatsSnapshot()
        view.calendar = calendar
        return view
    }
}
