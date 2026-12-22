import AppKit
import Foundation
import Testing
import TokenBarDock
@testable import CodexBar

/// Clearing failed and stopped agents through the app's agents controller, with fakes and throwaway defaults.
@MainActor
struct TokenBarAgentsClearTests {
    private typealias Base = TokenBarAgentsControllerTests

    private static let live = OrcaAgentMonitor.Reading(source: .socket, lastSuccessAt: Base.now, isHeldOver: false)

    private static func failed(_ count: Int) -> [OrcaAgent] {
        (0..<count).map { Base.agent("f\($0)", .failed) }
    }

    /// A started controller on `defaults`; a second one stands in for a relaunch.
    private static func harness(_ defaults: UserDefaults? = nil) -> Base.Harness {
        let harness = Base.Harness()
        harness.clearedDefaults = defaults
        harness.feed.reading = self.live
        harness.controller.start()
        return harness
    }

    private static func withDefaults(_ body: @MainActor (UserDefaults) throws -> Void) throws {
        let name = "TokenBarAgentsClearTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    private static func attention(_ harness: Base.Harness) -> [String] {
        harness.controller.summary?.attention.map(\.id) ?? []
    }

    @Test
    func `the panel's control clears what it showed, at once and everywhere, and says so`() {
        let harness = Self.harness()
        let agents = [Base.agent("a", .needsApproval), Base.agent("w", .working)] + Self.failed(7)
        let peak = OrcaAgentsPeak(count: 9, at: nil)
        harness.feed.send(Base.snapshot(agents), peak: peak)
        #expect(Self.attention(harness).count == 8)

        let changes = harness.changes
        harness.controller.handleClick(.clearButton(Self.failed(7)))
        #expect(harness.changes > changes)
        #expect(harness.panel.menus.isEmpty)
        #expect(harness.orca.opened.isEmpty)
        #expect(Self.attention(harness) == ["a"])
        #expect(harness.controller.summary?.activeCount == 2)
        #expect(harness.controller.summary?.peakToday == 9)
        #expect(harness.announcements == ["Cleared 7 agents"])
        // The same list again, and a second click before the panel redrew.
        harness.feed.send(Base.snapshot(agents), peak: peak)
        harness.controller.handleClick(.clearButton(Self.failed(7)))
        #expect(Self.attention(harness) == ["a"])
        #expect(harness.announcements.count == 1)
    }

    @Test
    func `an agent that failed after the control was drawn keeps alerting`() {
        let harness = Self.harness()
        var again = Self.failed(1)[0]
        again.since = Base.now
        harness.feed.send(Base.snapshot([again, Base.agent("new", .failed), Base.agent("f1", .failed)]))
        harness.controller.handleClick(.clearButton(Self.failed(2)))
        #expect(Set(Self.attention(harness)) == ["f0", "new"])
    }

