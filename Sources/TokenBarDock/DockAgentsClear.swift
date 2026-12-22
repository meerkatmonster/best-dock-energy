import AppKit

// The AGENTS section's Clear control: a small capsule in the header, between the title and the pause glyph, while
// failed or stopped agents are showing. It never takes a row, so no agent gives way to it, and it stays clear of the
// last row, where Resume appears while paused. The header's active count gives way while it shows; the hover preview
// and the menu keep it.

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

    /// Puts the Clear control in the header when it fits beside a title `titleWidth` wide. `pillWidths` are the
    /// widths it can take, widest first.
    mutating func placeClear(
        titleWidth: CGFloat, pillWidths: [CGFloat], region: CGRect, bounds: CGRect, scale: CGFloat)
    {
        guard let header else { return }
        let maxX = self.glyph.map { $0.minX - 4 * scale } ?? header.maxX
        let room = maxX - header.minX - titleWidth - 4 * scale
        guard let width = pillWidths.first(where: { $0 <= room }) else { return }
        let height = (12 * scale).rounded()
        // Centred on the title's capitals, like the pause glyph.
        let font = NSFont.systemFont(ofSize: 7.5 * scale, weight: .semibold)
        let midY = header.minY - font.descender + font.capHeight / 2
        let pill = CGRect(x: maxX - width, y: midY - height / 2, width: width, height: height)
        let hitMinX = pill.minX - 3 * scale
        let hitMaxX = self.glyphHitRect?.minX ?? region.maxX
        let hitMinY = pill.minY - 1 * scale
        let hit = CGRect(x: hitMinX, y: hitMinY, width: hitMaxX - hitMinX, height: bounds.maxY - hitMinY)
        guard hit.width >= Self.clearMinimumTarget.width, hit.height >= Self.clearMinimumTarget.height else { return }
        self.clear = pill
        self.clearHitRect = hit
    }
}

extension DockUsageContentView {
    /// `inner` with the Clear control, where the section shows one: a full section on a bottom Dock, agents running.
    /// A side Dock's header has no room for it beside the title.
    func addingClear(
        to inner: DockAgentsSectionLayout, style: DockAgentsStyle, summary: DockAgentsSummary, region: CGRect)
        -> DockAgentsSectionLayout
    {
        guard style == .full, self.edge.isHorizontal, summary.pause == .running, !summary.clearable.isEmpty else {
            return inner
        }
        var inner = inner
        inner.placeClear(
            titleWidth: self.headerText(DockAgentsText.string("dock_agents_header")).size().width,
            pillWidths: self.clearLabels.map { ($0.size().width + 9 * self.metrics.scale).rounded(.up) },
            region: region,
            bounds: self.bounds,
            scale: self.metrics.scale)
        return inner
    }

    /// The control's word, from its usual size to the smallest it is readable at.
    private var clearLabels: [NSAttributedString] {
        [7.5, 7, 6.5].map { size in
            self.agentsSmallText(
                DockAgentsText.string("dock_agents_clear_button"),
                color: .labelColor,
                font: NSFont.systemFont(ofSize: size * self.metrics.scale, weight: .semibold))
        }
    }

    /// A capsule like Resume's, stronger under the pointer and stronger again while pressed.
    func drawClearControl(in rect: CGRect) {
        let isHovered = if case .clearButton = self.hoveredAgentsTarget {
            true
        } else {
            false
        }
        let alpha: CGFloat = self.isPressingClear ? 0.42 : isHovered ? 0.3 : 0.18
        NSColor.labelColor.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).fill()
        let room = rect.width - 8 * self.metrics.scale
        guard let label = self.clearLabels.first(where: { $0.size().width <= room }) ?? self.clearLabels.last,
              let font = label.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        else { return }
        label.draw(at: CGPoint(
            x: rect.midX - label.size().width / 2,
            y: rect.midY - font.capHeight / 2 + font.descender))
    }
}
