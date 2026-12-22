import Foundation
import Testing
import TokenBarDock
@preconcurrency import UserNotifications
@testable import CodexBar

/// What a click on "An agent is waiting for you" does.
@MainActor
struct TokenBarAgentWaitNotificationTests {
    private typealias Fixture = TokenBarAgentsControllerTests

    /// A controller that has announced these agents' waits.
    private static func announced(_ agents: [OrcaAgent]) throws -> (harness: Fixture.Harness, identifier: String) {
        let harness = Fixture.Harness()
        harness.settings.notifiesLongWaits = true
        harness.controller.start()
        self.send(agents, after: 600, to: harness)
        let alert = try #require(harness.waitAlerts.first?.alert)
        return (harness, TokenBarAgentWaitNotification.requestIdentifier(for: alert))
    }

    private static func send(_ agents: [OrcaAgent], after seconds: TimeInterval, to harness: Fixture.Harness) {
        harness.feed.send(OrcaAgentsSnapshot(
            status: .ready, agents: agents, takenAt: Fixture.now.addingTimeInterval(seconds)))
    }

    private static func click(_ identifier: String, in harness: Fixture.Harness) {
        let notifications = AppNotifications()
        notifications.agentWait.onClick { harness.controller.openWaitingAgent(key: $0) }
        notifications.handleResponse(
            categoryIdentifier: TokenBarAgentWaitNotification.categoryIdentifier,
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            requestIdentifier: identifier)
    }

    @Test
    func `a click opens the agent the notification was about`() throws {
        let asking = Fixture.agent("codex:q1", .needsAnswer)
        let (harness, identifier) = try Self.announced([asking])
        // Another agent has begun to wait since.
        Self.send([Fixture.agent("codex:q2", .needsApproval), asking], after: 603, to: harness)
        Self.click(identifier, in: harness)
        #expect(harness.orca.opened == ["codex:q1"])
        #expect(harness.orca.orcaOpened == 0)
    }

    @Test
    func `a click brings Orca forward when several agents wait`() throws {
        let agents = [Fixture.agent("q1", .needsAnswer), Fixture.agent("q2", .needsApproval)]
        let (harness, identifier) = try Self.announced(agents)
        Self.click(identifier, in: harness)
        #expect(harness.orca.opened.isEmpty)
        #expect(harness.orca.orcaOpened == 1)
    }

    @Test
    func `a click brings Orca forward when the agent has moved on or its list is old`() throws {
        let asking = Fixture.agent("q", .needsAnswer)
        let (harness, identifier) = try Self.announced([asking])
        Self.send([Fixture.agent("q", .working)], after: 603, to: harness)
        Self.click(identifier, in: harness)
        Self.send([], after: 606, to: harness)
        Self.click(identifier, in: harness)
        harness.feed.reading = OrcaAgentMonitor.Reading(source: .cli, lastSuccessAt: nil, isHeldOver: true)
        Self.send([asking], after: 609, to: harness)
        Self.click(identifier, in: harness)
        #expect(harness.orca.opened.isEmpty)
        #expect(harness.orca.orcaOpened == 3)
    }

    // MARK: - Before the first list of agents

    private static let asking = Fixture.agent("codex:q1", .needsAnswer)

    /// A controller that has just started: Orca has not answered yet.
    private static func justStarted() -> Fixture.Harness {
        let harness = Fixture.Harness()
        harness.controller.start()
        return harness
    }

    @Test
    func `a click before the first list opens its agent when that arrives`() throws {
        let (_, identifier) = try Self.announced([Self.asking])
        let harness = Self.justStarted()
        Self.click(identifier, in: harness)
        #expect(harness.scheduled.map(\.delay) == [15])
        // Orca did not answer the first time, and an old list is no answer either.
        harness.feed.send(.unavailable(.unreachable, at: Fixture.now))
        harness.feed.reading = OrcaAgentMonitor.Reading(source: .cli, lastSuccessAt: nil, isHeldOver: true)
        Self.send([Self.asking], after: 1, to: harness)
        #expect(harness.orca.opened.isEmpty)
        #expect(harness.orca.orcaOpened == 0)

        harness.feed.reading = .none
        Self.send([Self.asking], after: 3, to: harness)
        Self.send([Self.asking], after: 6, to: harness)
        #expect(harness.orca.opened == ["codex:q1"])
        #expect(harness.orca.orcaOpened == 0)
        #expect(harness.scheduled.isEmpty)
    }

    @Test
    func `a click that started the app opens its agent once Orca has answered`() throws {
        let (_, identifier) = try Self.announced([Self.asking])
        // The click is delivered while the app launches, before the panels run.
        let notifications = AppNotifications()
        notifications.handleResponse(
            categoryIdentifier: TokenBarAgentWaitNotification.categoryIdentifier,
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            requestIdentifier: identifier)
        // As the coordinator starts them. The feed answers later.
        let harness = Self.justStarted()
        notifications.agentWait.onClick { harness.controller.openWaitingAgent(key: $0) }
        #expect(harness.controller.snapshot == nil)
        #expect(harness.orca.orcaOpened == 0)
        Self.send([Self.asking], after: 1, to: harness)
        #expect(harness.orca.opened == ["codex:q1"])
        #expect(harness.orca.orcaOpened == 0)
    }

