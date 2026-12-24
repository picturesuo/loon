// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit

/// The site controls, as Arc lays them out: for the page the window shows, in the window's profile, four page
/// actions (Share, Capture Page, Copy Link as Markdown, Print), the window's extension buttons, the site's settings
/// (zoom, Allow Ads, camera, microphone and the data the site keeps) and the connection's security, with a menu of
/// the rest. The sliders glyph at the address field's end and the address field's site icon open it. Each setting
/// changes the same setting its menu item or prompt does, and the panel reads that setting each time it is shown,
/// so the two always agree.
@MainActor
final class SitePanelController: NSViewController, NSWindowDelegate {
    unowned let application: BrowserApplication
    weak var browserWindow: BrowserWindowController?
    let tab: BrowserTab
    /// The site the settings are for (see `PageZoom.site(of:)`).
    let site: String
    /// The registrable domain whose data is listed and cleared: WebKit keeps a profile's website data in one record
    /// per registrable domain, so one record covers every host and port under it.
    let dataDomain: String

    let shareTile = SiteControlTile(style: .raised)
    let captureTile = SiteControlTile(style: .raised)
    let markdownTile = SiteControlTile(style: .raised)
    let printTile = SiteControlTile(style: .raised)
    let extensionsHeading = SitePanelController.heading("Extensions")
    /// Holds the window's extension buttons (`ExtensionActionBar`) while the panel shows.
    let extensionsHost = NSView()
    let settingsHeading = SitePanelController.heading("Settings")
    let zoomRow = SiteSettingRow(name: "Zoom", symbol: "plus.magnifyingglass", id: "zoom")
    let adsRow = SiteSettingRow(name: "Allow Ads", symbol: "shield.fill", id: "ads")
    let boostRow = SiteSettingRow(name: "Boosts", symbol: "wand.and.stars", id: "boosts")
    let cameraRow = SiteSettingRow(name: "Camera", symbol: "video.fill", id: "camera")
    let microphoneRow = SiteSettingRow(name: "Microphone", symbol: "mic.fill", id: "microphone")
    let dataRow = SiteSettingRow(name: "Site Data", symbol: "internaldrive.fill", id: "data")
    let securityPill = SiteSecurityPill()
    let moreButton = SiteControlTile(style: .round)
    /// The site's data as last read; nil while it is being read or cleared, and for a Chromium page, whose data
    /// WebKit does not keep.
    private(set) var dataRecords: [WKWebsiteDataRecord]?
    /// Counts reads and clears, so an answer that arrives after a newer request is dropped.
    private var dataRequests = 0
    /// The window the panel floats in while it is on screen; nil in hidden runs, which drive the controller alone.
    private(set) var panel: SiteControlsWindow?
    /// The view the caret points at: the address field's sliders glyph or its site icon.
    private weak var anchor: NSView?
    private(set) var isClosed = false

    // Arc's site controls, measured on a 2x screenshot: 235 pt wide with 10 pt insets, tiles 32 pt tall and 8 pt
    // apart, settings rows every 43 pt with a 32 pt round icon.
    static let width: CGFloat = 235
    static let inset: CGFloat = 10
    static let rowHeight: CGFloat = 43

    /// What each camera and microphone choice is called, in their order.
    static let permissionTitles: [(SitePermission, String)] = [(.ask, "Ask"), (.allow, "Allow"), (.block, "Block")]

