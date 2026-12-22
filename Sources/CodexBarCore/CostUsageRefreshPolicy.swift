import Foundation

/// Best Dock Energy: how the app trades a little freshness on disk and a short-lived copy in memory for less work
/// per cost refresh. Everything is off until the app installs a policy, so the CLI and official CodexBar's tests
/// keep the upstream behaviour.
package struct CostUsageRefreshPolicy: Sendable {
    /// Least time between two writes of one Claude report memo (about 15 MB each). 0 writes every change.
    package var memoWriteInterval: TimeInterval
    /// How long after its last use the reads of one refresh keep sharing a decoded Codex history and a Claude
    /// folder listing. 0 shares nothing.
    package var sharingWindow: TimeInterval
    package var clock: @Sendable () -> Date

    package init(
        memoWriteInterval: TimeInterval = 0,
        sharingWindow: TimeInterval = 0,
        clock: @escaping @Sendable () -> Date = { Date() })
    {
        self.memoWriteInterval = memoWriteInterval
        self.sharingWindow = sharingWindow
        self.clock = clock
    }

    package static let app = Self(memoWriteInterval: 30 * 60, sharingWindow: 20)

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

/// The Claude log folders as last walked, so the reports of one refresh list them once.
///
/// A listing is only reused while every folder in it is unchanged (adding, removing or renaming an entry changes its
/// folder's times), and every transcript's size and time is read again, so the result is what a new walk would find.
final class CostUsageClaudeFolderListing: @unchecked Sendable {
    #if DEBUG
    @TaskLocal static var shared = CostUsageClaudeFolderListing()
    #else
    static let shared = CostUsageClaudeFolderListing()
    #endif

    fileprivate struct FolderStamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let mode: mode_t
        let modified: [Int]
        let changed: [Int]

        init?(path: String) {
            var info = stat()
            guard path.withCString({ lstat($0, &info) }) == 0 else { return nil }
            #if os(Linux)
            let (modified, changed) = (info.st_mtim, info.st_ctim)
            #else
            let (modified, changed) = (info.st_mtimespec, info.st_ctimespec)
            #endif
            self.device = info.st_dev
            self.inode = info.st_ino
            self.mode = info.st_mode
            self.modified = [Int(modified.tv_sec), Int(modified.tv_nsec)]
            self.changed = [Int(changed.tv_sec), Int(changed.tv_nsec)]
        }
    }

    /// Filled during one walk. A folder must be noted before its entries are read, so that a change made while
    /// walking shows as a difference afterwards.
    final class Recorder {
        fileprivate var folders: [String: FolderStamp] = [:]
        fileprivate var transcripts: [URL] = []
        fileprivate var isUsable = true

        func noteFolder(_ path: String) {
            guard let stamp = FolderStamp(path: path) else { return self.isUsable = false }
            self.folders[path] = stamp
        }

        func noteTranscript(_ url: URL) {
            self.transcripts.append(url)
        }
    }

    private struct Listing {
        let roots: [String]
        let folders: [String: FolderStamp]
        let transcripts: [URL]
    }

    private let lock = NSLock()
    private var listing: Listing?
    private var lastUse = 0
    #if DEBUG
    private var walks = 0
    #endif

    /// `roots` are the resolved folders that exist now, in scan order. Nil means walk them.
    func inventory(
        roots: [String],
        checkCancellation: CostUsageScanner.CancellationCheck?) throws -> [String: CostUsageClaudeFileStamp]?
    {
        guard let listing = self.lock.withLock({ self.listing }), listing.roots == roots else { return nil }
        for (path, stamp) in listing.folders where FolderStamp(path: path) != stamp {
            return nil
        }
        var inventory: [String: CostUsageClaudeFileStamp] = [:]
        inventory.reserveCapacity(listing.transcripts.count)
        for url in listing.transcripts {
            try checkCancellation?()
            guard let stamp = try CostUsageClaudeFileStamp.readIfPresent(at: url), stamp.size > 0 else { continue }
            inventory[url.path] = stamp
        }
        self.dropLater()
        return inventory
    }

    func store(_ recorder: Recorder, roots: [String]) {
        guard recorder.isUsable else { return }
        self.lock.withLock {
            #if DEBUG
            self.walks += 1
            #endif
            self.listing = Listing(roots: roots, folders: recorder.folders, transcripts: recorder.transcripts)
        }
        self.dropLater()
    }

    private func dropLater() {
        let window = CostUsageRefreshPolicy.current.sharingWindow
        let use = self.lock.withLock {
            self.lastUse += 1
            return self.lastUse
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + window) { [weak self] in
            guard let self else { return }
            self.lock.withLock { if self.lastUse == use { self.listing = nil } }
        }
    }

    #if DEBUG
    var isHoldingListingForTesting: Bool {
        self.lock.withLock { self.listing != nil }
    }

    var walksForTesting: Int {
        self.lock.withLock { self.walks }
    }
    #endif
}
