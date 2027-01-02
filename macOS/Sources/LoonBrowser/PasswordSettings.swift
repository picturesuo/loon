// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LocalAuthentication
import LoonCore

/// Settings > Passwords: one profile's saved passwords in one A-Z list, searchable, + Add to save one by hand, and the
/// sites Loon never asks about. A row opens in place on a click; showing, copying, editing or deleting its password
/// first asks for the person, by Touch ID or the Mac's password, and the passwords stay open for 5 minutes after the
/// last of those, as Arc's did, while Settings stays open on the same profile.
@MainActor
final class PasswordSettingsPane: NSViewController, NSSearchFieldDelegate {
    /// How the person is checked; true once they are. A test seam, since macOS's box waits for a finger.
    static var checkPerson: @MainActor (String) async -> Bool = { reason in
        (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
    /// How long the passwords stay open after the last use.
    static var openFor: Duration = .seconds(5 * 60)
    /// How long a copied password stays on the pasteboard.
    static var clearAfter: Duration = .seconds(90)
    /// Where Copy puts a password: the general pasteboard. Tests use one of their own.
    static var pasteboard: NSPasteboard = .general
    /// The types password managers mark a secret with, so clipboard history apps leave it out
    /// (nspasteboard.org).
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    private(set) weak var application: BrowserApplication?
    private(set) var profileID: ProfileID

    /// The page's title with + Add, on the title's line of Settings.
    let header = NSView()
    let addButton = BoostTile(label: "Add", symbol: "plus", form: .pill, tone: .quiet)
    let search = NSSearchField()
    let profileMenu = BoostMenuTile(label: "Profile", form: .plain)
    private lazy var profileTile = SettingTile("Profile", controls: [profileMenu])
    // No heading: the page's own title already says Passwords.
    let loginsGroup = SettingsGroup(nil)
    let neverGroup = SettingsGroup("Never Saved")
    /// Bring from Arc…, while Arc's folder is on this Mac.
    let arcGroup = SettingsGroup(nil)
    /// Whether Bring from Arc… is under way.
    private(set) var bringingFromArc = false
    /// What the last Bring from Arc… said, with the Undo it offers while `arcUndo` lasts.
    private(set) var arcResult: ArcImportController.PasswordImport?
    private var arcUndo: Task<Void, Never>?
    /// The logins listed, A to Z by address and then name, before the search; nil when the profile's file could not
    /// be read.
    private(set) var logins: [SavedPassword]?
    /// Whether the profile's key is still being read, as while macOS's password box is up after an update: nothing
    /// of another profile shows meanwhile, and nothing reads the store on the main thread.
    private(set) var waitsForKey = false
    /// The rows opened in place, which show their password's dots and actions.
    private(set) var opened: Set<UUID> = []
    /// The logins whose password shows.
    private(set) var shown: Set<UUID> = []
    /// When the passwords close again, while they are open.
    private(set) var openUntil: ContinuousClock.Instant?
    /// The Edit sheet waiting for an answer.
    private(set) var editPrompt: PasswordEditPrompt?
    /// The + Add sheet waiting for an answer.
    private(set) var addPrompt: PasswordAddPrompt?
    /// What the pasteboard's change count was right after Copy, to clear only what Loon put there.
    private(set) var copied: Int?
    private var clearing: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    /// The person check under way, which `close` ends unanswered: one answered after Settings closed or showed another
    /// profile opens nothing.
    private var checking: Task<Void, Never>?

    init(application: BrowserApplication, profile: ProfileID) {
        self.application = application
        profileID = profile
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var store: PasswordStore? { application?.passwordStore(for: profileID) }

    override func loadView() {
        search.placeholderString = "Search"
        search.setAccessibilityLabel("Search passwords")
        search.identifier = NSUserInterfaceItemIdentifier("settings.passwords.search")
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged)
        profileMenu.identifier = NSUserInterfaceItemIdentifier("settings.passwords.profile")
        profileMenu.choices = { [weak self] in
            guard let self, let application else { return [] }
            return application.state.orderedProfiles.map { profile in
                .init(title: profile.name, isSelected: profile.id == self.profileID) { [weak self] in self?.select(profile: profile.id) }
            }
        }
        search.controlSize = .large
        addButton.identifier = NSUserInterfaceItemIdentifier("settings.passwords.add")
        addButton.setAccessibilityLabel("Add a password")
        addButton.target = self
        addButton.action = #selector(addPassword)
        let title = NSTextField(labelWithString: SettingsPane.passwords.title)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let line = NSStackView()
        line.setViews([title], in: .leading)
        line.setViews([addButton], in: .trailing)
        line.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(line)
        NSLayoutConstraint.activate([
            line.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            // A label draws its words 2 points in.
            line.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: SettingsForm.margin - 2),
            line.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -SettingsForm.margin),
            header.heightAnchor.constraint(equalToConstant: BoostTile.pillHeight),
        ])
        let page = SettingsPage("settings.passwords")
        page.show([SettingsGroup(nil, [profileTile, search]), loginsGroup, arcGroup, neverGroup])
        search.translatesAutoresizingMaskIntoConstraints = false
        search.widthAnchor.constraint(equalTo: profileTile.widthAnchor).isActive = true
        view = page
        NotificationCenter.default.addObserver(self, selector: #selector(passwordsChanged), name: PasswordStore.changed, object: nil)
        reload()
    }

    func select(profile: ProfileID) {
        guard application?.state.profiles[profile] != nil, profile != profileID else { return }
        profileID = profile
        opened = []
        close()
        reload()
    }

    @objc private func passwordsChanged() { reload() }
    @objc private func searchChanged() { show() }
    func controlTextDidChange(_ notification: Notification) { show() }

    func reload() {
        guard isViewLoaded, let application else { return }
        if application.state.profiles[profileID] == nil { profileID = application.state.selectedProfile.id }
        profileMenu.value = application.state.profiles[profileID]?.name ?? ""
        profileTile.isHidden = application.state.orderedProfiles.count < 2
        waitsForKey = store?.needsKey == true
        if let store, waitsForKey {
            logins = []
            neverGroup.show([])
            neverGroup.isHidden = true
            show()
            Task { [weak self] in
                await store.readKey()
                self?.reload()
            }
            return
        }
        do {
            let contents = try store?.contents() ?? PasswordStore.Contents()
            logins = contents.logins.sorted {
                ($0.shownOrigin, $0.user, $0.created) < ($1.shownOrigin, $1.user, $1.created)
            }
            neverGroup.show(contents.never.sorted().map(neverTile))
            neverGroup.isHidden = contents.never.isEmpty
        } catch {
            logins = nil
            neverGroup.show([])
            neverGroup.isHidden = true
        }
        show()
    }

    /// The logins that match the search: in their site, origin or user name.
    var found: [SavedPassword] {
        let words = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        guard !words.isEmpty else { return logins ?? [] }
        return (logins ?? []).filter { login in
            [login.shownOrigin, login.user].contains { $0.lowercased().contains(words) }
        }
    }

    private func show() {
        let held = view.window?.firstResponder
        let isEmpty = !waitsForKey && logins?.isEmpty == true
        search.isHidden = isEmpty && search.stringValue.isEmpty
        addButton.isHidden = waitsForKey || logins == nil
        loginsGroup.show(shownTiles())
        showArc()
        // Every state's controls join the window's Tab loop, Try Again drawn after a later refusal included.
        guard let settings = view.window?.windowController as? SettingsWindowController else { return }
        SettingsForm.linkKeyViews(in: settings.root)
        settings.restoreKeyboard(held, in: [header, view], moved: false, next: search)
    }

    private func shownTiles() -> [NSView] {
        if waitsForKey {
            return [SettingsForm.note("Loon is waiting for your Mac’s password to read this profile’s passwords.")]
        }
        guard let logins else {
            let retry = PasswordRetryTile()
            retry.target = self
            retry.action = #selector(tryAgain)
            return [SettingTile("Loon can’t read this profile’s passwords", detail: "It saves no new ones here until it can.",
                                symbol: "exclamationmark.triangle", controls: [retry])]
        }
        let found = found
        if logins.isEmpty {
            return [emptyView()]
        } else if found.isEmpty {
            return [SettingsForm.note("No passwords match “\(search.stringValue)”.")]
        }
        return [PasswordRowsCard(rows: found.map(row))]
    }

    /// What an empty profile shows: how a password gets here, and Bring from Arc… while Arc's folder is on this Mac.
    private func emptyView() -> NSView {
        let icon = NSImageView(image: Theme.symbol("key.horizontal", "", pointSize: 30, weight: .regular) ?? NSImage())
        icon.contentTintColor = .tertiaryLabelColor
        icon.setAccessibilityElement(false)
        let title = NSTextField(labelWithString: "No passwords yet")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let how = NSTextField(labelWithString: "Sign in to a site, then")
        how.font = .systemFont(ofSize: 13)
        how.textColor = .secondaryLabelColor
        how.setAccessibilityElement(false)
        // The save question's own Save, drawn as it looks there; a picture, not a button.
        let line = NSStackView(views: [how, PasswordSaveBadge()])
        line.spacing = 6
        line.setAccessibilityElement(true)
        line.setAccessibilityRole(.staticText)
        line.setAccessibilityLabel("Sign in to a site, then Save.")
        line.identifier = NSUserInterfaceItemIdentifier("settings.passwords.empty")
        let stack = NSStackView(views: [icon, title, line])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.setCustomSpacing(14, after: icon)
        stack.edgeInsets = NSEdgeInsets(top: 72, left: 0, bottom: 24, right: 0)
        if let application, !bringingFromArc, arcResult == nil, ArcImportController.arcIsHere(for: application) {
            let bring = PasswordArcButton("Bring from Arc…")
            bring.target = self
            bring.action = #selector(bringFromArc)
            stack.addArrangedSubview(bring)
            stack.setCustomSpacing(18, after: line)
        }
        return stack
    }

    /// A login's row: its letter, address and name; opened, its password's dots, or the password itself once shown,
    /// with Show or Hide, Copy, Edit and Delete.
    private func row(for login: SavedPassword) -> PasswordRow {
        let isOpen = opened.contains(login.id), isShown = shown.contains(login.id)
        let actions: [(String, String, Selector)] = !isOpen ? [] : [
            isShown ? ("Hide", "eye.slash", #selector(hidePassword)) : ("Show", "eye", #selector(showPassword)),
            ("Copy", "doc.on.doc", #selector(copyPassword)),
            ("Edit", "pencil", #selector(editPassword)),
            ("Delete", "trash", #selector(deletePassword)),
        ]
        let buttons = actions.map { label, symbol, action in
            let button = PasswordTile(label, symbol: symbol, login: login, iconOnly: label == "Edit" || label == "Delete",
                                      tone: label == "Delete" ? .destructive : .quiet)
            button.target = self
            button.action = action
            return button
        }
        let row = PasswordRow(login: login, isOpen: isOpen, password: isShown ? login.password : nil, controls: buttons)
        row.head.target = self
        row.head.action = #selector(toggleRow)
        return row
    }

    /// Opens a row in place, or closes it; opening asks for no one, since it shows only dots.
    @objc func toggleRow(_ sender: PasswordRowHead) {
        let id = sender.login.id
        if opened.remove(id) == nil { opened.insert(id) } else { shown.remove(id) }
        show()
    }

    // MARK: Bring from Arc…

    /// Bring from Arc… as a quiet line under the list, and in its place what it is doing or did, with Undo while that
    /// lasts. An empty list offers it in its own message instead.
    private func showArc() {
        let offersInEmpty = !waitsForKey && logins?.isEmpty == true
        guard let application, bringingFromArc || arcResult != nil || (!offersInEmpty && ArcImportController.arcIsHere(for: application)) else {
            arcGroup.isHidden = true
            return
        }
        arcGroup.isHidden = false
        let line: NSView
        if bringingFromArc {
            line = SettingsForm.note("Bringing Arc’s passwords…")
        } else if let arcResult {
            let note = SettingsForm.note(arcResult.text)
            let undo = PasswordQuietButton("Undo", symbol: nil, identifier: "settings.passwords.arc.undo", ink: .controlAccentColor)
            undo.target = self
            undo.action = #selector(undoArc)
            let stack = NSStackView(views: arcResult.undo.isEmpty ? [note] : [note, undo])
            stack.alignment = .firstBaseline
            stack.spacing = 8
            line = stack
        } else {
            let bring = PasswordQuietButton("Bring from Arc…", symbol: "square.and.arrow.down", identifier: "settings.passwords.arc")
            bring.toolTip = "Each Arc profile’s passwords go where its sidebar went."
            bring.target = self
            bring.action = #selector(bringFromArc)
            let stack = NSStackView(views: [bring])
            stack.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 0)
            line = stack
        }
        arcGroup.show([line])
    }

    /// Bring from Arc…: macOS asks once for Arc's key, and what came over shows here with Undo for as long as the
    /// Arc import's summary offers it.
    @objc func bringFromArc() {
        guard let application, !bringingFromArc else { return }
        bringingFromArc = true
        arcResult = nil
        show()
        Task { [weak self] in
            guard let self else { return }
            let result = await ArcImportController.bringPasswords(preferred: profileID, application: application, sheetOn: view.window)
            bringingFromArc = false
            showArcResult(result)
        }
    }

    /// Shows `result` for the Arc import summary's 30 seconds, from now.
    private func showArcResult(_ result: ArcImportController.PasswordImport) {
        arcResult = result
        arcUndo?.cancel()
        arcUndo = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(ArcImportController.undoSeconds))) != nil else { return }
            self?.arcResult = nil
            self?.show()
        }
        reload()
    }

    @objc func undoArc() {
        guard let application, let undo = arcResult?.undo else { return }
        guard ArcImportController.removePasswords(undo, application: application) else {
            // Some stayed: Undo is offered again, for another 30 seconds, so the note is read before it goes.
            return showArcResult(.init(text: "Loon couldn’t remove the passwords it brought from Arc.", undo: undo))
        }
        showArcResult(.init(text: "Removed the passwords Loon brought over from Arc.", undo: .init()))
    }

    private func neverTile(_ site: String) -> SettingTile {
        let remove = PasswordNeverTile(site)
        remove.target = self
        remove.action = #selector(removeNever)
        return SettingTile(site, symbol: "nosign", controls: [remove])
    }

    // MARK: Checking the person

    var isOpen: Bool { openUntil.map { ContinuousClock.now < $0 } ?? false }

    /// Runs `action` once the person is checked, asking only when the passwords are closed; each use keeps them open
    /// for `openFor` more.
    private func whenOpen(_ reason: String, _ action: @escaping @MainActor () -> Void) {
        if isOpen { return keepOpen(then: action) }
        checking?.cancel()
        checking = Task { [weak self] in
            guard await Self.checkPerson(reason), !Task.isCancelled, let self else { return }
            checking = nil
            keepOpen(then: action)
        }
    }

    private func keepOpen(then action: @MainActor () -> Void) {
        openUntil = ContinuousClock.now + Self.openFor
        closing?.cancel()
        closing = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.openFor)) != nil else { return }
            self?.close()
        }
        action()
    }

    /// Closes the passwords again: none shows, and the next use asks.
    func close() {
        openUntil = nil
        closing?.cancel()
        closing = nil
        checking?.cancel()
        checking = nil
        shown = []
        show()
    }

    // MARK: Actions

    @objc func showPassword(_ sender: PasswordTile) {
        let id = sender.login.id
        whenOpen("show a saved password") { [weak self] in
            self?.shown.insert(id)
            self?.show()
        }
    }

    /// Hide puts the dots back; it needs no check.
    @objc func hidePassword(_ sender: PasswordTile) {
        shown.remove(sender.login.id)
        show()
    }

    @objc func copyPassword(_ sender: PasswordTile) {
        let password = sender.login.password
        whenOpen("copy a saved password") { [weak self] in self?.copy(password) }
    }

    private func copy(_ password: String) {
        let board = Self.pasteboard
        board.clearContents()
        board.declareTypes([.string, Self.concealedType, Self.transientType], owner: nil)
        board.setString(password, forType: .string)
        board.setString("", forType: Self.concealedType)
        board.setString("", forType: Self.transientType)
        let count = board.changeCount
        copied = count
        clearing?.cancel()
        clearing = Task { [weak self] in
            guard (try? await Task.sleep(for: Self.clearAfter)) != nil else { return }
            // Only Loon's own copy: something copied since stays.
            if board.changeCount == count { board.clearContents() }
            self?.copied = nil
        }
    }

    @objc func editPassword(_ sender: PasswordTile) {
        let login = sender.login
        whenOpen("edit a saved password") { [weak self] in self?.edit(login) }
    }

    private func edit(_ login: SavedPassword) {
        let prompt = PasswordEditPrompt(login, isSaved: { [weak self] user in
            (try? self?.store?.contents().logins.contains { $0.id != login.id && $0.origin == login.origin && $0.user == user }) ?? false
        }, save: { [weak self] changed in
            guard let self else { return }
            do { try store?.update(changed) } catch { report(error) }
        })
        editPrompt = prompt
        guard application?.isHidden == false, let window = view.window else { return }
        prompt.alert.beginSheetModal(for: window) { [weak self] _ in self?.editPrompt = nil }
    }

    /// + Add: a website, a user name and a password, kept as a sign-in on that site would keep them. It shows nothing
    /// saved, so it asks for no one.
    @objc func addPassword() {
        guard let store, logins != nil else { return }
        let prompt = PasswordAddPrompt(isSaved: { origin, user in
            (try? store.contents().logins.contains { $0.origin == origin.text && $0.user == user }) ?? false
        }, save: { [weak self] origin, user, password in
            do { try store.save(user: user, password: password, for: origin) } catch { self?.report(error) }
        })
        addPrompt = prompt
        guard application?.isHidden == false, let window = view.window else { return }
        prompt.alert.beginSheetModal(for: window) { [weak self] _ in self?.addPrompt = nil }
    }

    @objc func deletePassword(_ sender: PasswordTile) {
        let login = sender.login
        whenOpen("delete a saved password") { [weak self] in
            guard let self, let application else { return }
            let user = login.user.isEmpty ? "this password" : "the password for “\(PasskeyStore.shownName(login.user))”"
            let confirmation = Confirmation(kind: .deletePassword, title: "Delete \(user) on \(login.shownOrigin)?",
                                            message: "Loon won’t fill it in again, and it can’t be restored.",
                                            confirmTitle: "Delete", isDestructive: true)
            guard application.confirm(confirmation, in: application.window(showing: profileID)) else { return }
            do { try store?.remove(login.id) } catch { report(error) }
        }
    }

    /// Asks the Keychain again for a key it refused, and reads the passwords again.
    @objc func tryAgain() {
        application?.passwordKeys.retry()
        reload()
    }

    @objc func removeNever(_ sender: PasswordNeverTile) {
        do { try store?.setNever(sender.site, false) } catch { report(error) }
    }

    private func report(_ error: any Error) {
        loginsGroup.show([SettingsForm.note("Loon couldn’t change the passwords: \(error.localizedDescription)")])
    }
}

