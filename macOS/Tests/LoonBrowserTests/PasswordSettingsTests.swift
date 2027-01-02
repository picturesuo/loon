// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Settings > Passwords, from the approved plan: search; Show, Copy, Edit and Delete only after Touch ID or the Mac's
/// password, which then stays open five minutes; a copied password marked concealed and cleared after 90 seconds; and
/// the Never list. Its look is Look 1, Calm card, as the captain picked it on the password look card: "one A-Z list
/// with a letter for each site. A row opens in place with Show, Copy, edit and delete. There is + Add by the title,
/// and an empty list says "Sign in to a site, then Save."" The person's check and the pasteboard are stand-ins of the test's own, so no run touches the real
/// clipboard or waits for a finger. Every name and password here is made up.
@MainActor
final class PasswordSettingsTests: ShellTestCase {
    private let original = (check: PasswordSettingsPane.checkPerson, openFor: PasswordSettingsPane.openFor,
                            clearAfter: PasswordSettingsPane.clearAfter, pasteboard: PasswordSettingsPane.pasteboard)
    private var board: NSPasteboard!
    /// The reasons macOS's box was asked with, in order.
    private var checks: [String] = []
    /// What the person does in the box.
    private var passes = true

    override func setUp() async throws {
        try await super.setUp()
        board = NSPasteboard(name: NSPasteboard.Name("loon-test-\(UUID().uuidString)"))
        PasswordSettingsPane.pasteboard = board
        PasswordSettingsPane.clearAfter = .milliseconds(300)
        PasswordSettingsPane.checkPerson = { [unowned self] reason in
            checks.append(reason)
            return passes
        }
    }

    override func tearDown() async throws {
        try await super.tearDown()
        board?.releaseGlobally()
        (PasswordSettingsPane.checkPerson, PasswordSettingsPane.openFor, PasswordSettingsPane.clearAfter,
         PasswordSettingsPane.pasteboard) = original
    }

