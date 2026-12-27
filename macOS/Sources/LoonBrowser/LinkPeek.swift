// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime

/// Which link clicks open in a Peek, chosen in Settings > General. Both are on by default, as in Arc. Kept in the
/// library's folder, so each library (and each test run) has its own.
struct LinkSettings: Codable, Equatable {
    /// A link to another site, clicked in a favorite or a kept tab, opens in a Peek.
    var peeksOtherSites = true
    /// Any link clicked with Shift opens in a Peek.
    var shiftClickPeeks = true

    static let fileName = "LinkSettings.json"

    init(peeksOtherSites: Bool = true, shiftClickPeeks: Bool = true) {
        self.peeksOtherSites = peeksOtherSites
        self.shiftClickPeeks = shiftClickPeeks
    }

    /// A key missing from the file keeps its default, so a later setting does not reset the others.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        peeksOtherSites = try container.decodeIfPresent(Bool.self, forKey: .peeksOtherSites) ?? true
        shiftClickPeeks = try container.decodeIfPresent(Bool.self, forKey: .shiftClickPeeks) ?? true
    }

    static func load(from directory: URL) -> LinkSettings {
        guard let data = try? Data(contentsOf: directory.appending(path: fileName)),
              let settings = try? JSONDecoder().decode(LinkSettings.self, from: data) else { return LinkSettings() }
        return settings
    }

    func save(to directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: directory.appending(path: Self.fileName), options: .atomic)
    }
}

/// Whether a clicked link opens in a Peek rather than where it was clicked.
@MainActor
enum LinkPeekPolicy {
    /// Meeting sites hand off to their own apps or need the whole window, so they never peek (as in Arc).
    static let meetingHosts = ["meet.google.com", "zoom.us", "teams.microsoft.com"]

    static func isMeeting(_ url: URL) -> Bool {
        meetingHosts.contains { BrowserTab.host(url.host(), isWithin: $0) }
    }

    /// - Parameters:
    ///   - page: the address of the page the link was clicked in.
    ///   - fromKeptPage: the page is a favorite or a kept tab (or web app) of the sidebar.
    static func opensPeek(link: URL, from page: URL?, fromKeptPage: Bool, shift: Bool, settings: LinkSettings) -> Bool {
        guard BrowserTab.webSchemes.contains(link.scheme?.lowercased() ?? ""), !isMeeting(link) else { return false }
        if shift, settings.shiftClickPeeks { return true }
        guard fromKeptPage, settings.peeksOtherSites, let page,
              BrowserTab.webSchemes.contains(page.scheme?.lowercased() ?? "") else { return false }
        // Another registrable domain, not another host: docs.google.com to drive.google.com stays in the tab.
        return !RegistrableDomain.isSameSite(page, link)
    }
}

/// A browser window's Peek: a linked page shown in a panel over the page area, in the profile of the page it
/// came from, until it is closed, opened as a tab or put in a split view. Its page has no row and is never
/// saved. One per window; a second link replaces the first. (The hidden sidebar's floating panel is
/// `SidebarPeek`.)
@MainActor
final class LinkPeek: NSObject {
    /// A Peek just closed, for Reopen Closed Tab (⇧⌘T) until a tab is archived after it.
    struct Closed {
        var url: URL
        var title: String
        var sessionState: Data?
        var profileID: ProfileID
        /// The profile's newest archived tab when the Peek closed: a different one means a tab closed since.
        var newestArchived: NodeID?
    }

    unowned let browser: BrowserWindowController
    /// The Peek's page while it shows.
    private(set) var tab: BrowserTab?
    /// The node of the page the Peek opened from, which Open in Split View puts it beside.
    private(set) var origin: NodeID?
    private(set) var view: LinkPeekView?
    private(set) var closed: Closed?
    /// Test seam: where Copy Link writes.
    var pasteboard = NSPasteboard.general

    init(browser: BrowserWindowController) {
        self.browser = browser
    }

    var isOpen: Bool { tab != nil }

    // MARK: Opening and closing

    /// Shows `url` in the Peek, in `source`'s profile, replacing a Peek already showing.
    func open(_ url: URL, from source: BrowserTab) {
        show(BrowserTab(nodeID: NodeID(), context: source.context, url: url), origin: source.nodeID)
    }

    private func show(_ page: BrowserTab, origin: NodeID?) {
        close(remembering: false)
        page.host = self
        tab = page
        self.origin = origin
        closed = nil
        let overlay = view ?? makeView()
        overlay.isHidden = false
        overlay.alphaValue = 1
        if let pageView = page.ensurePage() { overlay.host(pageView) }
        overlay.refresh(page)
        fadeIn(overlay)
        if let pageView = page.pageView { browser.window?.makeFirstResponder(pageView.keyView) }
    }

