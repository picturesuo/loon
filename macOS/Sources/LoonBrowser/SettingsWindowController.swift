// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The panes of Loon > Settings… (⌘,), in the order its toolbar shows them.
enum SettingsPane: String, CaseIterable {
    case general, appearance, privacy, extensions

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .privacy: "Privacy"
        case .extensions: "Extensions"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintbrush"
        case .privacy: "hand.raised"
        case .extensions: "puzzlepiece.extension"
        }
    }

    var itemIdentifier: NSToolbarItem.Identifier { NSToolbarItem.Identifier("settings.\(rawValue)") }
}

/// Loon > Settings… (⌘,): Loon's choices in one window, a pane at a time. Each switch changes the same stored
/// preference as its menu item, and the window redraws when a menu changes one (`BrowserApplication.settingsDidChange`).
/// A library has one Settings window; a private window's is the one of the library that opened it.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    private static var controllers: [ObjectIdentifier: SettingsWindowController] = [:]

    static func shared(for application: BrowserApplication) -> SettingsWindowController? {
        controllers[ObjectIdentifier(application)]
    }

    /// Drops the Settings window of a browser that is shutting down, and stops the panes' work still waiting, which
    /// would otherwise read the library after it is gone.
    static func forget(_ application: BrowserApplication) {
        guard let controller = controllers.removeValue(forKey: ObjectIdentifier(application)) else { return }
        controller.extensionsIfShown?.refreshTask?.cancel()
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
        if existing == nil { controller.window?.center() }
        if !application.isHidden { controller.showWindow(nil) }
        return controller
    }

    unowned let application: BrowserApplication
    /// The pane shown, and the one Settings opens on next.
    private(set) var pane = SettingsPane.general
    /// The profile the General pane's search engine, and the Privacy and Extensions panes, open on.
    private(set) var profileID: ProfileID
    /// Each pane once it was first shown; until then it reads nothing.
    private(set) var generalIfShown: GeneralSettingsPane?
    private(set) var appearanceIfShown: AppearanceSettingsPane?
    private(set) var privacyIfShown: PrivacySettingsPane?
    private(set) var extensionsIfShown: ExtensionsSettingsController?
    /// The Extensions pane's size, the one pane a person can resize, kept while another pane shows.
    private var extensionsSize = ExtensionsSettingsController.size

    private init(application: BrowserApplication) {
        self.application = application
        profileID = application.state.selectedProfile.id
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: SettingsForm.width, height: 300),
                              styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("settings")
        window.toolbarStyle = .preference
        super.init(window: window)
        window.delegate = self
        let toolbar = NSToolbar(identifier: "LoonSettings")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var general: GeneralSettingsPane {
        if let generalIfShown { return generalIfShown }
        let pane = GeneralSettingsPane(application: application, profile: profileID)
        generalIfShown = pane
        return pane
    }

    var appearance: AppearanceSettingsPane {
        if let appearanceIfShown { return appearanceIfShown }
        let pane = AppearanceSettingsPane(application: application)
        pane.look.contentSizeChanged = { [weak self] in self?.fitPane() }
        appearanceIfShown = pane
        return pane
    }

    var privacy: PrivacySettingsPane {
        if let privacyIfShown { return privacyIfShown }
        let pane = PrivacySettingsPane(application: application, profile: profileID)
        pane.contentSizeChanged = { [weak self] in self?.fitPane() }
        privacyIfShown = pane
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
        case .extensions: return extensions
        }
    }

    /// Points the General pane's search engine and the Privacy and Extensions panes at `profile`, as each opening of
    /// Settings does from a window.
    private func show(profile: ProfileID) {
        guard application.state.profiles[profile] != nil else { return }
        profileID = profile
        generalIfShown?.select(profile: profile)
        privacyIfShown?.select(profile: profile)
        extensionsIfShown?.select(profile: profile)
    }

    /// Shows `pane`, sizing the window to it with its top edge kept where it was.
    func select(_ pane: SettingsPane) {
        guard let window else { return }
        let view = controller(for: pane).view
        if let shown = extensionsIfShown?.view, window.contentView === shown { extensionsSize = shown.frame.size }
        self.pane = pane
        window.title = pane.title
        window.toolbar?.selectedItemIdentifier = pane.itemIdentifier
        if pane == .extensions {
            window.styleMask.insert(.resizable)
            window.contentMinSize = ExtensionsSettingsController.minimumSize
        } else {
            window.styleMask.remove(.resizable)
            window.contentMinSize = NSSize(width: 1, height: 1)
            reload(pane)
        }
        if window.contentView !== view {
            window.contentView = view
            // Tab starts from the top of the pane shown, not from a control of the pane before.
            window.initialFirstResponder = SettingsForm.linkKeyViews(in: view)
            window.makeFirstResponder(nil)
        }
        fitPane()
    }

    /// Sizes the window to the pane shown: the Extensions pane to the size it had, every other one to its content.
    func fitPane() {
        guard let window, let view = window.contentView else { return }
        let size: NSSize
        if pane == .extensions {
            size = extensionsSize
        } else {
            view.layoutSubtreeIfNeeded()
            size = view.fittingSize
        }
        guard window.contentRect(forFrameRect: window.frame).size != size else { return }
        let old = window.frame
        var frame = window.frameRect(forContentRect: NSRect(origin: old.origin, size: size))
        frame.origin.y = old.maxY - frame.height
        window.setFrame(frame, display: true, animate: window.isVisible)
    }

    /// Redraws the panes shown so far from the stored preferences. The Extensions pane redraws on its own, when its
    /// profile's extensions change (`BrowserApplication.extensionsDidChange`).
    func reload() {
        generalIfShown?.reload()
        appearanceIfShown?.reload()
        privacyIfShown?.reload()
        if pane != .extensions { fitPane() }
    }

    private func reload(_ pane: SettingsPane) {
        switch pane {
        case .general: generalIfShown?.reload()
        case .appearance: appearanceIfShown?.reload()
        case .privacy: privacyIfShown?.reload()
        case .extensions: break
        }
    }

    /// A deleted profile is no longer offered; a pane that showed it shows the selected profile instead.
    func profileWasDeleted(_ id: ProfileID) {
        if profileID == id { profileID = application.state.selectedProfile.id }
        generalIfShown?.reload()
        privacyIfShown?.reload()
        extensionsIfShown?.profileWasDeleted(id)
    }

    /// The pane `offset` places after the one shown, wrapping around.
    func neighbor(offset: Int) -> SettingsPane {
        let all = SettingsPane.allCases
        let index = all.firstIndex(of: pane) ?? 0
        return all[(index + offset + all.count) % all.count]
    }

    // MARK: Window

    /// macOS can change the default browser while Settings is in the background; coming forward shows the Mac's choice.
    func windowDidBecomeKey(_ notification: Notification) {
        reload()
    }

    /// ⌘W closes Settings, as it closes a little window.
    @objc func closeTab(_ sender: Any?) { window?.performClose(sender) }

    /// ⌃Tab and ⌃⇧Tab move between panes, as they move between tabs in a browser window.
    @objc func selectNextTab(_ sender: Any?) { select(neighbor(offset: 1)) }
    @objc func selectPreviousTab(_ sender: Any?) { select(neighbor(offset: -1)) }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { true }

    // MARK: Toolbar

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(\.itemIdentifier)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(\.itemIdentifier)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPane.allCases.map(\.itemIdentifier)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let pane = SettingsPane.allCases.first(where: { $0.itemIdentifier == itemIdentifier }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = pane.title
        item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
        item.target = self
        item.action = #selector(toolbarPaneChosen(_:))
        return item
    }

    @objc func toolbarPaneChosen(_ sender: NSToolbarItem) {
        guard let pane = SettingsPane.allCases.first(where: { $0.itemIdentifier == sender.itemIdentifier }) else { return }
        select(pane)
    }
}

