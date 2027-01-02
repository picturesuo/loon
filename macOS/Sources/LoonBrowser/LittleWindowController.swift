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
    private lazy var copiedSign = CopiedSign(on: copyLinkButton, pointSize: 14)
    let openInSpacePlate = OpenInSpacePlate()

    init(application: BrowserApplication, nodeID: NodeID, openedURL: URL?) {
        self.openedURL = openedURL
        super.init(application: application, nodeID: nodeID, size: Self.size, minSize: NSSize(width: 480, height: 320),
                   id: "little")
        window?.identifier = NSUserInterfaceItemIdentifier("little")
        copyLinkButton.target = self; copyLinkButton.action = #selector(copyLink(_:))
        addressField.target = self
        addressField.action = #selector(addressCommitted)
        addressField.onFinishEditing = { [weak self] in self?.focusPage() }
        addressField.siteCompletion.complete(from: { [weak application] in application },
                                             profile: { [weak self] in self?.profileID })
        addressField.onSearchTyped = { [weak self] typed in
            guard let self, let tab else { return }
            tab.load(tab.context.addressInput.search(typed).url)
        }
        addressField.translatesAutoresizingMaskIntoConstraints = false
        openInSpacePlate.openButton.target = self
        openInSpacePlate.openButton.action = #selector(openInSpaceButtonPressed)
        openInSpacePlate.otherSpacesButton.target = self
        openInSpacePlate.otherSpacesButton.action = #selector(chooseSpace(_:))
        // A narrow window gives up the address field's room first, then the plate's, and is never held wider than its
        // minimum: both give way below the window's own size (`windowSizeStayPut`, 500).
        openInSpacePlate.setContentCompressionResistancePriority(.init(480), for: .horizontal)
        addressField.setContentCompressionResistancePriority(.init(470), for: .horizontal)
        bar.addSubview(addressField)
        bar.addSubview(copyLinkButton)
        bar.addSubview(openInSpacePlate)
        installBar(height: 40) { buttons in [
            addressField.leadingAnchor.constraint(equalTo: buttons.trailingAnchor, constant: 8),
            addressField.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            addressField.heightAnchor.constraint(equalToConstant: 28),
            addressField.widthAnchor.constraint(equalToConstant: 460).withPriority(.init(470)),
            addressField.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
            addressField.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
            copyLinkButton.leadingAnchor.constraint(equalTo: addressField.trailingAnchor, constant: 4),
            copyLinkButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            openInSpacePlate.leadingAnchor.constraint(greaterThanOrEqualTo: copyLinkButton.trailingAnchor, constant: 8),
            openInSpacePlate.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
            openInSpacePlate.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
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
        openInSpacePlate.spaceName = name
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
        copiedSign.pageShows(tab?.addressDisplay.link ?? "")
        addressField.show(tab?.addressDisplay ?? AddressDisplay(text: "", security: .local))
        window?.title = tab.map { $0.displayTitle.isEmpty ? "Little Window" : $0.displayTitle } ?? "Little Window"
    }

    func focusAddressField() {
        fullScreenCover.leave()
        addressField.focus()
    }

    private func focusPage() {
        guard let window, let page = tab?.pageView, page.window === window else { return }
        window.makeFirstResponder(page.keyView)
    }

    @objc private func addressCommitted() {
        guard let tab else { return }
        addressField.revalidateSiteCompletion()
        if let site = addressField.completedSite {
            tab.load(site.url, typed: true)
        } else if let url = addressField.pageAddress {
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

    /// ⌥⌘O, the plate's arrow, and Open in <space> with Option held: asks which of the profile's spaces to open the page in.
    @objc func chooseSpace(_ sender: Any?) {
        let menu = spaceMenu()
        guard !application.isHidden, let view = window?.contentView else { return }
        let below = NSPoint(x: openInSpacePlate.plate.minX, y: openInSpacePlate.plate.minY - 4)
        menu.popUp(positioning: nil, at: openInSpacePlate.convert(below, to: view), in: view)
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
    /// The sign goes on this window's own button, which is always in view, not in the address field beside it.
    @objc func copyLink(_ sender: Any?) {
        let address = addressField.display.link
        if addressField.copyLink(address) { copiedSign.show(for: address) }
    }
    @objc func openLocation(_ sender: Any?) { focusAddressField() }
    @objc func closeTab(_ sender: Any?) { window?.performClose(sender) }
    @objc func findNextMatch(_ sender: Any?) { content.findNext() }
    @objc func findPreviousMatch(_ sender: Any?) { content.findPrevious() }
    @objc func zoomInPage(_ sender: Any?) { application.zoom(tab, steps: 1) }
    @objc func zoomOutPage(_ sender: Any?) { application.zoom(tab, steps: -1) }
    @objc func actualSizePage(_ sender: Any?) { application.zoom(tab, steps: 0) }

    /// ⇧⌘T: brings back what was closed last in the profile, a single tab in a little window and the rest in a browser
    /// window, which has rows for it.
    @objc func reopenClosedTab(_ sender: Any?) {
        guard let profile = profileID, let close = application.lastClose(in: profile) else { return }
        if case .tabs(let closed, _) = close, case let tabs = closed.filter(application.isClosed), tabs.count == 1 {
            guard application.perform([.restoreArchived(tabs[0].id)], in: nil) != nil else { return }
            application.openLittleWindow(showing: tabs[0].id)
        } else if let browser = browserWindow() {
            browser.reopenClosedTab()
            if !application.isHidden { browser.showWindow(nil) }
        }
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
            application.prepareToClose([nodeID])
            let blank = BrowserTab.isBlankURL(node?.url)
            application.perform([blank ? .deleteNode(nodeID) : .closeTab(nodeID)], in: nil)
        }
        super.windowWillClose(notification)
    }
}

extension LittleWindowController: MenuDeciding {
    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { menuDecision(menuItem) ?? false }

    func menuDecision(_ menuItem: NSMenuItem) -> Bool? {
        switch menuItem.action {
        case #selector(openInSpace(_:)): return spaceID != nil
        case #selector(chooseSpace(_:)): return profileID != nil
        case #selector(goBack(_:)): return tab?.canGoBack ?? false
        case #selector(goForward(_:)): return tab?.canGoForward ?? false
        case #selector(copyLink(_:)): return copyLinkButton.isEnabled
        case #selector(findInPage(_:)): return content.canFind
        case #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)): return content.canFindAgain
        case #selector(zoomInPage(_:)): return application.canZoom(tab, steps: 1)
        case #selector(zoomOutPage(_:)): return application.canZoom(tab, steps: -1)
        case #selector(actualSizePage(_:)): return application.canZoom(tab, steps: 0)
        case #selector(reopenClosedTab(_:)): return profileID.flatMap { application.lastClose(in: $0) } != nil
        case #selector(reloadPage(_:)): return tab.map { !$0.isBlank } ?? false
        case #selector(stopLoading(_:)): return tab?.isLoading ?? false
        case #selector(openInChosenSpace(_:)), #selector(openLocation(_:)), #selector(closeTab(_:)): return true
        default: return nil
        }
    }
}

/// The little window's Open in <space>, as Arc's: one flat plate like the address field's, holding a button that opens
/// the page in its space and, past a hairline, an arrow that lists the profile's spaces. With too little room the
/// shortcut goes first, then the end of the space's name.
@MainActor
final class OpenInSpacePlate: NSView {
    static let height: CGFloat = 28
    let openButton = OpenInSpaceButton()
    let otherSpacesButton = BarButton(symbol: "chevron.down", label: "Open in Other Space", id: "little.otherSpaces",
                                      side: OpenInSpacePlate.height, pointSize: 10)
    private var hovered: NSButton? { didSet { if hovered !== oldValue { needsDisplay = true } } }
    private var pressed: NSButton? { didSet { if pressed !== oldValue { needsDisplay = true } } }

    var spaceName = "" {
        didSet {
            guard spaceName != oldValue else { return }
            openButton.spaceName = spaceName
            invalidateIntrinsicContentSize()
            needsLayout = true
        }
    }

    /// Where the plate is drawn: the trailing part of the view. The view keeps the room the shortcut left, up to its
    /// width, so the shortcut comes back as soon as the window is wide enough, ahead of the address field growing.
    private(set) var plate = NSRect.zero { didSet { if plate != oldValue { needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        trackPointer([.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp])
        otherSpacesButton.toolTip = "Open in Other Space (⌥⌘O)"
        otherSpacesButton.contentTintColor = .secondaryLabelColor
        // A menu opens as the button goes down, so one press can go on to a space.
        otherSpacesButton.sendAction(on: .leftMouseDown)
        for button in [openButton, otherSpacesButton] {
            button.pressed = { [weak self, weak button] down in
                guard let self, let button else { return }
                pressed = down ? button : nil
                // The menu took the pointer's moves while it was open.
                if !down, let window { hover(at: window.mouseLocationOutsideOfEventStream) }
            }
            addSubview(button)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            otherSpacesButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            otherSpacesButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: openButton.width(showingShortcut: true) + Self.height, height: Self.height)
    }

    override func layout() {
        super.layout()
        let room = bounds.width - Self.height
        openButton.showsShortcut = room >= openButton.width(showingShortcut: true)
        let width = min(room, openButton.width(showingShortcut: openButton.showsShortcut))
        openButton.frame = NSRect(x: room - width, y: 0, width: width, height: bounds.height)
        plate = NSRect(x: room - width, y: 0, width: width + Self.height, height: bounds.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSBezierPath(roundedRect: plate, xRadius: Theme.sidebarCorner, yRadius: Theme.sidebarCorner).addClip()
        Theme.sidebarFill.setFill()
        plate.fill(using: .sourceOver)
        if let lit = pressed ?? hovered {
            (pressed == nil ? Theme.hoverFill : Theme.pressFill).setFill()
            lit.frame.fill(using: .sourceOver)
        }
        Theme.sidebarDivider.setFill()
        NSRect(x: otherSpacesButton.frame.minX, y: bounds.midY - 7, width: 1, height: 14).fill(using: .sourceOver)
    }

    override func mouseEntered(with event: NSEvent) { hover(at: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { hover(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { hovered = nil }

    private func hover(at point: NSPoint) {
        let point = convert(point, from: nil)
        hovered = [openButton, otherSpacesButton].first { $0.frame.contains(point) }
    }
}

/// The words and shortcut of an `OpenInSpacePlate`, which draws the plate behind them.
@MainActor
final class OpenInSpaceButton: PressButton {
    private static let leading: CGFloat = 10, trailing: CGFloat = 8, gap: CGFloat = 6
    private static let shortcut = NSAttributedString(string: "⌘O", attributes: [
        .font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor,
    ])
    private static let chip = NSSize(width: ceil(shortcut.size().width) + 10, height: 18)

    var spaceName = "" {
        didSet {
            let oneLine = NSMutableParagraphStyle()
            oneLine.lineBreakMode = .byTruncatingTail
            let words = NSMutableAttributedString(string: "Open in ", attributes: [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor,
            ])
            words.append(NSAttributedString(string: spaceName, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: NSColor.labelColor,
            ]))
            words.addAttribute(.paragraphStyle, value: oneLine, range: NSRange(location: 0, length: words.length))
            attributedTitle = words
            toolTip = "\(words.string) (⌘O)"
        }
    }
    var showsShortcut = true { didSet { if showsShortcut != oldValue { needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        isBordered = false
        identifier = NSUserInterfaceItemIdentifier("little.openInSpace")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The width that shows the whole name.
    func width(showingShortcut: Bool) -> CGFloat {
        Self.leading + ceil(attributedTitle.size().width) + (showingShortcut ? Self.gap + Self.chip.width : 0) + Self.trailing
    }

    override func draw(_ dirtyRect: NSRect) {
        let size = attributedTitle.size()
        var end = bounds.maxX - Self.trailing
        if showsShortcut {
            let chip = NSRect(x: end - Self.chip.width, y: (bounds.height - Self.chip.height) / 2,
                              width: Self.chip.width, height: Self.chip.height)
            Theme.sidebarFill.setFill()
            NSBezierPath(roundedRect: chip, xRadius: 5, yRadius: 5).fill()
            let text = Self.shortcut.size()
            Self.shortcut.draw(at: NSPoint(x: chip.midX - text.width / 2, y: chip.midY - text.height / 2))
            end = chip.minX - Self.gap
        }
        attributedTitle.draw(with: NSRect(x: Self.leading, y: (bounds.height - size.height) / 2,
                                          width: end - Self.leading, height: size.height),
                             options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: Theme.sidebarCorner, yRadius: Theme.sidebarCorner).fill()
    }
}
