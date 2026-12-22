import Foundation

/// Best Dock Energy: how the app trades a little freshness on disk for less work per cost refresh. Everything
/// is off until the app installs a policy, so the CLI and official CodexBar's tests
/// keep the upstream behaviour.
package struct CostUsageRefreshPolicy: Sendable {
    /// Least time between two writes of one Claude report memo (about 15 MB each). 0 writes every change.
    package var memoWriteInterval: TimeInterval
    package var clock: @Sendable () -> Date

    package init(
        memoWriteInterval: TimeInterval = 0,
        clock: @escaping @Sendable () -> Date = { Date() })
    {
        self.memoWriteInterval = memoWriteInterval
        self.clock = clock
    }

    package static let app = Self(memoWriteInterval: 30 * 60)

    private static let installed = CostUsageScanExecutor.LockedState(Self())

    static var current: Self {
        #if DEBUG
        if let policy = CostUsageStoreTestHooks.current.refreshPolicy { return policy }
        #endif
        return self.installed.withLock { $0 }
    }

    package static func install(_ policy: Self) {
        self.installed.withLock { $0 = policy }
    }

    /// Writes the report memos held back by `memoWriteInterval`. Call once on a normal quit.
    package static func saveHeldReportMemos() {
        CostUsageClaudeReportMemo.shared.writeHeldEntries()
    }
}
