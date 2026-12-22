import AppKit
import Testing
@testable import TokenBarDock

/// Increase Contrast in the panels' own drawing: stronger while it is on, and not a pixel different while it is off.
@MainActor
struct DockIncreaseContrastTests {
    private static let now = DockUsagePanelLayoutTests.now

    /// A panel with a figure, a missing figure, an out-of-date row and an agent that stopped.
    private static func usage(tiles: Int) -> DockUsageContentView {
        var stale = DockUsagePanelLayoutTests.provider("s")
        stale.updatedAt = self.now.addingTimeInterval(-36000)
        let view = DockUsagePanelLayoutTests.view(
            tiles: tiles,
            tileSize: 52,
            providers: [DockUsagePanelLayoutTests.provider("a", weekly: false), stale])
        view.snapshot.agents = DockAgentsSectionTests.summary(
            attention: [DockAgentsSectionTests.agent(.claude, .stopped, workspace: "Sample")])
        return view
    }

    private static func widgets() -> DockWidgetsContentView {
        let metrics = DockPanelMetrics(tileSize: 52)
        let kinds: [DockWidgetKind] = [.cpu, .memory, .network, .battery, .calendar, .clock, .disk]
        let view = DockWidgetsContentView(frame: CGRect(
            x: 0, y: 0, width: DockWidgetLayout.length(for: kinds, metrics: metrics), height: metrics.thickness))
        view.metrics = metrics
        view.now = { Self.now }
        view.kinds = kinds
        view.snapshot = SystemStatsSnapshot(
            cpuUsage: 40, memoryUsedBytes: 12_000_000_000, memoryTotalBytes: 24_000_000_000)
        return view
    }

    private static func render(_ view: DockPanelContentView) throws -> NSBitmapImageRep {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(view.bounds.width.rounded(.up)) * 2,
            pixelsHigh: Int(view.bounds.height.rounded(.up)) * 2,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        context.cgContext.scaleBy(x: 2, y: 2)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance { view.draw(view.bounds) }
        context.flushGraphics()
        return rep
    }

    /// The opacity of every pixel added up: how much light the readout puts on the glass.
    private static func ink(_ rep: NSBitmapImageRep) throws -> Int {
        let data = try #require(rep.bitmapData)
        var total = 0
        for row in 0..<rep.pixelsHigh {
            for column in 0..<rep.pixelsWide {
                total += Int(data[row * rep.bytesPerRow + column * 4 + 3])
            }
        }
        return total
    }

    @Test
    func `on, both panels draw more strongly, and off again they are pixel for pixel what they were`() throws {
        let views: [DockPanelContentView] = [1, 3, 6].map { Self.usage(tiles: $0) } + [Self.widgets()]
        for view in views {
            let normal = try Self.render(view)
            view.increasesContrast = true
            let strong = try Self.render(view)
            #expect(try Double(Self.ink(strong)) > Double(Self.ink(normal)) * 1.1)
            view.increasesContrast = false
            #expect(try Self.render(view).tiffRepresentation == normal.tiffRepresentation)
        }
    }

    @Test
    func `off, the colours are the ones drawn before`() {
        let view = DockPanelContentView(frame: CGRect(x: 0, y: 0, width: 128, height: 72))
        #expect(!view.increasesContrast)
        #expect(view.secondaryTextColor == .secondaryLabelColor)
        #expect(view.tertiaryTextColor == .tertiaryLabelColor)
        #expect(view.trackColor == .labelColor.withAlphaComponent(0.18))
        #expect(view.dividerColor == .labelColor.withAlphaComponent(0.14))
        #expect(view.dimmedAlpha == 0.45)
        view.increasesContrast = true
        #expect(view.secondaryTextColor == .labelColor)
        #expect(view.tertiaryTextColor == .labelColor)
        #expect(view.trackColor == .labelColor.withAlphaComponent(0.45))
        #expect(view.dimmedAlpha == 0.7)
    }

    @Test(arguments: [DockPanelContent.usage, .widgets])
    func `the setting reaches the readout and the panel's edge, and leaves with it`(content: DockPanelContent) {
        let controller = DockPanelController(content: content)
        controller.attentionDisplayOptionsOverride = DockAttentionDisplayOptions()
        let overlay = controller.attentionOverlayForTesting
        #expect(!controller.contentViewForTesting.increasesContrast)
        #expect(overlay.layer?.borderWidth == 0)

        controller.attentionDisplayOptionsOverride = DockAttentionDisplayOptions(increaseContrast: true)
        #expect(controller.contentViewForTesting.increasesContrast)
        #expect(overlay.layer?.borderWidth == 1)
        #expect(overlay.layer?.borderColor?.alpha == 1)

        controller.attentionDisplayOptionsOverride = DockAttentionDisplayOptions(reduceMotion: true)
        #expect(!controller.contentViewForTesting.increasesContrast)
        #expect(overlay.layer?.borderWidth == 0)
    }

    @Test
    func `a highlight's rim replaces the border`() {
        let controller = DockPanelController(content: .usage)
        controller.attentionDisplayOptionsOverride = DockAttentionDisplayOptions(increaseContrast: true)
        let overlay = controller.attentionOverlayForTesting
        controller.snapshot = DockPanelSnapshot(providers: [], agents: DockAgentsSectionTests.summary(
            attention: [DockAgentsSectionTests.agent(.claude, .needsApproval, workspace: "Sample")]))
        #expect(overlay.treatment.rimWidth > 0)
        #expect(overlay.layer?.borderWidth == 0)
        controller.snapshot = DockPanelSnapshot(providers: [], agents: DockAgentsSectionTests.summary())
        #expect(overlay.layer?.borderWidth == 1)
    }
}
