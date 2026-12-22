import AppKit
import TokenBarDock

/// `--readme-image <file>`: the README's picture. The panels' real drawing with made-up figures, beside a drawn
/// stand-in for the Dock. It shows no window and reads nothing from this Mac: no screen, Dock, sensor or calendar.
/// The providers are fictitious and carry initials, so the picture holds nobody's logo.
@MainActor
enum ReadmeImage {
    private static let scale: CGFloat = 2
    private static let margin: CGFloat = 28
    private static let gap: CGFloat = 10
    private static let dockTiles = 4

    static func write(to path: String) throws {
        let now = DateComponents(
            calendar: Calendar(identifier: .gregorian), year: 2026, month: 6, day: 10, hour: 10, minute: 9)
            .date ?? Date()
        let metrics = DockPanelMetrics(tileSize: DockPanelMetrics.referenceTileSize)
        let widgets = DockPanelStillImage.widgets(
            [.cpu, .memory, .network, .calendar],
            readings: self.readings(),
            calendar: self.calendar(now: now),
            metrics: metrics,
            now: now)
        let usage = DockPanelStillImage.usage(self.usage(now: now), tiles: 4, metrics: metrics, now: now)
        let dockWidth = metrics.length(tiles: self.dockTiles)
        let size = CGSize(
            width: self.margin * 2 + widgets.frame.width + dockWidth + usage.frame.width + self.gap * 2,
            height: self.margin * 2 + metrics.thickness)

        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * self.scale),
            pixelsHigh: Int(size.height * self.scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap),
            let dark = NSAppearance(named: .darkAqua)
        else { throw CocoaError(.fileWriteUnknown) }
        context.cgContext.scaleBy(x: self.scale, y: self.scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context

        dark.performAsCurrentDrawingAppearance {
            NSGradient(
                starting: NSColor(srgbRed: 0.23, green: 0.33, blue: 0.47, alpha: 1),
                ending: NSColor(srgbRed: 0.45, green: 0.35, blue: 0.50, alpha: 1))?
                .draw(in: CGRect(origin: .zero, size: size), angle: 20)
            var origin = CGPoint(x: self.margin, y: self.margin)
            self.draw(widgets, at: origin, metrics: metrics, in: context)
            origin.x += widgets.frame.width + self.gap
            self.drawDock(at: origin, width: dockWidth, metrics: metrics)
            origin.x += dockWidth + self.gap
            self.draw(usage, at: origin, metrics: metrics, in: context)
        }
        context.flushGraphics()
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: URL(fileURLWithPath: path))
    }

    private static func draw(
        _ view: NSView,
        at origin: CGPoint,
        metrics: DockPanelMetrics,
        in context: NSGraphicsContext)
    {
        context.saveGraphicsState()
        context.cgContext.translateBy(x: origin.x, y: origin.y)
        // The Dark style's own background; Glass needs a real window behind it.
        NSColor(calibratedWhite: 0.09, alpha: 0.94).setFill()
        NSBezierPath(roundedRect: view.bounds, xRadius: metrics.cornerRadius, yRadius: metrics.cornerRadius).fill()
        view.appearance = NSAppearance(named: .darkAqua)
        view.draw(view.bounds)
        context.restoreGraphicsState()
    }

    /// Plain tiles: no app's icon belongs in this picture.
    private static func drawDock(at origin: CGPoint, width: CGFloat, metrics: DockPanelMetrics) {
        NSColor(white: 1, alpha: 0.22).setFill()
        NSBezierPath(
            roundedRect: CGRect(x: origin.x, y: origin.y, width: width, height: metrics.thickness),
            xRadius: metrics.cornerRadius,
            yRadius: metrics.cornerRadius).fill()
        for index in 0..<self.dockTiles {
            let tile = CGRect(
                x: origin.x + metrics.barPadding + CGFloat(index) * (metrics.tileSize + metrics.tileSpacing),
                y: origin.y + metrics.barPadding,
                width: metrics.tileSize,
                height: metrics.tileSize).insetBy(dx: 3, dy: 3)
            NSColor(white: 1, alpha: index.isMultiple(of: 2) ? 0.34 : 0.26).setFill()
            NSBezierPath(roundedRect: tile, xRadius: 11, yRadius: 11).fill()
        }
    }

    private static func usage(now: Date) -> DockPanelSnapshot {
        func provider(_ name: String, _ color: NSColor, session: DockUsageWindow, weekly: Double) -> DockProviderUsage {
            DockProviderUsage(
                id: name,
                name: name,
                tint: color,
                icon: self.initials(String(name.prefix(2)).uppercased()),
                session: session,
                weekly: DockUsageWindow(percentLeft: weekly, resetsAt: now.addingTimeInterval(76 * 3600)),
                updatedAt: now)
        }
        return DockPanelSnapshot(
            providers: [
                provider(
                    "Acorn",
                    NSColor(srgbRed: 0.36, green: 0.72, blue: 0.62, alpha: 1),
                    session: DockUsageWindow(percentLeft: 82, resetsAt: now.addingTimeInterval(2.25 * 3600)),
                    weekly: 41),
                provider(
                    "Birch",
                    NSColor(srgbRed: 0.90, green: 0.62, blue: 0.36, alpha: 1),
                    session: DockUsageWindow(percentLeft: 64, resetsAt: now.addingTimeInterval(3.5 * 3600)),
                    weekly: 73),
            ],
            showsUsed: false,
            agents: nil)
    }

    /// Rounded initials, as the app draws for providers without an approved logo.
    private static func initials(_ text: String) -> NSImage {
        let image = NSImage(size: CGSize(width: 32, height: 32), flipped: false) { rect in
            NSColor.black.setStroke()
            let outline = NSBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 2), xRadius: 8, yRadius: 8)
            outline.lineWidth = 2
            outline.stroke()
            let label = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 15, weight: .bold),
                .foregroundColor: NSColor.black,
            ])
            let size = label.size()
            label.draw(at: CGPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func readings() -> [SystemStatsSnapshot] {
        let gigabyte: UInt64 = 1 << 30
        return (0..<SystemStatsHistory.capacity).map { index in
            let phase = Double(index) / 5
            return SystemStatsSnapshot(
                cpuUsage: 27,
                memoryUsedBytes: 13 * gigabyte,
                memoryTotalBytes: 24 * gigabyte,
                networkDownRate: 1_400_000 + 900_000 * sin(phase),
                networkUpRate: 320_000 + 180_000 * cos(phase * 1.3))
        }
    }

    private static func calendar(now: Date) -> DockCalendarSnapshot {
        DockCalendarSnapshot(access: .granted, events: [
            DockCalendarEvent(
                title: "Sample event",
                start: now.addingTimeInterval(51 * 60),
                end: now.addingTimeInterval(111 * 60)),
        ])
    }
}
