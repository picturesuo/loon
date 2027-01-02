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
public final class WebAppWindowController: PageWindowController {
    let titleLabel = NSTextField(labelWithString: "")
    let openInBrowserButton = BarButton(symbol: "rectangle.on.rectangle", label: "Open as Tab in Browser",
                                        id: "app.openInBrowser", side: 24)

    init(application: BrowserApplication, nodeID: NodeID) {
        super.init(application: application, nodeID: nodeID, size: NSSize(width: 1024, height: 720),
                   minSize: NSSize(width: 420, height: 320), id: "app")
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        openInBrowserButton.target = self; openInBrowserButton.action = #selector(openInBrowser)
        bar.addSubview(titleLabel)
        bar.addSubview(openInBrowserButton)
        installBar(height: 34) { buttons in [
            titleLabel.leadingAnchor.constraint(equalTo: buttons.trailingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: openInBrowserButton.leadingAnchor, constant: -10),
            openInBrowserButton.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
            openInBrowserButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        ] }
        window?.center()
        if !application.isHidden {
            window?.setFrameAutosaveName(StorageNames.webAppWindowFrame(nodeID),
                                         replacing: StorageNames.Legacy.all.map { $0.webAppWindowFrame(nodeID) })
        }
        syncWithState()
    }

    /// Links that leave the app's site open as browser tabs.
    override var navigationScope: String? { (node?.homeURL ?? node?.url)?.host() }
    override var extensionWindowType: WKWebExtension.WindowType { .popup }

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

    /// The settings of the space whose look the app's window takes: the one last shown in its profile, since
    /// more than one may show the app.
    private var spaceSettings: SpaceSettings {
        let state = application.state
        let space = state.profileID(ofNode: nodeID).flatMap { state.profiles[$0]?.lastSelectedSpaceID }
        return space.flatMap { state.spaces[$0]?.settings } ?? state.selectedSpace.settings
    }

    /// Recolors the window's chrome with the sidebar look, without reloading anything else.
    func applyTint() { bar.tint = NSColor(application.shownTint(for: spaceSettings)) }

    override func refresh() {
        let tab = self.tab
        backButton.isEnabled = tab?.canGoBack ?? false
        forwardButton.isEnabled = tab?.canGoForward ?? false
        reloadButton.isEnabled = tab != nil
        if let tab, !tab.displayTitle.isEmpty { titleLabel.stringValue = tab.displayTitle }
    }

    @objc func findNextMatch(_ sender: Any?) { content.findNext() }
    @objc func findPreviousMatch(_ sender: Any?) { content.findPrevious() }

    /// Shows the app as a tab in a browser window of its profile, keeping the same page.
    @objc func openInBrowser() {
        guard let profile = application.state.profileID(ofNode: nodeID) else { return }
        application.perform([.setDisplayMode(nodeID, .tab)], in: nil)
        let only = node.flatMap(application.state.onlySpace)
        let space = only ?? application.state.profiles[profile]!.lastSelectedSpaceID
        let browser = application.windows.first { $0.spaceID == space } ?? application.window(showing: profile)
            ?? application.openWindow(space: space)
        if only == nil { browser.select(node: nodeID) } else { browser.showFound(node: nodeID) }
        if !application.isHidden { browser.showWindow(nil) }
    }

    // MARK: TabHost

    /// The app's start address was a download: the window stays, on the neutral page, with the app's home kept.
    override func tabDidBecomeDownloadOnly(_ tab: BrowserTab) {
        application.settleDownloadOnlyTab(tab, in: nil)
        content.refresh(tab)
        refresh()
    }

    /// A browser window of the app's profile, opened if there is none.
    override func browserWindow() -> BrowserWindowController? {
        guard let profile = application.state.profileID(ofNode: nodeID) else { return nil }
        if let window = application.window(showing: profile) { return window }
        let space = application.state.profiles[profile]?.lastSelectedSpaceID
        return application.openWindow(space: space)
    }

    // MARK: NSWindowDelegate

    public override func windowWillClose(_ notification: Notification) {
        if !released, tab != nil {
            // Closing an app keeps it: the core reports it unloaded and its row stays.
            application.prepareToClose([nodeID])
            application.perform([.closeTab(nodeID)], in: nil)
        }
        super.windowWillClose(notification)
        application.appWindowDidClose(self)
    }
}

// MARK: - Menu bar commands (first responder chain)

extension WebAppWindowController: MenuDeciding {
    @objc func zoomInPage(_ sender: Any?) { application.zoom(tab, steps: 1) }
    @objc func zoomOutPage(_ sender: Any?) { application.zoom(tab, steps: -1) }
    @objc func actualSizePage(_ sender: Any?) { application.zoom(tab, steps: 0) }
    @objc func toggleContentBlocking(_ sender: Any?) { application.setBlocksAdsAndTrackers(!application.store.blocksAdsAndTrackers) }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { menuDecision(menuItem) ?? false }

    func menuDecision(_ menuItem: NSMenuItem) -> Bool? {
        if let page = validatePageCommand(menuItem) { return page }
        switch menuItem.action {
        case #selector(findInPage(_:)): return content.canFind
        case #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)): return content.canFindAgain
        case #selector(zoomInPage(_:)): return application.canZoom(tab, steps: 1)
        case #selector(zoomOutPage(_:)): return application.canZoom(tab, steps: -1)
        case #selector(actualSizePage(_:)): return application.canZoom(tab, steps: 0)
        case #selector(toggleContentBlocking(_:)): return application.validateBlockingItem(menuItem)
        case #selector(showHistory(_:)), #selector(showLibrary(_:)): return true
        default: return nil
        }
    }
}
