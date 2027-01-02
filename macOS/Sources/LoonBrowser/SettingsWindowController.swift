// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The pages of Loon > Settings… (⌘,), in the order its sidebar lists them.
enum SettingsPane: String, CaseIterable {
    case general, appearance, privacy, passwords, boosts, extensions

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .privacy: "Privacy"
        case .passwords: "Passwords"
        case .boosts: "Boosts"
        case .extensions: "Extensions"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintbrush"
        case .privacy: "hand.raised"
        case .passwords: "key"
        case .boosts: "wand.and.stars"
        case .extensions: "puzzlepiece.extension"
        }
    }
}

/// Loon > Settings… (⌘,): Loon's choices in one window, a page at a time, kept out of the menu bar as Arc keeps them.
/// It is drawn as the browser is: its pages listed on the sidebar's glass and tint, the one shown on a card beside it.
/// The window redraws when a choice changes elsewhere, such as View > Block Ads and Trackers
/// (`BrowserApplication.settingsDidChange`).
/// A library has one Settings window; a private window's is the one of the library that opened it.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, MenuDeciding {
    private static var controllers: [ObjectIdentifier: SettingsWindowController] = [:]

    static func shared(for application: BrowserApplication) -> SettingsWindowController? {
        controllers[ObjectIdentifier(application)]
    }

    /// Drops the Settings window of a browser that is shutting down, and stops the panes' work still waiting, which
    /// would otherwise read the library after it is gone.
    static func forget(_ application: BrowserApplication) {
        guard let controller = controllers.removeValue(forKey: ObjectIdentifier(application)) else { return }
        controller.extensionsIfShown?.close()
        controller.privacyIfShown?.stopWaitingForList()
        controller.close()
    }

    /// Opens Settings on `pane`, or on the pane it last showed when nil, with its Privacy and Extensions panes on
    /// `profile` (the selected profile when nil). A hidden run makes the window but never shows it.
    @discardableResult
    static func show(for application: BrowserApplication, pane: SettingsPane? = nil,
                     profile: ProfileID? = nil) -> SettingsWindowController {
        let application = application.privateParent ?? application
        let existing = shared(for: application)
        let controller = existing ?? SettingsWindowController(application: application)
        controllers[ObjectIdentifier(application)] = controller
        controller.show(profile: profile ?? application.state.selectedProfile.id)
        controller.select(pane ?? controller.pane)
        // Asked for by name, the page opens on its list; ⌘, leaves the page as it was.
        if pane == .extensions { controller.extensions.showList() }
        if existing == nil { controller.window?.center() }
        if !application.isHidden { controller.showWindow(nil) }
        return controller
    }

    unowned let application: BrowserApplication // lint-allow: no-unowned owner reference, to become weak
    /// The pane shown, and the one Settings opens on next.
    private(set) var pane = SettingsPane.general
    /// The profile the Privacy and Extensions pages open on.
    private(set) var profileID: ProfileID
    /// Each pane once it was first shown; until then it reads nothing.
    private(set) var generalIfShown: GeneralSettingsPane?
    private(set) var appearanceIfShown: AppearanceSettingsPane?
    private(set) var privacyIfShown: PrivacySettingsPane?
    private(set) var passwordsIfShown: PasswordSettingsPane?
    private(set) var boostsIfShown: BoostSettings?
    private(set) var extensionsIfShown: ExtensionsSettingsController?
    /// The window's size when it is made. A person can change it, and it stays the same from page to page.
    static let size = NSSize(width: 720, height: 540)
    static let minimumSize = NSSize(width: 640, height: 440)
    static let sidebarWidth: CGFloat = 192
    /// How far the page's card stays from the window's top, right and bottom edges.
    static let cardInset: CGFloat = 8
    /// How far below the window's top its buttons and the page's title are centered.
    static let titleLine: CGFloat = 30
    /// Where a page's first tile, and the sidebar's first row, start below the window's top.
    static let contentTop: CGFloat = 60
    /// The room a page has under its title at the window's first size.
    static let pageSize = NSSize(width: size.width - sidebarWidth - cardInset,
                                 height: size.height - contentTop + SettingsPage.topPadding - cardInset)

    let root = SettingsRootView()
    private(set) var rows: [SettingsSidebarRow] = []
    private let card = SettingsCardView()
    private let titleLabel = NSTextField(labelWithString: "")
    /// Holds what the Extensions and Passwords pages show on the title's line in place of the title.
    private let headerHost = NSView()
    private let pageHost = NSView()
    private let buttonPlacement = WindowButtonPlacement()

    private init(application: BrowserApplication) {
        self.application = application
        profileID = application.state.selectedProfile.id
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("settings")
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentMinSize = Self.minimumSize
        // The green button makes the window larger; full screen would lay the title bar out without the sidebar's line.
        window.collectionBehavior = [.fullScreenNone]
        super.init(window: window)
        window.delegate = self
        build(in: window)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func build(in window: NSWindow) {
        rows = SettingsPane.allCases.map { pane in
            let row = SettingsSidebarRow(pane: pane)
            row.target = self
            row.action = #selector(rowChosen(_:))
            row.move = { [weak self] offset in self?.move(by: offset) }
            return row
        }
        root.move = { [weak self] offset in self?.move(by: offset) }
        root.onChange = { [weak self] in self?.applyChrome() }
        let sidebar = NSStackView(views: rows)
        sidebar.orientation = .vertical
        sidebar.spacing = Theme.rowHeight - Theme.rowPlateHeight
        sidebar.setAccessibilityElement(true)
        sidebar.setAccessibilityRole(.radioGroup)
        sidebar.setAccessibilityLabel("Settings pages")
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        for view in [sidebar, card, titleLabel, headerHost, pageHost] as [NSView] { view.translatesAutoresizingMaskIntoConstraints = false }
        root.addSubview(sidebar)
        root.addSubview(card)
        for view in [titleLabel, headerHost, pageHost] { card.addSubview(view) }
        NSLayoutConstraint.activate(rows.map { $0.widthAnchor.constraint(equalTo: sidebar.widthAnchor) } + [
            sidebar.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.contentTop),
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Theme.sidebarInset),
            sidebar.widthAnchor.constraint(equalToConstant: Self.sidebarWidth - 2 * Theme.sidebarInset),
            card.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.cardInset),
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.sidebarWidth),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -Self.cardInset),
            card.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -Self.cardInset),
            titleLabel.centerYAnchor.constraint(equalTo: root.topAnchor, constant: Self.titleLine),
            // A label draws its words 2 points in.
            titleLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: SettingsForm.margin - 2),
            headerHost.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            headerHost.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            headerHost.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            headerHost.heightAnchor.constraint(equalToConstant: BoostTile.pillHeight),
            pageHost.topAnchor.constraint(equalTo: root.topAnchor, constant: Self.contentTop - SettingsPage.topPadding),
            pageHost.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            pageHost.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            pageHost.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        window.contentView = root
        window.setContentSize(Self.size)
        window.initialFirstResponder = root
        root.placeWindowButtons = { [weak self] in self?.buttonPlacement.place() }
        buttonPlacement.placeBeforeDrawing = { [weak root] in root?.needsLayout = true }
        buttonPlacement.place(in: window, inset: 0, line: Self.titleLine)
        applyChrome()
    }

    /// The space Settings draws and edits the color of, as last shown.
    private var followed: (id: SpaceID, name: String, accent: RGBAColor)?

    /// Shows the selected space's color once another space is selected or its name or color changed. Called after every
    /// command, so it does nothing for any other change.
    func followSelectedSpace() {
        let space = application.state.selectedSpace
        if let followed, followed == (space.id, space.name, space.settings.accent) { return }
        appearanceIfShown?.reload()
        applyChrome()
    }

    /// Paints the sidebar's glass with the look the selected space's sidebar has now.
    private func applyChrome() {
        let space = application.state.selectedSpace
        followed = (space.id, space.name, space.settings.accent)
        let chrome = root.show(tint: application.shownTint(for: space.settings))
        for row in rows { row.chrome = chrome }
    }

    var general: GeneralSettingsPane {
        if let generalIfShown { return generalIfShown }
        let pane = GeneralSettingsPane(application: application)
        generalIfShown = pane
        return pane
    }

    var appearance: AppearanceSettingsPane {
        if let appearanceIfShown { return appearanceIfShown }
        let pane = AppearanceSettingsPane(application: application)
        appearanceIfShown = pane
        return pane
    }

    var privacy: PrivacySettingsPane {
        if let privacyIfShown { return privacyIfShown }
        let pane = PrivacySettingsPane(application: application, profile: profileID)
        privacyIfShown = pane
        return pane
    }

    var passwords: PasswordSettingsPane {
        if let passwordsIfShown { return passwordsIfShown }
        let pane = PasswordSettingsPane(application: application, profile: profileID)
        passwordsIfShown = pane
        return pane
    }

    var extensions: ExtensionsSettingsController {
        if let extensionsIfShown { return extensionsIfShown }
        let pane = ExtensionsSettingsController(application: application)
        extensionsIfShown = pane
        _ = pane.view
        pane.select(profile: profileID)
        return pane
    }

    func controller(for pane: SettingsPane) -> NSViewController {
        switch pane {
        case .general: return general
        case .appearance: return appearance
        case .privacy: return privacy
        case .passwords: return passwords
        case .boosts:
            if let boostsIfShown { return boostsIfShown }
            let pane = BoostSettings(library: application)
            boostsIfShown = pane
            return pane
        case .extensions: return extensions
        }
    }

    /// Points the Privacy, Passwords and Extensions pages at `profile`, as each opening of Settings does from a window.
    private func show(profile: ProfileID) {
        guard application.state.profiles[profile] != nil else { return }
        profileID = profile
        privacyIfShown?.select(profile: profile)
        passwordsIfShown?.select(profile: profile)
        extensionsIfShown?.select(profile: profile)
    }

    /// Shows `pane` on the card. The window keeps its size: a page with more to show scrolls.
    func select(_ pane: SettingsPane) {
        guard let window else { return }
        let view = controller(for: pane).view
        self.pane = pane
        window.title = pane.title
        titleLabel.stringValue = pane.title
        for row in rows { row.isSelected = row.pane == pane }
        reload(pane)
        guard view.superview !== pageHost else { return }
        let inSidebar = window.firstResponder is SettingsSidebarRow
        let header = pane == .extensions ? extensions.header : pane == .passwords ? passwords.header : nil
        titleLabel.isHidden = header != nil
        for (host, part) in [(headerHost, header), (pageHost, view)] as [(NSView, NSView?)] {
            for shown in host.subviews { shown.removeFromSuperview() }
            guard let part else { continue }
            part.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(part)
            NSLayoutConstraint.activate([
                part.topAnchor.constraint(equalTo: host.topAnchor), part.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                part.trailingAnchor.constraint(equalTo: host.trailingAnchor), part.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            ])
        }
        SettingsForm.linkKeyViews(in: root)
        restKeyboard(before: nil)
        if inSidebar { window.makeFirstResponder(rows.first { $0.pane == pane }) }
    }

    /// Rings nothing on a page just shown: Tab goes on to `view`, or to the page's top, not from a control of the page
    /// before.
    private func restKeyboard(before view: NSView?) {
        root.nextKeyView = view ?? SettingsForm.keyViews(in: card).first { $0.canBecomeKeyView }
        window?.makeFirstResponder(root)
    }

    /// Puts the keyboard right after the page made of `parts` redrew, where `held` had it before. A control keeps it, or
    /// the one that took its place under the same identifier. When the page `moved` on to another, or that control is
    /// gone, nothing is ringed and Tab goes on to `next`, or to the page's top.
    func restoreKeyboard(_ held: NSResponder?, in parts: [NSView], moved: Bool, next: NSView? = nil) {
        guard let window, parts.contains(where: { $0.window === window }) else { return }
        // Hiding or removing the control that has the keyboard makes AppKit hand it to some other one.
        if held is SettingsSidebarRow {
            window.makeFirstResponder(held)
            return
        }
        // A field being typed in holds the keyboard through its window's field editor. Making the field first
        // responder again would select its text, so the next letter would replace it: leave the editor alone.
        if !moved, let editor = held as? NSTextView, editor.isFieldEditor, window.firstResponder === editor,
           let field = editor.delegate as? NSView, parts.contains(where: { field.isDescendant(of: $0) }) { return }
        if !moved, held === root, let waiting = root.nextKeyView, waiting.window === window, waiting.canBecomeKeyView { return }
        let taker = moved ? nil : parts.flatMap(SettingsForm.keyViews(in:)).first { control in
            guard control.canBecomeKeyView, let held = held as? NSView else { return false }
            return control === held || (control.identifier != nil && control.identifier == held.identifier)
        }
        guard let taker else { return restKeyboard(before: next) }
        if window.firstResponder !== taker { window.makeFirstResponder(taker) }
    }

    /// Redraws the pages shown so far from the stored preferences. The Extensions page redraws on its own, when its
    /// profile's extensions change (`BrowserApplication.extensionsDidChange`), and the Boosts page with the library
    /// (`BrowserApplication.refreshBoosts`).
    func reload() {
        generalIfShown?.reload()
        appearanceIfShown?.reload()
        privacyIfShown?.reload()
        passwordsIfShown?.reload()
        applyChrome()
    }

    private func reload(_ pane: SettingsPane) {
        switch pane {
        case .general: generalIfShown?.reload()
        case .appearance: appearanceIfShown?.reload()
        case .privacy: privacyIfShown?.reload()
        case .passwords: passwordsIfShown?.reload()
        case .boosts: boostsIfShown?.reload()
        case .extensions: break
        }
    }

    /// A deleted profile is no longer offered; a pane that showed it shows the selected profile instead.
    func profileWasDeleted(_ id: ProfileID) {
        if profileID == id { profileID = application.state.selectedProfile.id }
        generalIfShown?.reload()
        privacyIfShown?.reload()
        passwordsIfShown?.reload()
        extensionsIfShown?.profileWasDeleted(id)
    }

    /// The pane `offset` places after the one shown, wrapping around.
    func neighbor(offset: Int) -> SettingsPane {
        let all = SettingsPane.allCases
        let index = all.firstIndex(of: pane) ?? 0
        return all[(index + offset + all.count) % all.count]
    }

    /// Up and down in the sidebar stop at its ends.
    private func move(by offset: Int) {
        let all = SettingsPane.allCases
        guard let index = all.firstIndex(of: pane), all.indices.contains(index + offset) else { return }
        select(all[index + offset])
    }

    @objc private func rowChosen(_ sender: SettingsSidebarRow) { select(sender.pane) }

    // MARK: Window

    /// Closing Settings closes the passwords too: they open again only after the person is checked again.
    func windowWillClose(_ notification: Notification) { passwordsIfShown?.close() }

    /// macOS can change the default browser while Settings is in the background; coming forward shows the Mac's choice.
    func windowDidBecomeKey(_ notification: Notification) {
        reload()
    }

    /// ⌘W closes Settings, as it closes a little window.
    @objc func closeTab(_ sender: Any?) { window?.performClose(sender) }

    /// ⌃Tab and ⌃⇧Tab move between pages. In the menu bar they are Recent Tabs Forward and Backward, which a browser
    /// window answers; Settings answers them while it is in front, as it answers Select Next and Previous Tab.
    @objc func showRecentTabForward(_ sender: Any?) { select(neighbor(offset: 1)) }
    @objc func showRecentTabBackward(_ sender: Any?) { select(neighbor(offset: -1)) }
    @objc func selectNextTab(_ sender: Any?) { select(neighbor(offset: 1)) }
    @objc func selectPreviousTab(_ sender: Any?) { select(neighbor(offset: -1)) }

    /// ⌘[, Back in the menu bar, leaves an extension's page for the list.
    @objc func goBack(_ sender: Any?) {
        if pane == .extensions { extensionsIfShown?.showList() }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { menuDecision(menuItem) ?? false }

    func menuDecision(_ menuItem: NSMenuItem) -> Bool? {
        switch menuItem.action {
        case #selector(goBack(_:)): pane == .extensions && extensionsIfShown?.selectedID != nil
        case #selector(closeTab(_:)), #selector(selectNextTab(_:)), #selector(selectPreviousTab(_:)),
             #selector(showRecentTabForward(_:)), #selector(showRecentTabBackward(_:)): true
        default: nil
        }
    }
}

