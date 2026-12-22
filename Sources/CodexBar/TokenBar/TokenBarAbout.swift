import CodexBarCore
import SwiftUI

/// What Settings → About shows in a Token Bar build in place of upstream's contact links: where this build's source
/// and support are, its privacy statement and licence, whose app it is based on, and that nobody listed there
/// endorses it. The third-party notices are the Acknowledgements row below these links.
///
/// The names are passed into the translated sentences, never written into them: the packaging renames every
/// "CodexBar" in the string tables, which would otherwise turn the attribution into one to Token Bar itself.
enum TokenBarAbout {
    static let upstreamAuthor = "Peter Steinberger"

    struct Link: Equatable {
        let icon: String
        let title: String
        let url: String
    }

    static func links() -> [Link] {
        [
            Link(
                icon: "chevron.left.slash.chevron.right",
                title: L("link_github"),
                url: ProjectLinks.tokenBarRepository),
            Link(
                icon: "exclamationmark.bubble",
                title: L("tokenbar_about_issues"),
                url: ProjectLinks.tokenBarIssues),
            Link(
                icon: "hand.raised",
                title: L("tokenbar_about_privacy"),
                url: ProjectLinks.tokenBarPrivacy),
            Link(
                icon: "doc.text",
                title: L("tokenbar_about_license"),
                url: ProjectLinks.tokenBarLicense),
            Link(
                icon: "arrow.triangle.branch",
                title: L("tokenbar_about_based_on", AppBrand.upstreamName, self.upstreamAuthor),
                url: ProjectLinks.upstreamRepository),
        ]
    }

    /// Shown while the build has no update feed of its own: the app makes no request to find out, so it says so.
    static func noSelfUpdate(appName: String = AppBrand.name) -> String {
        L("tokenbar_about_no_self_update", appName)
    }

    static func latestVersionLink() -> Link {
        Link(
            icon: "arrow.down.circle",
            title: L("tokenbar_about_latest_version"),
            url: ProjectLinks.tokenBarLatestRelease)
    }

    /// "Token Bar changes © 2026 the Token Bar contributors", also at the top of Acknowledgements.
    static func changesCopyright(appName: String = AppBrand.name) -> String {
        L("tokenbar_about_changes_copyright", appName)
    }

    static func footer(appName: String = AppBrand.name) -> String {
        [
            self.changesCopyright(appName: appName),
            // Upstream's own line: "© 2026 Peter Steinberger. MIT License."
            "\(AppBrand.upstreamName) \(L("copyright"))",
            L("tokenbar_about_not_affiliated", AppBrand.upstreamName),
        ].joined(separator: "\n")
    }
}

@MainActor
struct TokenBarAboutLinkRows: View {
    var body: some View {
        ForEach(TokenBarAbout.links(), id: \.url) { link in
            AboutLinkRow(icon: link.icon, title: link.title, url: link.url)
        }
    }
}

/// Settings → About → Updates in a Token Bar build that does not update itself.
@MainActor
struct TokenBarAboutUpdateRows: View {
    var body: some View {
        Text(TokenBarAbout.noSelfUpdate())
            .foregroundStyle(.secondary)
        let link = TokenBarAbout.latestVersionLink()
        AboutLinkRow(icon: link.icon, title: link.title, url: link.url)
    }
}

/// The notices a Token Bar build shows: CodexBar's own licence, which upstream's list of its dependencies has no
/// reason to carry, followed by that list. `Scripts/tokenbar_notices.py` writes the resource from `LICENSE`.
enum TokenBarNotices {
    static let resource = "TokenBarAcknowledgements"

    static func acknowledgements(
        bundle: Bundle = codexBarLocalizationResourceBundle(),
        thirdParty: [Acknowledgement] = Acknowledgement.load()) -> [Acknowledgement]
    {
        Acknowledgement.load(bundle: bundle, resource: self.resource) + thirdParty
    }
}

/// The places upstream code points at CodexBar itself, and what a Token Bar build does there instead.
enum TokenBarUpstreamPointers {
    /// The Homebrew updater reads CodexBar's cask and runs `brew upgrade --cask codexbar`.
    static func usesHomebrewUpdater(
        appBundleURL: URL,
        caskroomURLs: [URL] = InstallOrigin.caskroomURLs,
        isTokenBar: Bool = TokenBarFeatures.isEnabled) -> Bool
    {
        !isTokenBar && InstallOrigin.isHomebrewCask(appBundleURL: appBundleURL, caskroomURLs: caskroomURLs)
    }

    /// Settings → Advanced links the bundled CLI as `codexbar`, the name CodexBar's own CLI has.
    static func offersCLIInstall(isTokenBar: Bool = TokenBarFeatures.isEnabled) -> Bool {
        !isTokenBar
    }

    /// Phrases of provider errors that mean this app. `CodexBarCore` writes them as literals that no string table
    /// holds, so the packaging cannot rename them. The list is explicit because other sentences mean a real CodexBar:
    /// "Update CodexBar on that host", the shared "CodexBar config file", and "CodexBar CLI".
    static let phrasesNamingThisApp = [
        "Update CodexBar or report",
        "update CodexBar or report",
        "Update CodexBar and try again",
        "Install it and restart CodexBar.",
        "reinstall or update CodexBar",
        "than CodexBar can safely process",
        "Open the CodexBar menu and click Refresh",
        "Allow access in CodexBar Settings",
        "re-grant CodexBar access",
        "currently unavailable to CodexBar.",
        "access was denied. CodexBar will back off",
        "CodexBar's Claude OAuth cache is temporarily unavailable",
        "CodexBar tries to auto-accept this",
        "; CodexBar supports version 1.",
        "after CodexBar requested slot",
        "expired and CodexBar cannot read them back",
        "which CodexBar reads only with your",
        "or CodexBar uses the Claude CLI",
        "Refresh CodexBar manually",
        "Click Refresh in the CodexBar menu",
        "log in via the CodexBar menu",
        "from the CodexBar menu (Add / switch account)",
        "allow CodexBar to access Chrome Safe Storage",
        "Enable CodexBar's Antigravity",
        "should use CodexBar's Antigravity",
        "Run `grok login` so CodexBar",
        "CodexBar does not refresh CLI-owned credentials",
        "refresh CodexBar.",
        "refresh CodexBar again.",
        "but CodexBar is not allowed to read them",
        "Grant CodexBar Keychain access",
        "cookie decryption is disabled in CodexBar;",
    ]

    /// `message` with this app's name in the phrases above. Everything else stays as it is.
    static func errorMessage(
        _ message: String,
        appName: String = Self.shownName,
        isTokenBar: Bool = TokenBarBuild.isCurrentProcess) -> String
    {
        guard isTokenBar, message.contains(AppBrand.upstreamName) else { return message }
        return self.phrasesNamingThisApp.reduce(message) { result, phrase in
            result.replacingOccurrences(
                of: phrase,
                with: phrase.replacingOccurrences(of: AppBrand.upstreamName, with: appName))
        }
    }

    static var shownName: String {
        #if DEBUG
        if let shownNameForTesting { return shownNameForTesting }
        #endif
        return AppBrand.name
    }

    #if DEBUG
    /// A test bundle has no app name of its own.
    @TaskLocal static var shownNameForTesting: String?
    #endif
}
