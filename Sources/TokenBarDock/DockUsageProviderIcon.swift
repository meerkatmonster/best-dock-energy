import AppKit

/// The provider icon at the start of each row.
extension DockUsageContentView {
    func drawIcon(for provider: DockProviderUsage, in rect: CGRect) {
        // The panel is always dark (every background style sets darkAqua), whatever the system appearance, so icons
        // that pick a variant by appearance, and the template tint below, must draw as on dark.
        guard let dark = NSAppearance(named: .darkAqua) else {
            self.drawIconInCurrentAppearance(for: provider, in: rect)
            return
        }
        dark.performAsCurrentDrawingAppearance {
            self.drawIconInCurrentAppearance(for: provider, in: rect)
        }
    }

    private func drawIconInCurrentAppearance(for provider: DockProviderUsage, in rect: CGRect) {
        guard let image = provider.icon, image.size.width > 0, image.size.height > 0 else {
            // No artwork: a dot in the provider's colour still tells the rows apart.
            let side = rect.width * 0.62
            provider.tint.setFill()
            NSBezierPath(ovalIn: CGRect(
                x: rect.midX - side / 2,
                y: rect.midY - side / 2,
                width: side,
                height: side)).fill()
            return
        }

        let fit = min(rect.width / image.size.width, rect.height / image.size.height)
        let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
        let target = CGRect(
            x: rect.midX - size.width / 2,
            y: rect.midY - size.height / 2,
            width: size.width,
            height: size.height)

        guard image.isTemplate, let context = NSGraphicsContext.current?.cgContext else {
            image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1)
            return
        }
        // Tint the template inside its own layer so the fill only lands on the glyph's pixels.
        context.saveGState()
        context.beginTransparencyLayer(in: target, auxiliaryInfo: nil)
        image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1)
        NSColor.labelColor.withAlphaComponent(0.9).setFill()
        target.fill(using: .sourceAtop)
        context.endTransparencyLayer()
        context.restoreGState()
    }
}