// MARK: - The window's parts

/// The Settings window's background: the sidebar's material, with the wash and tint the browser's sidebar paints over
/// it, or their solid estimate under Reduce Transparency and Increase Contrast. It holds the keyboard while no control
/// does, so the arrow keys move between pages from the start.
@MainActor
final class SettingsRootView: NSView {
    private let material = NSVisualEffectView()
    private let wash = TintedView()
    let tintFill = TintedView()
    /// The appearance or an accessibility setting changed.
    var onChange: () -> Void = {}
    var move: (Int) -> Void = { _ in }
    var placeWindowButtons: () -> Void = {}
    /// Reduce Transparency and Increase Contrast, read at each redraw. Tests answer as macOS ships, so the Mac's own
    /// settings do not change the colors they measure.
    var accessibilityDisplayOptions: () -> (reduceTransparency: Bool, increaseContrast: Bool) = {
        (NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency, NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        material.material = .sidebar
        material.blendingMode = .behindWindow
        for view in [material, wash, tintFill] {
            view.wantsLayer = true
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: topAnchor), view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingAnchor), view.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(accessibilityOptionsChanged),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Paints `tint` over the glass, and returns the colors that read on it.
    func show(tint: RGBAColor) -> SidebarChrome {
        let options = accessibilityDisplayOptions()
        var chrome = SidebarChrome.make(tint: tint, appearance: effectiveAppearance)
        chrome.increaseContrast = options.increaseContrast || SidebarChrome.isHighContrast(effectiveAppearance.name)
        tintFill.tint = chrome.glassTint(tint, solid: options.reduceTransparency || chrome.increaseContrast)
        wash.tint = SidebarChrome.glassWash(in: effectiveAppearance)
        return chrome
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onChange()
    }

    @objc private func accessibilityOptionsChanged() { onChange() }

    override func layout() {
        super.layout()
        placeWindowButtons()
    }

    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .upArrow?: move(-1)
        case .downArrow?: move(1)
        default: super.keyDown(with: event)
        }
    }
}

