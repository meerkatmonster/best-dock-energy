import Foundation

/// How a Token Bar build uses Sparkle, once `Scripts/package_tokenbar.sh` has been given an update feed and a public
/// key of our own. Without them (the default) the bundle names no feed, and Sparkle is never started.
///
/// Upstream checks and installs automatically unless told not to. Here nothing happens until the user agrees: the
/// bundle leaves `SUEnableAutomaticChecks` out, so Sparkle asks, and no saved or default choice may answer for them.
enum TokenBarUpdates {
    /// The setting behind About's "Check for updates automatically". Token Bar uses Sparkle's own, which its question
    /// writes too, so the switch is off until the user agrees in either place.
    static func automaticChecksKey(isTokenBar: Bool = TokenBarFeatures.isEnabled) -> String {
        isTokenBar ? "SUEnableAutomaticChecks" : "autoUpdateEnabled"
    }

    /// What About shows for automatic checks and installs while nothing was chosen.
    static func automaticDefault(isTokenBar: Bool = TokenBarFeatures.isEnabled) -> Bool {
        !isTokenBar
    }

    /// Releases have no beta channel, so none is offered or accepted, whatever an earlier setting says.
    static func allowedChannels(
        for channel: UpdateChannel = .current,
        isTokenBar: Bool = TokenBarFeatures.isEnabled) -> Set<String>
    {
        isTokenBar ? [] : channel.allowedSparkleChannels
    }

    /// Whether the bundle names our own feed: over https, signed as a whole, with a key that is not CodexBar's.
    static func isOwnFeed(_ feed: URL, infoDictionary: [String: Any]?) -> Bool {
        guard feed.scheme?.lowercased() == "https",
              let key = infoDictionary?["SUPublicEDKey"] as? String,
              Data(base64Encoded: key)?.count == 32,
              key != self.upstreamPublicKey
        else { return false }
        return infoDictionary?["SURequireSignedFeed"] as? Bool == true
    }

    /// CodexBar's public update key, from `Scripts/package_app.sh`. An update signed with it is CodexBar itself.
    static let upstreamPublicKey = "AGCY8w5vHirVfGGDGc8Szc5iuOqupZSh9pMj/Qs67XI="
}

extension UpdaterPreferenceSync {
    /// Applies a saved check preference at launch and when About opens. A Token Bar build does neither: writing any
    /// value would count as the user's answer, and Sparkle would never ask.
    static func applySavedChecks(
        _ enabled: Bool,
        to updater: UpdaterProviding,
        isTokenBar: Bool = TokenBarFeatures.isEnabled)
    {
        guard !isTokenBar else { return }
        self.applyAutomaticChecks(enabled, to: updater)
    }
}
