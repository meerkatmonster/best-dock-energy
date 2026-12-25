import AppKit

// What the usage panel's seventh icon shows beside the counts of agents and subagents: the user's choice in
// Settings → Dock. The figures live here, with how each is drawn and what the hover text says about it. What needs
// attention, and Clear, take the place of all of them.

/// What the second column shows. Raw values are stored in user defaults.
public enum DockAgentsExtra: String, CaseIterable, Sendable {
    /// Today's peaks of agents and subagents.
    case peaks
    /// How many finished agents the user has not looked at yet.
    case finished
    /// How long the agent that has worked longest has been at it.
    case oldest
    /// How long until the first limit runs out at the present pace.
    case limit
    /// What today's use would cost at API prices.
    case spentToday
    /// How many agents and subagents ran over the last hour, as bars.
    case lastHour
    /// A dot for each agent, with a small one for each of its subagents.
    case dots
}

/// An agent and how many subagents run inside it, for the dots.
public struct DockAgentFamily: Equatable, Sendable {
    /// False for an agent that is done while its subagents still run: it is not in the count of agents.
    public var isActive: Bool
    public var subagents: Int

    public init(isActive: Bool, subagents: Int) {
        self.isActive = isActive
        self.subagents = subagents
    }
}

/// What today's use would cost at API prices, over every provider counted from this Mac's logs. The host formats it.
public struct DockSpentToday: Equatable, Sendable {
    /// "$42.17", for the hover text.
    public var amount: String
    /// "$42", as drawn.
    public var shortAmount: String
    /// Some of today's use has no known price or was not read, so it cost at least this much.
    public var isLowerBound: Bool
    /// The day counted. Outside it the amount is not today's and is not shown.
    public var day: DateInterval

    public init(amount: String, shortAmount: String, isLowerBound: Bool = false, day: DateInterval) {
        self.amount = amount
        self.shortAmount = shortAmount
        self.isLowerBound = isLowerBound
        self.day = day
    }

    func isCurrent(at now: Date) -> Bool {
        now >= self.day.start && now < self.day.end
    }
}

/// How many agents and subagents ran over the last hour: the most at once in each five minutes. Kept in memory only.
public struct OrcaActivityHour: Equatable, Sendable {
    public static let barCount = 12
    static let barLength: TimeInterval = 5 * 60

    /// The most at once, by the number of its five minutes since the reference date.
    private var peaks: [Int: Int] = [:]

    public init() {}

    private static func slot(_ date: Date) -> Int {
        Int((date.timeIntervalSinceReferenceDate / self.barLength).rounded(.down))
    }

    public mutating func record(_ count: Int, at date: Date) {
        let slot = Self.slot(date)
        self.peaks[slot] = max(count, self.peaks[slot] ?? 0)
        self.peaks = self.peaks.filter { $0.key > slot - Self.barCount && $0.key <= slot }
    }

    /// Oldest first, the present five minutes last. Nil where nothing was read: the Mac slept, or the app was closed.
    public func bars(at now: Date) -> [Int?] {
        let last = Self.slot(now)
        return (0..<Self.barCount).map { self.peaks[last - Self.barCount + 1 + $0] }
    }
}

// MARK: - From a reading

extension OrcaAgentsSnapshot {
    /// The working agent whose turn began first. One that waits for the user is not working.
    public var longestWorking: OrcaAgent? {
        self.agents
            .filter { ($0.state == .working || $0.state == .monitoring) && $0.since != nil }
            .min { ($0.since ?? .distantFuture, $0.id) < ($1.since ?? .distantFuture, $1.id) }
    }

    /// Every active agent, and every other one whose subagents still run; most subagents first.
    public var families: [DockAgentFamily] {
        self.agents
            .filter { $0.state.isActive || $0.subagents > 0 }
            .map { DockAgentFamily(isActive: $0.state.isActive, subagents: $0.subagents) }
            .sorted { ($0.subagents, $0.isActive ? 1 : 0) > ($1.subagents, $1.isActive ? 1 : 0) }
    }
}

extension DockAgentsSummary {
    /// Shows `extra`, with the figure it needs and no other, so the others never cause a redraw. The limit and today's
    /// cost are not Orca's: they come with ``DockPanelSnapshot``.
    public mutating func show(
        _ extra: DockAgentsExtra,
        from snapshot: OrcaAgentsSnapshot,
        lastHour: OrcaActivityHour,
        now: Date)
    {
        self.extra = extra
        switch extra {
        case .finished: self.finishedCount = snapshot.finishedUnread.count
        case .oldest: self.longestWorking = snapshot.longestWorking
        case .lastHour: self.lastHour = lastHour.bars(at: now)
        case .dots: self.families = snapshot.families
        case .peaks, .limit, .spentToday: break
        }
    }
}