    /// Closes the Peek and releases its page; `remembering` keeps it for Reopen Closed Tab.
    func close(remembering: Bool = true) {
        guard let tab else { return }
        if remembering, let url = tab.url, !BrowserTab.isBlankURL(url) {
            closed = Closed(url: url, title: tab.title, sessionState: tab.sessionStateData,
                            profileID: tab.context.profile.id,
                            newestArchived: browser.state.archiveEntries(in: tab.context.profile.id).first?.id)
        }
        self.tab = nil
        origin = nil
        browser.peek.followFullScreenPage()
        tab.close()
        view?.isHidden = true
        browser.focusShownPage()
    }

    /// Whether ⇧⌘T would bring the last Peek back: it closed in this window's profile and no tab was archived since.
    var canReopen: Bool {
        guard let closed, closed.profileID == browser.profileID, browser.selectedTab != nil else { return false }
        return browser.state.archiveEntries(in: closed.profileID).first?.id == closed.newestArchived
    }

    /// Shows the last closed Peek again, with its history, over the page shown now.
    @discardableResult
    func reopen() -> Bool {
        guard canReopen, let closed, let source = browser.selectedTab else { return false }
        let page = BrowserTab(nodeID: NodeID(), context: source.context, url: closed.url, title: closed.title,
                              sessionState: closed.sessionState)
        show(page, origin: source.nodeID)
        return true
    }

    /// The window's selection moved: the Peek belonged to the page that was shown.
    func selectionDidChange() {
        if isOpen { close() }
    }

    // MARK: Actions

    /// Makes the Peek's live page a temporary tab at the top of Tabs and shows it, with no reload.
    @discardableResult
    func openAsTab() -> NodeID? {
        guard let id = adoptAsTab() else { return nil }
        browser.select(node: id)
        browser.focusShownPage()
        return id
    }

    /// Puts the Peek's page beside the page it came from in a split view (or adds it to the split shown).
    @discardableResult
    func openInSplitView() -> NodeID? {
        let from = origin
        guard let id = adoptAsTab() else { return nil }
        if let from, browser.selectedNodeID == from {
            browser.openSplitView(with: id)
        }
        if browser.selectedNodeID != id { browser.select(node: id) }
        browser.focusShownPage()
        return id
    }

    /// Hands the live page to the window as a temporary tab, leaving the Peek closed with nothing to reopen.
    private func adoptAsTab() -> NodeID? {
        guard let tab else { return nil }
        let location = Location(.temporary(browser.spaceID), index: 0)
        guard browser.application.adoptPeekPage(tab, at: location, in: browser) else { return nil }
        self.tab = nil
        origin = nil
        tab.pageView?.escapeHandler = nil
        tab.pageView?.removeFromSuperview()
        view?.isHidden = true
        return tab.nodeID
    }

    /// The Peek's address without its tracking parameters, as the window's Copy Link gives it (`CleanLink`).
    func copyLink() {
        guard let shown = tab?.addressDisplay.link, !shown.isEmpty else { return }
        let link = CleanLink.cleaned(shown)
        pasteboard.declareTypes([.string, .URL], owner: nil)
        guard pasteboard.setString(link, forType: .string), pasteboard.setString(link, forType: .URL) else { return }
        view?.copiedSign.show(for: shown)
    }

    // MARK: View

    private func makeView() -> LinkPeekView {
        let overlay = LinkPeekView()
        overlay.onDismiss = { [weak self] in self?.close() }
        overlay.onOpenAsTab = { [weak self] in self?.openAsTab() }
        overlay.onOpenInSplitView = { [weak self] in self?.openInSplitView() }
        overlay.onCopyLink = { [weak self] in self?.copyLink() }
        overlay.onReload = { [weak self] in self?.tab?.reload() }
        let root = browser.pageArea.view
        overlay.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(overlay, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            overlay.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            overlay.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            overlay.topAnchor.constraint(equalTo: root.topAnchor),
            overlay.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        view = overlay
        return overlay
    }

    private func fadeIn(_ overlay: LinkPeekView) {
        guard browser.window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        overlay.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            overlay.animator().alphaValue = 1
        }
    }
}

// MARK: - The Peek's page

