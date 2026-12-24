import AppKit

// The AGENTS section's Clear control: a small capsule while failed or stopped agents are showing. It sits in the header
// between the title and the pause glyph where the word fits there, and in the section's first row everywhere else.
// With a second column it takes that column's first row, and what needs attention the one below.
// Never the last row, where Resume appears while paused.

/// The words for clearing failed and stopped agents, shared by the menu item, the tooltip and VoiceOver.
enum DockAgentsClearText {
    /// "Clear All Failed (7)", "Clear All Failed and Stopped (7)" or "Clear All Stopped (2)".
    static func title(for agents: [OrcaAgent]) -> String {
        let failed = agents.contains { $0.state == .failed }
        let stopped = agents.contains { $0.state == .stopped }
        let key = failed && stopped ? "dock_agents_clear_failed_stopped"
            : stopped ? "dock_agents_clear_stopped" : "dock_agents_clear_failed"
        return DockAgentsText.format(key, agents.count)
    }

    static var tip: String {
        DockAgentsText.string("dock_agents_clear_tip")
    }
}

extension DockAgentsSummary {
    /// The failed and stopped agents showing now: what a clear takes away. Never one waiting for the user.
    var clearable: [OrcaAgent] {
        DockAgentsSectionLayout.showsAttention(self) ? self.attention.filter(\.state.endedBadly) : []
    }
}

extension DockAgentsSectionLayout {
    /// The smallest click target worth offering, in points. Below it the menu has the command.
    static let clearMinimumTarget = CGSize(width: 24, height: 14)

    var isClearInHeader: Bool {
        self.clear != nil && self.rowContents.first != .clear && self.sideRowContents.first != .clear
    }

    /// Sets the control unless its click target would be too small to offer.
    fileprivate mutating func setClear(_ pill: CGRect, hit: CGRect, fontSize: CGFloat?) -> Bool {
        guard hit.width >= Self.clearMinimumTarget.width, hit.height >= Self.clearMinimumTarget.height else {
            return false
        }
        self.clear = pill
        self.clearHitRect = hit
        self.clearFontSize = fontSize
        return true
    }
}

extension DockUsageContentView {
    /// `inner` with the Clear control: in the header where it holds the word beside the title, otherwise in the first
    /// row. Only while agents run, so it never meets Resume.
    func addingClear(
        to inner: DockAgentsSectionLayout,
        style: DockAgentsStyle,
        summary: DockAgentsSummary,
        region: CGRect) -> DockAgentsSectionLayout
    {
        guard summary.pause == .running, !summary.clearable.isEmpty else { return inner }
        return self.clearInHeader(of: inner, style: style, region: region)
            ?? self.clearInSecondColumn(of: inner, style: style, summary: summary, region: region)
            ?? self.clearInFirstRow(of: inner, style: style, summary: summary, region: region)
            ?? inner
    }

    private func clearInHeader(
        of inner: DockAgentsSectionLayout,
        style: DockAgentsStyle,
        region: CGRect) -> DockAgentsSectionLayout?
    {
        // A side Dock's header has no room beside the title.
        guard style == .full, self.edge.isHorizontal, let header = inner.header else { return nil }
        let scale = self.metrics.scale
        let maxX = inner.glyph.map { $0.minX - 4 * scale } ?? header.maxX
        let title = self.headerText(self.sectionWord("dock_agents_header")).size().width
        let room = maxX - header.minX - title - 4 * scale
        for size in [7.5, 7, 6.5].map({ $0 * scale }) {
            let width = (self.clearLabel(ofSize: size).size().width + 9 * scale).rounded(.up)
            guard width <= room else { continue }
            let height = (12 * scale).rounded()
            // Centred on the title's capitals, like the pause glyph.
            let midY = header.minY - self.headerFont.descender + self.headerFont.capHeight / 2
            let pill = CGRect(x: maxX - width, y: midY - height / 2, width: width, height: height)
            let minX = pill.minX - 3 * scale
            let minY = pill.minY - 1 * scale
            let hit = CGRect(
                x: minX,
                y: minY,
                width: (inner.glyphHitRect?.minX ?? region.maxX) - minX,
                height: region.maxY - minY)
            var inner = inner
            return inner.setClear(pill, hit: hit, fontSize: size) ? inner : nil
        }
        return nil
    }

