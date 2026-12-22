import Foundation
import Testing
@testable import CodexBarCore

/// Best Dock Energy's savings in upstream's cost scanner: same reports, less work.
struct TokenBarCostRefreshTests {
    private typealias ClaudeFixture = CostUsageClaudeReportContextTests.Fixture

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_800_000_000)

        var now: Date {
            self.lock.withLock { self.date }
        }

        func advance(_ seconds: TimeInterval) {
            self.lock.withLock { self.date += seconds }
        }
    }

    private static func withPolicy<T>(_ policy: CostUsageRefreshPolicy, _ body: () throws -> T) rethrows -> T {
        var hooks = CostUsageStoreTestHooks.current
        hooks.refreshPolicy = policy
        return try CostUsageStoreTestHooks.$current.withValue(hooks) { try Self.withFreshCaches(body) }
    }

    /// What a new process starts with.
    private static func withFreshCaches<T>(_ body: () throws -> T) rethrows -> T {
        try CostUsageClaudeReportMemo.$shared.withValue(CostUsageClaudeReportMemo()) {
            try CostUsageClaudeFragments.$shared.withValue(CostUsageClaudeFragments()) {
                try CostUsageClaudeFolderListing.$shared.withValue(CostUsageClaudeFolderListing()) { try body() }
            }
        }
    }

    private static func append(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    // MARK: Device number

    @Test
    func `a new device number after a restart does not parse transcripts again`() throws {
        let fixture = try ClaudeFixture()
        defer { fixture.env.cleanup() }
        let recent = try fixture.write(path: "a/recent.jsonl", day: fixture.now, id: "recent", input: 10)
        let other = try fixture.write(path: "b/other.jsonl", day: fixture.now, id: "other", input: 20)
        let original = try Self.withFreshCaches { try fixture.load(context: .regular, days: 30).0 }

        try Self.withFreshCaches { try Self.rewriteDeviceNumber(in: fixture) }

        try Self.withFreshCaches {
            let (report, work) = try fixture.load(context: .regular, days: 30)
            #expect(report.data == original.data)
            #expect(work.transcriptParses == 0)
        }
        try Self.append(fixture.event(day: fixture.now, id: "append", input: 5), to: recent)
        try Self.withFreshCaches {
            let (report, work) = try fixture.load(context: .regular, days: 30)
            #expect(report.summary?.totalInputTokens == 35)
            #expect(work.transcriptParses == 1)
            #expect(work.incrementalTranscriptParses == 1)
        }

        // The same size and time in a new file is still a different file.
        let stamp = try #require(CostUsageClaudeFileStamp.read(at: other))
        let modified = try FileManager.default.attributesOfItem(atPath: other.path)[.modificationDate]
        let replacement = other.deletingLastPathComponent().appendingPathComponent("replacement")
        try Data(fixture.event(day: fixture.now, id: "other", input: 90).utf8).write(to: replacement)
        try FileManager.default.setAttributes([.modificationDate: #require(modified)], ofItemAtPath: replacement.path)
        #expect(rename(replacement.path, other.path) == 0)
        #expect(CostUsageClaudeFileStamp.read(at: other)?.size == stamp.size)
        try Self.withFreshCaches {
            let (report, work) = try fixture.load(context: .regular, days: 30)
            #expect(report.summary?.totalInputTokens == 105)
            #expect(work.transcriptParses == 1)
            #expect(work.incrementalTranscriptParses == 0)
        }
    }

    /// Stores the caches as an earlier start would have, when macOS gave the volume device number 1.
    private static func rewriteDeviceNumber(in fixture: ClaudeFixture) throws {
        func old(_ stamp: CostUsageClaudeFileStamp) -> CostUsageClaudeFileStamp {
            CostUsageClaudeFileStamp(
                fileID: "1:" + stamp.fileID.split(separator: ":").last!,
                size: stamp.size,
                modifiedSeconds: stamp.modifiedSeconds,
                modifiedNanoseconds: stamp.modifiedNanoseconds)
        }
        let root = fixture.env.cacheRoot
        let path = CostUsageClaudeCacheIO.cacheFileURL(provider: .claude, cacheRoot: root)
            .standardizedFileURL.resolvingSymlinksInPath().path
        let memo = CostUsageClaudeReportMemo.shared
        let entry = try #require(memo.entry(provider: .claude, canonicalCachePath: path))
        var cache = CostUsageClaudeCacheIO.load(provider: .claude, cacheRoot: root)
        #expect(cache.sourceFileIDs.count == 2)
        cache.sourceFileIDs = cache.sourceFileIDs.mapValues { "1:" + $0.split(separator: ":").last! }
        let stamp = try #require(try CostUsageClaudeCacheIO.save(provider: .claude, cache: cache, cacheRoot: root))
        var key = entry.reportKey
        key.cacheArtifactStamp = old(stamp)
        // Removed first: the writer keeps an artifact that is equal except for the device number.
        let memoURL = CostUsageClaudeReportMemo.reportMemoFileURL(cacheFileURL: URL(fileURLWithPath: path))
        try FileManager.default.removeItem(at: memoURL)
        CostUsageClaudeReportMemo().store(
            provider: .claude,
            canonicalCachePath: path,
            sourceInventory: entry.sourceInventory.mapValues(old),
            reportKey: key,
            report: entry.report,
            hasWindowScopedRows: entry.hasWindowScopedRows)
        let cached = CostUsageClaudeCacheIO.load(provider: .claude, cacheRoot: root)
        #expect(cached.sourceFileIDs.values.allSatisfy { $0.hasPrefix("1:") })
    }

    // MARK: Report memo writes

    @Test
    func `the report memo is written every half hour and on quit`() throws {
        let fixture = try ClaudeFixture()
        defer { fixture.env.cleanup() }
        let clock = Clock()
        let log = try fixture.write(path: "a/log.jsonl", day: fixture.now, id: "first", input: 10)
        let memoURL = CostUsageClaudeReportMemo.reportMemoFileURL(
            cacheFileURL: CostUsageClaudeCacheIO.cacheFileURL(provider: .claude, cacheRoot: fixture.env.cacheRoot))
        let policy = CostUsageRefreshPolicy(memoWriteInterval: 1800, clock: { clock.now })
        try Self.withPolicy(policy) {
            _ = try fixture.load(context: .regular, days: 30)
            var written = try Data(contentsOf: memoURL)
            for index in 1...3 {
                clock.advance(500)
                try Self.append(fixture.event(day: fixture.now, id: "more-\(index)", input: 1), to: log)
                let (report, work) = try fixture.load(context: .regular, days: 30)
                #expect(report.summary?.totalInputTokens == 10 + index)
                #expect(work.incrementalTranscriptParses == 1)
                #expect(try Data(contentsOf: memoURL) == written)
                // The held report still answers an unchanged refresh.
                #expect(try fixture.load(context: .regular, days: 30).1 == .init())
            }
            clock.advance(300)
            try Self.append(fixture.event(day: fixture.now, id: "due", input: 1), to: log)
            _ = try fixture.load(context: .regular, days: 30)
            #expect(try Data(contentsOf: memoURL) != written)

            written = try Data(contentsOf: memoURL)
            try Self.append(fixture.event(day: fixture.now, id: "held", input: 1), to: log)
            _ = try fixture.load(context: .regular, days: 30)
            #expect(try Data(contentsOf: memoURL) == written)
            CostUsageRefreshPolicy.saveHeldReportMemos()
            #expect(try Data(contentsOf: memoURL) != written)
            written = try Data(contentsOf: memoURL)
            CostUsageRefreshPolicy.saveHeldReportMemos()
            #expect(try Data(contentsOf: memoURL) == written)
        }
        try Self.withPolicy(policy) {
            let (report, work) = try fixture.load(context: .regular, days: 30)
            #expect(report.summary?.totalInputTokens == 15)
            #expect(work.transcriptParses == 0)
            #expect(work.reconciliations == 0)
        }
    }

    @Test
    func `quitting leaves the memo of an app that has changed the cache since`() throws {
        let fixture = try ClaudeFixture()
        defer { fixture.env.cleanup() }
        let log = try fixture.write(path: "a/log.jsonl", day: fixture.now, id: "first", input: 10)
        let cacheURL = CostUsageClaudeCacheIO.cacheFileURL(provider: .claude, cacheRoot: fixture.env.cacheRoot)
        let memoURL = CostUsageClaudeReportMemo.reportMemoFileURL(cacheFileURL: cacheURL)
        try Self.withPolicy(CostUsageRefreshPolicy(memoWriteInterval: 1800)) {
            _ = try fixture.load(context: .regular, days: 30)
            try Self.append(fixture.event(day: fixture.now, id: "held", input: 1), to: log)
            _ = try fixture.load(context: .regular, days: 30)
            // Official CodexBar, sharing the folder, saves both files.
            try Data(contentsOf: cacheURL).write(to: cacheURL, options: .atomic)
            let newer = Data("newer".utf8)
            try newer.write(to: memoURL, options: .atomic)
            CostUsageRefreshPolicy.saveHeldReportMemos()
            #expect(try Data(contentsOf: memoURL) == newer)
        }
    }

    @Test(arguments: [false, true])
    func `a stale memo after an unclean exit is rejected without parsing transcripts again`(changed: Bool) throws {
        let fixture = try ClaudeFixture()
        defer { fixture.env.cleanup() }
        let log = try fixture.write(path: "a/log.jsonl", day: fixture.now, id: "first", input: 10)
        _ = try fixture.write(path: "b/other.jsonl", day: fixture.now, id: "other", input: 20)
        let policy = CostUsageRefreshPolicy(memoWriteInterval: 1800)
        try Self.withPolicy(policy) {
            _ = try fixture.load(context: .regular, days: 30)
            try Self.append(fixture.event(day: fixture.now, id: "held", input: 1), to: log)
            _ = try fixture.load(context: .regular, days: 30)
        }
        if changed { try Self.append(fixture.event(day: fixture.now, id: "late", input: 2), to: log) }
        // No quit: the next process finds the memo from before the second refresh.
        try Self.withPolicy(policy) {
            let (report, work) = try fixture.load(context: .regular, days: 30)
            #expect(report.summary?.totalInputTokens == (changed ? 33 : 31))
            #expect(work.transcriptParses == (changed ? 1 : 0))
            #expect(work.incrementalTranscriptParses == (changed ? 1 : 0))
            try fixture.expectColdOracle(report, days: 30)
            #expect(try fixture.load(context: .regular, days: 30).1 == .init())
        }
    }

    // MARK: Folder listing

    @Test
    func `the reports of one refresh walk the Claude folders once and still see every change`() throws {
        let fixture = try ClaudeFixture()
        defer { fixture.env.cleanup() }
        let log = try fixture.write(path: "a/log.jsonl", day: fixture.now, id: "first", input: 10)
        let empty = fixture.env.claudeProjectsRoot.appendingPathComponent("b/empty", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try Data().write(to: empty.deletingLastPathComponent().appendingPathComponent("blank.jsonl"))
        try Self.withPolicy(CostUsageRefreshPolicy(sharingWindow: 600)) {
            let listing = CostUsageClaudeFolderListing.shared
            _ = try fixture.load(context: .regular, days: 30)
            _ = try fixture.load(context: .spendDashboard, days: 365)
            #expect(listing.walksForTesting == 1)

            // Growth of a known transcript, even an empty one, shows without a walk.
            try Self.append(fixture.event(day: fixture.now, id: "append", input: 5), to: log)
            try Self.append(
                fixture.event(day: fixture.now, id: "blank", input: 7),
                to: empty.deletingLastPathComponent().appendingPathComponent("blank.jsonl"))
            var report = try fixture.load(context: .regular, days: 30).0
            #expect(report.summary?.totalInputTokens == 22)
            #expect(listing.walksForTesting == 1)

            _ = try fixture.write(path: "b/empty/new.jsonl", day: fixture.now, id: "new", input: 100)
            report = try fixture.load(context: .spendDashboard, days: 365).0
            #expect(report.summary?.totalInputTokens == 122)
            #expect(listing.walksForTesting == 2)

            try FileManager.default.removeItem(at: log)
            report = try fixture.load(context: .regular, days: 30).0
            #expect(report.summary?.totalInputTokens == 107)
            #expect(listing.walksForTesting == 3)
            try fixture.expectColdOracle(report, days: 30)
        }
        // Without a policy, as in official CodexBar and the CLI, nothing is kept.
        try Self.withFreshCaches {
            _ = try fixture.load(context: .regular, days: 30)
            #expect(!CostUsageClaudeFolderListing.shared.isHoldingListingForTesting)
        }
    }

    @Test
    func `the folder listing is dropped after the refresh`() async throws {
        let fixture = try ClaudeFixture()
        defer { fixture.env.cleanup() }
        _ = try fixture.write(path: "a/log.jsonl", day: fixture.now, id: "first", input: 10)
        let listing = CostUsageClaudeFolderListing()
        try Self.withPolicy(CostUsageRefreshPolicy(sharingWindow: 0.3)) {
            try CostUsageClaudeFolderListing.$shared.withValue(listing) {
                _ = try fixture.load(context: .regular, days: 30)
            }
        }
        #expect(listing.isHoldingListingForTesting)
        for _ in 0..<200 where listing.isHoldingListingForTesting {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(!listing.isHoldingListingForTesting)
    }

    // MARK: Codex history

    @Test
    func `the reports of one refresh decode the Codex history once`() async throws {
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 4)
        defer { fixture.remove() }
        let unshared = try #require(await fixture.cachedSnapshot(details: true))
        let recorder = CostUsageStoreReadWorkRecorder(databaseURL: fixture.store.databaseURL)
        var hooks = CostUsageStoreTestHooks.current
        hooks.readWorkRecorder = recorder
        hooks.refreshPolicy = CostUsageRefreshPolicy(sharingWindow: 600)
        try await CostUsageStoreTestHooks.$current.withValue(hooks) {
            for _ in 0..<3 {
                let shared = try #require(await fixture.cachedSnapshot(details: true))
                #expect(shared.snapshot == unshared.snapshot)
                let status = await CostUsageFetcher(scannerOptions: fixture.options).codexScanCatchUpStatus()
                fixture.expectStatus(status)
            }
            #expect(recorder.snapshot().usageRowDecodeAttempts == fixture.rowCount)

            // Any write makes the next read decode again.
            var cache = fixture.canonical
            cache.lastScanUnixMs += 1000
            cache.codexScanProcessedBytes = 1
            #expect(!fixture.save(cache).catchUpRequired)
            recorder.reset()
            _ = await fixture.cachedSnapshot(details: true)
            #expect(recorder.snapshot().usageRowDecodeAttempts == fixture.rowCount)
        }
    }

    @Test
    func `the shared Codex history is dropped after the refresh`() async throws {
        let fixture = try ReadWorkFixture(fileCount: 2, rowsPerFile: 4)
        defer { fixture.remove() }
        var hooks = CostUsageStoreTestHooks.current
        hooks.refreshPolicy = CostUsageRefreshPolicy(sharingWindow: 0.3)
        CostUsageStoreTestHooks.$current.withValue(hooks) {
            _ = fixture.store.syncLoadCodexReadView(calendar: fixture.calendar, purpose: .report)
        }
        for _ in 0..<200 {
            guard await fixture.store.sharedCodexReport != nil else { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(await fixture.store.sharedCodexReport == nil)
        #expect(await fixture.store.sharedCodexReportUse == 1)
    }

    // MARK: Price catalog

    @Test
    func `equal price catalogs in two caches share one copy`() throws {
        let env = try CostUsageTestEnvironment()
        defer { env.cleanup() }
        func storage(_ root: URL) throws -> UInt {
            let catalog = try #require(ModelsDevCache.load(cacheRoot: root).artifact?.catalog)
            return unsafeBitCast(catalog.providers, to: UInt.self)
        }
        let first = env.cacheRoot
        let second = first.appendingPathComponent("account")
        let third = first.appendingPathComponent("other")
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let catalog = try ModelsDevIdenticalRefreshTests.catalog()
        #expect(ModelsDevCache.save(catalog: catalog, fetchedAt: day, cacheRoot: first))
        #expect(ModelsDevCache.save(catalog: catalog, fetchedAt: day + 60, cacheRoot: second))
        let repriced = try ModelsDevIdenticalRefreshTests.catalog(rate: 11)
        #expect(ModelsDevCache.save(catalog: repriced, fetchedAt: day, cacheRoot: third))
        // The first load of a file returns its own decode; what stays in memory is what the next one returns.
        for root in [first, second, third] {
            _ = try storage(root)
        }
        #expect(try storage(first) == storage(second))
        #expect(try storage(first) != storage(third))
        #expect(ModelsDevCache.load(cacheRoot: second).artifact?.fetchedAt == day + 60)
    }
}