extension LinkPeek: TabHost, TabPresenting {
    func tabDidChange(_ tab: BrowserTab) {
        guard tab === self.tab else { return }
        // The Peek has no prompt bar: a page that asks something (a dialog, the camera or microphone) becomes a
        // tab, where the question is shown, rather than waiting unseen.
        if !tab.prompts.isEmpty {
            // After the page's own change is told: the move redraws the window and selects the new tab.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.tab === tab, !tab.prompts.isEmpty else { return }
                self.openAsTab()
            }
            return
        }
        view?.refresh(tab)
    }

    func tabFullScreenDidChange(_ tab: BrowserTab) { browser.tabFullScreenDidChange(tab) }

    /// The Peek shows no progress line.
    func tabProgressDidChange(_ tab: BrowserTab) {}

    /// Extensions meet the page if it becomes a tab (`BrowserWindowController.take`).
    func tabDidCreateWebView(_ tab: BrowserTab) {}

    /// A popup from the Peek opens as a tab, as one from any page does, and the Peek's page becomes the tab above
    /// it first. Showing the popup closes a Peek, and a sign-in popup reports back to the page that opened it, so a
    /// page still in the Peek would be gone, with what was typed in it, before the sign-in could finish.
    func tab(_ tab: BrowserTab, openPopup source: BrowserTab.PopupSource, requestedURL: URL?) -> BrowserTab? {
        if tab === self.tab, adoptAsTab() != nil { browser.take(tab) }
        return browser.tab(tab, openPopup: source, requestedURL: requestedURL)
    }

    func tab(_ tab: BrowserTab, openInNewTab url: URL, activate: Bool) {
        browser.newTab(url: url, activate: activate)
    }

    func tab(_ tab: BrowserTab, openInLittleWindow url: URL) {
        browser.tab(tab, openInLittleWindow: url)
    }

    func tabRequestsClose(_ tab: BrowserTab) {
        if tab === self.tab { close(remembering: false) }
    }

    func tab(_ tab: BrowserTab, runOpenPanel options: OpenPanelOptions,
             completion: @escaping @MainActor ([URL]?) -> Void) {
        browser.tab(tab, runOpenPanel: options, completion: completion)
    }

    /// The Peek's link gave a file: the download goes on, and there is no page to show.
    func tabDidBecomeDownloadOnly(_ tab: BrowserTab) {
        if tab === self.tab { close(remembering: false) }
    }

    func liveTabWillClose(_ tab: BrowserTab) {}
}

// MARK: - LinkPeekView

/// The Peek over the page area: the page dimmed, and a rounded panel 90 % of the area's width and height
/// with a bar (the site, Close, Copy Link, Open in Split View, Open as Tab) above the Peek's page, or above what
/// stopped that page when it has none to show.
@MainActor
final class LinkPeekView: NSView {
    static let share: CGFloat = 0.9
    static let barHeight: CGFloat = 36

