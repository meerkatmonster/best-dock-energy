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
        #expect(view.trackOutlineColor == nil)
        #expect(view.meterFillColor(.systemRed) == .systemRed)
        view.increasesContrast = true
        #expect(view.secondaryTextColor == .labelColor)
        #expect(view.tertiaryTextColor == .labelColor)
        #expect(view.dimmedAlpha == 0.7)
    }

    private static func luminance(_ parts: [CGFloat]) -> CGFloat {
        let linear = parts.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    private static func parts(_ color: NSColor) throws -> [CGFloat] {
        let color = try #require(color.usingColorSpace(.sRGB))
        return [color.redComponent, color.greenComponent, color.blueComponent]
    }

    /// `color` at `alpha` over `panel`.
    private static func blend(_ color: [CGFloat], _ alpha: CGFloat, over panel: [CGFloat]) -> [CGFloat] {
        zip(color, panel).map { $0 * alpha + $1 * (1 - alpha) }
    }

    /// The panels a bar can be drawn on: glass over a light and a dark wallpaper and the solid dark style, each as it
    /// is and with either highlight.
    private static func panels() -> [[CGFloat]] {
        let glass: [(CGFloat, CGFloat)] = [
            (0.63, DockPanelController.glassRestingShade), (0.17, DockPanelController.glassRestingShade), (0.09, 0),
        ]
        let options = DockAttentionDisplayOptions(increaseContrast: true)
        return glass.flatMap { white, shade in
            [[CGFloat](repeating: white * (1 - shade), count: 3)]
                + [DockAttentionLevel.needsYou, .endedBadly].map { level in
                    let treatment = DockAttentionTreatment.make(level: level, options: options)
                    let wash = treatment.washTop
                    return Self.blend(
                        [wash.red, wash.green, wash.blue],
                        wash.alpha,
                        over: [CGFloat](repeating: white * (1 - max(shade, treatment.shade)), count: 3))
                }
        }
    }

    /// The bars' own colours, amber and red, the rings' blue, and the darkest provider colours: black, violet, blue.
    @Test
    func `on, the filled part stands out from the empty part at 3 to 1 on every panel`() throws {
        let view = DockPanelContentView(frame: CGRect(x: 0, y: 0, width: 128, height: 72))
        view.increasesContrast = true
        let fills: [NSColor] = [
            NSColor(srgbRed: 73 / 255, green: 163 / 255, blue: 176 / 255, alpha: 1),
            NSColor(srgbRed: 204 / 255, green: 124 / 255, blue: 94 / 255, alpha: 1),
            NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1),
            NSColor(srgbRed: 111 / 255, green: 66 / 255, blue: 193 / 255, alpha: 1),
            NSColor(srgbRed: 11 / 255, green: 92 / 255, blue: 1, alpha: 1),
            .systemOrange, .systemRed, .systemGreen, DockWidgetsContentView.gaugeColor,
        ]
        for appearance in [NSAppearance.Name.darkAqua, .accessibilityHighContrastDarkAqua] {
            try #require(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance {
                for panel in Self.panels() {
                    let black: [CGFloat] = [0, 0, 0]
                    let track = Self.blend(black, view.trackColor.alphaComponent, over: panel)
                    for color in fills {
                        guard let fill = try? Self.parts(view.meterFillColor(color)) else {
                            Issue.record("no sRGB for \(color)")
                            continue
                        }
                        let ratio = (Self.luminance(fill) + 0.05) / (Self.luminance(track) + 0.05)
                        #expect(ratio >= 3, "\(color) on \(panel)")
                    }
                }
            }
        }
        #expect(view.trackColor.usingColorSpace(.sRGB)?.brightnessComponent == 0)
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
