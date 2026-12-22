import CodexBarCore
import Foundation

/// Pace warnings in Token Bar: on from the start in a fresh install, and only after two readings in a row. Every
/// install that was already in use, an upgraded one included, keeps upstream's behaviour, as do upstream builds.
enum TokenBarPaceWarnings {
    /// Written once, by the first launch of a fresh install. Upstream's own key still means the user has chosen.
    static let onByDefaultKey = "tokenBarPaceWarningsOnByDefault"
    static let choiceKey = "predictivePaceWarningNotificationsEnabled"
    /// Keys that any earlier launch has written.
    private static let earlierLaunchKeys = ["refreshFrequency", "tokenBarDockHasRequestedAccessibility"]

    /// Call before the first launch writes any setting, or it looks like an install in use.
    static func noteLaunch(userDefaults: UserDefaults, hadPreviousInstallationState: Bool) {
        guard TokenBarBuild.isCurrentProcess, !hadPreviousInstallationState,
              userDefaults.object(forKey: self.choiceKey) == nil,
              self.earlierLaunchKeys.allSatisfy({ userDefaults.object(forKey: $0) == nil })
        else { return }
        userDefaults.set(true, forKey: self.onByDefaultKey)
    }

    static func isOnByDefault(_ userDefaults: UserDefaults) -> Bool {
        TokenBarBuild.isCurrentProcess && userDefaults.bool(forKey: self.onByDefaultKey)
    }

    /// A warning nobody turned on sounds only with its notification, so it is silent while notifications are not
    /// allowed.
    static func playsSoundAtOnce(_ userDefaults: UserDefaults = .standard) -> Bool {
        !self.isOnByDefault(userDefaults) || userDefaults.object(forKey: self.choiceKey) != nil
    }
}

/// First at-risk readings, waiting for the next one to agree.
struct TokenBarPaceWarningConfirmations {
    private var firstSeen: [PredictivePaceWarningStateKey: Date] = [:]

    /// Whether this reading may go on to upstream's own check. False only for an at-risk reading that no earlier one
    /// in the same quota period supports. A healthy reading starts the count again.
    mutating func confirms(_ key: PredictivePaceWarningStateKey, isAtRisk: Bool, observedAt: Date) -> Bool {
        let earlier = self.firstSeen.filter { other, _ in
            other.provider == key.provider && other.accountDiscriminator == key.accountDiscriminator
                && other.window == key.window
        }
        earlier.keys.forEach { self.firstSeen[$0] = nil }
        guard isAtRisk else { return true }
        let first = earlier.filter { $0.key.resetWindow.belongsToSameCycle(as: key.resetWindow) }.values.min()
        self.firstSeen[key] = first ?? observedAt
        // The same reading handled twice is still one reading.
        return first.map { observedAt > $0 } ?? false
    }

    mutating func removeAll(for provider: UsageProvider) {
        self.firstSeen = self.firstSeen.filter { $0.key.provider != provider }
    }
}

extension UsageStore {
    func tokenBarConfirmsPaceWarning(
        _ key: PredictivePaceWarningStateKey,
        pace: UsagePace,
        observedAt: Date) -> Bool
    {
        guard TokenBarPaceWarnings.isOnByDefault(self.settings.userDefaults) else { return true }
        return self.tokenBarPaceWarningConfirmations.confirms(
            key,
            isAtRisk: PredictivePaceWarningNotificationLogic.shouldNotify(pace: pace),
            observedAt: observedAt)
    }
}
