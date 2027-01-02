// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import LoonRuntime
import WebKit

/// The shell side of one profile's extensions: what `tabs.create`, `windows.create`, toolbar
/// popups, permission prompts and tab or window changes requested by an extension do in the
/// real windows. Every page it opens is an ordinary core tab in the profile.
@MainActor
final class ExtensionCoordinator: NSObject {
    unowned let application: BrowserApplication // lint-allow: no-unowned owner reference, to become weak
    let profileID: ProfileID
    unowned let host: ExtensionHost // lint-allow: no-unowned owner reference, to become weak
    /// The profile's extension action state (machine 6): when toolbars rebuild, and which popup is up.
    private(set) var action = ExtensionAction()
    /// The popups and popovers the state names.
    private var popups: [PopupToken: ExtensionActionPopup] = [:]
    private var popovers: [PopupToken: NSPopover] = [:]
    /// The popup a hidden run holds offscreen.
    private var offscreenPopup: PopupToken?
    /// The popup shown (or, in hidden runs, held offscreen), if any.
    var presentedPopups: [ExtensionActionPopup] {
        action.presented.flatMap { popups[$0.popup] }.map { [$0] } ?? []
    }
    /// Hidden runs keep popups in a window that is never ordered in, so they lay out and draw.
    private var popupWindow: NSWindow?
    /// Every permission prompt raised, newest last.
    private(set) var promptsAsked: [ExtensionPermissionRequest] = []

    init(application: BrowserApplication, profileID: ProfileID, host: ExtensionHost) {
        self.application = application
        self.profileID = profileID
        self.host = host
    }

    /// The live page an extension tab belongs to.
    func liveTab(for tab: ExtensionTab) -> BrowserTab? {
        application.liveTabs.values.first { $0.extensionTab === tab }
    }

    /// The browser window an extension window stands for; app windows map to their profile's browser window.
    func browserWindow(for window: ExtensionWindow?) -> BrowserWindowController {
        if let window, let match = application.windows.first(where: {
            $0.profileID == profileID && $0.extensionWindows[profileID] === window
        }) {
            return match
        }
        return application.window(showing: profileID)
            ?? application.openWindow(space: application.state.profiles[profileID]?.lastSelectedSpaceID)
    }

    /// The browser window that owns an extension window, whichever profile it shows now.
    private func owner(of window: ExtensionWindow) throws -> BrowserWindowController {
        guard let owner = application.windows.first(where: { $0.extensionWindows[profileID] === window }) else {
            throw ExtensionHostError.windowNotOpen
        }
        return owner
    }

    /// Opens a page for an extension as a temporary tab and makes sure extensions can see it.
    private func openPage(_ url: URL?, in window: BrowserWindowController, index: Int?, activate: Bool) throws -> BrowserTab {
        let temporary = Set(application.state.children(of: .temporary(window.spaceID)).map(\.id))
        let before = window.extensionWindows[profileID]?.tabs.prefix(index ?? 0)
            .filter { tab in liveTab(for: tab).map { !temporary.contains($0.nodeID) } ?? true }.count ?? 0
        guard let tab = window.newTab(url: url, activate: activate, index: max((index ?? 0) - before, 0)) else {
            throw ExtensionHostError.unsupportedByBrowser("tabs.create")
        }
        tab.ensureWebView()
        return tab
    }

    func dismissPopup() { send(.dismiss) }

    // MARK: The action core

    func send(_ event: ExtensionActionEvent) {
        let (next, effects) = ExtensionActionCore.reduce(action, event)
        action = next
        for effect in effects { run(effect) }
    }

    private func run(_ effect: ExtensionActionEffect) {
        switch effect {
        case .rebuildToolbars:
            application.extensionsDidChange(in: profileID)
        case .closePopup(let token):
            popups.removeValue(forKey: token)?.close()
            if offscreenPopup == token {
                offscreenPopup = nil
                popupWindow?.contentView = nil
            }
        case .closePopover(let token):
            popovers.removeValue(forKey: token)?.close()
        }
    }

