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
}
