import AppKit
import Foundation
import Testing
@testable import TokenBarDock

/// Clearing failed and stopped agents: what is remembered, the panel's Clear control and the menu's command.
/// Fixtures use made-up names only.
/// One at a time, and the sweeps yield: other suites time work on the main actor.
@MainActor
@Suite(.serialized)
struct DockAgentsClearTests {
    private typealias Section = DockAgentsSectionTests
    private static let now = Section.now

    private static func agent(
        _ id: String, _ state: OrcaAgentState, since: Date? = Self.now, unread: Bool = true) -> OrcaAgent
    {
        var agent = Section.agent(.codex, state, workspace: "Gamma Workspace", unread: unread)
        agent.id = id
        agent.since = since
        return agent
    }

    private static func failed(_ count: Int) -> [OrcaAgent] {
        (0..<count).map { self.agent("failed-\($0)", .failed) }
    }

    private static func snapshot(_ agents: [OrcaAgent], _ status: OrcaFeedStatus = .ready) -> OrcaAgentsSnapshot {
        OrcaAgentsSnapshot(status: status, agents: agents, takenAt: self.now)
    }

    private static func inner(_ view: DockUsageContentView) -> DockAgentsSectionLayout? {
        view.sectionLayout.flatMap { view.agentsSectionLayout(in: $0) }
    }

    private static func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "DockAgentsClearTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    // MARK: - What is remembered

    @Test
    func `clearing takes failed and stopped agents out of attention, never one that needs the user`() {
        let agents = [
            Self.agent("a", .needsApproval), Self.agent("q", .needsAnswer), Self.agent("f", .failed),
            Self.agent("s", .stopped), Self.agent("w", .working),
        ]
        var cleared = OrcaClearedAgents()
        #expect(cleared.clear(agents, now: Self.now) == 2)
        #expect(cleared.clear(agents, now: Self.now) == 0)
        let shown = cleared.applied(to: Self.snapshot(agents))
        #expect(shown.attention.map(\.id) == ["a", "q"])
        #expect(shown.activeCount == 3)
        #expect(shown.agents.count == 5)
    }

    @Test
    func `the same agent alerts again after a new failure or a different ending`() {
        var cleared = OrcaClearedAgents()
        cleared.clear([Self.agent("f", .failed), Self.agent("s", .stopped)], now: Self.now)
        func attention(_ agent: OrcaAgent) -> Int {
            cleared.applied(to: Self.snapshot([agent])).attention.count
        }
        #expect(attention(Self.agent("f", .failed)) == 0)
        #expect(attention(Self.agent("f", .failed, since: Self.now.addingTimeInterval(1))) == 1)
        #expect(attention(Self.agent("s", .failed)) == 1)
        #expect(attention(Self.agent("other", .failed)) == 1)
    }

    @Test
    func `without a time an agent stays cleared until it is seen in another state`() {
        var cleared = OrcaClearedAgents()
        let agent = Self.agent("f", .failed, since: nil)
        cleared.clear([agent], now: Self.now)
        cleared.prune(against: Self.snapshot([agent]), now: Self.now)
        #expect(cleared.applied(to: Self.snapshot([agent])).attention.isEmpty)
        cleared.prune(against: Self.snapshot([Self.agent("f", .working, since: nil)]), now: Self.now)
        #expect(cleared.isEmpty)
        #expect(cleared.applied(to: Self.snapshot([agent])).attention.count == 1)
    }

    @Test
    func `a missing agent is kept a week after it was last seen, then forgotten`() {
        let day: TimeInterval = 86400
        func at(_ days: Double) -> Date { Self.now.addingTimeInterval(days * day) }
        var cleared = OrcaClearedAgents()
        cleared.clear(Self.failed(1), now: Self.now)
        // Seen again on day 3.9, by a poll that is due to record it.
        cleared.prune(against: Self.snapshot(Self.failed(1)), now: at(3))
        cleared.prune(against: Self.snapshot(Self.failed(1)), now: at(3.9))
        cleared.prune(against: Self.snapshot([]), now: at(10.9))
        #expect(!cleared.isEmpty)
        #expect(cleared.applied(to: Self.snapshot(Self.failed(1))).attention.isEmpty)
        cleared.prune(against: Self.snapshot([]), now: at(11))
        #expect(cleared.isEmpty)
    }

