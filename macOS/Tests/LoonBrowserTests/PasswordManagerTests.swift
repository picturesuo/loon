// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Loon's own passwords in a page, on WebKit here and on Chromium in `ChromiumPasswordManagerTests`.
/// Intent: "Can we have a built-in password manager like the way that ARK had it back in the day?", with the approved
/// plan's answers: fill as the page loads on the saved origin, ask Save, Not Now or Never after a sign-in, and never
/// hand a password to a page off its site. `PasswordSiteRuleTests` owns the rule across every kind of address.
///
/// The site is served on `localhost`, the one http address a password may reach, and the same server answers on
/// 127.0.0.1, an address none may. Every name and password here is made up.
class PasswordManagerTests: ShellTestCase {
    class var engine: BrowserEngine { .webkit }
    private var site: FixtureServer!
    /// Other servers of the same site, stopped with it.
    private var servers: [FixtureServer] = []
    private let original = (fetch: PasskeyOffer.fetch, hasTouchID: PasskeyOffer.hasTouchID, handled: PagePasswords.handled)
    /// What Loon finished doing with each report of the page's documents, in order.
    private var reports: [(kind: String, origin: String?, isMain: Bool)] = []

    override func setUp() async throws {
        try await super.setUp()
        site = try FixtureServer(routes: Self.routes)
        PasskeyOffer.settle = .milliseconds(200)
        // No Touch ID offer here but in the test of the two together, and never a request to a real address.
        PasskeyOffer.fetch = { _ in nil }
        PagePasswords.handled = { [unowned self] kind, frame in reports.append((kind, frame.origin?.displayName, frame.isMain)) }
        if Self.engine == .chromium {
            ChromiumShutdown.registerOnce()
            let runtime = try XCTUnwrap(ProcessInfo.processInfo.environment["LOON_CHROMIUM_RUNTIME"], "run through scripts/test.sh")
            ChromiumEngine.runtimeFolder = URL(filePath: runtime, directoryHint: .isDirectory)
            let id = try XCTUnwrap(window.createProfile(engine: .chromium))
            profileIDs.insert(id.rawValue)
            window.newTab()
        }
    }

    override func tearDown() async throws {
        guard let site else { return }
        site.release("slow")
        site.stop()
        servers.forEach { $0.stop() }
        try await super.tearDown()
        PasskeyOffer.settle = .seconds(1.5)
        PasskeyOffer.seen = .seconds(3)
        (PasskeyOffer.fetch, PasskeyOffer.hasTouchID, PagePasswords.handled) = original
    }

    func testASignInIsSavedOnTheNextPage() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(tab.engine, Self.engine)
        try await visit("/enter", "Sign in", in: tab)
        try await signIn(as: "sam@example.com", "wrong", leadingTo: "Try again", in: tab)
        try await expectNoPrompt(in: tab, "the sign-in page is still asking")
        try await signIn(as: "sam@example.com", "harbor-blue-42", leadingTo: "Enter the code", in: tab, codeStep: true)
        try await expectNoPrompt(in: tab, "a code step")
        try await visit("/enter", "Sign in", in: tab)
        try await signIn(as: "sam@example.com", "harbor-blue-42", leadingTo: "Harbor", in: tab)

        try await wait("the question") { !tab.prompts.isEmpty }
        let prompt = try XCTUnwrap(tab.prompts.first), bar = window.content.promptBar
        XCTAssertEqual(prompt.kind, .passwordSave(account: "sam@example.com", update: false))
        XCTAssertEqual(prompt.title, "http://localhost:\(site.port): Save the password for sam@example.com?",
                       "the site once, in the header, and the account in the sentence")
        // The look the captain picked on the password look card, Look 1 Calm card: "the title says Save password?, with
        // the site under it. A box shows the user name and dots. Never is a plain word, and Save is solid blue."
        XCTAssertEqual([bar.siteLabel.stringValue, bar.embeddedLabel.stringValue], ["Save password?", "http://localhost:\(site.port)"])
        XCTAssertFalse(bar.embeddedLabel.isHidden)
        XCTAssertTrue(bar.messageLabel.isHiddenOrHasHiddenAncestor, "the question is asked once, in the title")
        XCTAssertFalse(bar.accountBox.isHidden)
        XCTAssertEqual(bar.accountBox.userLabel.stringValue, "sam@example.com")
        XCTAssertEqual(bar.accountBox.dotsLabel.stringValue, "••••••••••••", "twelve dots, whatever the password's length")
        XCTAssertEqual([bar.neverButton.title, bar.secondaryButton.title, bar.primaryButton.title], ["Never", "Not Now", "Save"])
        XCTAssertEqual([bar.neverButton.look, bar.secondaryButton.look, bar.primaryButton.look], [.plain, .quiet, .solid])
        XCTAssertEqual(bar.neverButton.accessibilityLabel(), "Never for This Site", "VoiceOver still says what Never does")
        XCTAssertEqual(bar.primaryButton.keyEquivalent, "", "and Return still presses none")
        XCTAssertFalse(bar.neverButton.isHidden)
        try await savePrompt("save")
        try assertSaveIsBlue(bar)
        XCTAssertEqual(try store.contents().logins, [], "nothing is kept before Save")

