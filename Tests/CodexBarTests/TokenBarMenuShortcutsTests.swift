import AppKit
import KeyboardShortcuts
import Testing
@testable import CodexBar

/// The optional shortcuts for the widget menu and the agents menu.
@MainActor
struct TokenBarMenuShortcutsTests {
    private final class SpyMenu: NSMenu {
        var cancelled = 0
        override func cancelTracking() {
            self.cancelled += 1
        }
    }

    /// Stands in for the hot keys, the run loop and the two menus.
    private final class Fake {
        var handlers: [KeyboardShortcuts.Name: @MainActor () -> Void] = [:]
        var pending: [@MainActor () -> Void] = []
        var isBusy = false
        var showsAgents = true
        var openMenus: [String: NSMenu] = [:]
        var presented: [String] = []

        @MainActor
        func make() -> TokenBarMenuShortcuts {
            TokenBarMenuShortcuts(
                targets: [
                    TokenBarMenuShortcuts.Target(
                        name: .tokenBarWidgetsMenu,
                        isAvailable: { true },
                        openMenu: { self.openMenus["widgets"] },
                        present: { self.presented.append("widgets") }),
                    TokenBarMenuShortcuts.Target(
                        name: .tokenBarAgentsMenu,
                        isAvailable: { self.showsAgents },
                        openMenu: { self.openMenus["agents"] },
                        present: { self.presented.append("agents") }),
                ],
                system: TokenBarMenuShortcuts.System(
                    register: { self.handlers[$0] = $1 },
                    unregister: { self.handlers[$0] = nil },
                    isBusy: { self.isBusy },
                    later: { self.pending.append($0) }))
        }

        @MainActor
        func runPending() {
            let work = self.pending
            self.pending = []
            work.forEach { $0() }
        }
    }

    @Test
    func `neither shortcut has keys until the user records some`() {
        for name in [KeyboardShortcuts.Name.tokenBarWidgetsMenu, .tokenBarAgentsMenu] {
            #expect(name.initialShortcut == nil)
            // A dot would be read as a key path and break the recorder.
            #expect(!name.rawValue.contains("."))
        }
    }

    @Test
    func `each shortcut opens its own menu after the key press is over`() {
        let fake = Fake()
        let shortcuts = fake.make()
        shortcuts.update()
        fake.handlers[.tokenBarWidgetsMenu]?()
        #expect(fake.presented.isEmpty)
        fake.runPending()
        fake.handlers[.tokenBarAgentsMenu]?()
        fake.runPending()
        #expect(fake.presented == ["widgets", "agents"])
    }

    @Test
    func `pressing again closes the open menu, and nothing opens on top of another`() {
        let fake = Fake()
        let shortcuts = fake.make()
        shortcuts.update()
        let menu = SpyMenu()
        fake.openMenus["widgets"] = menu
        fake.isBusy = true
        fake.handlers[.tokenBarWidgetsMenu]?()
        #expect(menu.cancelled == 1)
        // The other shortcut, while this menu is open.
        fake.handlers[.tokenBarAgentsMenu]?()
        #expect(menu.cancelled == 1)
        #expect(fake.pending.isEmpty)
        #expect(fake.presented.isEmpty)
    }

    @Test
    func `the same keys for both open one menu, not two in a row`() {
        let fake = Fake()
        let shortcuts = fake.make()
        shortcuts.update()
        fake.handlers[.tokenBarWidgetsMenu]?()
        fake.handlers[.tokenBarAgentsMenu]?()
        fake.runPending()
        #expect(fake.presented == ["widgets"])
    }

    @Test
    func `with Orca agents off the agents keys are left to other apps`() {
        let fake = Fake()
        fake.showsAgents = false
        let shortcuts = fake.make()
        shortcuts.update()
        #expect(Set(fake.handlers.keys) == [.tokenBarWidgetsMenu])

        fake.showsAgents = true
        shortcuts.update()
        #expect(fake.handlers.count == 2)
        // Switched off between the press and the menu.
        fake.handlers[.tokenBarAgentsMenu]?()
        fake.showsAgents = false
        shortcuts.update()
        fake.runPending()
        #expect(fake.presented.isEmpty)

        shortcuts.stop()
        #expect(fake.handlers.isEmpty)
    }

    @Test
    func `every language has the shortcut words`() {
        for language in TokenBarAgentsTextTests.locales {
            for key in ["dock_shortcut_widgets", "dock_shortcut_agents", "dock_shortcuts_footer"] {
                let text = L(key, language: language)
                #expect(!text.isEmpty && text != key && text != L(key, language: "en"), "\(language) \(key)")
            }
        }
    }
}
