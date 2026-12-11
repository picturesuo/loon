// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonCoreTestSupport
import XCTest
@testable import LoonBrowser

/// One click brings Arc over from Arc's own folder (the one-click Arc import asked for when Loon set out to replace
/// Arc): the sidebar's one-time offer, File > Import from Arc and the launcher, the summary and its Undo, in the
/// hidden browser. The Arc folder is invented, written inside the test's own library folder; its links point at the
/// fixture server, whose request log shows that the import opened no page.
@MainActor
final class ArcFolderImportTests: ShellTestCase {
    override var startsWithBlankTab: Bool { false }
    override var arcDirectory: URL? { dataDirectory.appending(path: "Arc", directoryHint: .isDirectory) }

    override func tearDown() async throws {
        ArcImportController.chooseArcFolderOverride = nil
        ArcImportController.savingRetryDelay = .seconds(1)
        ArcImportController.resetForTesting()
        try await super.tearDown()
    }

    func tab(_ id: String, _ path: String, _ title: String, custom: String? = nil) -> [String: Any] {
        ["id": id, "title": custom ?? NSNull(), "childrenIds": [String](),
         "data": ["tab": ["savedURL": server.url("/page/\(path)").absoluteString, "savedTitle": title, "timeLastActiveAt": 790_000_000.0]]]
    }