    /// Joins every extension `restore()` began loading and tells the toolbars as each one is loaded, so
    /// one extension's button does not wait for a slower one's background (D09).
    func followRestore(of ids: [ExtensionID]) async {
        send(.restoreBegan(ids.map(\.rawValue)))
        let host = self.host
        let joins = ids.map { id in
            Task { @MainActor [weak self] in
                // A deleted profile releases its coordinator; joining then would begin a fresh load on its host.
                guard let self, self.application.extensionCoordinators[self.profileID] === self else { return }
                // Joins the restore's load; an extension disabled since the restore listed it is not loaded again.
                guard host.installedExtension(id)?.isEnabled == true else {
                    self.send(.disabled(id.rawValue))
                    return
                }
                do {
                    try await host.enable(id)
                    self.send(.loaded(id.rawValue, problem: host.installedExtension(id)?.loadError))
                } catch {
                    self.send(.failed(id.rawValue, error.localizedDescription))
                }
            }
        }
        for join in joins { await join.value }
    }
}

extension ExtensionCoordinator: ExtensionHostDelegate {
    func extensionHost(_ host: ExtensionHost, promptFor request: ExtensionPermissionRequest) async -> ExtensionPermissionResponse {
        promptsAsked.append(request)
        return application.askForExtensionAccess(request)
    }

    func extensionHost(_ host: ExtensionHost, actionDidChange state: ExtensionActionState) {
        send(.actionChanged(state.extensionID.rawValue))
    }

    func extensionHost(_ host: ExtensionHost, present popup: ExtensionActionPopup) async throws {
        let token = PopupToken(UUID())
        popups[token] = popup
        let controller = NSViewController()
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 260))
        popup.webView.frame = container.bounds
        popup.webView.autoresizingMask = [.width, .height]
        container.addSubview(popup.webView)
        controller.view = container
        let anchor = popupWindows(for: popup.extensionID, tab: popup.tab).lazy
            .compactMap { $0.content.extensionActions.anchor(for: popup.extensionID) }
            .first { $0.window?.isVisible == true }
        if !application.isHidden, let anchor {
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = controller
            popover.delegate = self
            let popoverToken = PopupToken(UUID())
            popovers[popoverToken] = popover
            // The popup on screen closes first; its popover's late close notice is then not this one's.
            send(.present(token, popover: popoverToken))
            popover.show(from: anchor, opening: .below)
        } else {
            send(.present(token, popover: nil))
            offscreenPopup = token
            let window = popupWindow ?? NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 340, height: 260),
                                                 styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = controller
            popupWindow = window
        }
    }

    /// The windows showing extension `id`'s button that its popup can hang from, best first: the one holding `tab`,
    /// the tab the action was used in, then the key window, then the rest. A private window opened from this profile
    /// shows the buttons of extensions opted into private windows, so its windows count too.
    func popupWindows(for id: ExtensionID, tab: ExtensionTab?) -> [BrowserWindowController] {
        let windows = (application.windows + application.privateBrowsers.flatMap(\.windows))
            .filter { $0.content.extensionActions.anchor(for: id) != nil }
        let holdsTab = { (window: BrowserWindowController) in
            tab?.window.map { tabWindow in window.extensionWindows.values.contains { $0 === tabWindow } } ?? false
        }
        let isKey = { (window: BrowserWindowController) in window.window?.isKeyWindow == true }
        return windows.filter(holdsTab) + windows.filter { !holdsTab($0) && isKey($0) }
            + windows.filter { !holdsTab($0) && !isKey($0) }
    }

    func extensionHost(_ host: ExtensionHost, openTab request: ExtensionOpenTabRequest) async throws -> ExtensionTab {
        // A private window's tabs are its own browser's; one asked for there must not open in a profile window.
        if request.window?.isPrivate == true { throw ExtensionHostError.unsupportedByBrowser("tabs in private windows") }
        let window = browserWindow(for: request.window)
        let tab = try openPage(request.url, in: window, index: request.index, activate: request.active)
        if request.pinned { window.toggleKeep(tab.nodeID) }
        guard let extensionTab = tab.extensionTab else { throw ExtensionHostError.tabNotOpen }
        extensionTab.parent = request.parent
        return extensionTab
    }

    func extensionHost(_ host: ExtensionHost, openWindow request: ExtensionOpenWindowRequest) async throws -> ExtensionWindow {
        if request.isPrivate { throw ExtensionHostError.unsupportedByBrowser("private windows") }
        let space = application.state.profiles[profileID]?.lastSelectedSpaceID
        let window = application.openWindow(space: space)
        let extensionWindow = window.extensionWindow(for: profileID)
        for (index, url) in request.urls.enumerated() {
            _ = try openPage(url, in: window, index: index, activate: index == 0)
        }
        if let frame = request.frame, !application.isHidden { window.window?.setFrame(frame, display: true) }
        return extensionWindow
    }

    func extensionHost(_ host: ExtensionHost, openOptionsPageFor extensionID: ExtensionID, url: URL) async throws {
        guard ExtensionOptionsWindowController.show(extensionID, profile: profileID, in: application) != nil else {
            throw ExtensionHostError.unsupportedByBrowser("options pages")
        }
    }
}

