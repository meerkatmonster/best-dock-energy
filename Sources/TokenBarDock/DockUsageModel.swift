import AppKit

/// One quota window (session or weekly) for a provider, as shown in the Dock panel.
public struct DockUsageWindow: Equatable, Sendable {
    /// Remaining quota, clamped to `0...100`.
    public var percentLeft: Double
    public var resetsAt: Date?
    /// Where the present pace leads. Nil when it is too early to say, or nothing is known.
    public var pace: DockUsagePace?

    public init(percentLeft: Double, resetsAt: Date? = nil, pace: DockUsagePace? = nil) {
        self.percentLeft = min(100, max(0, percentLeft.isFinite ? percentLeft : 0))
        self.resetsAt = resetsAt
        self.pace = pace
    }

    public var percentUsed: Double {
        100 - self.percentLeft
    }

    public var level: DockUsageLevel {
        DockUsageLevel(percentLeft: self.percentLeft)
    }

    func displayPercent(showsUsed: Bool) -> Double {
        showsUsed ? self.percentUsed : self.percentLeft
    }

    /// The figure as drawn: a whole percent, left or used.
    func shownPercent(showsUsed: Bool) -> Int {
        Int(self.displayPercent(showsUsed: showsUsed).rounded())
    }

    /// Judged on the drawn figure, so a "10%" left (or "90%" used) is never drawn as normal.
    func quotaState(showsUsed: Bool) -> DockQuotaState {
        let shown = self.shownPercent(showsUsed: showsUsed)
        let left = Double(showsUsed ? 100 - shown : shown)
        if left <= 0 { return .exhausted }
        return left <= DockUsageLevel.criticalThreshold ? .critical : .normal
    }
}

/// Whether a quota window lasts until it resets if use goes on as it has, judged when the figures were fetched.
public struct DockUsagePace: Equatable, Sendable {
    /// When the quota runs out, before its reset. Nil when it lasts. A date, so the sentence stays right as it ages.
    public var runsOutAt: Date?
    /// How much of the quota an even pace would have used by now, `0...100`.
    public var expectedPercentUsed: Double
    /// The share of a weekly limit to use each day for it to last until its reset. Nil unless it runs out early.
    public var dailyAllowance: Int?

    public init(runsOutAt: Date? = nil, expectedPercentUsed: Double, dailyAllowance: Int? = nil) {
        self.runsOutAt = runsOutAt
        self.expectedPercentUsed = min(100, max(0, expectedPercentUsed.isFinite ? expectedPercentUsed : 0))
        self.dailyAllowance = dailyAllowance
    }
}

/// A model's own weekly limit.
public struct DockModelLimit: Equatable, Sendable {
    /// The model's name, as written: "Fable".
    public var model: String
    public var window: DockUsageWindow

    public init(model: String, window: DockUsageWindow) {
        self.model = model
        self.window = window
    }
}

/// A credit balance, shown when a provider reports no session or weekly limit. The host formats both amounts.
public struct DockCreditBalance: Equatable, Sendable {
    /// The amount in full, for hover text and VoiceOver: "1250.5".
    public var amount: String
    /// The amount as drawn: "1.3K".
    public var shortAmount: String

    public init(amount: String, shortAmount: String) {
        self.amount = amount
        self.shortAmount = shortAmount
    }
}

/// What a provider has used today, from this Mac's own logs. The host formats the amounts.
public struct DockUsageToday: Equatable, Sendable {
    public var tokens: String
    /// The estimated cost at API prices. Nil when unknown.
    public var cost: String?
    /// Only part of today's logs were read, so the tokens are a lower bound and the cost is left out.
    public var isPartial: Bool
    /// The day counted. Outside it the figures are not today's and are not shown.
    public var day: DateInterval

    public init(tokens: String, cost: String? = nil, isPartial: Bool = false, day: DateInterval) {
        self.tokens = tokens
        self.cost = cost
        self.isPartial = isPartial
        self.day = day
    }
}

/// An outage the provider's own status page reports.
public struct DockServiceStatus: Equatable, Sendable {
    public enum Level: String, Sendable {
        case minor, major, critical
    }

    public var level: Level
    /// When the page was read. After an hour without another reading nothing is said.
    public var readAt: Date

    public init(level: Level, readAt: Date) {
        self.level = level
        self.readAt = readAt
    }
}

/// How a quota window is coloured. Unlike the widgets' ``DockUsageLevel``, a merely low window stays normal.
enum DockQuotaState: Equatable {
    case normal
    case critical
    case exhausted

    /// Golden amber, clear of both Claude's terracotta and the exhausted red, darkened on a light appearance.
    static let amber = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.74, blue: 0.18, alpha: 1)
            : NSColor(srgbRed: 0.70, green: 0.44, blue: 0, alpha: 1)
    }

    /// `normal` is the label colour for a figure and the provider's tint for its bar.
    func color(normal: NSColor) -> NSColor {
        switch self {
        case .normal: normal
        case .critical: Self.amber
        case .exhausted: .systemRed
        }
    }
}

/// Remaining-capacity thresholds shared by quota windows and system widgets.
public enum DockUsageLevel: Equatable, Sendable {
    case normal
    case low
    case critical

