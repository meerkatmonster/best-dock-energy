import CodexBarCore
import Foundation
import TokenBarDock

/// What a row of the usage panel says beyond its two figures: a credit balance, why there are no figures, where the
/// present pace leads, and today's use. Everything comes from what the store already holds in memory.
@MainActor
struct TokenBarUsageDetails {
    var reportsNoLimits = false
    var notice: String?
    var credits: DockCreditBalance?
    var sessionPace: DockUsagePace?
    var weeklyPace: DockUsagePace?
    /// The pace of the model limit the row names (`TokenBarModelWeek`).
    var modelWeekPace: DockUsagePace?
    var today: DockUsageToday?
    var serviceStatus: DockServiceStatus?
    var outdatedAge = DockUsageFormatting.outdatedAge
}

extension TokenBarUsageDetails {
    /// - Parameter snapshot: The reading the row draws.
    init(provider: UsageProvider, snapshot: UsageSnapshot?, store: UsageStore) {
        self.reportsNoLimits = store.knownLimitsAvailability(for: provider)?.isUnavailable == true
        self.notice = store.tokenBarMissingCLINotice(for: provider)?.title
        self.outdatedAge = Self.outdatedAge(
            frequency: store.settings.refreshFrequency,
            lowPowerModeEnabled: store.settings.backgroundWorkLowPowerModeEnabled)
        self.today = Self.today(provider: provider, store: store)
        self.serviceStatus = Self.serviceStatus(of: provider, store: store)
        guard let snapshot else { return }
        self.credits = Self.credits(provider: provider, snapshot: snapshot, store: store)
        self.sessionPace = Self.pace(of: snapshot.primary, slot: .session, provider, snapshot, store)
        self.weeklyPace = Self.pace(of: snapshot.secondary, slot: .weekly, provider, snapshot, store)
        let model = TokenBarModelWeek.tightest(in: snapshot, provider: provider)
        self.modelWeekPace = Self.pace(of: model?.window, slot: .weekly, provider, snapshot, store)
        // A daily share belongs to the week: "use about 3% a day" would not say of which limit.
        self.modelWeekPace?.dailyAllowance = nil
    }

    // MARK: - Outages

    /// What the provider's status page last said, while status checks are on. Planned maintenance and a status that
    /// cannot be read are not outages.
    private static func serviceStatus(of provider: UsageProvider, store: UsageStore) -> DockServiceStatus? {
        guard let status = store.status(for: provider),
              let level = DockServiceStatus.Level(rawValue: status.indicator.rawValue),
              let readAt = store.tokenBarStatusReadAt[provider.instanceID]
        else { return nil }
        return DockServiceStatus(level: level, readAt: readAt)
    }

    // MARK: - Out of date

    /// Refreshing by hand leaves figures this long before they count as out of date: a session window's length,
    /// after which no session figure can still hold.
    static let manualOutdatedAge: TimeInterval = 5 * 60 * 60

    /// Healthy figures are not called out of date before their own schedule is well past: a refresh every 15 or 30
    /// minutes, or none, or any fixed interval that low-power mode stretches. A failed refresh still counts at once.
    static func outdatedAge(frequency: RefreshFrequency, lowPowerModeEnabled: Bool) -> TimeInterval {
        let usual = DockUsageFormatting.outdatedAge
        switch frequency {
        case .manual:
            return self.manualOutdatedAge
        case .adaptive, .adaptiveAgentAware:
            return usual
        default:
            let interval = UsageStore.effectiveAutomaticRefreshInterval(
                frequency.seconds, lowPowerModeEnabled: lowPowerModeEnabled)
            return max(usual, 1.5 * (interval ?? 0))
        }
    }

    // MARK: - Credits

    /// The balance of a provider that answered without a session or weekly limit, while the user lets CodexBar show
    /// credits.
    private static func credits(
        provider: UsageProvider,
        snapshot: UsageSnapshot,
        store: UsageStore) -> DockCreditBalance?
    {
        // Provider-specific by design: only Codex reports a credit balance apart from its usage windows.
        guard provider == .codex, store.settings.showOptionalCreditsAndExtraUsage,
              snapshot.primary?.measured == nil, snapshot.secondary?.measured == nil
        else { return nil }
        let projection = store.codexConsumerProjection(
            surface: .menuBar, snapshotOverride: snapshot, now: snapshot.updatedAt)
        return self.creditBalance(projection.credits?.remaining)
    }

    /// Nil without credits. The drawn amount never rounds what is left down to nothing.
    static func creditBalance(_ remaining: Double?) -> DockCreditBalance? {
        guard let remaining, remaining.isFinite, remaining > 0, remaining < 1e15 else { return nil }
        let short = if remaining >= 999.5 {
            UsageFormatter.tokenCountString(Int(remaining.rounded()))
        } else if remaining >= 9.95 {
            String(Int(remaining.rounded()))
        } else if remaining >= 0.1 {
            String(format: "%.1f", remaining)
        } else {
            "<0.1"
        }
        let amount = remaining < 0.01 ? "<0.01" : UsageFormatter.creditsNumberString(from: remaining)
        return DockCreditBalance(amount: amount, shortAmount: short)
    }

    // MARK: - Pace

