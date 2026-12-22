import AppKit
import SwiftUI

/// The first-launch window of a fresh install: what the panels are, why Accessibility helps, and the choice.
///
/// It is an ordinary window, not a dialog: the panels and the menu bar work behind it. Closing it is Not Now.
@MainActor
final class TokenBarWelcomePresenter: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var onAnswer: (@MainActor (Bool) -> Void)?
    /// Puts the window in front. Tests keep it off the screen.
    private let present: @MainActor (NSWindow) -> Void
    /// The app's icon. A test program has none of its own, and macOS may never answer when asked for one: it does not
    /// on GitHub's Macs.
    private let icon: @MainActor () -> NSImage

    init(
        present: @escaping @MainActor (NSWindow) -> Void = TokenBarWelcomePresenter.bringToFront,
        icon: @escaping @MainActor () -> NSImage = { NSApp?.applicationIconImage ?? NSImage() })
    {
        self.present = present
        self.icon = icon
    }

    var isShown: Bool {
        self.window != nil
    }

    var windowForTesting: NSWindow? {
        self.window
    }

    /// Shows the window; `onAnswer` runs once, with whether the user chose Allow.
    func show(onAnswer: @escaping @MainActor (Bool) -> Void) {
        guard self.window == nil else { return }
        self.onAnswer = onAnswer
        let host = NSHostingController(rootView: TokenBarWelcomeView(icon: self.icon()) { [weak self] allows in
            self?.answer(allows)
        })
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.title = L("dock_welcome_title")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.delegate = self
        window.center()
        self.window = window
        self.present(window)
    }

    /// Takes the window away without an answer: the app is quitting, or the question has settled itself.
    func dismiss() {
        self.onAnswer = nil
        let window = self.window
        self.window = nil
        window?.delegate = nil
        window?.close()
    }

    private func answer(_ allows: Bool) {
        let onAnswer = self.onAnswer
        self.dismiss()
        onAnswer?(allows)
    }

    func windowWillClose(_: Notification) {
        self.answer(false)
    }

    /// The app has no Dock icon, so it is made active or the window would open behind the others.
    static func bringToFront(_ window: NSWindow) {
        guard !SettingsStore.isRunningTests else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

struct TokenBarWelcomeView: View {
    static let width: CGFloat = 440

    let icon: NSImage
    let onAnswer: @MainActor (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: self.icon)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                Text(L("dock_welcome_title"))
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
            }
            self.row("dock.rectangle", L("dock_welcome_panels"))
            self.row("accessibility", L("dock_welcome_accessibility"))
            Text(L("dock_welcome_later"))
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("dock_welcome_not_now")) { self.onAnswer(false) }
                    .keyboardShortcut(.cancelAction)
                Button(L("dock_welcome_allow")) { self.onAnswer(true) }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: Self.width)
    }

    private func row(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 26)
                .accessibilityHidden(true)
            Text(text)
        }
    }
}
