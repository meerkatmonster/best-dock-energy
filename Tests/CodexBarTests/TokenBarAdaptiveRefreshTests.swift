import CodexBarCore
import Foundation
import Testing
import TokenBarDock
@testable import CodexBar

/// Adaptive refresh while the usage panel is watched, and when figures count as out of date.
@MainActor
struct TokenBarAdaptiveRefreshTests {
    private static let now = Date(timeIntervalSinceReferenceDate: 900_000_000)

    private static func decision(
        lowPower: Bool = false,
        thermal: ProcessInfo.ThermalState = .nominal,
        menuOpenedAgo: TimeInterval? = nil) -> AdaptiveRefreshPolicy.Decision
    {
        UsageStore.adaptiveRefreshDecision(
            now: self.now,
            lastMenuOpenAt: menuOpenedAgo.map { self.now.addingTimeInterval(-$0) },
            lowPowerModeEnabled: lowPower,
            thermalState: thermal)
    }

    @Test
    func `a watched panel waits at most five minutes`() {
        let idle = Self.decision()
        #expect(UsageStore.tokenBarAdaptiveDelay(for: idle, isPanelWatched: true) == 300)
        #expect(UsageStore.tokenBarAdaptiveDelay(for: idle, isPanelWatched: false) == 1800)
        // A shorter wait is kept.
        let recent = Self.decision(menuOpenedAgo: 10)
        let recentDelay = TimeInterval(recent.delay.components.seconds)
        #expect(recentDelay < 300)
        #expect(UsageStore.tokenBarAdaptiveDelay(for: recent, isPanelWatched: true) == recentDelay)
    }

    @Test
    func `low power mode and a hot Mac keep the long wait`() {
        for decision in [Self.decision(lowPower: true), Self.decision(thermal: .serious)] {
            #expect(UsageStore.tokenBarAdaptiveDelay(for: decision, isPanelWatched: true) == 1800)
        }
    }

    @Test
    func `the timer asks whether the panel is watched`() async {
        let settings = testSettingsStore(
            suiteName: "TokenBarAdaptiveRefreshTests",
            config: testConfigWithAllProvidersDisabled(),
            prepareDefaults: { $0.set(false, forKey: "openAIWebAccessEnabled") })
        settings.providerDetectionCompleted = true
        settings.refreshFrequency = .adaptive
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        var isWatched = false
        store.tokenBarIsUsagePanelWatched = { isWatched }
        let isConstrained = ProcessInfo.processInfo.isLowPowerModeEnabled
            || [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)

        _ = await UsageStore.nextAdaptiveTimerSleepDuration(for: store)
        #expect(store.adaptiveRefreshComputedIntervalForTesting == 1800)
        isWatched = true
        _ = await UsageStore.nextAdaptiveTimerSleepDuration(for: store)
        #expect(store.adaptiveRefreshComputedIntervalForTesting == (isConstrained ? 1800 : 300))
    }

    @Test
    func `figures count as out of date by the schedule the user chose`() {
        func age(_ frequency: RefreshFrequency, lowPower: Bool = false) -> TimeInterval {
            TokenBarUsageDetails.outdatedAge(frequency: frequency, lowPowerModeEnabled: lowPower)
        }
        #expect(age(.oneMinute) == 600)
        #expect(age(.fiveMinutes) == 600)
        #expect(age(.adaptive) == 600)
        #expect(age(.fifteenMinutes) == 22.5 * 60)
        #expect(age(.thirtyMinutes) == 45 * 60)
        #expect(age(.manual) == 5 * 3600)
        #expect(DockUsageFormatting.outdatedAge == 600)
        // Low-power mode refreshes every 30 minutes at most, whichever interval was chosen.
        for frequency in RefreshFrequency.allCases where frequency.seconds != nil {
            #expect(age(frequency, lowPower: true) == 45 * 60)
        }
        #expect(age(.adaptive, lowPower: true) == 600)
        #expect(age(.adaptiveAgentAware, lowPower: true) == 600)
        #expect(age(.manual, lowPower: true) == 5 * 3600)
    }
}
