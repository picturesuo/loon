// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// Which app macOS opens web links with, and the request to change it. macOS keeps this choice, not the library.
@MainActor
protocol WebLinkHandlers: AnyObject {
    /// The bundle identifier of the app macOS opens `scheme` links with, nil when it names none.
    func handler(forScheme scheme: String) -> String?
    /// The bundle identifier macOS keeps as the choice for `scheme` links, even when no app with it is installed
    /// any more (an app that changed its identifier), nil when none was chosen.
    func chosenHandler(forScheme scheme: String) -> String?
    /// Asks macOS to open `scheme` links with the app at `app`. macOS shows its own confirmation and changes nothing
    /// unless the person agrees there; this throws when they keep their browser or the change fails.
    func makeHandler(_ app: URL, forScheme scheme: String) async throws
}

/// The Mac's real choice, through LaunchServices.
@MainActor
final class SystemWebLinkHandlers: WebLinkHandlers {
    func handler(forScheme scheme: String) -> String? {
        // LaunchServices answers from the scheme; the host is never contacted.
        guard let link = URL(string: "\(scheme)://example.com/"),
              let app = NSWorkspace.shared.urlForApplication(toOpen: link) else { return nil }
        return Bundle(url: app)?.bundleIdentifier
    }

    func chosenHandler(forScheme scheme: String) -> String? {
        (LaunchServicesChoice() as ChosenHandlerReading).chosenHandler(forScheme: scheme)
    }

    func makeHandler(_ app: URL, forScheme scheme: String) async throws {
        try await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: scheme)
    }
}

private protocol ChosenHandlerReading {
    func chosenHandler(forScheme scheme: String) -> String?
}

/// `NSWorkspace` answers with an installed app only, so once the app under the earlier identifier is replaced it
/// names whichever browser macOS falls back to. LaunchServices' own record still names the identifier chosen, and
/// only this deprecated call reads it; reached through the protocol, the call stays out of the build's warnings.
private struct LaunchServicesChoice: ChosenHandlerReading {
    @available(macOS, deprecated: 12.0)
    func chosenHandler(forScheme scheme: String) -> String? {
        LSCopyDefaultHandlerForURLScheme(scheme as CFString)?.takeRetainedValue() as String?
    }
}

/// For hidden runs: they never show anything, so they never raise macOS's confirmation or read the Mac's choice.
@MainActor
final class NoWebLinkHandlers: WebLinkHandlers {
    struct Refused: LocalizedError {
        var errorDescription: String? { "A hidden run never changes the default browser." }
    }
    func handler(forScheme scheme: String) -> String? { nil }
    func chosenHandler(forScheme scheme: String) -> String? { nil }
    func makeHandler(_ app: URL, forScheme scheme: String) async throws { throw Refused() }
}

/// Whether Loon is the Mac's default browser, and asking macOS to make it so (Loon > Make Loon the Default
/// Browser… and the sidebar's offer).
@MainActor
final class DefaultBrowser {
    /// Loon is the default browser when macOS opens links of both schemes with it.
    nonisolated static let schemes = ["http", "https"]

    /// The app macOS is asked to open links with: the running bundle.
    let app: URL
    let identifier: String?
    /// Whether the app's Info.plist claims both schemes. macOS lists only such an app as a browser, and a copy
    /// without them (`scripts/background-check.sh` makes one) cannot be chosen.
    let declaresWebLinks: Bool
    let handlers: WebLinkHandlers
    /// Where the answer to the offer made again after the identifier changed is kept: the app's preferences, since
    /// the default browser is the Mac's choice, not one library's.
    let preferences: UserDefaults

    init(app: URL, identifier: String?, info: [String: Any]?, handlers: WebLinkHandlers, preferences: UserDefaults = .standard) {
        self.app = app
        self.identifier = identifier
        declaresWebLinks = Self.declaresWebLinks(info)
        self.handlers = handlers
        self.preferences = preferences
    }

    convenience init(bundle: Bundle, handlers: WebLinkHandlers) {
        self.init(app: bundle.bundleURL, identifier: bundle.bundleIdentifier, info: bundle.infoDictionary, handlers: handlers)
    }

    nonisolated static let renameOfferEndedKey = "DefaultBrowserOfferAfterRenameEnded"

    /// Whether macOS's choice of browser still names the app's earlier bundle identifier, which it had before
    /// (`StorageNames.earlierIdentifier`): links then no longer open in Loon.
    var namesEarlierIdentifier: Bool {
        guard let earlier = StorageNames.earlierIdentifier(of: identifier)?.lowercased() else { return false }
        return Self.schemes.contains { handlers.chosenHandler(forScheme: $0)?.lowercased() == earlier }
    }

