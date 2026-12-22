import Foundation
import Observation

/// When a Best Dock Energy build asks macOS to allow notifications: not at launch, but when the user turns an alert
/// on, or when the first alert is due (`AppNotifications.post` asks then, and shows the alert once allowed).
@MainActor
final class TokenBarNotificationRequest {
    static let shared = TokenBarNotificationRequest()

    private var alertsOn: Set<String> = []
    private var isStarted = false

    /// Every alert the user can switch, by name.
    static func alertsOn(in settings: SettingsStore, _ dockSettings: TokenBarDockSettings) -> Set<String> {
        let switches = [
            "credentialExpiry": settings.credentialExpiryNotificationsEnabled,
            "sessionQuota": settings.sessionQuotaNotificationsEnabled,
            "quotaWarning": settings.quotaWarningNotificationsEnabled,
            "predictivePace": settings.predictivePaceWarningNotificationsEnabled,
            "limitReset": settings.limitResetNotificationsEnabled,
            "codexResetCredit": settings.codexResetCreditExpiryNotificationsEnabled,
            "upcomingReset": settings.upcomingResetNotificationsEnabled,
            "longOrcaWait": dockSettings.notifiesLongOrcaWaits,
        ]
        return Set(switches.filter(\.value).keys)
    }

    /// Asks through `request` each time an alert goes from off to on. The alerts on at launch ask for nothing.
    func follow(
        _ settings: SettingsStore,
        dockSettings: TokenBarDockSettings = .shared,
        request: @escaping @MainActor () -> Void = { AppNotifications.shared.requestAuthorizationOnStartup() })
    {
        guard !self.isStarted else { return }
        self.isStarted = true
        self.alertsOn = Self.alertsOn(in: settings, dockSettings)
        self.observe(settings, dockSettings, request: request)
    }

    private func observe(
        _ settings: SettingsStore,
        _ dockSettings: TokenBarDockSettings,
        request: @escaping @MainActor () -> Void)
    {
        let alertsOn = withObservationTracking {
            Self.alertsOn(in: settings, dockSettings)
        } onChange: { [weak self, weak settings, weak dockSettings] in
            Task { @MainActor in
                guard let self, let settings, let dockSettings else { return }
                self.observe(settings, dockSettings, request: request)
            }
        }
        defer { self.alertsOn = alertsOn }
        if !alertsOn.isSubset(of: self.alertsOn) { request() }
    }
}