    @Test
    func `polls within a day change nothing to save, and a clock set back does not keep entries for ever`() {
        var cleared = OrcaClearedAgents()
        cleared.clear(Self.failed(2), now: Self.now)
        let saved = cleared
        for minutes in stride(from: 0.0, to: 24 * 60, by: 30) {
            let agents = minutes.truncatingRemainder(dividingBy: 60) == 0 ? Self.failed(2) : []
            cleared.prune(against: Self.snapshot(agents), now: Self.now.addingTimeInterval(minutes * 60))
        }
        #expect(cleared == saved)
        cleared.prune(against: Self.snapshot(Self.failed(2)), now: Self.now.addingTimeInterval(86400))
        #expect(cleared != saved)

        let earlier = Self.now.addingTimeInterval(-365 * 86400)
        cleared.prune(against: Self.snapshot([]), now: earlier)
        #expect(!cleared.isEmpty)
        cleared.prune(against: Self.snapshot([]), now: earlier.addingTimeInterval(8 * 86400))
        #expect(cleared.isEmpty)
    }

    @Test
    func `one run listed twice stays cleared in any order and when a pane closes`() {
        func row(_ since: Date?) -> OrcaAgent { Self.agent("f", .failed, since: since) }
        let earlier = Self.now.addingTimeInterval(-60)
        var cleared = OrcaClearedAgents()
        cleared.clear([row(Self.now)], now: Self.now)
        cleared.prune(against: Self.snapshot([row(earlier)]), now: Self.now)
        #expect(cleared.applied(to: Self.snapshot([row(earlier)])).attention.isEmpty)
        #expect(cleared.applied(to: Self.snapshot([row(Self.now)])).attention.isEmpty)
        #expect(cleared.applied(to: Self.snapshot([row(Self.now.addingTimeInterval(1))])).attention.count == 1)
    }

    @Test
    func `a terminal agent stays cleared when its pane is parked and when it gets a new terminal`() {
        func agent(_ id: String, since: Date = Self.now, pane: String = "pane:t:l") -> OrcaAgent {
            var agent = Self.agent(id, .failed, since: since)
            agent.paneID = pane
            return agent
        }
        var cleared = OrcaClearedAgents()
        cleared.clear([agent("term_1")], now: Self.now)
        for id in ["pane:t:l", "term_2", "pane:t:l", "term_1"] {
            let snapshot = Self.snapshot([agent(id)])
            cleared.prune(against: snapshot, now: Self.now)
            #expect(cleared.applied(to: snapshot).attention.isEmpty)
            #expect(cleared.clear([agent(id)], now: Self.now) == 0)
        }
        #expect(cleared.applied(to: Self.snapshot([agent("term_3", pane: "pane:t:other")])).attention.count == 1)
        let again = Self.snapshot([agent("pane:t:l", since: Self.now.addingTimeInterval(1))])
        #expect(cleared.applied(to: again).attention.count == 1)
        cleared.prune(against: again, now: Self.now)
        #expect(cleared.isEmpty)
    }

    @Test
    func `a time Orca gives later tells the next failure apart`() {
        var cleared = OrcaClearedAgents()
        cleared.clear([Self.agent("f", .failed, since: nil)], now: Self.now)
        cleared.prune(against: Self.snapshot([Self.agent("f", .failed)]), now: Self.now)
        let later = Self.agent("f", .failed, since: Self.now.addingTimeInterval(60))
        #expect(cleared.applied(to: Self.snapshot([later])).attention.count == 1)
    }

