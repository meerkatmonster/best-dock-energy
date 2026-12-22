import CodexBarCore
import Foundation

/// Pace warnings in Token Bar: on from the start in a fresh install, and only after two readings in a row. Every
/// install that was already in use, an upgraded one included, keeps upstream's behaviour, as do upstream builds.
/// Under the same switch, every Token Bar build also warns of a model's own weekly limit.
enum TokenBarPaceWarnings {
    /// Written once, by the first launch of a fresh install. Upstream's own key still means the user has chosen.
    static let onByDefaultKey = "tokenBarPaceWarningsOnByDefault"
    static let choiceKey = "predictivePaceWarningNotificationsEnabled"
    /// Keys that any earlier launch has written.
    private static let earlierLaunchKeys = ["refreshFrequency", "tokenBarDockHasRequestedAccessibility"]

    /// Call before the first launch writes any setting, or it looks like an install in use.
    static func noteLaunch(userDefaults: UserDefaults, hadPreviousInstallationState: Bool) {
        guard TokenBarBuild.isCurrentProcess, !hadPreviousInstallationState,
              userDefaults.object(forKey: self.choiceKey) == nil,
              self.earlierLaunchKeys.allSatisfy({ userDefaults.object(forKey: $0) == nil })
        else { return }
        userDefaults.set(true, forKey: self.onByDefaultKey)
    }

    static func isOnByDefault(_ userDefaults: UserDefaults) -> Bool {
        TokenBarBuild.isCurrentProcess && userDefaults.bool(forKey: self.onByDefaultKey)
    }

    private static let modelSeparator = "|model:"

    /// Keeps a model limit's readings and warnings apart from those of the account's regular week.
    static func modelDiscriminator(account: String, model: String) -> String {
        "\(account)\(self.modelSeparator)\(model)"
    }

    /// The discriminator with its account part replaced; a model's name stays.
    static func discriminator(_ value: String, account: (String) -> String) -> String {
        let end = value.range(of: self.modelSeparator)?.lowerBound ?? value.endIndex
        return account(String(value[..<end])) + value[end...]
    }

    /// A warning nobody turned on sounds only with its notification, so it is silent while notifications are not
    /// allowed.
    static func playsSoundAtOnce(_ userDefaults: UserDefaults = .standard) -> Bool {
        !self.isOnByDefault(userDefaults) || userDefaults.object(forKey: self.choiceKey) != nil
    }
}

/// First at-risk readings, waiting for the next one to agree.
struct TokenBarPaceWarningConfirmations {
    private var firstSeen: [PredictivePaceWarningStateKey: Date] = [:]

    /// Whether this reading may go on to upstream's own check. False only for an at-risk reading that no earlier one
    /// in the same quota period supports. A healthy reading starts the count again.
    mutating func confirms(_ key: PredictivePaceWarningStateKey, isAtRisk: Bool, observedAt: Date) -> Bool {
        let earlier = self.firstSeen.filter { other, _ in
            other.provider == key.provider && other.accountDiscriminator == key.accountDiscriminator
                && other.window == key.window
        }
        earlier.keys.forEach { self.firstSeen[$0] = nil }
        guard isAtRisk else { return true }
        let first = earlier.filter { $0.key.resetWindow.belongsToSameCycle(as: key.resetWindow) }.values.min()
        self.firstSeen[key] = first ?? observedAt
        // The same reading handled twice is still one reading.
        return first.map { observedAt > $0 } ?? false
    }

    /// Drops the first readings of one account's model limits, except that of `current`.
    mutating func removeModelWeeks(
        for provider: UsageProvider,
        account: String,
        except current: PredictivePaceWarningStateKey?)
    {
        let prefix = TokenBarPaceWarnings.modelDiscriminator(account: account, model: "")
        self.firstSeen = self.firstSeen.filter { key, _ in
            key.provider != provider || !key.accountDiscriminator.hasPrefix(prefix)
                || key.accountDiscriminator == current?.accountDiscriminator
        }
    }

    mutating func removeAll(for provider: UsageProvider) {
        self.firstSeen = self.firstSeen.filter { $0.key.provider != provider }
    }
}

extension UsageStore {
    func tokenBarConfirmsPaceWarning(
        _ key: PredictivePaceWarningStateKey,
        pace: UsagePace,
        observedAt: Date) -> Bool
    {
        guard TokenBarPaceWarnings.isOnByDefault(self.settings.userDefaults) else { return true }
        return self.tokenBarPaceWarningConfirmations.confirms(
            key,
            isAtRisk: PredictivePaceWarningNotificationLogic.shouldNotify(pace: pace),
            observedAt: observedAt)
    }