/// The card a page lies on.
@MainActor
private final class SettingsCardView: NSView {
    static let corner: CGFloat = 12

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = Self.corner
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.corner - 0.5, yRadius: Self.corner - 0.5)
        Theme.sheetFill.setFill()
        shape.fill()
        SiteControlsBackground.outline.setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }
}

/// A page's row in the Settings sidebar, drawn as a tab's row in the browser's: the chosen one on a raised plate. Tab
/// stops at the chosen row, and the up and down arrows move from it.
@MainActor
final class SettingsSidebarRow: NSButton {
    let pane: SettingsPane
    var isSelected = false { didSet { if isSelected != oldValue { needsDisplay = true } } }
    var chrome: SidebarChrome? { didSet { if chrome != oldValue { needsDisplay = true } } }
    var move: (Int) -> Void = { _ in }
    private var hovering = false

    init(pane: SettingsPane) {
        self.pane = pane
        super.init(frame: .zero)
        trackPointer([.mouseEnteredAndExited, .activeAlways])
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .noImage
        // The plate's edge shows the keyboard, as on the browser's rows.
        focusRingType = .none
        identifier = NSUserInterfaceItemIdentifier("settings.sidebar.\(pane.rawValue)")
        setAccessibilityLabel(pane.title)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Theme.rowPlateHeight).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { isSelected && !isHiddenOrHasHiddenAncestor }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityValue() -> Any? { isSelected ? 1 : 0 }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return super.resignFirstResponder() }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .upArrow?: move(-1)
        case .downArrow?: move(1)
        default: super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let plate = NSBezierPath(roundedRect: bounds, xRadius: Theme.sidebarCorner, yRadius: Theme.sidebarCorner)
        if isSelected {
            SelectionStyle.plate(accent: .controlAccentColor, background: chrome?.background, appearance: effectiveAppearance,
                                 increaseContrast: chrome?.increaseContrast ?? false,
                                 emphasized: window?.firstResponder === self).draw(in: plate)
        } else if isHighlighted || hovering {
            (isHighlighted ? Theme.pressFill : Theme.hoverFill).setFill()
            plate.fill()
        }
        let iconX = Theme.rowIconX - Theme.sidebarInset
        if let icon = Theme.symbol(pane.symbol, pane.title, pointSize: 14, weight: .medium)?.inked(.labelColor) {
            icon.draw(in: NSRect(x: iconX + (Theme.siteIconSize - icon.size.width) / 2, y: (bounds.height - icon.size.height) / 2,
                                 width: icon.size.width, height: icon.size.height))
        }
        let words = NSAttributedString(string: pane.title, attributes: [
            .font: NSFont.systemFont(ofSize: Theme.rowTitleSize, weight: .medium), .foregroundColor: NSColor.labelColor])
        words.draw(at: NSPoint(x: iconX + Theme.siteIconSize + Theme.rowIconGap, y: (bounds.height - words.size().height) / 2))
    }
}