    /// Whether to make the offer again, once, for a Mac whose choice still names the earlier identifier, even in a
    /// library whose offer was answered.
    var offersAgainAfterRename: Bool { namesEarlierIdentifier && !preferences.bool(forKey: Self.renameOfferEndedKey) }

    /// The person answered the offer made again after the identifier changed.
    func endOfferAfterRename() {
        if namesEarlierIdentifier { preferences.set(true, forKey: Self.renameOfferEndedKey) }
    }

    /// Whether an Info.plist's `CFBundleURLTypes` claim every one of `schemes`.
    nonisolated static func declaresWebLinks(_ info: [String: Any]?) -> Bool {
        let types = info?["CFBundleURLTypes"] as? [[String: Any]] ?? []
        let claimed = Set(types.flatMap { ($0["CFBundleURLSchemes"] as? [String] ?? []).map { $0.lowercased() } })
        return Set(schemes).isSubset(of: claimed)
    }

    /// Read from macOS each time, since the person can change it in System Settings while Loon runs.
    var isDefault: Bool {
        guard let identifier else { return false }
        // LaunchServices compares bundle identifiers without case.
        return Self.schemes.allSatisfy { handlers.handler(forScheme: $0)?.lowercased() == identifier.lowercased() }
    }

    var canAsk: Bool { declaresWebLinks && !isDefault }

    /// Asks macOS for each scheme that does not open in Loon yet, in order, stopping at the first the person keeps:
    /// when macOS changed both with the first answer, it asks once. Returns whether Loon is the default afterwards.
    func ask() async throws -> Bool {
        guard canAsk else { return isDefault }
        for scheme in Self.schemes where handlers.handler(forScheme: scheme)?.lowercased() != identifier?.lowercased() {
            try await handlers.makeHandler(app, forScheme: scheme)
        }
        return isDefault
    }
}

extension BrowserApplication {
    /// Shows the sidebar's offer to make Loon the default browser in every window, unless this library's offer was
    /// answered, Loon cannot be chosen or already is the default. A Mac whose choice still names the app's earlier
    /// bundle identifier is offered once more whatever the library says. The launch calls it once its first window shows.
    func startDefaultBrowserOffer() {
        guard !store.defaultBrowserOfferEnded || defaultBrowser.offersAgainAfterRename, defaultBrowser.declaresWebLinks,
              !defaultBrowser.isDefault else { return }
        offersDefaultBrowser = true
        windows.forEach { $0.sidebar.updateFooter() }
    }

    /// The person answered the offer, from the sidebar, the menu or the welcome: it goes from every window and, saved
    /// in the library, does not come back. A library that cannot be written makes it again at the next launch.
    func endDefaultBrowserOffer() {
        if !store.defaultBrowserOfferEnded { try? store.endDefaultBrowserOffer() }
        if offersDefaultBrowser { defaultBrowser.endOfferAfterRename() }
        guard offersDefaultBrowser else { return }
        offersDefaultBrowser = false
        windows.forEach { $0.sidebar.updateFooter() }
    }

    /// Whether Loon can be made the default browser now: not while macOS's confirmation from an earlier request
    /// is up, which the request counts from the click, before its task first runs.
    var canAskForDefaultBrowser: Bool { defaultBrowserRequest == nil && defaultBrowser.canAsk }

    /// Asks macOS to make Loon the default browser and says in `window` when it did. The person keeping their
    /// browser in macOS's confirmation is their answer, so nothing more is said then.
    func makeDefaultBrowser(from window: BrowserWindowController?) {
        endDefaultBrowserOffer()
        guard canAskForDefaultBrowser else { return }
        let request = Task { [defaultBrowser] in try await defaultBrowser.ask() }
        defaultBrowserRequest = request
        settingsDidChange()
        Task { [weak self, weak window] in
            let result = await request.result
            guard let self, defaultBrowserRequest == request else { return }
            defaultBrowserRequest = nil
            settingsDidChange()
            switch result {
            case .success(true): window?.sidebar.showNotice("Links from other apps now open in Loon.", style: .info)
            case .success(false): break
            case .failure(let error as CocoaError) where error.code == .userCancelled: break
            case .failure(let error):
                window?.sidebar.showNotice("Loon couldn’t become the default browser: \(error.localizedDescription)", style: .error)
            }
        }
    }
}
