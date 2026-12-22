import CodexBarCore
import Foundation

/// First-launch detection in Token Bar looks again at each launch until it has found `codex` or `claude`, so a tool
/// installed later turns up without a visit to Settings. Any change the user makes to the providers ends it.
extension SettingsStore {
    /// The providers as the last unfinished detection left them.
    static let tokenBarDetectionLeftKey = "tokenBarDetectionLeftProviders"

    /// Call before detecting. True when the user has changed the providers since the last look: detection is then
    /// over, and nothing is written.
    func tokenBarUserHasChosenProviders() -> Bool {
        guard TokenBarBuild.isCurrentProcess,
              let left = self.userDefaults.string(forKey: Self.tokenBarDetectionLeftKey),
              left != self.tokenBarProviderChoices
        else { return false }
        self.tokenBarFinishDetection(foundCLI: true)
        return true
    }

    /// Ends detection, or leaves it open for the next launch when neither command line tool was found.
    func tokenBarFinishDetection(foundCLI: Bool) {
        let isOver = foundCLI || !TokenBarBuild.isCurrentProcess
        // Written either way: that the key exists is how later launches know this is not a fresh install.
        self.providerDetectionCompleted = isOver
        if isOver {
            self.userDefaults.removeObject(forKey: Self.tokenBarDetectionLeftKey)
        } else {
            self.userDefaults.set(self.tokenBarProviderChoices, forKey: Self.tokenBarDetectionLeftKey)
        }
    }

    /// Every provider's switch, and the sources of the two that detection looks for. No account data.
    private var tokenBarProviderChoices: String {
        let enabled = UsageProvider.allCases
            .filter { self.providerConfig(for: $0)?.enabled == true }
            .map(\.rawValue).sorted().joined(separator: ",")
        // Provider-specific by design: detection chooses between these two command line tools.
        let sources = [UsageProvider.codex, .claude]
            .map { "\($0.rawValue)=\(self.providerConfig(for: $0)?.source?.rawValue ?? "")" }
            .joined(separator: ",")
        return "\(enabled);\(sources)"
    }
}
