// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonExtensions
import WebKit
import XCTest

/// Runs real WebKit extension scenarios without touching the user's desktop.
///
/// - The process never activates (activation policy `.prohibited`).
/// - Web views live in a borderless window parked far off screen that is never ordered front.
/// - Every profile gets a fresh, uniquely identified data store that is deleted at teardown.
/// - Pages come from a loopback server owned by the test.
@MainActor
final class EngineHarness {
    final class Profile {
        let id: UUID
        let storeID: UUID
        let storageDirectory: URL
        let host: ExtensionHost
        let shell: TestShell
        let window: ExtensionWindow

        init(id: UUID, storeID: UUID, storageDirectory: URL, host: ExtensionHost, shell: TestShell, window: ExtensionWindow) {
            self.id = id
            self.storeID = storeID
            self.storageDirectory = storageDirectory
            self.host = host
            self.shell = shell
            self.window = window
        }
    }

    let server: LocalHTTPServer
    let baseURL: URL
    let root: URL
    let hiddenWindow: NSWindow
    private(set) var profiles: [Profile] = []
    private var webViews: [WKWebView] = []
    private var navigationDelegates: [NavigationWaiter] = []
    private var storeIDs: Set<UUID> = []

    static let fixtures = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!

    static func fixture(_ name: String) -> URL {
        fixtures.appending(path: name, directoryHint: .isDirectory)
    }

    init(routes: [String: LocalHTTPServer.Response] = [:]) async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        var allRoutes = Self.defaultRoutes
        allRoutes.merge(routes) { _, new in new }
        server = try LocalHTTPServer(routes: allRoutes)
        baseURL = try await server.start()
        root = FileManager.default.temporaryDirectory.appending(path: "loon-extensions-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        hiddenWindow = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: 1024, height: 768),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        hiddenWindow.isReleasedWhenClosed = false
    }

    static let defaultRoutes: [String: LocalHTTPServer.Response] = [
        "/page.html": .html("<!doctype html><title>Loon test page</title><h1>Loon test page</h1>"),
        "/other.html": .html("<!doctype html><title>Loon other page</title><h1>Other</h1>"),
        "/dnr.html": .html("""
            <!doctype html><title>DNR page</title>
            <script>window.__dnr = "pending";</script>
            <script src="/dnr-blocked.js" onload="window.__dnr = window.__dnrRan ? 'loaded' : 'loaded-without-run'" onerror="window.__dnr = 'blocked'"></script>
            """),
        "/dnr-blocked.js": .javascript("window.__dnrRan = true;"),
    ]

    func url(_ path: String) -> URL {
        baseURL.appending(path: path.hasPrefix("/") ? String(path.dropFirst()) : path)
    }

    // MARK: Profiles, windows, tabs

    func makeProfile(
        id: UUID = UUID(),
        storeID: UUID? = nil,
        storageDirectory: URL? = nil,
        persistsExtensionStorage: Bool = false,
        backgroundStartupTimeout: Duration = .seconds(10),
        registrationConcurrency: Int = 4,
        applicationNameForUserAgent: String? = nil
    ) throws -> Profile {
        let storeID = storeID ?? UUID()
        storeIDs.insert(storeID)
        TestDataJanitor.shared.track(store: storeID)
        if persistsExtensionStorage { TestDataJanitor.shared.track(controller: id) }
        let storageDirectory = storageDirectory ?? root.appending(path: "profile-\(id.uuidString)", directoryHint: .isDirectory)
        let host = try ExtensionHost(configuration: .init(
            profileID: id,
            storageDirectory: storageDirectory,
            websiteDataStore: WKWebsiteDataStore(forIdentifier: storeID),
            persistsExtensionStorage: persistsExtensionStorage,
            backgroundStartupTimeout: backgroundStartupTimeout,
            registrationConcurrency: registrationConcurrency,
            applicationNameForUserAgent: applicationNameForUserAgent
        ))
        let shell = TestShell()
        host.delegate = shell
        let window = ExtensionWindow()
        try host.openWindow(window)
        let profile = Profile(id: id, storeID: storeID, storageDirectory: storageDirectory, host: host, shell: shell, window: window)
        profiles.append(profile)
        return profile
    }

    /// Creates a hidden web view attached to the profile, wraps it in an extension tab and opens it.
    func openTab(in profile: Profile, window: ExtensionWindow? = nil, privateStore: WKWebsiteDataStore? = nil) throws -> ExtensionTab {
        let webView = try makeWebView(for: profile.host, privateStore: privateStore)
        let tab = ExtensionTab(webView: webView)
        try profile.host.openTab(tab, in: window ?? profile.window)
        return tab
    }