    /// Claude's account goes by another name while its account file cannot be read. A warning already given under one
    /// name moves to the other, so it does not come again. Only for a limit that resets at the same time, as another
    /// account may have signed in meanwhile.
    func tokenBarCarryPaceWarning(to key: PredictivePaceWarningStateKey) {
        guard TokenBarBuild.isCurrentProcess, key.provider == .claude,
              !self.predictivePaceWarningNotifiedKeys.isEmpty
        else { return }
        let bindings = Self.loadClaudeOAuthAccountUuidMap(from: self.settings.userDefaults)
        func knownName(_ discriminator: String) -> String {
            TokenBarPaceWarnings.discriminator(discriminator) { account in
                if account == "claude-account:unknown" { return self.lastClaudeQuotaWarningAccount ?? account }
                let owner = "claude-oauth-owner:"
                guard account.hasPrefix(owner), let bound = bindings[String(account.dropFirst(owner.count))]
                else { return account }
                return "claude-account:\(bound)"
            }
        }
        let account = knownName(key.accountDiscriminator)
        let moved = self.predictivePaceWarningNotifiedKeys.filter { other in
            other.provider == key.provider && other.window == key.window
                && other.accountDiscriminator != key.accountDiscriminator
                && other.resetWindow.windowMinutes == key.resetWindow.windowMinutes
                && abs(other.resetWindow.resetsAt.timeIntervalSince(key.resetWindow.resetsAt)) <= 60
                && knownName(other.accountDiscriminator) == account
        }
        guard !moved.isEmpty else { return }
        self.predictivePaceWarningNotifiedKeys.subtract(moved)
        self.predictivePaceWarningNotifiedKeys.insert(key)
    }

    /// Warns once in a quota period, after two readings in a row, that the model limit the usage panel names runs out
    /// before it resets. Silent while the regular week's own warning says about the same: the week runs out early too,
    /// in less than twice the model's time.
    /// - Parameter weekPace: The regular week's pace in the same reading.
    func tokenBarWarnOfModelWeek(
        provider: UsageProvider,
        snapshot: UsageSnapshot,
        accountDiscriminator: String,
        weekPace: UsagePace?)
    {
        guard TokenBarBuild.isCurrentProcess else { return }
        let model = TokenBarModelWeek.tightest(in: snapshot, provider: provider)
        let key = model.flatMap { model in
            model.window.resetsAt.map {
                PredictivePaceWarningStateKey(
                    provider: provider,
                    accountDiscriminator: TokenBarPaceWarnings.modelDiscriminator(
                        account: accountDiscriminator, model: model.model),
                    window: .weekly,
                    resetWindow: PredictivePaceWarningResetWindow(
                        windowMinutes: model.window.windowMinutes, resetsAt: $0))
            }
        }
        // A reading in which a limit is not the tight one breaks its two in a row.
        self.tokenBarPaceWarningConfirmations.removeModelWeeks(
            for: provider,
            account: accountDiscriminator,
            except: key)
        guard let model, let key else { return }
        self.tokenBarCarryPaceWarning(to: key)
        PredictivePaceWarningNotificationLogic.reconcileSiblingWindowKeys(
            activeKey: key, notifiedKeys: &self.predictivePaceWarningNotifiedKeys)

        let pace = self.weeklyPace(
            provider: provider,
            window: model.window,
            dataConfidence: snapshot.dataConfidence,
            now: snapshot.updatedAt)
        let isAtRisk = pace.map(PredictivePaceWarningNotificationLogic.shouldNotify) ?? false
        let isConfirmed = self.tokenBarPaceWarningConfirmations.confirms(
            key, isAtRisk: isAtRisk, observedAt: snapshot.updatedAt)
        let weekSaysTheSame = weekPace.map {
            PredictivePaceWarningNotificationLogic.shouldNotify(pace: $0)
                && ($0.etaSeconds ?? 0) < 2 * (pace?.etaSeconds ?? 0)
        } ?? false
        // Not taken back by a healthy reading, unlike the week's: one warning in a period is enough.
        guard isAtRisk, isConfirmed, !weekSaysTheSame,
              self.predictivePaceWarningNotifiedKeys.insert(key).inserted
        else { return }
        self.postPredictivePaceWarning(
            PredictivePaceWarningEvent(
                window: .weekly,
                etaSeconds: pace?.etaSeconds ?? 0,
                accountDisplayName: self.warningAccountDisplayName(provider: provider, snapshot: snapshot),
                modelName: model.model),
            provider: provider,
            now: snapshot.updatedAt)
    }
}
