import AppKit

// The usage panel's AGENTS section: where it goes at each panel size, what each of its rows shows, and how it is
// drawn. Geometry lives in plain structs so drawing, click routing and hover previews agree, and tests can check it.
//
// Sizes, by panel length in Dock icons:
// - 4–6 icons: a full section about 1.5 icons wide beside SESSION and WEEKLY, with a header (title and pause glyph)
//   and two rows: counts, or up to two attention rows, or one attention row and "+N more need you".
// - 3 icons: a narrow section with the counts only and a needs-you dot.
// - 1–2 icons: a corner badge with the active count and a dot, or a pause symbol while paused.
// - 7 icons on a bottom Dock: the full section with a second column. "agents" and "subagents" on the left, each with
//   today's peak beside it, or what the user chose instead (see `DockAgentsExtra`); what needs attention, and Clear,
//   take their places. This is the first thing to go when the Dock is crowded (see
//   `DockPanelPlacementResolver.fittingTiles`).
// Dock icons under 34 pt leave no room for headers. There only 6 icons on a bottom Dock have the full section; shorter
// panels and side Docks have the narrow one, or the reset countdowns would go. In both the first row keeps the active
// count and the second says what needs attention: which agent (full section), or how many.
// Side Docks stack the section below WEEKLY. Workspace names are never drawn, only shown in hover previews.

// MARK: - Layout

/// How the AGENTS section appears at the panel's current size.
enum DockAgentsStyle: Equatable {
    case full
    case narrow
    case badge
}

/// Where the running subagents are drawn. At every other size they are in the hover text and the Agents menu.
enum DockAgentsSubagentsPlace: Equatable {
    case none
    /// In the second row, where today's peak goes otherwise: beside a lone provider, whose figure needs the width.
    case row
    /// In a column with the agents, with a second column for the peaks.
    case columns
}

/// Where the usage panel's parts go once the AGENTS section shares it.
struct DockUsageSectionLayout: Equatable {
    /// Panel length in Dock icons, recovered from its bounds.
    var tiles: Int
    /// One icon long: the S/W grid instead of two halves.
    var isCompact: Bool
    /// The session and weekly halves; nil for the compact grid.
    var session: CGRect?
    var weekly: CGRect?
    /// What the usage readout draws in: both halves, or the compact grid.
    var usage: CGRect
    var agentsStyle: DockAgentsStyle?
    var subagents = DockAgentsSubagentsPlace.none
    /// The full or narrow section.
    var agentsSection: CGRect?
    /// The part of the panel the section owns for clicks and hover previews, out to the panel's edges.
    var agentsRegion: CGRect?
    /// The corner badge, and the larger corner a click on it may land in.
    var badge: CGRect?
    var badgeHitRect: CGRect?
    /// The half whose header row the badge shares (two icons long); nil for the compact grid.
    var badgeHalf: DockUsageWindowKind?
    var separators: [CGRect]

    static let fullTiles = 4
    static let narrowTiles = 3
    /// The shortest panel with a full section where there is no room for headers.
    static let fullTilesWithoutHeader = 6
    /// The shortest panel with room for the subagents.
    static let subagentsTiles = DockPanelConfiguration.widthWithoutExtras + 1
    /// Below this icon size there is no room for header rows.
    static let headerMinimumTileSize: CGFloat = 34

    /// The panel length in Dock icons, inverting ``DockPanelMetrics/length(tiles:)``. A panel clipped by the
    /// screen rounds down.
    static func tiles(length: CGFloat, metrics: DockPanelMetrics) -> Int {
        let tiles = (length - metrics.barPadding * 2 + metrics.tileSpacing) / (metrics.tileSize + metrics.tileSpacing)
        return max(1, Int((tiles + 0.25).rounded(.down)))
    }

    static func headerHeight(metrics: DockPanelMetrics) -> CGFloat {
        (9 * metrics.scale).rounded(.up)
    }

    /// The section's length along the Dock.
    static func sectionExtent(
        style: DockAgentsStyle,
        subagents: DockAgentsSubagentsPlace = .none,
        metrics: DockPanelMetrics) -> CGFloat
    {
        // The second column takes the whole of the extra icon, so the usage bars are as long as without it.
        let extra = subagents == .columns ? metrics.tileSize + metrics.tileSpacing : 0
        return style == .full
            ? (1.5 * metrics.tileSize + metrics.tileSpacing + extra).rounded()
            : (0.85 * metrics.tileSize).rounded()
    }

    static func gap(metrics: DockPanelMetrics, edge: DockEdge) -> CGFloat {
        (edge.isHorizontal ? 12 : 10) * metrics.scale
    }

    init(
        bounds: CGRect,
        content: CGRect,
        metrics: DockPanelMetrics,
        edge: DockEdge,
        isCompact: Bool,
        showsAgents: Bool,
        keepsUsageWide: Bool = false,
        badgeWidth: CGFloat = 0,
        hairline: CGFloat = 0.5,
        notice: CGRect? = nil)
    {
        let scale = metrics.scale
        let horizontal = edge.isHorizontal
        let gap = Self.gap(metrics: metrics, edge: edge)
        let headerHeight = Self.headerHeight(metrics: metrics)
        let tiles = Self.tiles(length: horizontal ? bounds.width : bounds.height, metrics: metrics)
        self.tiles = tiles
        self.isCompact = isCompact
        self.separators = []

        var style: DockAgentsStyle?
        if showsAgents {
            if isCompact || tiles < Self.narrowTiles {
                style = .badge
            } else if metrics.tileSize >= Self.headerMinimumTileSize {
                style = tiles >= Self.fullTiles ? .full : .narrow
            } else {
                let isFull = tiles >= Self.subagentsTiles || (tiles >= Self.fullTilesWithoutHeader && !keepsUsageWide)
                style = horizontal && isFull ? .full : .narrow
            }
            if horizontal, tiles >= Self.subagentsTiles {
                self.subagents = keepsUsageWide ? .row : .columns
            }
        }
        self.agentsStyle = style

        // The section takes a fixed share along the Dock; usage keeps the rest.
        var usage = content
        if let style, style != .badge {
            let extent = Self.sectionExtent(style: style, subagents: self.subagents, metrics: metrics)
            let section: CGRect
            let region: CGRect
            if horizontal {
                section = CGRect(x: content.maxX - extent, y: content.minY, width: extent, height: content.height)
                usage.size.width = max(0, content.width - extent - gap)
                region = CGRect(
                    x: usage.maxX + gap / 2,
                    y: bounds.minY,
                    width: bounds.maxX - usage.maxX - gap / 2,
                    height: bounds.height)
            } else {
                section = CGRect(x: content.minX, y: content.minY, width: content.width, height: extent)
                usage = CGRect(
                    x: content.minX,
                    y: section.maxY + gap,
                    width: content.width,
                    height: max(0, content.maxY - section.maxY - gap))
                region = CGRect(
                    x: bounds.minX,
                    y: bounds.minY,
                    width: bounds.width,
                    height: section.maxY + gap / 2 - bounds.minY)
            }
            self.agentsSection = section
            self.agentsRegion = region
            // On a side Dock the section is the lower of the two.
            self.separators.append(Self.separator(
                between: horizontal ? usage : section,
                and: horizontal ? section : usage,
                gap: gap,
                horizontal: horizontal,
                hairline: hairline))
        }
        self.usage = usage

        if isCompact {
            self.session = nil
            self.weekly = nil
        } else if horizontal {
            let width = (usage.width - gap) / 2
            let session = CGRect(x: usage.minX, y: usage.minY, width: width, height: usage.height)
            let weekly = CGRect(x: usage.maxX - width, y: usage.minY, width: width, height: usage.height)
            self.session = session
            self.weekly = weekly
            self.separators.insert(
                Self.separator(between: session, and: weekly, gap: gap, horizontal: true, hairline: hairline), at: 0)
        } else {
            // Side Docks stack the halves: session on top, weekly below.
            let height = (usage.height - gap) / 2
            let session = CGRect(x: usage.minX, y: usage.maxY - height, width: usage.width, height: height)
            let weekly = CGRect(x: usage.minX, y: usage.minY, width: usage.width, height: height)
            self.session = session
            self.weekly = weekly
            self.separators.insert(
                Self.separator(between: weekly, and: session, gap: gap, horizontal: false, hairline: hairline), at: 0)
        }

        if style == .badge {
            let width = max(badgeWidth, headerHeight)
            let top = content.maxY
            let badge: CGRect
            let hit: CGRect
            if isCompact {
                // The one-icon grid's header row is empty above the provider icons: the badge sits there.
                badge = CGRect(x: content.minX, y: top - headerHeight, width: width, height: headerHeight)
                let hitWidth = max(badge.maxX + 4 * scale - bounds.minX, bounds.width * 0.4)
                hit = CGRect(
                    x: bounds.minX,
                    y: badge.minY - 2 * scale,
                    width: hitWidth,
                    height: bounds.maxY - badge.minY + 2 * scale)
                self.badgeHalf = nil
            } else {
                // Two icons: the top-right corner, in the header row of the weekly half (session on a side Dock),
                // or just left of the Accessibility notice while that holds the corner.
                let corner = CGRect(x: content.maxX - width, y: top - headerHeight, width: width, height: headerHeight)
                let maxX = notice.map { $0.intersects(corner) ? $0.minX - 2 * scale : corner.maxX } ?? corner.maxX
                badge = corner.offsetBy(dx: maxX - corner.maxX, dy: 0)
                let hitMinX = min(badge.minX - 4 * scale, bounds.maxX - bounds.width * 0.3)
                hit = CGRect(
                    x: hitMinX,
                    y: badge.minY - 2 * scale,
                    width: bounds.maxX - hitMinX,
                    height: bounds.maxY - badge.minY + 2 * scale)
                self.badgeHalf = horizontal ? .weekly : .session
            }
            self.badge = badge
            self.badgeHitRect = hit
        }
    }

