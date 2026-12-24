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
public final class LittleWindowController: PageWindowController {
    /// About the size Arc gives Little Arc.
    static let size = NSSize(width: 900, height: 640)

    /// The address another app asked for, so the same link again brings this window forward.
    let openedURL: URL?
    let addressField = AddressField()
    let copyLinkButton = BarButton(symbol: "link", label: "Copy Link", id: "little.copyLink", side: 24)
    let openInSpaceButton = NSButton(title: "", target: nil, action: nil)

    init(application: BrowserApplication, nodeID: NodeID, openedURL: URL?) {
        self.openedURL = openedURL
        super.init(application: application, nodeID: nodeID, size: Self.size, minSize: NSSize(width: 480, height: 320),
                   id: "little")
        window?.identifier = NSUserInterfaceItemIdentifier("little")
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
        bar.addSubview(addressField)
        bar.addSubview(copyLinkButton)
        bar.addSubview(openInSpaceButton)
        installBar(height: 40) { buttons in [
            addressField.leadingAnchor.constraint(equalTo: buttons.trailingAnchor, constant: 8),
            addressField.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            addressField.heightAnchor.constraint(equalToConstant: 28),
            addressField.widthAnchor.constraint(equalToConstant: 460).withPriority(.defaultHigh),
            copyLinkButton.leadingAnchor.constraint(equalTo: addressField.trailingAnchor, constant: 4),
            copyLinkButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            openInSpaceButton.leadingAnchor.constraint(greaterThanOrEqualTo: copyLinkButton.trailingAnchor, constant: 8),
            openInSpaceButton.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
            openInSpaceButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        ] }
        // Centered on the screen the person is using; the frame is never saved, so each one opens the same way.
        let screen = NSScreen.main ?? NSScreen.screens.first
        if let visible = screen?.visibleFrame {
            window?.setFrameOrigin(NSPoint(x: visible.midX - Self.size.width / 2, y: visible.midY - Self.size.height / 2))
        }
        syncWithState()
    }

    var profileID: ProfileID? { application.state.profileID(ofNode: nodeID) }
    /// The space whose Tabs list the page is in.
    var spaceID: SpaceID? { node?.container.spaceID }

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

    override func refresh() {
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
        } else if let url = addressField.uneditedAddress {
            tab.load(url, typed: true)
        } else if let destination = tab.context.addressInput.resolve(addressField.stringValue) {
            let typed = if case .url = destination { true } else { false }
            tab.load(destination.url, typed: typed)
        }
        refresh()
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

    // MARK: TabHost

    override func tabDidChange(_ tab: BrowserTab) {
        super.tabDidChange(tab)
        for window in application.windows where window.profileID == profileID { window.sidebar.refresh(tab) }
    }

    override func tabDidBecomeDownloadOnly(_ tab: BrowserTab) {
        // A temporary tab that only downloaded closes without an archive entry; so does its window.
        application.settleDownloadOnlyTab(tab, in: nil)
        if application.state.nodes[nodeID] != nil, !BrowserTab.isBlankURL(application.state.nodes[nodeID]?.url) {
            content.refresh(tab)
            refresh()
        } else {
            window?.close()
        }
    }

    /// Page-opened windows (sign-in popups and the like) and ⌘-clicked links open as tabs in a browser window of the
    /// page's space, as in Little Arc: one on the space, else one of its profile, else a new one on the space.
    override func browserWindow() -> BrowserWindowController? {
        guard let profile = profileID else { return nil }
        if let space = spaceID, let window = application.windows.first(where: { $0.spaceID == space }) { return window }
        return application.window(showing: profile) ?? application.openWindow(space: spaceID)
    }

    // MARK: NSWindowDelegate

    public override func windowWillClose(_ notification: Notification) {
        // Forgotten first, so the close below does not find this window and close it again.
        application.littleWindowDidClose(self)
        if !released, application.state.nodes[nodeID] != nil {
            // Closing the window closes its tab as ⌘W would in a browser window: archived, unless it is a blank
            // page nobody typed in, which goes without a trace.
            application.saveSessionNow(nodeID)
            let blank = BrowserTab.isBlankURL(node?.url)
            application.perform([blank ? .deleteNode(nodeID) : .closeTab(nodeID)], in: nil)
        }
        super.windowWillClose(notification)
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