    init(application: BrowserApplication, window: BrowserWindowController?, tab: BrowserTab, site: String) {
        self.application = application
        self.browserWindow = window
        self.tab = tab
        self.site = site
        dataDomain = RegistrableDomain.of(tab.committedURL?.host() ?? "")
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The site as the panel names it: its host and any non-default port, and its scheme when it is not HTTPS.
    var siteName: String { SiteOrigin(url: URL(string: site))?.displayName ?? site }

    var extensionBar: ExtensionActionBar? { browserWindow?.content.extensionActions }

    var settingRows: [SiteSettingRow] { [zoomRow, adsRow, boostRow, cameraRow, microphoneRow, dataRow] }

    override func loadView() {
        let root = SiteControlsBackground(frame: NSRect(x: 0, y: 0, width: Self.width, height: 420))
        root.identifier = NSUserInterfaceItemIdentifier("sitePanel")
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.popover)
        root.setAccessibilityLabel("Site controls for \(siteName)")

        let actions: [(SiteControlTile, String, String, String, String, Selector)] = [
            (shareTile, "square.and.arrow.up", "Share", "Share", "share", #selector(share)),
            (captureTile, "camera", "Capture Page", "Capture Page  ⇧⌘2", "capture", #selector(capture)),
            (markdownTile, "text.document", "Copy Link as Markdown", "Copy Link as Markdown  ⌥⇧⌘C", "markdown",
             #selector(copyMarkdown)),
            (printTile, "printer", "Print", "Print  ⌘P", "print", #selector(printPage)),
        ]
        for (tile, symbol, label, tip, id, action) in actions {
            tile.image = Theme.symbol(symbol, label, pointSize: 15)
                ?? Theme.symbol("doc.text", label, pointSize: 15)
            tile.toolTip = tip
            tile.setAccessibilityLabel(label)
            tile.identifier = NSUserInterfaceItemIdentifier("sitePanel.\(id)")
            tile.target = self
            tile.action = action
            tile.heightAnchor.constraint(equalToConstant: SiteControlTile.height).isActive = true
        }
        let actionRow = NSStackView(views: actions.map(\.0))
        actionRow.distribution = .fillEqually
        actionRow.spacing = SiteControlTile.gap
        actionRow.heightAnchor.constraint(equalToConstant: SiteControlTile.height).isActive = true

        extensionsHost.identifier = NSUserInterfaceItemIdentifier("sitePanel.extensions")
        extensionsHost.translatesAutoresizingMaskIntoConstraints = false

        zoomRow.choices = { [unowned self] in zoomChoices() }
        boostRow.choices = { [unowned self] in boostChoices() }
        boostRow.setAccessibilityLabel("Boosts for \(siteName)")
        adsRow.choices = { [unowned self] in adsChoices() }
        cameraRow.choices = { [unowned self] in permissionChoices(.camera) }
        microphoneRow.choices = { [unowned self] in permissionChoices(.microphone) }
        dataRow.choices = { [unowned self] in dataChoices() }
        zoomRow.setAccessibilityLabel("Zoom for \(siteName)")
        adsRow.setAccessibilityLabel("Allow ads on \(siteName)")
        cameraRow.setAccessibilityLabel("Camera for \(siteName)")
        microphoneRow.setAccessibilityLabel("Microphone for \(siteName)")
        dataRow.setAccessibilityLabel("Site data for \(dataDomain)")
        let rows = NSStackView(views: settingRows)
        rows.orientation = .vertical
        rows.spacing = 0
        for row in settingRows { row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true }

        let divider = SiteControlsDivider()
        moreButton.image = Theme.symbol("ellipsis", "More", pointSize: 15, weight: .semibold)
        moreButton.toolTip = "More"
        moreButton.setAccessibilityLabel("More for \(siteName)")
        moreButton.identifier = NSUserInterfaceItemIdentifier("sitePanel.more")
        moreButton.target = self
        moreButton.action = #selector(showMore)
        moreButton.widthAnchor.constraint(equalToConstant: SiteControlTile.height).isActive = true
        moreButton.heightAnchor.constraint(equalToConstant: SiteControlTile.height).isActive = true
        let footer = NSStackView()
        footer.addView(securityPill, in: .leading)
        footer.addView(moreButton, in: .trailing)

        let stack = NSStackView(views: [actionRow, extensionsHeading, extensionsHost, settingsHeading, rows, divider, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        // Arc's gaps: 11 pt above a heading, 9 pt under it, 16 pt above the next heading and the divider.
        stack.spacing = 0
        stack.setCustomSpacing(11, after: actionRow)
        stack.setCustomSpacing(9, after: extensionsHeading)
        stack.setCustomSpacing(16, after: extensionsHost)
        // A row's icon sits 5.5 pt inside its 43 pt row, so these gaps are Arc's 9.5 and 16 less that.
        stack.setCustomSpacing(4, after: settingsHeading)
        stack.setCustomSpacing(10.5, after: rows)
        stack.setCustomSpacing(11, after: divider)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: SiteControlsBackground.caretHeight + Self.inset),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.inset),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.inset),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.inset),
            root.widthAnchor.constraint(equalToConstant: Self.width),
        ] + [actionRow, extensionsHost, rows, divider, footer].map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
        view = root
    }

    private static func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .labelColor
        label.setAccessibilityRole(.staticText)
        return label
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        hostExtensions()
        refresh()
        readData()
    }

    /// Takes the window's extension buttons in, under the Extensions heading.
    func hostExtensions() {
        guard isViewLoaded, !isClosed, let bar = extensionBar else { return }
        if bar.superview !== extensionsHost {
            bar.removeFromSuperview()
            bar.translatesAutoresizingMaskIntoConstraints = false
            extensionsHost.addSubview(bar)
            NSLayoutConstraint.activate([
                bar.topAnchor.constraint(equalTo: extensionsHost.topAnchor),
                bar.leadingAnchor.constraint(equalTo: extensionsHost.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: extensionsHost.trailingAnchor),
                bar.bottomAnchor.constraint(equalTo: extensionsHost.bottomAnchor),
            ])
        }
        // The popup an extension opens takes the panel's place, under the address field it was opened from.
        bar.willPerformAction = { [weak self] in self?.close() }
    }

