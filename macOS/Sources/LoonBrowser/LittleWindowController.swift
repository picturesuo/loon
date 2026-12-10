// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import WebKit

/// A little window: one page, with no sidebar, for a link another app handed over (and ⌥⌘N, ⌥⌘-click). Its page is
/// an ordinary temporary tab at the top of the Tabs of its space, so it is listed in that space's sidebar and nothing
/// is lost. Showing it in a browser window (its row, ⌘O, or Open in <space>) moves the same live page there and
/// closes the little window; closing the little window closes the tab, which archives it like any temporary tab.
@MainActor
public final class LittleWindowController: NSWindowController {
    /// About the size Arc gives Little Arc.
    static let size = NSSize(width: 900, height: 640)

    unowned let application: BrowserApplication
    public let nodeID: NodeID
    /// The address another app asked for, so the same link again brings this window forward.
    let openedURL: URL?
    let content = ContentViewController()
    let bar = TintedView()
    let backButton = SidebarViewController.iconButton("chevron.left", "Back", id: "little.back", size: 24)
    let forwardButton = SidebarViewController.iconButton("chevron.right", "Forward", id: "little.forward", size: 24)
    let reloadButton = SidebarViewController.iconButton("arrow.clockwise", "Reload", id: "little.reload", size: 24)
    let addressField = AddressField()
    let copyLinkButton = SidebarViewController.iconButton("link", "Copy Link", id: "little.copyLink", size: 24)
    let openInSpaceButton = NSButton(title: "", target: nil, action: nil)
    private(set) var extensionWindow: ExtensionWindow?
    private var extensionProfile: ProfileID?
    /// Set when the page went to a browser window or was unloaded, so closing the window does not close it again.
    private(set) var released = false

    init(application: BrowserApplication, nodeID: NodeID, openedURL: URL?) {
        self.application = application
        self.nodeID = nodeID
        self.openedURL = openedURL
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 480, height: 320)
        window.identifier = NSUserInterfaceItemIdentifier("little")
        super.init(window: window)
        window.delegate = self
        content.presenter = self
        content.onReopen = { [weak self] in self?.showTab() }

        bar.translatesAutoresizingMaskIntoConstraints = false
        backButton.target = self; backButton.action = #selector(goBack(_:))
        forwardButton.target = self; forwardButton.action = #selector(goForward(_:))
        reloadButton.target = self; reloadButton.action = #selector(reloadPage(_:))
        copyLinkButton.target = self; copyLinkButton.action = #selector(copyLink(_:))
        addressField.target = self
        addressField.action = #selector(addressCommitted)
        addressField.onFinishEditing = { [weak self] in self?.focusPage() }
        addressField.siteCompletion.profile = { [weak self] in self?.profileID }
        addressField.siteCompletion.lookup = { [weak application] typed, profile in
            application?.store.siteCompletion(for: typed, in: profile)
        }
        addressField.siteCompletion.remembers = { [weak application] site, profile in
            application?.store.siteVisits[profile]?[site] != nil
        }
        addressField.onSearchTyped = { [weak self] typed in
            guard let self, let tab else { return }
            tab.load(tab.context.addressInput.search(typed).url)
        }
        addressField.translatesAutoresizingMaskIntoConstraints = false
        openInSpaceButton.bezelStyle = .accessoryBarAction
        openInSpaceButton.image = Theme.symbol("sidebar.left", "Open in Space", pointSize: 12)
        openInSpaceButton.imagePosition = .imageLeading
        openInSpaceButton.font = .systemFont(ofSize: 12, weight: .medium)
        openInSpaceButton.identifier = NSUserInterfaceItemIdentifier("little.openInSpace")
        openInSpaceButton.target = self
        openInSpaceButton.action = #selector(openInSpaceButtonPressed)
        openInSpaceButton.translatesAutoresizingMaskIntoConstraints = false
        openInSpaceButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let buttons = NSStackView(views: [backButton, forwardButton, reloadButton])
        buttons.spacing = 0
        buttons.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(buttons)
        bar.addSubview(addressField)
        bar.addSubview(copyLinkButton)
        bar.addSubview(openInSpaceButton)

