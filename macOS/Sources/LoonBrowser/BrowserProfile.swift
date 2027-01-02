// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import LoonChromium
import LoonCore
import LoonExtensions
import LoonWebKit
import Foundation
import WebKit

/// The live side of one core profile: its persistent WebKit data store, named by the core
/// `ProfileID`, and its extension host. Every tab and every popup in the profile shares the
/// store, and every web view configuration is attached to the host before the view exists.
/// A Chromium profile's pages use its Chromium storage instead (`chromiumContext`), and Chromium runs its
/// extensions (`chromiumExtensions`) instead of WebKit.
@MainActor
public final class BrowserProfile {
    public let id: ProfileID
    public var identifier: UUID { id.rawValue }
    /// The engine its pages run on, fixed for the profile's life.
    public let engine: BrowserEngine
    public let dataStore: WKWebsiteDataStore
    /// Nil when the host could not start, or for a Chromium profile; `extensionError` says why. Browsing still works.
    public let extensions: ExtensionHost?
    /// A Chromium profile's extensions, which Chromium runs; nil for a WebKit profile, or when its install list could
    /// not be read (`extensionError`).
    public let chromiumExtensions: ChromiumExtensionHost?
    /// How `chromiumExtensions` changes what Chromium runs.
    let chromiumExtensionManager: ChromiumExtensionManager?
    /// What shows `chromiumExtensions` in the windows: their toolbar buttons, popups and the tabs they see.
    weak var chromiumExtensionCoordinator: ChromiumExtensionCoordinator?
    /// The profile's extensions, whichever engine runs them.
    public var extensionStore: (any ProfileExtensions)? { extensions ?? chromiumExtensions }
    public let extensionError: String?
    /// Host-owned extension packages and the install list for this profile.
    public let extensionsDirectory: URL
    /// Whether its pages' web content processes stay runnable while their windows are not
    /// visible. Hidden runs (UI tests, background checks) never show a window, so WebKit's
    /// default would suspend every page there, and a suspended page answers snapshots and
    /// close requests only once something resumes it.
    public let keepsHiddenPagesRunning: Bool
    /// True for a private window's profile: its WebKit website data store is non-persistent, and `extensions` is
    /// the host of the profile the window was opened from, which this profile neither started nor may unload.
    public let isPrivate: Bool

    /// - Parameter extensionsDirectory: per-profile directory the extension host owns.
    /// - Parameter persistsExtensionStorage: keep `storage.local` and similar across launches.
    /// - Parameter keepsHiddenPagesRunning: for hidden runs only; shown windows keep WebKit's default.
    public init(id: ProfileID, engine: BrowserEngine = .webkit, extensionsDirectory: URL,
                persistsExtensionStorage: Bool = true, keepsHiddenPagesRunning: Bool = false) {
        self.id = id
        self.engine = engine
        self.keepsHiddenPagesRunning = keepsHiddenPagesRunning
        self.extensionsDirectory = extensionsDirectory
        isPrivate = false
        dataStore = WKWebsiteDataStore(forIdentifier: id.rawValue)
        guard engine == .webkit else {
            extensions = nil
            let manager = ChromiumExtensionManager(bridgeFolder: extensionsDirectory.appending(path: "bridge"))
            chromiumExtensionManager = manager
            do {
                chromiumExtensions = try ChromiumExtensionHost(configuration: .init(storageDirectory: extensionsDirectory),
                                                               engine: manager)
                extensionError = nil
            } catch {
                chromiumExtensions = nil
                extensionError = error.localizedDescription
            }
            manager.context = { [weak self] in self?.chromiumContext }
            return
        }
        chromiumExtensions = nil
        chromiumExtensionManager = nil
        do {
            extensions = try ExtensionHost(configuration: .init(
                profileID: id.rawValue, storageDirectory: extensionsDirectory, websiteDataStore: dataStore,
                persistsExtensionStorage: persistsExtensionStorage,
                applicationNameForUserAgent: Self.extensionPagesBrowserName))
            extensionError = nil
        } catch {
            extensions = nil
            extensionError = error.localizedDescription
        }
    }