    public static let lowThreshold: Double = 25
    public static let criticalThreshold: Double = 10

    public init(percentLeft: Double) {
        if percentLeft <= Self.criticalThreshold {
            self = .critical
        } else if percentLeft <= Self.lowThreshold {
            self = .low
        } else {
            self = .normal
        }
    }
}

/// A provider row in the Dock panel. Main-actor data: it carries AppKit colours and images.
public struct DockProviderUsage: Identifiable {
    public var id: String
    public var name: String
    public var tint: NSColor
    /// Template image tinted with the label colour. A tinted dot is drawn when this is nil.
    public var icon: NSImage?
    public var session: DockUsageWindow?
    public var weekly: DockUsageWindow?
    /// True when the last refresh failed, so the figures are whatever the previous one fetched.
    public var isStale: Bool
    /// When the figures were fetched. Nil when unknown; the row then ages only through ``isStale``.
    public var updatedAt: Date?
    /// The provider's own names for its two windows, such as "Session" or "Balance". Nil means session and weekly.
    public var sessionName: String?
    public var weeklyName: String?
    /// This row's own name for the window, for the hover text and VoiceOver to say where its half's title does not
    /// name it: "Spend", "Balance". Said like a title (``DockUsageFormatting``). Nil uses the title.
    public var sessionSpokenName: String?
    public var weeklySpokenName: String?
    /// The model whose week stands in for this row's weekly window, named after it: "weekly (Fable)".
    public var weeklySpokenModel: String?
    /// A model's weekly limit with less left than the week, named in the hover text and VoiceOver.
    public var modelWeek: DockModelLimit?
    /// The balance to show while neither window is reported.
    public var credits: DockCreditBalance?
    /// The provider answered and said that it sets no session or weekly limit, so there is no reading to date.
    public var reportsNoLimits = false
    /// What stands in the way of a first reading, such as "Install the Codex CLI to see usage". Said only while
    /// there are no figures.
    public var notice: String?
    public var today: DockUsageToday?
    public var serviceStatus: DockServiceStatus?
    /// Figures at least this old count as out of date. Longer than usual where the user chose slow refreshes.
    public var outdatedAge: TimeInterval = DockUsageFormatting.outdatedAge

    public init(
        id: String,
        name: String,
        tint: NSColor,
        icon: NSImage? = nil,
        session: DockUsageWindow? = nil,
        weekly: DockUsageWindow? = nil,
        isStale: Bool = false,
        updatedAt: Date? = nil,
        sessionName: String? = nil,
        weeklyName: String? = nil,
        sessionSpokenName: String? = nil,
        weeklySpokenName: String? = nil,
        weeklySpokenModel: String? = nil)
    {
        self.id = id
        self.name = name
        self.tint = tint
        self.icon = icon
        self.session = session
        self.weekly = weekly
        self.isStale = isStale
        self.updatedAt = updatedAt
        self.sessionName = sessionName
        self.weeklyName = weeklyName
        self.sessionSpokenName = sessionSpokenName
        self.weeklySpokenName = weeklySpokenName
        self.weeklySpokenModel = weeklySpokenModel
    }

    /// Whether the row should look out of date: the last refresh failed, or the figures are older than
    /// ``outdatedAge``. The panel dims such rows and says why in its description.
    public func isOutdated(now: Date = Date()) -> Bool {
        if self.isStale { return true }
        guard let updatedAt else { return false }
        return now.timeIntervalSince(updatedAt) >= self.outdatedAge
    }

    /// Whether the row has anything to show: a window, or a credit balance.
    var hasFigures: Bool {
        self.session != nil || self.weekly != nil || self.credits != nil
    }

    /// Whether the last answer held neither window, and was an answer rather than a failure.
    var omitsBothWindows: Bool {
        self.session == nil && self.weekly == nil && !self.isStale && (self.updatedAt != nil || self.reportsNoLimits)
    }
}

/// Everything the Dock panel draws. The host app rebuilds this whenever usage refreshes.
public struct DockPanelSnapshot {
    public var providers: [DockProviderUsage]
    /// Mirrors CodexBar's "usage bars show used" setting: bars and numbers show used instead of left.
    public var showsUsed: Bool
    public var sessionTitle: String
    public var weeklyTitle: String
    public var emptyText: String
    /// The Orca AGENTS section. Nil hides it (the setting is off, or Orca is not installed).
    public var agents: DockAgentsSummary?
    /// Marks on each quota bar where an even pace would be by now. Off by default (Settings → Dock).
    public var showsExpectedPace = false
    /// What today's use would cost, for ``DockAgentsExtra/spentToday``. Nil when it is not known.
    public var spentToday: DockSpentToday?
    /// Whether the user lets the app read costs from this Mac's logs.
    public var tracksCosts = true

    public init(
        providers: [DockProviderUsage],
        showsUsed: Bool = false,
        sessionTitle: String = "Session",
        weeklyTitle: String = "Weekly",
        emptyText: String? = nil,
        agents: DockAgentsSummary? = nil)
    {
        self.providers = providers
        self.showsUsed = showsUsed
        self.sessionTitle = sessionTitle
        self.weeklyTitle = weeklyTitle
        self.emptyText = emptyText ?? DockUsageText.string("dock_usage_empty")
        self.agents = agents
    }