        let root = NSView()
        let contentView = content.view
        contentView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(bar)
        root.addSubview(contentView)
        let fieldWidth = addressField.widthAnchor.constraint(equalToConstant: 460)
        fieldWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 40),
            // Leave room for the window buttons.
            buttons.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 76),
            buttons.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            addressField.leadingAnchor.constraint(equalTo: buttons.trailingAnchor, constant: 8),
            addressField.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            addressField.heightAnchor.constraint(equalToConstant: 28),
            fieldWidth,
            copyLinkButton.leadingAnchor.constraint(equalTo: addressField.trailingAnchor, constant: 4),
            copyLinkButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            openInSpaceButton.leadingAnchor.constraint(greaterThanOrEqualTo: copyLinkButton.trailingAnchor, constant: 8),
            openInSpaceButton.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
            openInSpaceButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            contentView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            contentView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        window.contentView = root
        // Centered on the screen the person is using; the frame is never saved, so each one opens the same way.
        let screen = NSScreen.main ?? NSScreen.screens.first
        if let visible = screen?.visibleFrame {
            window.setFrameOrigin(NSPoint(x: visible.midX - Self.size.width / 2, y: visible.midY - Self.size.height / 2))
        }
        syncWithState()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var node: Node? { application.state.nodes[nodeID] }
    var profileID: ProfileID? { application.state.profileID(ofNode: nodeID) }
    /// The space whose Tabs list the page is in.
    var spaceID: SpaceID? { node?.container.spaceID }
    public var tab: BrowserTab? { application.liveTabs[nodeID].flatMap { $0.host === self ? $0 : nil } }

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
        tab.navigationScope = nil
        content.show(tab)
        refresh()
    }

    /// The page went to a browser window or was unloaded: close the window without closing the tab again.
    func releaseTab() {
        released = true
        content.show(nil)
        window?.close()
    }

    func syncWithState() {
        guard node != nil else {
            releaseTab()
            return
        }
        let settings = spaceID.flatMap { application.state.spaces[$0]?.settings } ?? SpaceSettings()
        content.apply(settings)
        applyTint()
        let name = spaceID.flatMap { application.state.spaces[$0]?.name } ?? "Space"
        openInSpaceButton.title = "Open in \(name)"
        openInSpaceButton.toolTip = "Open in \(name) (⌘O). Hold Option to choose the space (⌥⌘O)."
        refresh()
    }

    func applyTint() {
        let settings = spaceID.flatMap { application.state.spaces[$0]?.settings } ?? SpaceSettings()
        bar.tint = NSColor(application.shownTint(for: settings))
    }

    private func refresh() {
        let tab = self.tab
        backButton.isEnabled = tab?.canGoBack ?? false
        forwardButton.isEnabled = tab?.canGoForward ?? false
        reloadButton.isEnabled = tab.map { !BrowserTab.isBlankURL($0.url) } ?? false
        copyLinkButton.isEnabled = !(tab?.addressDisplay.link.isEmpty ?? true)
        addressField.show(tab?.addressDisplay ?? AddressDisplay(text: "", security: .local))
        window?.title = tab.map { $0.displayTitle.isEmpty ? "Little Window" : $0.displayTitle } ?? "Little Window"
    }

    func focusAddressField() { addressField.focus() }

    private func focusPage() {
        guard let window, let page = tab?.pageView, page.window === window else { return }
        window.makeFirstResponder(page.keyView)
    }

    @objc private func addressCommitted() {
        guard let tab else { return }
        addressField.revalidateSiteCompletion()
        if let site = addressField.completedSite {
            tab.load(site.homeURL, typed: true)
        } else if let destination = tab.context.addressInput.resolve(addressField.stringValue) {
            let typed = if case .url = destination { true } else { false }
            tab.load(destination.url, typed: typed)
        }
        refresh()
    }

    private func openExtensionWindow(for tab: BrowserTab) -> ExtensionWindow {
        if let extensionWindow { return extensionWindow }
        let profile = tab.context.profile.id
        let window = ExtensionWindow(isPrivate: false, actions: application.extensionCoordinators[profile])
        extensionWindow = window
        extensionProfile = profile
        try? tab.context.profile.extensions?.openWindow(window, focus: true)
        return window
    }

    // MARK: Opening in a browser window

    /// ⌘O and Open in <space>: shows the page in a browser window on its space, the same live page, and closes this
    /// window. A browser window already on the space takes it; else one of the profile, switched to the space; else
    /// a new one.
    @objc func openInSpace(_ sender: Any?) {
        guard let spaceID else { return }
        open(in: spaceID)
    }

    /// Moves the page to the top of `space`'s Tabs, if it is another space of the profile, then shows it there.
    @discardableResult
    func open(in space: SpaceID) -> BrowserWindowController? {
        guard let node, let profile = profileID, application.state.spaces[space]?.profileID == profile else { return nil }
        if node.container.spaceID != space {
            guard application.perform([.move([nodeID], to: Location(.temporary(space), index: 0))], in: nil) != nil else { return nil }
        }
        let browser = application.windows.first { $0.spaceID == space } ?? application.window(showing: profile)
            ?? application.openWindow(space: space)
        if browser.spaceID != space { browser.show(space: space) }
        browser.select(node: nodeID)
        if !application.isHidden { browser.showWindow(nil) }
        return browser
    }

    /// ⌥⌘O, and Open in <space> with Option held: asks which of the profile's spaces to open the page in.
    @objc func chooseSpace(_ sender: Any?) {
        let menu = spaceMenu()
        guard !application.isHidden, let view = window?.contentView else { return }
        let below = NSPoint(x: openInSpaceButton.frame.minX, y: openInSpaceButton.frame.minY - 4)
        menu.popUp(positioning: nil, at: bar.convert(below, to: view), in: view)
    }

    /// One item per space of the page's profile, in order, its own space ticked.
    func spaceMenu() -> NSMenu {
        let menu = NSMenu(title: "Open in Space")
        guard let profile = profileID else { return menu }
        for space in application.state.spaces(in: profile) {
            let item = NSMenuItem(title: space.name, action: #selector(openInChosenSpace(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = space.id
            item.state = space.id == spaceID ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc func openInChosenSpace(_ sender: NSMenuItem) {
        guard let space = sender.representedObject as? SpaceID else { return }
        open(in: space)
    }

    @objc private func openInSpaceButtonPressed() {
        if NSApp.currentEvent?.modifierFlags.contains(.option) == true { chooseSpace(nil) } else { openInSpace(nil) }
    }

    // MARK: Menu bar commands (first responder chain)

    @objc func goBack(_ sender: Any?) { tab?.goBack() }
    @objc func goForward(_ sender: Any?) { tab?.goForward() }
    @objc func reloadPage(_ sender: Any?) { tab?.reload() }
    @objc func stopLoading(_ sender: Any?) { tab?.stopLoading() }
    @objc func copyLink(_ sender: Any?) { addressField.copyLink() }
    @objc func openLocation(_ sender: Any?) { focusAddressField() }
    @objc func closeTab(_ sender: Any?) { window?.performClose(sender) }
    @objc func findInPage(_ sender: Any?) { content.showFind() }
    @objc func findNextMatch(_ sender: Any?) { content.findNext() }
    @objc func findPreviousMatch(_ sender: Any?) { content.findPrevious() }
    @objc func zoomInPage(_ sender: Any?) { application.zoom(tab, steps: 1) }
    @objc func zoomOutPage(_ sender: Any?) { application.zoom(tab, steps: -1) }
    @objc func actualSizePage(_ sender: Any?) { application.zoom(tab, steps: 0) }

    /// ⇧⌘T: brings back the newest closed tab of the profile in a little window, where it was archived from.
    @objc func reopenClosedTab(_ sender: Any?) {
        guard let profile = profileID else { return }
        application.reopenClosedTabInLittleWindow(profile: profile)
    }
}

extension LittleWindowController: TabHost, TabPresenting {
    func tabDidChange(_ tab: BrowserTab) {
        application.scheduleSessionSaveIfIdle(of: tab)
        content.refresh(tab)
        refresh()
        for window in application.windows where window.profileID == profileID { window.sidebar.refresh(tab) }
    }

    func tabDidCreateWebView(_ tab: BrowserTab) {
        guard let extensionTab = tab.extensionTab, let host = tab.context.profile.extensions else { return }
        extensionTab.actions = application.extensionCoordinators[tab.context.profile.id]
        try? host.openTab(extensionTab, in: openExtensionWindow(for: tab), activate: true)
    }

    func tabDidBecomeDownloadOnly(_ tab: BrowserTab) {
        // A temporary tab that only downloaded closes without an archive entry; so does its window.
        application.settleDownloadOnlyTab(tab, in: nil)
        if application.state.nodes[nodeID] != nil, !BrowserTab.isBlankURL(application.state.nodes[nodeID]?.url) {
            content.refresh(tab)
            refresh()
        } else {
            window?.close()
        }
    }

    func liveTabWillClose(_ tab: BrowserTab) {
        if content.shownTab === tab { content.show(nil) }
    }

    /// Page-opened windows (sign-in popups and the like) and ⌘-clicked links open as tabs in a browser window of the
    /// page's space, as in Little Arc.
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
        guard let window, window.isVisible else { return completion(nil) }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = options.allowsMultipleSelection
        panel.canChooseDirectories = options.allowsDirectories
        panel.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated { completion(response == .OK ? panel.urls : nil) }
        }
    }

    /// A browser window on the page's space, else one of its profile, else a new one on the space.
    private func browserWindow() -> BrowserWindowController? {
        guard let profile = profileID else { return nil }
        if let space = spaceID, let window = application.windows.first(where: { $0.spaceID == space }) { return window }
        return application.window(showing: profile) ?? application.openWindow(space: spaceID)
    }
}