    /// Beside the counts, so both of them stay: Clear, and what needs attention below it. The peaks are left to the
    /// hover text and menu.
    private func clearInSecondColumn(
        of inner: DockAgentsSectionLayout,
        style: DockAgentsStyle,
        summary: DockAgentsSummary,
        region: CGRect) -> DockAgentsSectionLayout?
    {
        guard inner.sideRows.count >= 2 else { return nil }
        let scale = self.metrics.scale
        var inner = inner
        inner.sideRowContents = [.clear, DockAgentsSectionLayout.singleAttentionRow(style: style, summary: summary)]
        let row = self.clearingNotice(inner.sideRows[0])
        let height = min(row.height, max(12, (13 * scale).rounded()))
        let midY = min(max(self.agentsTextArea(for: row).midY, row.minY + height / 2), row.maxY - height / 2)
        let pill = CGRect(x: row.minX, y: midY - height / 2, width: row.width, height: height)
        let size = stride(from: max(8, 8.5 * scale), through: 5.5, by: -0.5).first {
            self.clearLabel(ofSize: $0).size().width + 4 <= row.width
        }
        // Out to the panel's edge and down to halfway to the next row, like the first row's.
        let minX = row.minX - 2 * scale
        let minY = (inner.sideRows[0].minY + inner.sideRows[1].maxY) / 2
        let hit = CGRect(x: minX, y: minY, width: region.maxX - minX, height: region.maxY - minY)
        return inner.setClear(pill, hit: hit, fontSize: size) ? inner : nil
    }

    /// The first row becomes Clear. The next holds the active count, or in a full section the agent waiting longest
    /// for the user, when there is one; the header then carries the count. Where no header does, the next row says what
    /// needs attention, and a full section keeps the active count beside the control where both fit. The peak stays in
    /// the hover text and menu, as does whatever count has no room.
    private func clearInFirstRow(
        of inner: DockAgentsSectionLayout,
        style: DockAgentsStyle,
        summary: DockAgentsSummary,
        region: CGRect) -> DockAgentsSectionLayout?
    {
        guard inner.rows.count >= 2 else { return nil }
        let scale = self.metrics.scale
        var inner = inner
        let hasHeader = inner.header != nil
        let needsUser = summary.attention.first?.state.needsUser == true
        inner.rowContents = if !hasHeader {
            [.clear, DockAgentsSectionLayout.singleAttentionRow(style: style, summary: summary)]
        } else if style == .full, inner.rows.count == 3 {
            [.clear, .active, .attention(0)]
        } else if style == .full, needsUser {
            [.clear, .attention(0)]
        } else {
            [.clear, .active] + (inner.rows.count == 3 ? [.peak] : [])
        }
        inner.clearHiddenCount = hasHeader && inner.rowContents.contains(.attention(0))
            ? summary.attention.count - 1 : 0

        // The count of agents without a row of their own stays beside the control, "+40" at the least.
        let hidden = inner.clearHiddenCount
        let row = self.clearingNotice(inner.rows[0])
        let area = self.agentsTextArea(for: row)
        let padding = max(3, 5 * scale)
        let height = min(row.height, max(12, (13 * scale).rounded()))
        // Not scaled down with the panel: at 33 pt icons the word is still 8 pt.
        let largest = max(8, 8.5 * scale)
        let sizes = Array(stride(from: largest, through: 5.5, by: -0.5))
        func fits(_ size: CGFloat, beside reserve: CGFloat) -> Bool {
            self.clearLabel(ofSize: size).size().width + 4 <= row.width - reserve
        }
        var reserve = hidden == 0 ? 0 : self.moreRowText(
            count: hidden, hidden: Array(summary.attention.suffix(hidden)), fitting: 0).size().width + 5 * scale
        var size = sizes.first { fits($0, beside: reserve) }
        if !hasHeader, style == .full {
            // The control keeps a readable word; where the count then has no room, it is the one to go.
            let readable = sizes.filter { $0 >= 7 }
            let pairs = [[8.5, 7.5], [6.5]].flatMap { actives in
                readable.flatMap { size in actives.map { (clear: size, active: $0 * scale) } }
            }
            let beside = pairs.first {
                fits($0.clear, beside: self.activeBesideClear(summary, ofSize: $0.active).size().width + 4 * scale)
            }
            if let beside {
                size = beside.clear
                inner.clearActiveFontSize = beside.active
                reserve = self.activeBesideClear(summary, ofSize: beside.active).size().width + 4 * scale
            }
        }
        let content = size.map { self.clearLabel(ofSize: $0).size().width } ?? height * 0.6
        let width = reserve == 0 ? row.width : min(row.width - reserve, content + padding * 2)
        let midY = min(max(area.midY, row.minY + height / 2), row.maxY - height / 2)
        let pill = CGRect(x: row.minX, y: midY - height / 2, width: width, height: height)

        // Out to the panel's edges, down to halfway to the next row and up to the header's own click area.
        let minY = (inner.rows[0].minY + inner.rows[1].maxY) / 2
        var maxY = inner.header.map { $0.minY - 1.5 * scale } ?? region.maxY
        if inner.glyphHitRect == nil {
            // Nothing in the header to click, so a small row may borrow from it.
            maxY = min(region.maxY, max(maxY, minY + DockAgentsSectionLayout.clearMinimumTarget.height + 0.5))
        }
        var maxX = reserve == 0 ? region.maxX : pill.maxX + 2 * scale
        if inner.clearActiveFontSize != nil {
            // Beside the active count the target stays as wide as a narrow section's.
            maxX = max(
                maxX,
                region.maxX - inner.rows[0].width
                    + DockUsageSectionLayout.sectionExtent(style: .narrow, metrics: self.metrics))
        }
        let hit = CGRect(x: region.minX, y: minY, width: maxX - region.minX, height: maxY - minY)
        return inner.setClear(pill, hit: hit, fontSize: size) ? inner : nil
    }

