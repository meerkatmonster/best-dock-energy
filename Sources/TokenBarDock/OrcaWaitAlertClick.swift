// MARK: - A click on "An agent is waiting for you"

extension OrcaWaitAlerts.Alert {
    /// What the notification may carry about its agent: a hash of Orca's ID for it, the one a terminal agent keeps
    /// when its pane is parked or opened again. Nil when the alert speaks of several agents.
    public var agentKey: String? {
        guard self.waits.count == 1, let wait = self.waits.first else { return nil }
        return OrcaClearedAgents.hash(wait.paneID ?? wait.agentID)
    }
}

extension OrcaAgentsSnapshot {
    /// The agent `key` (``OrcaWaitAlerts/Alert/agentKey``) stands for, while this list has it and it waits for the
    /// user. A key from anywhere else matches nothing.
    public func waitingAgent(withKey key: String) -> OrcaAgent? {
        guard self.status == .ready else { return nil }
        return self.agents.first { agent in
            agent.state.needsUser
                && (OrcaClearedAgents.hash(agent.id) == key || agent.paneID.map(OrcaClearedAgents.hash) == key)
        }
    }
}
