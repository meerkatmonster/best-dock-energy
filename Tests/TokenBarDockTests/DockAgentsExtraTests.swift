import AppKit
import Foundation
import Testing
@testable import TokenBarDock

/// What a panel seven icons wide shows beside the counts of agents and subagents.
@MainActor
struct DockAgentsExtraTests {
    private typealias Section = DockAgentsSectionTests
    private static let now = Section.now

    private static func summary(_ extra: DockAgentsExtra, attention: [OrcaAgent] = []) -> DockAgentsSummary {
        var summary = Section.summary(active: 2, peak: 4, attention: attention)
        summary.subagentCount = 11
        summary.subagentPeakToday = 17
        summary.extra = extra
        summary.finishedCount = 3
        summary.longestWorking = self.agent(.working, minutes: 100)
        summary.lastHour = [2, 2, 3, 5, 9, 12, nil, 14, 13, 10, 7, 13]
        summary.families = [
            DockAgentFamily(isActive: true, subagents: 11), DockAgentFamily(isActive: true, subagents: 0),
        ]
        return summary
    }

    private static func agent(_ state: OrcaAgentState, minutes: Double, id: String = "Alpha") -> OrcaAgent {
        var agent = Section.agent(.claude, state, workspace: id)
        agent.since = self.now.addingTimeInterval(-minutes * 60)
        return agent
    }

    private static func provider(
        _ name: String = "Claude",
        session: DockUsageWindow? = nil,
        weekly: DockUsageWindow? = nil) -> DockProviderUsage
    {
        DockProviderUsage(
            id: name.lowercased(),
            name: name,
            tint: .systemOrange,
            session: session,
            weekly: weekly,
            updatedAt: self.now)
    }

    /// A limit that runs out after `runsOut` hours, or lasts.
    private static func window(left: Double = 40, runsOut hours: Double?) -> DockUsageWindow {
        DockUsageWindow(
            percentLeft: left,
            resetsAt: self.now.addingTimeInterval(100 * 3600),
            pace: DockUsagePace(
                runsOutAt: hours.map { self.now.addingTimeInterval($0 * 3600) }, expectedPercentUsed: 50))
    }

    private static func day(_ now: Date = Self.now) -> DateInterval {
        DateInterval(start: now.addingTimeInterval(-3600), duration: 86400)
    }

    private static func view(
        _ summary: DockAgentsSummary,
        tiles: Int = 7,
        tileSize: CGFloat = 33) -> DockUsageContentView
    {
        let view = Section.view(tiles: tiles, tileSize: tileSize, agents: summary)
        view.snapshot.providers = [
            self.provider(session: self.window(runsOut: 2.6), weekly: self.window(runsOut: nil)),
            self.provider("Codex", session: self.window(runsOut: nil), weekly: self.window(runsOut: 30)),
        ]
        view.snapshot.spentToday = DockSpentToday(amount: "$42.17", shortAmount: "$42", day: self.day())
        view.onAgentsClick = { _ in }
        return view
    }

    private static func sideRows(_ view: DockUsageContentView) throws -> DockAgentsSectionLayout {
        let layout = try #require(view.sectionLayout)
        return try #require(view.agentsSectionLayout(in: layout))
    }

    // MARK: - Places

    @Test(arguments: [33, 48] as [CGFloat])
    func `each choice has its place beside the counts, and the counts stay`(tileSize: CGFloat) throws {
        let expected: [DockAgentsExtra: [DockAgentsRow]] = [
            .peaks: [.peak, .subagentPeak], .finished: [.finished, .subagentPeak],
            .oldest: [.oldest, .subagentPeak], .limit: [.limit, .subagentPeak],
            .spentToday: [.spentToday, .subagentPeak], .lastHour: [.lastHour], .dots: [.dots],
        ]
        #expect(expected.count == DockAgentsExtra.allCases.count)
        for (extra, rows) in expected {
            let inner = try Self.sideRows(Self.view(Self.summary(extra), tileSize: tileSize))
            #expect(inner.rowContents == [.active, .subagents])
            #expect(inner.sideRowContents == rows)
            #expect(inner.sideRows.count == rows.count)
            #expect(inner.sideRows.map(\.minY).min() == inner.rows.map(\.minY).min())
            #expect(inner.sideRows.map(\.maxY).max() == inner.rows.map(\.maxY).max())
        }
    }

    @Test
    func `a choice with nothing to show leaves its place to the peaks`() throws {
        for extra in [DockAgentsExtra.finished, .oldest, .dots] {
            var summary = Self.summary(extra)
            summary.finishedCount = 0
            summary.longestWorking = nil
            summary.families = []
            #expect(try Self.sideRows(Self.view(summary)).sideRowContents == [.peak, .subagentPeak])
        }
    }