    /// "40 active", for the first row's other end.
    private func activeBesideClear(_ summary: DockAgentsSummary, ofSize size: CGFloat) -> NSAttributedString {
        self.headerActiveText(summary, fontScale: size / (7.5 * self.metrics.scale))
    }

    private func clearLabel(ofSize size: CGFloat) -> NSAttributedString {
        self.agentsSmallText(
            self.sectionWord("dock_agents_clear_button"),
            color: .labelColor,
            font: NSFont.systemFont(ofSize: size, weight: .semibold))
    }

    /// A capsule like Resume's, stronger under the pointer and stronger again while pressed. The fills stay light so
    /// the white word keeps its contrast over a light wallpaper; Increase Contrast adds an outline.
    func drawClearControl(_ inner: DockAgentsSectionLayout) {
        guard let rect = inner.clear else { return }
        let isHovered = if case .clearButton = self.hoveredAgentsTarget {
            true
        } else {
            false
        }
        let alpha: CGFloat = self.isPressingClear ? 0.26 : isHovered ? 0.2 : 0.11
        NSColor.labelColor.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        self.outlineControl(rect)
        guard let size = inner.clearFontSize else {
            // No room for the word in this language: a cross, with the words in the tooltip.
            if let cross = self.agentsSymbol("xmark", pointSize: rect.height * 0.6, weight: .bold) {
                self.drawAgentsSymbol(cross, in: rect.insetBy(dx: 0, dy: rect.height * 0.22), color: .labelColor)
            }
            return
        }
        let label = self.clearLabel(ofSize: size)
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        label.draw(at: CGPoint(
            x: rect.midX - label.size().width / 2,
            y: rect.midY - font.capHeight / 2 + font.descender))
    }

    /// The edge Increase Contrast gives the section's capsules, Clear and Resume.
    func outlineControl(_ rect: CGRect) {
        guard self.increasesContrast else { return }
        let outline = rect.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: outline, xRadius: outline.height / 2, yRadius: outline.height / 2)
        path.lineWidth = 1
        NSColor.labelColor.setStroke()
        path.stroke()
    }

    /// The first row: the control, and at its other end how many agents have no row of their own, or the active count.
    func drawClearRow(_ inner: DockAgentsSectionLayout, summary: DockAgentsSummary) {
        self.drawClearControl(inner)
        guard let clear = inner.clear, let row = inner.rows.first else { return }
        let maxX = self.clearingNotice(row).maxX
        let text: NSAttributedString
        if let size = inner.clearActiveFontSize {
            text = self.activeBesideClear(summary, ofSize: size)
            if summary.isDimmed { NSGraphicsContext.current?.cgContext.setAlpha(self.dimmedAlpha) }
        } else if inner.clearHiddenCount > 0 {
            text = self.moreRowText(
                count: inner.clearHiddenCount,
                hidden: Array(summary.attention.suffix(inner.clearHiddenCount)),
                fitting: maxX - clear.maxX - 3 * self.metrics.scale)
        } else {
            return
        }
        let font = self.agentsLabelFont
        text.draw(at: CGPoint(
            x: maxX - text.size().width,
            y: clear.midY - font.capHeight / 2 + font.descender))
    }

    /// "7 active" under Clear in a narrow section, led by the attention dot. False, drawing nothing, anywhere else and
    /// where it does not fit at a readable size.
    func drawActiveBelowClear(
        in row: CGRect,
        of inner: DockAgentsSectionLayout,
        style: DockAgentsStyle,
        summary: DockAgentsSummary) -> Bool
    {
        guard style == .narrow, inner.rowContents.first == .clear else { return false }
        let area = self.agentsTextArea(for: row)
        let side = max(3, (4.5 * self.metrics.scale).rounded())
        let gap = max(2, 2 * self.metrics.scale)
        let base = 7.5 * self.metrics.scale
        let room = area.width - side - gap
        guard let text = stride(from: max(8, 8.5 * self.metrics.scale), through: 5, by: -0.25).lazy
            .map({ self.headerActiveText(summary, fontScale: $0 / base) })
            .first(where: { $0.size().width <= room }),
            let font = text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        else { return false }
        let startX = area.midX - (side + gap + text.size().width) / 2
        if let dot = self.drawnUrgentColor(for: summary) {
            dot.setFill()
            NSBezierPath(ovalIn: CGRect(x: startX, y: area.midY - side / 2, width: side, height: side)).fill()
        }
        // The text's own line may be taller than its first font's, so it is centred as drawn.
        text.draw(at: CGPoint(x: startX + side + gap, y: area.midY - font.capHeight / 2 + font.descender))
        return true
    }
}
