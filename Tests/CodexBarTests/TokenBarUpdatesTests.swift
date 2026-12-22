import Foundation
import Testing
@testable import CodexBar

/// A Token Bar build checks for updates only with a feed and key of our own, and only after the user agreed.
@MainActor
struct TokenBarUpdatesTests {
    private static let ownKey = Data(repeating: 7, count: 32).base64EncodedString()
    private static let ownFeed: [String: Any] = [
        "SUFeedURL": "https://example.com/appcast.xml",
        "SUPublicEDKey": ownKey,
        "SURequireSignedFeed": true,
    ]

    @Test
    func `a Token Bar build accepts only its own signed feed`() {
        #expect(UpdateFeed.isConfigured(infoDictionary: Self.ownFeed, isTokenBar: true))
        #expect(!UpdateFeed.isConfigured(infoDictionary: [:], isTokenBar: true))
        for (key, value) in [
            ("SUFeedURL", "http://example.com/appcast.xml"),
            ("SUPublicEDKey", ""),
            ("SUPublicEDKey", "c2hvcnQ="),
            ("SUPublicEDKey", TokenBarUpdates.upstreamPublicKey),
            ("SURequireSignedFeed", false),
        ] as [(String, Any)] {
            var info = Self.ownFeed
            info[key] = value
            #expect(!UpdateFeed.isConfigured(infoDictionary: info, isTokenBar: true), "\(key)")
            info[key] = nil
            #expect(!UpdateFeed.isConfigured(infoDictionary: info, isTokenBar: true), "no \(key)")
        }
        #expect(UpdateFeed.isConfigured(infoDictionary: ["SUFeedURL": "https://example.com/a.xml"], isTokenBar: false))
    }

    @Test
    func `the key refused as CodexBar's is the one its packaging uses`() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("Scripts/package_app.sh"), encoding: .utf8)
        #expect(script.contains(TokenBarUpdates.upstreamPublicKey))
    }

    @Test
    func `launch and About never answer Sparkle's question in a Token Bar build`() throws {
        let fixture = try SparklePreferenceFixture(install: false)
        defer { fixture.cleanup() }
        fixture.defaults.removeObject(forKey: "SUEnableAutomaticChecks")

        UpdaterPreferenceSync.applySavedChecks(true, to: fixture, isTokenBar: true)
        UpdaterPreferenceSync.applySavedChecks(false, to: fixture, isTokenBar: true)
        #expect(fixture.defaults.object(forKey: "SUEnableAutomaticChecks") == nil)

        UpdaterPreferenceSync.applySavedChecks(false, to: fixture, isTokenBar: false)
        #expect(fixture.defaults.object(forKey: "SUEnableAutomaticChecks") as? Bool == false)
    }

    @Test
    func `automatic checks and installs start off and betas are never offered`() {
        #expect(TokenBarUpdates.automaticChecksKey(isTokenBar: true) == "SUEnableAutomaticChecks")
        #expect(!TokenBarUpdates.automaticDefault(isTokenBar: true))
        #expect(TokenBarUpdates.allowedChannels(for: .beta, isTokenBar: true).isEmpty)

        #expect(TokenBarUpdates.automaticChecksKey(isTokenBar: false) == "autoUpdateEnabled")
        #expect(TokenBarUpdates.automaticDefault(isTokenBar: false))
        #expect(TokenBarUpdates.allowedChannels(for: .beta, isTokenBar: false) == ["", "beta"])
    }
}