    public static var empty: DockPanelSnapshot {
        DockPanelSnapshot(providers: [])
    }
}

public enum DockUsageWindowKind: Equatable, Sendable {
    case session
    case weekly
}

/// What one provider's session or weekly position shows.
enum DockUsageCell: Equatable {
    case measured(DockUsageWindow)
    /// A fresh reading reported the other window but not this one, and the windows are a session and a week: the
    /// provider sets no such limit right now.
    case noLimit
    /// Neither window was reported, but a credit balance was. It takes both positions.
    case credits(DockCreditBalance)
    /// Nothing to go on: no reading yet, the one held failed or is out of date, or the missing window is something
    /// like a balance, whose absence does not mean there is no limit.
    case unavailable

    var showsTrack: Bool {
        switch self {
        case .measured, .unavailable: true
        case .noLimit, .credits: false
        }
    }
}

extension DockProviderUsage {
    public func window(_ kind: DockUsageWindowKind) -> DockUsageWindow? {
        switch kind {
        case .session: self.session
        case .weekly: self.weekly
        }
    }

    func cell(_ kind: DockUsageWindowKind, now: Date) -> DockUsageCell {
        if let window = self.window(kind) { return .measured(window) }
        if self.session == nil, self.weekly == nil, let credits { return .credits(credits) }
        return self.omitsWindow(kind, now: now) && self.hasSessionAndWeeklyWindows ? .noLimit : .unavailable
    }

    /// Whether a fresh reading reported the other window and left this one out.
    func omitsWindow(_ kind: DockUsageWindowKind, now: Date) -> Bool {
        self.window(kind) == nil && self.updatedAt != nil && !self.isOutdated(now: now)
            && (self.session != nil || self.weekly != nil)
    }

    /// Whether the two windows are a session and a week by the provider's own names.
    var hasSessionAndWeeklyWindows: Bool {
        ["session", "5-hour"].contains((self.sessionName ?? "Session").lowercased())
            && (self.weeklyName ?? "Weekly").lowercased() == "weekly"
    }
}

public enum DockUsageFormatting {
    /// Figures older than this are dimmed and described as out of date. While the panel is in view the host refreshes
    /// at least every five minutes, so ten without one means refreshes are being skipped or failing. A row whose
    /// user chose slower refreshes has its own ``DockProviderUsage/outdatedAge``.
    public static let outdatedAge: TimeInterval = 10 * 60

    // Two duration styles: compact where the panel draws (`2h 14m`), words in hover text and VoiceOver
    // (`2 hr 14 min`).

    /// Compact countdown such as `2h 14m`, `3d 4h`, or `now`.
    public static func countdown(to date: Date, now: Date = Date()) -> String {
        let seconds = Int(date.timeIntervalSince(now).rounded())
        guard seconds > 59 else { return DockUsageText.string("dock_usage_now") }
        let minutes = seconds / 60
        let hours = minutes / 60
        let days = hours / 24
        if days > 0 {
            let remainingHours = hours % 24
            return remainingHours > 0 ? "\(days)d \(remainingHours)h" : "\(days)d"
        }
        if hours > 0 {
            let remainingMinutes = minutes % 60
            return remainingMinutes > 0 ? "\(hours)h \(remainingMinutes)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }

    /// The same span in words: `14 min`, `2 hr 14 min`, `3 days 4 hr`. At least a minute.
    static func wordCountdown(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int(interval.rounded()) / 60)
        let hours = minutes / 60
        guard hours >= 24 else { return DockAgentsFormatting.wordDuration(TimeInterval(minutes * 60)) }
        let days = DockAgentsText.plural("dock_agents_days", count: hours / 24)
        guard hours % 24 > 0 else { return days }
        return DockAgentsText.format(
            "dock_agents_hours_minutes", days, DockAgentsText.plural("dock_agents_hours", count: hours % 24))
    }

    /// The reset as drawn beside a number: the countdown while it is ahead, `reset` once it has passed (the
    /// figure then predates the reset and waits for the next refresh).
    public static func compactReset(at date: Date, now: Date = Date()) -> String {
        self.hasPassed(date, now: now)
            ? DockUsageText.string("dock_usage_reset_passed") : self.countdown(to: date, now: now)
    }

    /// The reset in words: `resets in 2 hr`, `resets now`, or `reset 1 hr ago` for one already past.
    public static func resetDescription(at date: Date, now: Date = Date()) -> String {
        let ahead = date.timeIntervalSince(now).rounded()
        if self.hasPassed(date, now: now) {
            return DockUsageText.format("dock_usage_reset_ago", self.wordCountdown(-ahead))
        }
        guard ahead > 59 else { return DockUsageText.string("dock_usage_resets_now") }
        return DockUsageText.format("dock_usage_resets_in", self.wordCountdown(ahead))
    }

    /// A reset counts as passed once it is a minute behind; within a minute either side it reads `now`.
    private static func hasPassed(_ date: Date, now: Date) -> Bool {
        date.timeIntervalSince(now).rounded() < -59
    }

    /// How long ago the figures were fetched: `just now`, `4 min ago`, `2 hr ago`, `3 days ago`.
    public static func age(since date: Date, now: Date = Date()) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
        if minutes < 1 { return DockAgentsText.string("dock_agents_just_now") }
        let span = if minutes < 60 {
            DockAgentsText.plural("dock_agents_minutes", count: minutes)
        } else if minutes < 24 * 60 {
            DockAgentsText.plural("dock_agents_hours", count: minutes / 60)
        } else {
            DockAgentsText.plural("dock_agents_days", count: minutes / (24 * 60))
        }
        return DockAgentsText.format("dock_agents_ago", span)
    }

