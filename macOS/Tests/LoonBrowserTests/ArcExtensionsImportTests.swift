// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import XCTest
@testable import LoonBrowser

/// Import from Arc also offers the extensions in each Arc profile, so a switcher's password manager, blocker and
/// tools come along (the one-click import of existing Arc workflows; Arc's extensions are an approved part of it).
/// The Arc folder is invented inside the test's library folder: two profiles' sidebars, and extension folders laid
/// out as Chromium keeps them. Each extension brought over must arrive turned off with nothing allowed.
@MainActor
final class ArcExtensionsImportTests: ShellTestCase {
    override var startsWithBlankTab: Bool { false }
    override var arcDirectory: URL? { dataDirectory.appending(path: "Arc", directoryHint: .isDirectory) }

    static let password = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    static let blocker = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
    static let notes = "cccccccccccccccccccccccccccccccc"
    static let broken = "dddddddddddddddddddddddddddddddd"
    static let bridge = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"

    override func tearDown() async throws {
        ArcExtensionsReviewController.current?.close()
        ExtensionsSettingsController.shared(for: browser)?.window?.close()
        try await super.tearDown()
    }

    var arc: URL { arcDirectory! }

    func write(_ path: String, _ text: String) throws {
        let url = arc.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func folder(_ profile: String, _ id: String, _ version: String) -> String { "User Data/\(profile)/Extensions/\(id)/\(version)" }

    /// One space in Arc's default profile and one in "Work", and each profile's extensions: a manifest v3 password
    /// manager with a service worker and Web Store signing data, a manifest v2 blocker with a background page in two
    /// versions, a `__MSG_` named notepad, one with a broken manifest, and in Work one asking for native messaging.
    func writeArcFolder() throws {
        let work: [String: Any] = ["custom": ["_0": ["directoryBasename": "Profile 1"]]]
        let spaces: [[String: Any]] = [
            ["id": "S1", "title": "Home", "profile": ["default": true], "containerIDs": ["pinned", "P1", "unpinned", "U1"]],
            ["id": "S3", "title": "Clients", "profile": work, "containerIDs": ["pinned", "P3", "unpinned", "U3"]],
        ]
        let items: [[String: Any]] = [
            ["id": "P1", "childrenIds": [String](), "data": ["itemContainer": [String: Any]()]],
            ["id": "U1", "childrenIds": [String](), "data": ["itemContainer": [String: Any]()]],
            ["id": "P3", "childrenIds": [String](), "data": ["itemContainer": [String: Any]()]],
            ["id": "U3", "childrenIds": [String](), "data": ["itemContainer": [String: Any]()]],
        ]
        func alternating(_ objects: [[String: Any]]) -> [Any] { objects.flatMap { [$0["id"]!, $0] } }
        let sidebar: [String: Any] = ["sidebar": ["containers": [
            ["global": [String: Any]()], ["spaces": alternating(spaces), "items": alternating(items)],
        ]]]
        try FileManager.default.createDirectory(at: arc.appending(path: "User Data"), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: sidebar).write(to: arc.appending(path: "StorableSidebar.json"))
        try JSONSerialization.data(withJSONObject: ["profile": ["info_cache": ["Profile 1": ["name": "Work"]]]])
            .write(to: arc.appending(path: "User Data/Local State"))

        let password = folder("Default", Self.password, "4.2.0_0")
        try write("\(password)/manifest.json", #"{"manifest_version":3,"name":"Vault Keeper","version":"4.2.0","background":{"service_worker":"worker.js"},"permissions":["storage","offscreen"],"host_permissions":["https://vault.example/*"],"update_url":"https://clients2.google.com/service/update2/crx"}"#)
        try write("\(password)/worker.js", "chrome.runtime.onInstalled.addListener(() => {});")
        try write("\(password)/_metadata/verified_contents.json", #"[{"signed_content":{}}]"#)
        for version in ["1.9.0", "1.10.0"] { try writeBlocker(version) }
        let notes = folder("Default", Self.notes, "2.0_0")
        try write("\(notes)/manifest.json", #"{"manifest_version":3,"name":"__MSG_extName__","default_locale":"en","version":"2.0","action":{"default_popup":"popup.html"}}"#)
        try write("\(notes)/_locales/en/messages.json", #"{"extName":{"message":"Notepad"}}"#)
        try write("\(notes)/popup.html", "<p>notes</p>")
        try write("\(folder("Default", Self.broken, "1.0_0"))/manifest.json", #"{"manifest_version":3,"name":"Half"#)
        let bridge = folder("Profile 1", Self.bridge, "0.3_0")
        try write("\(bridge)/manifest.json", #"{"manifest_version":3,"name":"App Bridge","version":"0.3","permissions":["nativeMessaging","storage"]}"#)
    }

    func writeBlocker(_ version: String) throws {
        let blocker = folder("Default", Self.blocker, "\(version)_0")
        try write("\(blocker)/manifest.json", #"{"manifest_version":2,"name":"Quiet Pages","version":"\#(version)","background":{"page":"background-\#(version).html","persistent":false},"permissions":["storage","https://ads.example/*"]}"#)
        try write("\(blocker)/background-\(version).html", "<p>background</p>")
    }

    func importFromArc() async throws -> ArcImportController.FolderOutcome {
        ArcImportController.resetForTesting()
        try performMenu("File", "Import from Arc")
        try await wait("the Arc import to finish") { ArcImportController.lastFolderOutcome != nil }
        return try XCTUnwrap(ArcImportController.lastFolderOutcome)
    }

    func review() async throws -> ArcExtensionsReviewController {
        XCTAssertTrue(window.sidebar.noticeView.choose("Review…"))
        let review = try XCTUnwrap(ArcExtensionsReviewController.current)
        await review.prepareTask?.value
        return review
    }

    func host(_ profile: ProfileID) throws -> ExtensionHost { try XCTUnwrap(browser.context(for: profile)?.profile.extensions) }

    func workProfile() throws -> ProfileID {
        let id = try XCTUnwrap(browser.state.orderedProfiles.first { $0.name == "Work" }?.id)
        profileIDs.insert(id.rawValue)
        return id
    }

    /// Every file in a profile's installed packages, relative to the packages folder's children.
    func packageFiles(_ profile: ProfileID) throws -> [String] {
        let packages = try XCTUnwrap(browser.context(for: profile)?.profile.extensionsDirectory.appending(path: "packages"))
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(atPath: packages.path))
        return enumerator.compactMap { ($0 as? String)?.split(separator: "/").dropFirst().joined(separator: "/") }.filter { !$0.isEmpty }.sorted()
    }

    func assertOffWithNothingAllowed(_ id: ExtensionID, in profile: ProfileID, file: StaticString = #filePath, line: UInt = #line) async throws {
        let host = try host(profile)
        let item = try XCTUnwrap(host.installedExtension(id), file: file, line: line)
        XCTAssertFalse(item.isEnabled, "\(item.displayName) is off", file: file, line: line)
        XCTAssertFalse(item.isLoaded, "\(item.displayName) is not running", file: file, line: line)
        XCTAssertFalse(item.allowsPrivateBrowsing, file: file, line: line)
        let report = try await host.capabilityReport(for: id)
        XCTAssertFalse(report.permissions.isEmpty && report.hostAccess.isEmpty, file: file, line: line)
        for permission in report.permissions { XCTAssertEqual(permission.status, .notDecided, permission.name, file: file, line: line) }
        for access in report.hostAccess { XCTAssertEqual(access.status, .notDecided, access.pattern, file: file, line: line) }
    }

    // MARK: Found, listed and brought over

    func testTheSummaryOffersArcsExtensionsAndBringOverCopiesTheTickedOnesTurnedOff() async throws {
        try writeArcFolder()
        let home = window.profileID
        let requests = server.requests.count
        guard case .imported = try await importFromArc() else { return XCTFail("imported") }
        let work = try workProfile()
        XCTAssertEqual(window.sidebar.noticeView.text?.hasSuffix(" 4 extensions found."), true, window.sidebar.noticeView.text ?? "")
        XCTAssertEqual(window.sidebar.noticeView.choiceTitles, ["Undo", "Review…", ArcMoveCheckIn.buttonTitle])
        XCTAssertTrue(try host(home).installedExtensions.isEmpty, "nothing is installed before Bring Over")
        XCTAssertTrue(window.sidebar.noticeView.choose(ArcMoveCheckIn.buttonTitle))
        XCTAssertEqual(window.sidebar.noticeView.choiceTitles, ["Undo", "Review…", ArcMoveCheckIn.buttonTitle],
                       "How Did It Go? keeps the summary's Undo and Review…")
        try XCTUnwrap(ArcMoveCheckInController.current).close()

        let review = try await review()
        XCTAssertEqual(window.sidebar.noticeView.choiceTitles, ["Undo", ArcMoveCheckIn.buttonTitle],
                       "choosing Review… keeps the import's Undo and its check-in")
        XCTAssertEqual(window.sidebar.noticeView.text?.hasSuffix(" 4 extensions found."), true)
        try saveViewScreenshot("arc-extensions-review", view: try XCTUnwrap(review.window?.contentView))
        XCTAssertEqual(review.rows.map { ArcExtensionsReviewController.title($0) },
                       ["Notepad  2.0", "Quiet Pages  1.10.0", "Vault Keeper  4.2.0", "App Bridge  0.3"])
        XCTAssertEqual(review.rows.map(\.ticked), [true, true, true, true], "every row starts ticked")
        XCTAssertEqual(review.rows.map(\.offer.profileID), [home, home, home, work])
        let vault = ArcExtensionsReviewController.details(review.rows[2])
        XCTAssertTrue(vault.contains { $0.hasPrefix("Won’t work in Loon:") && $0.contains("offscreen") }, "\(vault)")
        XCTAssertTrue(vault.contains("Left behind, Chrome only: Chrome Web Store signing data (_metadata) and updates from the Chrome Web Store"), "\(vault)")
        XCTAssertTrue(ArcExtensionsReviewController.details(review.rows[1]).contains("Only the newest version is copied; 1 older one stays in Arc."))
        XCTAssertTrue(ArcExtensionsReviewController.details(review.rows[3]).contains("Left behind, Chrome only: native messaging with apps on this Mac"))
        XCTAssertEqual(review.findings.unreadable.map(\.id), [Self.broken])

        review.setTicked(false, id: Self.notes, profile: home)
        let outcome = await review.bringOver()
        XCTAssertEqual(outcome.failed, [:])
        XCTAssertEqual(outcome.installed.count, 3)
        XCTAssertNil(ArcExtensionsReviewController.current, "the list closes")
        XCTAssertEqual(window.sidebar.noticeView.text,
                       "Brought over 3 extensions from Arc, turned off with nothing allowed. Turn each on in Settings > Extensions.")
        XCTAssertEqual(window.sidebar.noticeView.choiceTitles, ["Undo", "Open Extensions"], "Undo lasts its 30 seconds")
        XCTAssertEqual(server.requests.count, requests, "nothing was fetched")

        let homeItems = try host(home).installedExtensions
        XCTAssertEqual(homeItems.map(\.displayName).sorted(), ["Quiet Pages", "Vault Keeper"], "the unticked notepad stays in Arc")
        XCTAssertEqual(homeItems.first { $0.displayName == "Quiet Pages" }?.version, "1.10.0")
        XCTAssertEqual(homeItems.first { $0.displayName == "Vault Keeper" }?.origin,
                       ExtensionOrigin(browser: "arc", id: Self.password, version: "4.2.0"))
        XCTAssertEqual(try host(work).installedExtensions.map(\.displayName), ["App Bridge"], "Work's extension goes into Work")
        for item in homeItems { try await assertOffWithNothingAllowed(item.id, in: home) }
        for item in try host(work).installedExtensions { try await assertOffWithNothingAllowed(item.id, in: work) }

        let files = try packageFiles(home)
        XCTAssertFalse(files.contains { $0.hasPrefix("_metadata") }, "\(files)")
        XCTAssertTrue(files.contains("background-1.10.0.html"))
        XCTAssertFalse(files.contains("background-1.9.0.html"), "only the newest version is copied")
        XCTAssertTrue(FileManager.default.fileExists(atPath: arc.appending(path: "\(folder("Default", Self.password, "4.2.0_0"))/_metadata/verified_contents.json").path),
                      "Arc's folder is left as it was")
        try await saveScreenshot("arc-extensions-brought-over")
    }

    /// Intent: the welcome said how many extensions it found, while the only way to them was a card in the sidebar that
    /// leaves after 30 seconds.
    func testTheWelcomesArcResultReviewsTheExtensionsItFoundUntilTheyComeOver() async throws {
        try writeArcFolder()
        let welcome = browser.showWelcome(in: window, appIcon: AppIconController(defaults: nil, iconsDirectory: nil))
        defer { welcome.close() }
        await welcome.bringArcOver(in: window)
        profileIDs.insert(try workProfile().rawValue)
        window.sidebar.noticeView.hide()
        welcome.toggleDetails()
        XCTAssertTrue(welcome.resultDetails.stringValue.hasSuffix("4 extensions found."), welcome.resultDetails.stringValue)
        try saveViewScreenshot("welcome-1-arc-extensions", view: try XCTUnwrap(welcome.window?.contentView))

        welcome.reviewButton.performClick(nil)
        let cancelled = try XCTUnwrap(ArcExtensionsReviewController.current)
        XCTAssertEqual(cancelled.rows.map(\.offer.found.name), ["Notepad", "Quiet Pages", "Vault Keeper", "App Bridge"])
        cancelled.cancelButton.performClick(nil)
        XCTAssertNil(ArcExtensionsReviewController.current)
        XCTAssertFalse(welcome.reviewButton.isHidden, "cancelling the list keeps the way back to it")

        welcome.reviewButton.performClick(nil)
        let review = try XCTUnwrap(ArcExtensionsReviewController.current)
        let outcome = await review.bringOver()
        XCTAssertEqual(outcome.installed.count, 4)
        XCTAssertTrue(welcome.reviewButton.isHidden, "nothing is left to review")

        // The next result in the same welcome is not Arc's.
        let bookmarks = dataDirectory.appending(path: "bookmarks.html")
        try """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <DL><p>
        <DT><A HREF="\(server.url("/page/one").absoluteString)">One</A>
        </DL><p>
        """.write(to: bookmarks, atomically: true, encoding: .utf8)
        ArcImportController.previewHandler = { _ in true }
        defer { ArcImportController.previewHandler = nil }
        welcome.importBookmarks(at: bookmarks, in: window)
        XCTAssertEqual(welcome.resultTitle.stringValue, "Your bookmarks are here")
        XCTAssertTrue(welcome.reviewButton.isHidden, "a bookmarks file holds no extensions")
    }

    // MARK: Importing again

    /// Importing Arc into a Chromium profile's window brings Arc's extensions into that profile as Arc ran them, with
    /// Chromium's reading of what they ask for (the Chromium extensions brief: copied as is, not converted). Chromium
    /// runs Manifest V3 only, so the Manifest V2 one is shown and left unticked.
    func testArcsExtensionsForAChromiumProfileComeOverAsTheyAreTurnedOff() async throws {
        try writeArcFolder()
        let chromium = try XCTUnwrap(window.createProfile(engine: .chromium))
        profileIDs.insert(chromium.rawValue)
        XCTAssertEqual(window.profileID, chromium)
        guard case .imported = try await importFromArc() else { return XCTFail("imported") }
        let work = try workProfile()
        XCTAssertEqual(browser.state.profiles[work]?.engine, .webkit)
        let text = try XCTUnwrap(window.sidebar.noticeView.text)
        XCTAssertTrue(text.hasSuffix(" 4 extensions found."), text)

        let review = try await review()
        XCTAssertEqual(review.rows.map { ArcExtensionsReviewController.title($0) },
                       ["Notepad  2.0", "Quiet Pages  1.10.0", "Vault Keeper  4.2.0", "App Bridge  0.3"])
        XCTAssertEqual(review.rows.map(\.offer.profileID), [chromium, chromium, chromium, work])
        XCTAssertEqual(review.rows.map(\.ticked), [true, false, true, true])
        XCTAssertEqual(ArcExtensionsReviewController.details(review.rows[1]).first,
                       "Can’t bring this over: Chromium no longer runs Manifest V2 extensions.")
        let vault = ArcExtensionsReviewController.details(review.rows[2])
        XCTAssertFalse(vault.contains { $0.hasPrefix("Won’t work in Loon:") }, "Chromium runs offscreen documents: \(vault)")
        try saveViewScreenshot("arc-extensions-review-chromium", view: try XCTUnwrap(review.window?.contentView))

        let outcome = await review.bringOver()
        XCTAssertEqual(outcome.failed, [:])
        XCTAssertEqual(outcome.installed.count, 3)
        let store = try XCTUnwrap(browser.context(for: chromium)?.profile.extensionStore)
        XCTAssertTrue(store is ChromiumExtensionHost)
        XCTAssertEqual(store.installedExtensions.map(\.displayName).sorted(), ["Notepad", "Vault Keeper"])
        for item in store.installedExtensions {
            XCTAssertFalse(item.isEnabled, item.displayName)
            XCTAssertFalse(item.isLoaded, item.displayName)
            let report = try await store.capabilityReport(for: item.id)
            for permission in report.permissions { XCTAssertEqual(permission.status, .notDecided, permission.name) }
            for access in report.hostAccess { XCTAssertEqual(access.status, .notDecided, access.pattern) }
        }
        let vaultCopy = try XCTUnwrap(store.installedExtensions.first { $0.displayName == "Vault Keeper" })
        let package = try XCTUnwrap((store as? ChromiumExtensionHost)?.packageFolder(vaultCopy.id))
        let arcPackage = arc.appending(path: folder("Default", Self.password, "4.2.0_0"))
        for file in ["manifest.json", "worker.js"] {
            XCTAssertEqual(try Data(contentsOf: package.appending(path: file)), try Data(contentsOf: arcPackage.appending(path: file)),
                           "\(file) is copied as it is")
        }
    }

    func testARepeatSkipsWhatCameOverAndOffersANewerVersionAsAnUpdateInPlace() async throws {
        try writeArcFolder()
        let home = window.profileID
        _ = try await importFromArc()
        profileIDs.insert(try workProfile().rawValue)
        let first = try await review()
        first.setTicked(false, id: Self.notes, profile: home)
        await first.bringOver()
        let blocker = try XCTUnwrap(try host(home).installedExtensions.first { $0.displayName == "Quiet Pages" })
        // The person turned the earlier copy on and allowed it a site, so the update replaces a running extension.
        try await host(home).setHostAccess("https://ads.example/*", .grant(), for: blocker.id)
        try await host(home).setPermission("storage", .grant(), for: blocker.id)
        try await host(home).enable(blocker.id)
        XCTAssertEqual(try host(home).installedExtension(blocker.id)?.isLoaded, true)

        let again = try await importFromArc()
        XCTAssertEqual(again, .nothingNew)
        XCTAssertEqual(window.sidebar.noticeView.text, "Everything in Arc’s sidebar is already in Loon. 1 extension found.")
        XCTAssertEqual(ArcImportController.lastExtensionFindings?.offers.map(\.found.id), [Self.notes], "only the one left behind")

        try writeBlocker("1.11.0")
        let third = try await importFromArc()
        XCTAssertEqual(third, .nothingNew)
        XCTAssertEqual(window.sidebar.noticeView.text, "Everything in Arc’s sidebar is already in Loon. 2 extensions found, including 1 update.")
        let second = try await review()
        XCTAssertEqual(second.rows.map { ArcExtensionsReviewController.title($0) },
                       ["Notepad  2.0", "Quiet Pages  1.11.0, an update from 1.10.0"])
        second.setTicked(false, id: Self.notes, profile: home)
        let outcome = await second.bringOver()
        XCTAssertEqual(outcome.updated, [blocker.id], "the update replaces the copy brought over before, under the same id")
        XCTAssertEqual(outcome.installed, [])
        XCTAssertEqual(window.sidebar.noticeView.text,
                       "Brought over 1 extension from Arc, turned off with nothing allowed. 1 replaced an older copy. Turn each on in Settings > Extensions.")
        let items = try host(home).installedExtensions
        XCTAssertEqual(items.filter { $0.displayName == "Quiet Pages" }.map(\.version), ["1.11.0"], "no second copy")
        try await assertOffWithNothingAllowed(blocker.id, in: home)
        let files = try packageFiles(home)
        XCTAssertTrue(files.contains("background-1.11.0.html"))
        XCTAssertFalse(files.contains("background-1.10.0.html"), "the older package is gone")
    }

    // MARK: Turning it on

    func testAnExtensionFromArcOpensTheSameReviewInLoonExtensions() async throws {
        try writeArcFolder()
        let home = window.profileID
        _ = try await importFromArc()
        profileIDs.insert(try workProfile().rawValue)
        let review = try await review()
        for id in [Self.notes, Self.blocker] { review.setTicked(false, id: id, profile: home) }
        review.setTicked(false, id: Self.bridge, profile: try workProfile())
        await review.bringOver()
        let vault = try XCTUnwrap(try host(home).installedExtensions.first)

        let settings = ExtensionsSettingsController.show(for: browser, profile: home)
        await settings.refreshTask?.value
        try XCTUnwrap(settings.rows.first).reviewButton.performClick(nil)
        XCTAssertEqual(settings.reviewingID, vault.id, "an extension from Arc that is off with nothing decided waits for its review")
        try saveViewScreenshot("arc-extension-in-settings", view: try XCTUnwrap(settings.window?.contentView))
        let storage = try XCTUnwrap(settings.reviewSwitches["storage"])
        XCTAssertEqual(storage.state, .off, "nothing is switched on for the person")
        XCTAssertEqual(try host(home).installedExtension(vault.id)?.isEnabled, false)
        storage.performClick(nil)
        await settings.approveReview()
        XCTAssertNil(settings.lastError)
        let report = try await host(home).capabilityReport(for: vault.id)
        XCTAssertEqual(report.permissions.first { $0.name == "storage" }?.status, .granted)
        XCTAssertEqual(report.hostAccess.first?.status, .notDecided, "only what was switched on")
        XCTAssertEqual(try host(home).installedExtension(vault.id)?.isEnabled, true, "on once the person turns it on")
    }
}