    func makeWebView(for host: ExtensionHost, privateStore: WKWebsiteDataStore? = nil) throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        try host.configure(configuration, privateDataStore: privateStore)
        return hostWebView(WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration))
    }

    @discardableResult
    func hostWebView(_ webView: WKWebView) -> WKWebView {
        let waiter = NavigationWaiter()
        if webView.navigationDelegate == nil {
            webView.navigationDelegate = waiter
            navigationDelegates.append(waiter)
        }
        if webView.frame.isEmpty { webView.frame = NSRect(x: 0, y: 0, width: 400, height: 300) }
        hiddenWindow.contentView?.addSubview(webView)
        webViews.append(webView)
        return webView
    }

    // MARK: Navigation and observation

    func load(_ webView: WKWebView, _ url: URL) async throws {
        guard let waiter = webView.navigationDelegate as? NavigationWaiter else { return XCTFail("web view not hosted by harness") }
        try await waiter.load(url, in: webView)
    }

    func load(_ tab: ExtensionTab, _ path: String) async throws {
        try await load(tab.webView!, url(path))
    }

    /// Polls until `probe` returns a value or the timeout passes. The timeout counts only time the Mac
    /// is awake (SuspendingClock): ContinuousClock keeps running while it sleeps.
    func waitFor<T>(
        _ description: String,
        timeout: Duration = .seconds(15),
        interval: Duration = .milliseconds(100),
        _ probe: () async throws -> T?
    ) async throws -> T {
        let clock = SuspendingClock()
        let deadline = clock.now + timeout
        while true {
            if let value = try await probe() { return value }
            if clock.now >= deadline { throw HarnessError.timeout(description) }
            try await Task.sleep(for: interval)
        }
    }

    func dataset(_ tab: ExtensionTab) async throws -> [String: String] {
        let json = try await tab.webView!.evaluateJavaScript("JSON.stringify(document.documentElement.dataset)") as? String ?? "{}"
        return try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String] ?? [:]
    }

    func json(_ string: String?) -> [String: Any]? {
        guard let string, let data = string.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Runs async JavaScript inside one of the extension's own pages, where `chrome.*` APIs are available.
    func evaluateInExtension(_ host: ExtensionHost, _ id: ExtensionID, _ body: String) async throws -> Any? {
        guard let context = host.controller.extensionContexts.first(where: { $0.uniqueIdentifier == id.rawValue }),
              let configuration = context.webViewConfiguration
        else { throw HarnessError.extensionNotLoaded }
        let webView = hostWebView(WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), configuration: configuration))
        defer { webView.removeFromSuperview() }
        try await load(webView, context.baseURL.appending(path: "probe.html"))
        return try await webView.callAsyncJavaScript(body, contentWorld: .page)
    }

    func extensionStorage(_ host: ExtensionHost, _ id: ExtensionID) async throws -> [String: Any] {
        let json = try await evaluateInExtension(host, id, "return JSON.stringify(await chrome.storage.local.get(null));") as? String
        return self.json(json) ?? [:]
    }

    // MARK: Receipts

    /// Writes a PNG snapshot of a web view when `LOON_EXTENSIONS_RECEIPTS_DIR` is set.
    func snapshot(_ webView: WKWebView, name: String) async {
        guard let directory = Self.receiptsDirectory else { return }
        guard let image = try? await webView.takeSnapshot(configuration: nil),
              let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { return }
        try? png.write(to: directory.appending(path: "\(name).png"))
    }

    /// Writes a JSON receipt when `LOON_EXTENSIONS_RECEIPTS_DIR` is set.
    func receipt(_ name: String, _ object: [String: Any]) {
        guard let directory = Self.receiptsDirectory,
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        else { return }
        try? data.write(to: directory.appending(path: "\(name).json"))
    }

    static var receiptsDirectory: URL? {
        guard let path = ProcessInfo.processInfo.environment["LOON_EXTENSIONS_RECEIPTS_DIR"], !path.isEmpty else { return nil }
        let url = URL(filePath: path, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Teardown

    /// Leaves a profile's website data store out of teardown's removal and the bundle's sweep, for a test
    /// whose load may still use it; deleting a store WebKit still has open is what this avoids.
    func keepStore(of profile: Profile) {
        storeIDs.remove(profile.storeID)
        TestDataJanitor.shared.untrack(store: profile.storeID)
    }

    func tearDown() async {
        XCTAssertFalse(hiddenWindow.isVisible, "the harness window must never be shown")
        XCTAssertEqual(NSApplication.shared.activationPolicy(), .prohibited)
        for webView in webViews {
            webView.stopLoading()
            webView.removeFromSuperview()
        }
        webViews.removeAll()
        navigationDelegates.removeAll()
        for profile in profiles {
            // Handlers often capture the profile; drop them so nothing outlives the test.
            profile.shell.openTab = nil
            profile.shell.onPopup = nil
            profile.host.unloadAll()
            if profile.host.windows.contains(profile.window) { try? profile.host.closeWindow(profile.window) }
        }
        for profile in profiles { await profile.host.waitForUnloads() }
        profiles.removeAll()
        hiddenWindow.close()
        server.stop()
        try? FileManager.default.removeItem(at: root)
        // WebKit refuses to remove a store while a page's process still holds it, and that process lets go only once
        // it has confirmed that the page closed, which took 18 seconds on a busy Mac. The limit is for a leaked store.
        for storeID in storeIDs {
            var refusal = "no answer"
            do {
                try await waitFor("WebKit to remove a test data store", timeout: .seconds(60)) {
                    do { return try await WKWebsiteDataStore.remove(forIdentifier: storeID) } catch {
                        refusal = error.localizedDescription
                        return nil
                    }
                }
            } catch {
                XCTFail("test data store \(storeID) could not be removed (WebKit's last answer: \(refusal))")
            }
        }
    }
}

enum HarnessError: Error, CustomStringConvertible {
    case timeout(String)
    case extensionNotLoaded
    case navigationFailed(String)

    var description: String {
        switch self {
        case .timeout(let what): "timed out waiting for \(what)"
        case .extensionNotLoaded: "extension is not loaded"
        case .navigationFailed(let detail): "navigation failed: \(detail)"
        }
    }
}

@MainActor
final class NavigationWaiter: NSObject, WKNavigationDelegate {
    private var pending: CheckedContinuation<Void, Error>?

    func load(_ url: URL, in webView: WKWebView) async throws {
        try await withCheckedThrowingContinuation { continuation in
            pending?.resume(throwing: HarnessError.navigationFailed("superseded"))
            pending = continuation
            webView.load(URLRequest(url: url))
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pending?.resume()
        pending = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        pending?.resume(throwing: HarnessError.navigationFailed(error.localizedDescription))
        pending = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        pending?.resume(throwing: HarnessError.navigationFailed(error.localizedDescription))
        pending = nil
    }
}

/// A browser shell stand-in that records everything the host asks of it.
@MainActor
final class TestShell: ExtensionHostDelegate {
    var prompts: [ExtensionPermissionRequest] = []
    var promptResponse: (ExtensionPermissionRequest) -> ExtensionPermissionResponse = { _ in .denyAll }
    var actionStates: [ExtensionActionState] = []
    var popups: [ExtensionActionPopup] = []
    var onPopup: ((ExtensionActionPopup) -> Void)?
    var openTabRequests: [ExtensionOpenTabRequest] = []
    var openTab: ((ExtensionOpenTabRequest) async throws -> ExtensionTab)?
    var openWindowRequests: [ExtensionOpenWindowRequest] = []

    func extensionHost(_ host: ExtensionHost, promptFor request: ExtensionPermissionRequest) async -> ExtensionPermissionResponse {
        prompts.append(request)
        return promptResponse(request)
    }

    func extensionHost(_ host: ExtensionHost, actionDidChange state: ExtensionActionState) {
        actionStates.append(state)
    }

    func extensionHost(_ host: ExtensionHost, present popup: ExtensionActionPopup) async throws {
        popups.append(popup)
        onPopup?(popup)
    }

    func extensionHost(_ host: ExtensionHost, openTab request: ExtensionOpenTabRequest) async throws -> ExtensionTab {
        openTabRequests.append(request)
        guard let openTab else { throw ExtensionHostError.unsupportedByBrowser("tabs.create") }
        return try await openTab(request)
    }

    func extensionHost(_ host: ExtensionHost, openWindow request: ExtensionOpenWindowRequest) async throws -> ExtensionWindow {
        openWindowRequests.append(request)
        throw ExtensionHostError.unsupportedByBrowser("windows.create")
    }
}

/// Shell-side tab operations that update the host the way a real tab strip would.
@MainActor
final class TestTabActions: ExtensionTabActions {
    let host: ExtensionHost
    var log: [String] = []

    init(host: ExtensionHost) {
        self.host = host
    }

    func activate(_ tab: ExtensionTab) async throws {
        log.append("activate")
        try host.activateTab(tab)
    }

    func close(_ tab: ExtensionTab) async throws {
        log.append("close")
        try host.closeTab(tab)
    }
}