    private static func separator(
        between first: CGRect,
        and second: CGRect,
        gap: CGFloat,
        horizontal: Bool,
        hairline: CGFloat) -> CGRect
    {
        if horizontal {
            let height = first.height * 0.72
            let x = first.maxX + gap / 2
            return CGRect(x: x - hairline / 2, y: first.midY - height / 2, width: hairline, height: height)
        }
        let width = first.width * 0.72
        let y = first.maxY + gap / 2
        return CGRect(x: first.midX - width / 2, y: y - hairline / 2, width: width, height: hairline)
    }
}

/// What the PAUSED header holds: its title, whether the pause symbol leads it, and the time beside it.
struct DockAgentsPausedHeader: Equatable {
    var title: String
    var showsSymbol: Bool
    var time: String?
}

/// What one of the section's rows shows.
enum DockAgentsRow: Equatable {
    /// "active" and the active count.
    case active
    /// "peak today" and today's peak.
    case peak
    /// "subagents" and how many run now.
    case subagents
    /// Today's peak of subagents.
    case subagentPeak
    /// The user's choice for the second column, in the agents' peak's place (`DockAgentsExtra`).
    case finished, oldest, limit, spentToday
    /// A choice that takes the whole second column.
    case lastHour, dots
    /// An attention item, by its index in ``DockAgentsSummary/attention``.
    case attention(Int)
    /// "+N more need you", for the attention items past the rows.
    case more(Int)
    /// How many agents need the user, or failed or stopped when none does. The one attention row where there is no
    /// room for several.
    case attentionCount(Int)
    /// While paused: how many agents are paused.
    case frozen
    /// While paused, on a side Dock whose header has no room for it: how long, or how long is left.
    case pauseTime
    /// While paused, and after a pause that went wrong: the Resume control.
    case resume
    /// The Clear control, where the header has no room for it.
    case clear
}

/// The inside of a full or narrow AGENTS section.
struct DockAgentsSectionLayout: Equatable {
    var header: CGRect?
    var rows: [CGRect]
    var rowContents: [DockAgentsRow]
    /// The second column's rows, beside the counts of agents and subagents; empty without one.
    var sideRows: [CGRect] = []
    var sideRowContents: [DockAgentsRow] = []
    /// The pause glyph in the header, and where a click on it may land.
    var glyph: CGRect?
    var glyphHitRect: CGRect?
    /// The Resume control, and where a click on it may land.
    var resume: CGRect?
    var resumeHitRect: CGRect?
    /// The Clear control, in the header or the first row, and where a click on it may land. See `addingClear`.
    var clear: CGRect?
    var clearHitRect: CGRect?
    /// The size of its word; nil where no word fits and a cross stands in.
    var clearFontSize: CGFloat?
    /// The attention items counted beside it, in the first row, because they have no row of their own.
    var clearHiddenCount = 0
    /// The size of the active count beside it, in the first row of a full section without a header.
    var clearActiveFontSize: CGFloat?

    /// Two rows beside the halves; three on a side Dock, which has height to spare but no width for counts in
    /// the header. A narrow side section takes the third row only while paused, for the time.
    static func rowCount(style: DockAgentsStyle, edge: DockEdge, pause: AgentPauseState) -> Int {
        guard !edge.isHorizontal else { return 2 }
        return style == .full || pause.isPaused ? 3 : 2
    }

    /// The attention items shown as rows and the "+N" count, for `capacity` rows.
    static func attentionRows(count: Int, capacity: Int) -> [DockAgentsRow] {
        guard count > 0, capacity > 0 else { return [] }
        if count <= capacity {
            return (0..<count).map { .attention($0) }
        }
        return (0..<(capacity - 1)).map { .attention($0) } + [.more(count - capacity + 1)]
    }

    /// The agents a single attention row speaks for: those waiting for the user, or else every one that ended badly.
    static func mostUrgent(_ summary: DockAgentsSummary) -> [OrcaAgent] {
        let waiting = summary.attention.filter(\.state.needsUser)
        return waiting.isEmpty ? summary.attention : waiting
    }

    /// One row for everything that needs attention: the agent's name and state when a full section has a single one
    /// to show, otherwise how many there are.
    static func singleAttentionRow(style: DockAgentsStyle, summary: DockAgentsSummary) -> DockAgentsRow {
        let count = self.mostUrgent(summary).count
        return style == .full && count == 1 ? .attention(0) : .attentionCount(count)
    }

    /// Whether the summary's attention list is current enough to draw: hidden while Orca cannot be read.
    static func showsAttention(_ summary: DockAgentsSummary) -> Bool {
        (summary.status == .ready || summary.status == .unreachable) && !summary.attention.isEmpty
    }

    /// Whether there may be agents to pause: Orca answered, or stopped answering while its last count stands.
    static func mayHaveAgents(_ summary: DockAgentsSummary) -> Bool {
        switch summary.status {
        case .ready: true
        case .unreachable: summary.isCountKnown
        case .notRunning, .formatChanged, .notInstalled: false
        }
    }

    /// Whether the header shows the pause glyph: agents run, and there may be some to pause. A pause that is
    /// under way or went wrong has its Resume control instead.
    static func showsGlyph(_ summary: DockAgentsSummary) -> Bool {
        summary.pause == .running && self.mayHaveAgents(summary)
    }