    /// The window rebuilt its extension buttons: the grid may have more or fewer rows.
    func extensionsDidReload() {
        guard isViewLoaded, !isClosed else { return }
        extensionBar?.invalidateIntrinsicContentSize()
        linkKeyViews()
        fitPanel()
    }

    /// Shows the settings as they stand. A window that no longer shows this page on this site closes the panel.
    func refresh() {
        guard isViewLoaded, !isClosed else { return }
        guard browserWindow?.selectedTab === tab, !tab.isClosed, PageZoom.site(of: tab.committedURL) == site else {
            close()
            return
        }
        securityPill.show(tab.addressDisplay.security)
        let zoom = tab.pageZoom ?? 1
        zoomRow.stateText = "\(Int((zoom * 100).rounded()))%"
        let profile = tab.context.profile.id
        // A Chromium page is out of the blocker's reach, and WebKit does not keep its data.
        let adSite = application.adSite(of: tab)
        boostRow.isHidden = browserWindow?.boostURL == nil
        let active = siteBoosts.filter(\.enabled).count
        boostRow.stateText = siteBoosts.isEmpty ? "New Boost" : active == 0 ? "Off" : "\(active) on"
        boostRow.isLit = active > 0
        adsRow.isHidden = adSite == nil
        let adsAllowed = adSite.map { application.store.adsAllowed(onSite: $0, in: profile) } == true
        adsRow.stateText = adsAllowed ? "On" : "Off"
        adsRow.isLit = adsAllowed
        adsRow.isEnabled = application.canAllowAds
        for (row, capability) in [(cameraRow, SiteCapability.camera), (microphoneRow, .microphone)] {
            let permission = application.store.sitePermission(capability, onSite: site, in: profile)
            row.stateText = Self.permissionTitles.first { $0.0 == permission }?.1 ?? "Ask"
            row.isLit = permission == .allow
        }
        dataRow.isHidden = tab.engine != .webkit
        let canAct = browserWindow?.pageWithKeyboard === tab
        for tile in [shareTile, captureTile, markdownTile, printTile] { tile.isEnabled = canAct }
        captureTile.isEnabled = canAct && browserWindow?.canCapturePage == true
        linkKeyViews()
        fitPanel()
    }

    /// Tab moves through every tile and row shown, in reading order, and comes back round.
    private func linkKeyViews() {
        let loop = keyViewLoop
        guard let first = loop.first else { return }
        for (view, next) in zip(loop, loop.dropFirst() + [first]) { view.nextKeyView = next }
        panel?.initialFirstResponder = first
    }

    /// The controls Tab reaches, in order.
    var keyViewLoop: [NSView] {
        let tiles: [NSView] = [shareTile, captureTile, markdownTile, printTile]
            + ((extensionBar?.superview === extensionsHost ? extensionBar?.tiles : nil) ?? [])
        let rows: [NSView] = settingRows.filter { !$0.isHidden }
        return (tiles + rows + [moreButton]).filter(\.canBecomeKeyView)
    }

    // MARK: Showing

    /// Puts the panel in its window under `anchor`, its caret pointing at it, as Arc's does. On screen it floats over
    /// the browser window with the keyboard; in hidden runs the window stays off screen for drawing and driving.
    func present(below anchor: NSView, onScreen: Bool) {
        self.anchor = anchor
        let window = SiteControlsWindow(controller: self)
        window.appearance = anchor.effectiveAppearance
        panel = window
        linkKeyViews()
        fitPanel()
        guard onScreen, let parent = anchor.window else { return }
        parent.addChildWindow(window, ordered: .above)
        window.makeKeyAndOrderFront(nil)
        // Open with nothing ringed, as a menu opens; Tab then starts at the first tile.
        window.makeFirstResponder(window)
        window.invalidateShadow()
    }

