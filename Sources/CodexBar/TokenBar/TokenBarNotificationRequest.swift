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
    static func alertsOn(in settings: SettingsStore) -> Set<String> {
        let switches = [
            "credentialExpiry": settings.credentialExpiryNotificationsEnabled,
            "sessionQuota": settings.sessionQuotaNotificationsEnabled,
            "quotaWarning": settings.quotaWarningNotificationsEnabled,
            "predictivePace": settings.predictivePaceWarningNotificationsEnabled,
            "limitReset": settings.limitResetNotificationsEnabled,
            "codexResetCredit": settings.codexResetCreditExpiryNotificationsEnabled,
            "upcomingReset": settings.upcomingResetNotificationsEnabled,
        ]
        return Set(switches.filter(\.value).keys)
    }

    /// Asks through `request` each time an alert goes from off to on. The alerts on at launch ask for nothing.
    func follow(
        _ settings: SettingsStore,
        request: @escaping @MainActor () -> Void = { AppNotifications.shared.requestAuthorizationOnStartup() })
    {
        guard !self.isStarted else { return }
        self.isStarted = true
        self.alertsOn = Self.alertsOn(in: settings)
        self.observe(settings, request: request)
    }

    private func observe(_ settings: SettingsStore, request: @escaping @MainActor () -> Void) {
        let alertsOn = withObservationTracking {
            Self.alertsOn(in: settings)
        } onChange: { [weak self, weak settings] in
            Task { @MainActor in
                guard let self, let settings else { return }
                self.observe(settings, request: request)
            }
        }
        defer { self.alertsOn = alertsOn }
        if !alertsOn.isSubset(of: self.alertsOn) { request() }
    }
}