extension BrowserApplication {
    /// Loon's one question for an extension that asks for more access at run time, in either engine. It names the
    /// extension and each thing asked for, and only Allow grants it: it is a modal alert of Loon's own, which no
    /// page or extension can press, and Return answers Don't Allow.
    func askForExtensionAccess(_ request: ExtensionPermissionRequest) -> ExtensionPermissionResponse {
        if let handler = extensionPromptHandler { return handler(request) }
        guard !isHidden else { return .denyAll }
        let asked = request.permissions.sorted().map(ExtensionsSettingsController.describe(permission:))
            + request.hostPatterns.sorted().map(ExtensionsSettingsController.describe(pattern:))
            + request.urls.map(\.absoluteString).sorted()
        let alert = NSAlert()
        alert.messageText = "“\(request.extensionName)” is asking for more access"
        alert.informativeText = asked.joined(separator: "\n")
            + "\n\nOnly allow access you expect this extension to need."
        alert.addButton(withTitle: "Don’t Allow")
        alert.addButton(withTitle: "Allow")
        guard alert.runModal() == .alertSecondButtonReturn else { return .denyAll }
        return ExtensionPermissionResponse(allowedPermissions: request.permissions, allowedHostPatterns: request.hostPatterns,
                                           allowedURLs: request.urls)
    }
}

extension ExtensionCoordinator: ExtensionTabActions, ExtensionWindowActions {
    func activate(_ tab: ExtensionTab) async throws {
        guard let live = liveTab(for: tab) else { throw ExtensionHostError.tabClosed }
        if let window = live.host as? BrowserWindowController {
            window.select(node: live.nodeID)
        } else if live.host is WebAppWindowController {
            application.openAppWindow(live.nodeID)
        } else if let little = live.host as? LittleWindowController, !application.isHidden {
            little.showWindow(nil)
        }
    }

    func close(_ tab: ExtensionTab) async throws {
        guard let live = liveTab(for: tab) else { throw ExtensionHostError.tabClosed }
        if let window = live.host as? BrowserWindowController {
            window.closeNode(live.nodeID)
        } else if let little = live.host as? LittleWindowController {
            little.window?.close()
        } else {
            application.appWindows[live.nodeID]?.window?.close()
        }
    }

    /// "Pinned" maps to kept: a kept tab stays in its space after it closes.
    func setPinned(_ pinned: Bool, for tab: ExtensionTab) async throws {
        guard let live = liveTab(for: tab), let node = application.state.nodes[live.nodeID], node.kind == .tab else {
            throw ExtensionHostError.unsupportedByBrowser("tabs.update(pinned) for this tab")
        }
        guard node.isKept != pinned else { return }
        let window = (live.host as? BrowserWindowController) ?? browserWindow(for: nil)
        window.toggleKeep(live.nodeID)
    }

    func duplicate(_ tab: ExtensionTab, active: Bool) async throws -> ExtensionTab {
        guard let live = liveTab(for: tab), let window = live.host as? BrowserWindowController else {
            throw ExtensionHostError.unsupportedByBrowser("tabs.duplicate")
        }
        guard let copy = window.newTab(url: live.url, activate: active, after: live) else { throw ExtensionHostError.tabClosed }
        copy.ensureWebView()
        guard let extensionTab = copy.extensionTab else { throw ExtensionHostError.tabNotOpen }
        return extensionTab
    }

    func focus(_ window: ExtensionWindow) async throws {
        let browser = try owner(of: window)
        if !application.isHidden { browser.showWindow(nil) }
        if browser.profileID == profileID { host.focusWindow(window) }
    }

