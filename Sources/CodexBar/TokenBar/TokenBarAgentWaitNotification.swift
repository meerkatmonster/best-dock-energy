import Foundation
import TokenBarDock
@preconcurrency import UserNotifications

/// The "An agent is waiting for you" notification: how it is told from the others, and what a click on it does.
///
/// It carries no address to open. Its identifier ends in a hash of the agent's ID (none when it speaks of several
/// agents), and the click only asks for the agent in the present feed that has this hash.
@MainActor
final class TokenBarAgentWaitNotification {
    nonisolated static let categoryIdentifier = "best-dock-energy-agent-waiting"
    /// Shown while one of the app's own windows is in front too, as at any other time.
    nonisolated static let presentationOptions: UNNotificationPresentationOptions = [.banner, .list, .sound]

    /// Opens the agent with this key, or Orca without one.
    private var open: (@MainActor (_ agentKey: String?) -> Void)?
    /// A click that launched the app arrives before anything can open.
    private var pendingIdentifier: String?

    func onClick(_ open: @escaping @MainActor (_ agentKey: String?) -> Void) {
        self.open = open
        guard let pendingIdentifier else { return }
        self.pendingIdentifier = nil
        open(Self.agentKey(in: pendingIdentifier))
    }

    func clicked(requestIdentifier: String) {
        guard let open else {
            self.pendingIdentifier = requestIdentifier
            return
        }
        open(Self.agentKey(in: requestIdentifier))
    }

    nonisolated static func requestIdentifier(for alert: OrcaWaitAlerts.Alert) -> String {
        "orca-agent-waiting-\(UUID().uuidString)" + (alert.agentKey.map { ".\($0)" } ?? "")
    }

    /// The part after the full stop. Whatever it is, it is only ever compared with the hashes of listed agents.
    nonisolated static func agentKey(in requestIdentifier: String) -> String? {
        let parts = requestIdentifier.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        return String(parts[1])
    }
}