    func testShowCopyEditAndDeleteAskForThePersonOnceWhileOpen() async throws {
        try save("sam@example.com", "harbor-blue-42", on: "https://accounts.example.com")
        try save("kim@example.com", "reef-amber-3", on: "https://shop.example.org")
        let pane = try openPane()
        XCTAssertEqual(texts(in: pane).filter { $0.contains("harbor-blue-42") || $0.contains("reef-amber-3") }, [],
                       "no password shows before the person is checked")
        XCTAssertEqual(pane.found.map(\.user).sorted(), ["kim@example.com", "sam@example.com"])
        let sam = try login("sam@example.com", in: pane)
        XCTAssertNil(find("settings.password.show.\(sam.id.uuidString)", in: pane.view), "a closed row shows no actions")
        try await savePicture("list", of: pane)
        try open(sam, in: pane)
        for action in ["show", "copy", "edit", "delete"] {
            XCTAssertNotNil(find("settings.password.\(action).\(sam.id.uuidString)", in: pane.view), "\(action) in the opened row")
        }
        let dots = try XCTUnwrap(find("settings.password.secret.\(sam.id.uuidString)", in: pane.view) as? NSTextField)
        XCTAssertEqual(dots.stringValue, "••••••••••••", "dots until the check")
        XCTAssertEqual(checks, [], "opening a row asks for no one")
        try await savePicture("opened", of: pane)
        // A pill once cut its words short ("Sh…", "Co…", "A…") where its glyph was wider than it allowed for.
        pane.view.window?.contentView?.layoutSubtreeIfNeeded()
        try assertWordsWhole("Show", symbol: "eye", in: XCTUnwrap(find("settings.password.show.\(sam.id.uuidString)", in: pane.view)))
        try assertWordsWhole("Copy", symbol: "doc.on.doc", in: XCTUnwrap(find("settings.password.copy.\(sam.id.uuidString)", in: pane.view)))
        assertWordsWhole("Add", symbol: "plus", in: pane.addButton)

        passes = false
        try press("show", for: sam, in: pane)
        try await wait("the check") { self.checks.count == 1 }
        XCTAssertFalse(pane.isOpen)
        XCTAssertEqual(pane.shown, [], "a failed check shows nothing")

        passes = true
        try press("show", for: sam, in: pane)
        try await wait("the password to show") { pane.shown == [sam.id] }
        XCTAssertTrue(texts(in: pane).contains { $0.contains("harbor-blue-42") })
        XCTAssertEqual(checks, ["show a saved password", "show a saved password"])
        try await savePicture("shown", of: pane)
        try press("hide", for: sam, in: pane)
        XCTAssertEqual(pane.shown, [], "Hide puts the dots back")
        XCTAssertFalse(texts(in: pane).contains { $0.contains("harbor-blue-42") })
        try press("show", for: sam, in: pane)
        XCTAssertEqual(pane.shown, [sam.id], "and Show again needs no new check while open")

        // Open now: Show, Copy, Edit and Delete go on without asking again.
        let kim = try login("kim@example.com", in: pane)
        try press("show", for: kim, in: pane)
        try await wait("the second password to show") { pane.shown == [sam.id, kim.id] }
        try press("copy", for: kim, in: pane)
        XCTAssertEqual(board.string(forType: .string), "reef-amber-3")
        XCTAssertTrue(Set(board.types ?? []).isSuperset(of: [PasswordSettingsPane.concealedType, PasswordSettingsPane.transientType]),
                      "marked so clipboard history apps leave it out")
        try await wait("the copy to be cleared") { pane.copied == nil }
        XCTAssertNil(board.string(forType: .string), "gone after the wait")

        try press("copy", for: kim, in: pane)
        board.clearContents()
        board.setString("a note of the person's own", forType: .string)
        try await wait("the wait to end") { pane.copied == nil }
        XCTAssertEqual(board.string(forType: .string), "a note of the person's own", "what was copied since stays")

        try press("edit", for: kim, in: pane)
        let edit = try XCTUnwrap(pane.editPrompt)
        edit.password.stringValue = ""
        edit.confirm()
        XCTAssertEqual(try store.contents().logins.first { $0.id == kim.id }?.password, "reef-amber-3", "an empty password is not kept")
        // Review finding: an edit could give two logins of one address one name.
        try save("ana@example.com", "reef-amber-5", on: "https://shop.example.org")
        edit.user.stringValue = "ana@example.com"
        edit.password.stringValue = "reef-amber-4"
        XCTAssertFalse(edit.confirm())
        XCTAssertEqual(edit.problem.stringValue, "That account is already saved for this site.")
        XCTAssertFalse(edit.problem.isHidden)
        try await saveSheetPicture(edit)
        XCTAssertEqual(try store.contents().logins.filter { $0.user == "ana@example.com" }.count, 1, "nothing kept")
        edit.user.stringValue = "kim@example.org"
        edit.password.stringValue = "reef-amber-4"
        edit.confirm()
        let edited = try XCTUnwrap(try store.contents().logins.first { $0.id == kim.id })
        XCTAssertEqual([edited.user, edited.password], ["kim@example.org", "reef-amber-4"])

        browser.confirmationHandler = { $0.kind == .deletePassword }
        try press("delete", for: try login("kim@example.org", in: pane), in: pane)
        XCTAssertEqual(browser.confirmationsAsked.last?.title, "Delete the password for “kim@example.org” on shop.example.org?")
        XCTAssertEqual(try store.contents().logins.map(\.user).sorted(), ["ana@example.com", "sam@example.com"])
        XCTAssertEqual(checks.count, 2, "one check opened them for all of it")

        pane.close()
        XCTAssertEqual(pane.shown, [])
        XCTAssertFalse(texts(in: pane).contains { $0.contains("harbor-blue-42") })
        try press("show", for: sam, in: pane)
        try await wait("a new check") { self.checks.count == 3 }
    }

