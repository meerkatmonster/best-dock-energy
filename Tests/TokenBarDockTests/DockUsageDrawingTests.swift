import AppKit
import Foundation
import Testing
@testable import TokenBarDock

/// What the usage panel draws for a credit balance.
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
}
