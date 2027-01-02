// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonChromium
import LoonCore
import LoonExtensions
import WebKit

/// An extension's own settings page (its manifest's `options_ui` or `options_page`) in a window of its own, opened
/// from Settings > Extensions or, in a WebKit profile, by the extension itself (`runtime.openOptionsPage()`). WebKit
/// loads an extension's pages only in a web view made with that extension's configuration, which a tab's web view is
/// not, so the page gets a window rather than a tab; a Chromium profile's extension gets the same window. Links to
/// websites open as tabs in a window of the profile.
@MainActor
final class ExtensionOptionsWindowController: NSWindowController, NSWindowDelegate {
    private struct Key: Hashable {
        let application: ObjectIdentifier
        let profile: ProfileID
        let extensionID: ExtensionID
    }

    private static var controllers: [Key: ExtensionOptionsWindowController] = [:]

    /// The options windows open in `application`.
    static func shown(in application: BrowserApplication) -> [ExtensionOptionsWindowController] {
        controllers.filter { $0.key.application == ObjectIdentifier(application) }.map(\.value)
    }

    /// Opens extension `id`'s options window in `profile`, or brings the open one forward. Nil when the extension
    /// declares no options page or is not running. A hidden run makes the window but never shows it.
    @discardableResult
    static func show(_ id: ExtensionID, profile: ProfileID, in application: BrowserApplication) -> ExtensionOptionsWindowController? {
        let key = Key(application: ObjectIdentifier(application), profile: profile, extensionID: id)
        if let open = controllers[key] {
            if !application.isHidden { open.showWindow(nil) }
            return open
        }
        guard let browserProfile = application.context(for: profile)?.profile, let store = browserProfile.extensionStore,
              let item = store.installedExtension(id), let url = store.optionsPageURL(for: id) else { return nil }
        let controller = ExtensionOptionsWindowController(application: application, profile: profile, extensionID: id,
                                                          title: "\(item.displayName) Options")
        guard controller.load(url, in: browserProfile) else { return nil }
        controllers[key] = controller
        controller.window?.center()
        if !application.isHidden { controller.showWindow(nil) }
        return controller
    }

    /// Closes the windows of extensions that no longer run: their pages would fail.
    static func closeStale(in application: BrowserApplication) {
        for controller in shown(in: application) {
            let store = application.context(for: controller.profileID)?.profile.extensionStore
            if store?.optionsPageURL(for: controller.extensionID) == nil { controller.close() }
        }
    }

    /// Closes every options window of a browser that is shutting down.
    static func forget(_ application: BrowserApplication) {
        shown(in: application).forEach { $0.close() }
    }

    unowned let application: BrowserApplication // lint-allow: no-unowned owner reference, to become weak
    let profileID: ProfileID
    let extensionID: ExtensionID
    /// The page in a WebKit profile.
    private(set) var webView: WKWebView?
    /// The page in a Chromium profile.
    private(set) var chromiumPage: ExtensionOptionsChromiumPage?

    static let size = NSSize(width: 760, height: 560)

