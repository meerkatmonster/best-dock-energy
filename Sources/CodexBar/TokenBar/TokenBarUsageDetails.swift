import CodexBarCore
import Foundation
import TokenBarDock

/// What a row of the usage panel says beyond its two figures: a credit balance and why there are no figures. Everything
/// comes from what the store already holds in memory.
@MainActor
struct TokenBarUsageDetails {
    var reportsNoLimits = false
    var notice: String?
    var credits: DockCreditBalance?
}

extension TokenBarUsageDetails {
    /// - Parameter snapshot: The reading the row draws.
    init(provider: UsageProvider, snapshot: UsageSnapshot?, store: UsageStore) {
        self.reportsNoLimits = store.knownLimitsAvailability(for: provider)?.isUnavailable == true
        self.notice = store.tokenBarMissingCLINotice(for: provider)?.title
        guard let snapshot else { return }
        self.credits = Self.credits(provider: provider, snapshot: snapshot, store: store)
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
}
