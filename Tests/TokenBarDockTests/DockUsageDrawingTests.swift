import AppKit
import Foundation
import Testing
@testable import TokenBarDock

/// What the usage panel draws for a credit balance, an out-of-date official logo and the expected-pace mark.
@MainActor
struct DockUsageDrawingTests {
    private static let now = DockUsagePanelLayoutTests.now
    private static let credits = DockCreditBalance(amount: "1,250.5", shortAmount: "1.3K")

    private static func creditsRow(_ id: String = "a", age: TimeInterval = 0) -> DockProviderUsage {
        var provider = DockProviderUsage(
            id: id, name: id, tint: .systemTeal, updatedAt: self.now.addingTimeInterval(-age))
        provider.credits = self.credits
        return provider
    }

    private static func render(_ view: DockUsageContentView) throws -> NSBitmapImageRep {
        let scale = 2
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(view.bounds.width) * scale,
            pixelsHigh: Int(view.bounds.height) * scale,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0))
        rep.size = view.bounds.size
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            if let content = view.contentRect { view.drawContent(in: content) }
        }
        context.flushGraphics()
        return rep
    }

    // MARK: - An empty limit

    /// A solid red bar would read as a full one.
    @Test(arguments: [CGFloat(2), 3, 4])
    func `an empty limit's bar is hollow at every height`(height: CGFloat) throws {
        let scale: CGFloat = 8
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(40 * scale),
            pixelsHigh: Int(height * scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        context.cgContext.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        DockUsagePanelLayoutTests.view(tiles: 6)
            .drawExhaustedTrack(in: CGRect(x: 0, y: 0, width: 40, height: height))
        context.flushGraphics()
        let column = rep.pixelsWide / 2
        let opacity = try (0..<rep.pixelsHigh).map { row in
            try #require(rep.colorAt(x: column, y: row)).alphaComponent
        }
        #expect(opacity.first ?? 0 > 0.9 && opacity.last ?? 0 > 0.9)
        // At least a third of the height shows the faint middle.
        #expect(opacity.filter { $0 < 0.35 }.count * 3 >= opacity.count, "\(height) pt")
    }

    // MARK: - Credits

    @Test
    func `a balance takes both cells only while neither window is reported`() {
        var provider = Self.creditsRow()
        #expect(provider.cell(.session, now: Self.now) == .credits(Self.credits))
        #expect(provider.cell(.weekly, now: Self.now) == .credits(Self.credits))
        provider.weekly = DockUsageWindow(percentLeft: 40)
        #expect(provider.cell(.session, now: Self.now) == .noLimit)
        #expect(provider.cell(.weekly, now: Self.now) == .measured(DockUsageWindow(percentLeft: 40)))
    }

    @Test(arguments: [CGFloat(36), 52, 68])
    func `beside a two icon panel's figures the balance and its label both fit`(tileSize: CGFloat) throws {
        let view = DockUsagePanelLayoutTests.view(
            tiles: 2, tileSize: tileSize, providers: [Self.creditsRow(), DockUsagePanelLayoutTests.provider("b")])
        let layout = try #require(view.sectionLayout)
        let session = try #require(layout.session)
        let weekly = try #require(layout.weekly)
        // The two halves are alike, so both draw the balance or both fall back.
        #expect(abs(session.width - weekly.width) < 0.01)
        let scale = view.metrics.scale
        let width = view.halfLayout(in: session, reservesHeader: false).rows[0].width - 13 * scale
        let texts = try #require(view.creditsTexts(Self.credits, fitting: width, preferredSize: 15 * scale))
        #expect(texts.number.string == "1.3K")
        #expect(texts.label.string == "credits")
        #expect(texts.number.size().width <= width && texts.label.size().width <= width)
    }

    @Test
    func `a balance that cannot be read with its label is not drawn`() {
        let view = DockUsagePanelLayoutTests.view(tiles: 2, providers: [Self.creditsRow()])
        #expect(view.creditsTexts(Self.credits, fitting: 12, preferredSize: 15) == nil)
        let long = DockCreditBalance(amount: "", shortAmount: "123456789012")
        #expect(view.creditsTexts(long, fitting: 40, preferredSize: 15) == nil)
        #expect(view.creditsPlacement(Self.credits, in: CGRect(x: 0, y: 0, width: 50, height: 8), preferredSize: 13)
            == nil)
        #expect(view.creditsPlacement(Self.credits, in: CGRect(x: 0, y: 0, width: 10, height: 40), preferredSize: 13)
            == nil)
    }

    @Test(arguments: [CGFloat(36), 52, 68])
    func `one icon draws the balance over its label, inside its row`(tileSize: CGFloat) throws {
        let view = DockUsagePanelLayoutTests.view(tiles: 1, tileSize: tileSize, providers: [Self.creditsRow()])
        #expect(view.isCompact)
        let scale = view.metrics.scale
        let content = try #require(view.contentRect)
        let row = CGRect(x: 13 * scale, y: 0, width: content.width - 13 * scale, height: content.height - 12 * scale)
        let placement = try #require(view.creditsPlacement(Self.credits, in: row, preferredSize: 13 * scale))
        #expect(placement.numberOrigin.x >= row.minX && placement.labelOrigin.x >= row.minX)
        #expect(placement.numberOrigin.y > placement.labelOrigin.y)
        let drawn = try Self.render(view)
        let dash = DockUsagePanelLayoutTests.view(
            tiles: 1,
            tileSize: tileSize,
            providers: [DockProviderUsage(id: "a", name: "a", tint: .systemTeal, updatedAt: Self.now)])
        #expect(try drawn.tiffRepresentation != Self.render(dash).tiffRepresentation)
    }

    // MARK: - Logos

    @Test(arguments: [1, 2])
    func `an out-of-date row keeps its official logo at full strength`(tiles: Int) throws {
        // Opaque artwork that nothing else on the panel is coloured like.
        let logo = NSImage(size: CGSize(width: 20, height: 20), flipped: false) { rect in
            NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1).setFill()
            rect.fill()
            return true
        }
        func logoPixels(age: TimeInterval, isTemplate: Bool = false) throws -> Int {
            logo.isTemplate = isTemplate
            var provider = DockUsagePanelLayoutTests.provider("a")
            provider.icon = logo
            provider.updatedAt = Self.now.addingTimeInterval(-age)
            let rep = try Self.render(DockUsagePanelLayoutTests.view(tiles: tiles, providers: [provider]))
            var count = 0
            for x in 0..<rep.pixelsWide {
                for y in 0..<rep.pixelsHigh {
                    guard let color = rep.colorAt(x: x, y: y) else { continue }
                    if color.alphaComponent > 0.95, color.redComponent > 0.8, color.greenComponent < 0.3,
                       color.blueComponent > 0.8 { count += 1 }
                }
            }
            return count
        }
        let fresh = try logoPixels(age: 0)
        #expect(fresh > 20)
        #expect(try logoPixels(age: 3600) == fresh)
    }

    // MARK: - Expected pace

    @Test
    func `the pace mark is off by default and follows the bars' direction`() {
        var provider = DockUsagePanelLayoutTests.provider("a")
        provider.session?.pace = DockUsagePace(expectedPercentUsed: 30)
        let view = DockUsagePanelLayoutTests.view(tiles: 2, providers: [provider])
        #expect(view.paceMark(for: provider, .session, now: Self.now) == nil)
        view.snapshot.showsExpectedPace = true
        #expect(view.paceMark(for: provider, .session, now: Self.now) == 0.7)
        #expect(view.paceMark(for: provider, .weekly, now: Self.now) == nil)
        view.snapshot.showsUsed = true
        #expect(view.paceMark(for: provider, .session, now: Self.now) == 0.3)
        // Not from old figures, nor past the reset.
        #expect(view.paceMark(for: provider, .session, now: Self.now.addingTimeInterval(601)) == nil)
        provider.updatedAt = Self.now.addingTimeInterval(8041)
        #expect(view.paceMark(for: provider, .session, now: Self.now.addingTimeInterval(8041)) == nil)
    }

    @Test(arguments: [1, 2])
    func `the pace mark is drawn, and stays within its bar's ends`(tiles: Int) throws {
        var provider = DockUsagePanelLayoutTests.provider("a")
        provider.session?.pace = DockUsagePace(expectedPercentUsed: 50)
        let view = DockUsagePanelLayoutTests.view(tiles: tiles, providers: [provider])
        let without = try Self.render(view).tiffRepresentation
        view.snapshot.showsExpectedPace = true
        #expect(try Self.render(view).tiffRepresentation != without)

        let bar = CGRect(x: 10, y: 4, width: 40, height: 3)
        for fraction in [-1, 0, 0.5, 1, 2] {
            let mark = DockUsageContentView.paceMarkRect(at: fraction, on: bar, scale: 1)
            #expect(mark.minX >= bar.minX && mark.maxX <= bar.maxX)
        }
    }

    @Test
    func `the pace mark setting is off until chosen and is saved`() throws {
        let name = "DockUsageDrawingTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var preferences = DockPanelPreferences.load(from: defaults)
        #expect(!preferences.showsExpectedPace)
        preferences.showsExpectedPace = true
        preferences.save(to: defaults)
        #expect(DockPanelPreferences.load(from: defaults).showsExpectedPace)
    }
}
