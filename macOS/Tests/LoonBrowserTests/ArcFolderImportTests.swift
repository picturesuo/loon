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
        ArcMoveCheckIn.openOverride = nil
        ArcMoveCheckIn.now = Date.init
        ArcMoveCheckInController.current?.close()
        try await super.tearDown()
    }

    func tab(_ id: String, _ path: String, _ title: String, custom: String? = nil) -> [String: Any] {
        ["id": id, "title": custom ?? NSNull(), "childrenIds": [String](),
         "data": ["tab": ["savedURL": server.url("/page/\(path)").absoluteString, "savedTitle": title, "timeLastActiveAt": 790_000_000.0]]]
    }

    /// Two profiles, three spaces and any `extraSpaces`, favorites, a folder, Today tabs, an easel and an archived tab.
    func writeArcFolder(extraPinned: [[String: Any]] = [], extraSpaces: [[String: Any]] = []) throws {
        let work: [String: Any] = ["custom": ["_0": ["directoryBasename": "Profile 1"]]]
        let spaces: [[String: Any]] = [
            ["id": "S1", "title": "Home", "profile": ["default": true], "containerIDs": ["pinned", "P1", "unpinned", "U1"],
             "customInfo": ["iconType": ["emoji_v2": "🏠"]]],
            ["id": "S2", "title": "Reading", "profile": ["default": true],
             "newContainerIDs": [["pinned": [String: Any]()], "P2", ["unpinned": [String: Any]()], "U2"]],
            ["id": "S3", "title": "Clients", "profile": work, "containerIDs": ["pinned", "P3", "unpinned", "U3"]],
        ] + extraSpaces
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
        // The friendlier offer asked for on Dec 18: a card with a title and one line, not the grey one-line banner.
        XCTAssertEqual(window.sidebar.noticeView.card,
                       NoticeView.Card(mark: .offer, title: "Moving from Arc?",
                                       message: "Bring your spaces, tabs and favorites over in one click."))
        XCTAssertEqual(window.sidebar.noticeView.text, "Moving from Arc? Bring your spaces, tabs and favorites over in one click.")
        XCTAssertEqual(window.sidebar.noticeView.choiceTitles, ["Bring Over", "Not Now"])
        window.commandBar?.close(restoringFocus: false)
        try await saveScreenshot("arc-offer", appearance: .aqua)
        try await saveScreenshot("arc-offer-dark", appearance: .darkAqua)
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

    // MARK: The welcome

    func testTheWelcomeBringsArcOverAndShowsWhatCameInPlaceOfTheChoices() async throws {
        try writeArcFolder()
        try relaunch()
        window.sidebar.noticeView.hide()
        let welcome = browser.showWelcome(in: window, appIcon: AppIconController(defaults: nil, iconsDirectory: nil))
        defer { welcome.close() }
        ArcImportController.offerIfNeeded(in: window)
        XCTAssertNil(window.sidebar.noticeView.text, "the sidebar's offer waits for the welcome")
        XCTAssertTrue(welcome.arcTile.isEnabled)
        resetOutcome()
        let before = browser.state

        await welcome.bringArcOver(in: window)
        XCTAssertTrue(welcome.showsResult)
        XCTAssertEqual(welcome.resultTitle.stringValue, "Arc is here")
        XCTAssertEqual(welcome.resultChips.titles, ["1 profile", "3 spaces", "2 favorites", "4 tabs", "1 folder", "1 archived"])
        XCTAssertFalse(welcome.undoButton.isHidden)
        XCTAssertEqual(window.spaceID, before.selectedSpaceID, "Home stays shown")
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
        let content = try XCTUnwrap(welcome.window?.contentView)
        welcome.toggleDetails()
        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            welcome.window?.appearance = NSAppearance(named: appearance)
            try saveViewScreenshot("welcome-1-arc-is-here\(suffix)", view: content)
        }

        welcome.undoButton.performClick(nil)
        try await wait("Undo") { !self.welcome(welcome, showsResult: true) }
        XCTAssertEqual(browser.state.spaces, before.spaces)
    }

    func testTheWelcomesUndoGoesOnceItsTimeEnds() async throws {
        try writeArcFolder()
        try relaunch()
        ArcImportController.undoSeconds = 1
        let welcome = browser.showWelcome(in: window, appIcon: AppIconController(defaults: nil, iconsDirectory: nil))
        defer { welcome.close() }
        await welcome.bringArcOver(in: window)
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
        XCTAssertFalse(welcome.undoButton.isHidden)
        try await wait("Undo's time to end") { welcome.undoButton.isHidden }
        XCTAssertTrue(welcome.showsResult, "what came over stays shown")
    }

    private func welcome(_ welcome: WelcomeWindowController, showsResult: Bool) -> Bool { welcome.showsResult == showsResult }

    func testStartFreshInTheWelcomeAnswersTheArcOffer() throws {
        try writeArcFolder()
        try relaunch()
        window.sidebar.noticeView.hide()
        let welcome = browser.showWelcome(in: window, appIcon: AppIconController(defaults: nil, iconsDirectory: nil))
        welcome.freshTile.performClick(nil)
        XCTAssertEqual(welcome.step, .makeItYours)
        XCTAssertTrue(browser.store.answeredArcOffer)
        welcome.close()
        XCTAssertNil(window.sidebar.noticeView.text, "the sidebar does not ask again")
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
        // The space strip lists the new spaces after the profile's own. The window stays on the space it showed,
        // Home on a first run, instead of jumping to Arc's first space.
        XCTAssertEqual(state.spaces(in: home).map(\.name), before.spaces(in: home).map(\.name) + ["Home", "Reading"])
        XCTAssertEqual(window.spaceID, before.selectedSpaceID)
        let arcHome = state.spaces(in: home)[before.spaces(in: home).count]
        XCTAssertEqual(arcHome.icon, "🏠")
        XCTAssertEqual(titles(.kept(home)), ["Projects", "  Docs", "News"], "both Arc spaces' pins, in one list")
        XCTAssertEqual(titles(.temporary(arcHome.id)), ["Inbox"])
        // A space Arc gave no emoji gets a picture, never its name's first letter.
        let reading = try XCTUnwrap(state.spaces(in: home).last)
        XCTAssertTrue(ArcImportController.importedSpaceSymbols.contains(reading.icon ?? ""), "\(reading.icon ?? "none")")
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
                       + "Skipped 1 easel.")
        XCTAssertEqual(window.sidebar.noticeView.choiceTitles, ["Undo", ArcMoveCheckIn.buttonTitle])
        // Drawn as a short card: the counts as chips, the rest and How Did It Go? folded under Details.
        XCTAssertEqual(window.sidebar.noticeView.card,
                       NoticeView.Card(mark: .done, title: "Arc is here", message: nil,
                                       chips: ["1 profile", "3 spaces", "2 favorites", "4 tabs", "1 folder", "1 archived"],
                                       details: "Skipped 1 easel."))
        XCTAssertFalse(window.sidebar.noticeView.detailsShown)
        window.commandBar?.close(restoringFocus: false)
        try await saveScreenshot("arc-summary", appearance: .aqua)
        try await saveScreenshot("arc-summary-dark", appearance: .darkAqua)
        window.sidebar.noticeView.detailsButton.performClick(nil)
        XCTAssertTrue(window.sidebar.noticeView.detailsShown)
        XCTAssertEqual(window.sidebar.noticeView.detailsButton.title, "Hide Details")
        try await saveScreenshot("arc-summary-details", appearance: .aqua)
        try await saveScreenshot("arc-summary-details-dark", appearance: .darkAqua)

        // Undo takes back everything in one change, and the window shows the space it showed before.
        XCTAssertTrue(window.sidebar.noticeView.choose("Undo"))
        try await wait("Undo") { self.window.sidebar.noticeView.text?.hasPrefix("Removed what Loon brought over from Arc.") == true }
        XCTAssertEqual(browser.state.profiles, before.profiles)
        XCTAssertEqual(browser.state.spaces, before.spaces)
        XCTAssertEqual(browser.state.nodes, before.nodes)
        XCTAssertEqual(browser.state.archive, before.archive)
        XCTAssertEqual(window.spaceID, before.selectedSpaceID)
        XCTAssertTrue(window.sidebar.noticeView.text?.hasPrefix("Removed what Loon brought over from Arc.") == true)
    }

    /// A space imported from Arc draws its Arc color, at the strength every space shares (the approved plan for Loon's
    /// space-switch animation: each space draws its own color).
    func testAnImportedSpaceDrawsItsArcColor() async throws {
        // Arc's green, whose hue is 60 × (2 + (0.3 − 0.2) / 0.5) = 132°.
        let green: [String: Any] = ["red": 0.2, "green": 0.7, "blue": 0.3, "alpha": 1, "colorSpace": "extendedSRGB"]
        try writeArcFolder(extraSpaces: [["id": "S9", "title": "Garden", "profile": ["default": true],
                                          "containerIDs": ["pinned", "P9", "unpinned", "U9"],
                                          "customInfo": ["windowTheme": ["primaryColorPalette": ["midTone": green]]]]])
        resetOutcome()
        window.sidebar.accessibilityDisplayOptions = { (false, false) }
        try performMenu("File", "Import from Arc")
        _ = try await waitForOutcome()
        let imported = try XCTUnwrap(browser.state.spaces.values.first { $0.name == "Garden" })
        window.show(space: imported.id)
        browser.setSidebarGlass(.tinted, in: window)
        XCTAssertTrue(browser.setSidebarStrength(0.33, in: window))
        let drawn = RGBAColor(window.sidebar.background.tint)
        XCTAssertEqual(drawn.hueDegrees, 132, accuracy: 1)
        XCTAssertEqual(drawn.alpha, 0.33, accuracy: 0.001)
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
        XCTAssertEqual(titles(.kept(window.profileID)), ["Projects", "  Docs", "News", "New"])
    }

    /// Intent: a space with a sun in Arc shows a sun in Loon too, not a T. Arc saves its sun as `sunny`. A new
    /// import brings it over; a library imported before that kept no icon gets it at its next launch, with no click;
    /// an icon the person set stays.
    func testArcsSymbolIconsComeOverAndReachALibraryImportedBefore() async throws {
        func space(_ id: String, _ title: String, icon: String) -> [String: Any] {
            ["id": id, "title": title, "profile": ["default": true], "containerIDs": [String](),
             "customInfo": ["iconType": ["icon": icon]]]
        }
        try writeArcFolder(extraSpaces: [space("S4", "Garden", icon: "leaf"), space("S5", "Tasks", icon: "sunny")])
        resetOutcome()
        try performMenu("File", "Import from Arc")
        guard case .imported = try await waitForOutcome() else { return XCTFail("imported") }
        let spaces = browser.state.spaces(in: window.profileID)
        let garden = try XCTUnwrap(spaces.first { $0.name == "Garden" }), tasks = try XCTUnwrap(spaces.first { $0.name == "Tasks" })
        XCTAssertEqual(tasks.icon, "sun.max.fill", "a new import")

        // As the earlier build's import left it, but for the icon the person has given Garden since.
        try browser.tryPerform([.setSpaceIcon(tasks.id, icon: nil), .setSpaceIcon(garden.id, icon: "🌻")])
        window.show(space: tasks.id)
        window.sidebar.noticeView.hide()
        window.commandBar?.close(restoringFocus: false)
        try await saveScreenshot("arc-symbol-earlier", appearance: .aqua)
        try await saveScreenshot("arc-symbol-earlier-dark", appearance: .darkAqua)
        try relaunch()
        try await wait("Arc's icon") { self.browser.state.spaces[tasks.id]?.icon != nil }
        XCTAssertEqual(browser.state.spaces[tasks.id]?.icon, "sun.max.fill", "a library already imported")
        XCTAssertEqual(browser.state.spaces[garden.id]?.icon, "🌻", "the person's own icon stays")
        window.commandBar?.close(restoringFocus: false)
        try await saveScreenshot("arc-symbol-after", appearance: .aqua)
        try await saveScreenshot("arc-symbol-after-dark", appearance: .darkAqua)
    }

    /// Intent: a space with any of Arc's symbols shows a matching picture in Loon, never text. The names are the icons
    /// of Arc's picker, in its order and as Arc's app spells them.
    func testEveryIconInArcsPickerIsDrawnAsAPicture() throws {
        let names = """
            star bookmark heart flag flash triangle medical notifications bulb shapes grid apps layers server albums copy \
            folder fileTrayFull calendar mail checkbox document book chatBubbleEllipses people terminal construction square \
            egg ellipse moon sunny planet leaf cloud paw bag gift bed restaurant barbell airplane musicalNote colorPallete \
            video bandage code baseball cloudOutline map bonfire pizza skull receipt thumbsUp train
            """.split(separator: " ").map(String.init)
        XCTAssertEqual(names.count, 56)
        for name in names {
            let space: [String: Any] = ["id": "S", "title": "Space", "customInfo": ["iconType": ["icon": name]]]
            let file = try JSONSerialization.data(withJSONObject: ["sidebar": ["containers": [["spaces": ["S", space], "items": [Any]()]]]])
            let icon = try XCTUnwrap(ArcSidebarImport.decodeSidebar(file).spaces.first?.icon, name)
            let isEmoji = icon.count == 1 && icon.unicodeScalars.allSatisfy(\.properties.isEmoji)
            XCTAssertTrue(Theme.isPictureIcon(icon) || isEmoji, "\(name) would be drawn as the text \(icon)")
        }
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
        // `own` was saved without the attribute, and WebKit reads that back as nil on macOS 26 and as "none" on macOS 27.
        XCTAssertEqual(try XCTUnwrap(workCookies.first).sameSitePolicy,
                       try XCTUnwrap(homeCookies.first { $0.name == "pref" }).sameSitePolicy,
                       "SameSite=None goes without the attribute")

        XCTAssertEqual(window.sidebar.noticeView.text,
                       "Brought over 1 profile, 3 spaces, 2 favorites, 4 tabs and 1 folder, and 1 archived tab from Arc. "
                       + "Skipped 1 easel. Sign-ins for 2 sites came over. Google sign-ins stayed in Arc; sign in to Google in Loon.")
        // The site sees the sign-in.
        _ = try await openTab("/cookie", title: "Cookie arc_session=signed-in")

        XCTAssertTrue(window.sidebar.noticeView.choose("Undo"))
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
                       "Everything in Arc’s sidebar is already in Loon. Sign-ins for 3 sites came over. "
                       + "Google sign-ins stayed in Arc; sign in to Google in Loon.")
        let allowedCookies = try await cookies(in: window.profileID)
        XCTAssertEqual(allowedCookies.count, 2)
        XCTAssertTrue(window.sidebar.noticeView.choose("Undo"))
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

    /// A repeat import that brings no new sign-ins does not repeat the Google advice the first one gave.
    func testARepeatImportSaysOnlyThatTheSignInsWereAlreadyThere() {
        XCTAssertEqual(ArcImportController.signInSummary(.imported(added: [:], alreadyInLoon: 3, leftOut: 0, leftInArc: 2)),
                       "Arc’s sign-ins were already in Loon.")
        XCTAssertEqual(ArcImportController.signInSummary(.imported(added: [:], alreadyInLoon: 0, leftOut: 0, leftInArc: 2)),
                       "Google sign-ins stayed in Arc; sign in to Google in Loon.")
        XCTAssertEqual(ArcImportController.signInSummary(.imported(added: ["github.com": 4], alreadyInLoon: 0, leftOut: 0, leftInArc: 0)),
                       "Sign-ins for 1 site came over.")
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

    // MARK: How Did It Go? (only the person can send the message, never Loon)

    /// A pasteboard of the test's own, so the person's clipboard is never touched, and a recorder for every link Loon
    /// would hand macOS.
    func recordHandOver() -> (NSPasteboard, () -> [URL]) {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon-test-\(UUID().uuidString)"))
        pasteboard.clearContents()
        browser.pasteboard = pasteboard
        var opened: [URL] = []
        ArcMoveCheckIn.openOverride = { opened.append($0) }
        return (pasteboard, { opened })
    }

    func testHowDidItGoShowsTheSummarysCountsAndHandsOverOnlyWhatThePersonCopies() async throws {
        try writeArcFolder()
        resetOutcome()
        let (pasteboard, opened) = recordHandOver()
        let start = Date(timeIntervalSince1970: 1_797_033_600) // 2026-12-12 00:00 UTC
        ArcMoveCheckIn.now = { start }
        try performMenu("File", "Import from Arc")
        guard case .imported = try await waitForOutcome() else { return XCTFail("imported") }
        let requests = server.requests.count

        XCTAssertTrue(window.sidebar.noticeView.choose(ArcMoveCheckIn.buttonTitle))
        let checkIn = try XCTUnwrap(ArcMoveCheckInController.current)
        XCTAssertNil(checkIn.reason)
        XCTAssertEqual(window.sidebar.noticeView.choiceTitles, ["Undo", ArcMoveCheckIn.buttonTitle],
                       "the summary keeps its Undo after the press")
        XCTAssertEqual(checkIn.reminderBox.state, .off, "the reminder is opt-in")
        XCTAssertEqual(checkIn.mailButton.keyEquivalent, "\r", "Open in Mail is the default button")
        let untouched = "Brought over 1 profile, 3 spaces, 2 favorites, 4 tabs and 1 folder, and 1 archived tab from Arc. Skipped 1 easel.\n"
            + "What brought me to Loon: not picked\n"
            + "One reminder in 7 days asking whether I still use Loon: no\n\n"
            + "Loon filled in the lines above and sent nothing. Change anything before you send it."
        XCTAssertEqual(checkIn.messageLabel.stringValue, untouched)
        XCTAssertEqual(pasteboard.string(forType: .string), nil, "opening the window hands nothing over")
        XCTAssertEqual(opened(), [])

        checkIn.reasonPopUp.selectItem(withTitle: "B: picking up where I left off")
        checkIn.reasonPopUp.sendAction(checkIn.reasonPopUp.action, to: checkIn.reasonPopUp.target)
        checkIn.reminderBox.performClick(nil)
        let picked = "Brought over 1 profile, 3 spaces, 2 favorites, 4 tabs and 1 folder, and 1 archived tab from Arc. Skipped 1 easel.\n"
            + "What brought me to Loon: B: picking up where I left off\n"
            + "One reminder in 7 days asking whether I still use Loon: yes\n\n"
            + "Loon filled in the lines above and sent nothing. Change anything before you send it."
        XCTAssertEqual(checkIn.messageLabel.stringValue, picked)
        XCTAssertNil(browser.store.arcMoveReminder, "nothing is kept before the person copies the message")
        try saveViewScreenshot("arc-move-check-in", view: try XCTUnwrap(checkIn.window?.contentView))

        checkIn.copyButton.performClick(nil)
        XCTAssertEqual(pasteboard.string(forType: .string), picked)
        XCTAssertEqual(opened(), [], "Copy Message opens nothing")
        XCTAssertEqual(browser.store.arcMoveReminder, start.addingTimeInterval(7 * 86_400))
        XCTAssertNil(ArcMoveCheckInController.current, "the window closes")
        XCTAssertEqual(window.sidebar.noticeView.text, ArcMoveCheckIn.copiedText)
        XCTAssertEqual(server.requests.count, requests, "Loon made no request")
        pasteboard.releaseGlobally()
    }

    func testCancelKeepsNoReminderAndCopiesNothing() async throws {
        try writeArcFolder()
        resetOutcome()
        let (pasteboard, opened) = recordHandOver()
        try performMenu("File", "Import from Arc")
        guard case .imported = try await waitForOutcome() else { return XCTFail("imported") }
        XCTAssertTrue(window.sidebar.noticeView.choose(ArcMoveCheckIn.buttonTitle))
        let checkIn = try XCTUnwrap(ArcMoveCheckInController.current)
        checkIn.reminderBox.performClick(nil)
        checkIn.cancelButton.performClick(nil)
        XCTAssertNil(ArcMoveCheckInController.current)
        XCTAssertNil(browser.store.arcMoveReminder)
        XCTAssertEqual(pasteboard.string(forType: .string), nil)
        XCTAssertEqual(opened(), [])
        pasteboard.releaseGlobally()
    }

    func testOpenInMailHandsTheMessageToTheMailAppAddressedToSupport() async throws {
        try writeArcFolder()
        resetOutcome()
        let (pasteboard, opened) = recordHandOver()
        try performMenu("File", "Import from Arc")
        guard case .imported = try await waitForOutcome() else { return XCTFail("imported") }
        let requests = server.requests.count
        XCTAssertTrue(window.sidebar.noticeView.choose(ArcMoveCheckIn.buttonTitle))
        let checkIn = try XCTUnwrap(ArcMoveCheckInController.current)
        checkIn.reasonPopUp.selectItem(withTitle: "A: keeping a project intact")
        checkIn.reasonPopUp.sendAction(checkIn.reasonPopUp.action, to: checkIn.reasonPopUp.target)
        let message = checkIn.messageLabel.stringValue
        XCTAssertTrue(message.contains("\nWhat brought me to Loon: A: keeping a project intact\n"), message)
        checkIn.mailButton.performClick(nil)
        let url = try XCTUnwrap(opened().first)
        XCTAssertEqual(opened().count, 1)
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "mailto")
        XCTAssertEqual(parts.path, "support@loonbrowser.com")
        XCTAssertEqual(parts.queryItems?.first { $0.name == "subject" }?.value, "How my move from Arc to Loon went")
        XCTAssertEqual(parts.queryItems?.first { $0.name == "body" }?.value, message)
        XCTAssertEqual(pasteboard.string(forType: .string), nil, "Open in Mail copies nothing")
        XCTAssertNil(browser.store.arcMoveReminder)
        XCTAssertNil(ArcMoveCheckInController.current)
        XCTAssertEqual(server.requests.count, requests, "Loon made no request")
        pasteboard.releaseGlobally()
    }

    func testTheMailLinkCarriesTheMessageWordForWord() throws {
        let body = ArcMoveCheckIn.message(counts: "Brought over 2 spaces from Arc.", reason: .other, remind: false) + "\nA+B & C?"
        let url = try XCTUnwrap(ArcMoveCheckIn.mailURL(to: "loon@example.test", subject: ArcMoveCheckIn.subject, body: body))
        let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.scheme, "mailto")
        XCTAssertEqual(parts.path, "loon@example.test")
        XCTAssertEqual(parts.queryItems?.map(\.name), ["subject", "body"])
        XCTAssertEqual(parts.queryItems?.first { $0.name == "subject" }?.value, "How my move from Arc to Loon went")
        XCTAssertEqual(parts.queryItems?.first { $0.name == "body" }?.value, body)
        XCTAssertFalse(url.absoluteString.contains("+"), "a plus would reach the mail app as a space")
    }

    func testTheReminderAsksOnceSevenDaysLaterAndNeverAgain() async throws {
        let start = Date(timeIntervalSince1970: 1_797_033_600) // 2026-12-12 00:00 UTC
        ArcMoveCheckIn.now = { start }
        try ArcMoveCheckIn.setReminder(true, application: browser)
        XCTAssertEqual(browser.store.arcMoveReminder, start.addingTimeInterval(7 * 86_400))

        ArcMoveCheckIn.now = { start.addingTimeInterval(6 * 86_400 + 23 * 3_600) }
        try relaunch()
        XCTAssertNil(window.sidebar.noticeView.text, "not before 7 days")
        XCTAssertNotNil(browser.store.arcMoveReminder)

        ArcMoveCheckIn.now = { start.addingTimeInterval(7 * 86_400) }
        try relaunch()
        let (pasteboard, opened) = recordHandOver()
        XCTAssertEqual(window.sidebar.noticeView.text, ArcMoveCheckIn.reminderText)
        XCTAssertEqual(window.sidebar.noticeView.choiceTitles, ["Yes", "No"])
        XCTAssertNil(window.sidebar.noticeView.hideDate, "it stays until the person answers")
        XCTAssertNil(browser.store.arcMoveReminder, "shown once, the date is forgotten")
        let second = browser.openWindow()
        XCTAssertNil(second.sidebar.noticeView.text, "one window asks")
        XCTAssertEqual(pasteboard.string(forType: .string), nil, "showing the reminder hands nothing over")

        XCTAssertTrue(window.sidebar.noticeView.choose("Yes"))
        let answer = try XCTUnwrap(opened().first)
        XCTAssertEqual(opened().count, 1)
        let parts = try XCTUnwrap(URLComponents(url: answer, resolvingAgainstBaseURL: false))
        XCTAssertEqual(parts.path, "support@loonbrowser.com")
        XCTAssertEqual(parts.queryItems?.first { $0.name == "body" }?.value,
                       "Still using Loon a week after moving from Arc: yes\n\n"
                       + "Loon filled in the lines above and sent nothing. Change anything before you send it.")
        XCTAssertEqual(pasteboard.string(forType: .string), nil, "the answer goes to the mail app only")
        pasteboard.releaseGlobally()

        ArcMoveCheckIn.now = { start.addingTimeInterval(30 * 86_400) }
        try relaunch()
        XCTAssertNil(window.sidebar.noticeView.text, "never asked again")
    }

    func testCopyingWithTheBoxUntickedKeepsNoReminder() async throws {
        try writeArcFolder()
        resetOutcome()
        let (pasteboard, _) = recordHandOver()
        let start = Date(timeIntervalSince1970: 1_797_033_600)
        ArcMoveCheckIn.now = { start }
        try performMenu("File", "Import from Arc")
        guard case .imported = try await waitForOutcome() else { return XCTFail("imported") }
        XCTAssertTrue(window.sidebar.noticeView.choose(ArcMoveCheckIn.buttonTitle))
        try XCTUnwrap(ArcMoveCheckInController.current).copyButton.performClick(nil)
        XCTAssertEqual(pasteboard.string(forType: .string)?.contains("asking whether I still use Loon: no"), true)
        XCTAssertNil(browser.store.arcMoveReminder)
        pasteboard.releaseGlobally()
        ArcMoveCheckIn.now = { start.addingTimeInterval(8 * 86_400) }
        try relaunch()
        XCTAssertNil(window.sidebar.noticeView.text)
    }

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
