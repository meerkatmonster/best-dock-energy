import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

/// Pace warnings on by default in a fresh Token Bar install only, after two readings, without a permission request.
@Suite(.serialized)
@MainActor
struct TokenBarPaceWarningTests {
    private final class NotifierSpy: SessionQuotaNotifying {
        var posts: [QuotaWarningWindow] = []

        func post(transition _: SessionQuotaTransition, provider _: UsageProvider, badge _: NSNumber?) {}

        func postQuotaWarning(
            event _: QuotaWarningEvent,
            provider _: UsageProvider,
            soundEnabled _: Bool,
            onScreenAlertEnabled _: Bool) {}

        func postPredictivePaceWarning(
            event: PredictivePaceWarningEvent,
            provider _: UsageProvider,
            soundEnabled _: Bool,
            onScreenAlertEnabled _: Bool,
            now _: Date)
        {
            self.posts.append(event.window)
        }
    }

    private static let now = Date(timeIntervalSince1970: 1_780_000_000)
    private static let choiceKey = TokenBarPaceWarnings.choiceKey

    private static func settings(_ prepare: ((UserDefaults) -> Void)? = nil) -> SettingsStore {
        testSettingsStore(suiteName: "TokenBarPaceWarningTests", prepareDefaults: prepare)
    }

    // MARK: - Who gets them

    @Test
    func `a fresh install has pace warnings on, and still after a relaunch`() {
        TokenBarBuild.withOverrideForTesting(true) {
            let settings = Self.settings()
            #expect(settings.predictivePaceWarningNotificationsEnabled)
            // Nothing is written in the user's name.
            #expect(settings.userDefaults.object(forKey: Self.choiceKey) == nil)

            let relaunched = SettingsStore(
                userDefaults: settings.userDefaults,
                configStore: settings.configStore,
                zaiTokenStore: NoopZaiTokenStore(),
                syntheticTokenStore: NoopSyntheticTokenStore(),
                tokenAccountStore: InMemoryTokenAccountStore())
            #expect(relaunched.predictivePaceWarningNotificationsEnabled)
        }
    }

    @Test(arguments: [
        "refreshFrequency", "providerDetectionCompleted", "tokenBarDockHasRequestedAccessibility",
    ])
    func `an install in use keeps pace warnings off`(trace key: String) {
        TokenBarBuild.withOverrideForTesting(true) {
            let settings = Self.settings { defaults in
                defaults.set(key == "refreshFrequency" ? "fiveMinutes" as Any : true as Any, forKey: key)
            }
            #expect(!settings.predictivePaceWarningNotificationsEnabled)
            #expect(settings.userDefaults.object(forKey: TokenBarPaceWarnings.onByDefaultKey) == nil)
        }
    }

    @Test
    func `an install with a saved configuration keeps pace warnings off`() {
        TokenBarBuild.withOverrideForTesting(true) {
            let settings = testSettingsStore(
                suiteName: "TokenBarPaceWarningTests-config", config: testConfigWithAllProvidersDisabled())
            #expect(!settings.predictivePaceWarningNotificationsEnabled)
        }
    }

    @Test
    func `an upstream build keeps pace warnings off`() {
        TokenBarBuild.withOverrideForTesting(false) {
            let settings = Self.settings()
            #expect(!settings.predictivePaceWarningNotificationsEnabled)
            #expect(settings.userDefaults.object(forKey: TokenBarPaceWarnings.onByDefaultKey) == nil)
        }
    }

    @Test
    func `the user's own choice wins, and only then may a warning ask for permission`() {
        TokenBarBuild.withOverrideForTesting(true) {
            let settings = Self.settings()
            #expect(!TokenBarPaceWarnings.mayRequestPermission(settings.userDefaults))

            settings.predictivePaceWarningNotificationsEnabled = false
            #expect(settings.userDefaults.object(forKey: Self.choiceKey) as? Bool == false)
            settings.predictivePaceWarningNotificationsEnabled = true
            #expect(TokenBarPaceWarnings.mayRequestPermission(settings.userDefaults))

            let inUse = Self.settings { $0.set("fiveMinutes", forKey: "refreshFrequency") }
            #expect(TokenBarPaceWarnings.mayRequestPermission(inUse.userDefaults))
        }
    }

    // MARK: - Two readings

    private static func snapshot(at now: Date, sessionUsed: Double) -> UsageSnapshot {
        UsageSnapshot(
            primary: RateWindow(
                usedPercent: sessionUsed,
                windowMinutes: 300,
                resetsAt: Self.now.addingTimeInterval(150 * 60),
                resetDescription: nil),
            secondary: nil,
            updatedAt: now,
            identity: ProviderIdentitySnapshot(
                providerID: .claude, accountEmail: "person@example.com", accountOrganization: nil, loginMethod: nil))
    }

    private static func store(_ settings: SettingsStore, _ notifier: NotifierSpy) -> UsageStore {
        UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            sessionQuotaNotifier: notifier,
            startupBehavior: .testing,
            environmentBase: [:])
    }

    @Test
    func `a fresh install is warned at the second reading in a row`() {
        TokenBarBuild.withOverrideForTesting(true) {
            let notifier = NotifierSpy()
            let store = Self.store(Self.settings(), notifier)
            @MainActor func read(minute: Double, used: Double) {
                store.handlePredictivePaceWarningTransitions(
                    provider: .claude,
                    snapshot: Self.snapshot(at: Self.now.addingTimeInterval(minute * 60), sessionUsed: used))
            }

            read(minute: 0, used: 80)
            // The same reading handled again is not a second one.
            read(minute: 0, used: 80)
            #expect(notifier.posts.isEmpty)
            // Healthy in between: the count starts again.
            read(minute: 5, used: 20)
            read(minute: 10, used: 80)
            #expect(notifier.posts.isEmpty)
            read(minute: 15, used: 82)
            #expect(notifier.posts == [.session])
            read(minute: 20, used: 84)
            #expect(notifier.posts == [.session])
        }
    }

    @Test
    func `an install in use that turned warnings on is still warned at the first reading`() {
        TokenBarBuild.withOverrideForTesting(true) {
            let settings = Self.settings {
                $0.set("fiveMinutes", forKey: "refreshFrequency")
                $0.set(true, forKey: Self.choiceKey)
            }
            let notifier = NotifierSpy()
            let store = Self.store(settings, notifier)
            store.handlePredictivePaceWarningTransitions(
                provider: .claude, snapshot: Self.snapshot(at: Self.now, sessionUsed: 80))
            #expect(notifier.posts == [.session])
        }
    }

    @Test
    func `a first reading does not carry over to the next quota period`() {
        func key(resetsAt: Date) -> PredictivePaceWarningStateKey {
            PredictivePaceWarningStateKey(
                provider: .codex,
                accountDiscriminator: "account",
                window: .session,
                resetWindow: PredictivePaceWarningResetWindow(windowMinutes: 300, resetsAt: resetsAt))
        }
        let reset = Self.now.addingTimeInterval(3600)
        let nextReset = reset.addingTimeInterval(5 * 3600)
        var confirmations = TokenBarPaceWarningConfirmations()
        func confirms(_ resetsAt: Date, after seconds: TimeInterval) -> Bool {
            confirmations.confirms(
                key(resetsAt: resetsAt), isAtRisk: true, observedAt: Self.now.addingTimeInterval(seconds))
        }
        #expect(!confirms(reset, after: 0))
        #expect(!confirms(nextReset, after: 4000))
        // A reset time that moves a little is the same period.
        #expect(confirms(nextReset.addingTimeInterval(90), after: 4300))
    }
}