    @Test
    func `only a readable answer forgets entries`() {
        var cleared = OrcaClearedAgents()
        cleared.clear(Self.failed(1), now: Self.now)
        for status in [OrcaFeedStatus.unreachable, .notRunning, .formatChanged, .notInstalled] {
            cleared.prune(against: Self.snapshot([], status), now: .distantFuture)
            #expect(!cleared.isEmpty)
        }
        cleared.prune(against: Self.snapshot([]), now: .distantFuture)
        #expect(cleared.isEmpty)
    }

    @Test
    func `entries survive a save and hold no ID or name`() throws {
        try Self.withDefaults { defaults in
            var cleared = OrcaClearedAgents()
            cleared.clear([
                Self.agent("secret-session", .failed, since: Date(timeIntervalSince1970: 1_780_000_000.123)),
                Self.agent("no-time", .stopped, since: nil),
            ], now: Self.now)
            cleared.save(to: defaults)
            #expect(OrcaClearedAgents.load(from: defaults) == cleared)
            let stored = try #require(defaults.data(forKey: OrcaClearedAgents.defaultsKey)
                .flatMap { String(bytes: $0, encoding: .utf8) })
            #expect(!stored.contains("secret-session"))
            #expect(!stored.contains("Gamma") && !stored.contains("Sample"))

            OrcaClearedAgents().save(to: defaults)
            #expect(defaults.object(forKey: OrcaClearedAgents.defaultsKey) == nil)
        }
    }

    @Test
    func `damaged stored data clears nothing`() throws {
        try Self.withDefaults { defaults in
            let damaged: [Any] = [
                "text", 7, ["a"], Data(), Data("{".utf8), Data("[{\"agent\":1}]".utf8),
                Data("[{\"agent\":\"x\",\"state\":\"exploded\"}]".utf8),
                Data("[{\"agent\":\"x\",\"state\":\"needsApproval\"}]".utf8),
            ]
            for value in damaged {
                defaults.set(value, forKey: OrcaClearedAgents.defaultsKey)
                #expect(OrcaClearedAgents.load(from: defaults).isEmpty)
            }
            // A duplicated entry is harmless.
            let entry = "{\"agent\":\"x\",\"state\":\"failed\"}"
            defaults.set(Data("[\(entry),\(entry)]".utf8), forKey: OrcaClearedAgents.defaultsKey)
            var cleared = OrcaClearedAgents.load(from: defaults)
            _ = cleared.applied(to: Self.snapshot(Self.failed(1)))
            #expect(cleared.clear(Self.failed(1), now: Self.now) == 1)
        }
    }

    @Test
    func `the list is capped, oldest out first`() {
        var cleared = OrcaClearedAgents()
        cleared.clear([Self.agent("oldest", .failed)], now: Self.now)
        cleared.clear(Self.failed(OrcaClearedAgents.maximumCount), now: Self.now)
        #expect(cleared.entries.count == OrcaClearedAgents.maximumCount)
        #expect(!cleared.entries.contains { $0.agent == OrcaClearedAgents.hash("oldest") })
    }

    // MARK: - The panel's control

    @Test(arguments: [2, 7, 40])
    func `the full section shows Clear clear of the title, the glyph, the rows and Resume`(count: Int) throws {
        for tiles in 4...6 {
            for tileSize: CGFloat in [48, 64, 80] {
                let view = Section.view(
                    tiles: tiles, tileSize: tileSize, agents: Section.summary(attention: Self.failed(count)))
                let inner = try #require(Self.inner(view))
                let clear = try #require(inner.clear, "tiles=\(tiles) size=\(tileSize)")
                let hit = try #require(inner.clearHitRect)
                let header = try #require(inner.header)
                #expect(hit.contains(clear))
                #expect(hit.width >= DockAgentsSectionLayout.clearMinimumTarget.width)
                #expect(hit.height >= DockAgentsSectionLayout.clearMinimumTarget.height)
                #expect(clear.minX >= header.minX + view.headerText("Agents").size().width)
                #expect(try !clear.intersects(#require(inner.glyph)))
                #expect(try !hit.intersects(#require(inner.glyphHitRect)))
                // Resume takes the last row while paused; the two never share a place.
                view.snapshot.agents = Section.summary(
                    attention: Self.failed(count),
                    pause: .paused(since: Self.now, resumesAt: nil, agentCount: 3))
                let paused = try #require(Self.inner(view))
                #expect(paused.clear == nil)
                #expect(try !hit.intersects(#require(paused.resumeHitRect)))
            }
        }
    }

    @Test
    func `Clear appears only for failed or stopped agents and moves nothing else`() throws {
        func layout(_ attention: [OrcaAgent], pause: AgentPauseState = .running) throws -> DockAgentsSectionLayout {
            try #require(Self.inner(Section.view(
                tiles: 6,
                agents: Section.summary(attention: attention, pause: pause))))
        }
        #expect(try layout([]).clear == nil)
        #expect(try layout(Section.busy).clear == nil)
        #expect(try layout(Self.failed(1), pause: .pausing).clear == nil)
        #expect(try layout(Self.failed(1), pause: .failed(message: "")).clear == nil)

        let idle = try layout([])
        var ended = try layout(Self.failed(1))
        #expect(ended.clear != nil)
        #expect(ended.header == idle.header && ended.rows == idle.rows && ended.glyph == idle.glyph)
        ended = try layout(Section.busy + Self.failed(1))
        #expect(ended.clear != nil)
        #expect(ended.rowContents == [.attention(0), .more(2)])
    }

    /// Clicks the middle of the control, and checks its click area keeps to itself.
    private static func checkControl(_ view: DockUsageContentView, _ comment: Comment) throws {
        let agents = try #require(view.snapshot.agents)
        var targets: [DockAgentsHitTarget] = []
        view.onAgentsClick = { targets.append($0) }
        let layout = try #require(view.sectionLayout)
        let inner = try #require(Self.inner(view))
        let clear = try #require(inner.clear, comment)
        let hit = try #require(inner.clearHitRect)
        #expect(hit.contains(clear), comment)
        #expect(hit.width >= DockAgentsSectionLayout.clearMinimumTarget.width, comment)
        #expect(hit.height >= DockAgentsSectionLayout.clearMinimumTarget.height, comment)
        #expect(try #require(layout.agentsRegion).insetBy(dx: -0.01, dy: -0.01).contains(hit), comment)
        for other in [inner.glyphHitRect, layout.session, layout.weekly].compactMap(\.self) {
            #expect(!hit.insetBy(dx: 0.01, dy: 0.01).intersects(other), comment)
        }
        view.handleClick(at: CGPoint(x: clear.midX, y: clear.midY))
        #expect(targets == [.clearButton(agents.clearable)], comment)

        // An agent waiting for the user keeps its row, or the attention dot beside the active count.
        if agents.attention.first?.state.needsUser == true {
            #expect(inner.rowContents.contains(.attention(0)) || layout.agentsStyle == .narrow, comment)
            #expect(view.drawnUrgentColor(for: agents) != nil, comment)
        }

        view.snapshot.agents = Section.summary(
            attention: agents.attention, pause: .paused(since: Self.now, resumesAt: nil, agentCount: 3))
        let paused = try #require(Self.inner(view))
        #expect(paused.clear == nil, comment)
        #expect(try !hit.insetBy(dx: 0.01, dy: 0.01).intersects(#require(paused.resumeHitRect)), comment)
    }

    @Test(arguments: (33...40).map { CGFloat($0) } + [48, 64, 96])
    func `Clear is there and works at every normal icon size`(tileSize: CGFloat) async throws {
        for tiles in 3...6 {
            for agents in [Self.failed(1), Self.failed(7), [Section.busy[1]] + Self.failed(40)] {
                let view = Section.view(tiles: tiles, tileSize: tileSize, agents: Section.summary(attention: agents))
                try Self.checkControl(view, "tiles=\(tiles) size=\(tileSize) count=\(agents.count)")
                await Task.yield()
            }
        }
    }

    @Test
    func `Clear is there and works in every shipped language`() async throws {
        let languages = try Self.words()
        #expect(languages.count == 23)
        for (language, words) in languages {
            for tileSize: CGFloat in [33, 48] {
                for agents in [Self.failed(7), [Section.busy[1]] + Self.failed(40)] {
                    let view = Section.view(tiles: 6, tileSize: tileSize, agents: Section.summary(attention: agents))
                    view.sectionWord = { words[$0] ?? $0 }
                    try Self.checkControl(view, "\(language) size=\(tileSize) count=\(agents.count)")
                    await Task.yield()
                }
            }
        }
    }

    /// Every language's section title and Clear word, from the app's own tables.
    private static func words() throws -> [String: [String: String]] {
        let root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("Sources/CodexBar/Resources")
        var result: [String: [String: String]] = [:]
        for url in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            where url.pathExtension == "lproj"
        {
            let table = try #require(NSDictionary(contentsOf: url.appendingPathComponent("Localizable.strings")))
            var words: [String: String] = [:]
            for key in ["dock_agents_header", "dock_agents_clear_button"] {
                words[key] = try #require(table[key] as? String)
            }
            result[url.deletingPathExtension().lastPathComponent] = words
        }
        return result
    }

    @Test
    func `where the header has no room Clear takes the first row and the active count the second`() throws {
        let owner = Section.view(tiles: 6, tileSize: 33, agents: Section.summary(attention: Self.failed(7)))
        var inner = try #require(Self.inner(owner))
        #expect(inner.rowContents == [.clear, .active])
        // The word is not scaled down with the panel.
        #expect(inner.clearFontSize == 8)

        let long = Section.view(
            tiles: 6, agents: Section.summary(attention: [Section.busy[1]] + Self.failed(40)))
        long.sectionWord = { $0 == "dock_agents_header" ? "Agenten" : "Ausblenden" }
        inner = try #require(Self.inner(long))
        #expect(inner.rowContents == [.clear, .attention(0)])
        #expect(inner.clearHiddenCount == 40)
        #expect(long.toolTipRegions.contains { $0.part == .more(40) })
    }

    @Test
    func `badges and very small Docks leave the control to the menu and VoiceOver`() throws {
        for (tiles, tileSize) in [(1, 48), (2, 48), (2, 33), (6, 16)] as [(Int, CGFloat)] {
            let view = Section.view(
                tiles: tiles, tileSize: tileSize, agents: Section.summary(attention: Self.failed(7)))
            view.onAgentsClick = { _ in }
            #expect(Self.inner(view)?.clear == nil)
            // No point of the panel clears by surprise.
            for x in stride(from: CGFloat(0.5), to: view.bounds.width, by: 8) {
                for y in stride(from: CGFloat(0.5), to: view.bounds.height, by: 8) {
                    #expect(view.agentsHitTarget(at: CGPoint(x: x, y: y))?.description != "clearButton")
                }
            }
            let names = try #require(view.accessibilityCustomActions()).map(\.name)
            #expect(names.last == "Clear All Failed (7)")
        }
    }

    @Test(arguments: [DockEdge.left, .right], [33, 48, 64] as [CGFloat])
    func `side Docks have Clear in the first row`(edge: DockEdge, tileSize: CGFloat) async throws {
        for tiles in 3...6 {
            for agents in [Self.failed(7), [Section.busy[1]] + Self.failed(40)] {
                let view = Section.view(
                    tiles: tiles, edge: edge, tileSize: tileSize, agents: Section.summary(attention: agents))
                try Self.checkControl(view, "tiles=\(tiles) size=\(tileSize) edge=\(edge)")
                await Task.yield()
            }
        }
    }

    @Test
    func `a click on Clear reports the agents shown, and every other part keeps its own click`() throws {
        let agents = [Section.busy[1]] + Self.failed(40)
        let view = Section.view(tiles: 6, agents: Section.summary(attention: agents))
        var targets: [DockAgentsHitTarget] = []
        view.onAgentsClick = { targets.append($0) }
        let inner = try #require(Self.inner(view))
        // The approval keeps the first row.
        #expect(inner.rowContents == [.attention(0), .more(40)])
        let clear = try #require(inner.clear)
        let glyph = try #require(inner.glyph)
        view.handleClick(at: CGPoint(x: clear.midX, y: clear.midY))
        view.handleClick(at: CGPoint(x: clear.midX, y: view.bounds.maxY - 0.5))
        view.handleClick(at: CGPoint(x: glyph.midX, y: glyph.midY))
        view.handleClick(at: CGPoint(x: inner.rows[0].midX, y: inner.rows[0].midY))
        let failed = Self.failed(40)
        #expect(targets == [.clearButton(failed), .clearButton(failed), .pauseButton, .agents])
        #expect(view.toolTipRegions.contains { $0.part == .clearButton })
        #expect(view.toolTipText(for: .clearButton)
            == "Clear All Failed (40)\nOrca still lists them. If one fails or stops again, it reappears here.")
        // The trace names the control, never an agent.
        #expect("\(targets[0])" == "clearButton")
    }

    @Test
    func `an agent that fails after the control was drawn is not cleared unseen`() throws {
        let view = Section.view(tiles: 6, agents: Section.summary(attention: Self.failed(2)))
        var targets: [DockAgentsHitTarget] = []
        view.onAgentsClick = { targets.append($0) }
        let clear = try #require(Self.inner(view)?.clear)
        func press(_ type: NSEvent.EventType) throws {
            let event = try #require(NSEvent.mouseEvent(
                with: type,
                location: view.convert(CGPoint(x: clear.midX, y: clear.midY), to: nil),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1))
            if type == .leftMouseDown {
                view.mouseDown(with: event)
            } else {
                view.mouseUp(with: event)
            }
        }
        // Not drawn yet: nothing was there to choose.
        try press(.leftMouseDown)
        try press(.leftMouseUp)
        #expect(targets.isEmpty)

        _ = try Self.render(view)
        // One more fails before the next drawing, and another while the button is down.
        view.snapshot.agents = Section.summary(attention: Self.failed(3))
        try press(.leftMouseDown)
        #expect(view.isPressingClear)
        view.snapshot.agents = Section.summary(attention: Self.failed(4))
        _ = try Self.render(view)
        try press(.leftMouseUp)
        #expect(targets == [.clearButton(Self.failed(2))])
        #expect(!view.isPressingClear)

        // Nothing had failed when the button went down, so the click is on the section, not on Clear.
        view.snapshot.agents = Section.summary()
        _ = try Self.render(view)
        try press(.leftMouseDown)
        view.snapshot.agents = Section.summary(attention: Self.failed(1))
        _ = try Self.render(view)
        try press(.leftMouseUp)
        #expect(targets.last == .agents)
    }

    @Test
    func `once only cleared agents remain the panel looks as when nothing needs attention`() throws {
        for (tiles, edge) in [(1, DockEdge.bottom), (2, .bottom), (3, .bottom), (6, .bottom), (6, .left)] {
            var cleared = OrcaClearedAgents()
            let agents = Self.failed(5)
            cleared.clear(agents, now: Self.now)
            let after = Section.summary(attention: cleared.applied(to: Self.snapshot(agents)).attention)
            #expect(DockAttentionLevel(summary: after) == .none)
            let view = Section.view(tiles: tiles, edge: edge, agents: after)
            let idle = Section.view(tiles: tiles, edge: edge, agents: Section.summary())
            #expect(try Self.render(view) == Self.render(idle))
            #expect(view.contentDescription == idle.contentDescription)
            let ended = Section.view(tiles: tiles, edge: edge, agents: Section.summary(attention: agents))
            #expect(try Self.render(ended) != Self.render(idle))
        }
    }

    // MARK: - The menu

    @Test
    func `the menu's command names what it clears and sits under the header`() {
        typealias Menu = OrcaAgentsMenuTests
        func menu(
            _ agents: [OrcaAgent],
            includesEnded: Bool = true,
            onClear: @escaping @MainActor ([OrcaAgent]) -> Void = { _ in })
            -> NSMenu
        {
            var actions = Menu.actions(Menu.Recorder())
            actions.clearEnded = onClear
            return OrcaAgentsMenu.make(
                snapshot: Self.snapshot(agents),
                peak: .none,
                pause: .running,
                includesEnded: includesEnded,
                now: Self.now,
                actions: actions)
        }
        func command(_ agents: [OrcaAgent], includesEnded: Bool = true) -> String? {
            let lines = Menu.lines(menu(agents, includesEnded: includesEnded))
            guard let index = lines.firstIndex(where: { $0.hasPrefix("Clear All") }) else { return nil }
            #expect(lines[index - 1].hasPrefix("Failed or Stopped ("))
            return lines[index]
        }
        let stopped = [Self.agent("s1", .stopped), Self.agent("s2", .stopped)]
        #expect(command(Self.failed(7)) == "Clear All Failed (7)")
        #expect(command(Self.failed(5) + stopped) == "Clear All Failed and Stopped (7)")
        #expect(command(stopped) == "Clear All Stopped (2)")
        #expect(command([Self.agent("a", .needsApproval)]) == nil)
        #expect(command(Self.failed(2), includesEnded: false) == nil)

        // All of them, also those in the More submenu, and not the one waiting for approval.
        var chosen: [OrcaAgent] = []
        let full = menu([Self.agent("a", .needsApproval)] + Self.failed(40)) { chosen = $0 }
        let item = Menu.item(full, titled: "Clear All Failed (40)")
        #expect(item?.toolTip?.hasPrefix("Orca still lists them.") == true)
        Menu.choose(item)
        #expect(chosen == Self.failed(40))
    }

    // MARK: - Rendering

    /// The readout alone, as PNG-able pixels at 3x.
    private static func render(
        _ view: DockUsageContentView,
        backdrop: DockAttentionTreatment? = nil,
        white: CGFloat = 0.27) throws -> Data
    {
        let scale: CGFloat = 3
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(view.bounds.width * scale),
            pixelsHigh: Int(view.bounds.height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0))
        rep.size = view.bounds.size
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let dark = try #require(NSAppearance(named: .darkAqua))
        dark.performAsCurrentDrawingAppearance {
            if let backdrop {
                let shape = NSBezierPath(
                    roundedRect: view.bounds, xRadius: view.metrics.cornerRadius, yRadius: view.metrics.cornerRadius)
                NSColor(calibratedWhite: white, alpha: 1).setFill()
                shape.fill()
                NSColor(calibratedWhite: 0, alpha: max(backdrop.shade, 0.35)).setFill()
                shape.fill()
                let wash = [backdrop.washTop, backdrop.washBottom].compactMap { NSColor(cgColor: $0.cgColor) }
                NSGradient(colors: wash)?.draw(in: shape, angle: -90)
            }
            view.draw(view.bounds)
        }
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    @Test
    func `releasing the mouse off Clear cancels the click`() throws {
        let view = Section.view(tiles: 6, tileSize: 33, agents: Section.summary(attention: Self.failed(2)))
        var targets: [DockAgentsHitTarget] = []
        view.onAgentsClick = { targets.append($0) }
        _ = try Self.render(view)
        let hit = try #require(Self.inner(view)?.clearHitRect)
        let inside = CGPoint(x: hit.midX, y: hit.midY)
        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type,
                location: view.convert(point, to: nil),
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1))
        }
        for outside in [CGPoint(x: hit.midX, y: hit.maxY + 40), CGPoint(x: hit.midX, y: hit.minY - 3)] {
            try view.mouseDown(with: event(.leftMouseDown, inside))
            #expect(view.isPressingClear)
            try view.mouseDragged(with: event(.leftMouseDragged, outside))
            #expect(!view.isPressingClear)
            try view.mouseUp(with: event(.leftMouseUp, outside))
            #expect(targets.isEmpty)
        }
        // Sliding off and back is still a click.
        try view.mouseDown(with: event(.leftMouseDown, inside))
        try view.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: hit.midX, y: hit.maxY + 40)))
        try view.mouseUp(with: event(.leftMouseUp, inside))
        #expect(targets.count == 1)
    }

    @Test(arguments: 3...6)
    func `Clear is there on every Dock from 21 pt at the bottom and 27 pt at a side`(tiles: Int) async {
        for (edge, smallest) in [(DockEdge.bottom, 21), (.left, 27)] {
            var missing: [Int] = []
            for size in Array(16...45) + [48, 56, 64, 80, 96, 128] {
                let view = Section.view(
                    tiles: tiles,
                    edge: edge,
                    tileSize: CGFloat(size),
                    agents: Section.summary(attention: Self.failed(7)))
                if Self.inner(view)?.clear == nil { missing.append(size) }
                await Task.yield()
            }
            #expect(missing == Array(16..<smallest), "tiles=\(tiles) edge=\(edge)")
        }
    }

    /// Saves stills of the control when `TOKENBAR_CLEAR_STILLS` names a folder. The glass and the glow are stood in for
    /// by flat fills; the readout is the real drawing.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TOKENBAR_CLEAR_STILLS"] != nil))
    func `stills of the panel before and after clearing`() throws {
        let folder = try URL(
            fileURLWithPath: #require(ProcessInfo.processInfo.environment["TOKENBAR_CLEAR_STILLS"]),
            isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let approval = [Section.busy[1]] + Self.failed(40)
        let samples: [(String, [OrcaAgent])] = [
            ("1-one", Self.failed(1)), ("2-seven", Self.failed(7)), ("3-forty-approval", approval), ("5-after", []),
        ]
        func save(_ view: DockUsageContentView, _ name: String) throws {
            let treatment = DockAttentionTreatment.make(
                level: DockAttentionLevel(summary: view.snapshot.agents),
                scale: view.metrics.scale)
            view.neutralAttentionAccents = treatment.neutralAccents
            for (wallpaper, white) in [("dark", 0.12), ("light", 0.62)] {
                try Self.render(view, backdrop: treatment, white: white)
                    .write(to: folder.appendingPathComponent("\(name)-\(wallpaper).png"))
            }
        }
        let second = DockProviderUsage(
            id: "second",
            name: "Second",
            tint: .systemOrange,
            session: DockUsageWindow(percentLeft: 97),
            weekly: DockUsageWindow(percentLeft: 12))
        func view(_ tiles: Int, _ size: CGFloat, _ edge: DockEdge, _ agents: [OrcaAgent]) -> DockUsageContentView {
            let view = Section.view(
                tiles: tiles, edge: edge, tileSize: size, agents: Section.summary(attention: agents))
            view.snapshot.providers = [Section.provider, second]
            view.onAgentsClick = { _ in }
            return view
        }
        for (name, agents) in samples {
            try save(view(6, 33, .bottom, agents), "33-\(name)")
        }
        let hovered = view(6, 33, .bottom, Self.failed(7))
        let clear = try #require(Self.inner(hovered)?.clear)
        hovered.hoverLocationChanged(CGPoint(x: clear.midX, y: clear.midY))
        try save(hovered, "33-4-hovered")
        hovered.hoverLocationChanged(nil)
        hovered.increasesContrast = true
        try save(hovered, "33-6-increase-contrast")
        try save(view(3, 48, .bottom, Self.failed(7)), "48-3-wide")
        try save(view(6, 48, .bottom, Self.failed(7)), "48-6-wide")
        try save(view(6, 48, .left, approval), "48-side")
        for (language, words) in try Self.words() where ["de", "ru", "id", "ja", "tr"].contains(language) {
            for size: CGFloat in [33, 48] {
                let translated = view(6, size, .bottom, approval)
                translated.sectionWord = { words[$0] ?? $0 }
                try save(translated, "language-\(language)-\(Int(size))")
            }
        }
    }
}