    @Test(arguments: DockAgentsExtra.allCases)
    func `what needs attention and Clear take its place`(extra: DockAgentsExtra) throws {
        let failed = [Section.agent(.claude, .failed, workspace: "Failed")]
        for (attention, rows) in [
            ([Section.busy[0]], [.attention(0), .subagentPeak]), (failed, [.clear, .attention(0)]),
        ] as [([OrcaAgent], [DockAgentsRow])] {
            let view = Self.view(Self.summary(extra, attention: attention))
            #expect(try Self.sideRows(view).sideRowContents == rows)
        }
    }

    @Test(arguments: DockAgentsExtra.allCases)
    func `a narrower panel looks and reads the same whatever is chosen`(extra: DockAgentsExtra) throws {
        let chosen = Self.view(Self.summary(extra), tiles: 6)
        let plain = Self.view(Self.summary(.peaks), tiles: 6)
        #expect(try Self.sideRows(chosen) == Self.sideRows(plain))
        #expect(chosen.contentDescription == plain.contentDescription)
    }

    @Test
    func `each choice draws something of its own`() throws {
        let stills = try DockAgentsExtra.allCases.map { try DockAgentsClearTests.render(Self.view(Self.summary($0))) }
        #expect(Set(stills).count == stills.count)
    }

    // MARK: - Figures

    @Test
    func `the agent that has worked longest is one that works`() {
        let agents = [
            Self.agent(.needsAnswer, minutes: 300, id: "waits"), Self.agent(.finished, minutes: 400, id: "done"),
            Self.agent(.working, minutes: 48, id: "a"), Self.agent(.monitoring, minutes: 60, id: "b"),
        ]
        let snapshot = OrcaAgentsSnapshot(status: .ready, agents: agents, takenAt: Self.now)
        #expect(snapshot.longestWorking?.workspace.displayName == "b")
    }

