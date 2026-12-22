import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

/// Pace warnings on by default in a fresh Token Bar install only, after two readings.
@Suite(.serialized)
@MainActor
struct TokenBarPaceWarningTests {
    private final class NotifierSpy: SessionQuotaNotifying {
        var posts: [QuotaWarningWindow] = []
        var models: [String?] = []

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
            self.models.append(event.modelName)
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
    func `the user's own choice wins, and only then does a warning sound without its notification`() {
        TokenBarBuild.withOverrideForTesting(true) {
            let settings = Self.settings()
            #expect(!TokenBarPaceWarnings.playsSoundAtOnce(settings.userDefaults))

            settings.predictivePaceWarningNotificationsEnabled = false
            #expect(settings.userDefaults.object(forKey: Self.choiceKey) as? Bool == false)
            settings.predictivePaceWarningNotificationsEnabled = true
            #expect(TokenBarPaceWarnings.playsSoundAtOnce(settings.userDefaults))

            let inUse = Self.settings { $0.set("fiveMinutes", forKey: "refreshFrequency") }
            #expect(TokenBarPaceWarnings.playsSoundAtOnce(inUse.userDefaults))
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

    // MARK: - A model's own week

    private static let weekMinutes = 7 * 24 * 60

    /// Five of the week's seven days gone: more than about 71% used is ahead of an even pace.
    private static func modelSnapshot(
        minute: Double,
        week: Double,
        models: [(name: String, used: Double)],
        cycle: Double = 0) -> UsageSnapshot
    {
        let start = self.now.addingTimeInterval(cycle * Double(self.weekMinutes) * 60)
        func window(_ used: Double) -> RateWindow {
            RateWindow(
                usedPercent: used,
                windowMinutes: self.weekMinutes,
                resetsAt: start.addingTimeInterval(2 * 24 * 3600),
                resetDescription: nil)
        }
        return UsageSnapshot(
            primary: nil,
            secondary: window(week),
            extraRateWindows: models.map {
                NamedRateWindow(
                    id: "claude-weekly-scoped-\($0.name.lowercased())",
                    title: "\($0.name) only",
                    window: window($0.used))
            },
            updatedAt: start.addingTimeInterval(minute * 60),
            identity: ProviderIdentitySnapshot(
                providerID: .claude, accountEmail: "person@example.com", accountOrganization: nil, loginMethod: nil))
    }

    /// Hands the readings over one by one and returns the models warned of, nil for the regular week.
    private static func modelsWarned(
        settings: SettingsStore? = nil,
        isTokenBar: Bool = true,
        _ readings: [UsageSnapshot]) -> [String?]
    {
        TokenBarBuild.withOverrideForTesting(isTokenBar) {
            let notifier = NotifierSpy()
            let settings = settings ?? self.settings()
            if !isTokenBar { settings.predictivePaceWarningNotificationsEnabled = true }
            let store = self.store(settings, notifier)
            for reading in readings {
                store.handlePredictivePaceWarningTransitions(provider: .claude, snapshot: reading)
            }
            #expect(notifier.posts.allSatisfy { $0 == .weekly })
            return notifier.models
        }
    }

    @Test
    func `a model limit that runs out early is warned of at the second reading, once in its week`() {
        func reading(_ minute: Double, _ used: Double, cycle: Double = 0) -> UsageSnapshot {
            Self.modelSnapshot(minute: minute, week: 30, models: [("Fable", used)], cycle: cycle)
        }
        #expect(Self.modelsWarned([reading(0, 88), reading(0, 88)]).isEmpty)
        #expect(Self.modelsWarned([reading(0, 88), reading(5, 60), reading(10, 88)]).isEmpty)
        #expect(Self.modelsWarned([reading(0, 88), reading(5, 89)]) == ["Fable"])
        // Healthy and at risk again in the same week: said already.
        let week = [0, 5, 10, 15, 20].map { reading($0, $0 == 10 ? 60 : 88) }
        #expect(Self.modelsWarned(week) == ["Fable"])
        let next = [reading(0, 88, cycle: 1), reading(5, 88, cycle: 1)]
        #expect(Self.modelsWarned(week + next) == ["Fable", "Fable"])
    }

    @Test
    func `the model is not warned of while the week's warning says about the same`() {
        func reading(_ minute: Double, week: Double, model: Double) -> UsageSnapshot {
            Self.modelSnapshot(minute: minute, week: week, models: [("Fable", model)])
        }
        // 73% lasts about 44 hours, 75% about 40.
        let same = [0, 5, 10].map { reading($0, week: 73, model: 75) }
        #expect(Self.modelsWarned(same) == [nil])
        // The week recovers and the model does not: now the model is the news.
        #expect(Self.modelsWarned(same + [reading(15, week: 40, model: 75)]) == [nil, "Fable"])
    }

    @Test
    func `a model that runs out much earlier than the week is warned of too, once`() {
        // The week lasts about 44 hours, the model about 2.
        let readings = [0.0, 5, 10, 15].map {
            Self.modelSnapshot(minute: $0, week: 73, models: [("Fable", 98)])
        }
        #expect(Self.modelsWarned(readings) == [nil, "Fable"])
    }

    // MARK: - One account, two names

    private enum Account {
        case known(String), unknown, owner(String)
    }

    /// Hands the readings over under the account names a refresh gives them, and returns the models warned of, nil for
    /// the regular week.
    private static func modelsWarned(
        week: Double,
        model: Double,
        _ readings: [(account: Account, minute: Double, cycle: Double)]) -> [String?]
    {
        TokenBarBuild.withOverrideForTesting(true) {
            let notifier = NotifierSpy()
            // In use before and turned on: the week is warned of at the first reading.
            let settings = self.settings {
                $0.set("fiveMinutes", forKey: "refreshFrequency")
                $0.set(true, forKey: self.choiceKey)
            }
            let store = self.store(settings, notifier)
            store.persistClaudeOAuthAccountUuidMap(["owner-a": "a"])
            for reading in readings {
                let names = switch reading.account {
                case let .known(identity):
                    store.warningClaudeAccountDiscriminators(
                        strategyKind: .cli, observation: .stable(identity: identity))
                case .unknown:
                    store.warningClaudeAccountDiscriminators(strategyKind: .cli, observation: .changed)
                case let .owner(owner):
                    store.warningClaudeAccountDiscriminators(
                        strategyKind: .oauth, observation: .changed, oauthHistoryOwnerIdentifier: owner)
                }
                store.handlePredictivePaceWarningTransitions(
                    provider: .claude,
                    snapshot: self.modelSnapshot(
                        minute: reading.minute, week: week, models: [("Fable", model)], cycle: reading.cycle),
                    accountDiscriminatorOverride: names.source,
                    requiresKnownAccount: true)
            }
            return notifier.models
        }
    }

    @Test(arguments: [true, false])
    func `a warning is not repeated while the Claude account cannot be read`(isModel: Bool) {
        // Either only the model runs out early, or only the week.
        let (week, model, expected): (Double, Double, String?) = isModel ? (30, 88, "Fable") : (85, 30, nil)
        func warned(_ accounts: [Account]) -> [String?] {
            Self.modelsWarned(
                week: week, model: model, accounts.enumerated().map { ($1, Double($0) * 5, 0) })
        }
        let known = Account.known("a")
        #expect(warned([known, known, .unknown, .unknown, known, known]) == [expected])
        #expect(warned([.unknown, .unknown, known, known, .unknown, .unknown]) == [expected])
        // Read through the sign-in, the account goes by the sign-in's name instead.
        #expect(warned([known, known, .owner("owner-a"), .owner("owner-a"), known, known]) == [expected])
        // Another account, and a sign-in that belongs to no known one, are warned of on their own.
        #expect(warned([known, known, .known("b"), .known("b")]) == [expected, expected])
        #expect(warned([known, known, .owner("owner-c"), .owner("owner-c")]) == [expected, expected])
    }

    @Test
    func `a warning is not carried to a week that resets at another time`() {
        // An hour later is the same week to one account, but not proof that the unknown account is that one.
        let hour = 1.0 / (7 * 24)
        let readings: [(account: Account, minute: Double, cycle: Double)] = [
            (.known("a"), 0, 0), (.known("a"), 5, 0), (.unknown, 0, hour), (.unknown, 5, hour),
        ]
        #expect(Self.modelsWarned(week: 30, model: 88, readings) == ["Fable", "Fable"])
    }

    @Test
    func `two models that take turns are not two readings in a row`() {
        func reading(_ minute: Double, fable: Double, opus: Double) -> UsageSnapshot {
            Self.modelSnapshot(minute: minute, week: 30, models: [("Fable", fable), ("Opus", opus)])
        }
        let turns = [reading(0, fable: 90, opus: 88), reading(5, fable: 90, opus: 92), reading(10, fable: 94, opus: 92)]
        #expect(Self.modelsWarned(turns).isEmpty)
        #expect(Self.modelsWarned(turns + [reading(15, fable: 95, opus: 92)]) == ["Fable"])
    }

    @Test
    func `a model limit follows the pace warnings switch and needs a Token Bar build`() {
        let readings = [0.0, 5].map { Self.modelSnapshot(minute: $0, week: 30, models: [("Fable", 88)]) }
        #expect(Self.modelsWarned(isTokenBar: false, readings).isEmpty)
        let off = Self.settings { $0.set(false, forKey: Self.choiceKey) }
        #expect(Self.modelsWarned(settings: off, readings).isEmpty)
        // Turned on in an install in use, it still takes two readings.
        let inUse = Self.settings {
            $0.set("fiveMinutes", forKey: "refreshFrequency")
            $0.set(true, forKey: Self.choiceKey)
        }
        #expect(Self.modelsWarned(settings: inUse, [readings[0]]).isEmpty)
        #expect(Self.modelsWarned(settings: inUse, readings) == ["Fable"])
    }

    @Test
    func `the warning names the model and has its own identifier`() {
        let event = PredictivePaceWarningEvent(
            window: .weekly, etaSeconds: 3600, accountDisplayName: nil, modelName: "Fable")
        let week = PredictivePaceWarningEvent(window: .weekly, etaSeconds: 3600, accountDisplayName: nil)
        let copy = PredictivePaceWarningNotificationLogic.notificationCopy(providerName: "Claude", event: event)
        #expect(copy.title.contains("Claude"))
        #expect(copy.title.contains(String(format: L("%@ weekly"), "Fable")))
        #expect(PredictivePaceWarningNotificationLogic.notificationIDPrefix(provider: .claude, event: event)
            != PredictivePaceWarningNotificationLogic.notificationIDPrefix(provider: .claude, event: week))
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