    let panel = NSView()
    let bar = NSView()
    let pageContainer = NSView()
    /// Over the page rather than in its place: the page keeps the keyboard, so Escape still closes the Peek.
    let problemView = ProblemView()
    let site = NSTextField(labelWithString: "")
    let closeButton = BarButton(symbol: "xmark", label: "Close Peek (Esc)", id: "linkPeek.close", side: 26)
    let copyLinkButton = BarButton(symbol: "link", label: "Copy Link", id: "linkPeek.copyLink", side: 26)
    let splitButton = BarButton(symbol: "rectangle.split.2x1", label: "Open in Split View",
                                id: "linkPeek.split", side: 26)
    let openAsTabButton = BarButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Open as Tab (⌘O)",
                                    id: "linkPeek.openAsTab", side: 26)
    private(set) lazy var copiedSign = CopiedSign(on: copyLinkButton, pointSize: 14)
    var onDismiss: (() -> Void)?
    var onOpenAsTab: (() -> Void)?
    var onOpenInSplitView: (() -> Void)?
    var onCopyLink: (() -> Void)?
    var onReload: (() -> Void)?
    private weak var hostedPage: (any PageView)?

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("linkPeek")
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Peek")

        let shadow = NSView()
        shadow.wantsLayer = true
        shadow.shadow = Theme.cardShadow(alpha: 0.3, blur: 24, y: -6)
        panel.wantsLayer = true
        panel.layer?.cornerRadius = PageAreaController.islandRadius
        panel.layer?.cornerCurve = .continuous
        panel.layer?.masksToBounds = true
        panel.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        panel.identifier = NSUserInterfaceItemIdentifier("linkPeek.panel")

        site.font = .systemFont(ofSize: 12, weight: .medium)
        site.textColor = .secondaryLabelColor
        site.alignment = .center
        site.lineBreakMode = .byTruncatingMiddle
        site.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for (button, action) in [(closeButton, #selector(closePressed)), (copyLinkButton, #selector(copyLinkPressed)),
                                 (splitButton, #selector(splitPressed)), (openAsTabButton, #selector(openAsTabPressed))] {
            button.target = self
            button.action = action
            button.contentTintColor = .secondaryLabelColor
        }
        let actions = NSStackView(views: [copyLinkButton, splitButton, openAsTabButton])
        actions.spacing = 2
        for child in [closeButton, site, actions] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(child)
        }
        problemView.isHidden = true
        problemView.actionButton.target = self
        problemView.actionButton.action = #selector(reloadPressed)
        for child in [bar, pageContainer, problemView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            panel.addSubview(child)
        }
        for child in [shadow, panel] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        NSLayoutConstraint.activate([
            panel.centerXAnchor.constraint(equalTo: centerXAnchor),
            panel.centerYAnchor.constraint(equalTo: centerYAnchor),
            panel.widthAnchor.constraint(equalTo: widthAnchor, multiplier: Self.share),
            panel.heightAnchor.constraint(equalTo: heightAnchor, multiplier: Self.share),
            shadow.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            shadow.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            shadow.topAnchor.constraint(equalTo: panel.topAnchor),
            shadow.bottomAnchor.constraint(equalTo: panel.bottomAnchor),

            bar.topAnchor.constraint(equalTo: panel.topAnchor),
            bar.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: Self.barHeight),
            pageContainer.topAnchor.constraint(equalTo: bar.bottomAnchor),
            pageContainer.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            pageContainer.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            pageContainer.bottomAnchor.constraint(equalTo: panel.bottomAnchor),
            problemView.topAnchor.constraint(equalTo: pageContainer.topAnchor),
            problemView.leadingAnchor.constraint(equalTo: pageContainer.leadingAnchor),
            problemView.trailingAnchor.constraint(equalTo: pageContainer.trailingAnchor),
            problemView.bottomAnchor.constraint(equalTo: pageContainer.bottomAnchor),

            closeButton.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 6),
            closeButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            actions.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -6),
            actions.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            site.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            site.centerXAnchor.constraint(equalTo: bar.centerXAnchor).withPriority(.defaultHigh),
            site.leadingAnchor.constraint(greaterThanOrEqualTo: closeButton.trailingAnchor, constant: 8),
            site.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -8),
        ])
        // The shadow view draws only its layer's shadow, from a rounded path the panel's size.
        shadow.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        shadow.layer?.cornerRadius = PageAreaController.islandRadius
        shadow.layer?.cornerCurve = .continuous
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func host(_ page: any PageView) {
        if hostedPage !== page, hostedPage?.superview === pageContainer { hostedPage?.removeFromSuperview() }
        hostedPage = page
        page.translatesAutoresizingMaskIntoConstraints = false
        pageContainer.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: pageContainer.topAnchor),
            page.leadingAnchor.constraint(equalTo: pageContainer.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: pageContainer.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: pageContainer.bottomAnchor),
        ])
        // Escape in the Peek's page closes the Peek, as in Arc.
        page.escapeHandler = { [weak self, weak page] in
            guard let self, let page, self.hostedPage === page, !self.isHidden else { return false }
            self.onDismiss?()
            return true
        }
    }

    /// The site the Peek shows, by host, never by title, and what stopped its page, if anything did.
    func refresh(_ tab: BrowserTab) {
        // After a failed load `tab.url` is still the page before it, or nil when there was none.
        let name = SplitPaneHeader.siteName(PageLifecycle.addressURL(tab.page) ?? tab.url) ?? tab.displayTitle
        site.stringValue = name
        site.toolTip = tab.pageError == nil ? tab.displayTitle : name
        copyLinkButton.isEnabled = !tab.addressDisplay.link.isEmpty
        copiedSign.pageShows(tab.addressDisplay.link)
        problemView.show(problemOf: tab)
    }

    override func updateLayer() {
        let dark = Theme.isDark(effectiveAppearance)
        layer?.backgroundColor = NSColor.black.withAlphaComponent(dark ? 0.5 : 0.32).cgColor
        panel.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }

    override var wantsUpdateLayer: Bool { true }

    /// A click on the dimmed page closes the Peek; one in the panel goes to the panel.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !panel.frame.contains(point) { onDismiss?() }
    }

    override func cancelOperation(_ sender: Any?) { onDismiss?() }

    /// ⌘O opens the Peek as a tab, as in Arc. The window offers key equivalents to its views before the menu
    /// bar, so this runs ahead of the page and of the menu bar's ⌘O for little windows.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "o" {
            onOpenAsTab?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @objc private func closePressed() { onDismiss?() }
    @objc private func copyLinkPressed() { onCopyLink?() }
    @objc private func splitPressed() { onOpenInSplitView?() }
    @objc private func openAsTabPressed() { onOpenAsTab?() }
    @objc private func reloadPressed() { onReload?() }
}