    @Test
    func `families count active agents, and done ones whose subagents still run`() {
        var parent = Self.agent(.working, minutes: 1, id: "a")
        parent.subagents = 3
        var done = Self.agent(.finished, minutes: 1, id: "b")
        done.subagents = 5
        let agents = [
            Self.agent(.finished, minutes: 1, id: "c"),
            Self.agent(.needsAnswer, minutes: 1, id: "d"),
            parent,
            done,
        ]
        let snapshot = OrcaAgentsSnapshot(status: .ready, agents: agents, takenAt: Self.now)
        #expect(snapshot.families == [
            DockAgentFamily(isActive: false, subagents: 5), DockAgentFamily(isActive: true, subagents: 3),
            DockAgentFamily(isActive: true, subagents: 0),
        ])
    }

    @Test
    func `durations take one unit and round down`() {
        for (minutes, text) in [
            (0.5, "<1m"), (1, "1m"), (59.9, "59m"), (60, "1h"), (119, "1h"), (47 * 60, "47h"), (49 * 60, "2d"),
        ] as [(Double, String)] {
            let duration = DockAgentsFormatting.briefDuration(minutes * 60)
            #expect(duration.figure + duration.unit == text)
        }
    }

    @Test
    func `the limit shown is the first to run out, over every provider`() {
        func outlook(_ providers: [DockProviderUsage]) -> DockLimitOutlook {
            DockUsageFormatting.limitOutlook(for: DockPanelSnapshot(providers: providers), now: Self.now)
        }
        let lasting = Self.window(runsOut: nil)
        #expect(outlook([
            Self.provider(session: Self.window(runsOut: 9), weekly: Self.window(runsOut: 30)),
            Self.provider("Codex", session: lasting, weekly: Self.window(runsOut: 2)),
        ]) == .runsOut(name: "Codex weekly", at: Self.now.addingTimeInterval(7200)))
        #expect(outlook([Self.provider(session: lasting, weekly: lasting)]) == .lasts)
        // Used up already: neither the next to run out nor something that lasts.
        let empty = DockUsageWindow(percentLeft: 0, resetsAt: Self.now.addingTimeInterval(3600))
        #expect(outlook([Self.provider(session: empty, weekly: lasting)]) == .unknown)
        #expect(outlook([Self.provider(session: empty, weekly: Self.window(runsOut: 3))])
            == .runsOut(name: "Claude weekly", at: Self.now.addingTimeInterval(10800)))
        // A forecast already past, figures that are out of date, and none at all.
        #expect(outlook([Self.provider(session: Self.window(runsOut: -1), weekly: lasting)]) == .unknown)
        var stale = Self.provider(session: Self.window(runsOut: 2))
        stale.isStale = true
        #expect(outlook([stale]) == .unknown)
        #expect(outlook([]) == .unknown)
    }

    @Test
    func `today's cost is drawn on its own day only, with a plus where it is a lower bound`() {
        var spent = DockSpentToday(amount: "$42.17", shortAmount: "$42", day: Self.day())
        #expect(DockAgentsFormatting.spentText(spent, now: Self.now) == "$42")
        spent.isLowerBound = true
        #expect(DockAgentsFormatting.spentText(spent, now: Self.now) == "$42+")
        #expect(DockAgentsFormatting.spentText(spent, now: Self.now.addingTimeInterval(86400)) == nil)
        #expect(DockAgentsFormatting.spentText(nil, now: Self.now) == nil)
    }

    @Test
    func `the last hour keeps the most at once in each five minutes`() {
        let start = Date(timeIntervalSinceReferenceDate: 300 * 1_000_000)
        var hour = OrcaActivityHour()
        #expect(hour.bars(at: start) == Array(repeating: nil, count: 12))
        hour.record(4, at: start)
        hour.record(9, at: start.addingTimeInterval(100))
        hour.record(2, at: start.addingTimeInterval(299))
        hour.record(0, at: start.addingTimeInterval(600))
        #expect(hour.bars(at: start.addingTimeInterval(700)) == Array(repeating: nil, count: 9) + [9, nil, 0])
        // An hour on, the first has left.
        hour.record(1, at: start.addingTimeInterval(3600))
        #expect(hour.bars(at: start.addingTimeInterval(3600)) == [nil, 0] + Array(repeating: nil, count: 9) + [1])
        // The clock was set back: nothing from the future stays.
        hour.record(5, at: start)
        #expect(hour.bars(at: start).compactMap(\.self) == [5])
    }

    // MARK: - Dots

    private static func dots(_ families: [(Bool, Int)], scale: CGFloat = 0.6875) -> (DockAgentDots, CGRect) {
        let rect = CGRect(x: 10, y: 5, width: 48 * scale, height: 40 * scale)
        let dots = DockAgentDots(
            families: families.map { DockAgentFamily(isActive: $0.0, subagents: $0.1) },
            in: rect,
            scale: scale,
            alone: CGSize(width: 20 * scale, height: 7 * scale))
        return (dots, rect)
    }

    @Test
    func `there is a dot for every agent and subagent, inside the column and apart`() {
        for families in [
            [(true, 11), (true, 0)], [(true, 0)], [(true, 3), (false, 2), (true, 1)],
            Array(repeating: (true, 0), count: 6), [(true, 30), (true, 20), (true, 4)],
        ] {
            let (layout, rect) = Self.dots(families)
            #expect(layout.dots.count(where: { $0.kind == .subagent }) == families.map(\.1).reduce(0, +))
            #expect(layout.dots.count(where: { $0.kind == .doneAgent }) == families.count(where: { !$0.0 }))
            #expect(layout.dots.count(where: { $0.kind != .subagent }) == families.count)
            for (index, dot) in layout.dots.enumerated() {
                #expect(rect.insetBy(dx: -0.1, dy: -0.1).contains(dot.rect))
                for other in layout.dots[(index + 1)...] {
                    #expect(!dot.rect.insetBy(dx: 0.05, dy: 0.05).intersects(other.rect))
                }
            }
        }
        #expect(Self.dots([(true, 11), (true, 0)]).0.alone.count == 1)
    }

    @Test
    func `more dots than fit fill the column and no more`() {
        let (layout, rect) = Self.dots(Array(repeating: (true, 40), count: 12))
        #expect(layout.dots.count > 50)
        #expect(layout.dots.allSatisfy { rect.insetBy(dx: -0.1, dy: -0.1).contains($0.rect) })
    }

    // MARK: - Words

    @Test
    func `the hover text says what the figure is`() {
        func text(_ extra: DockAgentsExtra, change: (inout DockPanelSnapshot) -> Void = { _ in }) -> String? {
            let view = Self.view(Self.summary(extra))
            change(&view.snapshot)
            return view.toolTipText(for: .agents).split(separator: "\n").dropFirst().last.map(String.init)
        }
        #expect(text(.peaks) == nil)
        #expect(text(.finished) == "Finished, Not Opened Yet (3)")
        #expect(text(.oldest) == "Working longest: Claude is working in Alpha (Sample Project), for 1 hr 40 min.")
        #expect(text(.limit) == "First to run out at this pace: Claude session, in 2 hr 36 min.")
        #expect(text(.spentToday) == "Today: about $42.17 at API prices. An estimate, not a bill.")
        #expect(text(.spentToday) { $0.spentToday?.isLowerBound = true }
            == "Today: at least $42.17 at API prices. An estimate, not a bill.")
        #expect(text(.spentToday) { $0.spentToday = nil } == "Today's cost is not known yet.")
        #expect(text(.spentToday) { $0.tracksCosts = false }
            == "To see today's cost, turn on “Track costs” in Settings.")
        #expect(text(.lastHour) == "Most agents and subagents at once in the last hour: 14.")
        #expect(text(.dots) == "One large dot for each agent, one small dot for each of its subagents.")
    }

    /// A bare "3" or "2h" would not say what it is. An amount of money does.
    @Test
    func `each figure keeps its word in every language`() throws {
        let root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("Sources/CodexBar/Resources")
        let tables = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }
        #expect(tables.count >= 23)
        for url in tables {
            let table = try #require(NSDictionary(contentsOf: url.appendingPathComponent("Localizable.strings")))
            for tileSize: CGFloat in [27, 33, 48] {
                let view = Self.view(Self.summary(.spentToday), tileSize: tileSize)
                let row = try Self.sideRows(view).sideRows[0]
                for (key, value, unit) in [
                    ("done", "88", ""), ("oldest", "48", "m"), ("lasts", "48", "m"), ("today", "$42", ""),
                ] {
                    let word = try #require(table["dock_agents_row_\(key)"] as? String)
                    #expect(
                        view.countRowFit(labels: [word], value: value, unit: unit, in: row) != nil,
                        "\(url.lastPathComponent) \(word) \(tileSize) pt")
                }
            }
        }
    }

    // MARK: - Setting

    @Test
    func `the choice is kept, and an unknown one falls back to the peaks`() throws {
        let name = "DockAgentsExtraTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(DockPanelPreferences.load(from: defaults).agentsExtra == .peaks)
        var preferences = DockPanelPreferences()
        for extra in DockAgentsExtra.allCases {
            preferences.agentsExtra = extra
            preferences.save(to: defaults)
            #expect(DockPanelPreferences.load(from: defaults).agentsExtra == extra)
        }
        defaults.set("from a later version", forKey: "tokenBarDockAgentsExtra")
        #expect(DockPanelPreferences.load(from: defaults).agentsExtra == .peaks)
    }

    // MARK: - Stills

    /// Saves every choice when `TOKENBAR_SUBAGENT_STILLS` names a folder.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TOKENBAR_SUBAGENT_STILLS"] != nil))
    func `stills of every choice`() throws {
        let folder = try URL(
            fileURLWithPath: #require(ProcessInfo.processInfo.environment["TOKENBAR_SUBAGENT_STILLS"]),
            isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for tileSize: CGFloat in [33, 48] {
            for extra in DockAgentsExtra.allCases {
                let view = Self.view(Self.summary(extra), tileSize: tileSize)
                let treatment = DockAttentionTreatment.make(level: .none, scale: view.metrics.scale)
                try DockAgentsClearTests.render(view, backdrop: treatment, white: 0.12)
                    .write(to: folder.appendingPathComponent("x-\(extra.rawValue)-\(Int(tileSize)).png"))
            }
        }
        let amount = Self.view(Self.summary(.spentToday))
        amount.snapshot.spentToday = DockSpentToday(
            amount: "$1,312.40", shortAmount: "$1.3K", isLowerBound: true, day: Self.day())
        let hundreds = Self.view(Self.summary(.spentToday))
        hundreds.snapshot.spentToday = DockSpentToday(amount: "$312.40", shortAmount: "$312", day: Self.day())
        let unknown = Self.view(Self.summary(.spentToday))
        unknown.snapshot.spentToday = nil
        let lasting = Self.view(Self.summary(.limit))
        lasting.snapshot.providers = [
            Self.provider(weekly: Self.window(runsOut: nil)), Self.provider("Codex", weekly: Self.window(runsOut: nil)),
        ]
        var minutes = Self.summary(.oldest)
        minutes.longestWorking = Self.agent(.working, minutes: 48)
        var crowd = Self.summary(.dots)
        crowd.families = [24, 12, 9, 3, 0, 0].map { DockAgentFamily(isActive: $0 != 3, subagents: $0) }
        for (name, view) in [
            ("amount", amount), ("hundreds", hundreds), ("unknown", unknown), ("lasting", lasting),
            ("minutes", Self.view(minutes)), ("crowd", Self.view(crowd)),
        ] {
            let treatment = DockAttentionTreatment.make(level: .none, scale: view.metrics.scale)
            try DockAgentsClearTests.render(view, backdrop: treatment, white: 0.12)
                .write(to: folder.appendingPathComponent("y-\(name).png"))
        }
    }
}