extension LittleWindowController: NSMenuItemValidation {
    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(openInSpace(_:)): return spaceID != nil
        case #selector(chooseSpace(_:)): return profileID != nil
        case #selector(goBack(_:)): return tab?.canGoBack ?? false
        case #selector(goForward(_:)): return tab?.canGoForward ?? false
        case #selector(copyLink(_:)): return copyLinkButton.isEnabled
        case #selector(findInPage(_:)): return content.canFind
        case #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)): return content.canFindAgain
        case #selector(zoomInPage(_:)): return application.zoom(of: tab, steps: 1) != nil
        case #selector(zoomOutPage(_:)): return application.zoom(of: tab, steps: -1) != nil
        case #selector(actualSizePage(_:)): return application.zoom(of: tab, steps: 0) != nil
        case #selector(reopenClosedTab(_:)): return profileID.map { !application.state.archiveEntries(in: $0).isEmpty } ?? false
        default: return true
        }
    }
}

extension LittleWindowController: NSWindowDelegate {
    public func windowWillClose(_ notification: Notification) {
        // Forgotten first, so the close below does not find this window and close it again.
        application.littleWindowDidClose(self)
        if !released, application.state.nodes[nodeID] != nil {
            // Closing the window closes its tab as ⌘W would in a browser window: archived, unless it is a blank
            // page nobody typed in, which goes without a trace.
            application.saveSessionNow(nodeID)
            let blank = BrowserTab.isBlankURL(node?.url)
            application.perform([blank ? .deleteNode(nodeID) : .closeTab(nodeID)], in: nil)
        }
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
