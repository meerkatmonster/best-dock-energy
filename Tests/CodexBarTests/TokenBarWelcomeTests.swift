import AppKit
import SwiftUI
import Testing
@testable import CodexBar

/// The first-launch window, kept off the screen, and when notifications are asked for.
@MainActor
struct TokenBarWelcomeTests {
    private static func shown(_ answers: @escaping @MainActor (Bool) -> Void) -> TokenBarWelcomePresenter {
        let presenter = TokenBarWelcomePresenter(present: { _ in }, icon: { NSImage() })
        presenter.show(onAnswer: answers)
        return presenter
    }

    @Test
    func `closing the window is Not Now, and is answered once`() {
        var answers: [Bool] = []
        let presenter = Self.shown { answers.append($0) }
        #expect(presenter.isShown)
        let window = presenter.windowForTesting
        #expect(window?.isVisible == false)
        #expect(window?.title == "Welcome to Best Dock Energy")
        window?.close()
        #expect(answers == [false])
        #expect(!presenter.isShown)
        presenter.dismiss()
        #expect(answers == [false])
    }

    @Test
    func `quitting takes the window away without an answer`() {
        var answers: [Bool] = []
        let presenter = Self.shown { answers.append($0) }
        presenter.dismiss()
        #expect(answers.isEmpty)
        #expect(!presenter.isShown)
    }

    @Test
    func `a second request while it is open changes nothing`() {
        var answers: [String] = []
        let presenter = Self.shown { _ in answers.append("first") }
        let window = presenter.windowForTesting
        presenter.show { _ in answers.append("second") }
        #expect(presenter.windowForTesting === window)
        window?.close()
        #expect(answers == ["first"])
    }

    @Test
    func `every language has the window's words`() {
        let keys = [
            "dock_welcome_title", "dock_welcome_panels", "dock_welcome_accessibility", "dock_welcome_later",
            "dock_welcome_allow", "dock_welcome_not_now",
        ]
        for language in TokenBarAgentsTextTests.locales {
            for key in keys {
                let text = L(key, language: language)
                #expect(!text.isEmpty && text != key && text != L(key, language: "en"), "\(language) \(key)")
            }
            // The small print names the button it is about.
            #expect(
                L("dock_welcome_later", language: language).contains(L("dock_welcome_allow", language: language)),
                "\(language)")
        }
    }

    // MARK: - Notifications

    private static func settle() async {
        for _ in 0..<10 {
            await Task.yield()
        }
    }

    @Test
    func `notifications are asked for when an alert is turned on, not at launch`() async throws {
        let settings = testSettingsStore(suiteName: "TokenBarWelcomeTests-notifications")
        settings.quotaWarningNotificationsEnabled = true
        settings.limitResetNotificationsEnabled = false
        let suite = "TokenBarWelcomeTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let dockSettings = TokenBarDockSettings(defaults: defaults, isOrcaInstalled: { true })
        var requests = 0
        let follower = TokenBarNotificationRequest()
        follower.follow(settings, dockSettings: dockSettings) { requests += 1 }
        await Self.settle()
        #expect(requests == 0)

        settings.limitResetNotificationsEnabled = true
        await Self.settle()
        #expect(requests == 1)
        // Off asks for nothing, and neither does an unrelated setting.
        settings.limitResetNotificationsEnabled = false
        settings.quotaWarningNotificationsEnabled = false
        settings.usageBarsShowUsed.toggle()
        await Self.settle()
        #expect(requests == 1)
        settings.quotaWarningNotificationsEnabled = true
        await Self.settle()
        #expect(requests == 2)
        // The alert for a long Orca wait lives in the Dock settings.
        dockSettings.notifiesLongOrcaWaits = true
        await Self.settle()
        #expect(requests == 3)
        dockSettings.notifiesLongOrcaWaits = false
        dockSettings.highlightsOrcaAttention.toggle()
        await Self.settle()
        #expect(requests == 3)

        // On at launch, it asks for nothing.
        dockSettings.notifiesLongOrcaWaits = true
        await Self.settle()
        var laterRequests = 0
        let later = TokenBarNotificationRequest()
        later.follow(settings, dockSettings: dockSettings) { laterRequests += 1 }
        await Self.settle()
        #expect(laterRequests == 0)
    }
}