    /// How fresh a provider's figures are, as a sentence for the description. Empty when nothing is known.
    public static func freshness(of provider: DockProviderUsage, now: Date = Date()) -> String {
        let age = provider.updatedAt.map { self.age(since: $0, now: now) }
        if provider.isStale {
            return age.map { DockUsageText.format("dock_usage_refresh_failed", $0) }
                ?? DockUsageText.string("dock_usage_refresh_failed_unknown")
        }
        guard let age else { return "" }
        let key = provider.isOutdated(now: now) ? "dock_usage_outdated" : "dock_usage_updated"
        return DockUsageText.format(key, age)
    }

    /// A window's title as a sentence says it. The names the panel knows are translated; others (a provider's own,
    /// such as "Balance") are said as they are.
    static func spokenTitle(_ title: String) -> String {
        switch title.lowercased() {
        case "session": DockUsageText.string("dock_usage_window_session")
        case "5-hour": DockUsageText.string("dock_usage_window_five_hour")
        case "weekly": DockUsageText.string("dock_usage_window_weekly")
        default: DockAgentsText.currentLocale.language.languageCode == .english ? title.lowercased() : title
        }
    }

    /// One line per provider for the tooltip and the accessibility value. Each line goes from what is left, through
    /// where that leads, to how fresh it is: limits, limits not reported, pace, today's use, an outage, age.
    public static func summary(for snapshot: DockPanelSnapshot, now: Date = Date()) -> String {
        guard !snapshot.providers.isEmpty else { return snapshot.emptyText }
        return snapshot.providers
            .map { self.summary(for: $0, in: snapshot, now: now) }
            .joined(separator: "\n")
    }

    private static func summary(
        for provider: DockProviderUsage,
        in snapshot: DockPanelSnapshot,
        now: Date) -> String
    {
        guard provider.hasFigures || provider.omitsBothWindows else {
            return self.missingSummary(for: provider, now: now)
        }
        let windows: [DockUsageWindowKind] = [.session, .weekly]
        var limits = windows.compactMap { kind in
            provider.window(kind).map {
                self.limitText($0, name: self.limitName(kind, provider: provider, in: snapshot), in: snapshot, now: now)
            }
        }
        if let model = provider.modelWeek {
            limits.append(self.limitText(model.window, name: self.limitName(model), in: snapshot, now: now))
        }
        if limits.isEmpty, let credits = provider.credits {
            limits.append(DockUsageText.format("dock_usage_credits_left", credits.amount))
        }

        let reading = limits.first.map { first in
            let list = limits.dropFirst().reduce(first) { DockUsageText.format("dock_usage_list", $0, $1) }
            return DockUsageText.format("dock_usage_reading", provider.name, list)
        }
        var notes: [String] = []
        if provider.omitsBothWindows {
            let key = provider.hasSessionAndWeeklyWindows ? "dock_usage_no_limits" : "dock_usage_no_limits_any"
            notes.append(DockUsageText.format(key, provider.name))
            if provider.credits != nil { notes.append(DockUsageText.string("dock_usage_click_for_credits")) }
        } else {
            notes += windows.filter { provider.omitsWindow($0, now: now) }
                .map { self.noLimitDescription($0, provider: provider) }
        }
        notes += self.paceSentences(for: provider, in: snapshot, now: now)
        notes += [self.todaySentence(for: provider, now: now), self.statusSentence(for: provider, now: now)]
            .compactMap(\.self)
        notes.append(self.freshness(of: provider, now: now))
        let detail = notes.filter { !$0.isEmpty }.joined(separator: " ")
        guard let reading else { return detail }
        return detail.isEmpty ? reading : DockUsageText.format("dock_usage_sentences", reading, detail)
    }

    /// The line of a provider with nothing to show: what to do about it, or that there is no reading yet. It never
    /// speaks of figures being old, because there are none.
    private static func missingSummary(for provider: DockProviderUsage, now: Date) -> String {
        let detail = provider.notice
            ?? DockUsageText.string(provider.isStale ? "dock_usage_failed_no_figures" : "dock_usage_no_data")
        let reading = DockUsageText.format("dock_usage_reading", provider.name, detail)
        let notes = [self.todaySentence(for: provider, now: now), self.statusSentence(for: provider, now: now)]
            .compactMap(\.self).joined(separator: " ")
        guard !notes.isEmpty else { return reading }
        let ended = detail.last.map { ".。।".contains($0) } == true
        return ended ? "\(reading) \(notes)" : DockUsageText.format("dock_usage_sentences", reading, notes)
    }