    init(
        section: CGRect,
        region: CGRect,
        style: DockAgentsStyle,
        summary: DockAgentsSummary,
        bounds: CGRect,
        metrics: DockPanelMetrics,
        edge: DockEdge,
        subagents: DockAgentsSubagentsPlace = .none,
        notice: CGRect? = nil)
    {
        let scale = metrics.scale
        let showsHeader = metrics.tileSize >= DockUsageSectionLayout.headerMinimumTileSize
        let headerHeight = DockUsageSectionLayout.headerHeight(metrics: metrics)

        var rowsArea = section
        if showsHeader {
            let header = DockUsageContentView.clearing(
                notice,
                from: CGRect(
                    x: section.minX, y: section.maxY - headerHeight, width: section.width, height: headerHeight),
                scale: scale)
            self.header = header
            rowsArea.size.height -= headerHeight + 3 * scale
        }
        let rowGap = 2 * scale
        let rowCount = Self.rowCount(style: style, edge: edge, pause: summary.pause)
        let rowHeight = max(0, (rowsArea.height - rowGap * CGFloat(rowCount - 1)) / CGFloat(rowCount))
        self.rows = (0..<rowCount).map { index in
            CGRect(
                x: rowsArea.minX,
                y: rowsArea.maxY - CGFloat(index + 1) * rowHeight - CGFloat(index) * rowGap,
                width: rowsArea.width,
                height: rowHeight)
        }

        var failed = false
        if case .failed = summary.pause { failed = true }
        // Without an answer from Orca there is nothing to say about subagents; while paused, or after a pause that went
        // wrong, Resume and what it is about have the whole section.
        let countsSubagents = subagents != .none && !summary.pause.isPaused && !failed
            && (summary.status == .ready || summary.status == .unreachable)
        if countsSubagents, subagents == .columns {
            self.rowContents = [.active, .subagents]
            self.splitColumns(metrics: metrics)
            self.sideRowContents = Self.showsAttention(summary)
                ? [Self.singleAttentionRow(style: style, summary: summary), .subagentPeak]
                : Self.calmSideRows(summary)
            if self.sideRowContents.count == 1, let first = self.sideRows.first {
                self.sideRows = [self.sideRows.reduce(first) { $0.union($1) }]
            }
        } else if summary.pause.isPaused {
            self.rowContents = rowCount == 3 ? [.frozen, .pauseTime, .resume] : [.frozen, .resume]
        } else if failed {
            // Agents may still be frozen: the way out takes the last row, and the active count keeps the first.
            self.rowContents = rowCount == 3 ? [.active, .peak, .resume] : [.active, .resume]
        } else if Self.showsAttention(summary), style == .full || !showsHeader {
            if !showsHeader {
                // No header to take over the active count, so it keeps its row and the peak gives way.
                self.rowContents = [.active, Self.singleAttentionRow(style: style, summary: summary)]
            } else if rowCount == 3 {
                // The active count keeps the first row; the peak stays while there is room for it.
                let attention = Self.attentionRows(count: summary.attention.count, capacity: 2)
                self.rowContents = attention.count == 1 ? [.active, .peak] + attention : [.active] + attention
            } else {
                // The header takes over the counts the rows give up.
                let attention = Self.attentionRows(count: summary.attention.count, capacity: rowCount)
                self.rowContents = attention.count == 1 ? [.active] + attention : attention
            }
        } else {
            self.rowContents = [.active, countsSubagents ? .subagents : .peak]
        }

        // Narrow sections have no pause glyph; the Agents menu and the accessibility actions still pause.
        if style == .full, let header = self.header, Self.showsGlyph(summary) {
            let side = (9 * scale).rounded()
            let font = NSFont.systemFont(ofSize: 7.5 * scale, weight: .semibold)
            // Centred on the title's capitals.
            let midY = header.minY - font.descender + font.capHeight / 2
            self.glyph = CGRect(x: header.maxX - side, y: midY - side / 2, width: side, height: side)
            let top = edge.isHorizontal ? bounds.maxY : header.maxY + 1.5 * scale
            let minX = header.maxX - (5.2 * scale).rounded() - 6 * scale
            self.glyphHitRect = CGRect(
                x: minX,
                y: header.minY - 1.5 * scale,
                width: region.maxX - minX,
                height: top - header.minY + 1.5 * scale)
        }

        if self.rowContents.last == .resume, let row = self.rows.last {
            let height = min(row.height, (13 * scale).rounded())
            let resume = CGRect(x: row.minX, y: row.midY - height / 2, width: row.width, height: height)
            self.resume = resume
            let top = row.maxY + rowGap / 2
            self.resumeHitRect = CGRect(
                x: region.minX,
                y: bounds.minY,
                width: region.width,
                height: top - bounds.minY)
        }
    }
}

extension DockAgentsSectionLayout {
    /// Every row with what it shows, both columns.
    var allRows: [(rect: CGRect, content: DockAgentsRow)] {
        zip(self.rows + self.sideRows, self.rowContents + self.sideRowContents).map { ($0, $1) }
    }

    /// Gives the last icon's width of each row to a second column.
    private mutating func splitColumns(metrics: DockPanelMetrics) {
        // Wide enough that a count is not read with the word in the next column.
        let gap = 9.5 * metrics.scale
        let width = metrics.tileSize
        self.sideRows = self.rows.map { row in
            CGRect(x: row.maxX - width, y: row.minY, width: width, height: row.height)
        }
        self.rows = self.rows.map { row in
            CGRect(x: row.minX, y: row.minY, width: row.width - width - gap, height: row.height)
        }
    }
}

// MARK: - Drawing

extension DockUsageContentView {
    var agentsLabelFont: NSFont {
        NSFont.systemFont(ofSize: 8.5 * self.metrics.scale, weight: .medium)
    }

    var agentsWordFont: NSFont {
        NSFont.systemFont(ofSize: 8.5 * self.metrics.scale, weight: .semibold)
    }

    var agentsBadgeFont: NSFont {
        Self.roundedDigitFont(ofSize: 8 * self.metrics.scale, weight: .bold)
    }

    /// The colour of an attention item's dot and word.
    static func attentionColor(for state: OrcaAgentState) -> NSColor {
        switch state {
        case .needsApproval, .needsAnswer: .systemOrange
        case .failed: .systemRed
        case .stopped: .tertiaryLabelColor
        case .working, .monitoring, .finished, .unknown: .secondaryLabelColor
        }
    }

    /// The most urgent attention colour, for the narrow section's and the badge's dot.
    static func urgentColor(for summary: DockAgentsSummary) -> NSColor? {
        guard DockAgentsSectionLayout.showsAttention(summary), let first = summary.attention.first else { return nil }
        return self.attentionColor(for: first.state)
    }

    /// The urgent dot as drawn: white while the panel's own colour already says how urgent it is.
    func drawnUrgentColor(for summary: DockAgentsSummary) -> NSColor? {
        guard let color = Self.urgentColor(for: summary) else { return nil }
        return self.neutralAttentionAccents ? .labelColor : color
    }

    func drawAgentsSection(_ layout: DockUsageSectionLayout, summary: DockAgentsSummary, now: Date) {
        guard let style = layout.agentsStyle else { return }
        if style == .badge {
            if let badge = layout.badge {
                self.drawAgentsBadge(in: badge, summary: summary, now: now)
            }
            return
        }
        guard let inner = self.agentsSectionLayout(in: layout) else { return }
        if let header = inner.header {
            self.drawAgentsHeader(in: header, inner: inner, style: style, summary: summary, now: now)
        }

        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        // Each column has its own size: a long word in one must not shrink the other.
        let level = self.sharedCountRowLevel(
            rows: inner.rows, contents: inner.rowContents, inner: inner, style: style, summary: summary)
        let sideLevel = self.sharedCountRowLevel(
            rows: inner.sideRows, contents: inner.sideRowContents, inner: inner, style: style, summary: summary)
        for (index, (row, content)) in inner.allRows.enumerated() {
            let level = index < inner.rows.count ? level : sideLevel
            context.saveGState()
            defer { context.restoreGState() }
            if summary.isDimmed, content.isOrcaReading {
                // The same dimming as a provider row whose figures are out of date. Resume and Clear are controls, not
                // readings, so they stay as they are.
                context.setAlpha(self.dimmedAlpha)
            }
            switch content {
            case .active:
                self.drawActiveRow(in: row, of: inner, style: style, summary: summary, minimumLevel: level)
            case .attentionCount:
                self.drawAttentionCountRow(summary, in: row, minimumLevel: level)
            case .subagents, .peak, .subagentPeak, .finished, .oldest, .limit, .spentToday, .lastHour, .dots:
                // Beside another column there is no room for "peak today".
                let style = inner.sideRows.isEmpty ? style : .narrow
                self.drawFigureRow(content, in: row, style: style, summary: summary, minimumLevel: level)
            case let .attention(index):
                guard summary.attention.indices.contains(index) else { continue }
                self.drawAttentionRow(summary.attention[index], in: row)
            case let .more(count):
                self.drawMoreRow(count: count, hidden: Array(summary.attention.suffix(count)), in: row)
            case .frozen:
                // The row takes the time when neither the header nor a row of its own holds it.
                let showsTime = !inner.rowContents.contains(.pauseTime) && inner.header.map {
                    self.pausedHeader(summary, style: style, hasTimeRow: false, width: $0.width, now: now).time == nil
                } ?? true
                self.drawFrozenRow(
                    in: row, showsTime: showsTime, hasHeader: inner.header != nil, summary: summary, now: now)
            case .pauseTime:
                self.drawPauseTimeRow(in: row, summary: summary, now: now)
            case .clear:
                self.drawClearRow(inner, summary: summary)
            case .resume:
                if let resume = inner.resume {
                    self.drawResumeControl(
                        in: resume,
                        summary: summary,
                        now: now,
                        isHovered: self.hoveredAgentsTarget == .resumeButton)
                }
            }
        }
    }