// MARK: - The limit that runs out first

/// Whether the limits last at the present pace, over every provider shown.
enum DockLimitOutlook: Equatable {
    /// The first to run out before it resets: "Claude weekly", and when.
    case runsOut(name: String, at: Date)
    /// Those with a forecast last, and none is used up.
    case lasts
    case unknown
}

extension DockUsageFormatting {
    /// Out-of-date figures say nothing. A limit that is used up already is drawn red in its own row, so it is not the
    /// next to run out; but then nothing is said to last either.
    static func limitOutlook(for snapshot: DockPanelSnapshot, now: Date) -> DockLimitOutlook {
        var first: (name: String, at: Date)?
        var hasForecast = false
        var hasGap = false
        for provider in snapshot.providers where !provider.isOutdated(now: now) {
            var windows = [DockUsageWindowKind.session, .weekly].compactMap { kind in
                provider.window(kind).map { ($0, self.limitName(kind, provider: provider, in: snapshot)) }
            }
            if let model = provider.modelWeek { windows.append((model.window, self.limitName(model))) }
            for (window, name) in windows {
                if window.shownPercent(showsUsed: false) <= 0 { hasGap = true }
                guard let pace = window.pace, let resetsAt = window.resetsAt, resetsAt > now else { continue }
                guard let runsOutAt = pace.runsOutAt else {
                    hasForecast = true
                    continue
                }
                // Already past: only the next refresh can say more.
                guard runsOutAt > now else {
                    hasGap = true
                    continue
                }
                if runsOutAt < first?.at ?? .distantFuture {
                    first = (DockUsageText.format("dock_usage_provider_limit", provider.name, name), runsOutAt)
                }
            }
        }
        if let first { return .runsOut(name: first.name, at: first.at) }
        return hasForecast && !hasGap ? .lasts : .unknown
    }
}

// MARK: - Words

extension DockAgentsFormatting {
    /// One unit, rounded down: "48m", "2h", "3d", with "<1m" for less. For a column one icon wide, which draws the
    /// unit small.
    static func briefDuration(_ interval: TimeInterval) -> (figure: String, unit: String) {
        let minutes = Int(max(0, interval) / 60)
        if minutes < 1 { return ("<1", "m") }
        if minutes < 60 { return ("\(minutes)", "m") }
        return minutes < 48 * 60 ? ("\(minutes / 60)", "h") : ("\(minutes / 60 / 24)", "d")
    }

    /// The figure drawn for "spent today", with a plus where it is a lower bound. Nil draws a dash.
    static func spentText(_ spent: DockSpentToday?, now: Date) -> String? {
        guard let spent, spent.isCurrent(at: now) else { return nil }
        return spent.isLowerBound ? spent.shortAmount + "+" : spent.shortAmount
    }

    /// What the hover text adds about the user's choice: the figure in words, and why there may be none.
    static func extraSentence(for agents: DockAgentsSummary, in snapshot: DockPanelSnapshot, now: Date) -> String? {
        guard !agents.pause.isPaused else { return nil }
        switch agents.extra {
        case .peaks:
            return nil
        case .finished:
            return agents.finishedCount > 0
                ? DockAgentsText.format("dock_agents_menu_finished", agents.finishedCount) : nil
        case .oldest:
            return agents.longestWorking.map {
                DockAgentsText.format("dock_agents_extra_oldest", self.attentionSentence(for: $0, now: now))
            }
        case .limit:
            switch DockUsageFormatting.limitOutlook(for: snapshot, now: now) {
            case let .runsOut(name, at):
                return DockAgentsText.format(
                    "dock_agents_extra_limit", name, DockUsageFormatting.wordCountdown(at.timeIntervalSince(now)))
            case .lasts:
                return DockUsageText.string("dock_usage_pace_all_last")
            case .unknown:
                return DockAgentsText.string("dock_agents_extra_limit_unknown")
            }
        case .spentToday:
            guard snapshot.tracksCosts else {
                return DockAgentsText.format(
                    "dock_agents_extra_spent_off", DockAgentsText.string("Track costs"))
            }
            guard let spent = snapshot.spentToday, spent.isCurrent(at: now) else {
                return DockAgentsText.string("dock_agents_extra_spent_unknown")
            }
            return DockAgentsText.format(
                spent.isLowerBound ? "dock_agents_extra_spent_partial" : "dock_agents_extra_spent", spent.amount)
        case .lastHour:
            return agents.lastHour.compactMap(\.self).max().map {
                DockAgentsText.format("dock_agents_extra_hour", $0)
            }
        case .dots:
            return agents.families.isEmpty ? nil : DockAgentsText.string("dock_agents_extra_dots")
        }
    }
}

// MARK: - Rows