// MARK: - Panes

/// Settings > General: whether Loon is the default browser, whether it updates itself, whether playing videos stay in view, where links
/// open, and which engine each profile's typed searches go to.
@MainActor
final class GeneralSettingsPane: NSViewController {
    unowned let application: BrowserApplication // lint-allow: no-unowned owner reference, to become weak

    let automaticUpdates = SettingsSwitch(label: "Automatically update Loon")
    /// Beside the button, or in its place: what macOS says while there is nothing to ask it.
    let defaultBrowserStatus = SettingsForm.value("")
    let makeDefaultButton = BoostTile(label: "Make Default…", symbol: nil, form: .pill)
    let smallVideoSwitch = SettingsSwitch(label: "Keep playing videos in view")
    let littleWindowSwitch = SettingsSwitch(label: "Open links from other apps in a little window")
    let peekOtherSitesSwitch = SettingsSwitch(label: "Peek other sites from favorites and kept tabs")
    let shiftClickPeekSwitch = SettingsSwitch(label: "Shift-click opens Peek")
    /// One tile per profile, in the profiles' order, named after it, or a single one named Search engine.
    private(set) var searchEngineTiles: [(profile: ProfileID, tile: BoostMenuTile)] = []
    private let searchEngines = SettingsGroup("Search engine")
    /// Custom… waiting for an address: shown as a sheet on Settings, or only built in a hidden run, where tests answer
    /// it with `CustomSearchEnginePrompt.confirm()`.
    private(set) var customSearchEnginePrompt: CustomSearchEnginePrompt?