    /// A window's name as the hover text says it: the row's own name for it where it has one, with the model whose
    /// week stands in, as written ("weekly (Fable)").
    static func limitName(
        _ kind: DockUsageWindowKind,
        provider: DockProviderUsage,
        in snapshot: DockPanelSnapshot) -> String
    {
        let name = switch kind {
        case .session: self.spokenTitle(provider.sessionSpokenName ?? snapshot.sessionTitle)
        case .weekly: self.spokenTitle(provider.weeklySpokenName ?? snapshot.weeklyTitle)
        }
        guard kind == .weekly, let model = provider.weeklySpokenModel else { return name }
        return DockUsageText.format("dock_usage_with_reset", name, model)
    }

    /// "weekly (Fable)".
    static func limitName(_ model: DockModelLimit) -> String {
        DockUsageText.format(
            "dock_usage_with_reset", DockUsageText.string("dock_usage_window_weekly"), model.model)
    }

    /// "weekly 41% left (resets in 2 days)".
    private static func limitText(
        _ window: DockUsageWindow,
        name: String,
        in snapshot: DockPanelSnapshot,
        now: Date) -> String
    {
        let text = DockUsageText.format(
            snapshot.showsUsed ? "dock_usage_used" : "dock_usage_left",
            name,
            window.shownPercent(showsUsed: snapshot.showsUsed))
        guard let resetsAt = window.resetsAt else { return text }
        return DockUsageText.format("dock_usage_with_reset", text, self.resetDescription(at: resetsAt, now: now))
    }

    // MARK: - Pace

    /// Whether the limits last at this pace: the one that runs out first, or that those with a forecast last. Empty
    /// when nothing is known, and for figures that are out of date. An early end of a weekly limit is followed by
    /// what to use each day for it to last. Nothing is said to last beside a weekly limit that is used up, or beside
    /// a model limit whose own pace is not known.
    static func paceSentences(
        for provider: DockProviderUsage,
        in snapshot: DockPanelSnapshot,
        now: Date) -> [String]
    {
        guard !provider.isOutdated(now: now) else { return [] }
        let windows: [DockUsageWindowKind] = [.session, .weekly]
        typealias Forecast = (name: String, pace: DockUsagePace, resetsAt: Date)
        func forecast(_ window: DockUsageWindow, name: String) -> Forecast? {
            guard let pace = window.pace, let resetsAt = window.resetsAt, resetsAt > now else { return nil }
            return (name, pace, resetsAt)
        }
        var forecasts = windows.compactMap { kind in
            provider.window(kind)
                .flatMap { forecast($0, name: self.limitName(kind, provider: provider, in: snapshot)) }
        }
        let model = provider.modelWeek.flatMap { forecast($0.window, name: self.limitName($0)) }
        if let model { forecasts.append(model) }
        let runningOut = forecasts.filter { $0.pace.runsOutAt != nil }
            .min { ($0.pace.runsOutAt ?? .distantFuture) < ($1.pace.runsOutAt ?? .distantFuture) }
        if let runningOut, let runsOutAt = runningOut.pace.runsOutAt {
            // Already past: the figures predate it, and only the next refresh can say more.
            guard runsOutAt > now else { return [] }
            let sentence = DockUsageText.format(
                "dock_usage_pace_runs_out",
                runningOut.name,
                self.wordCountdown(runsOutAt.timeIntervalSince(now)),
                self.wordCountdown(runningOut.resetsAt.timeIntervalSince(runsOutAt)))
            let daily = runningOut.pace.dailyAllowance.map { DockUsageText.format("dock_usage_pace_daily", $0) }
            return [sentence] + (daily.map { [$0] } ?? [])
        }
        let weeks = [provider.weekly, provider.modelWeek?.window].compactMap(\.self)
        guard !weeks.contains(where: { $0.shownPercent(showsUsed: false) <= 0 }) else { return [] }
        if provider.modelWeek != nil {
            // Named beside the week because it is the tighter one: it decides.
            guard let model else { return [] }
            return [forecasts.count > 2
                ? DockUsageText.string("dock_usage_pace_all_last")
                : DockUsageText.format("dock_usage_pace_lasts", model.name)]
        }
        switch forecasts.count {
        case 0: return []
        case 1: return [DockUsageText.format("dock_usage_pace_lasts", forecasts[0].name)]
        default: return [DockUsageText.string("dock_usage_pace_both_last")]
        }
    }

    /// "Today: 84M tokens, about $62 at API prices." Nil once the day counted is over.
    static func todaySentence(for provider: DockProviderUsage, now: Date) -> String? {
        guard let today = provider.today, now >= today.day.start, now < today.day.end else { return nil }
        if today.isPartial { return DockUsageText.format("dock_usage_today_partial", today.tokens) }
        guard let cost = today.cost else { return DockUsageText.format("dock_usage_today", today.tokens) }
        return DockUsageText.format("dock_usage_today_cost", today.tokens, cost)
    }

    /// A status older than this may be long over.
    static let statusAge: TimeInterval = 60 * 60

    /// "Its status page reports a major outage."
    static func statusSentence(for provider: DockProviderUsage, now: Date) -> String? {
        guard let status = provider.serviceStatus, now.timeIntervalSince(status.readAt) < self.statusAge
        else { return nil }
        return DockUsageText.string("dock_usage_status_\(status.level.rawValue)")
    }

