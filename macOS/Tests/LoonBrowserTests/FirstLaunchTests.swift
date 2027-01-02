// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime
import XCTest
@testable import LoonBrowser

/// The first-run welcome asked for on Dec 18: bring a browser over first, then sidebar color, spaces and size, then
/// the app icon (Beanie, the loon with the hat, from the start), a short tour, and a bigger Make Loon Default. Runs
/// in the hidden browser; the welcome's window is never shown, and macOS's default browser is a stand-in.
@MainActor
final class FirstLaunchTests: ShellTestCase {
    var suiteName: String!
    var defaults: UserDefaults!
    var appIcon: AppIconController!
    var handlers: StandInWebLinkHandlers!
    var bookmarksFile: URL!

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "loon-first-launch-tests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        appIcon = AppIconController(defaults: defaults, iconsDirectory: AppIconShellTests.artwork)
        appIcon.applyImage = { _ in }
        let info = try DefaultBrowserTests.packagedInfo()
        let loon = try XCTUnwrap(info["CFBundleIdentifier"] as? String)
        handlers = StandInWebLinkHandlers(handlers: ["http": DefaultBrowserTests.arc, "https": DefaultBrowserTests.arc], loon: loon)
        browser.defaultBrowser = DefaultBrowser(app: dataDirectory.appending(path: "Loon.app"), identifier: loon, info: info,
                                                handlers: handlers, preferences: defaults)
        bookmarksFile = dataDirectory.appending(path: "bookmarks.html")
    }

    override func tearDown() async throws {
        browser?.welcome?.close()
        ArcImportController.chooseFileOverride = nil
        ArcImportController.previewHandler = nil
        defaults.removePersistentDomain(forName: suiteName)
        try await super.tearDown()
    }

    func showWelcome() -> WelcomeWindowController {
        browser.showWelcome(in: window, appIcon: appIcon)
    }

    /// Types over `field`'s words and leaves it being edited, as a person who has not pressed Return.
    func type(_ words: String, into field: NSTextField, of welcome: WelcomeWindowController) throws {
        XCTAssertTrue(try XCTUnwrap(welcome.window).makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(words, replacementRange: editor.selectedRange())
    }

    /// Draws the welcome's window in both appearances into the test's artifacts.
    func saveWelcome(_ welcome: WelcomeWindowController, _ name: String) throws {
        let content = try XCTUnwrap(welcome.window?.contentView)
        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            welcome.window?.appearance = NSAppearance(named: appearance)
            welcome.show(welcome.step)
            try saveViewScreenshot("welcome-\(name)\(suffix)", view: content)
        }
        welcome.window?.appearance = nil
    }

    func testTheWelcomeShowsOncePerLibraryAndHoldsTheSidebarOffersUntilItCloses() throws {
        XCTAssertFalse(browser.store.seenWelcome)
        let welcome = showWelcome()
        XCTAssertTrue(browser.welcomeDue)
        XCTAssertEqual(welcome.step, .bringOver, "bringing a browser over comes first")
        XCTAssertTrue(window.sidebar.defaultBrowserCard.isHidden, "the welcome makes the offer itself")
        XCTAssertTrue(browser.showWelcome(in: window, appIcon: appIcon) === welcome, "one welcome at a time")

        // Closed at the first step: seen for good, and the sidebar's default browser offer takes over.
        welcome.close()
        XCTAssertTrue(browser.store.seenWelcome)
        XCTAssertFalse(browser.welcomeDue)
        XCTAssertNil(browser.welcome)
        XCTAssertFalse(window.sidebar.defaultBrowserCard.isHidden)
    }

    func testEachStepFollowsInOrderAndTheLastAsksMacOSToMakeLoonTheDefault() async throws {
        let welcome = showWelcome()
        try saveWelcome(welcome, "1-bring-over")
        var steps: [WelcomeWindowController.Step] = [welcome.step]
        for _ in 0..<4 {
            welcome.continueButton.performClick(nil)
            steps.append(welcome.step)
            if welcome.step == .tour { try saveWelcome(welcome, "4-tour") }
        }
        XCTAssertEqual(steps, [.bringOver, .makeItYours, .icon, .tour, .defaultBrowser])
        welcome.backButton.performClick(nil)
        XCTAssertEqual(welcome.step, .tour)
        welcome.continueButton.performClick(nil)

        // The last step is the offer, made big: a 300 pt button in place of Continue.
        XCTAssertTrue(welcome.continueButton.isHidden)
        XCTAssertEqual(welcome.defaultTitle.stringValue, "Make Loon your default browser")
        XCTAssertEqual(welcome.defaultButton.title, "Make Loon Default")
        XCTAssertEqual(welcome.defaultButton.frame.width, 300)
        XCTAssertEqual(welcome.defaultButton.frame.height, 48)
        // The icon the app shows, Beanie by default, once its artwork is read.
        appIcon.start()
        await appIcon.settle()
        try saveWelcome(welcome, "5-default")
        welcome.defaultButton.performClick(nil)
        try await wait("macOS's answer") { self.browser.defaultBrowserRequest == nil }
        XCTAssertEqual(handlers.requests, ["http", "https"])
        XCTAssertNil(browser.welcome, "the welcome closes once asked")
        XCTAssertTrue(browser.store.seenWelcome)
        XCTAssertTrue(window.sidebar.defaultBrowserCard.isHidden, "the sidebar does not ask again")
    }

    /// Intent: a new person answers the default browser question once, not twice. This tries every answer the last step
    /// can get, on a Mac that names another browser and on one that still names Loon's earlier identifier, where the
    /// sidebar asks again even in a library that answered, unless that is saved too.
    func testAnyAnswerOnTheLastStepIsTheAnswerToTheSidebarsOfferToo() async throws {
        let library = try XCTUnwrap(dataDirectory)
        defer { dataDirectory = library }
        let mac = browser.defaultBrowser
        let loon = try XCTUnwrap(mac.identifier)
        let earlier = StorageNames.earlierBundleIdentifier
        let notNow: StandInWebLinkHandlers.Answer? = nil
        for chosen in [DefaultBrowserTests.arc, earlier] {
            for (index, answer) in [notNow, .use, .useForBoth, .keep].enumerated() {
                let given = "\(answer.map { "Make Loon Default, then \($0)" } ?? "Not Now") with \(chosen) the default"
                dataDirectory = library.appending(path: "\(chosen)-\(index)", directoryHint: .isDirectory)
                defaults.removePersistentDomain(forName: suiteName)
                try relaunch()
                window.newTab()
                handlers = StandInWebLinkHandlers(handlers: ["http": chosen, "https": chosen], loon: loon)
                let defaultBrowser = DefaultBrowser(app: mac.app, identifier: loon, info: try DefaultBrowserTests.packagedInfo(),
                                                    handlers: handlers, preferences: defaults)
                browser.defaultBrowser = defaultBrowser
                let welcome = showWelcome()
                welcome.show(.defaultBrowser)
                if let answer {
                    handlers.answer = answer
                    welcome.defaultButton.performClick(nil)
                    XCTAssertTrue(window.sidebar.defaultBrowserCard.isHidden, "the sidebar asks while macOS does: \(given)")
                    try await wait("macOS's answer") { self.browser.defaultBrowserRequest == nil }
                } else {
                    welcome.notNowButton.performClick(nil)
                    if chosen == earlier { try await saveScreenshot("welcome-not-now", appearance: .aqua) }
                }
                XCTAssertNil(browser.welcome, given)
                XCTAssertEqual(handlers.requests.isEmpty, answer == nil, "only Make Loon Default asks macOS: \(given)")
                XCTAssertTrue(window.sidebar.defaultBrowserCard.isHidden, "the sidebar asks what was just answered: \(given)")

                try relaunch()
                browser.defaultBrowser = defaultBrowser
                browser.startDefaultBrowserOffer()
                XCTAssertTrue(window.sidebar.defaultBrowserCard.isHidden, "the next launch asks again: \(given)")
                handlers.handlers = ["http": DefaultBrowserTests.arc, "https": DefaultBrowserTests.arc]
                browser.startDefaultBrowserOffer()
                XCTAssertTrue(window.sidebar.defaultBrowserCard.isHidden, "choosing another browser later asks again: \(given)")
            }
        }
    }

    func testMakeItYoursSetsTheSidebarColorSizeAndSpaces() throws {
        let welcome = showWelcome()
        welcome.show(.makeItYours)
        let look = try XCTUnwrap(welcome.look)
        look.chooseGlass(look.tintedButton)
        look.chooseHue(try XCTUnwrap(look.hueButtons.first { $0.identifier?.rawValue == "sidebarLook.hue.24" }))
        let orange = RGBAColor(accentHue: 24)
        XCTAssertEqual(browser.sidebarGlass, .tinted)
        XCTAssertEqual(browser.state.spaces[window.spaceID]?.settings.accent, orange)
        look.strengthSlider.doubleValue = 40
        look.strengthChanged()
        XCTAssertEqual(welcome.preview.tint, RGBAColor(sidebarHue: 24, alpha: 0.4), "the preview follows the hue and the strength")
        for button in [welcome.continueButton, welcome.undoButton, welcome.addSpaceButton, welcome.defaultButton] {
            XCTAssertEqual(RGBAColor(button.accent), orange, "\(button.title) takes the color picked")
        }
        XCTAssertEqual(RGBAColor(welcome.stepDots[WelcomeWindowController.Step.makeItYours.rawValue].color), orange)
        // The space's row in the list, its icon drawn from its most solid pixel.
        let icon = try XCTUnwrap(welcome.spaceRowViews.first?.iconButton.image?.tiffRepresentation.flatMap(NSBitmapImageRep.init))
        let pixels = (0..<icon.pixelsWide).flatMap { x in (0..<icon.pixelsHigh).compactMap { icon.colorAt(x: x, y: $0) } }
        let solid = try XCTUnwrap(pixels.max { $0.alphaComponent < $1.alphaComponent })
        XCTAssertEqual(RGBAColor(solid).hueDegrees, 24, accuracy: 5, "the row's icon takes the color picked")

        welcome.addSpaceButton.performClick(nil)
        let spaces = browser.state.spaces(in: window.profileID)
        XCTAssertEqual(spaces.count, 2)
        XCTAssertEqual(welcome.spaceRowViews.map(\.spaceID), spaces.map(\.id))
        let row = try XCTUnwrap(welcome.spaceRowViews.last)
        try type("School", into: row.nameField, of: welcome)
        welcome.setIcon("book", of: row.spaceID)
        XCTAssertEqual(browser.state.spaces[row.spaceID]?.name, "School")
        XCTAssertEqual(browser.state.spaces[row.spaceID]?.icon, "book")
        // Intent: the row looked uneven, its icon buttons 18 pt tall beside a taller name field.
        welcome.window?.contentView?.layoutSubtreeIfNeeded()
        for row in welcome.spaceRowViews {
            let button = row.iconButton.alignmentRect(forFrame: row.iconButton.frame)
            let field = row.nameField.alignmentRect(forFrame: row.nameField.frame)
            XCTAssertEqual(button.height, field.height)
            XCTAssertEqual(button.midY, field.midY)
        }
        // A name typed without Return is kept when Continue is clicked.
        let home = try XCTUnwrap(welcome.spaceRowViews.first)
        try type("Den", into: home.nameField, of: welcome)
        welcome.continueButton.performClick(nil)
        XCTAssertEqual(browser.state.spaces[home.spaceID]?.name, "Den")
        welcome.backButton.performClick(nil)

        welcome.sizeControl.selectedSegment = 2
        welcome.chooseSize()
        XCTAssertEqual(browser.state.sidebar.width, 310, "Wide, in every space")
        try saveWelcome(welcome, "2-make-it-yours")
    }

    func testTheIconStepStartsOnBeanieAndKeepsThePersonsChoice() async throws {
        let welcome = showWelcome()
        welcome.show(.icon)
        await welcome.settleArtwork()
        XCTAssertEqual(welcome.iconButtons.filter { $0.state == .on }.map(\.icon), [.beanie], "the loon with the hat")
        XCTAssertEqual(welcome.seasonsButton.state, .off)
        try saveWelcome(welcome, "3-icon")

        welcome.iconButtons.first { $0.icon == .sailor }?.performClick(nil)
        XCTAssertEqual(defaults.string(forKey: AppIcon.Choice.key), "sailor")
        XCTAssertEqual(welcome.iconButtons.filter { $0.state == .on }.map(\.icon), [.sailor])
        welcome.seasonsButton.performClick(nil)
        XCTAssertEqual(defaults.string(forKey: AppIcon.Choice.key), "seasonal")
        XCTAssertEqual(welcome.iconButtons.filter { $0.state == .on }.map(\.icon), [])
        welcome.seasonsButton.performClick(nil)
        XCTAssertEqual(defaults.string(forKey: AppIcon.Choice.key), "beanie", "unticked, back to the default icon")
    }

    /// A separate library (`--data-dir`) never looks for Arc, so it must not say Arc is missing: a person with Arc
    /// installed was told it wasn't on their Mac.
    func testASeparateLibraryNeverSaysArcIsMissing() async throws {
        XCTAssertNil(browser.arcDirectory)
        let welcome = showWelcome()
        XCTAssertFalse(welcome.arcTile.isEnabled)
        XCTAssertEqual(welcome.arcTile.detail, "Only your main library brings Arc over")
        try saveWelcome(welcome, "1-separate-library")
        let text = "Loon brings Arc over only into your main library, and this is a separate one. Nothing was imported."
        let outcome = await ArcImportController.bringOver(in: window)
        XCTAssertEqual(outcome, .refused(text))
        let passwords = await ArcImportController.bringPasswords(preferred: window.profileID, application: browser, sheetOn: nil)
        XCTAssertEqual(passwords.text, text)
    }

    func testAnotherBrowsersBookmarksComeOverFromTheFirstStep() throws {
        try """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <DL><p>
        <DT><H3>Reading</H3>
        <DL><p>
        <DT><A HREF="\(server.url("/page/one").absoluteString)">One</A>
        <DT><A HREF="\(server.url("/page/two").absoluteString)">Two</A>
        </DL><p>
        </DL><p>
        """.write(to: bookmarksFile, atomically: true, encoding: .utf8)
        ArcImportController.chooseFileOverride = { [unowned self] in bookmarksFile }
        ArcImportController.previewHandler = { _ in true }
        let welcome = showWelcome()
        XCTAssertFalse(welcome.arcTile.isEnabled, "a test's library has no Arc folder")
        welcome.browserTile.performClick(nil)
        XCTAssertTrue(welcome.showsResult)
        XCTAssertEqual(welcome.resultTitle.stringValue, "Your bookmarks are here")
        XCTAssertEqual(welcome.resultMessage.stringValue, "They’re at the top of the sidebar, in every space.")
        XCTAssertEqual(welcome.resultChips.titles, ["2 bookmarks", "1 folder"])
        XCTAssertEqual(welcome.step, .bringOver, "Continue moves on")
        try saveWelcome(welcome, "1-bookmarks-are-here")
        // Someone who brought their bookmarks over gets no starter set (approved plan for the fresh library).
        welcome.continueButton.performClick(nil)
        XCTAssertEqual(welcome.step, .makeItYours)
        XCTAssertFalse(browser.store.starterSetDue)
        XCTAssertFalse(browser.state.nodes.values.contains { $0.title == "Gmail" })
        XCTAssertEqual(browser.state.spaces(in: window.profileID).map(\.name), ["Home"])
    }

    // MARK: Starter set

    /// The approved starter set for a fresh Loon: these six favorites in order, Home with Read later and
    /// Work with Projects, each folder only in its space, at the 250 pt width.
    func assertStarterSet(file: StaticString = #filePath, line: UInt = #line) throws {
        let state = browser.state, profile = window.profileID
        let favorites = state.children(of: .favorites(profile))
        XCTAssertEqual(favorites.map(\.title), ["Gmail", "Google Calendar", "Google Drive", "YouTube", "Spotify", "Wikipedia"],
                       file: file, line: line)
        XCTAssertEqual(favorites.map { $0.url?.absoluteString },
                       ["https://mail.google.com/", "https://calendar.google.com/", "https://drive.google.com/",
                        "https://www.youtube.com/", "https://open.spotify.com/", "https://www.wikipedia.org/"], file: file, line: line)
        let spaces = state.spaces(in: profile)
        XCTAssertEqual(spaces.map(\.name), ["Home", "Work"], file: file, line: line)
        XCTAssertEqual(spaces.map(\.icon), ["loon", "briefcase"], file: file, line: line)
        XCTAssertEqual(spaces.last?.settings.accent, Theme.accentPresets[1], "the accent File > New Space gives a second space",
                       file: file, line: line)
        let folders = state.children(of: .kept(profile))
        XCTAssertEqual(folders.map(\.title), ["Read later", "Projects"], file: file, line: line)
        XCTAssertEqual(folders.map { state.children(ofFolder: $0.id).count }, [0, 0], file: file, line: line)
        XCTAssertEqual(folders.map { state.folderSpaces[$0.id] }, spaces.map(\.id), "each only in its space", file: file, line: line)
        XCTAssertEqual(state.sidebar.width, 250, file: file, line: line)
        XCTAssertEqual(state.selectedSpaceID, spaces.first?.id, "Home stays shown", file: file, line: line)
    }

    func testStartFreshGivesANewLibraryTheStarterSetOnce() async throws {
        let welcome = showWelcome()
        XCTAssertEqual(welcome.freshTile.detail, "Six favorites and two spaces to start")
        try saveWelcome(welcome, "1-start-fresh")
        welcome.freshTile.performClick(nil)
        XCTAssertEqual(welcome.step, .makeItYours)
        try assertStarterSet()
        XCTAssertEqual(window.sidebar.favoritesGrid.tiles.count, 6, "the sidebar shows them")
        let added = browser.state
        // Back and Start Fresh again add nothing more.
        welcome.backButton.performClick(nil)
        welcome.freshTile.performClick(nil)
        XCTAssertEqual(browser.state, added)
        try saveWelcome(welcome, "2-make-it-yours-starter")
        welcome.close()
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            try await saveScreenshot("fresh-window-\(name)", appearance: appearance)
        }

        // Help > Welcome to Loon later: today's words, and Start Fresh adds nothing.
        let again = showWelcome()
        XCTAssertEqual(again.freshTile.detail, "Begin with an empty Loon")
        again.freshTile.performClick(nil)
        again.close()
        XCTAssertEqual(browser.state, added)
    }

    /// Approved plan: going Back from Start Fresh and importing a bookmarks file takes away the starter items still as
    /// Loon added them, and a file that adds nothing takes nothing away.
    func testABookmarksFileAfterStartFreshAndBackTakesAwayOnlyUntouchedStarterItems() throws {
        let home = window.profileID
        ArcImportController.previewHandler = { _ in true }
        let welcome = showWelcome()
        welcome.freshTile.performClick(nil)
        let youtube = try XCTUnwrap(browser.state.children(of: .favorites(home)).first { $0.title == "YouTube" })
        try browser.tryPerform([.setCustomTitle(youtube.id, "Videos")])
        welcome.backButton.performClick(nil)

        // Only a javascript: bookmark, which is skipped: nothing to add, so the set stays.
        try """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <DL><p><DT><A HREF="javascript:void(0)">Script</A></DL><p>
        """.write(to: bookmarksFile, atomically: true, encoding: .utf8)
        ArcImportController.chooseFileOverride = { [unowned self] in bookmarksFile }
        welcome.browserTile.performClick(nil)
        XCTAssertEqual(ArcImportController.lastOutcome, .nothingToAdd)
        try assertStarterSetTitles(favorites: ["Gmail", "Google Calendar", "Google Drive", "Videos", "Spotify", "Wikipedia"])

        try """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <DL><p><DT><H3>Reading</H3><DL><p><DT><A HREF="\(server.url("/page/one").absoluteString)">One</A></DL><p></DL><p>
        """.write(to: bookmarksFile, atomically: true, encoding: .utf8)
        welcome.browserTile.performClick(nil)
        XCTAssertTrue(welcome.showsResult)
        // This import has no Undo, so its question says what goes (answer on the review of this change).
        let asked = try XCTUnwrap(ArcImportController.lastPreview?.message.components(separatedBy: "\n\n"))
        XCTAssertEqual(asked.dropFirst().first, "The starter items you haven’t used go for good: 5 favorites, 2 folders and the Work space.")
        let alert = ArcImportController.alert(for: try XCTUnwrap(ArcImportController.lastPreview))
        alert.layout()
        let question = try XCTUnwrap(alert.window.contentView)
        for (suffix, appearance) in [("", NSAppearance.Name.aqua), ("-dark", .darkAqua)] {
            alert.window.appearance = NSAppearance(named: appearance)
            try saveViewScreenshot("bookmarks-question-starter\(suffix)", view: question, withFrame: false)
        }
        XCTAssertEqual(browser.state.children(of: .favorites(home)).map(\.displayTitle), ["Videos"], "the renamed one stays")
        XCTAssertEqual(browser.state.children(of: .kept(home)).map(\.title), ["Reading"])
        XCTAssertEqual(browser.state.spaces(in: home).map(\.name), ["Home"], "Work went with its empty folder")
        welcome.continueButton.performClick(nil)
        XCTAssertEqual(browser.state.children(of: .favorites(home)).map(\.displayTitle), ["Videos"], "Continue adds nothing back")
    }

    /// A file refused on the first step brings nothing over, so Start Fresh still gives the set.
    func testStartFreshAfterARefusedImportStillGivesTheStarterSet() throws {
        try "not a bookmarks file".write(to: bookmarksFile, atomically: true, encoding: .utf8)
        ArcImportController.chooseFileOverride = { [unowned self] in bookmarksFile }
        let welcome = showWelcome()
        welcome.browserTile.performClick(nil)
        guard case .refused = ArcImportController.lastOutcome else { return XCTFail("\(String(describing: ArcImportController.lastOutcome))") }
        XCTAssertTrue(browser.store.starterSetDue)
        welcome.freshTile.performClick(nil)
        try assertStarterSet()
    }

    func assertStarterSetTitles(favorites: [String], file: StaticString = #filePath, line: UInt = #line) throws {
        let profile = window.profileID
        XCTAssertEqual(browser.state.children(of: .favorites(profile)).map(\.displayTitle), favorites, file: file, line: line)
        XCTAssertEqual(browser.state.children(of: .kept(profile)).map(\.title), ["Read later", "Projects"], file: file, line: line)
        XCTAssertEqual(browser.state.spaces(in: profile).map(\.name), ["Home", "Work"], file: file, line: line)
    }

    /// The first step can also end with Continue or by closing the welcome; either gives the set, once.
    func testContinueOrClosingTheFirstStepGivesTheStarterSetToo() throws {
        let library = try XCTUnwrap(dataDirectory)
        defer { dataDirectory = library }
        for ending in ["Continue", "close"] {
            dataDirectory = library.appending(path: ending, directoryHint: .isDirectory)
            try relaunch()
            let welcome = showWelcome()
            if ending == "Continue" { welcome.continueButton.performClick(nil) } else { welcome.close() }
            try assertStarterSet()
            XCTAssertFalse(browser.store.starterSetDue, ending)
            try relaunch()
            try assertStarterSet()
            let reopened = showWelcome()
            reopened.continueButton.performClick(nil)
            reopened.close()
            XCTAssertEqual(browser.state.children(of: .favorites(window.profileID)).count, 6, "\(ending): added once")
        }
    }

    /// Icons fetched once from each site after Start Fresh (approved plan), through the launch icon pass, which goes
    /// through a proxy. It refuses five of the sites, so no request leaves this Mac, and takes calendar.google.com to a
    /// local stand-in that answers as the real site does without cookies: its home page goes to the sign-in site and
    /// /favicon.ico is a web page, so only the icon address the set names gives Calendar its icon.
    func testStartFreshAsksEachStarterSiteForItsIconAtOnce() async throws {
        let calendar = "calendar.google.com", named = "/googlecalendar/images/favicons_2020q4/calendar_31.ico"
        XCTAssertEqual(StarterSet.favorites[1].icon?.absoluteString, "https://\(calendar)\(named)")
        let art = try favoriteIconArtwork(), certificate = try FixtureCertificate(names: [calendar])
        let site = try FixtureServer(identity: certificate.identity) { path in
            switch path {
            case "/": FixtureServer.Route(status: "302 Found", headers: [("Location", "https://accounts.google.com/")], body: Data())
            case "/favicon.ico": FixtureServer.Route(headers: [("Content-Type", "text/html")], body: Data("<html></html>".utf8))
            case named: FixtureServer.Route(headers: [("Content-Type", "image/png")], body: art)
            default: nil
            }
        }
        defer { site.stop() }
        let proxy = try CheckProxy(allow: [calendar], resolve: [calendar: "127.0.0.1:\(site.port)"])
        defer { proxy.stop() }
        let cache = window.context.favoriteIcons
        cache.fetcher = SiteIconFetcher(anchors: [certificate.certificate], proxy: try XCTUnwrap(BackgroundCheck.proxy(port: proxy.port)))
        defer { cache.fetcher = SiteIconFetcher.shared }
        browser.startFetchingMissingIcons()
        XCTAssertNil(browser.iconFetchPasses[window.profileID], "nothing to fetch before the set")

        showWelcome().freshTile.performClick(nil)
        await browser.iconFetchPasses[window.profileID]?.value
        // The sign-in site the home page points to may be asked for too; the proxy refuses it.
        XCTAssertEqual(Set(proxy.lines).subtracting(["refused accounts.google.com:443"]),
                       ["tunnel \(calendar):443", "refused mail.google.com:443", "refused drive.google.com:443",
                        "refused www.youtube.com:443", "refused open.spotify.com:443", "refused www.wikipedia.org:443"])
        XCTAssertEqual(site.requests.map(\.path), ["/", named], "the named icon before /favicon.ico")
        XCTAssertNotNil(cache.image(for: StarterSet.favorites[1].url), "Calendar has its icon")
    }
}