    /// A row with a figure other than the active count, or with the chart or the dots.
    private func drawFigureRow(
        _ content: DockAgentsRow,
        in row: CGRect,
        style: DockAgentsStyle,
        summary: DockAgentsSummary,
        minimumLevel: Int)
    {
        switch content {
        case .subagents:
            self.drawAgentsCountRow(
                in: row,
                labels: [DockAgentsText.string("dock_agents_row_subagents")],
                value: self.agentsCountText(summary.subagentCount, summary: summary),
                color: .labelColor,
                dot: nil,
                minimumLevel: minimumLevel)
        case .peak, .subagentPeak:
            self.drawAgentsCountRow(
                in: row,
                labels: self.peakRowLabels(style: style),
                value: content == .peak ? self.peakRowValue(summary) : "\(summary.subagentPeakToday)",
                color: self.secondaryTextColor,
                dot: nil,
                minimumLevel: minimumLevel)
        case .lastHour:
            self.drawLastHour(summary.lastHour, in: row)
        case .dots:
            self.drawAgentDots(summary.families, in: row)
        default:
            guard let figure = self.extraFigure(content, summary: summary) else { return }
            self.drawAgentsCountRow(
                in: row,
                labels: [figure.label],
                value: figure.value,
                unit: figure.unit,
                color: figure.color,
                dot: nil,
                minimumLevel: minimumLevel)
        }
    }

    private func drawActiveRow(
        in row: CGRect,
        of inner: DockAgentsSectionLayout,
        style: DockAgentsStyle,
        summary: DockAgentsSummary,
        minimumLevel: Int)
    {
        // Not a missing figure: a full section has the room to say why there is none.
        if style == .full, summary.status == .notRunning, self.drawOrcaClosedRow(in: row) { return }
        if self.drawActiveBelowClear(in: row, of: inner, style: style, summary: summary) { return }
        if inner.header == nil, case .failed = summary.pause {
            self.drawPauseProblemRow(in: row, summary: summary)
            return
        }
        self.drawAgentsCountRow(
            in: row,
            labels: [self.activeRowLabel(of: inner)],
            value: self.agentsCountText(summary.activeCount, summary: summary),
            color: .labelColor,
            dot: self.activeRowDot(of: inner, style: style, summary: summary),
            minimumLevel: minimumLevel)
    }

    /// "active", or "agents" above "subagents".
    private func activeRowLabel(of inner: DockAgentsSectionLayout) -> String {
        DockAgentsText.string(
            inner.rowContents.contains(.subagents) ? "dock_agents_row_agents_frozen" : "dock_agents_row_active")
    }

    /// The attention dot beside the active count, in a narrow section with a header. Without one a row of its own says
    /// how many need attention.
    private func activeRowDot(
        of inner: DockAgentsSectionLayout,
        style: DockAgentsStyle,
        summary: DockAgentsSummary) -> NSColor?
    {
        style == .narrow && inner.header != nil ? self.drawnUrgentColor(for: summary) : nil
    }

    private func peakRowLabels(style: DockAgentsStyle) -> [String] {
        ((style == .narrow ? [] : ["dock_agents_row_peak_today"]) + ["dock_agents_row_peak"])
            .map(DockAgentsText.string)
    }

    private func peakRowValue(_ summary: DockAgentsSummary) -> String? {
        summary.status == .formatChanged && summary.peakToday == 0 ? nil : "\(summary.peakToday)"
    }

    /// A column's count rows take one size, the smaller of what each needs for its label.
    private func sharedCountRowLevel(
        rows: [CGRect],
        contents: [DockAgentsRow],
        inner: DockAgentsSectionLayout,
        style: DockAgentsStyle,
        summary: DockAgentsSummary) -> Int
    {
        zip(rows, contents).compactMap { row, content in
            switch content {
            case .active:
                self.countRowFit(
                    labels: [self.activeRowLabel(of: inner)],
                    value: self.agentsCountText(summary.activeCount, summary: summary),
                    dot: self.activeRowDot(of: inner, style: style, summary: summary) == nil ? .none : .besideNumber,
                    in: row)?.level
            case .attentionCount:
                self.countRowFit(
                    labels: [self.attentionCountLabel(summary)],
                    value: self.attentionCountValue(summary),
                    dot: .leading,
                    in: row,
                    weight: self.attentionLabelWeight)?.level
            case .subagents:
                self.countRowFit(
                    labels: [DockAgentsText.string("dock_agents_row_subagents")],
                    value: self.agentsCountText(summary.subagentCount, summary: summary),
                    in: row)?.level
            case .peak, .subagentPeak:
                self.countRowFit(
                    labels: self.peakRowLabels(style: inner.sideRows.isEmpty ? style : .narrow),
                    value: content == .peak ? self.peakRowValue(summary) : "\(summary.subagentPeakToday)",
                    in: row)?.level
            case .finished, .oldest, .limit, .spentToday:
                self.extraFigure(content, summary: summary).flatMap {
                    self.countRowFit(labels: [$0.label], value: $0.value, unit: $0.unit, in: row)?.level
                }
            default:
                nil
            }
        }.max() ?? 0
    }

    /// The active count as drawn: a dash while Orca cannot be read.
    func agentsCountText(_ count: Int, summary: DockAgentsSummary) -> String? {
        guard summary.isCountKnown else { return nil }
        switch summary.status {
        case .notRunning, .formatChanged, .notInstalled: return nil
        case .ready, .unreachable: return count > 99 ? "99+" : "\(count)"
        }
    }

    // MARK: Header

    private func drawAgentsHeader(
        in header: CGRect,
        inner: DockAgentsSectionLayout,
        style: DockAgentsStyle,
        summary: DockAgentsSummary,
        now: Date)
    {
        let scale = self.metrics.scale
        let origin = CGPoint(x: header.minX, y: header.minY)
        let trailing = ((inner.isClearInHeader ? inner.clear : nil) ?? inner.glyph)
            .map { $0.minX - 3 * scale } ?? header.maxX

        if let glyph = inner.glyph {
            self.drawHeaderGlyph(in: glyph, isHovered: self.hoveredAgentsTarget == .pauseButton)
        }

        if inner.isClearInHeader {
            self.drawClearControl(inner)
        }

        if case .paused = summary.pause {
            self.drawPausedHeader(in: header, inner: inner, style: style, summary: summary, now: now)
            return
        }

        if case .failed = summary.pause {
            // In words, so a pause that may have left agents frozen cannot pass for a normal section.
            let keys = style == .full ? ["dock_agents_header_pause_problem", "dock_agents_header_problem"]
                : ["dock_agents_header_problem"]
            var titles = keys.map { self.headerText(DockAgentsText.string($0), color: .systemRed) }
            // A size smaller before it would be cut off, on a small narrow section.
            titles.append(self.usageHeaderText(
                DockAgentsText.string("dock_agents_header_problem"), style: .small, color: .systemRed))
            if let title = titles.first(where: { $0.size().width <= header.width }) ?? titles.last {
                self.drawClipped(title, at: origin, maxX: header.maxX)
            }
            return
        }

        let title: String
        var showsCounts = false
        switch summary.pause {
        case .pausing:
            title = DockAgentsText.string("dock_agents_header_pausing")
        case .resuming:
            title = DockAgentsText.string("dock_agents_header_resuming")
        case .running, .failed, .paused:
            title = self.sectionWord("dock_agents_header")
            showsCounts = true
        }
        let titleText = self.headerText(title)
        self.drawClipped(titleText, at: origin, maxX: trailing)

        // With attention rows in its place, the header carries the active count the rows gave up. The peak stays in
        // the hover preview and the Agents menu.
        guard style == .full, showsCounts, !inner.rowContents.contains(.active) else { return }
        let room = trailing - header.minX - titleText.size().width - 2.5 * scale
        // A size smaller before it is dropped, for a small Dock or a long word.
        guard let count = [1, 0.9, 0.82].lazy.map({ self.headerActiveText(summary, fontScale: $0) })
            .first(where: { $0.size().width <= room })
        else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if summary.isDimmed {
            NSGraphicsContext.current?.cgContext.setAlpha(self.dimmedAlpha)
        }
        count.draw(at: CGPoint(x: trailing - count.size().width, y: header.minY))
    }

