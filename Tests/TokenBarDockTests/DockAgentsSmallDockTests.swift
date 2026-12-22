import AppKit
import Testing
@testable import TokenBarDock

/// The AGENTS section under 34 pt Dock icons, where no header fits: how wide it is, and what its rows say.
@MainActor
struct DockAgentsSmallDockTests {
    private typealias Section = DockAgentsSectionTests

    private static func provider(_ id: String, percentLeft: Double, session: Double, weekly: Double)
        -> DockProviderUsage
    {
        DockProviderUsage(
            id: id,
            name: id,
            tint: .systemTeal,
            session: DockUsageWindow(
                percentLeft: percentLeft, resetsAt: Section.now.addingTimeInterval(session * 3600)),
            weekly: DockUsageWindow(
                percentLeft: percentLeft, resetsAt: Section.now.addingTimeInterval(weekly * 3600)))
    }

    private static func view(
        tiles: Int = 6,
        tileSize: CGFloat = 33,
        edge: DockEdge = .bottom,
        providers: Int = 2,
        percentLeft: Double = 82,
        resets: (session: Double, weekly: Double) = (2.23, 76),
        _ agents: DockAgentsSummary = DockAgentsSectionTests.summary()) -> DockUsageContentView
    {
        let view = Section.view(tiles: tiles, edge: edge, tileSize: tileSize, agents: agents)
        view.snapshot.providers = (0..<providers).map {
            self.provider("p\($0)", percentLeft: percentLeft, session: resets.session, weekly: resets.weekly)
        }
        return view
    }

    private static func inner(_ view: DockUsageContentView) throws -> DockAgentsSectionLayout {
        let layout = try #require(view.sectionLayout)
        return try #require(view.agentsSectionLayout(in: layout))
    }

    private static func agents(_ state: OrcaAgentState, _ count: Int) -> [OrcaAgent] {
        (0..<count).map { Section.agent(.claude, state, workspace: "\(state)-\($0)") }
    }

    @Test
    func `six icons on a bottom Dock have the full section, every other panel the narrow one`() throws {
        for tileSize: CGFloat in [21, 27, 33, 33.9] {
            for (tiles, edge, providers, style) in [
                (6, .bottom, 2, .full), (6, .bottom, 4, .full), (6, .bottom, 1, .narrow),
                (5, .bottom, 2, .narrow), (4, .bottom, 2, .narrow), (3, .bottom, 2, .narrow),
                (6, .left, 2, .narrow), (4, .right, 2, .narrow),
            ] as [(Int, DockEdge, Int, DockAgentsStyle)] {
                let view = Self.view(tiles: tiles, tileSize: tileSize, edge: edge, providers: providers)
                #expect(view.sectionLayout?.agentsStyle == style, "\(tileSize) pt, \(tiles) icons, \(edge)")
                #expect(try Self.inner(view).header == nil)
            }
        }
    }

    /// The wide section costs the bars at most 15% of their length and never a countdown, not even at 100% with the
    /// longest times.
    @Test
    func `at six icons the bars keep their length and the countdowns stay`() throws {
        for tileSize: CGFloat in [21, 24, 27, 30, 33, 33.9] {
            for percentLeft in [0.0, 9, 82, 100] {
                for resets in [(2.23, 76.0), (4.98, 167.9), (0.7, 163.5)] {
                    let view = Self.view(tileSize: tileSize, percentLeft: percentLeft, resets: resets)
                    #expect(view.countdownPlacement(now: Section.now) == .beside, "\(tileSize) pt, \(percentLeft)%")
                }
            }
            let metrics = DockPanelMetrics(tileSize: tileSize)
            let given = DockUsageSectionLayout.sectionExtent(style: .full, metrics: metrics)
                - DockUsageSectionLayout.sectionExtent(style: .narrow, metrics: metrics)
            let bar = try #require(Self.view(tileSize: tileSize).sectionLayout?.session).width
            #expect(bar / (bar + given / 2) >= 0.845, "\(tileSize) pt")
        }
    }

    @Test
    func `the second row says which agent needs attention, or how many`() throws {
        let failed = Self.agents(.failed, 12)
        for (attention, full, narrow) in [
            ([], [.active, .peak], [.active, .peak]),
            ([Section.busy[0]], [.active, .attention(0)], [.active, .attentionCount(1)]),
            (Section.busy, [.active, .attentionCount(2)], [.active, .attentionCount(2)]),
            ([failed[0]], [.clear, .attention(0)], [.clear, .attentionCount(1)]),
            (failed, [.clear, .attentionCount(12)], [.clear, .attentionCount(12)]),
            // The failures show as Clear; the row is for the agents waiting for an answer.
            ([Section.busy[1]] + failed, [.clear, .attention(0)], [.clear, .attentionCount(1)]),
            (Section.busy + failed, [.clear, .attentionCount(2)], [.clear, .attentionCount(2)]),
        ] as [([OrcaAgent], [DockAgentsRow], [DockAgentsRow])] {
            let summary = Section.summary(active: 40, attention: attention)
            #expect(try Self.inner(Self.view(summary)).rowContents == full)
            for (tiles, edge) in [(5, .bottom), (4, .bottom), (3, .bottom), (6, .left)] as [(Int, DockEdge)] {
                #expect(try Self.inner(Self.view(tiles: tiles, edge: edge, summary)).rowContents == narrow)
            }
        }
    }