    /// The forecast upstream's menu and pace warnings make, judged when the figures were fetched.
    private static func pace(
        of window: RateWindow?,
        slot: DockUsageWindowKind,
        _ provider: UsageProvider,
        _ snapshot: UsageSnapshot,
        _ store: UsageStore) -> DockUsagePace?
    {
        guard let window = window?.measured else { return nil }
        let now = snapshot.updatedAt
        let kind = self.paceKind(of: window, slot: slot, provider, snapshot, store)
        let pace: UsagePace? = switch kind {
        case .session:
            window.isSyntheticPlaceholder
                ? nil : UsagePaceText.sessionPace(provider: provider, window: window, now: now)
        case .weekly:
            store.weeklyPace(
                provider: provider, window: window, dataConfidence: snapshot.dataConfidence, now: now)
        }
        return pace.flatMap {
            self.dockPace($0, window: window, now: now, workDays: store.settings.weeklyProgressWorkDays)
        }
    }

    /// Whether a window is judged as a session or as a week.
    private static func paceKind(
        of window: RateWindow,
        slot: DockUsageWindowKind,
        _ provider: UsageProvider,
        _ snapshot: UsageSnapshot,
        _ store: UsageStore) -> DockUsageWindowKind
    {
        // Provider-specific by design: a Codex plan without a session limit reports its week in the first position,
        // and only upstream's Codex projection says which window is which.
        guard provider == .codex else { return slot }
        let projection = store.codexConsumerProjection(
            surface: .liveCard, snapshotOverride: snapshot, now: snapshot.updatedAt)
        if projection.sourceRateWindow(for: .session) == window { return .session }
        return projection.sourceRateWindow(for: .weekly) == window ? .weekly : slot
    }

    private static let weekMinutes = 7 * 24 * 60

    /// Nil when the pace says nothing definite: it neither lasts nor clearly runs out before the reset.
    static func dockPace(_ pace: UsagePace, window: RateWindow, now: Date, workDays: Int?) -> DockUsagePace? {
        guard let resetsAt = window.resetsAt, resetsAt > now else { return nil }
        if pace.willLastToReset { return DockUsagePace(expectedPercentUsed: pace.expectedUsedPercent) }
        // The same test as the pace warnings, so the panel and a warning never disagree.
        guard PredictivePaceWarningNotificationLogic.shouldNotify(pace: pace), let eta = pace.etaSeconds
        else { return nil }
        let runsOutAt = now.addingTimeInterval(eta)
        guard resetsAt.timeIntervalSince(runsOutAt) >= 60 else { return nil }
        return DockUsagePace(
            runsOutAt: runsOutAt,
            expectedPercentUsed: pace.expectedUsedPercent,
            dailyAllowance: window.windowMinutes == self.weekMinutes
                ? self.dailyAllowance(
                    percentLeft: window.remainingPercent,
                    expectedPercentUsed: pace.expectedUsedPercent,
                    timeLeft: resetsAt.timeIntervalSince(now),
                    workDays: workDays)
                : nil)
    }

    /// The whole percent to use each day for a week to last. A user who set work days gets it per work day left.
    /// Nil on the last day, when there is nothing to spread, and when less than one percent a day is left.
    static func dailyAllowance(
        percentLeft: Double,
        expectedPercentUsed: Double,
        timeLeft: TimeInterval,
        workDays: Int?) -> Int?
    {
        let daysLeft = if let workDays, (2..<7).contains(workDays) {
            (1 - expectedPercentUsed / 100) * Double(workDays)
        } else {
            timeLeft / (24 * 60 * 60)
        }
        guard daysLeft > 1, percentLeft.isFinite else { return nil }
        let allowance = Int((percentLeft / daysLeft).rounded(.down))
        return allowance >= 1 ? allowance : nil
    }

    // MARK: - Today

    /// Only what Track costs has already read, and only while it is on. Never starts a scan.
    private static func today(provider: UsageProvider, store: UsageStore) -> DockUsageToday? {
        // Provider-specific by design: these two are counted from this Mac's own logs.
        guard provider == .codex || provider == .claude, store.settings.costUsageEnabled,
              let snapshot = store.tokenSnapshot(for: provider)
        else { return nil }
        return self.today(
            snapshot,
            calendar: store.settings.costUsageBucketCalendar,
            preferredCurrency: store.settings.preferredCurrencyCode)
    }

    static func today(
        _ snapshot: CostUsageTokenSnapshot,
        calendar: Calendar,
        preferredCurrency: String) -> DockUsageToday?
    {
        guard let tokens = snapshot.sessionTokens, tokens > 0,
              let day = calendar.dateInterval(of: .day, for: snapshot.updatedAt)
        else { return nil }
        let entry = CostUsageTokenSnapshot.entry(
            in: snapshot.daily, forLocalDayContaining: snapshot.updatedAt, calendar: calendar)
        // A Codex session forked from one whose log is gone is left out of the totals and counted as unmetered.
        let isPartial = snapshot.historyScanIsPartial || (entry?.incompleteRequestCount ?? 0) > 0
            || (entry?.unmeteredRequestCount ?? 0) > 0
        // A subtotal that leaves out models without a known price is not today's cost.
        let isPriced = snapshot.costProvenance == .listPriceEstimate && (entry?.unpricedRequestCount ?? 0) == 0
        let cost = snapshot.sessionCostUSD.flatMap { value in
            isPartial || !isPriced || !value.isFinite || value <= 0 ? nil : UsageFormatter.convertedCostString(
                value,
                preferredCurrency: preferredCurrency,
                providerCurrency: snapshot.currencyCode)
        }
        return DockUsageToday(
            tokens: UsageFormatter.tokenCountString(tokens), cost: cost, isPartial: isPartial, day: day)
    }
}
