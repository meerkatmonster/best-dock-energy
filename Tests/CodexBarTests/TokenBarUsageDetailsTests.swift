import AppKit
import CodexBarCore
import Foundation
import Testing
import TokenBarDock
@testable import CodexBar

/// What the usage panel says beyond its figures, taken from a store filled by hand: no fetch, scan or sign-in.
@MainActor
struct TokenBarUsageDetailsTests {
    private static let now = Date(timeIntervalSince1970: 1_780_000_000)
    private static let day: TimeInterval = 24 * 60 * 60

    private static func store(_ prepare: (SettingsStore) -> Void = { _ in }) -> UsageStore {
        let settings = testSettingsStore(
            suiteName: "TokenBarUsageDetailsTests",
            config: testConfigWithAllProvidersDisabled(),
            prepareDefaults: { $0.set(false, forKey: "openAIWebAccessEnabled") })
        settings.providerDetectionCompleted = true
        prepare(settings)
        return UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
    }

    private static func window(
        used: Double,
        minutes: Int?,
        resetsIn: TimeInterval?,
        placeholder: Bool = false) -> RateWindow
    {
        RateWindow(
            usedPercent: used,
            windowMinutes: minutes,
            resetsAt: resetsIn.map { self.now.addingTimeInterval($0) },
            resetDescription: nil,
            isSyntheticPlaceholder: placeholder)
    }

    private static func snapshot(
        _ primary: RateWindow? = nil,
        _ secondary: RateWindow? = nil,
        tertiary: RateWindow? = nil,
        extra: [NamedRateWindow] = []) -> UsageSnapshot
    {
        UsageSnapshot(
            primary: primary,
            secondary: secondary,
            tertiary: tertiary,
            extraRateWindows: extra,
            updatedAt: self.now)
    }

    private static func row(
        _ provider: UsageProvider,
        _ snapshot: UsageSnapshot?,
        store: UsageStore,
        isStale: Bool = false) -> TokenBarUsageRow
    {
        TokenBarUsageRow(
            id: provider.rawValue,
            name: provider == .codex ? "Codex" : "Claude",
            tint: .systemBlue,
            icon: nil,
            snapshot: snapshot,
            isStale: isStale,
            sessionLabel: "Session",
            weeklyLabel: "Weekly",
            details: TokenBarUsageDetails(provider: provider, snapshot: snapshot, store: store))
    }

    private static func text(_ row: TokenBarUsageRow, at now: Date = Self.now) -> String {
        DockUsageFormatting.summary(
            for: TokenBarUsageRow.panelSnapshot([row], showsUsed: false, agents: nil), now: now)
    }

    // MARK: - Outages