// MARK: - Panes

/// Settings > General: whether Loon is the default browser, where links open, and which engine each profile's typed
/// searches go to.
@MainActor
final class GeneralSettingsPane: NSViewController {
    unowned let application: BrowserApplication
    /// The profile whose search engine the pane shows and changes.
    private(set) var searchProfileID: ProfileID

    let defaultBrowserStatus = NSTextField(labelWithString: "")
    let makeDefaultButton = SettingsButton(title: "Make Loon the Default Browser…", target: nil, action: nil)
    let littleWindowCheckbox = SettingsButton(checkboxWithTitle: "Open links from other apps in a little window",
                                              target: nil, action: nil)
    let peekOtherSitesCheckbox = SettingsButton(checkboxWithTitle: "Peek other sites from favorites and kept tabs",
                                                target: nil, action: nil)
    let shiftClickPeekCheckbox = SettingsButton(checkboxWithTitle: "Shift-click opens Peek", target: nil, action: nil)
    let searchProfilePopup = SettingsPopUpButton()
    let searchEnginePopup = SettingsPopUpButton()
    let searchEngineNote = SettingsForm.note(GeneralSettingsPane.searchEngineNoteText)
    /// Custom… waiting for an address: shown as a sheet on Settings, or only built in a hidden run, where tests answer
    /// it with `CustomSearchEnginePrompt.confirm()`.
    private(set) var customSearchEnginePrompt: CustomSearchEnginePrompt?