/// Show, Hide, Copy, Edit or Delete, on an opened row: a pill with its symbol and words, or for Edit and Delete a round
/// button with the symbol alone.
@MainActor
final class PasswordTile: BoostTile {
    let login: SavedPassword
    private let iconOnly: Bool

    init(_ label: String, symbol: String, login: SavedPassword, iconOnly: Bool, tone: Tone) {
        self.login = login
        self.iconOnly = iconOnly
        super.init(label: label, symbol: symbol, form: iconOnly ? .plain : .pill, tone: tone)
        identifier = NSUserInterfaceItemIdentifier("settings.password.\(label.lowercased()).\(login.id.uuidString)")
        setAccessibilityLabel("\(label) the password for \(login.user) on \(login.shownOrigin)")
        toolTip = iconOnly ? label : nil
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        // A plain tile has no fill of its own; the round button takes the pills' fill under its symbol.
        if iconOnly {
            BoostTile.fill.setFill()
            shape.fill()
        }
        super.draw(dirtyRect)
    }
}

/// Bring from Arc…, as a pill in an empty profile's message.
@MainActor
final class PasswordArcButton: BoostTile {
    init(_ label: String) {
        super.init(label: label, symbol: "square.and.arrow.down", form: .pill, tone: .quiet)
        identifier = NSUserInterfaceItemIdentifier("settings.passwords.arc")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// A quiet line of a button: a small symbol and words in the secondary color, with no fill. Bring from Arc… under the
/// list, and Undo after it.
@MainActor
final class PasswordQuietButton: NSButton {
    init(_ label: String, symbol: String?, identifier: String, ink: NSColor = .secondaryLabelColor) {
        super.init(frame: .zero)
        title = label
        isBordered = false
        font = .systemFont(ofSize: 12)
        contentTintColor = ink
        if let symbol {
            image = Theme.symbol(symbol, "", pointSize: 11, weight: .medium)
            imagePosition = .imageLeading
            imageHugsTitle = true
        }
        self.identifier = NSUserInterfaceItemIdentifier(identifier)
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // Settings controls stay in the Tab loop with Keyboard Navigation off.
    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
}

/// The save question's Save, drawn small in an empty profile's message to show what to press. Not a control.
@MainActor
final class PasswordSaveBadge: NSView {
    private static let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let words = "Save"

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil((Self.words as NSString).size(withAttributes: [.font: Self.font]).width) + 22, height: 22)
    }

    override func isAccessibilityElement() -> Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let text = NSAttributedString(string: Self.words, attributes: [.font: Self.font, .foregroundColor: NSColor.white])
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

/// Try Again, when the passwords could not be read.
@MainActor
final class PasswordRetryTile: BoostTile {
    init() {
        super.init(label: "Try Again", symbol: nil, form: .pill, tone: .quiet)
        identifier = NSUserInterfaceItemIdentifier("settings.passwords.retry")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// One card holding every row of the list, a hairline between rows. Its corners clip an opened row's fill.
@MainActor
final class PasswordRowsCard: NSView {
    let rows: [PasswordRow]

    init(rows: [PasswordRow]) {
        self.rows = rows
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = BoostTile.corner + 2
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier("settings.passwords.list")
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let line = NSBox()
                line.boxType = .separator
                stack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = BoostTile.fill.cgColor }
    }
}

/// A login's row: its head, a button with the site's letter, its address, its name and a chevron, which opens the row;
/// opened, the password's dots, or the password once shown, wrapped whole and selectable, with the row's actions.
@MainActor
final class PasswordRow: NSView {
    let login: SavedPassword
    let head: PasswordRowHead
    /// Dots, or the shown password; nil while the row is closed.
    let secret: NSTextField?
    let isOpen: Bool
    /// Where the address, the name and the password start: past the letter and its gap.
    static let textInset: CGFloat = 12 + PasswordRowHead.letterSize + 10

    init(login: SavedPassword, isOpen: Bool, password: String?, controls: [NSView]) {
        self.login = login
        self.isOpen = isOpen
        head = PasswordRowHead(login: login, isOpen: isOpen)
        secret = isOpen ? NSTextField(wrappingLabelWithString: password ?? String(repeating: "•", count: 12)) : nil
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        identifier = NSUserInterfaceItemIdentifier("settings.password.\(login.id.uuidString)")
        head.translatesAutoresizingMaskIntoConstraints = false
        addSubview(head)
        NSLayoutConstraint.activate([
            head.topAnchor.constraint(equalTo: topAnchor), head.leadingAnchor.constraint(equalTo: leadingAnchor),
            head.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        guard let secret else {
            head.bottomAnchor.constraint(equalTo: bottomAnchor).isActive = true
            return
        }
        if password == nil {
            secret.attributedStringValue = NSAttributedString(string: secret.stringValue, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .bold), .kern: 2, .foregroundColor: NSColor.secondaryLabelColor])
            secret.setAccessibilityLabel("Password, hidden")
        } else {
            secret.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            secret.isSelectable = true
            secret.setAccessibilityLabel("Password")
        }
        secret.identifier = NSUserInterfaceItemIdentifier("settings.password.secret.\(login.id.uuidString)")
        secret.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let actions = NSStackView(views: controls)
        actions.spacing = 8
        actions.setHuggingPriority(.required, for: .horizontal)
        for view in [secret, actions] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            secret.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.textInset),
            secret.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -12),
            actions.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            actions.topAnchor.constraint(equalTo: head.bottomAnchor, constant: 2),
            secret.centerYAnchor.constraint(equalTo: actions.centerYAnchor).withPriority(.defaultLow),
            secret.topAnchor.constraint(greaterThanOrEqualTo: head.bottomAnchor, constant: 2),
            bottomAnchor.constraint(greaterThanOrEqualTo: actions.bottomAnchor, constant: 12),
            bottomAnchor.constraint(greaterThanOrEqualTo: secret.bottomAnchor, constant: 12),
            heightAnchor.constraint(equalToConstant: 0).withPriority(.fittingSizeCompression),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        // A wrapping label needs the width it wraps at before it can say its height.
        var changed = false
        for label in [secret, head.userLabel].compactMap({ $0 }) where label.frame.width > 0
            && abs(label.preferredMaxLayoutWidth - label.frame.width) > 0.5 {
            label.preferredMaxLayoutWidth = label.frame.width
            changed = true
        }
        if changed { super.layout() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isOpen else { return }
        // An opened row is one shade deeper than the card, head and password alike.
        Theme.hoverFill.setFill()
        bounds.fill()
    }
}

/// The part of a login's row a click opens or closes: the site's letter, its address, its name under it, and a chevron.
@MainActor
final class PasswordRowHead: NSButton {
    static let letterSize: CGFloat = 28
    let login: SavedPassword
    let siteLabel: NSTextField
    /// The name; while the row is open it wraps whole rather than being cut short.
    let userLabel: NSTextField
    private let isOpen: Bool
    private var hovering = false

    init(login: SavedPassword, isOpen: Bool) {
        self.login = login
        self.isOpen = isOpen
        let user = login.user.isEmpty ? "No user name" : isOpen ? PasskeyStore.wholeName(login.user) : PasskeyStore.shownName(login.user)
        siteLabel = NSTextField(labelWithString: login.shownOrigin)
        userLabel = NSTextField(wrappingLabelWithString: user)
        super.init(frame: .zero)
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        imagePosition = .noImage
        focusRingType = .exterior
        trackPointer([.mouseEnteredAndExited, .activeAlways])
        identifier = NSUserInterfaceItemIdentifier("settings.password.open.\(login.id.uuidString)")
        setAccessibilityLabel("\(login.shownOrigin), \(user)")
        setAccessibilityHelp(isOpen ? "Closes the password's row" : "Opens the password's row")
        setAccessibilityExpanded(isOpen)
        siteLabel.font = .systemFont(ofSize: 13, weight: .medium)
        siteLabel.lineBreakMode = .byTruncatingMiddle
        userLabel.font = .systemFont(ofSize: 11)
        userLabel.textColor = .secondaryLabelColor
        userLabel.isSelectable = false
        if !isOpen {
            userLabel.maximumNumberOfLines = 1
            userLabel.lineBreakMode = .byTruncatingMiddle
        }
        let letter = NSImageView(image: Theme.monogram(for: PasswordOrigin(text: login.origin)?.host, size: Self.letterSize))
        letter.setAccessibilityElement(false)
        let chevron = NSImageView(image: Theme.symbol(isOpen ? "chevron.down" : "chevron.right", "", pointSize: 11, weight: .semibold) ?? NSImage())
        chevron.contentTintColor = .tertiaryLabelColor
        chevron.setAccessibilityElement(false)
        let names = NSStackView(views: [siteLabel, userLabel])
        names.orientation = .vertical
        names.alignment = .leading
        names.spacing = 1
        for label in [siteLabel, userLabel] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        for view in [letter, names, chevron] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            letter.widthAnchor.constraint(equalToConstant: Self.letterSize),
            letter.heightAnchor.constraint(equalToConstant: Self.letterSize),
            letter.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            letter.centerYAnchor.constraint(equalTo: names.centerYAnchor),
            names.leadingAnchor.constraint(equalTo: leadingAnchor, constant: PasswordRow.textInset),
            names.trailingAnchor.constraint(equalTo: chevron.leadingAnchor, constant: -10),
            names.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            names.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            chevron.centerYAnchor.constraint(equalTo: letter.centerYAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: SettingTile.tallHeight + 4),
        ])
        chevron.setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var canBecomeKeyView: Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    // The labels inside take no clicks: the whole head is the button.
    override func hitTest(_ point: NSPoint) -> NSView? {
        !isHidden && frame.contains(point) ? self : nil
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        // An opened row paints its own fill; a closed one shows the pointer over it.
        guard !isOpen, isHighlighted || hovering else { return }
        (isHighlighted ? Theme.pressFill : Theme.hoverFill).setFill()
        bounds.fill()
    }

    override func drawFocusRingMask() { bounds.insetBy(dx: 3, dy: 3).fill() }
    override var focusRingMaskBounds: NSRect { bounds }
}

/// Remove, on a site of the Never Saved list.
@MainActor
final class PasswordNeverTile: BoostTile {
    let site: String

