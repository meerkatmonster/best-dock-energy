import AppKit
import Foundation
import Testing
@testable import TokenBarDock

/// Clearing failed and stopped agents: what is remembered, the panel's Clear control and the menu's command.
/// Fixtures use made-up names only.
@MainActor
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
        #expect(cleared.clear(agents) == 2)
        #expect(cleared.clear(agents) == 0)
        let shown = cleared.applied(to: Self.snapshot(agents))
        #expect(shown.attention.map(\.id) == ["a", "q"])
        #expect(shown.activeCount == 3)
        #expect(shown.agents.count == 5)
    }

    @Test
    func `the same agent alerts again after a new failure or a different ending`() {
        var cleared = OrcaClearedAgents()
        cleared.clear([Self.agent("f", .failed), Self.agent("s", .stopped)])
        func attention(_ agent: OrcaAgent) -> Int {
            cleared.applied(to: Self.snapshot([agent])).attention.count
        }
        #expect(attention(Self.agent("f", .failed)) == 0)
        #expect(attention(Self.agent("f", .failed, since: Self.now.addingTimeInterval(1))) == 1)
        #expect(attention(Self.agent("s", .failed)) == 1)
        #expect(attention(Self.agent("other", .failed)) == 1)
    }

    @Test
    func `without a time an agent stays cleared until it is seen in another state or gone`() {
        for next in [[Self.agent("f", .working, since: nil)], []] {
            var cleared = OrcaClearedAgents()
            let agent = Self.agent("f", .failed, since: nil)
            cleared.clear([agent])
            cleared.prune(against: Self.snapshot([agent]))
            #expect(cleared.applied(to: Self.snapshot([agent])).attention.isEmpty)
            cleared.prune(against: Self.snapshot(next))
            #expect(cleared.isEmpty)
            #expect(cleared.applied(to: Self.snapshot([agent])).attention.count == 1)
        }
    }

    @Test
    func `a time Orca gives later tells the next failure apart`() {
        var cleared = OrcaClearedAgents()
        cleared.clear([Self.agent("f", .failed, since: nil)])
        cleared.prune(against: Self.snapshot([Self.agent("f", .failed)]))
        let later = Self.agent("f", .failed, since: Self.now.addingTimeInterval(60))
        #expect(cleared.applied(to: Self.snapshot([later])).attention.count == 1)
    }

    @Test
    func `only a readable answer forgets entries`() {
        var cleared = OrcaClearedAgents()
        cleared.clear(Self.failed(1))
        for status in [OrcaFeedStatus.unreachable, .notRunning, .formatChanged, .notInstalled] {
            cleared.prune(against: Self.snapshot([], status))
            #expect(!cleared.isEmpty)
        }
        cleared.prune(against: Self.snapshot([]))
        #expect(cleared.isEmpty)
    }

    @Test
    func `entries survive a save and hold no ID or name`() throws {
        try Self.withDefaults { defaults in
            var cleared = OrcaClearedAgents()
            cleared.clear([
                Self.agent("secret-session", .failed, since: Date(timeIntervalSince1970: 1_780_000_000.123)),
                Self.agent("no-time", .stopped, since: nil),
            ])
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
            #expect(cleared.clear(Self.failed(1)) == 1)
        }
    }

    @Test
    func `the list is capped, oldest out first`() {
        var cleared = OrcaClearedAgents()
        cleared.clear([Self.agent("oldest", .failed)])
        cleared.clear(Self.failed(OrcaClearedAgents.maximumCount))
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

    @Test
    func `narrow, badge and side sections leave the control to the menu and VoiceOver`() throws {
        for (tiles, edge) in [(1, DockEdge.bottom), (2, .bottom), (3, .bottom), (3, .left), (6, .left), (6, .right)] {
            let view = Section.view(tiles: tiles, edge: edge, agents: Section.summary(attention: Self.failed(7)))
            view.onAgentsClick = { _ in }
            #expect(Self.inner(view)?.clear == nil)
            // No point of the panel clears by surprise.
            for x in stride(from: CGFloat(0.5), to: view.bounds.width, by: 3) {
                for y in stride(from: CGFloat(0.5), to: view.bounds.height, by: 3) {
                    #expect(view.agentsHitTarget(at: CGPoint(x: x, y: y))?.description != "clearButton")
                }
            }
            let names = try #require(view.accessibilityCustomActions()).map(\.name)
            #expect(names.last == "Clear All Failed (7)")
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
            == "Clear All Failed (40)\nOrca still lists them. An agent that fails or stops again shows again.")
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
            cleared.clear(agents)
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
    private static func render(_ view: DockUsageContentView, backdrop: DockAttentionTreatment? = nil) throws -> Data {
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
                NSColor(calibratedWhite: 0.27, alpha: 1).setFill()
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

    /// Saves stills of the control when `TOKENBAR_CLEAR_STILLS` names a folder. The glass and the glow are stood in for
    /// by flat fills; the readout is the real drawing.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TOKENBAR_CLEAR_STILLS"] != nil))
    func `stills of the panel before and after clearing`() throws {
        let folder = try URL(
            fileURLWithPath: #require(ProcessInfo.processInfo.environment["TOKENBAR_CLEAR_STILLS"]), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mixed = [Section.agent(.claude, .failed, workspace: "Delta"), Self.agent("s", .stopped)]
        let samples: [(String, [OrcaAgent])] = [
            ("one", Self.failed(1)), ("mixed", mixed), ("seven", Self.failed(7)),
            ("forty-and-approval", [Section.busy[1]] + Self.failed(40)), ("after", []),
        ]
        for (name, agents) in samples {
            for (tiles, edge) in [(6, DockEdge.bottom), (4, .bottom), (3, .bottom), (2, .bottom), (6, .left)] {
                let view = Section.view(tiles: tiles, edge: edge, agents: Section.summary(attention: agents))
                view.onAgentsClick = { _ in }
                let treatment = DockAttentionTreatment.make(
                    level: DockAttentionLevel(summary: view.snapshot.agents),
                    scale: view.metrics.scale)
                view.neutralAttentionAccents = treatment.neutralAccents
                let file = "\(name)-\(tiles)\(edge.isHorizontal ? "" : "-side")"
                try Self.render(view, backdrop: treatment).write(to: folder.appendingPathComponent("\(file).png"))
                if tiles == 6, let clear = Self.inner(view)?.clear {
                    view.hoverLocationChanged(CGPoint(x: clear.midX, y: clear.midY))
                    try Self.render(view, backdrop: treatment)
                        .write(to: folder.appendingPathComponent("\(file)-hover.png"))
                }
            }
        }
    }
}
