// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import LoonChromium
import LoonCore
import LoonExtensions
import Foundation
import WebKit

/// The live side of one core profile: its persistent WebKit data store, named by the core
/// `ProfileID`, and its extension host. Every tab and every popup in the profile shares the
/// store, and every web view configuration is attached to the host before the view exists.
/// A Chromium profile's pages use its Chromium storage instead (`chromiumContext`), and it has no
/// extension host yet.
@MainActor
public final class BrowserProfile {
    public let id: ProfileID
    public var identifier: UUID { id.rawValue }
    /// The engine its pages run on, fixed for the profile's life.
    public let engine: BrowserEngine
    public let dataStore: WKWebsiteDataStore
    /// Nil when the host could not start; `extensionError` says why. Browsing still works.
    public let extensions: ExtensionHost?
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
        guard engine.runsExtensions else {
            extensions = nil
            extensionError = "Extensions are not available in Chromium profiles yet."
            return
        }
        do {
            extensions = try ExtensionHost(configuration: .init(
                profileID: id.rawValue, storageDirectory: extensionsDirectory, websiteDataStore: dataStore,
                persistsExtensionStorage: persistsExtensionStorage))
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
        extensionError = nil
    }

    /// The UA suffix Safari-engine browsers send so sites serve their WebKit experience.
    static var applicationNameForUserAgent: String {
        let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        return "Version/\(major).0 Safari/605.1.15"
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

    /// A page's own user content controller, with the scripts every page of the profile runs. A popup's
    /// configuration comes from WebKit sharing its opener's, so it gets one of these too.
    func makeUserContentController() -> WKUserContentController {
        let controller = WKUserContentController()
        controller.addUserScript(PageSleep.textInputScript)
        controller.add(PageSleep.TextInputMessages(), contentWorld: PageSleep.textInputWorld, name: PageSleep.textInputMessage)
        controller.addUserScript(PageMedia.script)
        controller.addScriptMessageHandler(PageMedia.Messages(), contentWorld: PageMedia.world, name: PageMedia.message)
        return controller
    }

    /// Built once; every tab's configuration is a copy, so all of a profile's pages share one WebKit
    /// process pool. A fresh configuration would start a new pool, and each new pool enumerates every
    /// installed font on the main thread during its first load.
    private lazy var baseConfiguration: WKWebViewConfiguration = makeBaseConfiguration()

    private func makeBaseConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        // Attaching only sets the store and controller, so it cannot fail for the profile's own store, nor for a
        // private window's, which is non-persistent by construction.
        try? extensions?.configure(configuration, privateDataStore: isPrivate ? dataStore : nil)
        configuration.applicationNameForUserAgent = Self.applicationNameForUserAgent
        configuration.upgradeKnownHostsToHTTPS = true
        configuration.preferences.isFraudulentWebsiteWarningEnabled = true
        // Pages may only open windows in response to a user gesture.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = true
        if keepsHiddenPagesRunning { configuration.preferences.inactiveSchedulingPolicy = .none }
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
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
        return made
    }
    private var madeChromiumContext: LCRequestContext?

    /// Deletes a profile's WebKit storage. Only valid once no web view uses it.
    public static func removeStorage(identifier: UUID) async throws {
        try await WKWebsiteDataStore.remove(forIdentifier: identifier)
    }
}

extension BrowserEngine {
    /// Whether a profile on this engine runs extensions. Chromium profiles do not yet; whatever offers extensions to a
    /// profile asks this, so bringing extensions to Chromium changes this one place.
    var runsExtensions: Bool { self == .webkit }
}
