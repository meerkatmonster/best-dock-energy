import AppKit
import KeyboardShortcuts
import SwiftUI

extension KeyboardShortcuts.Name {
    /// Opens the widget menu. Unset until the user records one.
    static let tokenBarWidgetsMenu = Self("tokenBarWidgetsMenu")
    /// Opens the Orca agents menu. Unset until the user records one.
    static let tokenBarAgentsMenu = Self("tokenBarAgentsMenu")
}

/// The two optional shortcuts that open the panels' menus from the keyboard.
///
/// Pressing one while its menu is open closes the menu. Pressing one while any other menu or a dialog is open does
/// nothing, so menus never nest. A shortcut whose menu is not on offer is not registered, so its keys keep doing
/// what they do in other apps.
@MainActor
final class TokenBarMenuShortcuts {
    struct Target {
        let name: KeyboardShortcuts.Name
        let isAvailable: @MainActor () -> Bool
        /// The menu while it is open.
        let openMenu: @MainActor () -> NSMenu?
        /// Shows the menu and returns once it has closed.
        let present: @MainActor () -> Void
    }

    /// What the shortcuts need of the system, injectable for tests.
    struct System {
        var register: @MainActor (KeyboardShortcuts.Name, @escaping @MainActor () -> Void) -> Void
        var unregister: @MainActor (KeyboardShortcuts.Name) -> Void
        /// Another menu is tracking or a dialog is up.
        var isBusy: @MainActor () -> Bool
        /// Runs the work once the key press has been dealt with.
        var later: @MainActor (@escaping @MainActor () -> Void) -> Void

        static let live = System(
            register: { name, action in
                KeyboardShortcuts.onKeyUp(for: name) {
                    // KeyboardShortcuts calls back on the main event loop, while a menu tracks too.
                    MainActor.assumeIsolated { action() }
                }
            },
            unregister: { KeyboardShortcuts.removeHandler(for: $0) },
            isBusy: { RunLoop.main.currentMode == .eventTracking || NSApp.modalWindow != nil },
            later: { work in
                RunLoop.main.perform(inModes: [.default]) {
                    MainActor.assumeIsolated { work() }
                }
            })
    }

    private let targets: [Target]
    private let system: System
    private var registered: Set<KeyboardShortcuts.Name> = []
    /// From an accepted press until its menu has closed.
    private var isPresenting = false

    init(targets: [Target], system: System = .live) {
        self.targets = targets
        self.system = system
    }

    /// Registers the shortcuts whose menus are on offer and drops the others.
    func update() {
        for target in self.targets {
            let isAvailable = target.isAvailable()
            guard isAvailable != self.registered.contains(target.name) else { continue }
            if isAvailable {
                self.registered.insert(target.name)
                self.system.register(target.name) { [weak self] in self?.pressed(target) }
            } else {
                self.registered.remove(target.name)
                self.system.unregister(target.name)
            }
        }
    }

    func stop() {
        self.registered.forEach(self.system.unregister)
        self.registered = []
    }

    private func pressed(_ target: Target) {
        if let menu = target.openMenu() {
            menu.cancelTracking()
            return
        }
        guard !self.isPresenting, !self.system.isBusy() else { return }
        self.isPresenting = true
        self.system.later { [weak self] in
            guard let self else { return }
            defer { self.isPresenting = false }
            guard self.registered.contains(target.name) else { return }
            target.present()
        }
    }
}

/// Settings → Dock: records the shortcuts. The agents menu's is offered only while Orca agents are shown.
struct TokenBarMenuShortcutsSection: View {
    let showsAgents: Bool

    var body: some View {
        Section {
            LabeledContent(L("dock_shortcut_widgets")) {
                OpenMenuShortcutRecorder(name: .tokenBarWidgetsMenu)
            }
            if self.showsAgents {
                LabeledContent(L("dock_shortcut_agents")) {
                    OpenMenuShortcutRecorder(name: .tokenBarAgentsMenu)
                }
            }
        } header: {
            Text(L("section_keyboard_shortcut"))
                .accessibilityAddTraits(.isHeader)
        } footer: {
            Text(L("dock_shortcuts_footer"))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