    /// Two profiles, three spaces, favorites, a folder, Today tabs, an easel and an archived tab.
    func writeArcFolder(extraPinned: [[String: Any]] = []) throws {
        let work: [String: Any] = ["custom": ["_0": ["directoryBasename": "Profile 1"]]]
        let spaces: [[String: Any]] = [
            ["id": "S1", "title": "Home", "profile": ["default": true], "containerIDs": ["pinned", "P1", "unpinned", "U1"],
             "customInfo": ["iconType": ["emoji_v2": "🏠"]]],
            ["id": "S2", "title": "Reading", "profile": ["default": true],
             "newContainerIDs": [["pinned": [String: Any]()], "P2", ["unpinned": [String: Any]()], "U2"]],
            ["id": "S3", "title": "Clients", "profile": work, "containerIDs": ["pinned", "P3", "unpinned", "U3"]],
        ]
        var items: [[String: Any]] = [
            ["id": "P1", "childrenIds": ["F1", "E1"] + extraPinned.map { $0["id"] as! String },
             "data": ["itemContainer": ["containerType": ["spaceItems": ["_0": "S1"]]]]],
            ["id": "F1", "title": "Projects", "childrenIds": ["T1"], "data": ["list": [String: Any]()]],
            tab("T1", "arc-docs", "Docs page", custom: "Docs"),
            ["id": "E1", "title": "Board", "childrenIds": [String](), "data": ["easel": [String: Any]()]],
            ["id": "U1", "childrenIds": ["T2"], "data": ["itemContainer": [String: Any]()]],
            tab("T2", "arc-inbox", "Inbox"),
            ["id": "P2", "childrenIds": ["T3"], "data": ["itemContainer": [String: Any]()]],
            tab("T3", "arc-news", "News"),
            ["id": "U2", "childrenIds": [String](), "data": ["itemContainer": [String: Any]()]],
            ["id": "P3", "childrenIds": ["T4"], "data": ["itemContainer": [String: Any]()]],
            tab("T4", "arc-board", "Board"),
            ["id": "U3", "childrenIds": [String](), "data": ["itemContainer": [String: Any]()]],
            ["id": "FD", "childrenIds": ["T5"], "data": ["itemContainer": [String: Any]()]],
            tab("T5", "arc-music", "Music"),
            ["id": "FW", "childrenIds": ["T6"], "data": ["itemContainer": [String: Any]()]],
            tab("T6", "arc-tracker", "Tracker"),
        ]
        items += extraPinned
        func alternating(_ objects: [[String: Any]]) -> [Any] { objects.flatMap { [$0["id"]!, $0] } }
        let sidebar: [String: Any] = ["sidebar": ["containers": [
            ["global": [String: Any]()],
            ["spaces": alternating(spaces), "items": alternating(items), "topAppsContainerIDs": [["default": true], "FD", work, "FW"]],
        ]]]
        let folder = try XCTUnwrap(arcDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "User Data"), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: sidebar).write(to: folder.appending(path: "StorableSidebar.json"))
        let archived = tab("A1", "arc-closed", "Closed")
        try JSONSerialization.data(withJSONObject: ["items": ["A1", ["reason": "manual", "archivedAt": 790_000_000.0,
                                                                     "source": ["space": ["_0": "S2"]], "sidebarItem": archived]]])
            .write(to: folder.appending(path: "StorableArchiveItems.json"))
        try JSONSerialization.data(withJSONObject: ["profile": ["info_cache": ["Profile 1": ["name": "Work"]]]])
            .write(to: folder.appending(path: "User Data/Local State"))
    }

    func titles(_ container: Container) -> [String] {
        var lines: [String] = []
        func walk(_ parent: NodeID?, _ depth: Int) {
            for node in browser.state.children(of: container, parent: parent) {
                lines.append(String(repeating: "  ", count: depth) + node.displayTitle)
                if node.kind == .folder { walk(node.id, depth + 1) }
            }
        }
        walk(nil, 0)
        return lines
    }

    func waitForOutcome() async throws -> ArcImportController.FolderOutcome {
        try await wait("the Arc import to finish") { ArcImportController.lastFolderOutcome != nil }
        return try XCTUnwrap(ArcImportController.lastFolderOutcome)
    }

    func resetOutcome() { ArcImportController.resetForTesting() }

    // MARK: The offer

    func testTheOfferShowsOnceAndStaysDismissedAcrossARelaunch() async throws {
        XCTAssertNil(window.sidebar.noticeView.text, "no offer without Arc's sidebar file")
        try writeArcFolder()
        try relaunch()
        XCTAssertEqual(window.sidebar.noticeView.text, "Bring over your Arc spaces, tabs and favorites")
        XCTAssertEqual(window.sidebar.noticeView.choiceTitles, ["Bring Over", "Not Now"])
        let second = browser.openWindow()
        XCTAssertNil(second.sidebar.noticeView.text, "one window shows the offer at a time")

        XCTAssertTrue(window.sidebar.noticeView.choose("Not Now"))
        XCTAssertNil(window.sidebar.noticeView.text)
        XCTAssertTrue(browser.store.answeredArcOffer)
        try relaunch()
        XCTAssertNil(window.sidebar.noticeView.text, "a dismissed offer does not come back")
        XCTAssertEqual(browser.state.profiles.count, 1, "Not Now imports nothing")
    }

    func testBringOverImportsAndTheOfferNeverReturns() async throws {
        try writeArcFolder()
        try relaunch()
        resetOutcome()
        let requests = server.requests.count
        XCTAssertTrue(window.sidebar.noticeView.choose("Bring Over"))
        guard case .imported = try await waitForOutcome() else { return XCTFail("imported") }
        XCTAssertEqual(server.requests.count, requests, "no page was loaded")
        try relaunch()
        XCTAssertNotEqual(window.sidebar.noticeView.text, ArcImportController.offerText)
    }

    // MARK: File > Import from Arc

    func testFileMenuBringsProfilesSpacesAndItemsOverWithASummaryAndUndo() async throws {
        try writeArcFolder()
        resetOutcome()
        let home = window.profileID
        let before = browser.state
        let requests = server.requests.count

        try performMenu("File", "Import from Arc")
        let outcome = try await waitForOutcome()
        guard case .imported(let counts) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(counts.spaces, 3)
        XCTAssertEqual(server.requests.count, requests, "no page was loaded")

        let state = browser.state
        // The space strip lists the new spaces after the profile's own, and the first imported one shows.
        XCTAssertEqual(state.spaces(in: home).map(\.name), before.spaces(in: home).map(\.name) + ["Home", "Reading"])
        XCTAssertEqual(state.spaces[window.spaceID]?.name, "Home")
        XCTAssertEqual(state.spaces[window.spaceID]?.icon, "🏠")
        XCTAssertEqual(titles(.kept(window.spaceID)), ["Projects", "  Docs"])
        XCTAssertEqual(titles(.temporary(window.spaceID)), ["Inbox"])
        XCTAssertEqual(titles(.favorites(home)), ["Music"])
        XCTAssertEqual(state.archiveEntries(in: home).map(\.title), ["Closed"])
        // Arc's other profile is a Loon profile, in File > Profiles.
        profileIDs.formUnion(state.profiles.keys.map(\.rawValue))
        let work = try XCTUnwrap(state.orderedProfiles.last)
        XCTAssertEqual(work.name, "Work")
        XCTAssertEqual(state.spaces(in: work.id).map(\.name), ["Clients"])
        XCTAssertEqual(titles(.favorites(work.id)), ["Tracker"])
        let menu = try XCTUnwrap(MainMenu.make().item(withTitle: "File")?.submenu?.item(withTitle: "Profiles")?.submenu as? WindowMenu)
        menu.rebuild(for: window)
        XCTAssertTrue(menu.items.map(\.title).contains("Work"))

        let notice = try XCTUnwrap(window.sidebar.noticeView.text)
        XCTAssertEqual(notice, "Brought over 1 profile, 3 spaces, 2 favorites, 4 tabs and 1 folder, and 1 archived tab from Arc. "
                       + "Skipped 1 easel. Save easels in Arc with Library > Easels > Export All Easels.")
        XCTAssertEqual(window.sidebar.noticeView.actionTitle, "Undo")

        // Undo takes back everything in one change, and the window shows the space it showed before.
        window.sidebar.noticeView.actionButton.performClick(nil)
        try await wait("Undo") { self.window.sidebar.noticeView.text?.hasPrefix("Removed what Loon brought over from Arc.") == true }
        XCTAssertEqual(browser.state.profiles, before.profiles)
        XCTAssertEqual(browser.state.spaces, before.spaces)
        XCTAssertEqual(browser.state.nodes, before.nodes)
        XCTAssertEqual(browser.state.archive, before.archive)
        XCTAssertEqual(window.spaceID, before.selectedSpaceID)
        XCTAssertTrue(window.sidebar.noticeView.text?.hasPrefix("Removed what Loon brought over from Arc.") == true)
    }

    func testImportingAgainAddsOnlyWhatIsNewAndSaysSo() async throws {
        try writeArcFolder()
        resetOutcome()
        try performMenu("File", "Import from Arc")
        _ = try await waitForOutcome()
        let imported = browser.state

        resetOutcome()
        try performMenu("File", "Import from Arc")
        let again = try await waitForOutcome()
        XCTAssertEqual(again, .nothingNew)
        XCTAssertEqual(window.sidebar.noticeView.text, "Everything in Arc’s sidebar is already in Loon.")
        XCTAssertEqual(browser.state.nodes, imported.nodes)

        try writeArcFolder(extraPinned: [tab("T9", "arc-new", "New")])
        resetOutcome()
        try performMenu("File", "Import from Arc")
        guard case .imported(let counts) = try await waitForOutcome() else { return XCTFail("imported") }
        XCTAssertEqual(counts.pinnedTabs, 1)
        XCTAssertEqual(counts.alreadyImported, 8)
        // The library's own first space is also called "Home"; the imported one comes after it.
        let home = try XCTUnwrap(browser.state.spaces(in: window.profileID).last { $0.name == "Home" })
        XCTAssertEqual(titles(.kept(home.id)), ["Projects", "  Docs", "New"])
    }

    func testTheLauncherCommandImports() async throws {
        try writeArcFolder()
        resetOutcome()
        XCTAssertTrue(window.launcherCommands.contains(.importFromArc))
        window.perform(.importFromArc)
        guard case .imported = try await waitForOutcome() else { return XCTFail("imported") }
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
        XCTAssertEqual(browser.state.profiles.count, 2)
    }

    func testASidebarArcIsSavingIsReadAgainOnceThenRefused() async throws {
        try writeArcFolder()
        ArcImportController.savingRetryDelay = .milliseconds(10)
        let file = try XCTUnwrap(arcDirectory).appending(path: "StorableSidebar.json")
        let whole = try Data(contentsOf: file)
        try whole.prefix(whole.count / 2).write(to: file)
        resetOutcome()
        let before = browser.state
        try performMenu("File", "Import from Arc")
        let outcome = try await waitForOutcome()
        XCTAssertEqual(outcome, .refused("Arc is saving its sidebar; try again in a moment."))
        XCTAssertEqual(browser.state, before)
        XCTAssertEqual(window.sidebar.noticeView.text, "Arc is saving its sidebar; try again in a moment.")
    }

    func testWithoutArcsFolderTheImportPointsToTheExportFile() async throws {
        resetOutcome()
        try performMenu("File", "Import from Arc")
        guard case .refused(let text) = try await waitForOutcome() else { return XCTFail("refused") }
        XCTAssertTrue(text.contains("isn’t on this Mac"), text)
        XCTAssertEqual(browser.state.profiles.count, 1)
    }

    // MARK: Sign-ins

    /// Rows of each Arc profile's invented Cookies database. The fixture server is 127.0.0.1, so its row is a sign-in
    /// its /cookie page shows when it is sent.
    func writeCookies() throws {
        let folder = try XCTUnwrap(arcDirectory)
        let later = ArcCookiesFixture.chromium(Date().addingTimeInterval(30 * 86_400))
        let earlier = ArcCookiesFixture.chromium(Date().addingTimeInterval(-86_400))
        typealias Row = ArcCookiesFixture.Row
        try ArcCookiesFixture(version: 24, rows: [
            Row(host: "127.0.0.1", name: "arc_session", value: "signed-in", expires: later, httpOnly: true, sameSite: 1),
            Row(host: ".example.test", name: "pref", value: "from-arc", expires: later, secure: true, sameSite: 2),
            Row(host: "old.test", name: "gone", value: "1", expires: earlier),
            Row(host: "bad.test", name: "broken", value: "", rawEncrypted: Data("v10broken".utf8), expires: later),
            Row(host: ".google.com", name: "SID", value: "stays-in-arc", expires: later, secure: true),
        ]).write(to: folder.appending(path: "User Data/Default/Cookies"))
        try ArcCookiesFixture(version: 23, rows: [
            Row(host: ".work.test", name: "sid", value: "w", expires: later, secure: true, sameSite: 0),
        ]).write(to: folder.appending(path: "User Data/Profile 1/Cookies"))
    }

    /// A stand-in for the Keychain that answers `answer` and counts the requests.
    final class KeychainStandIn: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var requests: Int { lock.withLock { count } }
        func source(_ answer: ArcSafeStorageAnswer) -> ArcSafeStorage {
            ArcSafeStorage { [self] in
                lock.withLock { count += 1 }
                return answer
            }
        }
    }

    func cookies(in profile: ProfileID) async throws -> [HTTPCookie] {
        let context = try XCTUnwrap(browser.context(for: profile))
        return await context.profile.dataStore.httpCookieStore.allCookies().sorted { ($0.domain, $0.name) < ($1.domain, $1.name) }
    }

    func scratchCopies() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path(percentEncoded: false))) ?? [])
            .filter { $0.hasPrefix("arc-cookies-") }
    }

    func testSignInsComeOverAfterOneKeychainRequestAndUndoRemovesExactlyThem() async throws {
        try writeArcFolder()
        try writeCookies()
        let keychain = KeychainStandIn()
        browser.arcSafeStorage = keychain.source(.password(ArcCookiesFixture.password))
        let home = window.profileID
        // A sign-in Loon already has for the same name, domain and path stays as it is.
        let own = try XCTUnwrap(HTTPCookie(properties: [.name: "pref", .value: "loon-own", .domain: ".example.test", .path: "/",
                                                         .secure: "TRUE", .expires: Date().addingTimeInterval(86_400)]))
        await window.context.profile.dataStore.httpCookieStore.setCookie(own)
        resetOutcome()

        try performMenu("File", "Import from Arc")
        guard case .imported = try await waitForOutcome() else { return XCTFail("imported") }
        XCTAssertEqual(keychain.requests, 1, "macOS is asked once")
        XCTAssertEqual(scratchCopies(), [], "the copies of Arc's cookie files are deleted")
        XCTAssertEqual(ArcImportController.lastSignInOutcome,
                       .imported(added: ["127.0.0.1": 1, "work.test": 1], alreadyInLoon: 1, leftOut: 2, leftInArc: 1))

        let homeCookies = try await cookies(in: home)
        XCTAssertEqual(homeCookies.map { "\($0.domain) \($0.name)=\($0.value)" },
                       [".example.test pref=loon-own", "127.0.0.1 arc_session=signed-in"])
        let session = try XCTUnwrap(homeCookies.first { $0.name == "arc_session" })
        XCTAssertEqual(session.path, "/")
        XCTAssertTrue(session.isHTTPOnly)
        XCTAssertFalse(session.isSecure)
        XCTAssertEqual(session.sameSitePolicy, .sameSiteLax)
        XCTAssertEqual(try XCTUnwrap(session.expiresDate).timeIntervalSinceNow, 30 * 86_400, accuracy: 120)
        let work = try XCTUnwrap(browser.state.orderedProfiles.last).id
        profileIDs.insert(work.rawValue)
        let workCookies = try await cookies(in: work)
        XCTAssertEqual(workCookies.map { "\($0.domain) \($0.name)=\($0.value)" }, [".work.test sid=w"])
        XCTAssertTrue(try XCTUnwrap(workCookies.first).isSecure)
        XCTAssertNil(try XCTUnwrap(workCookies.first).sameSitePolicy, "SameSite=None goes without the attribute")

        XCTAssertEqual(window.sidebar.noticeView.text,
                       "Brought over 1 profile, 3 spaces, 2 favorites, 4 tabs and 1 folder, and 1 archived tab from Arc. "
                       + "Skipped 1 easel. Save easels in Arc with Library > Easels > Export All Easels. "
                       + "Brought over sign-ins for 2 sites (127.0.0.1 and work.test). Some sites may ask you to sign in again. "
                       + "Google sign-ins stayed in Arc, so Google won’t sign you out there; sign in to Google once in Loon.")
        // The site sees the sign-in.
        _ = try await openTab("/cookie", title: "Cookie arc_session=signed-in")

        window.sidebar.noticeView.actionButton.performClick(nil)
        try await wait("Undo") { self.window.sidebar.noticeView.text?.hasPrefix("Removed what Loon brought over from Arc.") == true }
        let afterUndo = try await cookies(in: home)
        XCTAssertEqual(afterUndo.map { "\($0.domain) \($0.name)=\($0.value)" }, [".example.test pref=loon-own"],
                       "Undo removes the imported sign-ins and keeps Loon's own")
        XCTAssertNil(browser.state.profiles[work])
    }

    func testDenyImportsTheRestAndAnotherImportBringsOnlyTheSignIns() async throws {
        try writeArcFolder()
        try writeCookies()
        let keychain = KeychainStandIn()
        browser.arcSafeStorage = keychain.source(.denied)
        resetOutcome()
        try performMenu("File", "Import from Arc")
        guard case .imported(let counts) = try await waitForOutcome() else { return XCTFail("imported") }
        XCTAssertEqual(counts.spaces, 3, "the sidebar comes over without the sign-ins")
        XCTAssertEqual(ArcImportController.lastSignInOutcome, .denied)
        XCTAssertTrue(window.sidebar.noticeView.text?.hasSuffix(" Sign-ins stayed in Arc, because macOS didn’t give Loon Arc’s key.") == true)
        let deniedCookies = try await cookies(in: window.profileID)
        XCTAssertEqual(deniedCookies, [])
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))

        // No item in the Keychain.
        browser.arcSafeStorage = keychain.source(.notFound)
        resetOutcome()
        try performMenu("File", "Import from Arc")
        let outcome = try await waitForOutcome()
        XCTAssertEqual(outcome, .nothingNew)
        XCTAssertEqual(window.sidebar.noticeView.text,
                       "Everything in Arc’s sidebar is already in Loon. Sign-ins stayed in Arc, because macOS has no key for them.")

        // Allowed this time: only the sign-ins are new, and Undo takes back only them.
        browser.arcSafeStorage = keychain.source(.password(ArcCookiesFixture.password))
        resetOutcome()
        let state = browser.state
        try performMenu("File", "Import from Arc")
        let allowedOutcome = try await waitForOutcome()
        XCTAssertEqual(allowedOutcome, .nothingNew)
        XCTAssertEqual(window.sidebar.noticeView.text,
                       "Everything in Arc’s sidebar is already in Loon. Brought over sign-ins for 3 sites (127.0.0.1, example.test, and work.test). "
                       + "Some sites may ask you to sign in again. "
                       + "Google sign-ins stayed in Arc, so Google won’t sign you out there; sign in to Google once in Loon.")
        let allowedCookies = try await cookies(in: window.profileID)
        XCTAssertEqual(allowedCookies.count, 2)
        window.sidebar.noticeView.actionButton.performClick(nil)
        try await wait("Undo") { self.window.sidebar.noticeView.text?.hasPrefix("Removed what Loon brought over from Arc.") == true }
        let undoneCookies = try await cookies(in: window.profileID)
        XCTAssertEqual(undoneCookies, [])
        XCTAssertEqual(browser.state.nodes, state.nodes, "the sidebar an earlier import brought stays")
        XCTAssertEqual(keychain.requests, 3, "each import asks once")
    }

    /// A hidden run never reads the person's Keychain: with no stand-in it counts the request and asks nothing, and
    /// the base test's teardown fails any test that leaves such a count.
    func testAHiddenRunNeverReachesTheRealKeychain() async throws {
        try writeArcFolder()
        try writeCookies()
        XCTAssertNil(browser.arcSafeStorage)
        resetOutcome()
        try performMenu("File", "Import from Arc")
        guard case .imported = try await waitForOutcome() else { return XCTFail("imported") }
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
        XCTAssertEqual(browser.refusedKeychainReads, 1)
        XCTAssertEqual(ArcImportController.lastSignInOutcome, .noKey)
        browser.refusedKeychainReads = 0
    }

    /// Chromium's SameSite values become WebKit's: an unset one is Lax, as Chromium treats it.
    func testEachSameSiteValueBecomesWebKitsOwn() throws {
        func policy(_ sameSite: ArcSignIns.SameSite) throws -> HTTPCookieStringPolicy? {
            try XCTUnwrap(ArcImportController.httpCookie(ArcSignIns.Cookie(
                name: "n", value: "v", domain: ".a.test", path: "/", expires: nil, isSecure: true, isHTTPOnly: false,
                sameSite: sameSite))).sameSitePolicy
        }
        XCTAssertEqual(try policy(.unspecified), .sameSiteLax)
        XCTAssertNil(try policy(.none))
        XCTAssertEqual(try policy(.lax), .sameSiteLax)
        XCTAssertEqual(try policy(.strict), .sameSiteStrict)
    }

    /// Without cookie files nothing is asked.
    func testNoCookieFilesAskNothing() async throws {
        try writeArcFolder()
        let keychain = KeychainStandIn()
        browser.arcSafeStorage = keychain.source(.password(ArcCookiesFixture.password))
        resetOutcome()
        try performMenu("File", "Import from Arc")
        guard case .imported = try await waitForOutcome() else { return XCTFail("imported") }
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
        XCTAssertEqual(keychain.requests, 0)
        XCTAssertEqual(ArcImportController.lastSignInOutcome, .noCookies)
    }

    /// The import sets sign-ins only into WebKit's store, so an Arc profile going into a Chromium profile's window
    /// is not read: with no other cookie file macOS is not asked, and the summary says the sign-ins stay in Arc.
    func testArcSignInsForAChromiumProfileStayInArcWithoutAKeychainRequest() async throws {
        try writeArcFolder()
        try writeCookies()
        try FileManager.default.removeItem(at: try XCTUnwrap(arcDirectory).appending(path: "User Data/Profile 1/Cookies"))
        let keychain = KeychainStandIn()
        browser.arcSafeStorage = keychain.source(.password(ArcCookiesFixture.password))
        let chromium = try XCTUnwrap(window.createProfile(engine: .chromium))
        profileIDs.insert(chromium.rawValue)
        XCTAssertEqual(window.profileID, chromium)
        resetOutcome()
        try performMenu("File", "Import from Arc")
        guard case .imported = try await waitForOutcome() else { return XCTFail("imported") }
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
        XCTAssertEqual(keychain.requests, 0)
        XCTAssertEqual(ArcImportController.lastSignInOutcome, .noCookies)
        let text = try XCTUnwrap(window.sidebar.noticeView.text)
        XCTAssertTrue(text.hasSuffix(" 1 Arc profile’s sign-ins stay in Arc: Loon can’t bring sign-ins into Chromium profiles yet."), text)
    }

    // MARK: Never the person's own Arc folder

    /// A library a test or a check opens never reaches the person's Arc folder: only a launch on the person's own
    /// library, or one naming `--arc-dir`, has one.
    func testOnlyThePersonsOwnLibraryHasAnArcFolder() throws {
        let home = URL(filePath: "/Users/example", directoryHint: .isDirectory)
        let defaults = LaunchOptions.defaults(home: home)
        XCTAssertEqual(defaults.arcDirectory?.path(percentEncoded: false), "/Users/example/Library/Application Support/Arc/")
        XCTAssertEqual(try LaunchOptions.parse([], defaults: defaults).arcDirectory, defaults.arcDirectory)
        XCTAssertNil(try LaunchOptions.parse(["--data-dir", "/tmp/loon-check"], defaults: defaults).arcDirectory)
        XCTAssertNil(try LaunchOptions.parse(["--background-check", "/tmp/r.json", "--data-dir", "/tmp/loon-check"],
                                             defaults: defaults).arcDirectory)
        XCTAssertEqual(try LaunchOptions.parse(["--data-dir", "/tmp/loon-check", "--arc-dir", "/tmp/arc-fixture"], defaults: defaults)
            .arcDirectory?.path(percentEncoded: false), "/tmp/arc-fixture")
        let plain = try BrowserApplication(dataDirectory: dataDirectory.appending(path: "other"), downloadsDirectory: downloadsDirectory,
                                           hidden: true)
        XCTAssertNil(plain.arcDirectory)
        profileIDs.formUnion(plain.state.profiles.keys.map(\.rawValue))
        plain.shutDown()
        XCTAssertFalse(try XCTUnwrap(arcDirectory).path(percentEncoded: false)
            .hasPrefix(FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Arc").path(percentEncoded: false)))
    }
}