    @Test
    func `the menu's command clears, and the open menu drops the ended section`() throws {
        let harness = Self.harness()
        harness.feed.send(Base.snapshot(Self.failed(3) + [Base.agent("s", .stopped)]))
        harness.controller.presentAgentsMenu()
        let menu = try #require(harness.panel.menus.last)
        let item = try #require(menu.items.first { $0.title == "Clear All Failed and Stopped (4)" })
        let target = try #require(item.target as? NSObject)
        try target.perform(#require(item.action), with: item)
        #expect(Self.attention(harness).isEmpty)

        harness.controller.presentAgentsMenu()
        let titles = try #require(harness.panel.menus.last).items.map(\.title)
        #expect(!titles.contains { $0.hasPrefix("Clear All") || $0.hasPrefix("Failed or Stopped") })
    }

    @Test
    func `a menu that is open while agents are cleared updates at once`() {
        let harness = Self.harness()
        harness.feed.send(Base.snapshot(Self.failed(3)))
        var before: [String] = []
        var after: [String] = []
        harness.panel.whileOpen = { menu in
            before = menu.items.map(\.title)
            harness.controller.clear(Self.failed(3))
            after = menu.items.map(\.title)
        }
        harness.controller.presentAgentsMenu()
        #expect(before.contains("Clear All Failed (3)"))
        #expect(!after.contains { $0.hasPrefix("Clear All") || $0.hasPrefix("Failed or Stopped") })
        #expect(!after.isEmpty)
    }

    @Test
    func `cleared agents stay cleared across a relaunch`() throws {
        try Self.withDefaults { defaults in
            let first = Self.harness(defaults)
            first.feed.send(Base.snapshot(Self.failed(2)))
            first.controller.clear(Self.failed(2))

            let second = Self.harness(defaults)
            second.feed.send(Base.snapshot(Self.failed(3)))
            #expect(Self.attention(second) == ["f2"])
        }
    }

    @Test
    func `only a complete, current reading forgets a cleared agent`() throws {
        try Self.withDefaults { defaults in
            let harness = Self.harness(defaults)
            harness.feed.send(Base.snapshot(Self.failed(1)))
            harness.controller.clear(Self.failed(1))

            @MainActor
            func send(_ agents: [OrcaAgent], _ status: OrcaFeedStatus, _ reading: OrcaAgentMonitor.Reading) {
                harness.feed.reading = reading
                harness.feed.send(Base.snapshot(agents, status: status))
            }
            var partial = Self.live
            partial.gap = .workspaces
            var heldOver = Self.live
            heldOver.isHeldOver = true
            var failing = Self.live
            failing.failure = .cli
            for reading in [partial, heldOver, failing] {
                send([], .ready, reading)
                send([], .unreachable, reading)
                send(Self.failed(1), .ready, Self.live)
                #expect(Self.attention(harness).isEmpty)
            }
            // Missing for a moment, as while Orca restarts: still cleared.
            send([], .ready, Self.live)
            send(Self.failed(1), .ready, Self.live)
            #expect(Self.attention(harness).isEmpty)
            // Seen working again: forgotten, on disk too.
            send([Base.agent("f0", .working)], .ready, Self.live)
            send(Self.failed(1), .ready, Self.live)
            #expect(Self.attention(harness) == ["f0"])
            let relaunched = Self.harness(defaults)
            relaunched.feed.send(Base.snapshot(Self.failed(1)))
            #expect(Self.attention(relaunched) == ["f0"])
        }
    }

    @Test
    func `leaving failed agents out still leaves them out, with nothing to clear`() throws {
        let harness = Self.harness()
        harness.settings.includesEnded = false
        harness.feed.send(Base.snapshot(Self.failed(2) + [Base.agent("a", .needsApproval)]))
        #expect(Self.attention(harness) == ["a"])
        harness.controller.presentAgentsMenu()
        let menu = try #require(harness.panel.menus.last)
        #expect(!menu.items.contains { $0.title.hasPrefix("Clear All") })
        harness.settings.includesEnded = true
        #expect(Self.attention(harness).count == 3)
    }

    @Test
    func `polls do not write what is remembered, and a week's absence forgets it`() throws {
        try Self.withDefaults { defaults in
            let key = "tokenBarDockClearedOrcaAgents"
            let harness = Self.harness(defaults)
            harness.feed.send(Base.snapshot(Self.failed(1)))
            harness.controller.clear(Self.failed(1))
            #expect(defaults.data(forKey: key) != nil)
            // Anything a poll wrote would put the key back.
            defaults.removeObject(forKey: key)
            for _ in 0..<20 {
                harness.now.addTimeInterval(600)
                harness.feed.send(Base.snapshot(Self.failed(1)))
                harness.feed.send(Base.snapshot([]))
            }
            #expect(defaults.data(forKey: key) == nil)
            harness.now.addTimeInterval(86400)
            harness.feed.send(Base.snapshot(Self.failed(1)))
            #expect(defaults.data(forKey: key) != nil)

            harness.now.addTimeInterval(7 * 86400)
            harness.feed.send(Base.snapshot([]))
            harness.feed.send(Base.snapshot(Self.failed(1)))
            #expect(Self.attention(harness).isEmpty)
            harness.now.addTimeInterval(9 * 86400)
            harness.feed.send(Base.snapshot([]))
            #expect(defaults.data(forKey: key) == nil)
        }
    }
}