    /// A private window's profile: a store of its own that WebKit keeps only in memory, so it shares no cookies,
    /// caches or site data with any profile or other private window and is gone once its last web view goes.
    /// `extensions` is the opening profile's host; WebKit runs an extension in this store's pages only when
    /// it was opted into private windows (`ExtensionHost.setPrivateBrowsingAccess`). `extensionsDirectory`
    /// is never created or read for files; it only names where the window's in-memory icons would live. Its pages
    /// run on WebKit, whatever the opening profile's engine.
    public init(privateWindowWith id: ProfileID, extensions: ExtensionHost?, extensionsDirectory: URL,
                keepsHiddenPagesRunning: Bool = false) {
        self.id = id
        engine = .webkit
        self.keepsHiddenPagesRunning = keepsHiddenPagesRunning
        self.extensionsDirectory = extensionsDirectory
        isPrivate = true
        dataStore = .nonPersistent()
        self.extensions = extensions
        chromiumExtensions = nil
        chromiumExtensionManager = nil
        extensionError = nil
    }

    /// A configuration for a new top-level tab in this profile, already attached to the
    /// profile's extensions. Popups do not use this: WebKit hands them the opener's
    /// configuration, so they stay in the same profile and extension controller.
    public func makeConfiguration() -> WKWebViewConfiguration {
        let configuration = baseConfiguration.copy() as! WKWebViewConfiguration
        // A copy shares the base's controller; each page gets its own so the ad and tracker blocker can leave one
        // page's site out (`ContentBlocking`).
        configuration.userContentController = makeUserContentController()
        return configuration
    }

    func installScripts(on controller: WKUserContentController) {
        controller.addUserScript(PageSleep.textInputScript)
        controller.addUserScript(PageMedia.script)
        controller.addUserScript(PageContextMenu.script)
        // A private window keeps nothing, so it neither makes nor uses passkeys.
        if !isPrivate { PagePasskeys.scripts.forEach(controller.addUserScript) }
        // A private window fills saved passwords too, and never saves one (`PagePasswords`).
        controller.addUserScript(PageWebKitPasswords.script)
    }

    /// A page's own user content controller, with the scripts every page of the profile runs. A popup's
    /// configuration comes from WebKit sharing its opener's, so it gets one of these too.
    func makeUserContentController() -> WKUserContentController {
        let controller = WKUserContentController()
        installScripts(on: controller)
        controller.add(PageSleep.TextInputMessages(), contentWorld: PageSleep.textInputWorld, name: PageSleep.textInputMessage)
        controller.addScriptMessageHandler(PageMedia.Messages(), contentWorld: PageMedia.world, name: PageMedia.message)
        if !isPrivate {
            controller.addScriptMessageHandler(PagePasskeys.Messages(), contentWorld: PagePasskeys.world, name: PagePasskeys.message)
        }
        controller.add(PageWebKitPasswords.Messages(), contentWorld: PageWebKitPasswords.world, name: PageWebKitPasswords.message)
        controller.add(PageContextMenu.Messages(), contentWorld: PageContextMenu.world, name: PageContextMenu.message)
        controller.add(PageWebView.WaitingScriptMessages(), contentWorld: .defaultClient, name: PageWebView.WaitingScriptMessages.name)
        return controller
    }

    /// Built once; every tab's configuration is a copy, so all of a profile's pages share one WebKit
    /// process pool. A fresh configuration would start a new pool, and each new pool enumerates every
    /// installed font on the main thread during its first load.
    private lazy var baseConfiguration: WKWebViewConfiguration = makeBaseConfiguration()

    private func makeBaseConfiguration() -> WKWebViewConfiguration {
        let configuration = WebKitPage.makeConfiguration(dataStore: dataStore)
        // Attaching only sets the store and controller, so it cannot fail for the profile's own store, nor for a
        // private window's, which is non-persistent by construction.
        try? extensions?.configure(configuration, privateDataStore: isPrivate ? dataStore : nil)
        if keepsHiddenPagesRunning { configuration.preferences.inactiveSchedulingPolicy = .none }
        return configuration
    }