extension DockAgentsSectionLayout {
    /// The second column's rows while nothing needs attention. A single one takes the height of both. A choice with
    /// nothing to show leaves its place to the peaks.
    static func calmSideRows(_ summary: DockAgentsSummary) -> [DockAgentsRow] {
        let peaks: [DockAgentsRow] = [.peak, .subagentPeak]
        return switch summary.extra {
        case .peaks: peaks
        case .finished: summary.finishedCount > 0 ? [.finished, .subagentPeak] : peaks
        case .oldest: summary.longestWorking == nil ? peaks : [.oldest, .subagentPeak]
        case .limit: [.limit, .subagentPeak]
        case .spentToday: [.spentToday, .subagentPeak]
        case .lastHour: [.lastHour]
        case .dots: summary.families.isEmpty ? peaks : [.dots]
        }
    }
}

extension DockAgentsRow {
    /// Whether the row is one of the agents' figures, which dim while Orca does not answer. Resume and Clear are
    /// controls, and the limit and today's cost do not come from Orca.
    var isOrcaReading: Bool {
        switch self {
        case .resume, .clear, .limit, .spentToday: false
        default: true
        }
    }
}

// MARK: - Dots

/// Where the dots go: each agent's row of subagents after its own dot, or one run of dots where that takes too much
/// height.
struct DockAgentDots: Equatable {
    enum Kind: Equatable {
        case agent
        /// An agent that is done, whose subagents still run.
        case doneAgent
        case subagent
    }

    struct Dot: Equatable {
        var rect: CGRect
        var kind: Kind
    }

    var dots: [Dot] = []
    /// The middle of the left end of "alone", for each agent without subagents that has room for it. `alone` in the
    /// initializer is the word's size.
    var alone: [CGPoint] = []

    init(families: [DockAgentFamily], in rect: CGRect, scale: CGFloat, alone: CGSize) {
        for size in [1, 0.85, 0.7, 0.55] as [CGFloat]
            where self.placeInRows(families, in: rect, pitch: 7.8 * scale * size, alone: alone)
        {
            return
        }
        for size in [0.7, 0.55, 0.45, 0.35] as [CGFloat]
            where self.placeInRun(families, in: rect, pitch: 7.8 * scale * size)
        {
            return
        }
    }

    private static func dot(_ kind: Kind, at center: CGPoint, pitch: CGFloat) -> Dot {
        let side = pitch * (kind == .subagent ? 0.6 : 0.88)
        return Dot(
            rect: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side), kind: kind)
    }

    private mutating func placeInRows(
        _ families: [DockAgentFamily],
        in rect: CGRect,
        pitch: CGFloat,
        alone: CGSize) -> Bool
    {
        let lead = pitch * 1.25
        let perLine = max(1, Int((rect.width - lead) / pitch))
        let gap = pitch * 0.35
        let lines = families.map { max(1, ($0.subagents + perLine - 1) / perLine) }
        let height = CGFloat(lines.reduce(0, +)) * pitch + gap * CGFloat(families.count - 1)
        guard height <= rect.height else { return false }
        var top = rect.midY + height / 2
        for (family, lines) in zip(families, lines) {
            let blockMidY = top - CGFloat(lines) * pitch / 2
            self.dots.append(Self.dot(
                family.isActive ? .agent : .doneAgent,
                at: CGPoint(x: rect.minX + pitch * 0.5, y: blockMidY),
                pitch: pitch))
            for index in 0..<family.subagents {
                self.dots.append(Self.dot(
                    .subagent,
                    at: CGPoint(
                        x: rect.minX + lead + (CGFloat(index % perLine) + 0.5) * pitch,
                        y: top - (CGFloat(index / perLine) + 0.5) * pitch),
                    pitch: pitch))
            }
            let wordX = rect.minX + lead + pitch * 0.1
            if family.subagents == 0, alone.height <= pitch, wordX + alone.width <= rect.maxX {
                self.alone.append(CGPoint(x: wordX, y: blockMidY))
            }
            top -= CGFloat(lines) * pitch + gap
        }
        return true
    }

    /// Fills lines from the top. What does not fit at the smallest size is left out; the counts beside it say how
    /// many there are.
    private mutating func placeInRun(_ families: [DockAgentFamily], in rect: CGRect, pitch: CGFloat) -> Bool {
        var dots: [Dot] = []
        var x = rect.minX
        var y = rect.maxY - pitch / 2
        var fits = true
        func place(_ kind: Kind) {
            if x + pitch > rect.maxX + 0.01 {
                x = rect.minX
                y -= pitch
            }
            guard y - pitch / 2 >= rect.minY - 0.01 else {
                fits = false
                return
            }
            dots.append(Self.dot(kind, at: CGPoint(x: x + pitch / 2, y: y), pitch: pitch))
            x += pitch
        }
        for family in families where fits {
            place(family.isActive ? .agent : .doneAgent)
            for _ in 0..<family.subagents where fits {
                place(.subagent)
            }
            x += pitch * 0.4
        }
        self.dots = dots
        return fits
    }
}

