// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import WebKit

/// A window showing one page under a small tinted bar, with no sidebar: a little window
/// (`LittleWindowController`) or a web app's own window (`WebAppWindowController`). The page is a live tab of the
/// library like any other; this window only hosts it, and gives it to a browser window when asked.
@MainActor
public class PageWindowController: NSWindowController {
    unowned let application: BrowserApplication // lint-allow: no-unowned owner reference, to become weak
    public let nodeID: NodeID
    let content = ContentViewController()
    let bar = PageWindowBar()
    let backButton: NSButton
    let forwardButton: NSButton
    let reloadButton: NSButton
    private(set) var extensionWindow: ExtensionWindow?
    private var extensionProfile: ProfileID?
    /// Set when the page went elsewhere or was unloaded, so closing the window does not close it again.
    private(set) var released = false

    /// Where a Chromium page in full screen fills this window.
    private(set) lazy var fullScreenCover = FullScreenCover(window: window!)

    /// `id` prefixes the bar buttons' identifiers, such as `little` for `little.back`.
    init(application: BrowserApplication, nodeID: NodeID, size: NSSize, minSize: NSSize, id: String) {
        self.application = application
        self.nodeID = nodeID
        backButton = BarButton(symbol: "chevron.left", label: "Back", id: "\(id).back", side: 24)
        forwardButton = BarButton(symbol: "chevron.right", label: "Forward", id: "\(id).forward", side: 24)
        reloadButton = BarButton(symbol: "arrow.clockwise", label: "Reload", id: "\(id).reload", side: 24)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.minSize = minSize
        super.init(window: window)
        window.delegate = self
        content.presenter = self
        content.onReopen = { [weak self] in self?.showTab() }
        backButton.target = self; backButton.action = #selector(backPressed)
        forwardButton.target = self; forwardButton.action = #selector(forwardPressed)
        reloadButton.target = self; reloadButton.action = #selector(reloadPressed)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Makes the window's content: the bar, `height` points tall with the back, forward and reload buttons beside the
    /// window buttons and on one line with them, above the page. `constraints` place the subclass's own views, already
    /// added to the bar.
    func installBar(height: CGFloat, constraints: (_ buttons: NSView) -> [NSLayoutConstraint]) {
        bar.translatesAutoresizingMaskIntoConstraints = false
        let buttons = NSStackView(views: [backButton, forwardButton, reloadButton])
        buttons.spacing = 0
        buttons.translatesAutoresizingMaskIntoConstraints = false
        // First among the bar's views, ahead of those the subclass added, so they come in reading order.
        bar.addSubview(buttons, positioned: .below, relativeTo: nil)
        let root = NSView()
        let contentView = content.view
        contentView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(bar)
        root.addSubview(contentView)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: height),
            buttons.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 76),
            buttons.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            contentView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            contentView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ] + constraints(buttons))
        window?.contentView = root
        bar.line = height / 2
        bar.windowButtons.placeBeforeDrawing = { [weak bar] in bar?.needsLayout = true }
        placeWindowButtons(inFullScreen: false)
    }

    private func placeWindowButtons(inFullScreen: Bool) {
        guard let window else { return }
        bar.windowButtons.place(in: window, inset: inFullScreen ? nil : 0, line: bar.line)
    }

    var node: Node? { application.state.nodes[nodeID] }
    public var tab: BrowserTab? { application.liveTabs[nodeID].flatMap { $0.host === self ? $0 : nil } }

    /// The host a link may go to while staying in this window; nil lets the page go anywhere.
    var navigationScope: String? { nil }
    /// The kind of window the profile's extensions see this one as.
    var extensionWindowType: WKWebExtension.WindowType { .normal }

    /// Shows the page here, taking it from wherever it was shown.
    func showTab() {
        guard node != nil, let tab = application.liveTab(for: nodeID, host: self) else { return }
        released = false
        if tab.host !== self {
            let previous = tab.host
            tab.host = self
            (previous as? TabPresenting)?.liveTabWillClose(tab)
            if let extensionTab = tab.extensionTab, let host = tab.context.profile.extensions, extensionTab.window != nil {
                try? host.moveTab(extensionTab, to: openExtensionWindow(for: tab), at: 0)
            }
            (previous as? BrowserWindowController)?.syncWithState()
        }
        tab.navigationScope = navigationScope
        content.show(tab)
        refresh()
    }

    /// The page went elsewhere or was unloaded: close the window without closing the page again.
    func releaseTab() {
        released = true
        content.show(nil)
        window?.close()
    }

    /// Brings the bar up to date with the page.
    func refresh() {}

    /// The browser window a link or popup from the page opens in, opened if there is none.
    func browserWindow() -> BrowserWindowController? { nil }

    private func openExtensionWindow(for tab: BrowserTab) -> ExtensionWindow {
        if let extensionWindow { return extensionWindow }
        let profile = tab.context.profile.id
        let window = ExtensionWindow(isPrivate: false, type: extensionWindowType, actions: application.extensionCoordinators[profile])
        extensionWindow = window
        extensionProfile = profile
        try? tab.context.profile.extensions?.openWindow(window, focus: true)
        return window
    }

    @objc func findInPage(_ sender: Any?) {
        fullScreenCover.leave()
        content.showFind()
    }
    @objc private func backPressed() { tab?.goBack() }
    @objc private func forwardPressed() { tab?.goForward() }
    @objc private func reloadPressed() { tab?.reload() }

    // MARK: TabHost

    func tabDidChange(_ tab: BrowserTab) {
        application.scheduleSessionSaveIfIdle(of: tab)
        content.refresh(tab)
        // The question shows in the page's place, under the cover.
        if !tab.prompts.isEmpty { fullScreenCover.leave() }
        refresh()
    }

    func tabProgressDidChange(_ tab: BrowserTab) { content.refreshProgress(tab) }

    func tabFullScreenDidChange(_ tab: BrowserTab) {
        if let page = tab.chromiumView { fullScreenCover.follow(page, isFullScreen: page.isShowingFullScreen) }
    }

    func tabDidCreateWebView(_ tab: BrowserTab) {
        guard let extensionTab = tab.extensionTab, let host = tab.context.profile.extensions else { return }
        extensionTab.actions = application.extensionCoordinators[tab.context.profile.id]
        try? host.openTab(extensionTab, in: openExtensionWindow(for: tab), activate: true)
    }

    func tabDidBecomeDownloadOnly(_ tab: BrowserTab) {}

    func liveTabWillClose(_ tab: BrowserTab) {
        if content.shownTab === tab { content.show(nil) }
    }

    /// Page-opened windows (sign-in popups and the like) open as tabs in a browser window of the page's profile.
    func tab(_ tab: BrowserTab, openPopup source: BrowserTab.PopupSource, requestedURL: URL?) -> BrowserTab? {
        browserWindow()?.tab(tab, openPopup: source, requestedURL: requestedURL)
    }

    func tab(_ tab: BrowserTab, openInNewTab url: URL, activate: Bool) {
        guard let browser = browserWindow() else { return }
        browser.newTab(url: url, activate: activate)
        if activate, !application.isHidden { browser.showWindow(nil) }
    }

    func tab(_ tab: BrowserTab, openInLittleWindow url: URL) { application.openLittleWindow(url: url) }

    func tabRequestsClose(_ tab: BrowserTab) { window?.close() }

    func tab(_ tab: BrowserTab, runOpenPanel options: OpenPanelOptions,
             completion: @escaping @MainActor ([URL]?) -> Void) {
        options.runSheet(on: window, completion: completion)
    }

    // MARK: NSWindowDelegate

    // Full screen has its own title bar, which macOS lays out from the start of the way in.
    public func windowWillEnterFullScreen(_ notification: Notification) { placeWindowButtons(inFullScreen: true) }
    public func windowDidExitFullScreen(_ notification: Notification) { placeWindowButtons(inFullScreen: false) }
    public func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        placeWindowButtons(inFullScreen: false)
        fullScreenCover.changeFailed()
    }
    public func windowDidFailToExitFullScreen(_ window: NSWindow) { fullScreenCover.changeFailed() }

    /// Closes the window the profile's extensions saw; a subclass closes or keeps its page first.
    public func windowWillClose(_ notification: Notification) {
        if let extensionWindow, let profile = extensionProfile {
            try? application.existingContext(for: profile)?.profile.extensions?.closeWindow(extensionWindow)
        }
        extensionWindow = nil
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        guard let extensionWindow, let profile = extensionProfile else { return }
        application.existingContext(for: profile)?.profile.extensions?.focusWindow(extensionWindow)
    }
}

extension PageWindowController: TabHost, TabPresenting, NSWindowDelegate {}

/// The tinted bar of a page window. Its layout, which runs before the window is drawn, puts the window buttons back on
/// the bar's line after AppKit moved them.
@MainActor
final class PageWindowBar: TintedView {
    let windowButtons = WindowButtonPlacement(centers: nil)
    /// How far below the window's top the bar's controls and the window buttons are centered.
    var line: CGFloat = 0

    override func layout() {
        super.layout()
        windowButtons.place()
    }
}

extension OpenPanelOptions {
    /// Asks for files with a sheet on `window`, or answers nil at once when it is not on screen.
    @MainActor
    func runSheet(on window: NSWindow?, completion: @escaping @MainActor ([URL]?) -> Void) {
        guard let window, window.isVisible else { return completion(nil) }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = allowsMultipleSelection
        panel.canChooseDirectories = allowsDirectories
        panel.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { completion(response == .OK ? panel.urls : nil) }
        }
    }
}
