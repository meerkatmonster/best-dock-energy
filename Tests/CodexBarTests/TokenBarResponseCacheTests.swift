import Foundation
import Testing
import TokenBarPauseKit
@testable import CodexBar

/// The one-time removal of replies earlier versions cached on disk, in a temporary Caches folder.
struct TokenBarResponseCacheTests {
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = "TokenBarResponseCacheTests-\(UUID().uuidString)"
        let defaults: UserDefaults

        init() throws {
            self.defaults = try #require(UserDefaults(suiteName: self.suite))
        }

        func folder(_ name: String) -> URL {
            self.root.appendingPathComponent(name, isDirectory: true)
        }

        func fill(_ folder: URL) throws {
            try FileManager.default.createDirectory(
                at: folder.appendingPathComponent("fsCachedData"), withIntermediateDirectories: true)
            for name in ["Cache.db", "Cache.db-shm", "Cache.db-wal", "fsCachedData/reply", "other"] {
                try Data("synthetic".utf8).write(to: folder.appendingPathComponent(name))
            }
        }

        func contents(_ folder: URL) throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        }

        func cleanUp() {
            try? FileManager.default.removeItem(at: self.root)
            self.defaults.removePersistentDomain(forName: self.suite)
        }
    }

    private static let all = ["Cache.db", "Cache.db-shm", "Cache.db-wal", "fsCachedData", "other"]

    @Test
    func `the old cache is deleted once, and only in this app's folder`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let own = fixture.folder(TokenBarProduct.bundleIdentifier)
        let others = ["CodexBar", "com.steipete.codexbar", "dev.tokenbar.TokenBar"].map(fixture.folder)
        for folder in [own] + others {
            try fixture.fill(folder)
        }

        #expect(TokenBarResponseCache.removeOnce(
            bundleIdentifier: TokenBarProduct.bundleIdentifier, caches: fixture.root, defaults: fixture.defaults))
        #expect(try fixture.contents(own) == ["other"])
        for folder in others {
            #expect(try fixture.contents(folder) == Self.all)
        }

        // The system's shared cache may make a new file later. It is left alone.
        try fixture.fill(own)
        #expect(TokenBarResponseCache.removeOnce(
            bundleIdentifier: TokenBarProduct.bundleIdentifier, caches: fixture.root, defaults: fixture.defaults))
        #expect(try fixture.contents(own) == Self.all)
    }

    @Test(arguments: ["com.steipete.codexbar", nil])
    func `any other bundle deletes nothing`(bundleIdentifier: String?) throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let own = fixture.folder(TokenBarProduct.bundleIdentifier)
        try fixture.fill(own)
        #expect(!TokenBarResponseCache.removeOnce(
            bundleIdentifier: bundleIdentifier, caches: fixture.root, defaults: fixture.defaults))
        #expect(try fixture.contents(own) == Self.all)
    }

    @Test
    func `a linked folder is not followed, and a missing one is fine`() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let target = fixture.folder("target")
        try fixture.fill(target)
        try FileManager.default.createSymbolicLink(
            at: fixture.root.appendingPathComponent(TokenBarProduct.bundleIdentifier), withDestinationURL: target)
        #expect(TokenBarResponseCache.removeOnce(
            bundleIdentifier: TokenBarProduct.bundleIdentifier, caches: fixture.root, defaults: fixture.defaults))
        #expect(try fixture.contents(target) == Self.all)

        let empty = try Fixture()
        defer { empty.cleanUp() }
        #expect(TokenBarResponseCache.removeOnce(
            bundleIdentifier: TokenBarProduct.bundleIdentifier, caches: empty.root, defaults: empty.defaults))
    }
}
