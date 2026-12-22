import Foundation

/// Whether this launch explains the panels and Accessibility in the app's own window before macOS asks.
///
/// Only a fresh install sees the window. Until its question is answered nothing brings up the system prompt; after
/// Not Now only the user's own **Allow Accessibility…** does. An install that ran before the window existed never
/// sees it and is asked as it always was, once per signature.
enum DockWelcome {
    enum Answer: String {
        /// The window has been shown and not answered: the app quit first.
        case pending
        case allowed
        case notNow
    }

    enum Launch: Equatable {
        /// Show the window; no system prompt.
        case explain
        /// The user said Not Now: no window and no system prompt.
        case quiet
        /// ``DockAccessibilityRecord/atLaunch(isTrusted:signature:)`` decides.
        case asBefore
    }

    static let answerKey = "tokenBarDockWelcomeAnswer"

    /// Written by every earlier launch, or by the first change to a panel setting.
    private static let earlierLaunchKeys = [
        DockAccessibilityRecord.hasAskedKey, DockAccessibilityRecord.signatureKey, "tokenBarDockShowsUsagePanel",
    ]

    static func answer(in defaults: UserDefaults) -> Answer? {
        defaults.string(forKey: self.answerKey).flatMap(Answer.init(rawValue:))
    }

    static func save(_ answer: Answer, to defaults: UserDefaults) {
        defaults.set(answer.rawValue, forKey: self.answerKey)
    }

    /// Read before the launch writes anything of its own.
    static func atLaunch(isTrusted: Bool, defaults: UserDefaults) -> Launch {
        switch self.answer(in: defaults) {
        case .notNow: .quiet
        case .allowed: .asBefore
        case .pending: isTrusted ? .asBefore : .explain
        case nil:
            isTrusted || self.earlierLaunchKeys.contains { defaults.object(forKey: $0) != nil } ? .asBefore : .explain
        }
    }
}
