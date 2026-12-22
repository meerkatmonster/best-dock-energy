import CodexBarCore
import Foundation
import os
import TokenBarPauseKit

/// Best Dock Energy: deletes the replies earlier versions let `URLSession` cache on disk, once.
///
/// The shared provider client no longer has a disk cache (`ProviderHTTPClient.defaultConfiguration`), but
/// `~/Library/Caches/<bundle identifier>/Cache.db` from before stays until something removes it. Only the cache files
/// `URLCache` makes are deleted, and only in this app's own folder. The public price and currency lists still use the
/// system's shared cache, which makes a new file when it needs one.
enum TokenBarResponseCache {
    static let markerKey = "tokenBarResponseCacheRemoved"
    static let fileNames = ["Cache.db", "Cache.db-shm", "Cache.db-wal", "fsCachedData"]

    /// Runs from `main()` in the copy that keeps running, before anything opens the cache.
    @MainActor
    static func removeAtLaunch() {
        guard TokenBarFeatures.isEnabled, !SettingsStore.isRunningTests,
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return }
        self.removeOnce(bundleIdentifier: Bundle.main.bundleIdentifier, caches: caches, defaults: .standard)
    }

    /// Returns whether the work is finished. A file that cannot be deleted is tried again at the next launch.
    @discardableResult
    static func removeOnce(
        bundleIdentifier: String?,
        caches: URL,
        defaults: UserDefaults,
        fileManager: FileManager = .default) -> Bool
    {
        guard bundleIdentifier == TokenBarProduct.bundleIdentifier else { return false }
        guard !defaults.bool(forKey: self.markerKey) else { return true }
        let folder = caches.appendingPathComponent(TokenBarProduct.bundleIdentifier, isDirectory: true)
        // A link could lead into another app's folder.
        let type = try? fileManager.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType
        if type == .typeDirectory {
            for name in self.fileNames {
                do {
                    try fileManager.removeItem(at: folder.appendingPathComponent(name))
                } catch CocoaError.fileNoSuchFile {
                    continue
                } catch {
                    let reason = error.localizedDescription
                    Logger(subsystem: TokenBarProduct.logSubsystem, category: "launch")
                        .error("Could not delete the old response cache: \(reason, privacy: .public)")
                    return false
                }
            }
        }
        defaults.set(true, forKey: self.markerKey)
        return true
    }
}