    /// Five minutes after the last use, cut short here.
    func testThePasswordsCloseAgainAfterTheirTime() async throws {
        PasswordSettingsPane.openFor = .milliseconds(300)
        try save("sam@example.com", "harbor-blue-42", on: "https://accounts.example.com")
        let pane = try openPane()
        let sam = try login("sam@example.com", in: pane)
        try press("show", for: sam, in: pane)
        try await wait("the password to show") { pane.shown == [sam.id] }
        try await wait("the passwords to close") { !pane.isOpen && pane.shown.isEmpty }
        XCTAssertFalse(texts(in: pane).contains { $0.contains("harbor-blue-42") })
    }

    func testSearchAndTheNeverList() async throws {
        try save("sam@example.com", "harbor-blue-42", on: "https://accounts.example.com")
        try save("kim@example.com", "reef-amber-3", on: "https://shop.example.org")
        try store.setNever("example.net")
        try store.setNever("example.com")
        // A second profile, so the page shows its Profile menu.
        let other = ProfileID()
        try browser.tryPerform([.createProfile(id: other, name: "Work", firstSpaceID: SpaceID(), engine: .webkit)])
        profileIDs.insert(other.rawValue)
        let pane = try openPane()
        try await savePicture("never-and-profile", of: pane)

        for (words, users) in [("shop", ["kim@example.com"]), ("SAM", ["sam@example.com"]), ("nobody", [])] {
            pane.search.stringValue = words
            pane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pane.search))
            XCTAssertEqual(pane.found.map(\.user), users, words)
        }
        XCTAssertTrue(texts(in: pane).contains("No passwords match “nobody”."))

        XCTAssertFalse(pane.neverGroup.isHidden)
        let remove = try XCTUnwrap(find("settings.passwords.never.example.net", in: pane.view) as? NSControl)
        XCTAssertTrue(remove.sendAction(remove.action, to: remove.target))
        XCTAssertEqual(try store.contents().never, ["example.com"])
        let last = try XCTUnwrap(find("settings.passwords.never.example.com", in: pane.view) as? NSControl)
        XCTAssertTrue(last.sendAction(last.action, to: last.target))
        XCTAssertTrue(pane.neverGroup.isHidden)
        XCTAssertEqual(checks, [], "the list and the Never list open without a check")
    }

    /// Review finding: Settings keeps its pages after it closes, so reopening it within the five minutes showed the
    /// passwords with no check. The plan opens them "while Settings stays open", on one profile.
    func testClosingSettingsOrChangingItsProfileClosesThePasswords() async throws {
        try save("sam@example.com", "harbor-blue-42", on: "https://accounts.example.com")
        var pane = try openPane()
        try press("show", for: try login("sam@example.com", in: pane), in: pane)
        try await wait("the password to show") { pane.isOpen && !pane.shown.isEmpty }
        try XCTUnwrap(pane.view.window).close()
        pane = try openPane()
        XCTAssertFalse(pane.isOpen)
        XCTAssertEqual(pane.shown, [])
        XCTAssertFalse(texts(in: pane).contains { $0.contains("harbor-blue-42") })

        let other = ProfileID()
        try browser.tryPerform([.createProfile(id: other, name: "Work", firstSpaceID: SpaceID(), engine: .webkit)])
        profileIDs.insert(other.rawValue)
        try press("show", for: try login("sam@example.com", in: pane), in: pane)
        try await wait("the password to show") { pane.isOpen }
        pane.select(profile: other)
        XCTAssertFalse(pane.isOpen, "another profile's passwords ask again")
        XCTAssertEqual(checks.count, 2)
    }

    /// docs/macos.md: the passwords close when Settings closes or shows another profile, so a person check still waiting
    /// then opens nothing once it is answered.
    func testACheckAnsweredAfterSettingsClosedOrChangedProfileOpensNothing() async throws {
        try save("sam@example.com", "harbor-blue-42", on: "https://accounts.example.com")
        var answer: CheckedContinuation<Bool, Never>?
        PasswordSettingsPane.checkPerson = { _ in await withCheckedContinuation { answer = $0 } }
        // The pane's task resumes on the main queue before a task queued after the answer.
        func answerYes() async {
            answer?.resume(returning: true)
            answer = nil
            await Task { @MainActor in }.value
        }

        var pane = try openPane()
        try press("show", for: try login("sam@example.com", in: pane), in: pane)
        try await wait("the check to ask") { answer != nil }
        try XCTUnwrap(pane.view.window).close()
        await answerYes()
        pane = try openPane()
        XCTAssertFalse(pane.isOpen, "answered after Settings closed")
        XCTAssertEqual(pane.shown, [])

        let other = ProfileID()
        try browser.tryPerform([.createProfile(id: other, name: "Work", firstSpaceID: SpaceID(), engine: .webkit)])
        profileIDs.insert(other.rawValue)
        try press("show", for: try login("sam@example.com", in: pane), in: pane)
        try await wait("the check to ask") { answer != nil }
        pane.select(profile: other)
        await answerYes()
        XCTAssertFalse(pane.isOpen, "answered after Settings showed another profile")
        XCTAssertEqual(pane.shown, [])
    }

    /// Review finding: while macOS's password box was up for another profile's key, Settings kept the first profile's
    /// logins under the new profile's name, and Search said the passwords could not be read though nothing was refused.
    func testAProfileWhoseKeyWaitsShowsNoneOfAnothersPasswords() async throws {
        try save("sam@example.com", "harbor-blue-42", on: "https://accounts.example.com")
        try store.setNever("example.net")
        let other = ProfileID()
        try browser.tryPerform([.createProfile(id: other, name: "Work", firstSpaceID: SpaceID(), engine: .webkit)])
        profileIDs.insert(other.rawValue)
        try XCTUnwrap(browser.passwordStore(for: other)).save(user: "kim@example.com", password: "reef-amber-3",
                                                             for: XCTUnwrap(PasswordOrigin(text: "https://shop.example.org")))
        let pane = try openPane()
        XCTAssertEqual(pane.found.map(\.user), ["sam@example.com"])

        let keys = browser.passwordKeys
        defer { browser.passwordKeys = keys }
        let box = KeychainBox(allows: true)
        browser.passwordKeys = .waiting(on: box, for: keys)
        pane.select(profile: other)
        try await wait("the box up") { box.asked == 1 }
        let waitingNote = "Loon is waiting for your Mac’s password to read this profile’s passwords."
        for words in ["", "sam"] {
            pane.search.stringValue = words
            pane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pane.search))
            let shown = texts(in: pane)
            XCTAssertTrue(shown.contains(waitingNote), "searching “\(words)”: \(shown)")
            XCTAssertFalse(shown.contains { $0.contains("sam@example.com") || $0.contains("example.net") || $0.contains("can’t read") })
        }
        pane.search.stringValue = ""
        pane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: pane.search))
        box.answer()
        try await wait("the second profile's passwords") { pane.found.map(\.user) == ["kim@example.com"] }
        XCTAssertFalse(texts(in: pane).contains(waitingNote))
    }

    /// Review finding: Try Again drawn after a refusal that came while the page was open, as Deny in macOS's box now
    /// does, was left out of the Tab loop, though Tab reaches every control of every Settings page.
    func testTryAgainAfterADenyIsInTheTabLoop() async throws {
        try save("sam@example.com", "harbor-blue-42", on: "https://accounts.example.com")
        let keys = browser.passwordKeys
        defer { browser.passwordKeys = keys }
        let box = KeychainBox(allows: false)
        browser.passwordKeys = .waiting(on: box, for: keys)
        let pane = try openPane()
        try await wait("the box up") { box.asked == 1 }
        XCTAssertTrue(texts(in: pane).contains("Loon is waiting for your Mac’s password to read this profile’s passwords."))
        try await savePicture("waiting", of: pane)
        box.answer()
        try await wait("Try Again after the Deny") { self.find("settings.passwords.retry", in: pane.view) != nil }
        let retry = try XCTUnwrap(find("settings.passwords.retry", in: pane.view))
        var loop: [NSView] = [pane.search]
        while let next = loop.last?.nextKeyView, next !== pane.search, loop.count < 80 { loop.append(next) }
        XCTAssertTrue(loop.contains { $0 === retry }, "Tab from Search reaches Try Again: \(loop.map { $0.identifier?.rawValue ?? "\($0)" })")
    }

    /// Review finding: each letter typed in Search redrew the list and gave the keyboard to the window, so typing
    /// stopped after one letter. Keys go to the window as a person's do, while the waiting note is up and after the
    /// key is read.
    func testTypingInSearchKeepsTheKeyboard() async throws {
        try save("sam@example.com", "harbor-blue-42", on: "https://accounts.example.com")
        try save("kim@example.com", "reef-amber-3", on: "https://shop.example.org")
        let keys = browser.passwordKeys
        defer { browser.passwordKeys = keys }
        let box = KeychainBox(allows: true)
        browser.passwordKeys = .waiting(on: box, for: keys)
        let pane = try openPane()
        let settings = try XCTUnwrap(pane.view.window)
        try await wait("the box up") { box.asked == 1 }
        XCTAssertTrue(settings.makeFirstResponder(pane.search))
        func type(_ letter: String, keyCode: UInt16) throws {
            settings.sendEvent(try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: settings.windowNumber, context: nil,
                characters: letter, charactersIgnoringModifiers: letter, isARepeat: false, keyCode: keyCode)))
            assertSearchHasTheKeyboard(pane, after: letter)
        }
        try type("s", keyCode: 1)
        try type("a", keyCode: 0)
        XCTAssertTrue(texts(in: pane).contains("Loon is waiting for your Mac’s password to read this profile’s passwords."))
        box.answer()
        try await wait("the profile's passwords") { pane.found.map(\.user) == ["sam@example.com"] }
        assertSearchHasTheKeyboard(pane, after: "the key was read")
        try type("m", keyCode: 46)
        XCTAssertEqual(pane.search.stringValue, "sam")
        XCTAssertEqual(pane.found.map(\.user), ["sam@example.com"])
    }

    private func assertSearchHasTheKeyboard(_ pane: PasswordSettingsPane, after moment: String,
                                            file: StaticString = #filePath, line: UInt = #line) {
        let editor = pane.view.window?.firstResponder as? NSTextView
        XCTAssertTrue(editor?.isFieldEditor == true && editor?.delegate === pane.search,
                      "Search has the keyboard after \(moment): \(String(describing: pane.view.window?.firstResponder))",
                      file: file, line: line)
    }

    /// Review findings: a long name and a long password at Settings' narrowest each wrap on their own lines, whole, in
    /// one card painted once.
    func testAShownLongPasswordIsWholeAtTheNarrowestWidth() async throws {
        let name = "samantha.longname-for-testing-the-narrowest-settings@accounts.example.com"
        let password = "correct-horse-battery-staple-harbor-blue-42-tide-green-7-reef-amber-3-kim-sam-quay-lantern-9"
        try save(name, password, on: "https://accounts.example.com")
        let pane = try openPane()
        let window = try XCTUnwrap(pane.view.window)
        window.setContentSize(NSSize(width: window.contentMinSize.width, height: window.frame.height))
        let sam = try login(name, in: pane)
        try press("show", for: sam, in: pane)
        try await wait("the password to show") { pane.shown == [sam.id] }
        window.contentView?.layoutSubtreeIfNeeded()
        let card = try XCTUnwrap(find("settings.password.\(sam.id.uuidString)", in: pane.view) as? PasswordRow)
        let secret = try XCTUnwrap(card.secret), user = card.head.userLabel
        XCTAssertEqual(secret.stringValue, password)
        XCTAssertTrue(secret.isSelectable)
        XCTAssertEqual(user.stringValue, name)
        for label in [user, secret] {
            XCTAssertGreaterThan(label.frame.width, 0)
            // The height the whole text needs at the label's width, worked out from the text and its font alone.
            let needed = NSAttributedString(string: label.stringValue, attributes: [.font: try XCTUnwrap(label.font)])
                .boundingRect(with: NSSize(width: label.frame.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height
            XCTAssertGreaterThanOrEqual(label.frame.height + 1, needed, "every line of \(label.stringValue) shows")
            XCTAssertLessThanOrEqual(label.convert(label.bounds, to: card).maxX, card.bounds.maxX, "inside its card")
        }
        let userFrame = user.convert(user.bounds, to: nil), secretFrame = secret.convert(secret.bounds, to: nil)
        XCTAssertGreaterThanOrEqual(userFrame.minY - secretFrame.maxY, 6, "a clear gap above the password")
        XCTAssertLessThanOrEqual(card.convert(card.bounds, to: nil).maxX, window.contentLayoutRect.maxX, "and the card inside the window")

        // The card's fill beside the site and beside the password is one color: it is painted once.
        let picture = try XCTUnwrap(card.bitmapImageRepForCachingDisplay(in: card.bounds))
        card.cacheDisplay(in: card.bounds, to: picture)
        let scale = CGFloat(picture.pixelsWide) / card.bounds.width, x = Int((card.bounds.width - 6) * scale)
        let top = try XCTUnwrap(picture.shownColor(x: x, y: Int(20 * scale)))
        let bottom = try XCTUnwrap(picture.shownColor(x: x, y: Int((card.bounds.height - 20) * scale)))
        XCTAssertEqual(top.alphaComponent, bottom.alphaComponent, accuracy: 0.02, "\(top) beside the site, \(bottom) beside the password")
        XCTAssertEqual(top.redComponent, bottom.redComponent, accuracy: 0.02)
        try await savePicture("shown-long-\(Int(window.contentLayoutRect.width))", of: pane)
    }

    /// Review finding: when the passwords cannot be read, Settings says so once, with Try Again, instead of every page.
    /// Look 1: one list, A to Z by address, each row with its site's letter, whatever order they were saved in.
    func testTheListIsAToZWithALetterForEachSite() async throws {
        try save("sam@example.com", "harbor-blue-42", on: "https://www.ferrybank.example")
        try save("slee", "reef-amber-3", on: "https://github.example")
        try save("sam@example.com", "tide-green-7", on: "https://calendar.ostrich.example")
        try save("sam.work@example.com", "quay-lantern-9", on: "https://mail.harbor.example")
        try save("sam@example.com", "harbor-blue-5", on: "https://mail.harbor.example")
        let pane = try openPane()
        let card = try XCTUnwrap(find("settings.passwords.list", in: pane.view) as? PasswordRowsCard)
        XCTAssertEqual(card.rows.map { "\($0.head.siteLabel.stringValue) \($0.head.userLabel.stringValue)" }, [
            "calendar.ostrich.example sam@example.com", "github.example slee", "mail.harbor.example sam.work@example.com",
            "mail.harbor.example sam@example.com", "www.ferrybank.example sam@example.com",
        ], "one card, A to Z")
        XCTAssertEqual(card.rows.map(\.isOpen), [false, false, false, false, false])
        XCTAssertNil(find("settings.passwords.arc", in: pane.view).flatMap { $0 as? PasswordArcButton }, "no pill beside a list")
    }

    /// + Add saves a password by hand, by the same rule a sign-in is kept by, and asks for no one since it shows nothing.
    func testAddSavesAPasswordByHand() async throws {
        try save("sam@example.com", "harbor-blue-42", on: "https://accounts.example.com")
        let pane = try openPane()
        let settings = try XCTUnwrap(pane.view.window?.windowController as? SettingsWindowController)
        XCTAssertTrue(pane.addButton.isDescendant(of: settings.root), "+ Add is on the page's title line")
        XCTAssertFalse(pane.addButton.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(pane.addButton.sendAction(pane.addButton.action, to: pane.addButton.target))
        let add = try XCTUnwrap(pane.addPrompt)

        for (website, user, password, refusal) in [
            ("http://example.org", "kim", "reef-amber-3", "Enter a secure website, such as example.com."),
            ("", "kim", "reef-amber-3", "Enter a secure website, such as example.com."),
            ("shop.example.org", "kim", "", "Enter a password."),
            ("https://accounts.example.com/sign-in", "sam@example.com", "tide-green-7", "That account is already saved for this site."),
        ] {
            (add.website.stringValue, add.user.stringValue, add.password.stringValue) = (website, user, password)
            XCTAssertFalse(add.confirm(), website)
            XCTAssertEqual(add.problem.stringValue, refusal, website)
        }
        XCTAssertEqual(try store.contents().logins.count, 1, "nothing kept")
        try await saveSheetPicture(add.alert, "add")

        (add.website.stringValue, add.user.stringValue, add.password.stringValue) = (" shop.example.org/account?x=1 ", "kim", "reef-amber-3")
        XCTAssertTrue(add.confirm())
        let added = try XCTUnwrap(try store.contents().logins.first { $0.user == "kim" })
        XCTAssertEqual([added.origin, added.password], ["https://shop.example.org", "reef-amber-3"], "the origin alone, as a sign-in keeps it")
        XCTAssertEqual(pane.found.map(\.user), ["sam@example.com", "kim"], "listed A to Z at once")
        XCTAssertEqual(checks, [], "+ Add asks for no one")
    }

    func testAnEmptyListSaysHowAPasswordGetsHere() async throws {
        let pane = try openPane()
        let line = try XCTUnwrap(find("settings.passwords.empty", in: pane.view))
        XCTAssertEqual(line.accessibilityLabel(), "Sign in to a site, then Save.")
        XCTAssertTrue(texts(in: pane).contains("No passwords yet"))
        XCTAssertTrue(pane.search.isHidden, "nothing to search")
        XCTAssertFalse(pane.addButton.isHiddenOrHasHiddenAncestor, "+ Add stays")
        try await savePicture("empty", of: pane)
        try save("sam@example.com", "harbor-blue-42", on: "https://accounts.example.com")
        try await wait("the new password listed") { pane.found.count == 1 }
        XCTAssertFalse(pane.search.isHidden)
        XCTAssertNil(find("settings.passwords.empty", in: pane.view))
    }

    func testUnreadablePasswordsOfferTryAgain() async throws {
        try save("sam@example.com", "harbor-blue-42", on: "https://accounts.example.com")
        try browser.passwordKeys.delete(window.profileID.rawValue)
        let pane = try openPane()
        XCTAssertTrue(texts(in: pane).contains("Loon can’t read this profile’s passwords"))
        let retry = try XCTUnwrap(find("settings.passwords.retry", in: pane.view) as? NSControl)
        XCTAssertTrue(retry.sendAction(retry.action, to: retry.target))
        XCTAssertNotNil(find("settings.passwords.retry", in: pane.view), "still unreadable after Try Again")
        XCTAssertTrue(pane.addButton.isHidden, "nothing can be added where nothing can be read")
        try await savePicture("unreadable", of: pane)
    }

    // MARK: Helpers

    private var store: PasswordStore { browser.passwordStore(for: window.profileID)! }

    private func save(_ user: String, _ password: String, on origin: String) throws {
        try store.save(user: user, password: password, for: XCTUnwrap(PasswordOrigin(text: origin)))
    }

    private func openPane() throws -> PasswordSettingsPane {
        let settings = SettingsWindowController.show(for: browser, pane: .passwords, profile: window.profileID)
        XCTAssertEqual(settings.pane, .passwords)
        let pane = settings.passwords
        XCTAssertTrue(pane.view.window === settings.window)
        return pane
    }

    private func login(_ user: String, in pane: PasswordSettingsPane) throws -> SavedPassword {
        try XCTUnwrap(pane.found.first { $0.user == user })
    }

    /// Opens `login`'s row, as a click on it does.
    private func open(_ login: SavedPassword, in pane: PasswordSettingsPane, file: StaticString = #filePath, line: UInt = #line) throws {
        let id = "settings.password.open.\(login.id.uuidString)"
        let head = try XCTUnwrap(find(id, in: pane.view) as? NSControl, id, file: file, line: line)
        XCTAssertTrue(head.sendAction(head.action, to: head.target), file: file, line: line)
        XCTAssertTrue(pane.opened.contains(login.id), file: file, line: line)
    }

    /// Presses `action` on `login`'s row, opening it first where it is closed, as a person must.
    private func press(_ action: String, for login: SavedPassword, in pane: PasswordSettingsPane,
                       file: StaticString = #filePath, line: UInt = #line) throws {
        if !pane.opened.contains(login.id) { try open(login, in: pane, file: file, line: line) }
        let id = "settings.password.\(action).\(login.id.uuidString)"
        let button = try XCTUnwrap(find(id, in: pane.view) as? NSControl, id, file: file, line: line)
        XCTAssertTrue(button.sendAction(button.action, to: button.target), file: file, line: line)
    }

    /// Whether `pill` is wide enough for its words in 12-point semibold and its 11-point glyph, with 10 points either side
    /// and 4 between, the room a pill draws them in.
    private func assertWordsWhole(_ words: String, symbol: String, in pill: NSView, file: StaticString = #filePath, line: UInt = #line) {
        let text = (words as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width
        let glyph = Theme.symbol(symbol, words, pointSize: 11, weight: .semibold)?.size.width ?? 0
        XCTAssertGreaterThanOrEqual(pill.frame.width, text + glyph + 4 + 20, "\(words) shows whole", file: file, line: line)
    }

    private func find(_ identifier: String, in view: NSView) -> NSView? {
        if view.identifier?.rawValue == identifier { return view }
        return view.subviews.lazy.compactMap { self.find(identifier, in: $0) }.first
    }

    private func texts(in pane: PasswordSettingsPane) -> [String] {
        func all(_ view: NSView) -> [String] {
            ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(all)
        }
        return all(pane.view)
    }

    private func savePicture(_ name: String, of pane: PasswordSettingsPane) async throws {
        let window = try XCTUnwrap(pane.view.window)
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            window.appearance = NSAppearance(named: appearance)
            window.contentView?.layoutSubtreeIfNeeded()
            try saveViewScreenshot("settings-passwords-\(name)-\(suffix)", view: try XCTUnwrap(window.contentView))
        }
        window.appearance = nil
    }

    /// The Edit sheet, laid out as macOS shows it, in light and dark.
    private func saveSheetPicture(_ edit: PasswordEditPrompt) async throws {
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            edit.alert.window.appearance = NSAppearance(named: appearance)
            edit.alert.layout()
            try saveViewScreenshot("settings-passwords-edit-\(suffix)", view: try XCTUnwrap(edit.alert.window.contentView), withFrame: false)
        }
    }

    private func saveSheetPicture(_ alert: NSAlert, _ name: String) async throws {
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            alert.window.appearance = NSAppearance(named: appearance)
            alert.layout()
            try saveViewScreenshot("settings-passwords-\(name)-\(suffix)", view: try XCTUnwrap(alert.window.contentView), withFrame: false)
        }
    }
}
