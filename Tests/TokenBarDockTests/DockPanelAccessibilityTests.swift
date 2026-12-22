import AppKit
import Testing
@testable import TokenBarDock

@MainActor
struct DockPanelAccessibilityTests {
    /// Holds what an action schedules until the test runs it.
    @MainActor
    private final class Scheduler {
        var actions: [@MainActor () -> Void] = []

        func run() {
            let actions = self.actions
            self.actions = []
            actions.forEach { $0() }
        }
    }

    @Test
    func `pressing the panel through accessibility runs the click after answering`() {
        let view = DockPanelContentView(frame: CGRect(x: 0, y: 0, width: 128, height: 72))
        let scheduler = Scheduler()
        view.scheduleAccessibilityAction = { scheduler.actions.append($0) }
        #expect(!view.accessibilityPerformPress())

        var clicks = 0
        view.onClick = { clicks += 1 }
        #expect(view.accessibilityPerformPress())
        // The click may open a menu that blocks, so it runs after the press has been answered.
        #expect(clicks == 0)
        scheduler.run()
        #expect(clicks == 1)
    }

    @Test
    func `the context menu can be opened without a right click`() {
        let view = DockPanelContentView(frame: CGRect(x: 0, y: 0, width: 128, height: 72))
        let scheduler = Scheduler()
        view.scheduleAccessibilityAction = { scheduler.actions.append($0) }
        #expect(!view.accessibilityPerformShowMenu())

        let menu = NSMenu(title: "Context")
        menu.addItem(withTitle: "Settings…", action: nil, keyEquivalent: "")
        var shown: [NSMenu] = []
        view.menuProvider = { menu }
        view.onShowMenu = { shown.append($0) }
        #expect(view.accessibilityPerformShowMenu())
        #expect(shown.isEmpty)
        scheduler.run()
        #expect(shown.count == 1)
        #expect(shown.first === menu)
    }

    /// An open menu runs the main run loop in its own mode until it closes. What fills it in arrives in main-actor
    /// tasks, so those have to run meanwhile.
    @Test(arguments: [true, false])
    func `a menu opened through accessibility can be filled in while it is open`(isPress: Bool) async {
        // As in the app. Without it the loop runs no tasks in the menu's mode, however the menu was opened.
        _ = NSApplication.shared
        let view = DockWidgetsContentView(frame: CGRect(x: 0, y: 0, width: 300, height: 50))
        let filledIn = await withCheckedContinuation { continuation in
            let openMenu: @MainActor () -> Void = {
                var filledIn = false
                Task { @MainActor in filledIn = true }
                // The limit only ends a wait that would never end.
                let deadline = Date(timeIntervalSinceNow: 60)
                while !filledIn, Date() < deadline {
                    RunLoop.main.run(mode: .eventTracking, before: Date(timeIntervalSinceNow: 0.02))
                }
                continuation.resume(returning: filledIn)
            }
            view.onClick = openMenu
            view.menuProvider = { NSMenu() }
            view.onShowMenu = { _ in openMenu() }
            #expect(isPress ? view.accessibilityPerformPress() : view.accessibilityPerformShowMenu())
        }
        #expect(filledIn)
    }

    @Test
    func `the panel is a floating window that takes key only for a menu`() {
        let window = DockPanelWindow(
            contentRect: CGRect(x: 0, y: 0, width: 128, height: 72),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true)
        #expect(window.accessibilitySubrole() == .floatingWindow)
        #expect(!window.canBecomeKey)
        #expect(!window.canBecomeMain)
        window.acceptsKeyForMenu = true
        #expect(window.canBecomeKey)
        #expect(!window.canBecomeMain)
    }
}