    /// Sizes the panel to its content and places it under its anchor, kept on the screen.
    private func fitPanel() {
        guard let panel, let anchor else { return }
        view.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.width, height: view.fittingSize.height)
        let parent = anchor.window
        let anchorInWindow = anchor.convert(anchor.bounds, to: nil)
        let anchorRect = parent?.convertToScreen(anchorInWindow) ?? anchorInWindow
        let screen = parent?.screen?.visibleFrame ?? parent?.frame ?? NSRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000)
        let x = min(max(anchorRect.midX - size.width / 2, screen.minX + 8), screen.maxX - size.width - 8)
        // Arc's caret tip sits 3 pt under the glyph's 28 pt plate.
        let top = anchorRect.midY - 14 - 3
        (view as? SiteControlsBackground)?.caretX = anchorRect.midX - x
        panel.setFrame(NSRect(x: x, y: top - size.height, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        if let bar = extensionBar, bar.superview === extensionsHost {
            bar.willPerformAction = nil
            bar.removeFromSuperview()
        }
        if let panel {
            panel.delegate = nil
            panel.parent?.removeChildWindow(panel)
            panel.contentViewController = nil
            panel.close()
            self.panel = nil
        }
        if browserWindow?.sitePanel === self {
            browserWindow?.sitePanel = nil
            browserWindow?.sidebar.addressField.isShowingSiteControls = false
        }
    }

    /// Escape closes the panel wherever the keyboard is in it.
    override func cancelOperation(_ sender: Any?) { close() }

    /// A click anywhere else, in this window or another app, takes the keyboard from the panel and closes it.
    func windowDidResignKey(_ notification: Notification) { close() }

    // MARK: Page actions

    /// Each action closes the panel first, as Arc's do, so what it opens (the share picker, a sheet) is in front.
    @objc func share() {
        let from = anchor ?? browserWindow?.sidebar.addressField
        close()
        guard let from else { return }
        application.share(tab, from: from)
    }

    @objc func capture() {
        close()
        browserWindow?.capturePage(nil)
    }

    @objc func copyMarkdown() {
        close()
        browserWindow?.copyLinkAsMarkdown(nil)
    }

    @objc func printPage() {
        close()
        browserWindow?.printPage(nil)
    }

    @objc func showMore() {
        let menu = moreMenu()
        guard panel != nil else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: moreButton.bounds.maxY + 4), in: moreButton)
    }

    /// The rest of the site's menu, behind the footer's ... button.
    func moreMenu() -> NSMenu {
        let menu = NSMenu(title: "More")
        menu.autoenablesItems = false
        let zoom = tab.pageZoom ?? 1
        for (title, action, enabled) in [
            ("Copy Link", #selector(copyLink), true),
            ("Reset Zoom to 100%", #selector(resetZoom), zoom != 1),
            ("Clear Cookies and Site Data", #selector(clearData), dataRecords?.isEmpty == false),
            ("Extension Settings…", #selector(extensionSettings), true),
        ] as [(String, Selector, Bool)] {
            if title == "Extension Settings…" { menu.addItem(.separator()) }
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        return menu
    }

    @objc func copyLink() {
        browserWindow?.sidebar.addressField.copyLink()
    }

    @objc func extensionSettings() {
        close()
        ExtensionsSettingsController.show(for: application, profile: tab.context.profile.id)
    }

    // MARK: Settings

    private func zoomChoices() -> [SiteSettingRow.Choice] {
        let zoom = tab.pageZoom ?? 1
        return [
            .init(title: "Zoom Out", isEnabled: PageZoom.zoom(zoom, steps: -1) != zoom) { [weak self] in
                self?.zoom(steps: -1) },
            .init(title: "Zoom In", isEnabled: PageZoom.zoom(zoom, steps: 1) != zoom) { [weak self] in self?.zoom(steps: 1) },
            .init(title: "Reset to 100%", isSelected: zoom == 1, isEnabled: zoom != 1) { [weak self] in self?.resetZoom() },
        ]
    }

    private func zoom(steps: Int) {
        application.zoom(tab, steps: steps)
        refresh()
    }

    /// Back to 100%, which the profile then forgets for the site, as View > Actual Size does.
    @objc func resetZoom() {
        application.zoom(tab, steps: 0)
        refresh()
    }

    private var siteBoosts: [Boost] {
        application.boostLibrary.state.boosts.filter { $0.site == Boost.site(of: tab.committedURL) }
    }

    private func boostChoices() -> [SiteSettingRow.Choice] {
        let boosts = siteBoosts
        var choices = [SiteSettingRow.Choice(title: "New Boost") { [weak self] in self?.edit(nil) }]
        choices.append(.init(title: "Zap") { [weak self] in
            let window = self?.browserWindow
            self?.close()
            window?.startZap()
        })
        if !boosts.isEmpty {
            let turnOn = !boosts.contains(where: \.enabled)
            choices.append(.init(title: turnOn ? "Turn All On" : "Turn All Off") { [weak self] in
                self?.application.boostLibrary.perform(boosts.map { .switchBoost($0.id, enabled: turnOn) },
                                                       in: self?.browserWindow, refresh: false)
            })
            for boost in boosts {
                choices.append(.init(title: boost.name, isSelected: boost.enabled) { [weak self] in self?.edit(boost) })
            }
        }
        let site = Boost.site(of: tab.committedURL)
        for preset in application.presetsToOffer where preset.shared.site == site {
            choices.append(.init(title: "Ready-Made: \(preset.shared.name)") { [weak self] in
                self?.application.turnOn(preset, in: self?.browserWindow)
            })
        }
        return choices
    }

    private func edit(_ boost: Boost?) {
        let window = browserWindow
        close()
        window?.editBoost(boost)
    }

    private func adsChoices() -> [SiteSettingRow.Choice] {
        let allowed = adsRow.isLit
        return [true, false].map { on in
            SiteSettingRow.Choice(title: on ? "On" : "Off", isSelected: on == allowed) { [weak self] in self?.setAds(on) }
        }
    }

    /// The same choice as the address field's Allow Ads on This Site: it reloads the page so its ads show or go.
    private func setAds(_ allowed: Bool) {
        guard adsRow.isLit != allowed else { return }
        application.setAdsAllowed(allowed, on: tab)
        refresh()
    }

    private func permissionChoices(_ capability: SiteCapability) -> [SiteSettingRow.Choice] {
        let current = application.store.sitePermission(capability, onSite: site, in: tab.context.profile.id)
        return Self.permissionTitles.map { permission, title in
            SiteSettingRow.Choice(title: title, isSelected: permission == current) { [weak self] in
                guard let self else { return }
                application.setSitePermission(permission, for: capability, onSite: site, in: tab.context.profile.id)
                refresh()
            }
        }
    }

    private func dataChoices() -> [SiteSettingRow.Choice] {
        [.init(title: "Clear Cookies and Site Data", isEnabled: dataRecords?.isEmpty == false) { [weak self] in
            self?.clearData() }]
    }

    // MARK: Site data

    /// Reads the data the window's profile keeps for the site's registrable domain.
    func readData() {
        guard tab.engine == .webkit else { return }
        dataRequests += 1
        let request = dataRequests
        let store = tab.context.profile.dataStore
        let domain = dataDomain
        dataRecords = nil
        dataRow.stateText = "Looking…"
        Task { @MainActor [weak self] in
            let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
                .filter { $0.displayName == domain }
            guard let self, request == dataRequests else { return }
            show(records)
        }
    }

    /// Removes every kind of data the profile keeps for the site's registrable domain, and nothing of another site's
    /// or another profile's.
    @objc func clearData() {
        guard let records = dataRecords, !records.isEmpty else { return }
        dataRequests += 1
        let request = dataRequests
        let store = tab.context.profile.dataStore
        dataRecords = nil
        dataRow.stateText = "Clearing…"
        Task { @MainActor [weak self] in
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: records)
            guard let self, request == dataRequests else { return }
            readData()
        }
    }

    private func show(_ records: [WKWebsiteDataRecord]) {
        dataRecords = records
        dataRow.stateText = Self.summary(of: records.reduce(into: Set<String>()) { $0.formUnion($1.dataTypes) })
    }

    /// What kinds of data a site keeps, in words: "Cookies and cached files", or "None" when it keeps nothing.
    static func summary(of types: Set<String>) -> String {
        let kinds: [(String, Set<String>)] = [
            ("cookies", [WKWebsiteDataTypeCookies]),
            ("local storage", [WKWebsiteDataTypeLocalStorage, WKWebsiteDataTypeSessionStorage]),
            ("databases", [WKWebsiteDataTypeIndexedDBDatabases, WKWebsiteDataTypeWebSQLDatabases,
                           WKWebsiteDataTypeFileSystem]),
            ("service workers", [WKWebsiteDataTypeServiceWorkerRegistrations]),
            ("cached files", [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
                              WKWebsiteDataTypeOfflineWebApplicationCache, WKWebsiteDataTypeFetchCache]),
        ]
        var names = kinds.filter { !$0.1.isDisjoint(with: types) }.map(\.0)
        if !types.subtracting(kinds.reduce(into: Set<String>()) { $0.formUnion($1.1) }).isEmpty { names.append("other data") }
        guard let last = names.popLast() else { return "None" }
        let text = names.isEmpty ? last : names.joined(separator: ", ") + " and " + last
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

extension BrowserWindowController {
    /// Opens the site controls for the page the window shows, under `anchor` (the address field's sliders glyph or
    /// its site icon): a floating panel over a visible window, or one kept off screen in hidden runs. A page with no
    /// web site opens nothing.
    func presentSitePanel(from anchor: NSView? = nil) {
        sitePanel?.close()
        guard let tab = selectedTab, let site = PageZoom.site(of: tab.committedURL) else { return }
        let controller = SitePanelController(application: application, window: self, tab: tab, site: site)
        sitePanel = controller
        let anchor = anchor ?? sidebar.addressField.siteControlsButton
        let onScreen = !application.isHidden && anchor.window?.isVisible == true
        controller.present(below: anchor, onScreen: onScreen)
        if onScreen { sidebar.addressField.isShowingSiteControls = true }
    }
}

// MARK: - Views

/// The panel's window: borderless and clear, so the background view draws Arc's shape, caret and edge, and able to
/// take the keyboard so Tab and Escape reach the controls.
@MainActor
final class SiteControlsWindow: NSPanel {
    init(controller: SitePanelController) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: SitePanelController.width, height: 400),
                   styleMask: [.borderless], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = true
        becomesKeyOnlyIfNeeded = false
        contentViewController = controller
        delegate = controller
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        (contentViewController as? SitePanelController)?.close()
    }
}

/// Arc's popover body: a rounded card with a caret on top pointing at the glyph that opened it, a 1 pt light edge
/// inside a hairline dark one.
@MainActor
final class SiteControlsBackground: NSView {
    static let caretHeight: CGFloat = 10
    static let caretWidth: CGFloat = 26
    static let corner: CGFloat = 12
    /// The caret tip's distance from the left edge.
    var caretX: CGFloat = SitePanelController.width / 2 { didSet { needsDisplay = true } }

    static let fill = Theme.adaptive(light: NSColor(srgbRed: 0.965, green: 0.965, blue: 0.97, alpha: 1),
                                     dark: NSColor(srgbRed: 0.118, green: 0.114, blue: 0.133, alpha: 1))
    static let edge = Theme.adaptive(light: NSColor.black.withAlphaComponent(0.14), dark: NSColor.white.withAlphaComponent(0.3))
    static let outline = Theme.adaptive(light: NSColor.black.withAlphaComponent(0.08), dark: NSColor.black.withAlphaComponent(0.85))

    var shape: NSBezierPath {
        let width = bounds.width, top = bounds.height - Self.caretHeight, radius = Self.corner
        let half = Self.caretWidth / 2
        let tip = min(max(caretX, radius + half), width - radius - half)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: radius, y: 0))
        path.appendArc(from: NSPoint(x: width, y: 0), to: NSPoint(x: width, y: top), radius: radius)
        path.appendArc(from: NSPoint(x: width, y: top), to: NSPoint(x: 0, y: top), radius: radius)
        path.line(to: NSPoint(x: tip + half, y: top))
        path.curve(to: NSPoint(x: tip, y: top + Self.caretHeight),
                   controlPoint1: NSPoint(x: tip + half * 0.45, y: top), controlPoint2: NSPoint(x: tip + 2.5, y: bounds.height))
        path.curve(to: NSPoint(x: tip - half, y: top),
                   controlPoint1: NSPoint(x: tip - 2.5, y: bounds.height), controlPoint2: NSPoint(x: tip - half * 0.45, y: top))
        path.appendArc(from: NSPoint(x: 0, y: top), to: NSPoint(x: 0, y: 0), radius: radius)
        path.appendArc(from: NSPoint(x: 0, y: 0), to: NSPoint(x: width, y: 0), radius: radius)
        path.close()
        return path
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = shape
        Self.fill.setFill()
        shape.fill()
        Self.outline.setStroke()
        shape.lineWidth = 1
        shape.stroke()
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        // Stroked twice as wide and clipped to the shape: a 1 pt edge just inside it.
        Self.edge.setStroke()
        shape.lineWidth = 2
        shape.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// A square tile of the site controls: a page action (raised, as Arc draws its top row), an extension or the add
/// tile (flat), or the footer's round ... button. In the panel's Tab loop even with Keyboard Navigation off, so every
/// tile has a keyboard path.
@MainActor
class SiteControlTile: NSButton {
    enum Style { case raised, flat, round }
    static let height: CGFloat = 32
    static let gap: CGFloat = 8
    static let corner: CGFloat = 8
    let style: Style
    private var hovering = false

    static let raisedTop = Theme.adaptive(light: NSColor.black.withAlphaComponent(0.04), dark: NSColor.white.withAlphaComponent(0.05))
    static let raisedBottom = Theme.adaptive(light: NSColor.black.withAlphaComponent(0.07), dark: NSColor.black.withAlphaComponent(0.28))
    static let raisedOutline = Theme.adaptive(light: NSColor.black.withAlphaComponent(0.1), dark: NSColor.black.withAlphaComponent(0.55))
    static let flatTop = Theme.adaptive(light: NSColor.black.withAlphaComponent(0.05), dark: NSColor.white.withAlphaComponent(0.09))
    static let flatBottom = Theme.adaptive(light: NSColor.black.withAlphaComponent(0.05), dark: NSColor.white.withAlphaComponent(0.04))
    static let roundFill = Theme.adaptive(light: NSColor.black.withAlphaComponent(0.06), dark: NSColor.white.withAlphaComponent(0.1))

    init(style: Style) {
        self.style = style
        super.init(frame: NSRect(x: 0, y: 0, width: Self.height, height: Self.height))
        trackPointer([.mouseEnteredAndExited, .activeAlways])
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        contentTintColor = .labelColor
        focusRingType = .exterior
        // The extension grid places its tiles by frame; the panel's stacks place the rest.
        translatesAutoresizingMaskIntoConstraints = style == .flat
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    override var acceptsFirstResponder: Bool { isEnabled }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    /// A button keeps its push bezel's alignment insets even unbordered, which grew a 32 pt tile to 40 pt in a stack.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    var tileShape: NSBezierPath {
        style == .round ? NSBezierPath(ovalIn: bounds)
            : NSBezierPath(roundedRect: bounds, xRadius: Self.corner, yRadius: Self.corner)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        let shape = tileShape
        switch style {
        case .raised:
            NSGradient(starting: Self.raisedTop, ending: Self.raisedBottom)?.draw(in: shape, angle: -90)
            Self.raisedOutline.setStroke()
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: Self.corner, yRadius: Self.corner)
            outline.lineWidth = 0.5
            outline.stroke()
        case .flat:
            NSGradient(starting: Self.flatTop, ending: Self.flatBottom)?.draw(in: shape, angle: -90)
        case .round:
            Self.roundFill.setFill()
            shape.fill()
        }
        if isEnabled && (isHighlighted || hovering) {
            (isHighlighted ? Theme.pressFill : Theme.hoverFill).setFill()
            shape.fill()
        }
        super.draw(dirtyRect)
    }

    override func drawFocusRingMask() { tileShape.fill() }
    override var focusRingMaskBounds: NSRect { bounds }
}

/// One of the site's settings as an Arc row: a 32 pt round icon, the setting's name over its state. A click opens
/// the setting's choices in place, over the row, with the current one ticked.
@MainActor
final class SiteSettingRow: NSButton {
    struct Choice {
        let title: String
        var isSelected = false
        var isEnabled = true
        /// Whether a line sets the choice apart from the ones above it.
        var startsGroup = false
        let run: () -> Void

        init(title: String, isSelected: Bool = false, isEnabled: Bool = true, startsGroup: Bool = false, run: @escaping () -> Void) {
            self.title = title
            self.isSelected = isSelected
            self.isEnabled = isEnabled
            self.startsGroup = startsGroup
            self.run = run
        }
    }

    static let iconSize: CGFloat = 32
    let nameLabel: NSTextField
    let stateLabel = NSTextField(labelWithString: "")
    let iconView = NSImageView()
    var choices: () -> [Choice] = { [] }
    /// The choices of the menu last built, which its items run.
    private var shownChoices: [Choice] = []
    private var hovering = false
    /// Drawn white with a dark glyph, as Arc draws a setting that lets the site do something.
    var isLit = false { didSet { if isLit != oldValue { showIcon() } } }
    var stateText: String {
        get { stateLabel.stringValue }
        set { stateLabel.stringValue = newValue }
    }

    static let iconFill = Theme.adaptive(light: NSColor.black.withAlphaComponent(0.1), dark: NSColor.white.withAlphaComponent(0.3))
    static let litFill = Theme.adaptive(light: NSColor.black.withAlphaComponent(0.82), dark: NSColor(srgbRed: 0.93, green: 0.93, blue: 1, alpha: 1))
    static let litGlyph = Theme.adaptive(light: .white, dark: NSColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 1))
    /// Arc cuts an unlit setting's glyph dark out of its grey circle too.
    static let glyph = Theme.adaptive(light: .labelColor, dark: NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1))

    init(name: String, symbol: String, id: String) {
        nameLabel = NSTextField(labelWithString: name)
        super.init(frame: NSRect(x: 0, y: 0, width: 215, height: SitePanelController.rowHeight))
        trackPointer([.mouseEnteredAndExited, .activeAlways])
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .noImage
        focusRingType = .exterior
        identifier = NSUserInterfaceItemIdentifier("sitePanel.\(id)")
        setAccessibilityHelp("Shows the choices")
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: SitePanelController.rowHeight).isActive = true
        target = self
        action = #selector(showChoices)

        iconView.image = Theme.symbol(symbol, name, pointSize: 14, weight: .medium)
        iconView.imageScaling = .scaleNone
        iconView.setAccessibilityElement(false)
        nameLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        stateLabel.font = .systemFont(ofSize: 13)
        stateLabel.textColor = .secondaryLabelColor
        stateLabel.lineBreakMode = .byTruncatingTail
        stateLabel.identifier = NSUserInterfaceItemIdentifier("sitePanel.\(id).state")
        for label in [nameLabel, stateLabel] {
            label.setAccessibilityElement(false)
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let text = NSStackView(views: [nameLabel, stateLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 0
        for view in [iconView, text] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: Self.iconSize),
            iconView.heightAnchor.constraint(equalToConstant: Self.iconSize),
            // Arc's names start 8 pt after the icon, their two lines centered on it.
            text.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            text.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        showIcon()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func showIcon() {
        iconView.contentTintColor = isLit ? Self.litGlyph : Self.glyph
        needsDisplay = true
    }

    override var isEnabled: Bool {
        didSet { [nameLabel, stateLabel, iconView].forEach { $0.alphaValue = isEnabled ? 1 : 0.45 } }
    }

    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    override var acceptsFirstResponder: Bool { isEnabled }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    // The labels and icon are parts of the row: a click anywhere on it is the row's.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) && !isHidden ? self : nil }
    override func accessibilityValue() -> Any? { stateText }

    private var iconRect: NSRect {
        NSRect(x: 0, y: (bounds.height - Self.iconSize) / 2, width: Self.iconSize, height: Self.iconSize)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (isHighlighted || hovering) {
            (isHighlighted ? Theme.pressFill : Theme.hoverFill).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: -4, dy: 0), xRadius: 8, yRadius: 8).fill()
        }
        (isLit ? Self.litFill : Self.iconFill).setFill()
        NSBezierPath(ovalIn: iconRect).fill()
    }

    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill() }
    override var focusRingMaskBounds: NSRect { bounds }

    /// The choices as a menu, the current one ticked; each item does what choosing it in place does.
    func choicesMenu() -> NSMenu {
        shownChoices = choices()
        let menu = NSMenu(title: nameLabel.stringValue)
        menu.autoenablesItems = false
        for (index, choice) in shownChoices.enumerated() {
            let item = NSMenuItem(title: choice.title, action: #selector(choiceMade(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = choice.isSelected ? .on : .off
            item.isEnabled = choice.isEnabled
            if choice.startsGroup { menu.addItem(.separator()) }
            menu.addItem(item)
        }
        return menu
    }

    var choiceTitles: [String] { choices().map(\.title) }

    /// Chooses `title`, as picking it in the row's menu does. False when there is no such choice or it is off.
    @discardableResult
    func choose(_ title: String) -> Bool {
        let menu = choicesMenu()
        guard let item = menu.item(withTitle: title), item.isEnabled else { return false }
        choiceMade(item)
        return true
    }

    @objc private func choiceMade(_ item: NSMenuItem) {
        guard shownChoices.indices.contains(item.tag) else { return }
        shownChoices[item.tag].run()
    }

    @objc func showChoices() {
        let menu = choicesMenu()
        guard window?.isVisible == true else { return }
        // Over the row, the current choice over the name, as a pop-up button opens.
        let selected = menu.items.first { $0.state == .on }
        menu.popUp(positioning: selected, at: NSPoint(x: Self.iconSize + 4, y: bounds.midY + 8), in: self)
    }
}