    @Test
    func `a click before the first list brings Orca forward without its agent, or after fifteen seconds`() throws {
        let (_, identifier) = try Self.announced([Self.asking])
        for first in [
            OrcaAgentsSnapshot(status: .ready, agents: [], takenAt: Fixture.now),
            .unavailable(.notRunning, at: Fixture.now),
        ] {
            let harness = Self.justStarted()
            Self.click(identifier, in: harness)
            harness.feed.send(first)
            #expect(harness.orca.orcaOpened == 1)
            #expect(harness.scheduled.isEmpty)
        }

        let harness = Self.justStarted()
        Self.click(identifier, in: harness)
        harness.scheduled.removeFirst().action()
        #expect(harness.orca.orcaOpened == 1)
        // The list that comes after all opens nothing more.
        Self.send([Self.asking], after: 20, to: harness)
        #expect(harness.orca.opened.isEmpty)
        #expect(harness.orca.orcaOpened == 1)
    }

    @Test
    func `the latest click before the first list counts`() throws {
        let other = Fixture.agent("codex:q2", .needsApproval)
        let (_, first) = try Self.announced([Self.asking])
        let (_, second) = try Self.announced([other])
        let harness = Self.justStarted()
        Self.click(first, in: harness)
        harness.feed.send(.unavailable(.unreachable, at: Fixture.now))
        Self.click(second, in: harness)
        #expect(harness.scheduled.count == 1)
        Self.send([Self.asking, other], after: 3, to: harness)
        #expect(harness.orca.opened == ["codex:q2"])
        #expect(harness.orca.orcaOpened == 0)
    }

    enum Leaving: CaseIterable {
        case quit, stop, sectionOff
    }

    @Test(arguments: Leaving.allCases)
    func `quitting or switching the section off drops a click before the first list`(leaving: Leaving) throws {
        let (_, identifier) = try Self.announced([Self.asking])
        let harness = Self.justStarted()
        Self.click(identifier, in: harness)
        #expect(harness.scheduled.count == 1)
        switch leaving {
        case .quit: _ = harness.quit()
        case .stop: harness.controller.stop()
        case .sectionOff:
            harness.settings.showsAgents = false
            harness.controller.settingsChanged()
        }
        #expect(harness.scheduled.isEmpty)
        // Back again, a list with the agent opens nothing.
        harness.settings.showsAgents = true
        harness.controller.start()
        harness.controller.settingsChanged()
        Self.send([Self.asking], after: 3, to: harness)
        #expect(harness.orca.opened.isEmpty)
        #expect(harness.orca.orcaOpened == 0)
    }

    @Test
    func `an identifier that names no listed agent opens none`() throws {
        let (harness, _) = try Self.announced([Fixture.agent("q", .needsAnswer)])
        for identifier in ["", "q", "orca-agent-waiting-1.q", "orca-agent-waiting-1.", "a.b.c", "x.orca://open"] {
            Self.click(identifier, in: harness)
        }
        #expect(harness.orca.opened.isEmpty)
        #expect(harness.orca.orcaOpened == 6)
    }

    @Test
    func `the notification carries neither the agent's ID nor a name`() throws {
        let (_, identifier) = try Self.announced([Fixture.agent("codex:q1", .needsAnswer)])
        for word in ["codex", "q1", "harbor-fix", "Lighthouse"] {
            #expect(!identifier.contains(word))
        }
        #expect(TokenBarAgentWaitNotification.agentKey(in: identifier) != nil)
    }

    @Test
    func `only a click on this kind of notification opens anything`() {
        var clicks: [String?] = []
        var updates = 0
        let notifications = AppNotifications()
        notifications.configureUpdateAction { updates += 1 }
        notifications.agentWait.onClick { clicks.append($0) }
        let category = TokenBarAgentWaitNotification.categoryIdentifier
        notifications.handleResponse(
            categoryIdentifier: category,
            actionIdentifier: UNNotificationDismissActionIdentifier,
            requestIdentifier: "a.b")
        notifications.handleResponse(
            categoryIdentifier: "",
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            requestIdentifier: "a.b")
        #expect(clicks.isEmpty)
        notifications.handleResponse(
            categoryIdentifier: category,
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            requestIdentifier: "a.b")
        #expect(clicks == ["b"])
        #expect(updates == 0)
    }

    @Test
    func `a click that started the app is carried out once the panels run`() {
        let notification = TokenBarAgentWaitNotification()
        notification.clicked(requestIdentifier: "a.b")
        var clicks: [String?] = []
        notification.onClick { clicks.append($0) }
        notification.onClick { clicks.append($0) }
        #expect(clicks == ["b"])
    }

    @Test
    func `the banner shows while a window of the app is in front`() {
        #expect(AppNotifications.presentationOptions(
            categoryIdentifier: TokenBarAgentWaitNotification.categoryIdentifier) == [.banner, .list, .sound])
    }
}