    @Test
    func `the count's word says what it counts`() {
        let view = Self.view()
        func label(_ attention: [OrcaAgent]) -> String {
            view.attentionCountLabel(Section.summary(attention: attention))
        }
        #expect(label(Section.busy) == "need you")
        #expect(label([Section.busy[0]]) == "question")
        #expect(label(Self.agents(.failed, 12)) == "failed")
        #expect(label(Self.agents(.stopped, 2)) == "stopped")
        #expect(label(Self.agents(.failed, 1) + Self.agents(.stopped, 1)) == "need attention")
        #expect(label(Section.busy + Self.agents(.failed, 3)) == "need you")
    }

    /// A bare active count beside a warning would read as the number of agents that failed.
    @Test
    func `the active count beside Clear and beside a pause problem always has its word`() throws {
        for active in [1, 40, 100] {
            for attention in [
                Self.agents(.failed, 1),
                Self.agents(.failed, 12),
                Section.busy + Self.agents(.failed, 3),
            ] {
                let view = Self.view(Section.summary(active: active, attention: attention))
                let inner = try Self.inner(view)
                let clear = try #require(inner.clear)
                #expect(inner.clearFontSize ?? 0 >= 7)
                let size = try #require(inner.clearActiveFontSize)
                let text = view.headerActiveText(
                    Section.summary(active: active), fontScale: size / (7.5 * view.metrics.scale))
                #expect(text.string.hasSuffix(" active"))
                #expect(clear.maxX + text.size().width < inner.rows[0].maxX)
            }
            for tiles in 3...6 {
                let view = Self.view(tiles: tiles, Section.summary(active: active, pause: .failed(message: "x")))
                let row = try Self.inner(view).rows[0]
                let texts = view.pauseProblemRowTexts(Section.summary(active: active), fitting: row.width)
                if let count = texts.active {
                    #expect(count.string.hasSuffix(" active"))
                    #expect(count.size().width + texts.problem.size().width <= row.width)
                }
                #expect(texts.active != nil || texts.problem.string == "Problem", "\(tiles) icons, \(active)")
            }
        }
    }

    @Test
    func `a timed pause never shows a bare time, which would read as time passed`() throws {
        let timed = AgentPauseState.paused(
            since: Section.now.addingTimeInterval(-840), resumesAt: Section.now.addingTimeInterval(1860), agentCount: 9)
        for tileSize: CGFloat in [21, 27, 33] {
            for tiles in 3...6 {
                let view = Self.view(tiles: tiles, tileSize: tileSize, Section.summary(pause: timed))
                let row = try Self.inner(view).rows[0]
                for count in ["9", "38", "99+"] {
                    let labels = view.frozenRowLabels(timed, count: count, in: row, showsTime: true, now: Section.now)
                    #expect(!labels.contains("31m"), "\(tileSize) pt, \(tiles) icons")
                }
            }
        }
        let view = Self.view(Section.summary(pause: timed))
        let row = try Self.inner(view).rows[0]
        func label(_ pause: AgentPauseState, _ count: String) -> String? {
            let labels = view.frozenRowLabels(pause, count: count, in: row, showsTime: true, now: Section.now)
            return view.countRowFit(labels: labels, value: count, in: row)?.label
        }
        #expect(label(timed, "9") == "paused 31m left")
        #expect(label(timed, "99+") == "31m left")
        let untimed = AgentPauseState.paused(
            since: Section.now.addingTimeInterval(-720), resumesAt: nil, agentCount: 9)
        #expect(label(untimed, "9") == "paused 12m")
    }

    @Test
    func `Clear and Resume are no harder to hit than in the narrow section`() throws {
        for tileSize: CGFloat in [21, 27, 33] {
            for (summary, target) in [
                (Section.summary(active: 40, attention: Self.agents(.failed, 12)), \.clearHitRect),
                (Section.summary(pause: .paused(since: Section.now, resumesAt: nil, agentCount: 9)), \.resumeHitRect),
                (Section.summary(pause: .failed(message: "x")), \.resumeHitRect),
            ] as [(DockAgentsSummary, KeyPath<DockAgentsSectionLayout, CGRect?>)] {
                let full = try #require(Self.inner(Self.view(tileSize: tileSize, summary))[keyPath: target])
                let narrow = try #require(
                    Self.inner(Self.view(tileSize: tileSize, providers: 1, summary))[keyPath: target])
                #expect(full.width >= narrow.width - 0.01)
                #expect(full.height >= narrow.height - 0.01)
            }
        }
    }

    @Test
    func `a click beside Clear opens the agents menu and the section's hover text names every agent`() throws {
        let view = Self.view(Section.summary(active: 40, attention: Self.agents(.failed, 12)))
        let inner = try Self.inner(view)
        let row = inner.rows[0]
        #expect(view.agentsHitTarget(at: CGPoint(x: row.maxX - 1, y: row.midY)) == .agents)
        #expect(view.agentsHitTarget(at: CGPoint(x: inner.rows[1].midX, y: inner.rows[1].midY)) == .agents)
        let parts = view.toolTipRegions.map(\.part)
        #expect(parts.contains(.clearButton) && parts.contains(.agents) && parts.contains(.usage))
    }
}
