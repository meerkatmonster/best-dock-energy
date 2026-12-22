import AppKit
import Testing
@testable import TokenBarDock

@MainActor
struct DockFigureFontTests {
    @Test
    func `a kept font is the one that would be made`() {
        let fonts = DockFigureFonts()
        for size in stride(from: 5.0, through: 40, by: 0.35) {
            for weight in [NSFont.Weight.regular, .medium, .semibold, .bold] {
                let first = fonts.font(ofSize: size, weight: weight)
                #expect(first === fonts.font(ofSize: size, weight: weight))
                #expect(first == DockFigureFonts.make(size: size, weight: weight))
            }
        }
    }

    @Test
    func `resizing a panel through many sizes keeps a bounded number of fonts`() {
        let fonts = DockFigureFonts()
        for step in 0..<1000 {
            _ = fonts.font(ofSize: 8 + CGFloat(step) / 100, weight: .bold)
            #expect(fonts.count <= DockFigureFonts.capacity)
        }
    }

    @Test
    func `a change of language, installed fonts or accessibility display makes the fonts again`() {
        let notifications = NotificationCenter()
        let workspace = NotificationCenter()
        let fonts = DockFigureFonts(notifications: notifications, workspaceNotifications: workspace)
        for (center, name) in [
            (notifications, NSLocale.currentLocaleDidChangeNotification),
            (notifications, NSFont.fontSetChangedNotification),
            (workspace, NSWorkspace.accessibilityDisplayOptionsDidChangeNotification),
        ] {
            _ = fonts.font(ofSize: 12, weight: .bold)
            #expect(fonts.count == 1)
            center.post(name: name, object: nil)
            #expect(fonts.isEmpty, "\(name.rawValue)")
        }
    }
}