    static let searchEngineNoteText = "Searches typed in the address field or the launcher go to the engine of the "
        + "window’s profile. A private window uses the engine of the profile it was opened from."
    /// The engine menu's last item, which asks for an address.
    static let customItem = "custom"

    init(application: BrowserApplication, profile: ProfileID) {
        self.application = application
        searchProfileID = profile
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let controls: [(NSButton, Selector, String)] = [
            (makeDefaultButton, #selector(makeDefault), "settings.defaultBrowser"),
            (littleWindowCheckbox, #selector(littleWindowToggled), "settings.littleWindowLinks"),
            (peekOtherSitesCheckbox, #selector(peekOtherSitesToggled), "settings.peekOtherSites"),
            (shiftClickPeekCheckbox, #selector(shiftClickPeekToggled), "settings.shiftClickPeek"),
            (searchProfilePopup, #selector(searchProfileChosen), "settings.searchEngine.profile"),
            (searchEnginePopup, #selector(searchEngineChosen), "settings.searchEngine"),
        ]
        for (control, action, identifier) in controls {
            control.target = self
            control.action = action
            control.identifier = NSUserInterfaceItemIdentifier(identifier)
        }
        searchProfilePopup.setAccessibilityLabel("Profile")
        searchEnginePopup.setAccessibilityLabel("Search engine")
        // Read as one sentence: the profile, then the engine it searches with.
        let searchChoice = NSStackView(views: [searchProfilePopup, NSTextField(labelWithString: "searches with"),
                                               searchEnginePopup])
        searchChoice.spacing = 6
        view = SettingsForm.pane("settings.general", [
            ("Default browser:", [defaultBrowserStatus, makeDefaultButton]),
            ("Links:", [littleWindowCheckbox, peekOtherSitesCheckbox, shiftClickPeekCheckbox]),
            ("Search engine:", [searchChoice, searchEngineNote]),
        ])
        reload()
    }

    func select(profile: ProfileID) {
        guard application.state.profiles[profile] != nil, profile != searchProfileID else { return }
        searchProfileID = profile
        reload()
    }

    func reload() {
        guard isViewLoaded else { return }
        let browser = application.defaultBrowser
        defaultBrowserStatus.stringValue =
            if browser.isDefault { "Loon is the default browser." }
            else if application.defaultBrowserRequest != nil { "Waiting for your answer in macOS’s confirmation." }
            else if browser.declaresWebLinks { "Links from other apps open in another browser." }
            else { "This copy of Loon can’t be the default browser." }
        makeDefaultButton.isEnabled = application.canAskForDefaultBrowser
        littleWindowCheckbox.state = application.opensLinksInLittleWindow ? .on : .off
        peekOtherSitesCheckbox.state = application.linkSettings.peeksOtherSites ? .on : .off
        shiftClickPeekCheckbox.state = application.linkSettings.shiftClickPeeks ? .on : .off

        if application.state.profiles[searchProfileID] == nil { searchProfileID = application.state.selectedProfile.id }
        searchProfilePopup.removeAllItems()
        for profile in application.state.orderedProfiles {
            searchProfilePopup.addItem(withTitle: profile.name)
            searchProfilePopup.lastItem?.representedObject = profile.id
            if profile.id == searchProfileID { searchProfilePopup.select(searchProfilePopup.lastItem) }
        }
        let engine = application.searchEngine(of: searchProfileID)
        searchEnginePopup.removeAllItems()
        for builtIn in SearchEngine.builtIn {
            searchEnginePopup.addItem(withTitle: builtIn.name)
            searchEnginePopup.lastItem?.representedObject = builtIn.id
        }
        searchEnginePopup.menu?.addItem(.separator())
        searchEnginePopup.addItem(withTitle: engine.isCustom ? "Custom (\(engine.name))…" : "Custom…")
        searchEnginePopup.lastItem?.representedObject = Self.customItem
        searchEnginePopup.selectItem(at: searchEnginePopup.indexOfItem(withRepresentedObject:
            engine.isCustom ? Self.customItem : engine.id))
    }

    /// As Loon > Make Loon the Default Browser…: macOS asks the person to confirm.
    @objc func makeDefault() {
        application.makeDefaultBrowser(from: application.frontWindow)
        reload()
    }

    @objc func littleWindowToggled() {
        application.setOpensLinksInLittleWindow(littleWindowCheckbox.state == .on)
        reload()
    }

    @objc func peekOtherSitesToggled() {
        application.linkSettings.peeksOtherSites = peekOtherSitesCheckbox.state == .on
        reload()
    }

    @objc func shiftClickPeekToggled() {
        application.linkSettings.shiftClickPeeks = shiftClickPeekCheckbox.state == .on
        reload()
    }

    @objc func searchProfileChosen() {
        guard let id = searchProfilePopup.selectedItem?.representedObject as? ProfileID else { return }
        select(profile: id)
    }

    /// A named engine becomes the profile's at once; Custom… first asks for the address, and until one is given the
    /// menu goes on showing the engine in use.
    @objc func searchEngineChosen() {
        let chosen = searchEnginePopup.selectedItem?.representedObject as? String
        if let engine = SearchEngine.builtIn.first(where: { $0.id == chosen }) {
            application.setSearchEngine(engine, for: searchProfileID)
        } else if chosen == Self.customItem {
            askForCustomAddress()
        }
        reload()
    }

    private func askForCustomAddress() {
        let profile = searchProfileID
        let prompt = CustomSearchEnginePrompt(profileName: application.state.profiles[profile]?.name ?? "this profile",
                                              current: application.searchEngine(of: profile)) { [weak self] engine in
            self?.application.setSearchEngine(engine, for: profile)
        }
        customSearchEnginePrompt = prompt
        guard !application.isHidden, let window = view.window else { return }
        prompt.alert.beginSheetModal(for: window) { [weak self] response in
            self?.customSearchEnginePrompt = nil
            if response == .alertFirstButtonReturn { prompt.confirm() }
        }
    }
}

/// Settings > Appearance: the sidebar look editor Loon > Sidebar Settings… opens, drawn in the pane.
@MainActor
final class AppearanceSettingsPane: NSViewController {
    unowned let application: BrowserApplication
    let look: SidebarLookController

    init(application: BrowserApplication) {
        self.application = application
        look = SidebarLookController(application: application, window: nil, inSettings: true)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        addChild(look)
        view = SettingsForm.pane("settings.appearance", [
            ("Sidebar look:", [NSTextField(labelWithString: "Applies to every space in every window."), look.view]),
        ])
    }

    func reload() {
        look.reload()
    }
}

/// Settings > Privacy: ad and tracker blocking, for every profile, and clearing a profile's browsing data, history and
/// site suggestions.
@MainActor
final class PrivacySettingsPane: NSViewController {
    unowned let application: BrowserApplication
    /// The profile whose browsing data, history and site suggestions the buttons clear.
    private(set) var profileID: ProfileID
    /// Called when a note's length may have changed the pane's height.
    var contentSizeChanged: (() -> Void)?

    let blockingCheckbox = SettingsButton(checkboxWithTitle: "Block ads and trackers", target: nil, action: nil)
    let blockingNote = SettingsForm.note("")
    let profilePopup = SettingsPopUpButton()
    let clearBrowsingDataButton = SettingsButton(title: "Clear Browsing Data…", target: nil, action: nil)
    /// The Clear Browsing Data sheet waiting for an answer or still clearing.
    private(set) var clearBrowsingDataPrompt: ClearBrowsingDataPrompt?
    let clearHistoryButton = SettingsButton(title: "Clear History…", target: nil, action: nil)
    let clearSuggestionsButton = SettingsButton(title: "Clear Site Suggestions", target: nil, action: nil)
    let dataNote = SettingsForm.note("")
    /// Waits for the list being prepared, to show when it is ready.
    private var listWait: Task<Void, Never>?

    init(application: BrowserApplication, profile: ProfileID) {
        self.application = application
        profileID = profile
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let controls: [(NSButton, Selector, String)] = [
            (blockingCheckbox, #selector(blockingToggled), "settings.blockAdsAndTrackers"),
            (profilePopup, #selector(profileChosen), "settings.privacy.profile"),
            (clearBrowsingDataButton, #selector(clearBrowsingData), "settings.clearBrowsingData"),
            (clearHistoryButton, #selector(clearHistory), "settings.clearHistory"),
            (clearSuggestionsButton, #selector(clearSiteSuggestions), "settings.clearSiteSuggestions"),
        ]
        for (control, action, identifier) in controls {
            control.target = self
            control.action = action
            control.identifier = NSUserInterfaceItemIdentifier(identifier)
        }
        profilePopup.setAccessibilityLabel("Profile")
        let buttons = NSStackView(views: [clearHistoryButton, clearSuggestionsButton])
        buttons.spacing = 8
        view = SettingsForm.pane("settings.privacy", [
            ("Ads and trackers:", [blockingCheckbox, blockingNote]),
            ("Profile:", [profilePopup]),
            ("Browsing data:", [clearBrowsingDataButton, buttons, dataNote]),
        ])
        reload()
    }

    func select(profile: ProfileID) {
        guard application.state.profiles[profile] != nil, profile != profileID else { return }
        profileID = profile
        dataNote.stringValue = Self.dataNoteText
        reload()
    }

    static let dataNoteText = "History and site suggestions are kept for each profile."

    func reload() {
        guard isViewLoaded else { return }
        blockingCheckbox.state = application.blocksAdsAndTrackers ? .on : .off
        let blocking = application.contentBlocking
        switch blocking.status {
        case .ready:
            blockingCheckbox.isEnabled = true
            blockingNote.stringValue = "Applies to every profile, from each page’s next load."
        case .preparing:
            blockingCheckbox.isEnabled = true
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
            blockingCheckbox.isEnabled = false
            blockingNote.stringValue = "The list could not load: \(message)"
        case .unavailable:
            blockingCheckbox.isEnabled = false
            blockingNote.stringValue = "This build of Loon has no list of ads and trackers."
        }

        if application.state.profiles[profileID] == nil { profileID = application.state.selectedProfile.id }
        profilePopup.removeAllItems()
        for profile in application.state.orderedProfiles {
            profilePopup.addItem(withTitle: profile.name)
            profilePopup.lastItem?.representedObject = profile.id
            if profile.id == profileID { profilePopup.select(profilePopup.lastItem) }
        }
        if dataNote.stringValue.isEmpty { dataNote.stringValue = Self.dataNoteText }
        contentSizeChanged?()
    }

    /// Settings closed with its library: the pane no longer shows when the list is ready.
    func stopWaitingForList() {
        listWait?.cancel()
        listWait = nil
    }

    @objc func blockingToggled() {
        application.setBlocksAdsAndTrackers(blockingCheckbox.state == .on)
        reload()
    }

    @objc func profileChosen() {
        guard let id = profilePopup.selectedItem?.representedObject as? ProfileID else { return }
        select(profile: id)
    }

    /// As History > Clear Browsing Data…, for the chosen profile, as a sheet on Settings; the pane says when it is done.
    @objc func clearBrowsingData(_ sender: Any?) {
        guard view.window?.attachedSheet == nil else { return }
        let profile = profileID
        clearBrowsingDataPrompt = application.showClearBrowsingData(
            for: profile, on: view.window, reportingIn: application.window(showing: profile),
            cleared: { [weak self] in
                guard let self else { return }
                let name = application.state.profiles[profile]?.name ?? "this profile"
                dataNote.stringValue = "Browsing data cleared for “\(name)”."
                contentSizeChanged?()
            },
            ended: { [weak self] prompt in
                if self?.clearBrowsingDataPrompt === prompt { self?.clearBrowsingDataPrompt = nil }
            })
    }

    /// As History > Clear History…: the History window on the chosen profile, asking which range to clear.
    @objc func clearHistory(_ sender: Any?) {
        application.showHistory(for: profileID).clearHistory(sender)
    }

    /// As History > Clear Site Suggestions, for the chosen profile; the pane says when it is done.
    @objc func clearSiteSuggestions() {
        guard application.clearSiteSuggestions(in: profileID, from: application.window(showing: profileID)) else { return }
        let name = application.state.profiles[profileID]?.name ?? "this profile"
        dataNote.stringValue = "Site suggestions cleared for “\(name)”."
    }
}

// MARK: - Layout

/// The layout the General, Appearance and Privacy panes share: names right-aligned in a column, choices beside them.
@MainActor
enum SettingsForm {
    static let width: CGFloat = 600
    static let margin: CGFloat = 24
    static let nameWidth: CGFloat = 150
    static let columnSpacing: CGFloat = 10
    /// The width of the choices' column, which notes wrap at.
    static let choicesWidth = width - 2 * margin - nameWidth - columnSpacing

    /// A pane of `sections`: each a name and the controls beside it, one under another.
    static func pane(_ identifier: String, _ sections: [(String, [NSView])]) -> NSView {
        var rows: [[NSView]] = []
        var firstRows: [Int] = []
        for (name, views) in sections {
            firstRows.append(rows.count)
            for (index, view) in views.enumerated() {
                let label = index == 0 ? NSTextField(labelWithString: name) : NSGridCell.emptyContentView
                rows.append([label, view])
            }
        }
        let grid = NSGridView(views: rows)
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.rowSpacing = 8
        grid.columnSpacing = columnSpacing
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 0).width = nameWidth
        grid.column(at: 1).xPlacement = .leading
        grid.rowAlignment = .firstBaseline
        for index in firstRows.dropFirst() { grid.row(at: index).topPadding = 12 }
        for (index, row) in rows.enumerated() where !(row[1] is NSControl) && !(row[1] is NSStackView) {
            // A drawn editor has no baseline to line up with; it hangs from the top of its row.
            grid.row(at: index).rowAlignment = .none
            grid.row(at: index).yPlacement = .top
        }

        let root = NSView()
        root.identifier = NSUserInterfaceItemIdentifier(identifier)
        root.addSubview(grid)
        let width = root.widthAnchor.constraint(equalToConstant: width)
        // Below the window's own size, so the window sizes the pane while it changes from one pane to another.
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            width,
            grid.topAnchor.constraint(equalTo: root.topAnchor, constant: margin),
            grid.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: margin),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -margin),
            root.bottomAnchor.constraint(greaterThanOrEqualTo: grid.bottomAnchor, constant: margin),
        ])
        return root
    }

    /// Links the controls in `root` into one Tab loop, in the order they are drawn, and returns the first. The window
    /// must not work out a loop of its own (`autorecalculatesKeyViewLoop`), which would replace these links. Hidden and
    /// disabled controls stay linked; Tab passes over them while they cannot take the keyboard.
    @discardableResult
    static func linkKeyViews(in root: NSView) -> NSView? {
        let loop = keyViews(in: root)
        for (view, next) in zip(loop, loop.dropFirst() + loop.prefix(1)) { view.nextKeyView = next }
        return loop.first
    }

    private static func keyViews(in view: NSView) -> [NSView] {
        let children: [NSView]
        if let grid = view as? NSGridView {
            children = (0..<grid.numberOfRows).flatMap { row in
                (0..<grid.numberOfColumns).compactMap { grid.cell(atColumnIndex: $0, rowIndex: row).contentView }
            }
        } else if let stack = view as? NSStackView {
            children = stack.arrangedSubviews
        } else {
            children = view.subviews
        }
        return children.flatMap { child -> [NSView] in
            if child is NSScroller || (child as? NSTextField)?.isEditable == false { return [] }
            return child is NSControl ? [child] : keyViews(in: child)
        }
    }

    /// A note under a control, in the secondary color, wrapping in the choices' column.
    static func note(_ text: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = choicesWidth
        return label
    }
}

// MARK: - Controls Tab reaches

// With Keyboard Navigation off, as macOS ships, AppKit leaves buttons, checkboxes, pop-up menus, segmented controls
// and sliders out of the Tab loop, so they could be used only with the mouse. Settings controls stay in it.

/// A button or checkbox in Settings.
@MainActor
final class SettingsButton: NSButton {
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
}

/// A pop-up menu in Settings.
@MainActor
final class SettingsPopUpButton: NSPopUpButton {
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
}

/// A segmented control in Settings; the arrow keys move between its segments and Space chooses one.
@MainActor
final class SettingsSegmentedControl: NSSegmentedControl {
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