    init(_ site: String) {
        self.site = site
        super.init(label: "Remove", symbol: nil, form: .pill, tone: .quiet)
        identifier = NSUserInterfaceItemIdentifier("settings.passwords.never.\(site)")
        setAccessibilityLabel("Ask again about saving passwords on \(site)")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// Edit, for one login: its user name and password, in a sheet on Settings.
@MainActor
final class PasswordEditPrompt: NSObject {
    let alert = NSAlert()
    let user = NSTextField()
    let password = NSTextField()
    /// Why Save did nothing, under the fields.
    let problem = NSTextField(wrappingLabelWithString: "")
    private let login: SavedPassword
    private let isSaved: (String) -> Bool
    private let save: (SavedPassword) -> Void

    /// `isSaved` tells whether another login of the same address has a name.
    init(_ login: SavedPassword, isSaved: @escaping (String) -> Bool, save: @escaping (SavedPassword) -> Void) {
        self.login = login
        self.isSaved = isSaved
        self.save = save
        super.init()
        alert.messageText = "Edit Password"
        alert.informativeText = login.shownOrigin
        user.stringValue = login.user
        user.placeholderString = "User name"
        user.setAccessibilityLabel("User name")
        password.stringValue = login.password
        password.placeholderString = "Password"
        password.setAccessibilityLabel("Password")
        problem.font = .systemFont(ofSize: 11)
        problem.textColor = .systemRed
        problem.isHidden = true
        let stack = NSStackView(views: [user, password, problem])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        for field in [user, password, problem] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        }
        stack.frame = NSRect(origin: .zero, size: NSSize(width: 260, height: stack.fittingSize.height + 30))
        alert.accessoryView = stack
        let saveButton = alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        // Save checks first, and the sheet stays open when it refuses.
        saveButton.target = self
        saveButton.action = #selector(saveClicked)
    }

    @objc private func saveClicked() {
        guard confirm() else { return }
        alert.window.sheetParent?.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
    }

    /// Save, unless the password is empty, as no form sends one, or another login of the address has the name, since
    /// two rows of one name could not be told apart; then the sheet says why and keeps nothing. True once saved.
    @discardableResult
    func confirm() -> Bool {
        let refusal = password.stringValue.isEmpty ? "Enter a password." : isSaved(user.stringValue) ? "That account is already saved for this site." : nil
        problem.stringValue = refusal ?? ""
        problem.isHidden = refusal == nil
        guard refusal == nil else { return false }
        var changed = login
        changed.user = user.stringValue
        changed.password = password.stringValue
        save(changed)
        return true
    }
}

/// + Add, by hand: a website, a user name and a password, in a sheet on Settings.
@MainActor
final class PasswordAddPrompt: NSObject {
    let alert = NSAlert()
    let website = NSTextField()
    let user = NSTextField()
    let password = NSTextField()
    /// Why Save did nothing, under the fields.
    let problem = NSTextField(wrappingLabelWithString: "")
    private let isSaved: (PasswordOrigin, String) -> Bool
    private let save: (PasswordOrigin, String, String) -> Void