    /// What the PAUSED header holds at one width. A deliberate pause is not a warning: it is drawn in the secondary
    /// colour, and turns orange only once the reminder is due.
    func pausedHeader(
        _ summary: DockAgentsSummary,
        style: DockAgentsStyle,
        hasTimeRow: Bool,
        width: CGFloat,
        now: Date) -> DockAgentsPausedHeader
    {
        let reminder = DockAgentsFormatting.isPauseReminderDue(summary.pause, now: now)
        let paused = DockAgentsText.string("dock_agents_header_paused")
        let stillPaused = DockAgentsText.string("dock_agents_header_still_paused")
        let titles = reminder ? [stillPaused, paused] : [paused]
        // Only a full section has room for the time beside the title; a narrow one leaves it to the first row, which
        // carries the pause symbol too. A time left is never cut to a bare duration, which would read as elapsed.
        let full = style == .full
        let time = full && !hasTimeRow ? DockAgentsFormatting.pauseTime(summary.pause, now: now)?.full : nil
        // In order of preference; the last always draws, clipped if it must be.
        var candidates: [DockAgentsPausedHeader] = []
        if let time {
            for title in titles {
                candidates.append(DockAgentsPausedHeader(title: title, showsSymbol: true, time: time))
                candidates.append(DockAgentsPausedHeader(title: title, showsSymbol: false, time: time))
            }
        }
        for title in titles {
            if full {
                candidates.append(DockAgentsPausedHeader(title: title, showsSymbol: true, time: nil))
            }
            candidates.append(DockAgentsPausedHeader(title: title, showsSymbol: false, time: nil))
        }
        return candidates.first { self.width(of: $0, reminder: reminder) <= width }
            ?? DockAgentsPausedHeader(title: paused, showsSymbol: false, time: nil)
    }

    private func width(of header: DockAgentsPausedHeader, reminder: Bool) -> CGFloat {
        let scale = self.metrics.scale
        var width = self.headerText(header.title).size().width
        if header.showsSymbol, let symbol = self.headerPauseSymbol {
            width += symbol.size.width + 3 * scale
        }
        if let time = header.time {
            width += self.agentsSmallText(time, color: .labelColor, font: self.headerDigitFont).size().width
                + 4 * scale
        }
        return width
    }

    private var headerPauseSymbol: NSImage? {
        self.agentsSymbol("pause.fill", pointSize: 6.5 * self.metrics.scale, weight: .bold)
    }

    private func drawPausedHeader(
        in header: CGRect,
        inner: DockAgentsSectionLayout,
        style: DockAgentsStyle,
        summary: DockAgentsSummary,
        now: Date)
    {
        let scale = self.metrics.scale
        let content = self.pausedHeader(
            summary,
            style: style,
            hasTimeRow: inner.rowContents.contains(.pauseTime),
            width: header.width,
            now: now)
        let reminder = DockAgentsFormatting.isPauseReminderDue(summary.pause, now: now)
        let color: NSColor = reminder ? .systemOrange : self.secondaryTextColor
        var x = header.minX
        if content.showsSymbol, let symbol = self.headerPauseSymbol {
            // Centred on the title's capitals.
            let midY = header.minY - self.headerFont.descender + self.headerFont.capHeight / 2
            self.drawAgentsSymbol(
                symbol,
                in: CGRect(origin: CGPoint(x: x, y: midY - symbol.size.height / 2), size: symbol.size),
                color: color)
            x += symbol.size.width + 3 * scale
        }
        var maxX = header.maxX
        if let time = content.time {
            let text = self.agentsSmallText(time, color: color, font: self.headerDigitFont)
            text.draw(at: CGPoint(x: header.maxX - text.size().width, y: header.minY))
            maxX -= text.size().width + 4 * scale
        }
        self.drawClipped(self.headerText(content.title, color: color), at: CGPoint(x: x, y: header.minY), maxX: maxX)
    }

    private var headerDigitFont: NSFont {
        Self.roundedDigitFont(ofSize: 7.5 * self.metrics.scale, weight: .semibold)
    }

