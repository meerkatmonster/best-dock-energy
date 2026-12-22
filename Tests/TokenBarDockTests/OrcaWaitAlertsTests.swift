import Foundation
import Testing
@testable import TokenBarDock

@MainActor
struct OrcaWaitAlertsTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func at(_ minutes: Double) -> Date {
        self.now.addingTimeInterval(minutes * 60)
    }

    /// `since` in minutes after `now`; nil when Orca does not say.
    private static func agent(
        _ id: String,
        _ state: OrcaAgentState = .needsAnswer,
        since: Double?,
        kind: OrcaAgentKind = .claude,
        pane: String? = nil) -> OrcaAgent
    {
        var agent = OrcaAgent(
            id: id,
            kind: kind,
            state: state,
            since: since.map(self.at),
            unread: true,
            surface: .chat,
            isOrchestrationWorker: false,
            workspace: OrcaWorkspaceRef(
                displayName: "harbor-fix",
                projectName: "Lighthouse",
                activationSelector: nil,
                isFolderWorkspace: false))
        agent.paneID = pane
        return agent
    }

    /// One reading `minutes` after `now`.
    private static func read(
        _ alerts: inout OrcaWaitAlerts,
        _ agents: [OrcaAgent],
        at minutes: Double,
        status: OrcaFeedStatus = .ready,
        isComplete: Bool = true,
        isHeldOver: Bool = false) -> OrcaWaitAlerts.Alert?
    {
        alerts.alert(
            for: OrcaAgentsSnapshot(status: status, agents: agents, takenAt: self.at(minutes)),
            isComplete: isComplete,
            isHeldOver: isHeldOver)
    }

    @Test
    func `an agent is announced once, after five minutes, without its workspace`() throws {
        var alerts = OrcaWaitAlerts()
        let agent = Self.agent("a", since: 0)
        #expect(Self.read(&alerts, [agent], at: 4.9) == nil)
        let alert = try #require(Self.read(&alerts, [agent], at: 5))
        #expect(alert.title == "An agent is waiting for you")
        #expect(alert.body == "Claude asks a question. Waiting 5 min.")
        #expect(!(alert.title + alert.body).contains("harbor"))
        #expect(!(alert.title + alert.body).contains("Lighthouse"))
        #expect(Self.read(&alerts, [agent], at: 60) == nil)
    }

    @Test
    func `a new question from the same agent is a new wait`() {
        var alerts = OrcaWaitAlerts()
        #expect(Self.read(&alerts, [Self.agent("a", since: 0)], at: 6) != nil)
        #expect(Self.read(&alerts, [Self.agent("a", .needsApproval, since: 7)], at: 8) == nil)
        #expect(Self.read(&alerts, [Self.agent("a", .needsApproval, since: 7)], at: 12)?.body
            == "Claude wants approval. Waiting 5 min.")
        // Answered, then asking again.
        #expect(Self.read(&alerts, [Self.agent("a", .working, since: 13)], at: 13) == nil)
        #expect(Self.read(&alerts, [Self.agent("a", since: 14)], at: 19) != nil)
    }

    @Test
    func `agents due together share one alert, which leaves out those announced before`() throws {
        var alerts = OrcaWaitAlerts()
        let first = Self.agent("a", since: 0)
        #expect(Self.read(&alerts, [first], at: 5) != nil)
        let others = [Self.agent("b", since: 2), Self.agent("c", since: 1), Self.agent("d", since: 10)]
        let alert = try #require(Self.read(&alerts, [first] + others, at: 10))
        #expect(alert.title == "2 agents are waiting for you")
        #expect(alert.body == "The longest has waited 9 min.")
        #expect(Set(alert.waits.map(\.agentID)) == ["b", "c"])
    }

    @Test
    func `an unknown start counts from the first sighting, and learning it later is not a new wait`() {
        var alerts = OrcaWaitAlerts()
        #expect(Self.read(&alerts, [Self.agent("a", since: nil)], at: 0) == nil)
        #expect(Self.read(&alerts, [Self.agent("a", since: nil)], at: 4) == nil)
        #expect(Self.read(&alerts, [Self.agent("a", since: nil)], at: 5) != nil)
        #expect(Self.read(&alerts, [Self.agent("a", since: -3)], at: 6) == nil)
        #expect(Self.read(&alerts, [Self.agent("a", since: nil)], at: 7) == nil)
        // One that began after the wait known so far is another.
        #expect(Self.read(&alerts, [Self.agent("a", since: 8)], at: 8) == nil)
        #expect(Self.read(&alerts, [Self.agent("a", since: 8)], at: 13) != nil)
    }

    @Test
    func `held-over and unreadable lists say nothing, and lose no wait`() {
        var alerts = OrcaWaitAlerts()
        let agent = Self.agent("a", since: nil)
        #expect(Self.read(&alerts, [agent], at: 0) == nil)
        #expect(Self.read(&alerts, [agent], at: 6, isHeldOver: true) == nil)
        #expect(Self.read(&alerts, [agent], at: 6, status: .unreachable) == nil)
        #expect(Self.read(&alerts, [], at: 6, status: .unreachable) == nil)
        #expect(Self.read(&alerts, [agent], at: 6) != nil)
    }

    @Test
    func `an agent missing from a partial list is not announced twice`() {
        var alerts = OrcaWaitAlerts()
        let agent = Self.agent("a", since: 0)
        #expect(Self.read(&alerts, [agent], at: 5) != nil)
        #expect(Self.read(&alerts, [], at: 6, isComplete: false) == nil)
        #expect(Self.read(&alerts, [agent], at: 7) == nil)
    }

    @Test
    func `a terminal agent whose pane is parked and opened again is announced once`() throws {
        var alerts = OrcaWaitAlerts()
        let parked = Self.agent("pane:p1", since: 0, pane: "pane:p1")
        let live = Self.agent("term_1", since: 0, pane: "pane:p1")
        let reopened = Self.agent("term_2", since: 0, pane: "pane:p1")
        let alert = try #require(Self.read(&alerts, [live], at: 5))
        #expect(Self.read(&alerts, [parked], at: 6) == nil)
        #expect(alerts.isCurrent(alert))
        #expect(Self.read(&alerts, [reopened], at: 7) == nil)
        #expect(alerts.isCurrent(alert))

        // Withdrawn under the ID it had then, announced again under the one it has now.
        alerts.withdraw(alert)
        #expect(Self.read(&alerts, [parked], at: 8)?.waits.map(\.agentID) == ["pane:p1"])
        // Listed under its other ID, its old wait is not kept beside the new one in a partial list.
        #expect(Self.read(&alerts, [live], at: 9, isComplete: false) == nil)
        #expect(Self.read(&alerts, [], at: 10, isComplete: false) == nil)
        #expect(Self.read(&alerts, [parked], at: 11) == nil)
        // Another agent's pane, and a new question in this one, are waits of their own.
        #expect(Self.read(&alerts, [parked, Self.agent("term_3", since: 6, pane: "pane:p2")], at: 11) != nil)
        #expect(Self.read(&alerts, [Self.agent("term_1", since: 12, pane: "pane:p1")], at: 17) != nil)
    }

    @Test
    func `a terminal agent with an unknown start keeps its first sighting when parked`() {
        var alerts = OrcaWaitAlerts()
        #expect(Self.read(&alerts, [Self.agent("term_1", since: nil, pane: "pane:p1")], at: 0) == nil)
        #expect(Self.read(&alerts, [Self.agent("pane:p1", since: nil, pane: "pane:p1")], at: 3) == nil)
        #expect(Self.read(&alerts, [Self.agent("term_1", since: nil, pane: "pane:p1")], at: 5) != nil)
    }

    /// An agent in several panes, as the parser merges them. Starts in minutes after `now`.
    private static func inPanes(since starts: [Double]) -> OrcaAgent {
        var agent = Self.agent("a", since: starts.min())
        agent.waitStarts = starts.count > 1 ? Set(starts.map(Self.at)) : nil
        return agent
    }

    @Test
    func `closing one of two panes, and opening it again, is not a new wait`() throws {
        var alerts = OrcaWaitAlerts()
        let alert = try #require(Self.read(&alerts, [Self.inPanes(since: [0, 1])], at: 6))
        #expect(alert.body == "Claude asks a question. Waiting 6 min.")
        // Only the later pane is left, then the earlier one is back, then only that one.
        for (starts, minutes) in [([1.0], 7.0), ([0, 1], 14), ([0], 21), ([1], 28)] {
            #expect(Self.read(&alerts, [Self.inPanes(since: starts)], at: minutes) == nil)
            #expect(alerts.isCurrent(alert))
        }
        // Closed before the alert was due: it still counts from the earlier start.
        alerts = OrcaWaitAlerts()
        #expect(Self.read(&alerts, [Self.inPanes(since: [0, 3])], at: 4) == nil)
        #expect(Self.read(&alerts, [Self.inPanes(since: [3])], at: 5) != nil)
        // The earlier pane opened only later.
        alerts = OrcaWaitAlerts()
        #expect(Self.read(&alerts, [Self.inPanes(since: [3])], at: 8) != nil)
        #expect(Self.read(&alerts, [Self.inPanes(since: [0, 3])], at: 9) == nil)
    }

    @Test
    func `a new question in one of two panes is announced once the older one is gone`() {
        var alerts = OrcaWaitAlerts()
        #expect(Self.read(&alerts, [Self.inPanes(since: [0, 1])], at: 6) != nil)
        #expect(Self.read(&alerts, [Self.inPanes(since: [0, 10])], at: 11) == nil)
        #expect(Self.read(&alerts, [Self.inPanes(since: [10])], at: 12) == nil)
        #expect(Self.read(&alerts, [Self.inPanes(since: [10])], at: 15) != nil)
    }

    @Test
    func `an alert goes stale when one of its agents is answered, and the others are announced again`() throws {
        var alerts = OrcaWaitAlerts()
        let both = [Self.agent("a", since: 0), Self.agent("b", since: 1)]
        let alert = try #require(Self.read(&alerts, both, at: 6))
        #expect(alerts.isCurrent(alert))
        #expect(Self.read(&alerts, [both[1]], at: 6.1) == nil)
        #expect(!alerts.isCurrent(alert))
        alerts.withdraw(alert)
        let again = try #require(Self.read(&alerts, [both[1]], at: 6.2))
        #expect(again.waits.map(\.agentID) == ["b"])
        #expect(again.title == "An agent is waiting for you")
    }

    // MARK: - A click

    @Test
    func `the key of an alert finds its agent after its pane was parked or opened again`() throws {
        var alerts = OrcaWaitAlerts()
        let live = Self.agent("term_1", since: 0, pane: "pane:p1")
        let key = try #require(Self.read(&alerts, [live], at: 6)?.agentKey)
        #expect(!key.contains("term_1") && !key.contains("p1"))
        func found(_ agents: [OrcaAgent], status: OrcaFeedStatus = .ready) -> String? {
            OrcaAgentsSnapshot(status: status, agents: agents, takenAt: Self.now).waitingAgent(withKey: key)?.id
        }
        #expect(found([Self.agent("x", since: 0), live]) == "term_1")
        #expect(found([Self.agent("pane:p1", since: 0, pane: "pane:p1")]) == "pane:p1")
        #expect(found([Self.agent("term_9", since: 0, pane: "pane:p1")]) == "term_9")
        #expect(found([Self.agent("term_1", .working, since: 7, pane: "pane:p1")]) == nil)
        #expect(found([live], status: .unreachable) == nil)
        #expect(found([]) == nil)
    }

    @Test
    func `an alert about several agents has no key`() throws {
        var alerts = OrcaWaitAlerts()
        let alert = try #require(Self.read(&alerts, [Self.agent("a", since: 0), Self.agent("b", since: 0)], at: 6))
        #expect(alert.agentKey == nil)
    }
}
