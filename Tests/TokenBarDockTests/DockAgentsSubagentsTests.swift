import AppKit
import Foundation
import Testing
@testable import TokenBarDock

/// Subagents: how they are counted, and where a panel seven icons wide shows them.
@MainActor
struct DockAgentsSubagentsTests {
    private typealias Section = DockAgentsSectionTests

    // MARK: - Counting

    private static func child(_ kind: String, _ state: String, membership: String? = "live") -> [String: Any] {
        var child: [String: Any] = [
            "id": "child", "kind": kind, "state": state, "name": OrcaFixtures.marker,
            "description": OrcaFixtures.marker, "lastMessage": OrcaFixtures.marker,
        ]
        if let membership { child["membership"] = membership }
        return child
    }

    private static func agents(_ rows: [[String: Any]]) throws -> [OrcaAgent] {
        let result: [String: Any] = ["worktrees": [OrcaFixtures.worktree(agents: rows)], "truncated": false]
        let outcome = try OrcaPsParser.parse(JSONSerialization.data(withJSONObject: result))
        guard case let .agents(agents, gap: nil) = outcome else {
            Issue.record("unexpected outcome")
            return []
        }
        return agents
    }

    private static func row(
        _ session: String = "one",
        state: String = "working",
        observation: Any = "live",
        children: Any) -> [String: Any]
    {
        var row = OrcaFixtures.agent(session: session, state: state)
        row["children"] = children
        row["subagentObservation"] = observation
        return row
    }