    /// The profile's Chromium storage, made when its first page needs it, which starts the engine; nil for a
    /// WebKit profile, or when Chromium could not start (`ChromiumEngine.startError`).
    var chromiumContext: LCRequestContext? {
        guard engine == .chromium else { return nil }
        if let made = madeChromiumContext { return made }
        guard ChromiumEngine.start(), let made = LCRequestContext(cachePath: ChromiumEngine.cacheFolder(of: id).path) else {
            return nil
        }
        madeChromiumContext = made
        onChromiumContextMade?()
        onChromiumContextMade = nil
        return made
    }
    private var madeChromiumContext: LCRequestContext?
    /// Runs once, when `chromiumContext` is first made.
    var onChromiumContextMade: (() -> Void)?
    /// In safe mode, the work turning off the extensions Chromium started with the engine; a page loads only once
    /// it is done.
    var chromiumLoadsWait: Task<Void, Never>?

    /// Sets each of `cookies` the profile's store does not already hold under the same name, domain and path, and
    /// returns those it set. A cookie Loon already has is left as it is, so a site the person signed in to in Loon
    /// keeps that sign-in.
    func addCookies(_ cookies: [HTTPCookie]) async -> [HTTPCookie] {
        let store = dataStore.httpCookieStore
        var held = Set(await store.allCookies().map(CookieKey.init))
        var added: [HTTPCookie] = []
        for cookie in cookies where held.insert(CookieKey(cookie)).inserted {
            await store.setCookie(cookie)
            added.append(cookie)
        }
        return added
    }

    /// Deletes `cookies` from the profile's store, by name, domain and path.
    func removeCookies(_ cookies: [HTTPCookie]) async {
        let store = dataStore.httpCookieStore
        for cookie in cookies { await store.deleteCookie(cookie) }
    }

    /// Gives every cookie a site set without an end date the end date `end`, then calls `done`: WebKit never saves
    /// such a cookie, so a sign-in kept in one would end when Loon quits. Handlers rather than `async`, since
    /// WebKit calls them even when the quit was asked for inside a main-queue block, which holds back every main actor
    /// task until AppKit has its answer.
    func keepSessionCookies(until end: Date, then done: @escaping @MainActor () -> Void) {
        let store = dataStore.httpCookieStore
        store.getAllCookies { cookies in
            let kept = cookies.compactMap { Self.sessionCookie($0, keptUntil: end) }
            guard !kept.isEmpty else { return done() }
            var left = kept.count
            for cookie in kept {
                store.setCookie(cookie) {
                    left -= 1
                    if left == 0 { done() }
                }
            }
        }
    }

    /// What a WebKit profile's extension pages call their browser: Chrome, in Chrome's own form, at the version of
    /// the Chromium Loon ships. Extensions read it to tell which browser they run in: with no name Bitwarden's
    /// background stopped at start, and with Chrome's it got further than with Safari's. Tabs are left as they were.
    static let extensionPagesBrowserName = "Chrome/\(LCEngine.chromiumMajorVersion).0.0.0 Safari/537.36"

    /// `cookie` with the end date `end`, or nil when it already has one. Nil too for a cookie WebKit keeps apart for
    /// each site that embeds it: Foundation names that site only under a key it does not document, so nothing promises
    /// that a copy stays tied to it.
    static func sessionCookie(_ cookie: HTTPCookie, keptUntil end: Date) -> HTTPCookie? {
        guard cookie.isSessionOnly, var properties = cookie.properties,
              properties[HTTPCookiePropertyKey("StoragePartition")] == nil else { return nil }
        properties[.discard] = nil
        properties[.expires] = end
        return HTTPCookie(properties: properties)
    }

    /// What tells two cookies apart in a store.
    struct CookieKey: Hashable {
        var name: String
        var domain: String
        var path: String
        init(_ cookie: HTTPCookie) {
            name = cookie.name
            domain = cookie.domain.lowercased()
            path = cookie.path
        }
    }

    /// Deletes a profile's WebKit storage. Only valid once no web view uses it.
    public static func removeStorage(identifier: UUID) async throws {
        try await WKWebsiteDataStore.remove(forIdentifier: identifier)
    }
}