    func close(_ window: ExtensionWindow) async throws {
        let owner = try owner(of: window)
        guard let shown = owner.window else { return }
        // close() skips windowShouldClose, which keeps a window whose note text could not be saved.
        guard owner.windowShouldClose(shown) else { throw ExtensionHostError.windowKeptOpen }
        shown.close()
    }
}

extension ExtensionCoordinator: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        // Only this coordinator's own popovers count, and only the presented one closes its popup (D14).
        guard let popover = notification.object as? NSPopover,
              let token = popovers.first(where: { $0.value === popover })?.key else { return }
        popovers[token] = nil
        send(.popoverClosed(token))
    }
}

/// The window's extension buttons: each enabled extension's toolbar action for the page with the keyboard, with its
/// badge, as tiles four to a row, then a tile that opens Loon's extension settings. They show in the site controls
/// (`SitePanelController`), as Arc's do; a click runs the action through the profile's host.
@MainActor
final class ExtensionActionBar: NSView {
    weak var presenter: ContentViewController?
    private(set) var buttons: [ExtensionID: ExtensionActionButton] = [:]
    /// The buttons in toolbar order.
    private(set) var orderedButtons: [ExtensionID] = []
    private weak var tab: BrowserTab?
    /// Whether the last load was for a tab rather than none; nil before the first load.
    private var loadedForTab: Bool?
    /// Opens Loon's extension settings for the window's profile.
    let addButton = SiteControlTile(style: .flat)
    /// Where a popup points while its button is not on screen: the site controls are closed, or were closed to
    /// make way for the popup.
    var fallbackAnchor: (() -> NSView?)?
    /// Called just before a button's action runs, so the site controls can close first.
    var willPerformAction: (() -> Void)?