    /// Why a window a fresh reading left out is missing. The session and weekly sentences are only used for windows
    /// that are called that; a provider with other windows ("Balance", "Spend") has the missing one named.
    static func noLimitDescription(_ kind: DockUsageWindowKind, provider: DockProviderUsage) -> String {
        guard provider.hasSessionAndWeeklyWindows else {
            let missing = kind == .session ? provider.sessionName ?? "Session" : provider.weeklyName ?? "Weekly"
            return DockUsageText.format("dock_usage_no_named_limit", provider.name, missing)
        }
        let key = switch kind {
        // Provider-specific by design: only Claude can report no session limit for a plan.
        case .session where provider.id == "claude": "dock_usage_no_claude_session_limit"
        case .session: "dock_usage_no_session_limit"
        case .weekly: "dock_usage_no_weekly_limit"
        }
        return DockUsageText.format(key, provider.name)
    }
}

// MARK: - Orca agents

/// Words and sentences for the usage panel's AGENTS section: what it draws, its hover previews and what VoiceOver
/// reads. Workspace names appear only in the previews and the spoken text, never in what is drawn.
public enum DockAgentsFormatting {
    /// How many attention items the section's summary names before it says "and N more".
    public static let summaryItemLimit = 3

    private static func text(_ key: String) -> String {
        DockAgentsText.string(key)
    }

    /// The agent kind as drawn and spoken.
    public static func kindName(_ kind: OrcaAgentKind) -> String {
        switch kind {
        // Provider-specific by design: Orca reports these two agent kinds by name.
        case .claude: self.text("dock_agents_kind_claude")
        case .codex: self.text("dock_agents_kind_codex")
        case .other: self.text("dock_agents_kind_other")
        }
    }

    /// The single word drawn on an attention row. Empty for states that never need attention.
    public static func stateWord(_ state: OrcaAgentState) -> String {
        switch state {
        case .needsAnswer: self.text("dock_agents_word_asks")
        case .needsApproval: self.text("dock_agents_word_approve")
        case .failed: self.text("dock_agents_word_failed")
        case .stopped: self.text("dock_agents_word_stopped")
        case .working, .monitoring, .finished, .unknown: ""
        }
    }

    /// The state in words, after the agent kind: "Claude asks a question".
    public static func statePhrase(_ state: OrcaAgentState) -> String {
        switch state {
        case .needsAnswer: self.text("dock_agents_state_asks")
        case .needsApproval: self.text("dock_agents_state_approval")
        case .failed: self.text("dock_agents_state_failed")
        case .stopped: self.text("dock_agents_state_stopped")
        case .working: self.text("dock_agents_state_working")
        case .monitoring: self.text("dock_agents_state_monitoring")
        case .finished: self.text("dock_agents_state_finished")
        case .unknown: self.text("dock_agents_state_unknown")
        }
    }

    /// "Claude asks a question".
    public static func kindAndState(_ kind: OrcaAgentKind, _ state: OrcaAgentState) -> String {
        DockAgentsText.format("dock_agents_kind_state", self.kindName(kind), self.statePhrase(state))
    }

