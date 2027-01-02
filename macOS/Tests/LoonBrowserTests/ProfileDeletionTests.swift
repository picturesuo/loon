// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import WebKit
import XCTest
@testable import LoonBrowser

/// Deleting a profile removes its website data store, its extensions' storage and its folder, even
/// when WebKit still uses the store for a while, when Loon quits or crashes right after the
/// deletion, or when an attempt fails. The library keeps a record of each deleted profile until
/// its data is gone, and a later launch finishes the job.
@MainActor
final class ProfileDeletionTests: ShellTestCase {
    /// Persistent extension storage this test created, removed at teardown.
    private var extensionStorageProfiles: Set<UUID> = []

    override func tearDown() async throws {
        try await super.tearDown()
        for id in extensionStorageProfiles {
            try? await ExtensionHost.removePersistentStorage(profileID: id)
            try? FileManager.default.removeItem(at: Self.webKitDirectory.appending(path: "WebExtensions/\(id.uuidString)"))
        }
    }

    /// Where WebKit keeps this test process's per-profile data.
    static var webKitDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/WebKit/\(Bundle.main.bundleIdentifier!)")
    }

    func websiteStore(_ id: ProfileID) -> URL {
        Self.webKitDirectory.appending(path: "WebsiteDataStore/\(id.rawValue.uuidString.lowercased())")
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    /// A new profile shown in its own window, with a page that stored site data in it.
    func profileWithSiteData(_ value: String, serviceWorker: Bool = false) async throws -> (ProfileID, BrowserWindowController) {
        let profile = ProfileID(), space = SpaceID()
        try browser.tryPerform([.createProfile(id: profile, name: "Profile \(value)", firstSpaceID: space)])
        profileIDs.insert(profile.rawValue)
        let other = browser.openWindow(space: space)
        try await storeSiteData(value, serviceWorker: serviceWorker, in: other)
        XCTAssertTrue(exists(websiteStore(profile)), "the profile's store is on disk")
        return (profile, other)
    }

    func storeSiteData(_ value: String, serviceWorker: Bool = false, in target: BrowserWindowController) async throws {
        // Hold the page weakly: a deleted profile's store is in use while anything keeps its page.
        weak let tab = target.newTab(url: server.url("\(serviceWorker ? "/site-data-sw" : "/site-data")?v=\(value)"))
        try await wait("site data stored") { tab?.title == "Stored \(value)" }
    }

    func deleteProfile(_ id: ProfileID, from target: BrowserWindowController) {
        browser.confirmationHandler = { $0.kind == .deleteProfile }
        target.deleteProfile(id)
        XCTAssertNil(browser.state.profiles[id])
    }

    // MARK: Tests

    /// The consent text says what deleting a profile clears and what it may leave behind: WebKit's
    /// public API clears an extension's website storage but keeps its own permission records, and a
    /// download that is already running is not cancelled.
    func testDeleteProfileConfirmationSaysWhatStaysBehind() throws {
        let profile = ProfileID(), space = SpaceID()
        try browser.tryPerform([.createProfile(id: profile, name: "Disclosed", firstSpaceID: space)])
        profileIDs.insert(profile.rawValue)
        browser.confirmationHandler = { _ in false }
        window.deleteProfile(profile)
        let asked = try XCTUnwrap(browser.confirmationsAsked.last)
        XCTAssertEqual(asked.kind, .deleteProfile)
        XCTAssertNotNil(browser.state.profiles[profile], "declining deletes nothing")
        XCTAssertEqual(asked.message, """
            Its spaces, kept tabs, web apps and extensions will be removed from this Mac, along with site data \
            (cookies and sign-ins), passkeys, saved passwords and the website storage its extensions kept. Some system \
            records of its extensions, such as remembered permissions, may remain. A download that is already running may \
            still finish saving to your download folder. This can’t be undone.
            """)
    }

    /// A site's service worker keeps WebKit's network process using the store for seconds after
    /// the profile's pages close; removal waits it out. Another profile's data stays.
    func testDeletedProfileDataIsRemovedWhileAServiceWorkerHoldsTheStore() async throws {
        try await storeSiteData("personal", in: window)
        let personal = window.profileID
        let (deleted, other) = try await profileWithSiteData("deleted", serviceWorker: true)
        final class Attempts { var count = 0 }
        let attempts = Attempts()
        browser.removeProfileDataOverride = { [unowned browser = browser!] id in
            attempts.count += 1
            try await browser.removeStoredData(ofDeletedProfile: id)
        }

        deleteProfile(deleted, from: other)
        XCTAssertEqual(browser.store.pendingProfileRemovals, [deleted], "the deletion is recorded with the commit")
        await browser.waitForProfileRemovals()

        XCTAssertEqual(browser.store.pendingProfileRemovals, [], "the record is retired once the data is gone")
        XCTAssertEqual(browser.profileRemovalFailures, [:])
        XCTAssertFalse(exists(websiteStore(deleted)), "the deleted profile's cookies and storage are gone")
        XCTAssertFalse(exists(browser.profileDirectory(deleted)))
        XCTAssertGreaterThanOrEqual(attempts.count, 1)
        XCTAssertTrue(exists(websiteStore(personal)), "the other profile's store stays")
        let check = try XCTUnwrap(window.newTab(url: server.url("/cookie")))
        try await waitForLoad(check, title: "Cookie loon_site=personal")
    }

    /// Loon quits (as `applicationWillTerminate` does) right after the deletion, before any
    /// removal attempt; the next launch removes the data and retires the record.
    func testQuitRightAfterDeletingAProfileFinishesOnTheNextLaunch() async throws {
        // Window controllers must not outlive the browser they belong to across the relaunch.
        let deleted = try await { () async throws -> ProfileID in
            let (deleted, other) = try await profileWithSiteData("quit")
            deleteProfile(deleted, from: other)
            return deleted
        }()
        browser.shutDown()
        XCTAssertTrue(exists(websiteStore(deleted)), "quitting at once leaves the data for the next launch")

        try openBrowser()
        window = browser.openWindow()
        XCTAssertEqual(browser.store.pendingProfileRemovals, [deleted], "the record survived the quit")
        await browser.waitForProfileRemovals()
        XCTAssertEqual(browser.store.pendingProfileRemovals, [])
        XCTAssertFalse(exists(websiteStore(deleted)))
        XCTAssertNil(browser.state.profiles[deleted])
    }

    /// A cookie can still be queued for disk when the last page closes. Make the first
    /// removal wait for a retained view, so we can check the cookie at the source before
    /// the next attempt removes the underlying store. No system cookie storage is used.
    func testDeletedProfileErasesPendingCookiesBeforeRemovingItsStore() async throws {
        try await storeSiteData("survivor", in: window)
        do {
            try await browser.removeStoredData(ofDeletedProfile: window.profileID)
            XCTFail("a live profile has no deletion record")
        } catch let error as CoreError {
            guard case .invalidOperation = error else { throw error }
        }
        let (deleted, other) = try await profileWithSiteData("discard")
        var held = other.selectedTab?.webView
        XCTAssertNotNil(held)
        let initial = await held?.configuration.websiteDataStore.httpCookieStore.allCookies()
        XCTAssertTrue(initial?.contains { $0.name == "loon_site" && $0.value == "discard" } == true)
        var pendingAfterClose: [HTTPCookie]?
        var refusedWhileHeld = false
        browser.removeProfileDataOverride = { [unowned browser = browser!] id in
            if let view = held {
                pendingAfterClose = await view.configuration.websiteDataStore.httpCookieStore.allCookies()
                XCTAssertTrue(browser.store.pendingProfileRemovals.contains(id))
            }
            do {
                try await browser.removeStoredData(ofDeletedProfile: id)
            } catch {
                if held != nil {
                    refusedWhileHeld = true
                    held = nil
                }
                throw error
            }
        }
        deleteProfile(deleted, from: other)
        await browser.waitForProfileRemovals()
        XCTAssertTrue(refusedWhileHeld)
        XCTAssertEqual(try XCTUnwrap(pendingAfterClose).count, 0, "no cookie can be written back by the retiring store")
        XCTAssertEqual(browser.store.pendingProfileRemovals, [])
        XCTAssertFalse(exists(websiteStore(deleted)))
        let survivor = try XCTUnwrap(window.newTab(url: server.url("/cookie")))
        try await waitForLoad(survivor, title: "Cookie loon_site=survivor")
    }

    /// An attempt that fails keeps that profile's record and reports it; another deleted profile's
    /// record is retired on its own, and a later launch finishes the failed one.
    func testAFailedRemovalKeepsOnlyItsRecordUntilALaterLaunchSucceeds() async throws {
        let failing = try await profileWithSiteData("failing").0
        let succeeding = try await profileWithSiteData("succeeding").0
        browser.profileRemovalDelays = [.milliseconds(20), .milliseconds(20), .milliseconds(20)]
        final class Attempts { var failing = 0 }
        let attempts = Attempts()
        browser.removeProfileDataOverride = { [unowned browser = browser!] id in
            if id == failing {
                attempts.failing += 1
                throw CocoaError(.fileWriteNoPermission)
            }
            try await browser.removeStoredData(ofDeletedProfile: id)
        }

        deleteProfile(failing, from: window)
        deleteProfile(succeeding, from: window)
        await browser.waitForProfileRemovals()

        XCTAssertEqual(browser.store.pendingProfileRemovals, [failing], "only the failed profile stays recorded")
        XCTAssertEqual(attempts.failing, 3, "every attempt was made")
        XCTAssertNotNil(browser.profileRemovalFailures[failing])
        XCTAssertNil(browser.profileRemovalFailures[succeeding])
        XCTAssertFalse(exists(websiteStore(succeeding)))
        XCTAssertTrue(exists(websiteStore(failing)), "nothing claims the failed profile's data is gone")
        XCTAssertTrue(browser.lastNotice?.contains("will try again the next time it opens") == true, "\(browser.lastNotice ?? "")")

        try relaunch()
        XCTAssertEqual(browser.store.pendingProfileRemovals, [failing])
        await browser.waitForProfileRemovals()
        XCTAssertEqual(browser.store.pendingProfileRemovals, [])
        XCTAssertFalse(exists(websiteStore(failing)))
    }

    /// A deleted profile's extension storage (`storage.local`) goes with it; another profile's
    /// storage of the same extension stays.
    func testDeletedProfilesExtensionStorageIsRemoved() async throws {
        browser.shutDown()
        try openBrowser(persistsExtensionStorage: true)
        window = browser.openWindow()
        let personal = window.profileID
        let deleted = ProfileID(), space = SpaceID()
        try browser.tryPerform([.createProfile(id: deleted, name: "Extensions", firstSpaceID: space)])
        profileIDs.insert(deleted.rawValue)
        extensionStorageProfiles.formUnion([personal.rawValue, deleted.rawValue])
        let other = browser.openWindow(space: space)

        let types = WKWebExtensionController.allExtensionDataTypes
        func storedBytes(_ id: ProfileID) async -> Int {
            await WKWebExtensionController(configuration: .init(identifier: id.rawValue))
                .dataRecords(ofTypes: types).map(\.totalSizeInBytes).reduce(0, +)
        }
        var storageFiles: [ProfileID: URL] = [:]
        for target in [window!, other] {
            let host = try XCTUnwrap(target.context.profile.extensions)
            let installed = try await host.install(from: ExtensionIntegrationTests.fixtures.appending(path: "messenger"))
            try await host.setPermission("storage", .grant(), for: installed.id)
            try await host.setHostAccess("http://127.0.0.1/*", .grant(), for: installed.id)
            try await host.enable(installed.id)
            weak let tab = target.newTab(url: server.url("/page/ext"))
            try await waitAsync("the extension stored data") {
                guard let webView = tab?.webView,
                      let json = try? await webView.callAsyncJavaScript("return JSON.stringify(document.documentElement.dataset)",
                                                                       contentWorld: .page) as? String else { return false }
                return json.contains("loonMessenger\"")
            }
            storageFiles[target.profileID] = Self.webKitDirectory
                .appending(path: "WebExtensions/\(target.profileID.rawValue.uuidString)/\(installed.id.rawValue)/LocalStorage.db")
        }
        let beforeBytes = await storedBytes(deleted)
        XCTAssertGreaterThan(beforeBytes, 0)
        XCTAssertTrue(exists(try XCTUnwrap(storageFiles[deleted])))

        deleteProfile(deleted, from: other)
        await browser.waitForProfileRemovals()

        XCTAssertEqual(browser.store.pendingProfileRemovals, [])
        let afterBytes = await storedBytes(deleted)
        XCTAssertEqual(afterBytes, 0, "no extension data remains for the deleted profile")
        XCTAssertFalse(exists(try XCTUnwrap(storageFiles[deleted])))
        let personalBytes = await storedBytes(personal)
        XCTAssertGreaterThan(personalBytes, 0, "the other profile's extension storage stays")
        XCTAssertTrue(exists(try XCTUnwrap(storageFiles[personal])))
    }
}