// MARK: - Drawing

extension DockUsageContentView {
    /// The colours of the chart and the dots, on a dark and on a light panel.
    static let subagentTint = NSColor.dockPair(
        dark: NSColor(srgbRed: 0.42, green: 0.72, blue: 0.76, alpha: 1),
        light: NSColor(srgbRed: 0.10, green: 0.44, blue: 0.50, alpha: 1))
    static let agentTint = NSColor.dockPair(
        dark: NSColor(srgbRed: 0.87, green: 0.53, blue: 0.41, alpha: 1),
        light: NSColor(srgbRed: 0.70, green: 0.31, blue: 0.18, alpha: 1))

    /// The word, figure, unit and colour of a row that shows the user's choice as a count row; nil for every other row.
    func extraFigure(_ row: DockAgentsRow, summary: DockAgentsSummary)
        -> (label: String, value: String?, unit: String, color: NSColor)?
    {
        let now = self.now()
        switch row {
        case .finished:
            let count = summary.finishedCount
            return (DockAgentsText.string("dock_agents_row_done"), count > 99 ? "99+" : "\(count)", "", .systemGreen)
        case .oldest:
            let age = summary.longestWorking?.since.map {
                DockAgentsFormatting.briefDuration(now.timeIntervalSince($0))
            }
            return (DockAgentsText.string("dock_agents_row_oldest"), age?.figure, age?.unit ?? "", .labelColor)
        case .limit:
            let left: (figure: String?, unit: String) = switch DockUsageFormatting
                .limitOutlook(for: self.snapshot, now: now)
            {
            case let .runsOut(_, at): DockAgentsFormatting.briefDuration(at.timeIntervalSince(now))
            case .lasts: ("✓", "")
            case .unknown: (nil, "")
            }
            return (DockAgentsText.string("dock_agents_row_lasts"), left.figure, left.unit, .labelColor)
        case .spentToday:
            return (
                DockAgentsText.string("dock_agents_row_today"),
                DockAgentsFormatting.spentText(self.snapshot.spentToday, now: now),
                "",
                .labelColor)
        default:
            return nil
        }
    }

    /// One bar for each five minutes, the present one in the label colour, over a base line. The tallest fills the
    /// height, but never fewer than four, so one lone agent does not look like a busy hour.
    func drawLastHour(_ bars: [Int?], in row: CGRect) {
        let area = self.agentsTextArea(for: row)
        let line = self.hairline
        let base = area.minY
        self.tertiaryTextColor.setFill()
        CGRect(x: area.minX, y: base, width: area.width, height: line).fill()
        guard !bars.isEmpty else { return }
        let top = CGFloat(max(4, bars.compactMap(\.self).max() ?? 0))
        let pitch = area.width / CGFloat(bars.count)
        let width = pitch * 0.74
        for (index, bar) in bars.enumerated() {
            guard let bar, bar > 0 else { continue }
            let rect = CGRect(
                x: area.minX + CGFloat(index) * pitch + (pitch - width) / 2,
                y: base + line,
                width: width,
                height: max(1, (area.height - line) * CGFloat(bar) / top))
            (index == bars.count - 1 ? NSColor.labelColor : Self.subagentTint).setFill()
            let radius = min(width, rect.height) * 0.3
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
    }

    func drawAgentDots(_ families: [DockAgentFamily], in row: CGRect) {
        let font = NSFont.systemFont(ofSize: 7.5 * self.metrics.scale, weight: .medium)
        let alone = self.agentsSmallText(
            DockAgentsText.string("dock_agents_row_alone"), color: self.secondaryTextColor, font: font)
        let layout = DockAgentDots(
            families: families,
            in: row.insetBy(dx: 0, dy: 1 * self.metrics.scale),
            scale: self.metrics.scale,
            alone: CGSize(width: alone.size().width, height: font.capHeight * 1.3))
        for dot in layout.dots {
            switch dot.kind {
            case .agent, .subagent:
                (dot.kind == .agent ? Self.agentTint : Self.subagentTint).setFill()
                NSBezierPath(ovalIn: dot.rect).fill()
            case .doneAgent:
                let path = NSBezierPath(ovalIn: dot.rect.insetBy(dx: 0.5, dy: 0.5))
                path.lineWidth = 1
                Self.agentTint.setStroke()
                path.stroke()
            }
        }
        for point in layout.alone {
            alone.draw(at: CGPoint(x: point.x, y: point.y - font.capHeight / 2 + font.descender))
        }
    }
}

extension NSColor {
    fileprivate static func dockPair(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }
}