    /// "Workspace (Project)", or just the workspace when the two names match.
    public static func workspaceLabel(_ workspace: OrcaWorkspaceRef) -> String {
        let name = workspace.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let project = workspace.projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return project.isEmpty ? self.text("dock_agents_unnamed_workspace") : project }
        if project.isEmpty || project.caseInsensitiveCompare(name) == .orderedSame { return name }
        return "\(name) (\(project))"
    }

    /// A short duration for drawing: `<1m`, `12m`, `1h 5m`, `2d 3h`.
    public static func shortDuration(_ interval: TimeInterval) -> String {
        guard interval >= 60 else { return self.text("dock_agents_short_under_minute") }
        let now = Date(timeIntervalSinceReferenceDate: 0)
        return DockUsageFormatting.countdown(to: now.addingTimeInterval(interval), now: now)
    }

    /// A duration of at least a minute in words: `3 min`, `1 hr 5 min`, `2 hr`, `3 days`.
    public static func wordDuration(_ interval: TimeInterval) -> String {
        let minutes = max(1, Int(max(0, interval) / 60))
        if minutes < 60 { return DockAgentsText.plural("dock_agents_minutes", count: minutes) }
        let hours = minutes / 60
        if hours < 24 {
            let rest = minutes % 60
            let hoursText = DockAgentsText.plural("dock_agents_hours", count: hours)
            guard rest > 0 else { return hoursText }
            return DockAgentsText.format(
                "dock_agents_hours_minutes",
                hoursText,
                DockAgentsText.plural("dock_agents_minutes", count: rest))
        }
        return DockAgentsText.plural("dock_agents_days", count: hours / 24)
    }

    /// A duration in words: `under a minute`, `3 min`, `1 hr 5 min`, `2 days`.
    public static func spokenDuration(_ interval: TimeInterval) -> String {
        interval < 60 ? self.text("dock_agents_under_a_minute") : self.wordDuration(interval)
    }

    /// How long the agent has been in its state: "waiting 3 min", "failed 12 min ago". Nil when unknown.
    public static func waitDescription(for agent: OrcaAgent, now: Date = Date()) -> String? {
        guard let since = agent.since else { return nil }
        let interval = now.timeIntervalSince(since)
        switch agent.state {
        case .needsAnswer, .needsApproval:
            return DockAgentsText.format("dock_agents_waiting_for", self.spokenDuration(interval))
        case .failed:
            return DockAgentsText.format("dock_agents_failed_ago", self.spokenAgo(interval))
        case .stopped:
            return DockAgentsText.format("dock_agents_stopped_ago", self.spokenAgo(interval))
        case .working, .monitoring, .finished, .unknown:
            return DockAgentsText.format("dock_agents_for_duration", self.spokenDuration(interval))
        }
    }

    private static func spokenAgo(_ interval: TimeInterval) -> String {
        interval < 60 ? self.text("dock_agents_just_now")
            : DockAgentsText.format("dock_agents_ago", self.spokenDuration(interval))
    }

    /// One attention item in a sentence: "Claude asks a question in Alpha (Project), waiting 3 min".
    public static func attentionSentence(for agent: OrcaAgent, now: Date = Date()) -> String {
        var text = DockAgentsText.format(
            "dock_agents_attention_in",
            self.kindAndState(agent.kind, agent.state),
            self.workspaceLabel(agent.workspace))
        if let wait = self.waitDescription(for: agent, now: now) {
            text += ", \(wait)"
        }
        return text
    }

    /// The hover preview for one attention row: what, where, and for how long.
    public static func attentionPreview(for agent: OrcaAgent, now: Date = Date()) -> String {
        var lines = [self.kindAndState(agent.kind, agent.state)]
        lines.append(self.workspaceLabel(agent.workspace))
        if let wait = self.waitDescription(for: agent, now: now) {
            lines.append(wait.prefix(1).uppercased() + wait.dropFirst())
        }
        if case .chat = agent.surface, agent.state.needsUser {
            lines.append(self.text("dock_agents_opens_workspace_in_orca"))
        }
        return lines.joined(separator: "\n")
    }

    /// "2 need you" when every item waits on the user, otherwise "2 need attention".
    public static func attentionCount(for agents: [OrcaAgent]) -> String {
        agents.allSatisfy(\.state.needsUser)
            ? DockAgentsText.plural("dock_agents_need_you_count", count: agents.count)
            : DockAgentsText.plural("dock_agents_need_attention_count", count: agents.count)
    }

    /// "3 more need you" or "3 more need attention", for the items past the rows.
    public static func moreCount(for hidden: [OrcaAgent]) -> String {
        hidden.allSatisfy(\.state.needsUser)
            ? DockAgentsText.plural("dock_agents_more_need_you", count: hidden.count)
            : DockAgentsText.plural("dock_agents_more_need_attention", count: hidden.count)
    }

    /// The hover preview for the "+N more" row: the items it stands for.
    public static func morePreview(for hidden: [OrcaAgent], now: Date = Date()) -> String {
        guard !hidden.isEmpty else { return "" }
        let limit = 5
        var lines = ["\(self.moreCount(for: hidden)):"]
        lines += hidden.prefix(limit).map { self.attentionSentence(for: $0, now: now) }
        if hidden.count > limit {
            lines.append(DockAgentsText.format("dock_agents_and_more", hidden.count - limit))
        }
        return lines.joined(separator: "\n")
    }

    /// True once an untimed pause has lasted ``AgentPauseDuration/reminderAfter``.
    public static func isPauseReminderDue(_ pause: AgentPauseState, now: Date = Date()) -> Bool {
        guard case let .paused(since, resumesAt, _) = pause, resumesAt == nil else { return false }
        return now.timeIntervalSince(since) >= AgentPauseDuration.reminderAfter
    }

    /// The time drawn beside PAUSED: elapsed for an untimed pause, what is left for a timed one.
    /// The second element is a shorter form for tight spaces.
    public static func pauseTime(_ pause: AgentPauseState, now: Date = Date()) -> (full: String, short: String)? {
        guard case let .paused(since, resumesAt, _) = pause else { return nil }
        if let resumesAt {
            let left = resumesAt.timeIntervalSince(now)
            guard left > 0 else { return (self.text("dock_agents_resuming_word"), "…") }
            let text = self.shortDuration(max(60, left))
            return (DockAgentsText.format("dock_agents_time_left", text), text)
        }
        let text = self.shortDuration(now.timeIntervalSince(since))
        return (text, text)
    }

    /// The pause in a sentence, or nil while agents run normally.
    public static func pauseSentence(_ pause: AgentPauseState, now: Date = Date()) -> String? {
        switch pause {
        case .running:
            return nil
        case .pausing:
            return self.text("dock_agents_pausing_sentence")
        case .resuming:
            return self.text("dock_agents_resuming_sentence")
        case let .failed(message):
            let detail = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? self.text("dock_agents_pause_problem")
                : DockAgentsText.format("dock_agents_pause_problem_detail", detail)
        case let .paused(since, resumesAt, agentCount):
            let frozen = DockAgentsText.plural("dock_agents_frozen_count", count: agentCount)
            let elapsed = self.spokenDuration(now.timeIntervalSince(since))
            if let resumesAt {
                let left = resumesAt.timeIntervalSince(now)
                let resume = left > 0
                    ? DockAgentsText.format("dock_agents_resumes_in", self.spokenDuration(max(60, left)))
                    : self.text("dock_agents_resuming_now")
                return DockAgentsText.format("dock_agents_paused_timed_sentence", elapsed, frozen, resume)
            }
            if self.isPauseReminderDue(pause, now: now) {
                return DockAgentsText.format("dock_agents_paused_reminder_sentence", elapsed, frozen)
            }
            return DockAgentsText.format("dock_agents_paused_untimed_sentence", elapsed, frozen)
        }
    }

    /// Active count and today's peak in a sentence: "7 agents active, peak 12 today."
    public static func countsSentence(active: Int, peak: Int) -> String {
        let activeText = active == 0 ? self.text("dock_agents_no_agents_active")
            : DockAgentsText.plural("dock_agents_active_count", count: active)
        return peak > 0 ? DockAgentsText.format("dock_agents_counts_peak", activeText, peak)
            : DockAgentsText.format("dock_agents_counts", activeText)
    }

    /// The agents' counts, and the subagents' on a day that had any: "2 agents active, peak 4 today. 11 subagents,
    /// peak 17 today."
    static func countsSentence(for agents: DockAgentsSummary) -> String {
        let counts = self.countsSentence(active: agents.activeCount, peak: agents.peakToday)
        guard agents.subagentCount > 0 || agents.subagentPeakToday > 0 else { return counts }
        let subagents = DockAgentsText.plural("dock_agents_subagents_count", count: agents.subagentCount)
        return counts + " " + (agents.subagentPeakToday > 0
            ? DockAgentsText.format("dock_agents_counts_peak", subagents, agents.subagentPeakToday)
            : DockAgentsText.format("dock_agents_counts", subagents))
    }

    /// The section's hover preview and spoken text: the pause, the counts, and the first few attention items
    /// with their workspaces. While paused it leaves out how many agents are active: Orca still counts the paused
    /// ones as working, which would contradict the sentence above.
    public static func summary(for agents: DockAgentsSummary, now: Date = Date()) -> String {
        var lines: [String] = []
        if let pause = self.pauseSentence(agents.pause, now: now) {
            lines.append(pause)
        }
        let peakText = agents.peakToday > 0
            ? " " + DockAgentsText.format("dock_agents_peak_sentence", agents.peakToday) : ""
        switch agents.status {
        case .notInstalled:
            lines.append(self.text("dock_agents_not_installed_sentence"))
            return lines.joined(separator: "\n")
        case .notRunning:
            lines.append(self.text("dock_agents_not_running_sentence") + peakText)
            return lines.joined(separator: "\n")
        case .formatChanged:
            lines.append(self.text("dock_agents_format_changed_sentence") + peakText)
            return lines.joined(separator: "\n")
        case .unreachable where agents.pause.isPaused:
            lines.append(DockAgentsText.format(
                "dock_agents_unreachable_unknown_sentence",
                self.spokenAgo(now.timeIntervalSince(agents.takenAt))) + peakText)
        case .ready where agents.pause.isPaused:
            if agents.peakToday > 0 {
                lines.append(DockAgentsText.format("dock_agents_peak_sentence", agents.peakToday))
            }
        case .unreachable:
            let age = self.spokenAgo(now.timeIntervalSince(agents.takenAt))
            // A timeout while the last list still stands is a busy Orca, not a gone one.
            lines.append(DockAgentsText.format(
                agents.isSlow ? "dock_agents_slow_sentence" : "dock_agents_unreachable_sentence",
                age,
                self.countsSentence(for: agents)))
        case .ready:
            lines.append(DockAgentsText.format(
                "dock_agents_ready_sentence",
                self.countsSentence(for: agents)))
        }

        if agents.pause.isPaused {
            // No counts to qualify.
        } else if !agents.isCountKnown {
            lines[lines.count - 1] = DockAgentsText.format(
                "dock_agents_unreachable_unknown_sentence",
                self.spokenAgo(now.timeIntervalSince(agents.takenAt)))
        } else if agents.isHeldOver, agents.status == .ready {
            lines.append(DockAgentsText.format(
                "dock_agents_updated_sentence",
                self.spokenAgo(now.timeIntervalSince(agents.takenAt))))
        }
        if let gap = agents.gap, agents.isCountKnown, !agents.pause.isPaused {
            lines.append(self.text(gap == .agents ? "dock_agents_partial_agents_sentence"
                    : "dock_agents_partial_sentence"))
        }

        let attention = agents.attention
        if !attention.isEmpty {
            var items = attention.prefix(self.summaryItemLimit).map { self.attentionSentence(for: $0, now: now) }
            if attention.count > self.summaryItemLimit {
                items.append(DockAgentsText.format("dock_agents_and_more", attention.count - self.summaryItemLimit))
            }
            lines.append(DockAgentsText.format(
                "dock_agents_attention_list",
                self.attentionCount(for: attention),
                items.joined(separator: "; ")))
        }
        return lines.joined(separator: "\n")
    }
}
