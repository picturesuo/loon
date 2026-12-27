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
        XCTAssertFalse(welcome.arcTile.isEnabled, "no Arc on this test's Mac")
        welcome.browserTile.performClick(nil)
        XCTAssertTrue(welcome.showsResult)
        XCTAssertEqual(welcome.resultTitle.stringValue, "Your bookmarks are here")
        XCTAssertEqual(welcome.resultMessage.stringValue, "They’re at the top of the sidebar, in every space.")
        XCTAssertEqual(welcome.resultChips.titles, ["2 bookmarks", "1 folder"])
        XCTAssertEqual(welcome.step, .bringOver, "Continue moves on")
        try saveWelcome(welcome, "1-bookmarks-are-here")
    }
}