    @Test
    func `running subagents count, commands, workflows and ended ones do not`() throws {
        let agent = try #require(try Self.agents([Self.row(children: [
            Self.child("agent", "working"),
            Self.child("agent", "waiting"),
            Self.child("agent", "blocked"),
            // An Orca that does not say whether a child is live.
            Self.child("agent", "working", membership: nil),
            Self.child("agent", "done"),
            Self.child("agent", "working", membership: "settled"),
            Self.child("workflow", "working"),
            Self.child("command", "working"),
            Self.child("monitor", "monitoring"),
        ])]).first)
        #expect(agent.subagents == 4)
        #expect(!String(describing: agent).contains(OrcaFixtures.marker))
    }

    @Test
    func `children Orca cannot vouch for count only while their agent runs`() throws {
        let children = [Self.child("agent", "working")]
        let agents = try Self.agents([
            Self.row("a", state: "working", observation: "unverifiable", children: children),
            Self.row("b", state: "done", observation: "unverifiable", children: children),
            Self.row("c", state: "done", observation: "live", children: children),
        ])
        #expect(agents.map(\.subagents) == [1, 0, 1])
    }

    @Test
    func `children of another shape cost neither the agent nor the reading`() throws {
        for children in ["many", 3, ["x", 4], [["kind": 7, "state": "working"]], NSNull()] as [Any] {
            #expect(try Self.agents([Self.row(children: children)]).map(\.subagents) == [0])
        }
    }

    @Test
    func `a session listed twice counts its subagents once`() throws {
        let agents = try Self.agents([
            Self.row(children: [Self.child("agent", "working"), Self.child("agent", "working")]),
            Self.row(children: [Self.child("agent", "working")]),
        ])
        #expect(agents.map(\.subagents) == [2])
    }

    @Test
    func `subagents never change the active count and keep a peak of their own`() {
        var agent = Section.agent(.claude, .working, workspace: "Alpha")
        agent.subagents = 11
        let snapshot = OrcaAgentsSnapshot(status: .ready, agents: [agent], takenAt: Section.now)
        #expect(snapshot.activeCount == 1)
        #expect(snapshot.subagentCount == 11)

        let transport = ScriptedOrcaTransport()
        let monitor = OrcaAgentMonitor(
            transport: transport,
            recorder: AgentActivityRecorder(fileURL: nil),
            subagentRecorder: AgentActivityRecorder(fileURL: nil))
        monitor.ingest(.agents([agent]), viaFallback: false)
        agent.subagents = 3
        monitor.ingest(.agents([agent]), viaFallback: false)
        #expect(monitor.peak.count == 1)
        #expect(monitor.subagentPeak.count == 11)
        // Orca gone: the day's peak stands.
        monitor.ingest(.notRunning, viaFallback: false)
        #expect(monitor.subagentPeak.count == 11)
    }

    @Test
    func `the two peaks are kept in separate files in one folder`() throws {
        let agents = try #require(AgentActivityRecorder.defaultFileURL())
        let subagents = try #require(AgentActivityRecorder.subagentFileURL())
        #expect(agents != subagents)
        #expect(agents.deletingLastPathComponent() == subagents.deletingLastPathComponent())
    }

    // MARK: - Words

    @Test
    func `hover text and menu tell subagents apart from agents`() {
        #expect(DockAgentsFormatting.summary(for: Self.summary(), now: Section.now)
            == "Orca: 2 agents active, peak 4 today. 11 subagents, peak 17 today.")
        // A day without any says nothing about them.
        #expect(DockAgentsFormatting.summary(for: Section.summary(active: 2, peak: 4), now: Section.now)
            == "Orca: 2 agents active, peak 4 today.")

        var agent = Section.agent(.claude, .working, workspace: "Alpha")
        agent.subagents = 1
        #expect(OrcaAgentsMenu.detail(for: agent, now: Section.now).hasSuffix(" · 1 subagent"))
        let snapshot = OrcaAgentsSnapshot(status: .ready, agents: [agent], takenAt: Section.now)
        let peak = OrcaAgentsPeak(count: 17, at: nil)
        #expect(OrcaAgentsMenu.subagentLine(snapshot: snapshot, peak: peak) == "1 subagent · peak today 17")
        #expect(OrcaAgentsMenu.subagentLine(snapshot: snapshot, peak: peak, isPaused: true) == nil)
        agent.subagents = 0
        let quiet = OrcaAgentsSnapshot(status: .ready, agents: [agent], takenAt: Section.now)
        #expect(OrcaAgentsMenu.subagentLine(snapshot: quiet, peak: .none) == nil)
    }

    // MARK: - The seventh icon

    private static func summary(
        _ status: OrcaFeedStatus = .ready,
        active: Int = 2,
        subagents: Int = 11,
        attention: [OrcaAgent] = [],
        pause: AgentPauseState = .running) -> DockAgentsSummary
    {
        var summary = Section.summary(status, active: active, peak: 4, attention: attention, pause: pause)
        summary.subagentCount = subagents
        summary.subagentPeakToday = 17
        return summary
    }

    private static func view(
        tiles: Int = 7,
        tileSize: CGFloat = 33,
        edge: DockEdge = .bottom,
        providers: Int = 2,
        _ summary: DockAgentsSummary? = nil) -> DockUsageContentView
    {
        let view = Section.view(tiles: tiles, edge: edge, tileSize: tileSize, agents: summary ?? Self.summary())
        let second = DockProviderUsage(
            id: "second",
            name: "Second",
            tint: .systemOrange,
            session: DockUsageWindow(percentLeft: 97),
            weekly: DockUsageWindow(percentLeft: 12))
        view.snapshot.providers = Array([Section.provider, second].prefix(providers))
        view.onAgentsClick = { _ in }
        return view
    }

    private static func inner(_ view: DockUsageContentView) throws -> DockAgentsSectionLayout {
        let layout = try #require(view.sectionLayout)
        return try #require(view.agentsSectionLayout(in: layout))
    }

    @Test(arguments: [21, 33, 48, 64] as [CGFloat])
    func `the seventh icon holds a second column and leaves the usage bars as they were`(tileSize: CGFloat) throws {
        let six = try #require(Self.view(tiles: 6, tileSize: tileSize).sectionLayout)
        let seven = try #require(Self.view(tileSize: tileSize).sectionLayout)
        #expect(six.subagents == .none)
        #expect(seven.subagents == .columns)
        #expect(try abs(#require(six.session).width - #require(seven.session).width) <= 1)

        let inner = try Self.inner(Self.view(tileSize: tileSize))
        #expect(inner.rowContents == [.active, .subagents])
        #expect(inner.sideRowContents == [.peak, .subagentPeak])
        let section = try #require(seven.agentsSection)
        for (row, side) in zip(inner.rows, inner.sideRows) {
            #expect(row.maxX < side.minX)
            #expect(row.minX >= section.minX && side.maxX <= section.maxX + 0.01)
        }
    }

    @Test
    func `six icons, side Docks and a lone provider keep their layouts`() throws {
        #expect(try Self.inner(Self.view(tiles: 6)).rowContents == [.active, .peak])
        for edge in [DockEdge.left, .right] {
            #expect(try Self.inner(Self.view(edge: edge)).sideRows.isEmpty)
            #expect(try !Self.inner(Self.view(edge: edge)).rowContents.contains(.subagents))
        }
        // A lone provider's large figure needs the width: the subagents take the peak's row.
        let lone = try Self.inner(Self.view(providers: 1))
        #expect(lone.rowContents == [.active, .subagents])
        #expect(lone.sideRows.isEmpty)
    }

    @Test(arguments: [33, 48] as [CGFloat])
    func `what needs attention takes the peaks' place, never a count's`(tileSize: CGFloat) throws {
        let failed = (0..<3).map { Section.agent(.claude, .failed, workspace: "Failed \($0)") }
        for (attention, side, narrowSide) in [
            ([Section.busy[0]], [.attention(0), .subagentPeak], [.attention(0), .subagentPeak]),
            (Section.busy, [.attentionCount(2), .subagentPeak], [.attentionCount(2), .subagentPeak]),
            // Clear sits in the header where there is one, and over what needs attention where there is none.
            (failed, [.attentionCount(3), .subagentPeak], [.clear, .attentionCount(3)]),
            ([Section.busy[0]] + failed, [.attention(0), .subagentPeak], [.clear, .attention(0)]),
        ] as [([OrcaAgent], [DockAgentsRow], [DockAgentsRow])] {
            let view = Self.view(tileSize: tileSize, Self.summary(attention: attention))
            let inner = try Self.inner(view)
            #expect(inner.rowContents == [.active, .subagents])
            #expect(inner.sideRowContents == (inner.header == nil ? narrowSide : side))
            guard attention.contains(where: \.state.endedBadly) else { continue }
            let clear = try #require(inner.clear)
            let hit = try #require(inner.clearHitRect)
            #expect(hit.contains(CGPoint(x: clear.midX, y: clear.midY)))
            #expect(inner.clearFontSize != nil)
            #expect(view.agentsHitTarget(at: CGPoint(x: clear.midX, y: clear.midY)) == .clearButton(failed))
            // The counts still open the menu.
            let count = inner.rows[0]
            #expect(view.agentsHitTarget(at: CGPoint(x: count.minX + 2, y: count.midY)) == .agents)
        }
    }

    @Test
    func `a pause, a pause problem and a closed Orca leave the second column out`() throws {
        for (summary, rows) in [
            (Self.summary(pause: .paused(since: Section.now, resumesAt: nil, agentCount: 2)), [.frozen, .resume]),
            (Self.summary(pause: .failed(message: "x")), [.active, .resume]),
            (Self.summary(.notRunning), [.active, .peak]),
            (Self.summary(.formatChanged), [.active, .peak]),
        ] as [(DockAgentsSummary, [DockAgentsRow])] {
            let inner = try Self.inner(Self.view(summary))
            #expect(inner.sideRows.isEmpty)
            #expect(inner.rowContents == rows)
        }
    }

    /// Two bare numbers would not say which is which.
    @Test
    func `both counts keep their word in every language`() throws {
        let root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("Sources/CodexBar/Resources")
        let tables = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }
        #expect(tables.count >= 23)
        for url in tables {
            let table = try #require(NSDictionary(contentsOf: url.appendingPathComponent("Localizable.strings")))
            for tileSize: CGFloat in [27, 33, 48] {
                let view = Self.view(tileSize: tileSize)
                let inner = try Self.inner(view)
                for (row, key, value) in [
                    (inner.rows[0], "dock_agents_row_agents_frozen", "24"),
                    (inner.rows[1], "dock_agents_row_subagents", "88"),
                    (inner.sideRows[1], "dock_agents_row_peak", "88"),
                ] {
                    let word = try #require(table[key] as? String)
                    #expect(
                        view.countRowFit(labels: [word], value: value, in: row) != nil,
                        "\(url.lastPathComponent) \(word) \(tileSize) pt")
                }
            }
        }
    }

    // MARK: - Cut off first

    /// A 48 pt bottom Dock on a 1710 pt screen with `room` points free between its right end and the corner.
    private static func geometry(room: CGFloat, bar known: Bool = true) -> DockGeometry {
        let screen = CGRect(x: 0, y: 0, width: 1710, height: 1107)
        let maxX = screen.maxX - DockPanelPlacementResolver.screenMargin - DockPanelPlacementResolver.dockGap - room
        return DockGeometry(
            screenFrame: screen,
            visibleFrame: CGRect(x: 0, y: 80, width: 1710, height: 1000),
            preferences: DockPreferences(tileSize: 48),
            dockBarFrame: known ? CGRect(x: 500, y: 5, width: maxX - 500, height: 72) : nil)
    }

    @Test
    func `the seventh icon goes before the panel shrinks, moves or floats`() {
        let metrics = DockPanelMetrics(tileSize: 48)
        let seven = metrics.length(tiles: 7)
        for placement in [DockPanelPlacement.dockTrailing, .free(fraction: 1)] {
            // Keeping its size, and free to use the roomy other end: still the extra icon goes first.
            for (minimum, alternate) in [(1, false), (1, true), (7, false), (7, true)] {
                func tiles(_ room: CGFloat) -> Int {
                    DockPanelPlacementResolver.fittingTiles(
                        requested: 7,
                        minimum: minimum,
                        placement: placement,
                        allowsAlternateEnd: alternate,
                        geometry: Self.geometry(room: room))
                }
                #expect(tiles(seven) == 7, "\(placement) \(minimum) \(alternate)")
                #expect(tiles(seven - 2) == 6, "\(placement) \(minimum) \(alternate)")
            }
        }
        // Then it narrows as before.
        #expect(DockPanelPlacementResolver.fittingTiles(
            requested: 7,
            placement: .dockTrailing,
            allowsAlternateEnd: false,
            geometry: Self.geometry(room: metrics.length(tiles: 4))) == 4)
        // Where the Dock ends is unknown: nothing extra.
        #expect(DockPanelPlacementResolver.fittingTiles(
            requested: 7,
            minimum: 7,
            placement: .dockTrailing,
            geometry: Self.geometry(room: seven, bar: false)) == 6)
    }

    // MARK: - Stills

    /// Saves the panel's states when `TOKENBAR_SUBAGENT_STILLS` names a folder. Flat fills stand in for the glass.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TOKENBAR_SUBAGENT_STILLS"] != nil))
    func `stills of the panel with subagents`() throws {
        let folder = try URL(
            fileURLWithPath: #require(ProcessInfo.processInfo.environment["TOKENBAR_SUBAGENT_STILLS"]),
            isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let failed = [Section.agent(.claude, .failed, workspace: "Failed")]
        let paused = AgentPauseState.paused(
            since: Section.now.addingTimeInterval(-720), resumesAt: nil, agentCount: 2)
        for (name, view) in [
            ("1-calm", Self.view()),
            ("2-question", Self.view(Self.summary(attention: [Section.busy[0]]))),
            ("3-failed", Self.view(Self.summary(attention: failed))),
            ("4-paused", Self.view(Self.summary(pause: paused))),
            ("5-problem", Self.view(Self.summary(pause: .failed(message: "x")))),
            ("6-closed", Self.view(Self.summary(.notRunning))),
            ("7-large-numbers", Self.view(Self.summary(active: 100, subagents: 100))),
            ("8-lone-provider", Self.view(providers: 1)),
            ("9-six-icons", Self.view(tiles: 6)),
            ("a-48pt", Self.view(tileSize: 48)),
            ("b-48pt-failed", Self.view(tileSize: 48, Self.summary(attention: [Section.busy[0]] + failed))),
        ] {
            let treatment = DockAttentionTreatment.make(
                level: DockAttentionLevel(summary: view.snapshot.agents), scale: view.metrics.scale)
            view.neutralAttentionAccents = treatment.neutralAccents
            try DockAgentsClearTests.render(view, backdrop: treatment, white: 0.12)
                .write(to: folder.appendingPathComponent("\(name).png"))
        }
    }
}