    static let columns = 4

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = NSUserInterfaceItemIdentifier("extension.tiles")
        addButton.image = Theme.symbol("plus", "Add Extensions", pointSize: 14, weight: .medium)
        addButton.toolTip = "Extension Settings"
        addButton.setAccessibilityLabel("Extension settings")
        addButton.identifier = NSUserInterfaceItemIdentifier("extension.add")
        addButton.target = self
        addButton.action = #selector(showSettings)
        addSubview(addButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// Whether the buttons are `tab`'s, as last loaded. Once a tab they were loaded for is gone, they are no one's.
    func isShowing(_ tab: BrowserTab?) -> Bool {
        guard let loadedForTab else { return false }
        return tab === self.tab && (tab != nil) == loadedForTab
    }

    func reload(for tab: BrowserTab?) {
        let toolbar = FlowTrace.begin("ExtensionToolbar")
        defer { FlowTrace.end(toolbar) }
        self.tab = tab
        loadedForTab = tab != nil
        buttons.values.forEach { $0.removeFromSuperview() }
        buttons.removeAll()
        orderedButtons.removeAll()
        defer { invalidateIntrinsicContentSize(); needsLayout = true }
        if let tab, let chromium = tab.context.profile.chromiumExtensionCoordinator {
            reloadChromium(tab, chromium)
            return
        }
        guard let tab, let host = tab.context.profile.extensions else { return }
        // A private window shows only the extensions opted into private windows, the only ones WebKit lets act there.
        let isPrivate = tab.context.profile.isPrivate
        for installed in host.installedExtensions where installed.isEnabled && installed.isLoaded
            && (!isPrivate || installed.allowsPrivateBrowsing) {
            guard let state = host.actionState(for: installed.id, in: tab.extensionTab) else { continue }
            let button = ExtensionActionButton(extensionID: installed.id)
            button.image = host.actionIcon(for: installed.id, size: CGSize(width: 16, height: 16), in: tab.extensionTab)
                ?? Theme.symbol("puzzlepiece.extension", installed.displayName, pointSize: 13)
            button.badgeText = state.badgeText
            button.isEnabled = state.isEnabled
            let label = state.label.isEmpty ? installed.displayName : state.label
            button.toolTip = label
            button.setAccessibilityLabel(state.badgeText.isEmpty ? label : "\(label), \(state.badgeText)")
            button.target = self
            button.action = #selector(clicked(_:))
            buttons[installed.id] = button
            orderedButtons.append(installed.id)
            addSubview(button)
        }
    }

    /// A Chromium profile's buttons: each running extension with a toolbar action, as its bridge state says.
    private func reloadChromium(_ tab: BrowserTab, _ coordinator: ChromiumExtensionCoordinator) {
        for installed in coordinator.host.installedExtensions where installed.isEnabled && installed.isLoaded {
            guard let state = coordinator.buttonState(for: installed.id, in: tab) else { continue }
            let button = ExtensionActionButton(extensionID: installed.id)
            button.image = state.icon ?? Theme.symbol("puzzlepiece.extension", installed.displayName, pointSize: 13)
            button.badgeText = state.badgeText
            button.isEnabled = state.isEnabled
            let label = state.title.isEmpty ? installed.displayName : state.title
            button.toolTip = label
            button.setAccessibilityLabel(state.badgeText.isEmpty ? label : "\(label), \(state.badgeText)")
            button.target = self
            button.action = #selector(clicked(_:))
            buttons[installed.id] = button
            orderedButtons.append(installed.id)
            addSubview(button)
        }
    }

    func button(for id: ExtensionID) -> ExtensionActionButton? { buttons[id] }

    /// The tiles in reading order: the extensions', then the settings tile.
    var tiles: [NSButton] { orderedButtons.compactMap { buttons[$0] } + [addButton] }

    /// Where an extension's popup points: its tile while the site controls show it, else the fallback.
    func anchor(for id: ExtensionID) -> NSView? {
        guard let button = buttons[id] else { return nil }
        return button.window?.isVisible == true ? button : fallbackAnchor?() ?? button
    }

    override var intrinsicContentSize: NSSize {
        let rows = (tiles.count + Self.columns - 1) / Self.columns
        let height = CGFloat(rows) * SiteControlTile.height + CGFloat(max(rows - 1, 0)) * SiteControlTile.gap
        return NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    override func layout() {
        super.layout()
        let width = (bounds.width - CGFloat(Self.columns - 1) * SiteControlTile.gap) / CGFloat(Self.columns)
        for (index, tile) in tiles.enumerated() {
            let column = index % Self.columns, row = index / Self.columns
            tile.frame = NSRect(x: CGFloat(column) * (width + SiteControlTile.gap),
                                y: CGFloat(row) * (SiteControlTile.height + SiteControlTile.gap),
                                width: width, height: SiteControlTile.height)
        }
    }

    @objc func clicked(_ sender: Any?) {
        guard let id = (sender as? ExtensionActionButton)?.extensionID, let tab else { return }
        willPerformAction?()
        if let chromium = tab.context.profile.chromiumExtensionCoordinator {
            chromium.performAction(for: id, in: tab)
            return
        }
        guard let host = tab.context.profile.extensions else { return }
        do {
            try host.performAction(for: id, in: tab.extensionTab)
        } catch {
            (presenter?.presenter as? BrowserWindowController)?.sidebar.showNotice(error.localizedDescription)
        }
    }

    /// Loon's extension settings, for the profile of the page the buttons act on.
    @objc func showSettings() {
        guard let window = presenter?.presenter as? BrowserWindowController else { return }
        willPerformAction?()
        ExtensionsSettingsController.show(for: window.application, profile: tab?.context.profile.id ?? window.profileID)
    }
}

/// An extension's tile, with its badge at the icon's top right as Arc draws it.
@MainActor
final class ExtensionActionButton: SiteControlTile {
    let extensionID: ExtensionID
    var badgeText = "" { didSet { needsDisplay = true } }

    init(extensionID: ExtensionID) {
        self.extensionID = extensionID
        super.init(style: .flat)
        identifier = NSUserInterfaceItemIdentifier("extension.action")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !badgeText.isEmpty else { return }
        let text = NSAttributedString(string: badgeText, attributes: [
            .font: NSFont.systemFont(ofSize: 8, weight: .bold), .foregroundColor: NSColor.white])
        let size = text.size()
        // The 16 pt icon sits in the middle; the badge overlaps its top right corner.
        let width = max(size.width + 5, 11)
        let rect = NSRect(x: bounds.midX + 4, y: bounds.midY - 13, width: width, height: 11)
        NSColor.systemRed.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5.5, yRadius: 5.5).fill()
        text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.minY + (rect.height - size.height) / 2))
    }
}
