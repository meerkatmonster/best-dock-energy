import Foundation

extension UsageStore {
    /// The longest Adaptive waits while someone can see the usage panel. Upstream stretches to 30 minutes once its
    /// menu has been closed for a while, but the panel shows the figures all the time.
    nonisolated static let tokenBarWatchedPanelDelay: TimeInterval = 5 * 60

    /// Adaptive's delay in seconds, at most five minutes while the usage panel is watched. Low Power Mode and a hot
    /// Mac keep upstream's longer wait.
    func tokenBarAdaptiveDelay(for decision: AdaptiveRefreshPolicy.Decision) -> TimeInterval {
        Self.tokenBarAdaptiveDelay(for: decision, isPanelWatched: self.tokenBarIsUsagePanelWatched?() ?? false)
    }

    nonisolated static func tokenBarAdaptiveDelay(
        for decision: AdaptiveRefreshPolicy.Decision,
        isPanelWatched: Bool) -> TimeInterval
    {
        let delay = TimeInterval(decision.delay.components.seconds)
        guard isPanelWatched, decision.reason != .constrained else { return delay }
        return min(delay, self.tokenBarWatchedPanelDelay)
    }
}
