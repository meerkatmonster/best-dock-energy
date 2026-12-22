import Foundation
import Testing
@testable import CodexBarCore

/// Best Dock Energy's savings in upstream's cost scanner: same reports, less work.
struct TokenBarCostRefreshTests {
    private typealias ClaudeFixture = CostUsageClaudeReportContextTests.Fixture

    /// What a new process starts with.
    private static func withFreshCaches<T>(_ body: () throws -> T) rethrows -> T {
        try CostUsageClaudeReportMemo.$shared.withValue(CostUsageClaudeReportMemo()) {
            try CostUsageClaudeFragments.$shared.withValue(CostUsageClaudeFragments()) {
                try body()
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
}
