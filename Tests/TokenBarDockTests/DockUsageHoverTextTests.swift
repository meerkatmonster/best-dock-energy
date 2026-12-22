import AppKit
import Foundation
import Testing
@testable import TokenBarDock

/// What the usage panel's hover text and VoiceOver value say beyond the figures: missing limits, missing figures,
/// the pace, a tighter model limit, today's use, and how to use the panel.
@MainActor
struct DockUsageHoverTextTests {
    static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    static let day: TimeInterval = 86400
    static let hour: TimeInterval = 3600

    static func window(
        left: Double,
        resetsIn: TimeInterval? = nil,
        runsOutIn: TimeInterval? = nil,
        lasts: Bool = false,
        daily: Int? = nil) -> DockUsageWindow
    {
        let hasPace = lasts || runsOutIn != nil
        return DockUsageWindow(
            percentLeft: left,
            resetsAt: resetsIn.map { self.now.addingTimeInterval($0) },
            pace: hasPace ? DockUsagePace(
                runsOutAt: runsOutIn.map { self.now.addingTimeInterval($0) },
                expectedPercentUsed: 50,
                dailyAllowance: daily) : nil)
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

    @Test
    func `beside agents at a small Dock a sentence keeps the width it needs, and rows do not`() throws {
        var codex = Self.codex(age: nil)
        codex.notice = "Install the Codex CLI to see usage"
        var antigravity = Self.codex(age: nil)
        antigravity.id = "antigravity"
        antigravity.notice = "Install the Antigravity CLI to see usage"
        func view(_ providers: [DockProviderUsage]) -> DockUsageContentView {
            let view = DockUsagePanelLayoutTests.view(tiles: 6, tileSize: 33, providers: providers)
            view.snapshot.agents = DockAgentsSummary(
                status: .ready,
                activeCount: 3,
                peakToday: 3,
                peakAt: nil,
                attention: [],
                pause: .running,
                takenAt: Self.now)
            return view
        }
        let sentence = view([codex, antigravity])
        let layout = try #require(sentence.sectionLayout)
        #expect(layout.agentsStyle == .narrow)
        #expect(sentence.centeredMessage(fitting: layout.usage.size) == """
        Install the Codex CLI to see usage
        Install the Antigravity CLI to see usage
        """)
        codex.session = Self.window(left: 5)
        #expect(view([codex, antigravity]).sectionLayout?.agentsStyle == .full)
    }

    // MARK: - Pace

    @Test
    func `the limit that runs out first is named with how long before its reset`() {
        let weekly = Self.window(
            left: 38, resetsIn: 3 * Self.day + 9 * Self.hour, runsOutIn: Self.day + 6 * Self.hour, daily: 11)
        #expect(Self
            .text(Self.codex(session: Self.window(left: 82, resetsIn: 7200, lasts: true), weekly: weekly)) == """
            Codex: session 82% left (resets in 2 hr), weekly 38% left (resets in 3 days 9 hr). \
            At this pace the weekly limit runs out in 1 day 6 hr, 2 days 3 hr before it resets. \
            To make it last, use about 11% a day. Updated 2 min ago.
            """)
        // Both run out: the sooner one, and no advice that belongs to the other.
        let session = Self.window(left: 10, resetsIn: 7200, runsOutIn: 1800)
        let both = Self.text(Self.codex(session: session, weekly: weekly))
        #expect(both.contains("At this pace the session limit runs out in 30 min, 1 hr 30 min before it resets."))
        #expect(!both.contains("weekly limit runs out"))
        #expect(!both.contains("a day."))
    }

    @Test
    func `limits that last are said to, for the windows with a forecast`() {
        let session = Self.window(left: 82, resetsIn: 7200, lasts: true)
        let weekly = Self.window(left: 60, resetsIn: Self.day, lasts: true)
        #expect(Self.text(Self.codex(session: session, weekly: weekly))
            .contains("At this pace both limits last until they reset."))
        #expect(Self.text(Self.codex(session: Self.window(left: 100, resetsIn: 9000), weekly: weekly))
            .contains("At this pace the weekly limit lasts until it resets."))
        #expect(!Self.text(Self.codex(session: Self.window(left: 82, resetsIn: 7200))).contains("pace"))
        // The week that stands in is a model's own, and named so.
        var claude = Self.codex(weekly: weekly)
        claude.weeklySpokenModel = "Fable"
        #expect(Self.text(claude).contains("At this pace the weekly (Fable) limit lasts until it resets."))
    }

    /// Session and week last; the model's week is what a test gives.
    private static func claude(
        session: Double = 80, week: Double = 85, model: DockUsageWindow?) -> DockProviderUsage
    {
        var claude = self.codex(
            session: self.window(left: session, resetsIn: 7200, lasts: session > 0),
            weekly: self.window(left: week, resetsIn: 5 * self.day, lasts: week > 0))
        claude.modelWeek = model.map { DockModelLimit(model: "Fable", window: $0) }
        return claude
    }

    @Test
    func `a model limit that runs out first is the one named`() {
        let model = Self.window(left: 5, resetsIn: 5 * Self.day, runsOutIn: 6 * Self.hour)
        #expect(Self.text(Self.claude(model: model)) == """
        Codex: session 80% left (resets in 2 hr), weekly 85% left (resets in 5 days), \
        weekly (Fable) 5% left (resets in 5 days). \
        At this pace the weekly (Fable) limit runs out in 6 hr, 4 days 18 hr before it resets. Updated 2 min ago.
        """)
    }

    @Test
    func `nothing is said to last beside a used-up week or model limit, or a model limit without a forecast`() {
        for left in [0, 0.4, 5] {
            let model = Self.window(left: left, resetsIn: 5 * Self.day)
            #expect(!Self.text(Self.claude(model: model)).contains("pace"), "\(left)")
        }
        #expect(!Self.text(Self.claude(week: 0, model: nil)).contains("pace"))
        // A used-up session comes back in hours, so what the week does still matters.
        #expect(Self.text(Self.claude(session: 0, model: nil))
            .contains("At this pace the weekly limit lasts until it resets."))
        // One that runs out is said whatever else is used up.
        var claude = Self.claude(model: Self.window(left: 0, resetsIn: 5 * Self.day))
        claude.weekly = Self.window(left: 20, resetsIn: 5 * Self.day, runsOutIn: Self.day)
        #expect(Self.text(claude).contains("At this pace the weekly limit runs out in 1 day,"))
    }

    @Test
    func `a model limit that lasts is counted with the others`() {
        let model = Self.window(left: 60, resetsIn: 5 * Self.day, lasts: true)
        #expect(Self.text(Self.claude(model: model)).contains("At this pace all limits last until they reset."))
        // The session has no forecast yet: the tighter of the two weeks is named.
        var early = Self.claude(model: model)
        early.session = Self.window(left: 100, resetsIn: 5 * Self.hour)
        #expect(Self.text(early).contains("At this pace the weekly (Fable) limit lasts until it resets."))
    }

    @Test
    func `there is no forecast from old or failed figures, or once its moment has passed`() {
        let weekly = Self.window(left: 5, resetsIn: Self.day, runsOutIn: Self.hour, daily: 2)
        var provider = Self.codex(weekly: weekly)
        #expect(Self.text(provider).contains("pace"))
        provider.updatedAt = Self.now.addingTimeInterval(-11 * 60)
        #expect(!Self.text(provider).contains("pace"))
        provider.updatedAt = Self.now
        provider.isStale = true
        #expect(!Self.text(provider).contains("pace"))
        #expect(!Self.text(Self.codex(weekly: Self.window(left: 5, resetsIn: Self.day, runsOutIn: -60)))
            .contains("pace"))
        #expect(!Self.text(Self.codex(weekly: Self.window(left: 5, resetsIn: -60, lasts: true))).contains("pace"))
    }

    // MARK: - Model limit, today

    @Test
    func `a tighter model limit joins the list in the same words`() {
        var claude = Self.codex(session: Self.window(left: 82), weekly: Self.window(left: 60))
        claude.modelWeek = DockModelLimit(
            model: "Fable", window: Self.window(left: 5, resetsIn: 2 * Self.day + 3 * Self.hour))
        #expect(Self.text(claude)
            .contains("weekly 60% left, weekly (Fable) 5% left (resets in 2 days 3 hr)."))
        #expect(Self.text(claude, showsUsed: true).contains("weekly (Fable) 95% used"))
    }

    @Test
    func `today's use is said only on the day it was counted`() {
        var provider = Self.codex(session: Self.window(left: 82), weekly: Self.window(left: 60))
        let today = DateInterval(start: Self.now.addingTimeInterval(-Self.hour), duration: Self.day)
        provider.today = DockUsageToday(tokens: "84M", cost: "$62.10", day: today)
        #expect(Self.text(provider).hasSuffix("Today: 84M tokens, about $62.10 at API prices. Updated 2 min ago."))
        provider.today = DockUsageToday(tokens: "84M", day: today)
        #expect(Self.text(provider).contains("Today: 84M tokens."))
        provider.today = DockUsageToday(tokens: "84M", cost: "$62.10", isPartial: true, day: today)
        #expect(Self.text(provider).contains("Today: at least 84M tokens."))
        #expect(!Self.text(provider).contains("$"))
        let yesterday = DateInterval(start: Self.now.addingTimeInterval(-Self.day - 60), duration: Self.day)
        provider.today = DockUsageToday(tokens: "84M", day: yesterday)
        #expect(!Self.text(provider).contains("Today"))
        // Beside a missing CLI it still reads as sentences.
        var missing = Self.codex(age: nil)
        missing.today = DockUsageToday(tokens: "84M", day: today)
        missing.notice = "Install the Codex CLI to see usage"
        #expect(Self.text(missing) == "Codex: Install the Codex CLI to see usage. Today: 84M tokens.")
        missing.notice = nil
        missing.isStale = true
        #expect(Self.text(missing) == "Codex: Couldn't get usage. Click for details. Today: 84M tokens.")
    }

    // MARK: - Outages

    @Test
    func `an outage is said in one sentence, before the age of the figures`() {
        var provider = Self.codex(session: Self.window(left: 82))
        let expected: [(DockServiceStatus.Level, String)] = [
            (.minor, "Its status page reports a partial outage."),
            (.major, "Its status page reports a major outage."),
            (.critical, "Its status page reports a critical issue."),
        ]
        for (level, sentence) in expected {
            provider.serviceStatus = DockServiceStatus(level: level, readAt: Self.now.addingTimeInterval(-60))
            #expect(Self.text(provider).hasSuffix("\(sentence) Updated 2 min ago."))
        }
        provider.serviceStatus = nil
        #expect(!Self.text(provider).contains("status page"))
    }

    @Test
    func `a status read an hour ago is no longer said`() {
        var provider = Self.codex(session: Self.window(left: 82))
        provider.serviceStatus = DockServiceStatus(level: .major, readAt: Self.now.addingTimeInterval(-Self.hour + 1))
        #expect(Self.text(provider).contains("status page"))
        provider.serviceStatus?.readAt = Self.now.addingTimeInterval(-Self.hour)
        #expect(!Self.text(provider).contains("status page"))
    }

    @Test
    func `an outage is also said of a provider without figures`() {
        var missing = Self.codex(age: nil)
        missing.isStale = true
        missing.serviceStatus = DockServiceStatus(level: .major, readAt: Self.now)
        #expect(Self.text(missing) ==
            "Codex: Couldn't get usage. Click for details. Its status page reports a major outage.")
        missing.isStale = false
        #expect(Self.text(missing) == "Codex: no data. Its status page reports a major outage.")
    }

    // MARK: - Age

    @Test
    func `a row with a slower refresh of its own ages by it, and a failed refresh still counts at once`() {
        var provider = Self.codex(session: Self.window(left: 82), age: 20 * 60)
        #expect(provider.isOutdated(now: Self.now))
        provider.outdatedAge = 22.5 * 60
        #expect(!provider.isOutdated(now: Self.now))
        #expect(Self.text(provider).hasSuffix("Updated 20 min ago."))
        provider.isStale = true
        #expect(provider.isOutdated(now: Self.now))
    }

    // MARK: - How to use the panel

    @Test
    func `the click hint ends the hover text until it is switched off, and never the accessibility value`() {
        let hint = "\nClick for details, right-click for options"
        let view = DockUsagePanelLayoutTests.view(tiles: 2)
        #expect(view.accessibilityHelp() == "Click for details")
        #expect(view.toolTip?.contains(hint) == false)
        view.showsClickHint = true
        #expect(view.toolTip?.hasSuffix(hint) == true)
        #expect((view.accessibilityValue() as? String)?.contains("Click for details") == false)

        // With the AGENTS section each part has its own text; only the figures' part ends with the hint.
        view.snapshot.agents = DockAgentsSummary(
            status: .ready,
            activeCount: 2,
            peakToday: 3,
            peakAt: nil,
            attention: [],
            pause: .running,
            takenAt: Self.now)
        #expect(view.toolTipText(for: .usage).hasSuffix(hint))
        #expect(!view.toolTipText(for: .agents).contains(hint))
        view.showsClickHint = false
        #expect(!view.toolTipText(for: .usage).contains(hint))
    }
}