/// The footer's Secure or Not secure pill, with its lock.
@MainActor
final class SiteSecurityPill: NSView {
    let icon = NSImageView()
    let label = NSTextField(labelWithString: "")
    static let fill = Theme.adaptive(light: NSColor.black.withAlphaComponent(0.045), dark: NSColor.white.withAlphaComponent(0.05))

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("sitePanel.security")
        translatesAutoresizingMaskIntoConstraints = false
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .labelColor
        icon.imageScaling = .scaleNone
        for view in [icon, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.setAccessibilityElement(false)
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        // Arc's pill: 10 pt in, the lock, 5 pt, the word, 10 pt.
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: SiteControlTile.height),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The pill's word for a page's security: Secure over HTTPS with only secure content, Not secure otherwise, and
    /// Local for this Mac's own addresses.
    static func word(for security: AddressDisplay.Security) -> (String, String) {
        switch security {
        case .secure: ("Secure", "lock.fill")
        case .loopback: ("Local", "desktopcomputer")
        case .mixed, .notSecure, .local: ("Not secure", "lock.slash.fill")
        }
    }

    func show(_ security: AddressDisplay.Security) {
        let (word, symbol) = Self.word(for: security)
        label.stringValue = word
        icon.image = Theme.symbol(symbol, word, pointSize: 13, weight: .semibold)
        icon.contentTintColor = security == .secure || security == .loopback ? .labelColor : .systemOrange
        setAccessibilityLabel(AddressField.securityDescription(security))
        toolTip = AddressField.securityDescription(security)
    }

    override func draw(_ dirtyRect: NSRect) {
        Self.fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: SiteControlTile.corner, yRadius: SiteControlTile.corner).fill()
    }
}

/// The line above the footer.
@MainActor
final class SiteControlsDivider: NSView {
    static let color = Theme.adaptive(light: .separatorColor, dark: NSColor.white.withAlphaComponent(0.16))

    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 1).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        Self.color.setFill()
        bounds.fill()
    }
}
