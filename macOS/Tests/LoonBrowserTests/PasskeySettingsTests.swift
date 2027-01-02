// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Intent, from the approved plan for Touch ID sign-in: "Settings > Privacy lists passkeys with site, account and
/// Delete. Clear Browsing Data leaves them alone and says so. Private windows stay as they are today. Deleting the
/// profile deletes them."
@MainActor
final class PasskeySettingsTests: ShellTestCase {
    private func store(_ profile: ProfileID) -> PasskeyStore { PasskeyStore(folder: browser.profileDirectory(profile)) }

    private func keep(_ site: String, _ account: String, in profile: ProfileID) throws {
        try store(profile).add(Passkey(id: Data("\(site)/\(account)".utf8), site: site, userID: Data(account.utf8), account: account,
                                       created: Date(), key: Data([1])))
    }

    private func tiles(_ privacy: PrivacySettingsPane) -> [SettingTile] {
        privacy.passkeysGroup.arrangedSubviews.compactMap { $0 as? SettingTile }.filter { !privacy.touchIDSwitch.isDescendant(of: $0) }
    }

    private func savePictures(of settings: SettingsWindowController, _ name: String) throws {
        let nsWindow = try XCTUnwrap(settings.window), content = try XCTUnwrap(nsWindow.contentView)
        for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            nsWindow.appearance = NSAppearance(named: appearance)
            try saveViewScreenshot("settings-passkeys-\(name)-\(suffix)", view: content)
        }
        nsWindow.appearance = nil
    }

    func testPrivacyListsEachProfilesPasskeysAndDeletesOne() async throws {
        await browser.contentBlocking.prepare().value
        let personal = window.profileID, work = ProfileID()
        let settings = SettingsWindowController.show(for: browser, pane: .privacy, profile: personal), privacy = settings.privacy
        XCTAssertEqual(tiles(privacy), [])
        try savePictures(of: settings, "none")

        try keep("example.com", "sam@example.com", in: personal)
        try keep("login.a-site-with-a-very-long-name-indeed.example.org", "a.person.with.quite.a.long.address@mail.example.org", in: personal)
        XCTAssertEqual(tiles(privacy).map(\.titleLabel.stringValue),
                       ["login.a-site-with-a-very-long-name-indeed.example.org", "example.com"], "at once, newest first")
        XCTAssertEqual(tiles(privacy).last?.detailLabel?.stringValue, "sam@example.com")
        try savePictures(of: settings, "one-profile")

        try browser.tryPerform([.createProfile(id: work, name: "Work", firstSpaceID: SpaceID())])
        profileIDs.insert(work.rawValue)
        try keep("example.net", "sam@work.example", in: work)
        settings.reload()
        XCTAssertTrue(privacy.profileMenu.choose("Work"))
        XCTAssertEqual(tiles(privacy).map(\.titleLabel.stringValue), ["example.net"], "only the chosen profile's")
        settings.window?.contentView?.layoutSubtreeIfNeeded()
        let menu = privacy.profileMenu.convert(privacy.profileMenu.bounds, to: nil)
        for lower in [privacy.clearBrowsingDataButton, privacy.passkeysGroup] as [NSView] {
            XCTAssertGreaterThan(menu.minY, lower.convert(lower.bounds, to: nil).maxY, "one menu, over all it chooses")
        }
        try savePictures(of: settings, "work")
        XCTAssertTrue(privacy.profileMenu.choose(try XCTUnwrap(browser.state.profiles[personal]?.name)))

        let delete = try XCTUnwrap(SettingsForm.keyViews(in: privacy.view).compactMap { $0 as? PasskeyDeleteTile }.last)
        XCTAssertEqual(delete.accessibilityLabel(), "Delete the passkey for sam@example.com on example.com")
        browser.confirmationHandler = { _ in false }
        delete.performClick(nil)
        XCTAssertEqual(try store(personal).passkeys().count, 2, "declining deletes nothing")
        browser.confirmationHandler = { $0.kind == .deletePasskey }
        delete.performClick(nil)
        XCTAssertEqual(browser.confirmationsAsked.last?.title, "Delete the passkey for example.com?")
        XCTAssertEqual(tiles(privacy).map(\.titleLabel.stringValue), ["login.a-site-with-a-very-long-name-indeed.example.org"])
        XCTAssertEqual(try store(personal).passkeys().map(\.site), ["login.a-site-with-a-very-long-name-indeed.example.org"])
        XCTAssertEqual(try store(work).passkeys().map(\.site), ["example.net"])
    }

    /// Intent, from the approved plan for offering Touch ID: "Settings > Privacy > Passkeys: a switch, Offer Touch ID
    /// after sign-in, on by default."
    func testTheTouchIDOfferIsOnUntilItsSwitchTurnsItOff() throws {
        let privacy = SettingsWindowController.show(for: browser, pane: .privacy, profile: window.profileID).privacy
        XCTAssertTrue(privacy.touchIDSwitch.isDescendant(of: privacy.passkeysGroup))
        XCTAssertEqual(privacy.touchIDSwitch.accessibilityLabel(), "Offer Touch ID after sign-in")
        XCTAssertEqual(privacy.touchIDSwitch.state, .on)
        XCTAssertTrue(browser.offersTouchID)
        privacy.touchIDSwitch.performClick(nil)
        XCTAssertFalse(browser.offersTouchID)
        try relaunch()
        XCTAssertFalse(browser.offersTouchID, "kept")
    }

    /// A file from a build that made no offers still opens, with its passkeys, and an offer keeps them.
    func testAnOfferIsKeptBesideThePasskeysOfAnEarlierBuild() throws {
        let store = store(window.profileID)
        try Data(#"""
            {"passkeys" : [{"account" : "sam@example.com", "created" : "2026-12-25T18:00:00Z", "id" : "AQID", "key" : "AQ==",
              "site" : "example.com", "userID" : "CQ=="}], "version" : 1}
            """#.utf8).write(to: store.file)
        XCTAssertEqual(try store.contents().offered, [])
        try store.rememberOffer("example.org")
        XCTAssertEqual(try store.contents().offered, ["example.org"])
        XCTAssertEqual(try store.passkeys().map(\.site), ["example.com"])
        try store.remove(Data([1, 2, 3]))
        XCTAssertEqual(try store.contents().offered, ["example.org"])
    }

    func testClearingEverythingAndRelaunchingKeepPasskeysAndDeletingTheProfileRemovesThem() async throws {
        let profile = window.profileID, other = ProfileID(), space = SpaceID()
        try keep("example.com", "sam@example.com", in: profile)
        window.clearBrowsingData(nil)
        let prompt = try XCTUnwrap(window.clearBrowsingDataPrompt)
        XCTAssertTrue(prompt.alert.informativeText.contains("your passkeys stay"), prompt.alert.informativeText)
        prompt.ranges.selectItem(withTitle: "All time")
        for tick in prompt.ticks.values where tick.state == .off { tick.performClick(nil) }
        prompt.clear()
        await prompt.clearing?.value
        XCTAssertEqual(try store(profile).passkeys().map(\.site), ["example.com"], "Clear Browsing Data keeps them")

        try relaunch()
        XCTAssertEqual(try store(profile).passkeys().map(\.site), ["example.com"], "and so does a relaunch")

        try browser.tryPerform([.createProfile(id: other, name: "Other", firstSpaceID: space)])
        profileIDs.insert(other.rawValue)
        try keep("example.net", "sam@example.net", in: other)
        browser.confirmationHandler = { $0.kind == .deleteProfile }
        window.deleteProfile(other)
        XCTAssertTrue(browser.confirmationsAsked.last?.message.contains("passkeys") == true, "it says they go")
        await browser.waitForProfileRemovals()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store(other).file.path(percentEncoded: false)))
        XCTAssertEqual(try store(profile).passkeys().count, 1)
    }

    /// A private window has WebKit's own functions, as before, and the profile's window has Loon's.
    func testPrivateWindowsAreLeftToWebKit() async throws {
        let isNative = """
            return [navigator.credentials.create, navigator.credentials.get, PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable]
              .map(each => Function.prototype.toString.call(each).includes('[native code]')).join();
            """
        let address = try XCTUnwrap(URL(string: "http://localhost:\(server.port)/page/one"))
        for (target, expected) in [(window!, "false,false,false"), (try XCTUnwrap(browser.openPrivateWindow()), "true,true,true")] {
            let tab = try XCTUnwrap(target.newTab(url: address))
            try await waitForLoad(tab, title: "Page one")
            let found = try await js(isNative, in: tab) as? String
            XCTAssertEqual(found, expected)
        }
        browser.privateBrowsers.first?.windows.first?.window?.performClose(nil)
    }
}