    init(application: BrowserApplication) {
        self.application = application
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func searchEngineTile(for profile: ProfileID) -> BoostMenuTile? {
        searchEngineTiles.first { $0.profile == profile }?.tile
    }

    override func loadView() {
        let controls: [(NSControl, Selector, String)] = [
            (automaticUpdates, #selector(updatesToggled), "settings.automaticUpdates"),
            (makeDefaultButton, #selector(makeDefault), "settings.defaultBrowser"),
            (smallVideoSwitch, #selector(smallVideoToggled), "settings.playingVideos"),
            (littleWindowSwitch, #selector(littleWindowToggled), "settings.littleWindowLinks"),
            (peekOtherSitesSwitch, #selector(peekOtherSitesToggled), "settings.peekOtherSites"),
            (shiftClickPeekSwitch, #selector(shiftClickPeekToggled), "settings.shiftClickPeek"),
        ]
        for (control, action, identifier) in controls {
            control.target = self
            control.action = action
            control.identifier = NSUserInterfaceItemIdentifier(identifier)
        }
        makeDefaultButton.setAccessibilityLabel("Make Loon the Default Browser…")
        let updates = SettingTile("Update Loon automatically", controls: [automaticUpdates])
        updates.toolTip = "Check daily and apply updates the next time you open Loon."
        let videos = SettingTile(smallVideoSwitch.label, controls: [smallVideoSwitch])
        videos.toolTip = "A video playing with sound moves to a small window when you leave its tab or desktop."
        searchEngines.toolTip = "For searches typed in the address field or the launcher. A private window uses the engine of "
            + "the profile it was opened from."
        let page = SettingsPage("settings.general")
        page.show([
            SettingsGroup(nil, [SettingTile("Default browser", controls: [defaultBrowserStatus, makeDefaultButton]), updates, videos]),
            SettingsGroup("Links", [littleWindowSwitch, peekOtherSitesSwitch, shiftClickPeekSwitch].map {
                SettingTile($0.label, controls: [$0])
            }),
            searchEngines,
        ])
        view = page
        reload()
    }

    func reload() {
        guard isViewLoaded else { return }
        let browser = application.defaultBrowser
        let (shown, sentence) =
            if browser.isDefault { ("Loon ✓", "Loon is the default browser.") }
            else if application.defaultBrowserRequest != nil { ("Waiting for your answer…", "Waiting for your answer in macOS’s confirmation.") }
            else if browser.declaresWebLinks { ("", "Links from other apps open in another browser.") }
            else { ("Not available in this copy of Loon", "This copy of Loon can’t be the default browser.") }
        defaultBrowserStatus.stringValue = shown
        defaultBrowserStatus.isHidden = shown.isEmpty
        defaultBrowserStatus.setAccessibilityLabel(sentence)
        defaultBrowserStatus.toolTip = sentence
        makeDefaultButton.toolTip = sentence
        makeDefaultButton.isEnabled = application.canAskForDefaultBrowser
        makeDefaultButton.isHidden = !shown.isEmpty
        automaticUpdates.isEnabled = application.updates.available
        automaticUpdates.state = application.updates.enabled ? .on : .off
        smallVideoSwitch.state = application.keepsPlayingVideosInView ? .on : .off
        littleWindowSwitch.state = application.opensLinksInLittleWindow ? .on : .off
        peekOtherSitesSwitch.state = application.linkSettings.peeksOtherSites ? .on : .off
        shiftClickPeekSwitch.state = application.linkSettings.shiftClickPeeks ? .on : .off
        reloadSearchEngines()
    }

    private func reloadSearchEngines() {
        let profiles = application.state.orderedProfiles
        if searchEngineTiles.map(\.profile) != profiles.map(\.id) {
            searchEngineTiles = profiles.enumerated().map { index, profile in
                let id = profile.id
                let tile = BoostMenuTile(label: "")
                tile.identifier = NSUserInterfaceItemIdentifier("settings.searchEngine" + (index == 0 ? "" : ".\(id.rawValue)"))
                tile.choices = { [weak self] in self?.searchEngineChoices(for: id) ?? [] }
                return (id, tile)
            }
            searchEngines.show(searchEngineTiles.map(\.tile))
            SettingsForm.linkKeyViews(in: view)
        }
        searchEngines.heading.isHidden = profiles.count < 2
        for (profile, entry) in zip(profiles, searchEngineTiles) {
            entry.tile.label = profiles.count < 2 ? "Search engine" : profile.name
            entry.tile.setAccessibilityLabel(profiles.count < 2 ? "Search engine" : "Search engine for \(profile.name)")
            entry.tile.value = application.searchEngine(of: profile.id).name
        }
    }

    /// A named engine becomes the profile's at once; Custom… first asks for the address, and until one is given the tile
    /// goes on showing the engine in use.
    private func searchEngineChoices(for profile: ProfileID) -> [SiteSettingRow.Choice] {
        let engine = application.searchEngine(of: profile)
        return SearchEngine.builtIn.map { builtIn in
            .init(title: builtIn.name, isSelected: builtIn.id == engine.id) { [weak self] in
                self?.application.setSearchEngine(builtIn, for: profile)
                self?.reload()
            }
        } + [.init(title: engine.isCustom ? "Custom (\(engine.name))…" : "Custom…", isSelected: engine.isCustom, startsGroup: true) { [weak self] in
            self?.askForCustomAddress(for: profile)
        }]
    }

    /// As Loon > Make Loon the Default Browser…: macOS asks the person to confirm.
    @objc func makeDefault() {
        application.makeDefaultBrowser(from: application.frontWindow)
        reload()
    }

    @objc private func updatesToggled() {
        application.updates.enabled = automaticUpdates.state == .on
        reload()
    }

    @objc private func smallVideoToggled() {
        application.setKeepsPlayingVideosInView(smallVideoSwitch.state == .on)
        reload()
    }

    @objc func littleWindowToggled() {
        application.setOpensLinksInLittleWindow(littleWindowSwitch.state == .on)
        reload()
    }

    @objc func peekOtherSitesToggled() {
        application.linkSettings.peeksOtherSites = peekOtherSitesSwitch.state == .on
        reload()
    }

    @objc func shiftClickPeekToggled() {
        application.linkSettings.shiftClickPeeks = shiftClickPeekSwitch.state == .on
        reload()
    }

    private func askForCustomAddress(for profile: ProfileID) {
        let prompt = CustomSearchEnginePrompt(profileName: application.state.profiles[profile]?.name ?? "this profile",
                                              current: application.searchEngine(of: profile)) { [weak self] engine in
            self?.application.setSearchEngine(engine, for: profile)
            self?.reload()
        }
        customSearchEnginePrompt = prompt
        guard !application.isHidden, let window = view.window else { return }
        prompt.alert.beginSheetModal(for: window) { [weak self] response in
            self?.customSearchEnginePrompt = nil
            if response == .alertFirstButtonReturn { prompt.confirm() }
        }
    }
}

/// Settings > Appearance: the sidebar look editor, with the settings Edit Space's sidebar part holds, drawn as tiles, and the
/// color the launcher marks its chosen row with, over a row filled with it.
@MainActor
final class AppearanceSettingsPane: NSViewController {
    unowned let application: BrowserApplication // lint-allow: no-unowned owner reference, to become weak
    let look: SidebarLookController

    /// The launcher highlights offered beside any other color, in the order shown. Each already keeps white words at
    /// 4.5:1, so it is drawn exactly as its swatch shows (`SidebarChrome.readableUnderWhite` leaves it alone).
    static let highlightPresets: [(name: String, color: RGBAColor)] = [
        ("Violet", RGBAColor(red: 94 / 255.0, green: 92 / 255.0, blue: 230 / 255.0)),
        ("Blue", RGBAColor(red: 0, green: 100 / 255.0, blue: 224 / 255.0)),
        ("Teal", RGBAColor(red: 0, green: 128 / 255.0, blue: 128 / 255.0)),
        ("Green", RGBAColor(red: 30 / 255.0, green: 130 / 255.0, blue: 55 / 255.0)),
        ("Orange", RGBAColor(red: 196 / 255.0, green: 78 / 255.0, blue: 0)),
        ("Red", RGBAColor(red: 215 / 255.0, green: 0, blue: 21 / 255.0)),
        ("Pink", RGBAColor(red: 214 / 255.0, green: 32 / 255.0, blue: 107 / 255.0)),
        ("Purple", RGBAColor(red: 137 / 255.0, green: 68 / 255.0, blue: 171 / 255.0)),
    ]

    /// The first swatch: no one color, each space marks its rows with its own accent.
    let spaceAccentSwatch = BoostSwatch(fill: .several([0, 3, 4].map { NSColor(highlightPresets[$0].color) }), name: "Each space’s accent")
    /// One swatch per preset in `highlightPresets`, in the same order.
    let highlightSwatches = highlightPresets.map { BoostSwatch(fill: .color(NSColor($0.color)), name: "\($0.name) highlight") }
    /// The color chosen from the system's color panel, shown once there is one.
    let otherSwatch = BoostSwatch(fill: .none, name: "Other highlight color")
    /// Opens the system's color panel for any other color.
    let otherColorButton = BoostSwatch(fill: .add, name: "Other highlight color…")
    /// The chosen highlight in words, at the end of its heading.
    let highlightName = SettingsForm.value("")
    let sample = HighlightSampleView()

    init(application: BrowserApplication) {
        self.application = application
        look = SidebarLookController(application: application, window: nil, place: .settings)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        addChild(look)
        let presets = Self.highlightPresets.map { $0.name.lowercased() }
        let swatches = [(spaceAccentSwatch, #selector(spaceAccentChosen), "spaceAccent")]
            + zip(highlightSwatches, presets).map { ($0, #selector(presetChosen(_:)), $1) }
            + [(otherSwatch, #selector(otherChosen), "other"), (otherColorButton, #selector(showColorPanel), "otherColor")]
        for (swatch, action, name) in swatches {
            swatch.target = self
            swatch.action = action
            swatch.identifier = NSUserInterfaceItemIdentifier("settings.launcherHighlight.\(name)")
        }
        let colors = NSStackView(views: swatches.map(\.0))
        colors.distribution = .equalSpacing
        let sidebar = SettingsGroup("Sidebar", [look.view])
        sidebar.heading.toolTip = "Glass and strength apply to every space in every window."
        let highlight = SettingsGroup("Launcher highlight", trailing: highlightName, [BoostWell(content: colors, sideInset: 10), sample])
        highlight.heading.toolTip = "Marks the chosen row in the launcher and in the address field’s suggestions, in every space. "
            + "A light color is deepened until its white words read clearly."
        let page = SettingsPage("settings.appearance")
        page.show([sidebar, highlight])
        view = page
        reloadHighlight()
    }

    func reload() {
        look.reload()
        reloadHighlight()
    }

    private func reloadHighlight() {
        guard isViewLoaded else { return }
        let chosen = application.launcherHighlight
        let preset = Self.highlightPresets.firstIndex { $0.color == chosen }
        spaceAccentSwatch.isOn = chosen == nil
        for (index, swatch) in highlightSwatches.enumerated() { swatch.isOn = index == preset }
        let other = preset == nil ? chosen : nil
        if let other { otherSwatch.fill = .color(NSColor(other)) }
        otherSwatch.isHidden = otherSwatch.fill == .none
        otherSwatch.isOn = other != nil
        highlightName.stringValue = chosen == nil ? "Each space’s color" : preset.map { Self.highlightPresets[$0].name } ?? "Your own color"
        let accent = application.state.spaces[application.state.selectedSpaceID].map { NSColor($0.settings.accent) }
        sample.fill = SidebarChrome.readableUnderWhite(chosen.map { NSColor($0) } ?? accent ?? .controlAccentColor)
    }

    @objc func spaceAccentChosen() {
        application.setLauncherHighlight(nil)
        reloadHighlight()
    }

    /// Goes back to the last other color chosen on this page.
    @objc func otherChosen() {
        if case .color(let color) = otherSwatch.fill { chooseHighlight(color) }
    }

    @objc func presetChosen(_ sender: NSButton) {
        guard let index = highlightSwatches.firstIndex(where: { $0 === sender }) else { return }
        chooseHighlight(NSColor(Self.highlightPresets[index].color))
    }

    @objc func showColorPanel() {
        let panel = NSColorPanel.shared
        panel.showsAlpha = false
        panel.color = application.launcherHighlight.map { NSColor($0) } ?? NSColor(Self.highlightPresets[0].color)
        panel.setTarget(self)
        panel.setAction(#selector(colorPanelChanged(_:)))
        guard !application.isHidden else { return }
        panel.orderFront(nil)
    }

    @objc func colorPanelChanged(_ panel: NSColorPanel) {
        chooseHighlight(panel.color)
    }

    private func chooseHighlight(_ color: NSColor) {
        // The row is filled solid, so a color picked with some transparency is saved without it; a wide-gamut pick is
        // brought into sRGB, which can put a channel just outside 0...1.
        let srgb = RGBAColor(color)
        func clamp(_ value: Double) -> Double { min(max(value, 0), 1) }
        application.setLauncherHighlight(RGBAColor(red: clamp(srgb.red), green: clamp(srgb.green), blue: clamp(srgb.blue)))
        reloadHighlight()
    }
}

/// A search as the launcher shows its chosen row, filled with the highlight.
@MainActor
final class HighlightSampleView: NSView {
    var fill = NSColor.controlAccentColor { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        heightAnchor.constraint(equalToConstant: BoostTile.height).isActive = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Theme.sidebarCorner, yRadius: Theme.sidebarCorner).fill()
        if let glass = Theme.symbol("magnifyingglass", "", pointSize: 13, weight: .medium)?
            .withSymbolConfiguration(.init(paletteColors: [.white])) {
            glass.draw(in: NSRect(x: 12, y: (bounds.height - glass.size.height) / 2, width: glass.size.width, height: glass.size.height))
        }
        let words = NSAttributedString(string: "loon calls at night", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white])
        words.draw(at: NSPoint(x: 37, y: (bounds.height - words.size().height) / 2))
    }
}

/// Settings > Privacy: ad and tracker blocking and the search engine's suggestions in the launcher, for every profile,
/// whether Loon offers Touch ID, and for one profile the Clear Browsing Data sheet and its passkeys.
@MainActor
final class PrivacySettingsPane: NSViewController {
    unowned let application: BrowserApplication // lint-allow: no-unowned owner reference, to become weak
    /// The profile whose browsing data Clear… clears and whose passkeys are listed.
    private(set) var profileID: ProfileID

    let blockingSwitch = SettingsSwitch(label: "Block ads and trackers")
    /// What keeps the list from working, shown only while something does.
    let blockingNote = SettingsForm.note("")
    let suggestionsSwitch = SettingsSwitch(label: "Show search suggestions")
    /// Over the browsing data and the passkeys, since it chooses both; shown only while the library has more than one
    /// profile.
    private lazy var profileTile = SettingTile("Profile", controls: [profileMenu])
    let profileMenu = BoostMenuTile(label: "Profile", form: .plain)
    let clearBrowsingDataButton = BoostTile(label: "Clear…", symbol: nil, form: .pill, tone: .destructive)
    /// The Clear Browsing Data sheet waiting for an answer or still clearing.
    private(set) var clearBrowsingDataPrompt: ClearBrowsingDataPrompt?
    /// Says whose data was cleared, once it was.
    let dataNote = SettingsForm.note("")
    let passkeysGroup = SettingsGroup("Passkeys")
    let touchIDSwitch = SettingsSwitch(label: "Offer Touch ID after sign-in")
    private lazy var touchIDTile = SettingTile(touchIDSwitch.label, controls: [touchIDSwitch])
    /// The passkeys listed, newest first; nil before the first look, or when the profile's file could not be read.
    private(set) var passkeys: [Passkey]?
    /// Waits for the list being prepared, to show when it is ready.
    private var listWait: Task<Void, Never>?

    init(application: BrowserApplication, profile: ProfileID) {
        self.application = application
        profileID = profile
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let controls: [(NSControl, Selector?, String)] = [
            (blockingSwitch, #selector(blockingToggled), "settings.blockAdsAndTrackers"),
            (suggestionsSwitch, #selector(suggestionsToggled), "settings.searchSuggestions"),
            (clearBrowsingDataButton, #selector(clearBrowsingData), "settings.clearBrowsingData"),
            (touchIDSwitch, #selector(touchIDToggled), "settings.offerTouchID"),
        ]
        for (control, action, identifier) in controls {
            control.target = self
            control.action = action
            control.identifier = NSUserInterfaceItemIdentifier(identifier)
        }
        profileMenu.identifier = NSUserInterfaceItemIdentifier("settings.privacy.profile")
        profileMenu.choices = { [weak self] in
            guard let self else { return [] }
            return application.state.orderedProfiles.map { profile in
                .init(title: profile.name, isSelected: profile.id == self.profileID) { [weak self] in self?.select(profile: profile.id) }
            }
        }
        clearBrowsingDataButton.setAccessibilityLabel("Clear Browsing Data…")
        clearBrowsingDataButton.toolTip = "Clear history, site data, cached files, archived tabs or site suggestions"
        let page = SettingsPage("settings.privacy")
        page.show([
            SettingsGroup(nil, [
                SettingTile(blockingSwitch.label, controls: [blockingSwitch]), blockingNote,
                SettingTile(suggestionsSwitch.label, controls: [suggestionsSwitch]),
                SettingsForm.note("Suggestions send what you type to your search engine."),
            ]),
            SettingsGroup(nil, [profileTile, SettingTile("Browsing data", controls: [clearBrowsingDataButton]), dataNote]),
            passkeysGroup,
        ])
        view = page
        NotificationCenter.default.addObserver(self, selector: #selector(passkeysChanged), name: PasskeyStore.changed, object: nil)
        reload()
    }

    func select(profile: ProfileID) {
        guard application.state.profiles[profile] != nil, profile != profileID else { return }
        profileID = profile
        dataNote.stringValue = ""
        reload()
    }

    func reload() {
        guard isViewLoaded else { return }
        blockingSwitch.state = application.blocksAdsAndTrackers ? .on : .off
        suggestionsSwitch.state = application.showsSearchSuggestions ? .on : .off
        touchIDSwitch.state = application.offersTouchID ? .on : .off
        let blocking = application.contentBlocking
        switch blocking.status {
        case .ready:
            blockingSwitch.isEnabled = true
            blockingNote.stringValue = ""
        case .preparing:
            blockingSwitch.isEnabled = true
            blockingNote.stringValue = "Loon is preparing the list. Pages opened meanwhile load without it."
            if listWait == nil {
                let preparation = blocking.prepare()
                listWait = Task { [weak self] in
                    await preparation.value
                    guard !Task.isCancelled else { return }
                    self?.listWait = nil
                    self?.reload()
                }
            }
        case .failed(let message):
            blockingSwitch.isEnabled = false
            blockingNote.stringValue = "The list could not load: \(message)"
        case .unavailable:
            blockingSwitch.isEnabled = false
            blockingNote.stringValue = "This build of Loon has no list of ads and trackers."
        }
        if application.state.profiles[profileID] == nil { profileID = application.state.selectedProfile.id }
        profileMenu.value = application.state.profiles[profileID]?.name ?? ""
        profileMenu.isHidden = application.state.orderedProfiles.count < 2
        for note in [blockingNote, dataNote] { note.isHidden = note.stringValue.isEmpty }
        profileTile.isHidden = profileMenu.isHidden
        showPasskeys()
    }

    private var passkeyStore: PasskeyStore { PasskeyStore(folder: application.profileDirectory(profileID)) }

    private func showPasskeys() {
        let held = view.window?.firstResponder
        if let stored = try? passkeyStore.passkeys() {
            let newest = Array(stored.reversed())
            guard newest != passkeys else { return }
            passkeys = newest
            passkeysGroup.show([touchIDTile] + (newest.isEmpty
                ? [SettingsForm.note("No passkeys yet. Choose “passkey” on a site that offers it, then use Touch ID.")]
                : newest.map(tile) + [SettingsForm.note("Passkeys work only on this Mac. Clear Browsing Data keeps them.")]))
        } else {
            passkeys = nil
            passkeysGroup.show([touchIDTile, SettingsForm.note("Loon can’t read this profile’s passkeys, so it makes no new ones here.")])
        }
        guard let settings = view.window?.windowController as? SettingsWindowController else { return }
        SettingsForm.linkKeyViews(in: settings.root)
        settings.restoreKeyboard(held, in: [view], moved: false, next: clearBrowsingDataButton)
    }

    private func tile(for passkey: Passkey) -> SettingTile {
        let delete = PasskeyDeleteTile(passkey)
        delete.target = self
        delete.action = #selector(deletePasskey)
        return SettingTile(passkey.site, detail: passkey.account, symbol: "person.badge.key", controls: [delete])
    }

    @objc private func passkeysChanged() {
        if application.state.profiles[profileID] != nil { showPasskeys() }
    }

    @objc func deletePasskey(_ sender: PasskeyDeleteTile) {
        let passkey = sender.passkey
        let confirmation = Confirmation(
            kind: .deletePasskey, title: "Delete the passkey for \(passkey.site)?",
            message: "You can’t sign in as “\(passkey.account)” with it again, and it can’t be restored. Make sure you have another way to sign in.",
            confirmTitle: "Delete", isDestructive: true)
        guard application.confirm(confirmation, in: application.window(showing: profileID)) else { return }
        do {
            try passkeyStore.remove(passkey.id)
        } catch {
            passkeysGroup.show([touchIDTile, SettingsForm.note("Loon couldn’t delete the passkey: \(error.localizedDescription)")])
            passkeys = nil
        }
    }

    /// Settings closed with its library: the page no longer shows when the list is ready.
    func stopWaitingForList() {
        listWait?.cancel()
        listWait = nil
    }

    @objc func blockingToggled() {
        application.setBlocksAdsAndTrackers(blockingSwitch.state == .on)
        reload()
    }

    @objc func suggestionsToggled() {
        application.setShowsSearchSuggestions(suggestionsSwitch.state == .on)
        reload()
    }

    @objc func touchIDToggled() {
        application.setOffersTouchID(touchIDSwitch.state == .on)
        reload()
    }

    /// As History > Clear Browsing Data…, for the chosen profile, as a sheet on Settings; the page says when it is done.
    @objc func clearBrowsingData(_ sender: Any?) {
        guard view.window?.attachedSheet == nil else { return }
        let profile = profileID
        clearBrowsingDataPrompt = application.showClearBrowsingData(
            for: profile, on: view.window, reportingIn: application.window(showing: profile),
            cleared: { [weak self] in
                guard let self else { return }
                let name = application.state.profiles[profile]?.name ?? "this profile"
                dataNote.stringValue = "Browsing data cleared for “\(name)”."
                reload()
            },
            ended: { [weak self] prompt in
                if self?.clearBrowsingDataPrompt === prompt { self?.clearBrowsingDataPrompt = nil }
            })
    }
}

/// Delete, on a passkey's tile.
@MainActor
final class PasskeyDeleteTile: BoostTile {
    let passkey: Passkey

    init(_ passkey: Passkey) {
        self.passkey = passkey
        super.init(label: "Delete", symbol: nil, form: .pill, tone: .destructive)
        identifier = NSUserInterfaceItemIdentifier("settings.passkey.\(PasskeyData.base64URL(passkey.id))")
        setAccessibilityLabel("Delete the passkey for \(passkey.account) on \(passkey.site)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

// MARK: - Layout

/// What the pages of Settings share: a margin each side, groups of tiles under small headings, notes under a tile.
@MainActor
enum SettingsForm {
    static let margin: CGFloat = 20
    static let tileSpacing: CGFloat = 6
    static let groupSpacing: CGFloat = 18

    /// Links the controls of the window `root` is in, or of `root` alone, into one Tab loop, in the order they are drawn.
    /// The window must not work out a loop of its own (`autorecalculatesKeyViewLoop`), which would replace these links.
    /// Hidden and disabled controls stay linked; Tab passes over them while they cannot take the keyboard.
    static func linkKeyViews(in root: NSView) {
        let loop = keyViews(in: root.window?.contentView ?? root)
        for (view, next) in zip(loop, loop.dropFirst() + loop.prefix(1)) { view.nextKeyView = next }
    }

    static func keyViews(in view: NSView) -> [NSView] {
        let children = (view as? NSStackView)?.arrangedSubviews ?? view.subviews
        return children.flatMap { child -> [NSView] in
            if child is NSScroller || child is NSImageView || (child as? NSTextField)?.isEditable == false { return [] }
            return child is NSControl ? [child] : keyViews(in: child)
        }
    }

    /// What a setting is set to, at the end of its tile or heading.
    static func value(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabelColor
        return label
    }

    /// A note under a tile, wrapping at the page's width.
    static func note(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.isSelectable = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }
}

/// A page of Settings: groups of tiles, one under another, scrolling under the page's title.
@MainActor
final class SettingsPage: NSView {
    /// Room above the first tile inside the scrolling part, so its focus ring is not cut off.
    static let topPadding: CGFloat = 6
    private let groups = NSStackView()
    private let scroll = NSScrollView()

    init(_ identifier: String) {
        super.init(frame: NSRect(origin: .zero, size: SettingsWindowController.pageSize))
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        groups.orientation = .vertical
        groups.alignment = .leading
        groups.spacing = SettingsForm.groupSpacing
        let content = FlippedView()
        content.addSubview(groups)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = content
        addSubview(scroll)
        for view in [groups, content, scroll] { view.translatesAutoresizingMaskIntoConstraints = false }
        let margin = SettingsForm.margin
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            groups.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.topPadding),
            groups.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: margin),
            groups.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -margin),
            groups.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -margin),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows `views` in place of the ones there.
    func show(_ views: [NSView]) {
        for view in groups.arrangedSubviews { view.removeFromSuperview() }
        for view in views {
            view.translatesAutoresizingMaskIntoConstraints = false
            groups.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: groups.widthAnchor).isActive = true
        }
    }

    func scrollToTop() {
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}

/// The choices at the foot of a page, under a hairline, which stay in place while the page scrolls.
@MainActor
final class SettingsFooter: NSView {
    static let height: CGFloat = 50
    private let buttons = NSStackView()

    init() {
        super.init(frame: .zero)
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false
        addSubview(buttons)
        NSLayoutConstraint.activate([
            buttons.centerYAnchor.constraint(equalTo: centerYAnchor),
            buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -SettingsForm.margin),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ views: [NSView]) { views.forEach(buttons.addArrangedSubview) }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }
}

/// Tiles under one small heading, or under none.
@MainActor
final class SettingsGroup: NSStackView {
    let heading = NSStackView()
    private var shown: [NSView] = []

    init(_ title: String?, trailing: NSTextField? = nil, _ views: [NSView] = []) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = SettingsForm.tileSpacing
        if let title {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            label.textColor = .secondaryLabelColor
            heading.edgeInsets = NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 2)
            heading.addArrangedSubview(label)
            if let trailing { heading.addView(trailing, in: .trailing) }
            add(heading)
        }
        show(views)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows `views` under the heading in place of the ones there.
    func show(_ views: [NSView]) {
        for view in shown { view.removeFromSuperview() }
        shown = views
        for view in views { add(view) }
    }

    private func add(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addArrangedSubview(view)
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
}

// MARK: - Controls Tab reaches

// With Keyboard Navigation off, as macOS ships, AppKit leaves buttons, switches, pop-up menus, segmented controls
// and sliders out of the Tab loop, so they could be used only with the mouse. Settings controls stay in it.

/// A switch on a tile of Settings, which VoiceOver reads by `label`.
@MainActor
final class SettingsSwitch: NSSwitch {
    let label: String

    init(label: String) {
        self.label = label
        super.init(frame: .zero)
        controlSize = .small
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
}

/// A slider that Tab reaches while `takesKeyboardFocus` is on, as in Settings; the arrow keys move it.
@MainActor
final class SettingsSlider: NSSlider {
    var takesKeyboardFocus = true
    override var acceptsFirstResponder: Bool { takesKeyboardFocus ? isEnabled : super.acceptsFirstResponder }
    override var canBecomeKeyView: Bool {
        takesKeyboardFocus ? isEnabled && !isHiddenOrHasHiddenAncestor : super.canBecomeKeyView
    }
}
