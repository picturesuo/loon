// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import WebKit

/// A web app in its own window: the app's page with minimal chrome, in the app's profile.
/// Closing the window only unloads the app; its row stays in the sidebar and reopening it
/// restores its history. Links that leave the app's site open as ordinary browser tabs.
@MainActor
public final class WebAppWindowController: NSWindowController {
    unowned let application: BrowserApplication
    public let nodeID: NodeID
    let content = ContentViewController()
    let titleLabel = NSTextField(labelWithString: "")
    let backButton = SidebarViewController.iconButton("chevron.left", "Back", id: "app.back", size: 24)
    let forwardButton = SidebarViewController.iconButton("chevron.right", "Forward", id: "app.forward", size: 24)
    let reloadButton = SidebarViewController.iconButton("arrow.clockwise", "Reload", id: "app.reload", size: 24)
    let openInBrowserButton = SidebarViewController.iconButton("rectangle.on.rectangle", "Open as Tab in Browser",
                                                               id: "app.openInBrowser", size: 24)
    private(set) var extensionWindow: ExtensionWindow?
    private var extensionProfile: ProfileID?
    /// Set when the page was taken elsewhere or unloaded, so closing the window does not close it again.
    private var released = false

    init(application: BrowserApplication, nodeID: NodeID) {
        self.application = application
        self.nodeID = nodeID
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1024, height: 720),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 320)
        super.init(window: window)
        window.delegate = self
        content.presenter = self
        content.onReopen = { [weak self] in self?.showTab() }

        let bar = TintedView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        backButton.target = self; backButton.action = #selector(goBack)
        forwardButton.target = self; forwardButton.action = #selector(goForward)
        reloadButton.target = self; reloadButton.action = #selector(reload)
        openInBrowserButton.target = self; openInBrowserButton.action = #selector(openInBrowser)
        let buttons = NSStackView(views: [backButton, forwardButton, reloadButton])
        buttons.spacing = 0
        buttons.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(buttons)
        bar.addSubview(titleLabel)
        bar.addSubview(openInBrowserButton)

        let root = NSView()
        let contentView = content.view
        contentView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(bar)
        root.addSubview(contentView)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 34),
            // Leave room for the window buttons.
            buttons.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 76),
            buttons.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: buttons.trailingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: openInBrowserButton.leadingAnchor, constant: -10),
            openInBrowserButton.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
            openInBrowserButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            contentView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            contentView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        window.contentView = root
        window.center()
        if !application.isHidden {
            window.setFrameAutosaveName(StorageNames.webAppWindowFrame(nodeID),
                                        replacing: StorageNames.Legacy.all.map { $0.webAppWindowFrame(nodeID) })
        }
        syncWithState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var node: Node? { application.state.nodes[nodeID] }
    public var tab: BrowserTab? { application.liveTabs[nodeID].flatMap { $0.host === self ? $0 : nil } }

    /// Loads the app here, taking its page from a browser window if it was shown there.
    func showTab() {
        guard let node, let tab = application.liveTab(for: nodeID, host: self) else { return }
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
        tab.navigationScope = (node.homeURL ?? node.url)?.host()
        content.show(tab)
        refresh()
    }

    /// The app's page went elsewhere or was unloaded: close the window without closing the app again.
    func releaseTab() {
        released = true
        content.show(nil)
        window?.close()
    }

    func syncWithState() {
        guard let node else {
            releaseTab()
            return
        }
        content.apply(spaceSettings)
        applyTint()
        window?.title = node.displayTitle
        titleLabel.stringValue = node.displayTitle
        refresh()
    }

    /// The settings of the space the app belongs to, or of the selected space.
    private var spaceSettings: SpaceSettings {
        application.state.spaces[node?.container.spaceID ?? application.state.selectedSpaceID]?.settings ?? SpaceSettings()
    }

    /// Recolors the window's chrome with the sidebar look, without reloading anything else.
    func applyTint() {
        (window?.contentView?.subviews.first as? TintedView)?.tint = NSColor(application.shownTint(for: spaceSettings))
    }

    private func refresh() {
        let tab = self.tab
        backButton.isEnabled = tab?.canGoBack ?? false
        forwardButton.isEnabled = tab?.canGoForward ?? false
        reloadButton.isEnabled = tab != nil
        if let tab, !tab.displayTitle.isEmpty { titleLabel.stringValue = tab.displayTitle }
    }

    private func openExtensionWindow(for tab: BrowserTab) -> ExtensionWindow {
        if let extensionWindow { return extensionWindow }
        let profile = tab.context.profile.id
        let window = ExtensionWindow(isPrivate: false, type: .popup, actions: application.extensionCoordinators[profile])
        extensionWindow = window
        extensionProfile = profile
        try? tab.context.profile.extensions?.openWindow(window, focus: true)
        return window
    }

    @objc func goBack() { tab?.goBack() }
    @objc func goForward() { tab?.goForward() }
    @objc func reload() { tab?.reload() }
    @objc func findInPage(_ sender: Any?) { content.showFind() }
    @objc func findNextMatch(_ sender: Any?) { content.findNext() }
    @objc func findPreviousMatch(_ sender: Any?) { content.findPrevious() }

    /// Shows the app as a tab in a browser window of its profile, keeping the same page.
    @objc func openInBrowser() {
        guard let node, let profile = application.state.profileID(ofNode: nodeID) else { return }
        application.perform([.setDisplayMode(nodeID, .tab)], in: nil)
        let space = node.container.spaceID ?? application.state.profiles[profile]!.lastSelectedSpaceID
        let browser = application.windows.first { $0.spaceID == space } ?? application.window(showing: profile)
            ?? application.openWindow(space: space)
        if browser.spaceID != space, node.container.spaceID != nil { browser.show(space: space) }
        browser.select(node: nodeID)
        if !application.isHidden { browser.showWindow(nil) }
    }
}