    @Test
    func `an outage is said on its own provider's row only, and only while status checks are on`() async throws {
        let store = Self.store { $0.statusChecksEnabled = true }
        try store.settings.setProviderEnabled(
            provider: .claude, metadata: #require(ProviderDescriptorRegistry.metadata[.claude]), enabled: true)
        try store.settings.setProviderEnabled(
            provider: .codex, metadata: #require(ProviderDescriptorRegistry.metadata[.codex]), enabled: true)
        // The page's own date is that of its last change; how old the reading is counts from the reading.
        store._test_providerStatusFetchOverride = { provider in
            ProviderStatus(
                indicator: provider == .claude ? .major : .none,
                description: nil,
                updatedAt: Date(timeIntervalSince1970: 0))
        }
        defer { store._test_providerStatusFetchOverride = nil }
        let before = Date()
        await store.refreshProviderStatus(.claude)
        await store.refreshProviderStatus(.codex)

        let figures = Self.snapshot(Self.window(used: 10, minutes: 300, resetsIn: nil))
        func status(_ provider: UsageProvider) -> DockServiceStatus? {
            TokenBarUsageDetails(provider: provider, snapshot: figures, store: store).serviceStatus
        }
        #expect(status(.claude)?.level == .major)
        #expect(status(.claude).map { $0.readAt >= before } == true)
        #expect(status(.codex) == nil)
        let panel = TokenBarUsageRow.panelSnapshot(
            [Self.row(.claude, figures, store: store), Self.row(.codex, figures, store: store)],
            showsUsed: false,
            agents: nil)
        #expect(panel.providers.map { $0.serviceStatus?.level } == [.major, nil])

        store.settings.statusChecksEnabled = false
        #expect(status(.claude) == nil)
    }

    @Test
    func `only a partial, major or critical outage is said`() {
        let store = Self.store { $0.statusChecksEnabled = true }
        store.tokenBarStatusReadAt[UsageProvider.claude.instanceID] = Self.now
        let cases: [(ProviderStatusIndicator, DockServiceStatus.Level?)] = [
            (.none, nil), (.minor, .minor), (.major, .major), (.critical, .critical), (.maintenance, nil),
            (.unknown, nil),
        ]
        for (indicator, level) in cases {
            store.statuses[UsageProvider.claude.instanceID] = ProviderStatus(
                indicator: indicator, description: nil, updatedAt: nil)
            let details = TokenBarUsageDetails(provider: .claude, snapshot: nil, store: store)
            #expect(details.serviceStatus?.level == level, "\(indicator)")
        }
    }

    // MARK: - No limits, credits, and no figures

    private static func addCredits(_ amount: Double, to store: UsageStore) {
        store.credits = CreditsSnapshot(remaining: amount, events: [], updatedAt: self.now)
    }

    @Test
    func `a Codex reading with only credits shows them, while the credits setting allows it`() {
        let store = Self.store()
        store.settings.showOptionalCreditsAndExtraUsage = true
        Self.addCredits(1250.5, to: store)
        let shown = Self.text(Self.row(.codex, Self.snapshot(), store: store))
        #expect(
            shown.hasPrefix("Codex: 1250.5 credits left. Codex isn't reporting session or weekly limits."),
            "\(shown)")

        store.settings.showOptionalCreditsAndExtraUsage = false
        let hidden = Self.text(Self.row(.codex, Self.snapshot(), store: store))
        #expect(hidden.hasPrefix("Codex isn't reporting session or weekly limits."), "\(hidden)")
        #expect(!hidden.lowercased().contains("credit"), "\(hidden)")
    }

    @Test
    func `credits stay out of a row with a window, and an empty balance is not mentioned`() {
        let store = Self.store()
        store.settings.showOptionalCreditsAndExtraUsage = true
        Self.addCredits(40, to: store)
        let weekly = Self.snapshot(nil, Self.window(used: 10, minutes: 10080, resetsIn: 3 * Self.day))
        #expect(Self.row(.codex, weekly, store: store).details.credits == nil)
        #expect(Self.row(.claude, Self.snapshot(), store: store).details.credits == nil)
        Self.addCredits(0, to: store)
        #expect(Self.row(.codex, Self.snapshot(), store: store).details.credits == nil)
    }

    @Test
    func `a balance is short as drawn, whole in words, and never rounded away`() {
        func texts(_ value: Double) -> [String?] {
            let balance = TokenBarUsageDetails.creditBalance(value)
            return [balance?.shortAmount, balance?.amount]
        }
        #expect(texts(1250.5) == ["1.3K", "1250.5"])
        #expect(texts(999.7) == ["1K", "999.7"])
        #expect(texts(42.4) == ["42", "42.4"])
        #expect(texts(9.96) == ["10", "9.96"])
        #expect(texts(3.25) == ["3.2", "3.25"])
        #expect(texts(0.04) == ["<0.1", "0.04"])
        #expect(texts(0.001) == ["<0.1", "<0.01"])
        #expect(texts(0) == [nil, nil])
        #expect(texts(-3) == [nil, nil])
        #expect(texts(.nan) == [nil, nil])
    }

    @Test
    func `Claude's answer that it sets no limits is not taken for missing data`() {
        let store = Self.store()
        store.knownLimitsAvailabilityByProvider[.claude] = .unavailable
        #expect(Self.text(Self.row(.claude, nil, store: store)) == "Claude isn't reporting session or weekly limits.")
    }

    @Test
    func `a missing command line tool is named`() {
        TokenBarBuild.withOverrideForTesting(true) {
            let store = Self.store { $0.codexUsageDataSource = .cli }
            store.errors[.codex] = ProviderFetchError.noAvailableStrategy(.codex).localizedDescription
            store.lastFetchAttempts[.codex] = [
                ProviderFetchAttempt(strategyID: "codex.cli", kind: .cli, wasAvailable: false, errorDescription: nil),
            ]
            let text = Self.text(Self.row(.codex, nil, store: store, isStale: true))
            #expect(text == "Codex: Install the Codex CLI to see usage", "\(text)")
        }
    }

    // MARK: - Pace

    @Test
    func `a session that runs out early says when, and a week that lasts does not add to it`() throws {
        let snapshot = Self.snapshot(
            Self.window(used: 80, minutes: 300, resetsIn: 150 * 60),
            Self.window(used: 20, minutes: 10080, resetsIn: 3.5 * Self.day))
        let row = Self.row(.claude, snapshot, store: Self.store())
        let session = try #require(row.details.sessionPace)
        #expect(session.runsOutAt == Self.now.addingTimeInterval(37.5 * 60))
        #expect(session.expectedPercentUsed == 50)
        #expect(session.dailyAllowance == nil)
        #expect(row.details.weeklyPace == DockUsagePace(expectedPercentUsed: 50))
        let text = Self.text(row)
        #expect(
            text.contains("At this pace the session limit runs out in 37 min, 1 hr 52 min before it resets."),
            "\(text)")
        #expect(!text.contains("To make it last"), "\(text)")
    }