    /// `isSaved` tells whether the origin already has a login of that name.
    init(isSaved: @escaping (PasswordOrigin, String) -> Bool, save: @escaping (PasswordOrigin, String, String) -> Void) {
        self.isSaved = isSaved
        self.save = save
        super.init()
        alert.messageText = "Add Password"
        for (field, name) in [(website, "Website, such as example.com"), (user, "User name"), (password, "Password")] {
            field.placeholderString = name
            field.setAccessibilityLabel(name)
        }
        problem.font = .systemFont(ofSize: 11)
        problem.textColor = .systemRed
        problem.isHidden = true
        let stack = NSStackView(views: [website, user, password, problem])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        for field in [website, user, password, problem] {
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 260).isActive = true
        }
        stack.frame = NSRect(origin: .zero, size: NSSize(width: 260, height: stack.fittingSize.height + 30))
        alert.accessoryView = stack
        let saveButton = alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        // Save checks first, and the sheet stays open when it refuses.
        saveButton.target = self
        saveButton.action = #selector(saveClicked)
        alert.window.initialFirstResponder = website
    }

    @objc private func saveClicked() {
        guard confirm() else { return }
        alert.window.sheetParent?.endSheet(alert.window, returnCode: .alertFirstButtonReturn)
    }

    /// The origin a typed website names: `https://` is assumed and any path dropped, by the rule a sign-in's origin
    /// is kept by, so nothing is saved that Loon would never fill.
    static func origin(_ typed: String) -> PasswordOrigin? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return PasswordOrigin(SiteOrigin(url: URL(string: text.contains("://") ? text : "https://\(text)")))
    }

    /// Save, unless the website is not one Loon fills, the password is empty, or the site already has that name; then
    /// the sheet says why and keeps nothing. True once saved.
    @discardableResult
    func confirm() -> Bool {
        let origin = Self.origin(website.stringValue)
        let refusal: String? = if let origin {
            password.stringValue.isEmpty ? "Enter a password."
                : isSaved(origin, user.stringValue) ? "That account is already saved for this site." : nil
        } else {
            "Enter a secure website, such as example.com."
        }
        problem.stringValue = refusal ?? ""
        problem.isHidden = refusal == nil
        guard refusal == nil, let origin else { return false }
        save(origin, user.stringValue, password.stringValue)
        return true
    }
}
