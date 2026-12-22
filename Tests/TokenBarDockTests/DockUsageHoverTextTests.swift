import AppKit
import Foundation
import Testing
@testable import TokenBarDock

/// What the usage panel's hover text and VoiceOver value say beyond the figures: missing limits and
/// missing figures.
@MainActor
struct DockUsageHoverTextTests {
    static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    static let day: TimeInterval = 86400
    static let hour: TimeInterval = 3600

    static func window(
        left: Double,
        resetsIn: TimeInterval? = nil) -> DockUsageWindow
    {
        DockUsageWindow(
            percentLeft: left,
            resetsAt: resetsIn.map { self.now.addingTimeInterval($0) })
    }

    static func codex(
        session: DockUsageWindow? = nil,
        weekly: DockUsageWindow? = nil,
        age: TimeInterval? = 120) -> DockProviderUsage
    {
        DockProviderUsage(
            id: "codex",
            name: "Codex",
            tint: .systemTeal,
            session: session,
            weekly: weekly,
            updatedAt: age.map { self.now.addingTimeInterval(-$0) })
    }

    static func text(_ provider: DockProviderUsage, showsUsed: Bool = false) -> String {
        DockUsageFormatting.summary(
            for: DockPanelSnapshot(providers: [provider], showsUsed: showsUsed), now: self.now)
    }

    // MARK: - No limits, no figures

    @Test
    func `a fresh reading with neither window says so and mentions credits only when there are some`() {
        var provider = Self.codex()
        #expect(Self.text(provider) == "Codex isn't reporting session or weekly limits. Updated 2 min ago.")
        provider.credits = DockCreditBalance(amount: "1,250.5", shortAmount: "1.3K")
        #expect(Self.text(provider) == """
        Codex: 1,250.5 credits left. Codex isn't reporting session or weekly limits. Click for credits. \
        Updated 2 min ago.
        """)
        // One window is enough for the ordinary sentence, and the balance is then left to the menu.
        provider.weekly = Self.window(left: 40)
        #expect(!Self.text(provider).contains("credits"))
        #expect(Self.text(provider).hasPrefix("Codex: weekly 40% left. Codex isn't reporting a session limit"))
    }

    @Test
    func `an answer without limits needs no reading time, and other windows are not called session or weekly`() {
        var claude = DockProviderUsage(id: "claude", name: "Claude", tint: .systemOrange)
        #expect(Self.text(claude) == "Claude: no data")
        claude.reportsNoLimits = true
        #expect(Self.text(claude) == "Claude isn't reporting session or weekly limits.")
        var example = DockProviderUsage(
            id: "example",
            name: "Example",
            tint: .systemTeal,
            updatedAt: Self.now,
            sessionName: "Spend",
            weeklyName: "Balance")
        #expect(Self.text(example) == "Example isn't reporting any limits. Updated just now.")
        example.isStale = true
        #expect(Self.text(example) == "Example: Couldn't get usage. Click for details.")
    }

    @Test
    func `without figures the text says what to do, never that figures are old`() {
        var provider = Self.codex(age: nil)
        provider.isStale = true
        #expect(Self.text(provider) == "Codex: Couldn't get usage. Click for details.")
        provider.notice = "Install the Codex CLI to see usage"
        #expect(Self.text(provider) == "Codex: Install the Codex CLI to see usage")
        // With figures from before, they are what matters.
        provider.session = Self.window(left: 82)
        provider.updatedAt = Self.now.addingTimeInterval(-25 * 60)
        #expect(Self.text(provider) == "Codex: session 82% left. Couldn't refresh. Showing figures from 25 min ago.")
        // A failed refresh that last knew a balance says how old it is.
        provider.session = nil
        provider.credits = DockCreditBalance(amount: "12", shortAmount: "12")
        #expect(Self.text(provider) == "Codex: 12 credits left. Couldn't refresh. Showing figures from 25 min ago.")
    }

    @Test
    func `a panel with nothing but install notices shows the words where they fit`() {
        var codex = Self.codex(age: nil)
        codex.notice = "Install the Codex CLI to see usage"
        func message(_ providers: [DockProviderUsage], tiles: Int) -> String? {
            let view = DockUsagePanelLayoutTests.view(tiles: tiles, tileSize: 52, providers: providers)
            return view.sectionLayout.flatMap { view.centeredMessage(fitting: $0.usage.size) }
        }
        #expect(message([codex], tiles: 2) == "Install the Codex CLI to see usage")
        #expect(message([codex], tiles: 1) == nil)
        #expect(message([codex, Self.codex(session: Self.window(left: 5))], tiles: 4) == nil)
        #expect(message([], tiles: 1) == "No usage yet")
        codex.credits = DockCreditBalance(amount: "12", shortAmount: "12")
        #expect(message([codex], tiles: 2) == nil)
    }
}