    @Test
    func `a week that runs out early gets a daily share, by work days where the user set them`() {
        let snapshot = Self.snapshot(nil, Self.window(used: 62, minutes: 10080, resetsIn: 3.5 * Self.day))
        let store = Self.store()
        // 38% over 3.5 days.
        #expect(Self.row(.claude, snapshot, store: store).details.weeklyPace?.dailyAllowance == 10)
        #expect(Self.text(Self.row(.claude, snapshot, store: store))
            .contains("To make it last, use about 10% a day."))

        // Half of five work days left: 40% over 2.5 days.
        #expect(TokenBarUsageDetails.dailyAllowance(
            percentLeft: 40, expectedPercentUsed: 50, timeLeft: 3.5 * Self.day, workDays: 5) == 16)
        // Nothing to spread over the last day, or below one percent a day.
        #expect(TokenBarUsageDetails.dailyAllowance(
            percentLeft: 40, expectedPercentUsed: 90, timeLeft: 0.7 * Self.day, workDays: nil) == nil)
        #expect(TokenBarUsageDetails.dailyAllowance(
            percentLeft: 2, expectedPercentUsed: 30, timeLeft: 5 * Self.day, workDays: nil) == nil)
    }

    @Test
    func `a Codex week reported in the first position is judged as a week`() throws {
        let snapshot = Self.snapshot(Self.window(used: 62, minutes: 10080, resetsIn: 3.5 * Self.day))
        let pace = try #require(Self.row(.codex, snapshot, store: Self.store()).details.sessionPace)
        #expect(pace.runsOutAt != nil)
        #expect(pace.dailyAllowance == 10)
    }

    @Test
    func `too early, exhausted, placeholder and undated windows have no pace`() {
        let store = Self.store()
        let windows = [
            Self.window(used: 5, minutes: 300, resetsIn: 295 * 60),
            Self.window(used: 100, minutes: 300, resetsIn: 150 * 60),
            Self.window(used: 0, minutes: 300, resetsIn: 150 * 60, placeholder: true),
            Self.window(used: 50, minutes: 300, resetsIn: nil),
        ]
        for window in windows {
            #expect(Self.row(.claude, Self.snapshot(window), store: store).details.sessionPace == nil)
        }
    }

    @Test
    func `an uncertain forecast and a near tie with the reset say nothing`() {
        let window = Self.window(used: 70, minutes: 300, resetsIn: 3600)
        func pace(eta: TimeInterval, probability: Double?) -> DockUsagePace? {
            TokenBarUsageDetails.dockPace(
                UsagePace(
                    stage: .ahead,
                    deltaPercent: 10,
                    expectedUsedPercent: 60,
                    actualUsedPercent: 70,
                    etaSeconds: eta,
                    willLastToReset: false,
                    runOutProbability: probability),
                window: window,
                now: Self.now,
                workDays: nil)
        }
        #expect(pace(eta: 1800, probability: 0.8) != nil)
        #expect(pace(eta: 1800, probability: 0.3) == nil)
        #expect(pace(eta: 3570, probability: nil) == nil)
    }

    // MARK: - Model limits

    private static func scoped(_ model: String, used: Double) -> NamedRateWindow {
        NamedRateWindow(
            id: "claude-weekly-scoped-\(model.lowercased())",
            title: "\(model) only",
            window: self.window(used: used, minutes: 10080, resetsIn: 2 * self.day),
            usageKnown: true)
    }

    private static func modelWeek(
        _ provider: UsageProvider = .claude,
        weekUsed: Double? = 50,
        tertiary: Double? = nil,
        scoped: [NamedRateWindow] = []) -> DockModelLimit?
    {
        let snapshot = self.snapshot(
            self.window(used: 10, minutes: 300, resetsIn: 3600),
            weekUsed.map { self.window(used: $0, minutes: 10080, resetsIn: 2 * self.day) },
            tertiary: tertiary.map { self.window(used: $0, minutes: 10080, resetsIn: 2 * self.day) },
            extra: scoped)
        return self.modelWeek(provider, snapshot)
    }

    private static func modelWeek(_ provider: UsageProvider, _ snapshot: UsageSnapshot) -> DockModelLimit? {
        let row = self.row(provider, snapshot, store: self.store())
        return TokenBarUsageRow.panelSnapshot([row], showsUsed: false, agents: nil).providers.first?.modelWeek
    }

    @Test
    func `only a model limit tighter than the week is named, and the tightest of several`() {
        let tight = Self.modelWeek(scoped: [Self.scoped("Fable", used: 88), Self.scoped("Sketch", used: 60)])
        #expect(tight?.model == "Fable")
        #expect(tight?.window.percentLeft == 12)
        #expect(Self.modelWeek(scoped: [Self.scoped("Fable", used: 50.2)]) == nil)
        #expect(Self.modelWeek(scoped: [Self.scoped("Fable", used: 20)]) == nil)
        #expect(Self.modelWeek(tertiary: 90, scoped: [Self.scoped("Fable", used: 88)])?.model == "Sonnet")
        // Without a week there is nothing to compare with.
        #expect(Self.modelWeek(weekUsed: nil, scoped: [Self.scoped("Fable", used: 88)]) == nil)
        // Another provider's third window can be a month.
        #expect(Self.modelWeek(.codex, tertiary: 90) == nil)
    }

    @Test
    func `the named model limit carries its own forecast, without a daily share`() throws {
        // Five of seven days gone, 88% used: 12% lasts 0.68 of a day, and the reset is two days away.
        let tight = try #require(Self.modelWeek(scoped: [Self.scoped("Fable", used: 88)]))
        let runsOutAt = try #require(tight.window.pace?.runsOutAt)
        #expect(abs(runsOutAt.timeIntervalSince(Self.now) - 5 * Self.day * 12 / 88) < 1)
        #expect(tight.window.pace?.dailyAllowance == nil)
        // 60% used after five days lasts.
        let lasting = Self.modelWeek(scoped: [Self.scoped("Fable", used: 60)])
        #expect(lasting?.window.pace != nil)
        #expect(lasting?.window.pace?.runsOutAt == nil)
        // Nothing left, nothing to forecast.
        let used = Self.modelWeek(scoped: [Self.scoped("Fable", used: 100)])
        #expect(used?.window.percentLeft == 0)
        #expect(used?.window.pace == nil)
    }

    // MARK: - Today

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }

    private static func tokens(
        _ tokens: Int? = 84_000_000,
        cost: Double? = 62,
        partial: Bool = false,
        provenance: CostProvenance = .listPriceEstimate,
        daily: [CostUsageDailyReport.Entry] = []) -> CostUsageTokenSnapshot
    {
        CostUsageTokenSnapshot(
            sessionTokens: tokens,
            sessionCostUSD: cost,
            last30DaysTokens: nil,
            last30DaysCostUSD: nil,
            historyScanIsPartial: partial,
            costProvenance: provenance,
            daily: daily,
            updatedAt: self.now)
    }

    private static func today(_ snapshot: CostUsageTokenSnapshot) -> DockUsageToday? {
        TokenBarUsageDetails.today(snapshot, calendar: self.calendar, preferredCurrency: "USD")
    }

    @Test
    func `today's tokens carry a cost only when all of it is known`() throws {
        let full = try #require(Self.today(Self.tokens()))
        #expect(full.tokens == "84M")
        #expect(full.cost == "$62.00")
        #expect(!full.isPartial)
        #expect(full.day.contains(Self.now))
        #expect(full.day.duration == Self.day)

        #expect(Self.today(Self.tokens(cost: nil))?.cost == nil)
        #expect(Self.today(Self.tokens(provenance: .unknown))?.cost == nil)
        let partial = Self.today(Self.tokens(partial: true))
        #expect(partial?.isPartial == true)
        #expect(partial?.cost == nil)
        #expect(Self.today(Self.tokens(0)) == nil)
        #expect(Self.today(Self.tokens(nil)) == nil)
    }

    @Test
    func `a day that left out a forked session is a lower bound, whatever day is left out elsewhere`() {
        func entry(_ date: String, unmetered: Int?) -> CostUsageDailyReport.Entry {
            CostUsageDailyReport.Entry(
                date: date,
                inputTokens: 84_000_000,
                outputTokens: 0,
                totalTokens: 84_000_000,
                costUSD: 62,
                modelsUsed: nil,
                modelBreakdowns: nil,
                unmeteredRequestCount: unmetered)
        }
        // `now` in the UTC calendar.
        let day = "2026-05-28"
        let yesterday = "2026-05-27"
        let partial = Self.today(Self.tokens(daily: [entry(day, unmetered: 1)]))
        #expect(partial?.isPartial == true)
        #expect(partial?.tokens == "84M")
        #expect(partial?.cost == nil)
        for unmetered in [nil, 0] {
            #expect(Self.today(Self.tokens(daily: [entry(day, unmetered: unmetered)]))?.cost == "$62.00")
        }
        let whole = Self.today(Self.tokens(daily: [entry(yesterday, unmetered: 1), entry(day, unmetered: nil)]))
        #expect(whole?.isPartial == false)
    }

    @Test
    func `today is said only while Track costs is on`() {
        let store = Self.store()
        store._setTokenSnapshotForTesting(Self.tokens(), provider: .claude)
        store.settings.costUsageEnabled = false
        #expect(Self.row(.claude, Self.snapshot(), store: store).details.today == nil)
        store.settings.costUsageEnabled = true
        store._setTokenSnapshotForTesting(Self.tokens(), provider: .claude)
        #expect(Self.row(.claude, Self.snapshot(), store: store).details.today?.tokens == "84M")
    }

    // MARK: - Spent today

    private static func total(
        _ snapshots: [CostUsageTokenSnapshot],
        isIncomplete: Bool = false,
        now: Date = Self.now) -> DockSpentToday?
    {
        TokenBarSpentToday.total(
            snapshots, isIncomplete: isIncomplete, calendar: self.calendar, preferredCurrency: "auto", now: now)
    }

    @Test
    func `today's spending adds the providers up`() throws {
        let spent = try #require(Self.total([Self.tokens(cost: 62.4), Self.tokens(cost: 1.2)]))
        #expect(spent.amount == "$63.60")
        #expect(spent.shortAmount == "$64")
        #expect(!spent.isLowerBound)
        #expect(spent.day.contains(Self.now))
        #expect(Self.total([Self.tokens(0, cost: 0)])?.shortAmount == "$0")
    }

    @Test
    func `spending that leaves something out is a lower bound, and none at all is not zero`() {
        #expect(Self.total([Self.tokens(partial: true)])?.isLowerBound == true)
        #expect(Self.total([Self.tokens()], isIncomplete: true)?.isLowerBound == true)
        let mixed = Self.total([Self.tokens(cost: 5), Self.tokens(cost: nil)])
        #expect(mixed?.shortAmount == "$5")
        #expect(mixed?.isLowerBound == true)

        #expect(Self.total([]) == nil)
        #expect(Self.total([Self.tokens(cost: nil)]) == nil)
        #expect(Self.total([Self.tokens(provenance: .unknown)]) == nil)
        #expect(Self.total([Self.tokens(0, cost: 0)], isIncomplete: true) == nil)
        // Read before midnight: yesterday's.
        #expect(Self.total([Self.tokens()], now: Self.now.addingTimeInterval(Self.day)) == nil)
    }

    @Test
    func `the drawn amount stays short and never rounds to nothing`() {
        for (value, text) in [
            (0, "$0"), (0.2, "<$1"), (0.996, "$1"), (9.6, "$10"), (999.4, "$999"), (999.6, "$1.0K"), (1240, "$1.2K"),
            (12600, "$13K"), (999_600, "$1.0M"),
        ] as [(Double, String)] {
            #expect(TokenBarSpentToday.shortAmount(value, currency: "USD") == text)
        }
    }

    @Test
    func `spending is read only while Track costs is on`() {
        let store = Self.store()
        store.settings.costUsageEnabled = false
        #expect(TokenBarSpentToday.read(from: store, now: Self.now) == nil)
    }
}