        bar.primaryButton.performClick(nil)
        XCTAssertTrue(tab.prompts.isEmpty)
        let saved = try store.contents().logins
        XCTAssertEqual(saved.map(\.origin), [origin])
        XCTAssertEqual(saved.map(\.user), ["sam@example.com"])
        XCTAssertEqual(saved.map(\.password), ["harbor-blue-42"], "the password that went through, not the wrong one")
    }

    func testNotNowAsksAgainAndNeverStopsAsking() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try await visit("/enter", "Sign in", in: tab)
        try await signIn(as: "sam@example.com", "harbor-blue-42", leadingTo: "Harbor", in: tab)
        try await wait("the question") { !tab.prompts.isEmpty }
        window.content.promptBar.secondaryButton.performClick(nil)
        XCTAssertEqual(try store.contents().logins, [])

        try await visit("/enter", "Sign in", in: tab)
        try await signIn(as: "sam@example.com", "harbor-blue-42", leadingTo: "Harbor", in: tab)
        try await wait("the question again after Not Now") { !tab.prompts.isEmpty }
        window.content.promptBar.neverButton.performClick(nil)
        XCTAssertTrue(tab.prompts.isEmpty)
        XCTAssertEqual(try store.contents().never, ["localhost"])
        XCTAssertEqual(try store.contents().logins, [])

        try await visit("/enter", "Sign in", in: tab)
        try await signIn(as: "sam@example.com", "harbor-blue-42", leadingTo: "Harbor", in: tab)
        try await wait("the sign-in to be let go") { !tab.passwords.holdsOffer }
        XCTAssertTrue(tab.prompts.isEmpty, "never for this site")
    }

    func testANewPasswordForASavedNameAsksToUpdate() async throws {
        try save("sam@example.com", "harbor-blue-42")
        let tab = try XCTUnwrap(window.selectedTab)
        try await visit("/enter", "Sign in", in: tab)
        try await waitForFill(["sam@example.com", "harbor-blue-42"], in: tab)
        try await signIn(as: nil, "harbor-blue-42", leadingTo: "Harbor", in: tab, replacing: true)
        try await wait("the same password to be let go") { !tab.passwords.holdsOffer }
        XCTAssertTrue(tab.prompts.isEmpty, "the saved password went through as it was")

        try await visit("/enter", "Sign in", in: tab)
        try await waitForFill(["sam@example.com", "harbor-blue-42"], in: tab)
        try await signIn(as: nil, "tide-green-7", leadingTo: "Harbor", in: tab, replacing: true)
        try await wait("the question") { !tab.prompts.isEmpty }
        XCTAssertEqual(tab.prompts.first?.kind, .passwordSave(account: "sam@example.com", update: true))
        XCTAssertEqual(window.content.promptBar.primaryButton.title, "Update")
        XCTAssertEqual(window.content.promptBar.siteLabel.stringValue, "Update password?")
        try await savePrompt("update")
        window.content.promptBar.primaryButton.performClick(nil)
        XCTAssertEqual(try store.contents().logins.map(\.password), ["tide-green-7"], "one login, its password replaced")
    }

    func testTheSavedOriginFillsAsItLoads() async throws {
        try save("sam@example.com", "harbor-blue-42")
        let tab = try XCTUnwrap(window.selectedTab)
        try await visit("/enter", "Sign in", in: tab)
        try await waitForFill(["sam@example.com", "harbor-blue-42"], in: tab)
        XCTAssertNil(tab.passwords.list, "no click was needed")
        let page = try await pageScript("return window.heard", in: tab) as? [String]
        XCTAssertEqual(page, ["input user", "change user", "input password", "change password"],
                       "the page heard the fill as it hears typing, so its own checks see it")
    }

    /// A page on another origin of the same site, and every page's own script, learn nothing until the person picks
    /// the login in Loon's own list under the field.
    func testAnotherOriginOfTheSiteFillsOnlyAfterThePick() async throws {
        try save("sam@example.com", "harbor-blue-42")
        let tab = try await openOtherOrigin("/enter", "Sign in")

        try await clickElement("user", in: tab)
        let list = try await waitForList(in: tab)
        XCTAssertEqual(list.rows.map(\.user), ["sam@example.com"])
        let saved = try XCTUnwrap(PasswordOrigin(text: origin)).shown
        XCTAssertEqual(list.rows.first?.site, saved, "it names the origin it was saved on, which is not the page's")
        XCTAssertFalse(list.rows.first?.date.isEmpty ?? true, "and the date it was saved")
        XCTAssertNotNil(find("passwords.list.settings", in: list), "with Passwords… at its foot")
        try await saveListPicture("other")
        try await press(.escape, in: tab)
        try await wait("the list to close") { tab.passwords.list == nil }
        try await expectEmptyFields(in: tab, "a list closed with no pick fills nothing")

        // Review finding: VoiceOver could not choose an account. Its press on a row picks it as a click does.
        try await clickElement("password", in: tab)
        let shown = try await waitForList(in: tab)
        let row = try XCTUnwrap(find("passwords.list.row.0", in: shown))
        XCTAssertEqual(row.accessibilityRole(), .button)
        XCTAssertTrue(row.accessibilityPerformPress())
        try await waitForFill(["sam@example.com", "harbor-blue-42"], in: tab)
        XCTAssertNil(tab.passwords.list)

        _ = try await pageScript("for (const id of ['user', 'password']) document.getElementById(id).value = ''; return true", in: tab)
        try await clickElement("password", in: tab)
        try clickRow(0, of: try await waitForList(in: tab))
        try await waitForFill(["sam@example.com", "harbor-blue-42"], in: tab)
        XCTAssertNil(tab.passwords.list)
    }

    /// Look 1, Calm card, as the captain picked it on the password look card: "key rows with the date on the right and a
    /// soft highlight". On the address the passwords were saved on, the rows do not repeat it.
    func testTheListOnTheSavedOriginShowsEachNameWithItsDate() async throws {
        try save("sam.work@example.com", "quay-lantern-9")
        try save("sam@example.com", "harbor-blue-42")
        let tab = try XCTUnwrap(window.selectedTab)
        try await visit("/enter", "Sign in", in: tab)
        try await settle(tab)
        try await clickElement("user", in: tab)
        let list = try await waitForList(in: tab)
        // Both are saved in the same instant, so which comes first is the store's tie and not checked here.
        XCTAssertEqual(list.rows.map(\.user).sorted(), ["sam.work@example.com", "sam@example.com"])
        XCTAssertEqual(list.rows.map(\.site), [nil, nil], "the page's own address is not repeated on each row")
        let today = Date().formatted(.dateTime.month(.abbreviated).day())
        XCTAssertEqual(list.rows.map(\.date), [today, today])
        let row = try XCTUnwrap(find("passwords.list.row.0", in: list) as? PasswordList.RowView)
        XCTAssertEqual(row.dateLabel?.stringValue, today)
        XCTAssertEqual(row.accessibilityLabel(), "\(list.rows[0].user), saved \(today)")
        try await press(.down, in: tab)
        try await wait("the first row chosen") { list.chosen == 0 }
        list.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(row.dateLabel.map { $0.convert($0.bounds, to: row).maxX } ?? 0, row.bounds.maxX - 12,
                             "the date sits at the trailing edge")
        try await saveListPicture("own")
    }

    /// Review finding: the list took the keyboard, so a password typed right after Tab went to it. Loon's list leaves
    /// typing in the field and closes; ↓ and Return pick from it without sending the form.
    func testTheListLeavesTypingInTheField() async throws {
        try save("sam@example.com", "harbor-blue-42")
        let tab = try await openOtherOrigin("/enter", "Sign in")
        try await clickElement("user", in: tab)
        _ = try await waitForList(in: tab)
        try await type("kim@example.com", in: tab)
        try await wait("the list to close as the person types") { tab.passwords.list == nil }

        let picks = reports.filter { $0.kind == "pick" }.count
        try await press(.tab, in: tab)
        try await wait("the list under the password field") { self.reports.filter { $0.kind == "pick" }.count == picks + 1 }
        XCTAssertNotNil(tab.passwords.list, "Tab into a sign-in field opens it")
        try await type("reef", in: tab)
        try await waitForFill(["kim@example.com", "reef"], in: tab)
        XCTAssertNil(tab.passwords.list)

        try await press(.down, in: tab)
        let list = try await waitForList(in: tab)
        XCTAssertNil(list.chosen, "↓ opens it with no row chosen")
        let before = tab.committedNavigationCount
        try await press(.down, in: tab)
        try await wait("the first row chosen") { list.chosen == 0 }
        try await settle(tab)
        try await press(.enter, in: tab)
        try await waitForFill(["sam@example.com", "harbor-blue-42"], in: tab)
        XCTAssertEqual(tab.committedNavigationCount, before, "Return picked the row and sent no form")
        XCTAssertEqual(tab.title, "Sign in")

        // Review finding: ↓ goes on past the accounts to Passwords…, chosen as VoiceOver hears it, and Return opens it.
        let real = tab.context.showPasswords
        defer { tab.context.showPasswords = real }
        var opened = 0
        tab.context.showPasswords = { opened += 1 }
        try await press(.down, in: tab)
        let again = try await waitForList(in: tab)
        for _ in 0...again.rows.count { try await press(.down, in: tab) }
        try await wait("Passwords… chosen") { again.chosen == again.rows.count }
        XCTAssertEqual(find("passwords.list.settings", in: again)?.isAccessibilitySelected(), true)
        XCTAssertEqual(find("passwords.list.row.0", in: again)?.isAccessibilitySelected(), false)
        try await settle(tab)
        try await press(.enter, in: tab)
        try await wait("Passwords… to open") { opened == 1 }
        XCTAssertNil(tab.passwords.list)
        XCTAssertEqual(tab.committedNavigationCount, before)
    }

    /// Review finding: the list opened on any field of a form with a sign-in in it, such as a first name.
    func testTheListOpensOnlyOnTheSignInFields() async throws {
        try save("sam@example.com", "harbor-blue-42")
        let tab = try await openOtherOrigin("/sign-up", "Join")
        try await clickElement("first", in: tab)
        try await clickElement("user", in: tab)
        _ = try await waitForList(in: tab)
        XCTAssertEqual(reports.filter { $0.kind == "pick" }.count, 1, "the first name asked for no list")
    }

    /// Review findings: filling as the page loads wrote over the page's own values, and blanked a name field for a
    /// login saved with no name.
    func testFillingAsItLoadsLeavesThePagesOwnValues() async throws {
        try save("sam@example.com", "harbor-blue-42")
        let tab = try XCTUnwrap(window.selectedTab)
        try await visit("/prefilled", "Sign in", in: tab)
        try await wait("the page's fields to be handled") { self.reports.contains { $0.kind == "fields" } }
        try await settle(tab)
        let shown = try await fields(in: tab)
        XCTAssertEqual(shown, ["", "page-own-secret"], "a sign-in holding the page's own password is left as it is")
        let heard = try await pageScript("return window.heard", in: tab) as? [String]
        XCTAssertEqual(heard, [])

        // Saved a minute later, so it is the newest: the file keeps whole seconds.
        try store.save(user: "", password: "tide-green-7", for: XCTUnwrap(PasswordOrigin(text: origin)), now: Date() + 60)
        reports = []
        try await visit("/enter", "Sign in", in: tab)
        try await waitForFill(["", "tide-green-7"], in: tab)
        let heardThen = try await pageScript("return window.heard", in: tab) as? [String]
        XCTAssertEqual(heardThen, ["input password", "change password"], "the newest login, with no name, left the name field alone")
    }

    /// A sign-in that asks for the name, then shows the password field in the same document: saved as one login,
    /// and filled step by step as it loads.
    func testANameThenPasswordInOneDocumentIsSavedAndFilled() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try await visit("/two-step", "Sign in", in: tab)
        _ = try await pageScript("""
            const user = document.getElementById('user');
            user.focus();
            document.execCommand('insertText', false, 'sam@example.com');
            return 1;
            """, in: tab)
        try await clickElement("next", in: tab)
        try await waitAsync("the password step") { (try? await self.pageScript("return document.getElementById('user').hidden", in: tab)) as? Bool == true }
        let before = tab.committedNavigationCount
        _ = try await pageScript("""
            const password = document.getElementById('password');
            password.focus();
            document.execCommand('insertText', false, 'harbor-blue-42');
            setTimeout(() => document.querySelector('form').requestSubmit());
            return 1;
            """, in: tab)
        try await wait("Harbor") { tab.committedNavigationCount > before && tab.title == "Harbor" && !tab.isLoading }
        try await wait("the question") { !tab.prompts.isEmpty }
        XCTAssertEqual(tab.prompts.first?.kind, .passwordSave(account: "sam@example.com", update: false))
        window.content.promptBar.primaryButton.performClick(nil)
        XCTAssertEqual(try store.contents().logins.map { [$0.user, $0.password] }, [["sam@example.com", "harbor-blue-42"]])

        try await visit("/two-step", "Sign in", in: tab)
        try await waitForFill(["sam@example.com", ""], in: tab)
        try await clickElement("next", in: tab)
        try await waitForFill(["sam@example.com", "harbor-blue-42"], in: tab)
    }

    /// Review finding: a sign-in shown after the page loaded, in a shadow tree inside an added element or in a dialog
    /// that opens, was never looked for, so it stayed empty though Loon fills sign-ins as the page loads.
    func testASignInShownAfterTheLoadIsFilled() async throws {
        try save("sam@example.com", "harbor-blue-42")
        let tab = try XCTUnwrap(window.selectedTab)
        for (show, which) in [("addShadow", "shadow"), ("openDialog", "dialog")] {
            try await visit("/late", "Account", in: tab)
            _ = try await pageScript("window[show](); return 1", in: tab, arguments: ["show": show])
            try await waitAsync("the \(which) sign-in filled") {
                (try? await self.pageScript("return window.values(which)", in: tab, arguments: ["which": which])) as? [String]
                    == ["sam@example.com", "harbor-blue-42"]
            }
        }
    }

    /// In Chromium a frame of another process can load at 0x0, with no field shown, and get its size only after its
    /// load, with no change to its document (seen in the cross-site frame test: 0x0 with no field through its load,
    /// then 400x300 with two). A frame shown after it loaded is the same case on demand: it fills once shown.
    func testAFrameShownAfterItLoadedIsFilled() async throws {
        try save("sam@example.com", "harbor-blue-42")
        let tab = try XCTUnwrap(window.selectedTab)
        try await visit("/framed-hidden", "Framed", in: tab)
        var state: String?
        for _ in 0..<100 where state?.hasPrefix("complete") != true {
            state = try? await pageScript("return await window.frameFields('state')", in: tab) as? String
            if state?.hasPrefix("complete") != true { try await Task.sleep(for: .milliseconds(100)) }
        }
        // WebKit gives a hidden frame's fields a box, and fills them at load; Chromium shows none until the frame is.
        let expected = Self.engine == .webkit ? "complete, 2 fields" : "complete, 0 fields"
        XCTAssertTrue(state?.hasPrefix(expected) == true, "the hidden frame loaded: \(state ?? "silent")")
        _ = try await pageScript("document.querySelector('iframe').style.display = ''; return 1", in: tab)
        try await waitAsync("the frame filled once shown") { await self.frameFields(in: tab) == ["sam@example.com", "harbor-blue-42"] }
    }

    /// Review finding: after each Loon update macOS asks for the Mac's password before it gives Loon the key, and the
    /// read that waits on that box held every window. It now waits off the main thread, once for all a page's frames.
    func testTheKeyIsReadOnceOffTheMainThread() async throws {
        try save("sam@example.com", "harbor-blue-42")
        let store = try XCTUnwrap(window.selectedTab?.context.passwords)
        defer { window.selectedTab?.context.passwords = store }
        for allows in [true, false] {
            // A Keychain whose box is still up until the test answers it.
            let box = KeychainBox(allows: allows)
            let waiting = PasswordStore(folder: store.folder, profile: store.profile, keys: .waiting(on: box, for: store.keys))
            let tab = try XCTUnwrap(window.selectedTab)
            tab.context.passwords = waiting
            reports.removeAll()
            try await visit("/twice", "Sign in twice", in: tab)
            try await wait("the box up") { box.asked == 1 }

            let other = try XCTUnwrap(window.newTab())
            try await visit("/home", "Harbor", in: other)
            window.select(node: tab.nodeID)
            XCTAssertTrue(reports.filter { $0.kind == "fields" }.isEmpty, "nothing filled while the box is up")

            box.answer()
            if allows {
                try await waitForFill(["sam@example.com", "harbor-blue-42"], in: tab)
            } else {
                try await wait("both documents' reports taken again") { self.reports.filter { $0.kind == "fields" }.count == 2 }
                try await expectEmptyFields(in: tab, "a key refused fills nothing")
                XCTAssertTrue(tab.prompts.isEmpty)
            }
            try await wait("both documents' reports taken again") { self.reports.filter { $0.kind == "fields" }.count == 2 }
            XCTAssertEqual(box.asked, 1, "the page and its frame asked macOS once")
            window.close(other)
        }
    }

    /// Review finding: a click in a sign-in field while macOS's box was up opened the first site's list over the page
    /// the tab had gone to by the time it was answered. A report waits only for the page that sent it.
    func testAClickWhileTheBoxIsUpOpensNoListOnTheNextPage() async throws {
        try save("sam@example.com", "harbor-blue-42")
        let store = try XCTUnwrap(window.selectedTab?.context.passwords)
        defer { window.selectedTab?.context.passwords = store }
        let tab = try await openOtherOrigin("/enter", "Sign in")
        for leaves in [false, true] {
            let box = KeychainBox(allows: true)
            tab.context.passwords = PasswordStore(folder: store.folder, profile: store.profile, keys: .waiting(on: box, for: store.keys))
            let picks = reports.filter { $0.kind == "pick" }.count
            try await clickElement("user", in: tab)
            try await wait("the box up") { box.asked == 1 }
            if leaves { try await visit("/home", "Harbor", in: tab) }
            box.answer()
            try await wait("the click taken, or dropped") { self.reports.filter { $0.kind == "pick" }.count == picks + 1 }
            if leaves {
                XCTAssertNil(tab.passwords.list, "no list for a page the tab left")
            } else {
                _ = try await waitForList(in: tab)
                try await press(.escape, in: tab)
                try await wait("the list to close") { tab.passwords.list == nil }
            }
        }
    }

    /// Review finding: a password sent with no name field, as a remembered account's step sends it, was asked about
    /// as a new nameless login. It belongs to the origin's one login; with several, it is a new one.
    func testAPasswordWithNoNameBelongsToTheOriginsOneLogin() async throws {
        try save("sam@example.com", "harbor-blue-42")
        let tab = try XCTUnwrap(window.selectedTab)
        try await visit("/password-only", "Password", in: tab)
        try await waitForFill(["harbor-blue-42"], in: tab, ids: ["password"])
        try await signIn(as: nil, "harbor-blue-42", leadingTo: "Harbor", in: tab, replacing: true)
        try await expectNoPrompt(in: tab, "the saved password went through as it was")

        try await visit("/password-only", "Password", in: tab)
        try await signIn(as: nil, "tide-green-7", leadingTo: "Harbor", in: tab, replacing: true)
        try await wait("the question") { !tab.prompts.isEmpty }
        XCTAssertEqual(tab.prompts.first?.kind, .passwordSave(account: "sam@example.com", update: true))
        window.content.promptBar.primaryButton.performClick(nil)
        XCTAssertEqual(try store.contents().logins.map { [$0.user, $0.password] }, [["sam@example.com", "tide-green-7"]])

        try save("kim@example.com", "reef-amber-3")
        try await visit("/password-only", "Password", in: tab)
        try await signIn(as: nil, "reef-amber-9", leadingTo: "Harbor", in: tab, replacing: true)
        try await wait("the question") { !tab.prompts.isEmpty }
        XCTAssertEqual(tab.prompts.first?.kind, .passwordSave(account: "", update: false), "with two logins, it is nobody's in particular")
        window.content.promptBar.secondaryButton.performClick(nil)
    }

    func testNoPasswordGoesToAnIPAddressOrACrossSiteFrame() async throws {
        try save("sam@example.com", "harbor-blue-42")
        let tab = try XCTUnwrap(window.selectedTab)

        // The saved origin in a frame of its own site fills, which shows the frames below are refused for their top.
        try await visit("/framed", "Framed", in: tab)
        try await waitAsync("the frame filled") { await self.frameFields(in: tab) == ["sam@example.com", "harbor-blue-42"] }

        let ip = "http://127.0.0.1:\(site.port)"
        reports = []
        try await visit(address: "\(ip)/framed", "Framed", in: tab)
        do {
            try await wait("the frame's fields to be heard") { self.reports.contains { $0.kind == "fields" && !$0.isMain } }
        } catch {
            // Whether the frame's document had its fields laid out, which its script looks again for at load, or Loon
            // lost what the script sent.
            let state = try? await pageScript("return await window.frameFields('state')", in: tab)
            XCTFail("the frame was \(state.map { "\($0)" } ?? "silent") and Loon heard \(reports)")
            throw error
        }
        var framed: [String]?
        try await waitAsync("the frame to answer") {
            framed = await self.frameFields(in: tab)
            return framed != nil
        }
        XCTAssertEqual(framed, ["", ""], "the saved origin framed by a page of another site")

        reports = []
        try await visit(address: "\(ip)/enter", "Sign in", in: tab)
        try await wait("the page's fields to be heard") { self.reports.contains { $0.kind == "fields" } }
        try await clickElement("password", in: tab)
        try await wait("the pick to be handled") { self.reports.contains { $0.kind == "pick" } }
        XCTAssertNil(tab.passwords.list, "no list on an IP address")
        try await expectEmptyFields(in: tab, "an IP address")

        try await signIn(as: "sam@example.com", "harbor-blue-42", leadingTo: "Harbor", in: tab)
        XCTAssertTrue(reports.contains { $0.kind == "sent" })
        XCTAssertFalse(tab.passwords.holdsOffer, "a sign-in on an IP address is never kept to ask about")
        XCTAssertTrue(tab.prompts.isEmpty)
    }

    /// Review finding: a frame's top page was read from the address the engine shows, which can be a navigation still
    /// on its way. A page of another site that starts one toward the saved site around a frame of it gets nothing.
    func testAFrameIsJudgedByTheCommittedTopPage() async throws {
        // Seen in this test's own run: Chromium's address stays the committed page's until the next one commits.
        try XCTSkipIf(Self.engine == .chromium, "Chromium shows no address of a navigation still on its way")
        try save("sam@example.com", "harbor-blue-42")
        let tab = try XCTUnwrap(window.selectedTab)
        window.select(node: tab.nodeID)
        try typeAddress("http://127.0.0.1:\(site.port)/borrow")
        try await wait("the frame's second document to be heard") { self.reports.filter { $0.kind == "fields" && !$0.isMain }.count == 2 }
        XCTAssertEqual(tab.committedURL?.host(), "127.0.0.1")
        XCTAssertEqual(tab.engineURL?.host(), "localhost", "the engine shows the navigation still on its way")
        var framed: [String]?
        try await waitAsync("the frame to answer") {
            framed = await self.frameFields(in: tab)
            return framed != nil
        }
        XCTAssertEqual(framed, ["", ""])
        site.release("slow")
    }

    func testAPrivateWindowFillsAndNeverSaves() async throws {
        try XCTSkipIf(Self.engine == .chromium, "private windows run on WebKit")
        try save("sam@example.com", "harbor-blue-42")
        let target = try XCTUnwrap(browser.openPrivateWindow(extensionsOf: window.profileID))
        defer { target.window?.performClose(nil) }
        let tab = try XCTUnwrap(target.newTab(url: URL(string: "\(origin)/enter")))
        try await waitForLoad(tab, title: "Sign in")
        try await waitForFill(["sam@example.com", "harbor-blue-42"], in: tab)

        try await signIn(as: "kim@example.com", "reef-amber-3", leadingTo: "Harbor", in: tab, replacing: true)
        XCTAssertTrue(reports.contains { $0.kind == "sent" })
        XCTAssertFalse(tab.passwords.holdsOffer, "a private window keeps no sign-in to ask about")
        XCTAssertTrue(tab.prompts.isEmpty)
        XCTAssertEqual(try store.contents().logins.map(\.user), ["sam@example.com"])
    }

    /// One question at a time after a sign-in: the Touch ID offer waits for the password's.
    func testTheTouchIDOfferWaitsForThePasswordPrompt() async throws {
        try XCTSkipUnless(PasskeyKey.isAvailable, "this Mac has no Secure Enclave")
        PasskeyOffer.hasTouchID = { true }
        PasskeyOffer.fetch = { _ in Data(#"{"enroll": "https://localhost/account/passkeys"}"#.utf8) }
        let tab = try XCTUnwrap(window.selectedTab)
        try await visit("/enter", "Sign in", in: tab)
        try await signIn(as: "sam@example.com", "harbor-blue-42", leadingTo: "Harbor", in: tab)
        try await wait("the question") { !tab.prompts.isEmpty }
        try await wait("the Touch ID look to end") { tab.passkeyOffer.look == nil }
        XCTAssertEqual(tab.prompts.map(\.kind), [.passwordSave(account: "sam@example.com", update: false)])

        window.content.promptBar.primaryButton.performClick(nil)
        try await wait("the Touch ID offer") { tab.prompts.first?.kind == .passkeyOffer }
        XCTAssertEqual(tab.prompts.count, 1)
        XCTAssertEqual(try store.contents().logins.count, 1)
    }

    func testClearingKeepsPasswordsAndDeletingTheProfileRemovesThem() async throws {
        let id = ProfileID(), space = SpaceID()
        try browser.tryPerform([.createProfile(id: id, name: "Deleted", firstSpaceID: space, engine: Self.engine)])
        profileIDs.insert(id.rawValue)
        let deleted = try XCTUnwrap(browser.passwordStore(for: id))
        try deleted.save(user: "sam@example.com", password: "harbor-blue-42", for: XCTUnwrap(PasswordOrigin(text: origin)))
        try save("kim@example.com", "reef-amber-3")

        try await browser.clearBrowsingData(Set(ClearBrowsingDataPrompt.Item.allCases), from: .all, in: id)
        XCTAssertEqual(try deleted.contents().logins.map(\.user), ["sam@example.com"], "Clear Browsing Data keeps passwords")
        XCTAssertNotNil(try browser.passwordKeys.key(id.rawValue, false))

        browser.confirmationHandler = { $0.kind == .deleteProfile }
        window.deleteProfile(id)
        await browser.waitForProfileRemovals()
        XCTAssertEqual(browser.profileRemovalFailures, [:])
        XCTAssertFalse(FileManager.default.fileExists(atPath: deleted.file.path(percentEncoded: false)))
        XCTAssertNil(try browser.passwordKeys.key(id.rawValue, false), "its key is gone with it")
        XCTAssertEqual(try store.contents().logins.map(\.user), ["kim@example.com"], "another profile's stay")

        // A library's first day has no daily copy, so this one is made after a relaunch.
        try relaunch()
        let backup = try XCTUnwrap(try XCTUnwrap(browser.store.dailyBackup()).make(), "a daily copy of the library")
        for file in try FileManager.default.contentsOfDirectory(at: backup.deletingLastPathComponent(), includingPropertiesForKeys: nil) {
            let bytes = try Data(contentsOf: file)
            XCTAssertNil(bytes.firstRange(of: Data("reef-amber-3".utf8)), "\(file.lastPathComponent) holds no password")
            XCTAssertNil(bytes.firstRange(of: Data("kim@example.com".utf8)), "nor a saved user name")
        }
    }

    // MARK: Helpers

    private var store: PasswordStore { browser.passwordStore(for: window.profileID)! }
    private var origin: String { "http://localhost:\(site.port)" }

    private func save(_ user: String, _ password: String) throws {
        try store.save(user: user, password: password, for: XCTUnwrap(PasswordOrigin(text: origin)))
    }

    private func visit(_ path: String, _ title: String, in tab: BrowserTab) async throws {
        try await visit(address: origin + path, title, in: tab)
    }

    private func visit(address: String, _ title: String, in tab: BrowserTab) async throws {
        window.select(node: tab.nodeID)
        try typeAddress(address)
        try await wait("\(title) at \(address)") { tab.url?.absoluteString == address && tab.title == title && !tab.isLoading }
    }

    /// Runs `body` as the page's own script would: in WebKit's page world, where the page keeps what it heard.
    func pageScript(_ body: String, in tab: BrowserTab, arguments: [String: Any] = [:]) async throws -> Any? {
        guard Self.engine == .webkit else { return try await XCTUnwrap(tab.pageView).runScript(body, arguments: arguments) }
        return try await XCTUnwrap(tab.webView).callAsyncJavaScript(body, arguments: arguments, contentWorld: .page)
    }

    /// Types a name (unless nil) and a password, as the person would, and sends the form; with `codeStep` the site
    /// asks for a code next.
    private func signIn(as user: String?, _ password: String, leadingTo title: String, in tab: BrowserTab,
                        replacing: Bool = false, codeStep: Bool = false) async throws {
        let before = tab.committedNavigationCount
        _ = try await pageScript("""
            for (const [id, text] of [['user', user], ['password', password]]) {
              if (text === null) continue;
              const field = document.getElementById(id);
              field.focus();
              if (replacing) field.select();
              document.execCommand('insertText', false, text);
            }
            if (codeStep) window.codeStep = true;
            setTimeout(() => document.querySelector('form').requestSubmit());
            return 1;
            """, in: tab, arguments: ["user": user ?? NSNull(), "password": password, "replacing": replacing, "codeStep": codeStep])
        try await wait(title) { tab.committedNavigationCount > before && tab.title == title && !tab.isLoading }
    }

    private func fields(in tab: BrowserTab, ids: [String] = ["user", "password"]) async throws -> [String] {
        let values = try await pageScript("return ids.map(id => document.getElementById(id).value)", in: tab, arguments: ["ids": ids])
        return try XCTUnwrap(values as? [String])
    }

    /// What the frame's fields hold, as it tells its parent; nil while it does not answer yet.
    private func frameFields(in tab: BrowserTab) async -> [String]? {
        (try? await pageScript("return await window.frameFields()", in: tab)) as? [String]
    }

    private func waitForFill(_ values: [String], in tab: BrowserTab, ids: [String] = ["user", "password"],
                             file: StaticString = #filePath, line: UInt = #line) async throws {
        try await waitAsync("the fields to hold \(values)", file: file, line: line) { (try? await self.fields(in: tab, ids: ids)) == values }
    }

    /// Opens `path` on a second server of the same site, where nothing fills as it loads, once its fields are heard.
    private func openOtherOrigin(_ path: String, _ title: String) async throws -> BrowserTab {
        let other = try FixtureServer(routes: Self.routes)
        servers.append(other)
        let tab = try XCTUnwrap(window.selectedTab)
        try await visit(address: "http://localhost:\(other.port)\(path)", title, in: tab)
        try await wait("the page's fields to be heard") { self.reports.contains { $0.kind == "fields" && $0.isMain } }
        return tab
    }

    private func waitForList(in tab: BrowserTab, file: StaticString = #filePath, line: UInt = #line) async throws -> PasswordList {
        try await wait("Loon's list under the field", file: file, line: line) { tab.passwords.list?.superview != nil }
        try await settle(tab)
        return try XCTUnwrap(tab.passwords.list, file: file, line: line)
    }

    /// A round trip through the page, after which what Loon last told its documents has reached them, so a key pressed
    /// next meets the list's state.
    private func settle(_ tab: BrowserTab) async throws { _ = try await pageScript("return 1", in: tab) }

    /// A real click on a row of the list, through whatever view the window finds at that place.
    private func clickRow(_ index: Int, of list: PasswordList, file: StaticString = #filePath, line: UInt = #line) throws {
        let row = try XCTUnwrap(find("passwords.list.row.\(index)", in: list), file: file, line: line)
        let point = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        let nsWindow = try XCTUnwrap(list.window, file: file, line: line)
        let hit = try XCTUnwrap(nsWindow.contentView?.superview?.hitTest(point), file: file, line: line)
        XCTAssertTrue(hit.isDescendant(of: row), "nothing of the page's lies over the list", file: file, line: line)
        hit.mouseDown(with: try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                                             windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0,
                                                             clickCount: 1, pressure: 1), file: file, line: line))
    }

    private func find(_ identifier: String, in view: NSView) -> NSView? {
        if view.identifier?.rawValue == identifier { return view }
        return view.subviews.lazy.compactMap { self.find(identifier, in: $0) }.first
    }

    enum PageKey { case tab, down, enter, escape }

    /// A key pressed in the page's focused field as the person presses it: through the window to WebKit, and through
    /// DevTools' input to Chromium, both of which the page sees as trusted.
    private func press(_ key: PageKey, in tab: BrowserTab) async throws {
        if Self.engine == .webkit {
            let (characters, code): (String, UInt16) = switch key {
            case .tab: ("\t", 48)
            case .down: (String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)), 125)
            case .enter: ("\r", 36)
            case .escape: ("\u{1b}", 53)
            }
            return try sendWebKitKey(characters, code: code, in: tab)
        }
        let (name, code): (String, Int) = switch key {
        case .tab: ("Tab", 9)
        case .down: ("ArrowDown", 40)
        case .enter: ("Enter", 13)
        case .escape: ("Escape", 27)
        }
        var down: [String: Any] = ["type": key == .enter ? "keyDown" : "rawKeyDown", "key": name, "code": name, "windowsVirtualKeyCode": code]
        if key == .enter { down["text"] = "\r" }
        try await devTools("Input.dispatchKeyEvent", down, in: tab)
        try await devTools("Input.dispatchKeyEvent", ["type": "keyUp", "key": name, "code": name, "windowsVirtualKeyCode": code], in: tab)
    }

    /// Text typed into the page's focused field, key by key in WebKit and as typed text in Chromium.
    private func type(_ text: String, in tab: BrowserTab) async throws {
        guard Self.engine == .webkit else { return try await devTools("Input.insertText", ["text": text], in: tab) }
        for character in text { try sendWebKitKey(String(character), code: 0, in: tab) }
    }

    private func sendWebKitKey(_ characters: String, code: UInt16, in tab: BrowserTab) throws {
        let webView = try XCTUnwrap(tab.webView), nsWindow = try XCTUnwrap(webView.window)
        if nsWindow.firstResponder !== webView { nsWindow.makeFirstResponder(webView) }
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        nsWindow.sendEvent(event)
    }

    private func devTools(_ method: String, _ params: [String: Any], in tab: BrowserTab) async throws {
        let browser = try XCTUnwrap(tab.chromiumView?.browser)
        let json = try XCTUnwrap(String(data: JSONSerialization.data(withJSONObject: params), encoding: .utf8))
        let succeeded = await withCheckedContinuation { done in
            browser.executeDevToolsMethod(method, paramsJSON: json) { _, succeeded in done.resume(returning: succeeded) }
        }
        XCTAssertTrue(succeeded, method)
    }

    private func saveListPicture(_ name: String) async throws {
        try await saveScreenshot("password-list-\(name)-\(Self.engine)-light", appearance: .aqua)
        try await saveScreenshot("password-list-\(name)-\(Self.engine)-dark", appearance: .darkAqua)
    }

    /// The 1108 look card's capture found Save gray in a window that is not active, as every test window is. Loon's own
    /// pill keeps the accent there: the middle of its left end, clear of the word, is drawn in the accent's color.
    private func assertSaveIsBlue(_ bar: PromptBar, file: StaticString = #filePath, line: UInt = #line) throws {
        let save = bar.primaryButton
        XCTAssertFalse(save.window?.isKeyWindow ?? false, "a window that is not active", file: file, line: line)
        let picture = try XCTUnwrap(save.bitmapImageRepForCachingDisplay(in: save.bounds), file: file, line: line)
        save.cacheDisplay(in: save.bounds, to: picture)
        let scale = CGFloat(picture.pixelsWide) / save.bounds.width
        let shown = try XCTUnwrap(picture.shownColor(x: Int(save.bounds.height / 2 * scale), y: picture.pixelsHigh / 2),
                                  file: file, line: line)
        var accent = NSColor.clear
        save.effectiveAppearance.performAsCurrentDrawingAppearance { accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .clear }
        for (drawn, expected) in [(shown.redComponent, accent.redComponent), (shown.greenComponent, accent.greenComponent),
                                  (shown.blueComponent, accent.blueComponent)] {
            XCTAssertEqual(drawn, expected, accuracy: 0.06, "Save is drawn in the accent, \(accent), not \(shown)", file: file, line: line)
        }
    }

    private func expectEmptyFields(in tab: BrowserTab, _ why: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let shown = try await fields(in: tab)
        XCTAssertEqual(shown, ["", ""], why, file: file, line: line)
        let heard = try await pageScript("return window.heard", in: tab) as? [String]
        XCTAssertEqual(heard, [], "the page's own script heard nothing either", file: file, line: line)
    }

    private func expectNoPrompt(in tab: BrowserTab, _ why: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait("the look at the page to end", file: file, line: line) { tab.passwords.look == nil }
        XCTAssertTrue(tab.prompts.isEmpty, why, file: file, line: line)
    }

    /// A real click at the centre of the element with `id`, which the page takes as the person's.
    private func clickElement(_ id: String, in tab: BrowserTab) async throws {
        if Self.engine == .webkit { return try await click(elementID: id, in: tab) }
        try await waitForPaint(tab)
        let rect = try await pageScript("""
            const r = document.getElementById(id).getBoundingClientRect();
            return [r.left + r.width / 2, r.top + r.height / 2];
            """, in: tab, arguments: ["id": id])
        let center = try XCTUnwrap(rect as? [Double])
        let zoom = tab.pageZoom ?? 1
        try XCTUnwrap(tab.chromiumView?.browser).click(at: CGPoint(x: center[0] * zoom, y: center[1] * zoom), modifiers: [])
    }

    private func savePrompt(_ name: String) async throws {
        try await wait("the prompt to show") { !self.window.content.promptBar.isHidden }
        try await saveScreenshot("password-\(name)-\(Self.engine)-light", appearance: .aqua)
        try await saveScreenshot("password-\(name)-\(Self.engine)-dark", appearance: .darkAqua)
    }

    // MARK: The site

    /// The sign-in form keeps what its own script heard of its fields, and answers its parent's question about them.
    /// `/framed` holds the sign-in form of `localhost` on the same port, whatever the address of the page around it.
    nonisolated private static let routes: FixtureServer.Routes = { path in
        let form = """
            <form action="/home">
              <input id="user" type="email" autocomplete="username" placeholder="Email">
              <input id="password" type="password" autocomplete="current-password" placeholder="Password">
              <button id="go">Sign in</button>
            </form>
            <script>
            window.heard = [];
            window.seen = [];
            const note = moment => window.seen.push(moment + ' ' + innerWidth + 'x' + innerHeight + ' ' +
              [...document.querySelectorAll('input')].filter(field => field.getClientRects().length).length);
            note('script');
            document.addEventListener('DOMContentLoaded', () => note('ready'));
            addEventListener('load', () => note('load'));
            addEventListener('resize', () => note('resize'));
            for (const id of ['user', 'password']) for (const kind of ['input', 'change'])
              document.getElementById(id).addEventListener(kind, () => window.heard.push(kind + ' ' + id));
            document.querySelector('form').addEventListener('submit', event => {
              event.preventDefault();
              location.assign(document.getElementById('password').value === 'wrong' ? '/enter-again' : window.codeStep ? '/step' : '/home');
            });
            addEventListener('message', event => event.source.postMessage(event.data === 'state'
              ? document.readyState + ', ' + [...document.querySelectorAll('input')].filter(field => field.getClientRects().length).length + ' fields with a box, ' + window.seen.join('; ')
              : ['user', 'password'].map(id => document.getElementById(id).value), '*'));
            </script>
            """
        let framed = """
            <iframe width="400" height="300"></iframe>
            <script>
            document.querySelector('iframe').src = 'http://localhost:' + location.port + '/enter';
            // A frame still loading misses the question: the answer is then null, and the test asks again.
            window.frameFields = (ask = 'fields') => new Promise(done => {
              addEventListener('message', event => done(event.data), { once: true });
              document.querySelector('iframe').contentWindow.postMessage(ask, '*');
              setTimeout(() => done(null), 250);
            });
            </script>
            """
        let borrow = """
            <script>
            // A frame of the saved site; once it has loaded, a navigation of the page toward the saved site, which the
            // server holds, and a new document in the frame while it waits.
            const saved = 'http://localhost:' + location.port;
            const frame = document.createElement('iframe');
            frame.width = 400; frame.height = 300; frame.src = saved + '/enter';
            frame.addEventListener('load', () => {
              location.assign(saved + '/slow');
              setTimeout(() => { frame.src = saved + '/enter-again'; }, 300);
            }, { once: true });
            document.body.append(frame);
            window.frameFields = () => new Promise(done => {
              addEventListener('message', event => done(event.data), { once: true });
              frame.contentWindow.postMessage('fields', '*');
              setTimeout(() => done(null), 250);
            });
            </script>
            """
        let twoStep = """
            <form action="/home">
              <input id="user" type="email" autocomplete="username" placeholder="Email">
              <div id="second" hidden><input id="password" type="password" autocomplete="current-password" placeholder="Password"></div>
              <button id="next" type="button">Next</button>
            </form>
            <script>
            document.getElementById('next').addEventListener('click', () => {
              document.getElementById('user').hidden = true;
              document.getElementById('second').hidden = false;
              document.getElementById('next').hidden = true;
            });
            document.querySelector('form').addEventListener('submit', event => { event.preventDefault(); location.assign('/home'); });
            </script>
            """
        let passwordOnly = """
            <p>Sam, enter your password.</p>
            <form action="/home"><input id="password" type="password" autocomplete="current-password" placeholder="Password"></form>
            <script>
            document.querySelector('form').addEventListener('submit', event => { event.preventDefault(); location.assign('/home'); });
            </script>
            """
        let signUp = """
            <form action="/home">
              <input id="first" type="text" autocomplete="given-name" placeholder="First name">
              <input id="user" type="email" autocomplete="username" placeholder="Email">
              <input id="password" type="password" autocomplete="current-password" placeholder="Password">
            </form>
            """
        let late = """
            <p>Your account.</p>
            <div><x-sign-in></x-sign-in></div>
            <dialog><form method="dialog">
              <input id="d-user" type="email" autocomplete="username"><input id="d-password" type="password" autocomplete="current-password">
            </form></dialog>
            <script>
            customElements.define('x-sign-in', class extends HTMLElement {
              constructor() { super(); this.attachShadow({ mode: 'open' }); }
            });
            // A sign-in added later inside a shadow tree that was already on the page, wrapped in another element, or a
            // sign-in in a dialog that opens.
            window.addShadow = () => document.querySelector('x-sign-in').shadowRoot.innerHTML =
              '<form action="/home"><input type="email" autocomplete="username"><input type="password" autocomplete="current-password"></form>';
            window.openDialog = () => document.querySelector('dialog').showModal();
            window.values = which => which === 'dialog' ? ['d-user', 'd-password'].map(id => document.getElementById(id).value)
              : [...document.querySelector('x-sign-in').shadowRoot.querySelectorAll('input')].map(field => field.value);
            </script>
            """
        let pages = [
            "/enter": ("Sign in", form), "/late": ("Account", late), "/enter-again": ("Try again", "<p>That password is wrong.</p>" + form),
            "/prefilled": ("Sign in", form.replacingOccurrences(of: #"id="password" "#, with: #"id="password" value="page-own-secret" "#)),
            "/borrow": ("Borrow", borrow), "/two-step": ("Sign in", twoStep), "/password-only": ("Password", passwordOnly),
            "/sign-up": ("Join", signUp), "/twice": ("Sign in twice", form + #"<iframe src="/enter" width="400" height="300"></iframe>"#),
            "/step": ("Enter the code", #"<input autocomplete="one-time-code" inputmode="numeric" placeholder="6 digits">"#),
            "/home": ("Harbor", "<p>Good morning, Sam.</p>"), "/framed": ("Framed", framed),
            "/framed-hidden": ("Framed", framed.replacingOccurrences(of: "<iframe ", with: #"<iframe style="display: none" "#)),
        ]
        if path == "/slow" {
            var held = FixtureServer.Route(body: Data("<title>Slow</title>".utf8))
            held.holdKey = "slow"
            held.holdsHead = true
            return held
        }
        return pages[path].map { title, body in
            FixtureServer.Route(body: Data("""
                <!doctype html><html><head><meta charset="utf-8"><title>\(title)</title><style>
                :root { color-scheme: light dark } body { font: 15px -apple-system, sans-serif; margin: 120px auto; width: 420px; text-align: center }
                input, button { font: inherit; box-sizing: border-box; width: 100%; padding: 10px; margin: 4px 0; border-radius: 8px; border: 1px solid #8886 }
                </style></head><body><h1>\(title)</h1>\(body)</body></html>
                """.utf8))
        }
    }
}

/// The same on Chromium, in a Chromium profile.
final class ChromiumPasswordManagerTests: PasswordManagerTests {
    override class var engine: BrowserEngine { .chromium }
}