    private init(application: BrowserApplication, profile: ProfileID, extensionID: ExtensionID, title: String) {
        self.application = application
        self.profileID = profile
        self.extensionID = extensionID
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("extension.options")
        window.title = title
        window.minSize = NSSize(width: 400, height: 300)
        super.init(window: window)
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Starts loading the options page with the profile's engine; false when that engine cannot show it.
    private func load(_ url: URL, in profile: BrowserProfile) -> Bool {
        guard let content = window?.contentView else { return false }
        if let host = profile.extensions {
            guard let configuration = host.pageConfiguration(for: extensionID) else { return false }
            let webView = WKWebView(frame: content.bounds, configuration: configuration)
            webView.autoresizingMask = [.width, .height]
            webView.navigationDelegate = self
            webView.uiDelegate = self
            webView.setAccessibilityLabel(window?.title)
            content.addSubview(webView)
            self.webView = webView
            webView.load(URLRequest(url: url))
            return true
        }
        guard let context = profile.chromiumContext else { return false }
        let container = NSView(frame: content.bounds)
        container.autoresizingMask = [.width, .height]
        content.addSubview(container)
        let page = ExtensionOptionsChromiumPage(origin: url) { [weak self] link in self?.openInTab(link) }
        guard let browser = LCBrowser(context: context, parentView: container, url: url.absoluteString, delegate: page) else {
            return false
        }
        page.attach(browser)
        page.onPageRequestsClose = { [weak self] in self?.close() }
        chromiumPage = page
        return true
    }

    /// Whether `url` is one of this extension's own pages.
    fileprivate static func isOwnPage(_ url: URL, of page: URL) -> Bool {
        url.scheme?.lowercased() == page.scheme?.lowercased() && url.host()?.lowercased() == page.host()?.lowercased()
    }

    /// Opens a website the page links to as a new tab in a window of the profile.
    fileprivate func openInTab(_ url: URL) {
        guard AddressInput.isWebAddress(url) else { return }
        let window = application.window(showing: profileID)
            ?? application.openWindow(space: application.state.profiles[profileID]?.lastSelectedSpaceID)
        _ = window.newTab(url: url, activate: true)?.ensurePage()
        if !application.isHidden { window.showWindow(nil) }
    }

    /// ⌘W closes the window, as it closes Settings.
    @objc func closeTab(_ sender: Any?) { window?.performClose(sender) }

    func windowWillClose(_ notification: Notification) {
        Self.controllers = Self.controllers.filter { $0.value !== self }
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        webView = nil
        chromiumPage?.browser?.close()
        chromiumPage = nil
    }
}

extension ExtensionOptionsWindowController: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url, let page = store?.optionsPageURL(for: extensionID) else { return .cancel }
        if Self.isOwnPage(url, of: page) { return .allow }
        if navigationAction.targetFrame?.isMainFrame == false {
            return AddressInput.isWebAddress(url) || url.scheme == "about" ? .allow : .cancel
        }
        openInTab(url)
        return .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        navigationAction.request.url.map(openInTab)
        return nil
    }

    func webViewDidClose(_ webView: WKWebView) { close() }

    private var store: (any ProfileExtensions)? { application.context(for: profileID)?.profile.extensionStore }
}

/// The Chromium side of an options window: the extension's own pages load in it, and a website it links to or
/// opens opens as a tab instead.
@MainActor
final class ExtensionOptionsChromiumPage: ChromiumServicePage {
    let origin: URL
    let openInTab: (URL) -> Void

    init(origin: URL, openInTab: @escaping (URL) -> Void) {
        self.origin = origin
        self.openInTab = openInTab
        super.init()
    }

    override func browser(_ browser: LCBrowser, willNavigateMainFrameTo url: String, userGesture: Bool,
                          isRedirect: Bool, linkClick: Bool, sendsForm: Bool) -> LCNavigationDecision {
        guard let target = URL(string: url) else { return .cancel }
        if ExtensionOptionsWindowController.isOwnPage(target, of: origin) { return .allow }
        openInTab(target)
        return .cancel
    }

    override func browser(_ browser: LCBrowser, openURL url: String, disposition: LCOpenDisposition, userGesture: Bool) -> Bool {
        URL(string: url).map(openInTab)
        return true
    }

    override func browser(_ browser: LCBrowser, unhandledKeyEvent event: NSEvent) {
        // Chromium takes ⌘ keys before the menu bar; the ones the page leaves go there, as a WebKit page's do.
        if event.type == .keyDown, event.modifierFlags.contains(.command) { _ = NSApp.mainMenu?.performKeyEquivalent(with: event) }
    }

    override func browser(_ browser: LCBrowser, popupForURL url: String, userGesture: Bool) -> LCBrowser? {
        URL(string: url).map(openInTab)
        return nil
    }
}