extension WebAppWindowController: TabHost, TabPresenting {
    func tabDidChange(_ tab: BrowserTab) {
        application.scheduleSessionSaveIfIdle(of: tab)
        content.refresh(tab)
        refresh()
    }

    func tabDidCreateWebView(_ tab: BrowserTab) {
        guard let extensionTab = tab.extensionTab, let host = tab.context.profile.extensions else { return }
        extensionTab.actions = application.extensionCoordinators[tab.context.profile.id]
        try? host.openTab(extensionTab, in: openExtensionWindow(for: tab), activate: true)
    }

    /// The app's start address was a download: the window stays, on the neutral page, with the app's home kept.
    func tabDidBecomeDownloadOnly(_ tab: BrowserTab) {
        application.settleDownloadOnlyTab(tab, in: nil)
        content.refresh(tab)
        refresh()
    }

    func liveTabWillClose(_ tab: BrowserTab) {
        if content.shownTab === tab { content.show(nil) }
    }

    /// Page-opened windows (sign-in popups and the like) open as browser tabs in the app's profile.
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

    func tab(_ tab: BrowserTab, runOpenPanel parameters: OpenPanelOptions,
             completion: @escaping @MainActor ([URL]?) -> Void) {
        guard let window, window.isVisible else { return completion(nil) }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { completion(response == .OK ? panel.urls : nil) }
        }
    }

    /// A browser window of the app's profile, opened if there is none.
    private func browserWindow() -> BrowserWindowController? {
        guard let profile = application.state.profileID(ofNode: nodeID) else { return nil }
        if let window = application.window(showing: profile) { return window }
        let space = node?.container.spaceID ?? application.state.profiles[profile]?.lastSelectedSpaceID
        return application.openWindow(space: space)
    }
}

// MARK: - Menu bar commands (first responder chain)

extension WebAppWindowController: NSMenuItemValidation {
    @objc func zoomInPage(_ sender: Any?) { application.zoom(tab, steps: 1) }
    @objc func zoomOutPage(_ sender: Any?) { application.zoom(tab, steps: -1) }
    @objc func actualSizePage(_ sender: Any?) { application.zoom(tab, steps: 0) }
    @objc func toggleContentBlocking(_ sender: Any?) { application.setBlocksAdsAndTrackers(!application.store.blocksAdsAndTrackers) }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let page = validatePageCommand(menuItem) { return page }
        switch menuItem.action {
        case #selector(findInPage(_:)): return content.canFind
        case #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)): return content.canFindAgain
        case #selector(zoomInPage(_:)): return application.zoom(of: tab, steps: 1) != nil
        case #selector(zoomOutPage(_:)): return application.zoom(of: tab, steps: -1) != nil
        case #selector(actualSizePage(_:)): return application.zoom(of: tab, steps: 0) != nil
        case #selector(toggleContentBlocking(_:)): return application.validateBlockingItem(menuItem)
        default: return true
        }
    }
}

extension WebAppWindowController: NSWindowDelegate {
    public func windowWillClose(_ notification: Notification) {
        if !released, tab != nil {
            // Closing an app keeps it: the core reports it unloaded and its row stays.
            application.saveSessionNow(nodeID)
            application.perform([.closeTab(nodeID)], in: nil)
        }
        if let extensionWindow, let profile = extensionProfile {
            try? application.existingContext(for: profile)?.profile.extensions?.closeWindow(extensionWindow)
        }
        extensionWindow = nil
        application.appWindowDidClose(self)
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        guard let extensionWindow, let profile = extensionProfile else { return }
        application.existingContext(for: profile)?.profile.extensions?.focusWindow(extensionWindow)
    }
}
