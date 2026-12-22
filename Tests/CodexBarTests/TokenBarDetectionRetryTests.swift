import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

/// First-launch detection stays open until `codex` or `claude` is found, and never writes over a user's change.
@Suite(.serialized)
@MainActor
struct TokenBarDetectionRetryTests {
    private static func settings() -> SettingsStore {
        testSettingsStore(suiteName: "TokenBarDetectionRetryTests")
    }

    /// The next launch, on the same saved state.
    private static func relaunched(_ settings: SettingsStore) -> SettingsStore {
        try? settings.configStore.save(settings.configSnapshot)
        return SettingsStore(
            userDefaults: settings.userDefaults,
            configStore: settings.configStore,
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore(),
            tokenAccountStore: InMemoryTokenAccountStore())
    }

    private static func isOn(_ provider: UsageProvider, _ settings: SettingsStore) -> Bool {
        settings.providerConfig(for: provider)?.enabled == true
    }

    @Test
    func `a tool installed after the first launch is found by the next one`() {
        TokenBarBuild.withOverrideForTesting(true) {
            let first = Self.settings()
            first.applyDetectedProviders([.codex], foundCLI: false)
            #expect(!first.providerDetectionCompleted)
            // Later launches must still see an install in use.
            #expect(first.userDefaults.object(forKey: "providerDetectionCompleted") != nil)

            let second = Self.relaunched(first)
            #expect(!second.providerDetectionCompleted)
            #expect(!second.tokenBarUserHasChosenProviders())
            second.applyDetectedProviders([.claude], foundCLI: true)
            #expect(second.providerDetectionCompleted)
            #expect(Self.isOn(.claude, second))
            #expect(!Self.isOn(.codex, second))
            #expect(second.userDefaults.object(forKey: SettingsStore.tokenBarDetectionLeftKey) == nil)
        }
    }

    @Test
    func `a change the user made ends detection and is kept`() async {
        await TokenBarBuild.withOverrideForTesting(true) {
            let first = Self.settings()
            first.applyDetectedProviders([.codex], foundCLI: false)
            first.updateProviderConfig(provider: .codex) { $0.enabled = false }

            let second = Self.relaunched(first)
            // Returns before it looks at this Mac.
            await second.applyProviderDetection()
            #expect(second.providerDetectionCompleted)
            #expect(!Self.isOn(.codex, second))
            #expect(!Self.isOn(.claude, second))
        }
    }

    @Test
    func `a changed usage source also counts as the user's choice`() {
        TokenBarBuild.withOverrideForTesting(true) {
            let settings = Self.settings()
            settings.applyDetectedProviders([.codex], foundCLI: false)
            settings.updateProviderConfig(provider: .codex) { $0.source = .api }
            #expect(settings.tokenBarUserHasChosenProviders())
        }
    }

    @Test
    func `an upstream build looks once`() {
        TokenBarBuild.withOverrideForTesting(false) {
            let settings = Self.settings()
            settings.applyDetectedProviders([.codex], foundCLI: false)
            #expect(settings.providerDetectionCompleted)
            #expect(settings.userDefaults.object(forKey: SettingsStore.tokenBarDetectionLeftKey) == nil)
        }
    }
}