    /// "7 active" for the header: the count bold in the label colour, the word secondary.
    func headerActiveText(_ summary: DockAgentsSummary, fontScale: CGFloat = 1) -> NSAttributedString {
        let count = self.agentsCountText(summary.activeCount, summary: summary) ?? "–"
        let size = 7.5 * self.metrics.scale * fontScale
        let phrase = DockAgentsText.format("dock_agents_header_active_count", count)
        let text = NSMutableAttributedString(string: phrase, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: .medium),
            .foregroundColor: self.secondaryTextColor,
        ])
        let range = (phrase as NSString).range(of: count)
        if range.location != NSNotFound {
            text.addAttributes([
                .font: Self.roundedDigitFont(ofSize: size * 1.1, weight: .bold),
                .foregroundColor: NSColor.labelColor,
            ], range: range)
        }
        return text
    }

    /// The pause control: the system's pause-in-a-circle, so it reads as a button and not as a numeral.
    private func drawHeaderGlyph(in glyph: CGRect, isHovered: Bool) {
        let scale = self.metrics.scale
        if isHovered {
            let wash = glyph.insetBy(dx: -3 * scale, dy: -2.5 * scale)
            NSColor.labelColor.withAlphaComponent(0.14).setFill()
            NSBezierPath(roundedRect: wash, xRadius: 2.5 * scale, yRadius: 2.5 * scale).fill()
        }
        guard let symbol = self.agentsSymbol("pause.circle", pointSize: glyph.height, weight: .semibold)
        else { return }
        self.drawAgentsSymbol(symbol, in: glyph, color: isHovered ? .labelColor : self.secondaryTextColor)
    }

    func agentsSymbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight))
    }

    /// Draws a template symbol in `color`, as large as fits `rect` in its own proportions, centred.
    func drawAgentsSymbol(_ symbol: NSImage, in rect: CGRect, color: NSColor) {
        guard symbol.size.width > 0, symbol.size.height > 0,
              let context = NSGraphicsContext.current?.cgContext
        else { return }
        let fit = min(rect.width / symbol.size.width, rect.height / symbol.size.height)
        let size = CGSize(width: symbol.size.width * fit, height: symbol.size.height * fit)
        let target = CGRect(
            x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
        // Tint the template inside its own layer so the fill only lands on the symbol's pixels.
        context.saveGState()
        context.beginTransparencyLayer(in: target, auxiliaryInfo: nil)
        symbol.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1)
        color.setFill()
        target.fill(using: .sourceAtop)
        context.endTransparencyLayer()
        context.restoreGState()
    }

    func drawPauseBars(in rect: CGRect, color: NSColor) {
        let bar = rect.width * 0.36
        let radius = min(bar / 2, 0.8 * self.metrics.scale)
        color.setFill()
        for x in [rect.minX, rect.maxX - bar] {
            NSBezierPath(
                roundedRect: CGRect(x: x, y: rect.minY, width: bar, height: rect.height),
                xRadius: radius,
                yRadius: radius).fill()
        }
    }

    // MARK: Rows

    /// A label on the left and a number on the right, centred like a provider row's number.
    private func drawAgentsCountRow(
        in row: CGRect,
        labels: [String],
        value: String?,
        unit: String = "",
        color: NSColor,
        labelColor: NSColor? = nil,
        labelWeight: NSFont.Weight = .medium,
        dot: NSColor?,
        dotLeads: Bool = false,
        minimumLevel: Int = 0)
    {
        let scale = self.metrics.scale
        let textArea = self.agentsTextArea(for: row)
        let fit = self.countRowFit(
            labels: labels,
            value: value,
            unit: unit,
            dot: dot == nil ? .none : dotLeads ? .leading : .besideNumber,
            in: row,
            from: minimumLevel,
            weight: labelWeight)
        let number = self.countNumber(
            value, unit: unit, color: color, level: fit?.level ?? minimumLevel, textArea: textArea)
        let numberSize = number.text.size()
        let baseline = textArea.midY - number.font.capHeight / 2
        let numberX = textArea.maxX - numberSize.width
        number.text.draw(at: CGPoint(x: numberX, y: baseline + number.font.descender))

        let leads = dot != nil && dotLeads && fit != nil
        let side = ((leads ? 5 : 4.5) * scale).rounded()
        if let dot {
            // Beside the number where no label fits, whichever it would lead.
            let dotRect = CGRect(
                x: leads ? textArea.minX : numberX - 3 * scale - side,
                y: baseline + number.font.capHeight / 2 - side / 2,
                width: side,
                height: side)
            dot.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
        }
        guard let fit else { return }
        let font = self.countLabelFont(level: fit.level, weight: labelWeight)
        self.agentsSmallText(fit.label, color: labelColor ?? self.secondaryTextColor, font: font).draw(at: CGPoint(
            x: textArea.minX + (leads ? side + 3 * scale : 0),
            y: baseline + font.descender + (number.font.capHeight - font.capHeight) / 2))
    }

    /// The sizes a count row steps down through before its label is dropped: the figure's share of its usual size,
    /// and the label's size. A long word in a narrow section needs them.
    private static let countRowLevels: [(figure: CGFloat, label: CGFloat)] = [
        (1, 8.5), (1, 7.5), (0.8, 7.5), (0.8, 6.5),
    ]

    private func countLabelFont(level: Int, weight: NSFont.Weight) -> NSFont {
        NSFont.systemFont(ofSize: Self.countRowLevels[level].label * self.metrics.scale, weight: weight)
    }

    private var attentionLabelWeight: NSFont.Weight {
        self.neutralAttentionAccents ? .bold : .semibold
    }

    private func attentionCountValue(_ summary: DockAgentsSummary) -> String {
        let count = DockAgentsSectionLayout.mostUrgent(summary).count
        return count > 99 ? "99+" : "\(count)"
    }

    /// "need you" or "failed" beside a count, and "question" beside a single one.
    func attentionCountLabel(_ summary: DockAgentsSummary) -> String {
        let agents = DockAgentsSectionLayout.mostUrgent(summary)
        guard let first = agents.first else { return "" }
        if agents.count > 1, first.state.needsUser { return DockAgentsText.string("dock_agents_row_need_you") }
        // Some failed and some stopped.
        guard agents.allSatisfy({ $0.state == first.state }) else {
            return DockAgentsText.string("dock_agents_row_need_attention")
        }
        return DockAgentsFormatting.stateWord(first.state)
    }

    /// "● need you 2" or "● failed 12": the dot marks the number, so it cannot pass for the active count above it.
    private func drawAttentionCountRow(_ summary: DockAgentsSummary, in row: CGRect, minimumLevel: Int) {
        guard let first = DockAgentsSectionLayout.mostUrgent(summary).first else { return }
        let color = self.attentionAccent(for: first.state)
        self.drawAgentsCountRow(
            in: row,
            labels: [self.attentionCountLabel(summary)],
            value: self.attentionCountValue(summary),
            color: .labelColor,
            labelColor: color,
            labelWeight: self.attentionLabelWeight,
            dot: color,
            dotLeads: true,
            minimumLevel: minimumLevel)
    }

    /// An attention item's dot and word as drawn: in the label colour on the tinted panel.
    private func attentionAccent(for state: OrcaAgentState) -> NSColor {
        // A stopped agent's grey is too faint for Increase Contrast.
        let isNeutral = self.neutralAttentionAccents || (self.increasesContrast && state == .stopped)
        return isNeutral ? .labelColor : Self.attentionColor(for: state)
    }

    /// A pause that went wrong, where no header says so: "Problem" in red with "7 active" beside it, or a red "!" in
    /// a narrow section. The word stays with the count, so it is not read as the number of problems.
    private func drawPauseProblemRow(in row: CGRect, summary: DockAgentsSummary) {
        let scale = self.metrics.scale
        let textArea = self.agentsTextArea(for: row)
        let text = self.pauseProblemRowTexts(summary, fitting: textArea.width)
        let font = self.agentsLabelFont
        let y = textArea.midY - font.capHeight / 2 + font.descender
        text.problem.draw(at: CGPoint(x: textArea.minX, y: y))
        guard let active = text.active else { return }
        let activeX = textArea.maxX - active.size().width
        active.draw(at: CGPoint(x: activeX, y: y))
        if let dot = self.drawnUrgentColor(for: summary) {
            let side = (4.5 * scale).rounded()
            let dotX = activeX - 1.5 * scale - side
            // Resume has the row that would say what needs attention; the dot says it where there is room.
            guard dotX >= textArea.minX + text.problem.size().width + 1.5 * scale else { return }
            dot.setFill()
            NSBezierPath(ovalIn: CGRect(x: dotX, y: textArea.midY - side / 2, width: side, height: side)).fill()
        }
    }

    /// The warning and "7 active", at the first size at which both fit; otherwise the warning in words alone.
    func pauseProblemRowTexts(_ summary: DockAgentsSummary, fitting width: CGFloat)
        -> (problem: NSAttributedString, active: NSAttributedString?)
    {
        let scale = self.metrics.scale
        let problems = ["dock_agents_header_pause_problem", "dock_agents_header_problem"].map(DockAgentsText.string)
        let sizes: [CGFloat] = [8.5, 7.5, 6.5]
        func warning(_ text: String, _ size: CGFloat) -> NSAttributedString {
            self.agentsSmallText(
                text, color: .systemRed, font: NSFont.systemFont(ofSize: size * scale, weight: .semibold))
        }
        // Larger words before longer ones: "Problem" says enough above Resume.
        for texts in [problems, ["!"]] {
            for size in sizes {
                let active = self.headerActiveText(summary, fontScale: size / 7.5)
                let room = width - active.size().width - 3 * scale
                if let fit = texts.lazy.map({ warning($0, size) }).first(where: { $0.size().width <= room }) {
                    return (fit, active)
                }
            }
        }
        for size in sizes {
            if let fit = problems.lazy.map({ warning($0, size) }).first(where: { $0.size().width <= width }) {
                return (fit, nil)
            }
        }
        return (warning("!", sizes[0]), nil)
    }

    private func countNumber(_ value: String?, unit: String, color: NSColor, level: Int, textArea: CGRect)
        -> (text: NSAttributedString, font: NSFont)
    {
        let preferred = min(15 * self.metrics.scale, textArea.height + 2 * self.metrics.scale)
        return self.valueText(
            value,
            unit: unit,
            color: color,
            preferredSize: preferred * Self.countRowLevels[level].figure,
            fitting: textArea.width)
    }

    /// The first size from `level` on at which one of `labels` fits beside the figure; nil when none does.
    func countRowFit(
        labels: [String],
        value: String?,
        unit: String = "",
        dot: DockAgentsDotPlace = .none,
        in row: CGRect,
        from level: Int = 0,
        weight: NSFont.Weight = .medium) -> (level: Int, label: String)?
    {
        let scale = self.metrics.scale
        let textArea = self.agentsTextArea(for: row)
        for level in level..<Self.countRowLevels.count {
            let number = self.countNumber(
                value, unit: unit, color: .labelColor, level: level, textArea: textArea)
            let dot = switch dot {
            case .none: CGFloat(0)
            case .besideNumber: (4.5 * scale).rounded() + 1.5 * scale
            case .leading: (5 * scale).rounded() + 3 * scale
            }
            let room = textArea.width - number.text.size().width - 3 * scale - dot
            let font = self.countLabelFont(level: level, weight: weight)
            if let label = labels.first(where: {
                self.agentsSmallText($0, color: .labelColor, font: font).size().width <= room
            }) {
                return (level, label)
            }
        }
        return nil
    }

    /// "Orca closed" in place of "active –". False, drawing nothing, where the words do not fit.
    private func drawOrcaClosedRow(in row: CGRect) -> Bool {
        let textArea = self.agentsTextArea(for: row)
        let font = self.agentsLabelFont
        let text = self.agentsSmallText(
            DockAgentsText.string("dock_agents_row_orca_closed"), color: self.secondaryTextColor, font: font)
        guard text.size().width <= textArea.width else { return false }
        text.draw(at: CGPoint(x: textArea.minX, y: textArea.midY - font.capHeight / 2 + font.descender))
        return true
    }

    /// The part of a row text is centred in: above where a provider row draws its bar, so the section's numbers
    /// line up with the providers' numbers beside it.
    func agentsTextArea(for row: CGRect) -> CGRect {
        let scale = self.metrics.scale
        let bar = max(2, (3 * scale).rounded()) + 1 * scale
        guard row.height > 14 * scale else { return row }
        return CGRect(x: row.minX, y: row.minY + bar, width: row.width, height: row.height - bar)
    }

    /// A coloured dot, the agent kind, and the state word on the right. The kind gives way first.
    private func drawAttentionRow(_ agent: OrcaAgent, in row: CGRect) {
        let scale = self.metrics.scale
        let textArea = self.agentsTextArea(for: row)
        let color = self.attentionAccent(for: agent.state)
        let font = self.agentsLabelFont
        let midY = textArea.midY
        let baselineY = midY - font.capHeight / 2 + font.descender

        let side = (5 * scale).rounded()
        let dotRect = CGRect(x: textArea.minX, y: midY - side / 2, width: side, height: side)
        color.setFill()
        NSBezierPath(ovalIn: dotRect).fill()

        // On the tinted panel the word is white, so it is bolder to keep carrying the meaning.
        let wordFont = self.neutralAttentionAccents
            ? NSFont.systemFont(ofSize: self.agentsWordFont.pointSize, weight: .bold)
            : self.agentsWordFont
        let kindX = dotRect.maxX + 3 * scale
        var word = self.agentsSmallText(DockAgentsFormatting.stateWord(agent.state), color: color, font: wordFont)
        // A long word in a narrow side column shrinks to stay inside the section.
        let room = textArea.maxX - kindX
        if word.size().width > room {
            let size = wordFont.pointSize * room / word.size().width
            word = self.agentsSmallText(word.string, color: color, font: NSFont.systemFont(
                ofSize: (size * 2).rounded(.down) / 2, weight: self.neutralAttentionAccents ? .bold : .semibold))
        }
        let wordX = textArea.maxX - word.size().width
        word.draw(at: CGPoint(x: wordX, y: baselineY))

        let kind = self.agentsSmallText(DockAgentsFormatting.kindName(agent.kind), color: .labelColor, font: font)
        if kind.size().width <= wordX - 3 * scale - kindX {
            kind.draw(at: CGPoint(x: kindX, y: baselineY))
        }
    }

    private func drawMoreRow(count: Int, hidden: [OrcaAgent], in row: CGRect) {
        let textArea = self.agentsTextArea(for: row)
        let font = self.agentsLabelFont
        self.moreRowText(count: count, hidden: hidden, fitting: textArea.width)
            .draw(at: CGPoint(x: textArea.minX, y: textArea.midY - font.capHeight / 2 + font.descender))
    }

    /// "+N more need you", shortened to "+N more" and "+N" when the row is narrow. The words say "need you" only
    /// when every hidden item does, as the hover text and VoiceOver do; the orange "+N" marks that any of them does.
    func moreRowText(count: Int, hidden: [OrcaAgent], fitting width: CGFloat) -> NSAttributedString {
        let scale = self.metrics.scale
        let countColor: NSColor = hidden.contains(where: \.state.needsUser)
            ? (self.neutralAttentionAccents ? .labelColor : .systemOrange)
            : self.secondaryTextColor
        let more = DockAgentsText.string("dock_agents_row_more")
        let verb = DockAgentsText.string(
            hidden.allSatisfy(\.state.needsUser) ? "dock_agents_row_need_you" : "dock_agents_row_need_attention")
        let candidates = [" \(more) \(verb)", " \(more)", ""].map { rest -> NSAttributedString in
            let text = NSMutableAttributedString(string: "+\(count)", attributes: [
                .font: self.agentsWordFont,
                .foregroundColor: countColor,
            ])
            text.append(NSAttributedString(string: rest, attributes: [
                .font: self.agentsLabelFont,
                .foregroundColor: self.secondaryTextColor,
            ]))
            return text
        }
        return candidates.first { $0.size().width <= width - 1 * scale } ?? candidates[candidates.count - 1]
    }

    /// While paused: how many agents are paused, with the time on the left when nothing else holds it.
    private func drawFrozenRow(
        in row: CGRect,
        showsTime: Bool,
        hasHeader: Bool,
        summary: DockAgentsSummary,
        now: Date)
    {
        guard case let .paused(_, resumesAt, agentCount) = summary.pause else { return }
        let count = agentCount > 99 ? "99+" : "\(agentCount)"
        let time = DockAgentsFormatting.pauseTime(summary.pause, now: now)
        let reminder = DockAgentsFormatting.isPauseReminderDue(summary.pause, now: now)
        let labels: [String]
        if !hasHeader {
            labels = self.frozenRowLabels(summary.pause, count: count, in: row, showsTime: showsTime, now: now)
        } else if showsTime, let time {
            self.drawPausedTime(
                in: row,
                time: time.full,
                isElapsed: resumesAt == nil,
                count: count,
                color: reminder ? .systemOrange : self.secondaryTextColor)
            return
        } else {
            labels = [DockAgentsText.string("dock_agents_row_agents_frozen")]
        }
        self.drawAgentsCountRow(
            in: row,
            labels: labels,
            value: count,
            color: .labelColor,
            labelColor: reminder && !hasHeader ? .systemOrange : self.secondaryTextColor,
            dot: nil)
    }

    /// What the paused row says without a PAUSED header, in order of preference: "still paused" once the reminder is
    /// due, and with the time where both fit. A time left keeps its "left", or it would read as time passed.
    func frozenRowLabels(_ pause: AgentPauseState, count: String, in row: CGRect, showsTime: Bool, now: Date)
        -> [String]
    {
        let paused = DockAgentsText.string("dock_agents_row_paused")
        let words = DockAgentsFormatting.isPauseReminderDue(pause, now: now)
            ? [DockAgentsText.string("dock_agents_row_still_paused"), paused] : [paused]
        // A side Dock's narrow section has a row for the time.
        guard showsTime, let time = DockAgentsFormatting.pauseTime(pause, now: now) else { return words }
        let timed = words.map { "\($0) \(time.full)" }
        if let fit = self.countRowFit(labels: timed, value: count, in: row), fit.level <= 1 { return [fit.label] }
        if case .paused(_, .some, _) = pause { return [time.full] + words }
        return words + [time.short]
    }

    /// A narrow section's time and count. Time since an untimed pause began is led by the pause symbol; time left on
    /// a timed one says "left". Where both do not fit, the time says more than the count.
    private func drawPausedTime(in row: CGRect, time: String, isElapsed: Bool, count: String, color: NSColor) {
        let scale = self.metrics.scale
        let textArea = self.agentsTextArea(for: row)
        let number = self.valueText(
            count,
            unit: "",
            color: .labelColor,
            preferredSize: min(15 * scale, textArea.height + 2 * scale),
            fitting: textArea.width)
        let baseline = textArea.midY - number.font.capHeight / 2
        let symbol = isElapsed ? self.agentsSymbol("pause.fill", pointSize: 7 * scale, weight: .semibold) : nil
        let symbolWidth = symbol.map { $0.size.width + 2 * scale } ?? 0
        let room = textArea.width - number.text.size().width - 3 * scale
        // Times are figures, so they take the figures' rounded face, as the countdowns do.
        let fonts = [8.5, 7.5].map { Self.roundedDigitFont(ofSize: $0 * scale, weight: .medium) }
        let beside = fonts.first {
            symbolWidth + self.agentsSmallText(time, color: color, font: $0).size().width <= room
        }
        let font = beside ?? fonts[0]
        let midY = baseline + number.font.capHeight / 2
        if let symbol {
            self.drawAgentsSymbol(
                symbol,
                in: CGRect(origin: CGPoint(x: textArea.minX, y: midY - symbol.size.height / 2), size: symbol.size),
                color: color)
        }
        self.agentsSmallText(time, color: color, font: font).draw(at: CGPoint(
            x: textArea.minX + symbolWidth,
            y: midY - font.capHeight / 2 + font.descender))
        guard beside != nil else { return }
        number.text.draw(at: CGPoint(
            x: textArea.maxX - number.text.size().width,
            y: baseline + number.font.descender))
    }

    /// "for 12m" or "left 31m": the pause's time on its own row, orange once the reminder is due.
    private func drawPauseTimeRow(in row: CGRect, summary: DockAgentsSummary, now: Date) {
        guard case let .paused(_, resumesAt, _) = summary.pause,
              let time = DockAgentsFormatting.pauseTime(summary.pause, now: now) else { return }
        let scale = self.metrics.scale
        let textArea = self.agentsTextArea(for: row)
        let reminder = DockAgentsFormatting.isPauseReminderDue(summary.pause, now: now)
        let font = self.agentsLabelFont
        func value(_ string: String, size: CGFloat = 8.5) -> NSAttributedString {
            self.agentsSmallText(
                string,
                color: reminder ? .systemOrange : .labelColor,
                font: Self.roundedDigitFont(ofSize: size * scale, weight: .semibold))
        }
        let baselineY = textArea.midY - font.capHeight / 2 + font.descender
        let short = value(time.short)
        let valueX = textArea.maxX - short.size().width
        let labels = (resumesAt == nil ? ["dock_agents_row_paused_for", "dock_agents_row_for"]
            : ["dock_agents_row_resumes_in", "dock_agents_row_left"]).map(DockAgentsText.string)
        let label = labels.lazy.map { self.agentsSmallText($0, color: self.secondaryTextColor, font: font) }
            .first { $0.size().width <= valueX - 3 * scale - textArea.minX }
        if resumesAt != nil, label == nil {
            // Alone, a time left would read as time passed.
            [8.5, 7.5, 6.5].lazy.map { value(time.full, size: $0) }.first { $0.size().width <= textArea.width }?
                .draw(at: CGPoint(x: textArea.minX, y: baselineY))
            return
        }
        short.draw(at: CGPoint(x: valueX, y: baselineY))
        label?.draw(at: CGPoint(x: textArea.minX, y: baselineY))
    }

    /// A capsule button: a play triangle and "Resume". After the reminder time it turns orange, and after a pause
    /// that went wrong red, without animating.
    private func drawResumeControl(in rect: CGRect, summary: DockAgentsSummary, now: Date, isHovered: Bool) {
        let scale = self.metrics.scale
        let reminder = DockAgentsFormatting.isPauseReminderDue(summary.pause, now: now)
        let radius = rect.height / 2
        var failed = false
        if case .failed = summary.pause { failed = true }
        let fill = if failed {
            NSColor.systemRed.withAlphaComponent(isHovered ? 0.38 : 0.25)
        } else if reminder {
            NSColor.systemOrange.withAlphaComponent(isHovered ? 0.42 : 0.3)
        } else {
            NSColor.labelColor.withAlphaComponent(isHovered ? 0.2 : 0.11)
        }
        fill.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        self.outlineControl(rect)

        let label = self.resumeLabel(fitting: rect.width)
        let font = label?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            ?? NSFont.systemFont(ofSize: 8.5 * scale, weight: .semibold)
        let triangle = self.resumeTriangleSize(font: font)
        let gap = 2 * scale
        let total = triangle.width + (label.map { gap + $0.size().width } ?? 0)
        let startX = rect.midX - total / 2
        let baseline = rect.midY - font.capHeight / 2

        let path = NSBezierPath()
        path.move(to: CGPoint(x: startX, y: baseline))
        path.line(to: CGPoint(x: startX, y: baseline + triangle.height))
        path.line(to: CGPoint(x: startX + triangle.width, y: baseline + triangle.height / 2))
        path.close()
        (reminder ? NSColor.systemOrange : NSColor.labelColor).setFill()
        path.fill()

        label?.draw(at: CGPoint(x: startX + triangle.width + gap, y: baseline + font.descender))
    }

    private func resumeTriangleSize(font: NSFont) -> CGSize {
        let height = (font.capHeight * 0.95).rounded()
        return CGSize(width: height * 0.85, height: height)
    }

    /// The Resume button's word, a size smaller where it must be. Nil only where the triangle has to stand alone.
    func resumeLabel(fitting width: CGFloat) -> NSAttributedString? {
        let scale = self.metrics.scale
        for size in [8.5, 7.5, 6.5] {
            let font = NSFont.systemFont(ofSize: size * scale, weight: .semibold)
            let label = self.agentsSmallText(
                DockAgentsText.string("dock_agents_resume_button"), color: .labelColor, font: font)
            if label.size().width + self.resumeTriangleSize(font: font).width + 2 * scale <= width - 2 * scale {
                return label
            }
        }
        return nil
    }

    // MARK: Badge

    /// What the corner badge shows, and how wide it is.
    ///
    /// The dot sits on the pill's corner, like a notification badge, so it is not counted in the width: beside the
    /// count it would leave a two-icon panel's title no room.
    func agentsBadgeContent(for summary: DockAgentsSummary) -> (
        text: NSAttributedString?,
        dot: NSColor?,
        symbol: DockAgentsBadgeSymbol?,
        width: CGFloat)
    {
        let scale = self.metrics.scale
        let height = DockUsageSectionLayout.headerHeight(metrics: self.metrics)
        let padding = 3 * scale
        switch summary.pause {
        case .paused:
            return (nil, nil, .pause, (height * 1.5).rounded())
        case .failed:
            return (nil, nil, .alert, height)
        case .pausing, .resuming:
            let text = self.agentsSmallText("…", color: self.secondaryTextColor, font: self.agentsBadgeFont)
            return (text, nil, nil, max(height, text.size().width + padding * 2))
        case .running:
            let value = self.agentsCountText(summary.activeCount, summary: summary) ?? "–"
            let color: NSColor = value == "–" ? self.tertiaryTextColor : .labelColor
            let text = self.agentsSmallText(value, color: color, font: self.agentsBadgeFont)
            let dot = self.drawnUrgentColor(for: summary)
            return (text, dot, nil, max(height, (text.size().width + padding * 2).rounded(.up)))
        }
    }

    private func drawAgentsBadge(in rect: CGRect, summary: DockAgentsSummary, now: Date) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scale = self.metrics.scale
        let content = self.agentsBadgeContent(for: summary)
        let pill = CGRect(x: rect.maxX - content.width, y: rect.minY, width: content.width, height: rect.height)
        context.saveGState()
        defer { context.restoreGState() }
        if summary.isDimmed {
            context.setAlpha(self.dimmedAlpha)
        }

        let reminder = DockAgentsFormatting.isPauseReminderDue(summary.pause, now: now)
        let hovered = self.hoveredAgentsTarget != nil
        // Once the reminder is due the pill turns solid orange, a change that reads without colour or motion.
        let fill = summary.pause.isPaused && reminder ? NSColor.systemOrange
            : NSColor.labelColor.withAlphaComponent(hovered ? 0.18 : 0.1)
        fill.setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()

        switch content.symbol {
        case .pause:
            let height = (pill.height * 0.5).rounded()
            let width = (height * 0.9).rounded()
            self.drawPauseBars(
                in: CGRect(x: pill.midX - width / 2, y: pill.midY - height / 2, width: width, height: height),
                color: reminder ? .white : self.secondaryTextColor)
            return
        case .alert:
            let font = NSFont.systemFont(ofSize: 8 * scale, weight: .heavy)
            let mark = NSAttributedString(string: "!", attributes: [
                .font: font,
                .foregroundColor: NSColor.systemRed,
            ])
            mark.draw(at: CGPoint(
                x: pill.midX - mark.size().width / 2,
                y: pill.midY - font.capHeight / 2 + font.descender))
            return
        case nil:
            break
        }

        guard let text = content.text else { return }
        let font = self.agentsBadgeFont
        text.draw(at: CGPoint(
            x: pill.midX - text.size().width / 2,
            y: pill.midY - font.capHeight / 2 + font.descender))
        guard let dot = content.dot else { return }
        // On the pill's top-right corner, like a notification badge.
        let side = (4.5 * scale).rounded()
        let corner = CGRect(x: pill.maxX - side * 0.75, y: pill.maxY - side * 0.75, width: side, height: side)
        if self.neutralAttentionAccents {
            // A white dot on the tinted glow along the panel's edge: a dark ring keeps it apart.
            NSColor(calibratedWhite: 0, alpha: 0.45).setFill()
            NSBezierPath(ovalIn: corner.insetBy(dx: -1 * scale, dy: -1 * scale)).fill()
        }
        dot.setFill()
        NSBezierPath(ovalIn: corner).fill()
    }

    // MARK: Text

    func agentsSmallText(_ string: String, color: NSColor, font: NSFont) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
    }

    /// Draws `text` at `point`, clipped at `maxX` so it never runs into what sits to its right.
    private func drawClipped(_ text: NSAttributedString, at point: CGPoint, maxX: CGFloat) {
        guard maxX > point.x else { return }
        NSGraphicsContext.saveGraphicsState()
        CGRect(x: point.x, y: point.y - 2, width: maxX - point.x, height: text.size().height + 4).clip()
        text.draw(at: point)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// Where a count row's attention dot goes.
enum DockAgentsDotPlace {
    case none
    case besideNumber
    /// Before the label.
    case leading
}

/// A symbol the corner badge shows instead of the count.
enum DockAgentsBadgeSymbol: Equatable {
    case pause
    case alert
}
