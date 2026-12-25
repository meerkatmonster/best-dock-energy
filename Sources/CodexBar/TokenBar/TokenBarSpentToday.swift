import CodexBarCore
import Foundation
import TokenBarDock

/// What today's use would cost at API prices, over the providers whose logs are on this Mac, for the usage panel's
/// **Spent today**. Only what Track costs has already read, and only while it is on: it never starts a scan.
@MainActor
enum TokenBarSpentToday {
    static func read(from store: UsageStore, now: Date = Date()) -> DockSpentToday? {
        guard store.settings.costUsageEnabled else { return nil }
        // Provider-specific by design: these two are counted from this Mac's own logs.
        let providers = [UsageProvider.claude, .codex].filter {
            store.enabledProvidersForDisplay().contains($0.instanceID)
        }
        // One that has not been read yet is still to come while it is being read; otherwise it has no logs.
        return self.total(
            providers.compactMap { store.tokenSnapshot(for: $0) },
            isIncomplete: providers.contains {
                store.tokenSnapshot(for: $0) == nil && store.isTokenRefreshInFlight(for: $0)
            },
            calendar: store.settings.costUsageBucketCalendar,
            preferredCurrency: store.settings.preferredCurrencyCode,
            now: now)
    }

    /// Nil when no provider has a usable figure for today. A provider without one, or whose figure leaves something
    /// out, makes the sum a lower bound.
    static func total(
        _ snapshots: [CostUsageTokenSnapshot],
        isIncomplete: Bool = false,
        calendar: Calendar,
        preferredCurrency: String,
        now: Date) -> DockSpentToday?
    {
        guard let day = calendar.dateInterval(of: .day, for: now) else { return nil }
        var isLowerBound = isIncomplete
        var sum: (value: Double, currency: String)?
        for snapshot in snapshots {
            guard let reading = self.reading(snapshot, on: day, calendar: calendar) else {
                isLowerBound = true
                continue
            }
            isLowerBound = isLowerBound || reading.isLowerBound
            let cost = UsageFormatter.convertedCost(
                reading.cost, preferredCurrency: preferredCurrency, providerCurrency: snapshot.currencyCode)
            if let known = sum, known.currency != cost.currencyCode {
                // Two currencies without a rate between them.
                isLowerBound = true
            } else {
                sum = ((sum?.value ?? 0) + cost.value, cost.currencyCode)
            }
        }
        guard let sum, sum.value > 0 || !isLowerBound else { return nil }
        return DockSpentToday(
            amount: UsageFormatter.currencyString(sum.value, currencyCode: sum.currency),
            shortAmount: self.shortAmount(sum.value, currency: sum.currency),
            isLowerBound: isLowerBound,
            day: day)
    }

    private static func reading(
        _ snapshot: CostUsageTokenSnapshot,
        on day: DateInterval,
        calendar: Calendar) -> (cost: Double, isLowerBound: Bool)?
    {
        guard snapshot.updatedAt >= day.start, snapshot.updatedAt < day.end else { return nil }
        let entry = CostUsageTokenSnapshot.entry(
            in: snapshot.daily, forLocalDayContaining: snapshot.updatedAt, calendar: calendar)
        // The same gaps that keep a cost out of the hover text's line on today (`TokenBarUsageDetails`).
        let isLowerBound = snapshot.historyScanIsPartial || (entry?.incompleteRequestCount ?? 0) > 0
            || (entry?.unmeteredRequestCount ?? 0) > 0 || (entry?.unpricedRequestCount ?? 0) > 0
        if snapshot.sessionTokens == 0 { return (0, isLowerBound) }
        guard snapshot.costProvenance == .listPriceEstimate, let cost = snapshot.sessionCostUSD, cost.isFinite,
              cost >= 0
        else { return nil }
        return (cost, isLowerBound)
    }

    /// A few characters: "$0", "<$1", "$42", "$1.2K".
    static func shortAmount(_ value: Double, currency: String) -> String {
        func text(_ value: Double, decimals: Int = 0) -> String {
            value.formatted(.currency(code: currency).precision(.fractionLength(decimals))
                .locale(Locale(identifier: "en_US")))
        }
        // An amount is never rounded down to nothing.
        if value > 0, value < 0.995 { return "<" + text(1) }
        if value < 999.5 { return text(value) }
        let (scaled, unit) = value < 999_500 ? (value / 1000, "K") : (value / 1_000_000, "M")
        return text(scaled, decimals: scaled < 9.95 ? 1 : 0) + unit
    }
}

extension DockAgentsExtra {
    /// Its name in Settings → Dock and the panel's right-click menu.
    var localizedTitle: String {
        switch self {
        case .peaks: L("dock_agents_extra_choice_peaks")
        case .finished: L("dock_agents_extra_choice_finished")
        case .oldest: L("dock_agents_extra_choice_oldest")
        case .limit: L("dock_agents_extra_choice_limit")
        case .spentToday: L("dock_agents_extra_choice_spent")
        case .lastHour: L("dock_agents_extra_choice_hour")
        case .dots: L("dock_agents_extra_choice_dots")
        }
    }
}
