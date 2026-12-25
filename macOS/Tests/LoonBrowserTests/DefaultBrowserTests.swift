// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Stands in for LaunchServices, so no test reads or changes this Mac's default browser. It answers macOS's
/// confirmation the way a test sets.
@MainActor
final class StandInWebLinkHandlers: WebLinkHandlers {
    enum Answer {
        /// The person picks Loon and macOS changes only the scheme asked about.
        case use
        /// The person picks Loon and macOS changes both schemes with that one answer.
        case useForBoth
        /// The person keeps their browser.
        case keep
    }
    var handlers: [String: String]
    var answer = Answer.use
    private(set) var requests: [String] = []
    private let loon: String

    init(handlers: [String: String], loon: String) {
        self.handlers = handlers
        self.loon = loon
    }

    func handler(forScheme scheme: String) -> String? { handlers[scheme] }
    /// The stand-in keeps the choice and the app it opens as one: an app chosen is always installed.
    func chosenHandler(forScheme scheme: String) -> String? { handlers[scheme] }

    func makeHandler(_ app: URL, forScheme scheme: String) async throws {
        requests.append(scheme)
        switch answer {
        case .use: handlers[scheme] = loon
        case .useForBoth: for scheme in DefaultBrowser.schemes { handlers[scheme] = loon }
        case .keep: throw CocoaError(.userCancelled)
        }
    }
}

/// Loon can be chosen as the Mac's default browser and offers to be, once per library.
@MainActor
final class DefaultBrowserTests: ShellTestCase {
    /// Arc's bundle identifier: the browser a person switching from Arc has as their default.
    static let arc = "company.thebrowser.Browser"

    /// The Info.plist the build packages, as the shipped app reads it.
    nonisolated static func packagedInfo() throws -> [String: Any] {
        let plist = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "App/Info.plist")
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
    }

    var handlers: StandInWebLinkHandlers!
    var loonIdentifier: String!

    /// Gives the browser Loon's own Info.plist and the stand-in, with `chosen` (Arc unless given) opening every web
    /// link, and keeps the app's preferences in `preferences`.
    func useStandIn(info: [String: Any]? = nil, chosen: String = arc, preferences: UserDefaults = .standard) throws {
        let info = try info ?? Self.packagedInfo()
        loonIdentifier = try XCTUnwrap(info["CFBundleIdentifier"] as? String)
        handlers = StandInWebLinkHandlers(handlers: ["http": chosen, "https": chosen], loon: loonIdentifier)
        browser.defaultBrowser = DefaultBrowser(app: dataDirectory.appending(path: "Loon.app"), identifier: loonIdentifier,
                                                info: info, handlers: handlers, preferences: preferences)
    }

    func menuItem() throws -> (NSMenuItem, AppDelegate) {
        let delegate = AppDelegate(options: LaunchOptions.defaults(home: dataDirectory))
        delegate.browser = browser
        let item = try XCTUnwrap(MainMenu.make().item(withTitle: "Loon")?.submenu?.items.first {
            $0.action == #selector(AppDelegate.makeDefaultBrowser(_:))
        })
        return (item, delegate)
    }

    func testTheMenuItemFollowsWhichAppMacOSOpensWebLinksWith() throws {
        try useStandIn()
        let (item, delegate) = try menuItem()
        XCTAssertTrue(delegate.validateMenuItem(item))
        XCTAssertEqual(item.title, "Make Loon the Default Browser…")

        handlers.handlers["http"] = loonIdentifier
        XCTAssertTrue(delegate.validateMenuItem(item), "https links still open in Arc")
        XCTAssertEqual(item.title, "Make Loon the Default Browser…")

        handlers.handlers["https"] = loonIdentifier.uppercased()
        XCTAssertFalse(delegate.validateMenuItem(item), "LaunchServices compares identifiers without case")
        XCTAssertEqual(item.title, "Loon Is the Default Browser")

        // A copy whose Info.plist claims no web links, as scripts/background-check.sh makes, cannot be chosen.
        var copy = try Self.packagedInfo()
        copy["CFBundleURLTypes"] = nil
        try useStandIn(info: copy)
        XCTAssertFalse(delegate.validateMenuItem(item))
        XCTAssertEqual(item.title, "Make Loon the Default Browser…")
        XCTAssertTrue(handlers.requests.isEmpty)
    }

    func testMakingLoonTheDefaultAsksMacOSForEachSchemeAndSaysWhenItDid() async throws {
        try useStandIn()
        let (item, delegate) = try menuItem()
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: delegate, from: item))
        XCTAssertFalse(delegate.validateMenuItem(item), "no second confirmation while macOS asks")
        try await wait("macOS's answer") { self.browser.defaultBrowserRequest == nil }
        XCTAssertEqual(handlers.requests, ["http", "https"])
        XCTAssertEqual(window.sidebar.noticeView.text, "Links from other apps now open in Loon.")
        try await saveScreenshot("default-browser-chosen", appearance: .aqua)
        XCTAssertFalse(delegate.validateMenuItem(item))
        XCTAssertEqual(item.title, "Loon Is the Default Browser")

        // When macOS changes both schemes with the person's first answer, it is asked once.
        try useStandIn()
        handlers.answer = .useForBoth
        browser.makeDefaultBrowser(from: window)
        try await wait("macOS's answer") { self.browser.defaultBrowserRequest == nil }
        XCTAssertEqual(handlers.requests, ["http"])

        // Keeping Arc is the person's answer: no second question and nothing said.
        try useStandIn()
        handlers.answer = .keep
        window.sidebar.noticeView.hide()
        browser.makeDefaultBrowser(from: window)
        try await wait("macOS's answer") { self.browser.defaultBrowserRequest == nil }
        XCTAssertEqual(handlers.requests, ["http"])
        XCTAssertNil(window.sidebar.noticeView.text)
        XCTAssertTrue(delegate.validateMenuItem(item), "Loon can still be chosen later")
    }

    func testTheOfferShowsOnceAndStaysDismissedAcrossARelaunch() throws {
        try useStandIn()
        let other = browser.openWindow()
        XCTAssertTrue(window.sidebar.defaultBrowserButton.isHiddenOrHasHiddenAncestor, "nothing is offered before the launch starts it")
        browser.startDefaultBrowserOffer()
        XCTAssertFalse(window.sidebar.defaultBrowserButton.isHiddenOrHasHiddenAncestor)
        XCTAssertFalse(other.sidebar.defaultBrowserButton.isHiddenOrHasHiddenAncestor)

        other.sidebar.dismissDefaultBrowser.performClick(nil)
        XCTAssertTrue(window.sidebar.defaultBrowserButton.isHiddenOrHasHiddenAncestor, "dismissed in every window")
        XCTAssertTrue(other.sidebar.defaultBrowserButton.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(handlers.requests.isEmpty, "dismissing asks macOS nothing")

        try relaunch()
        try useStandIn()
        browser.startDefaultBrowserOffer()
        XCTAssertTrue(window.sidebar.defaultBrowserButton.isHiddenOrHasHiddenAncestor, "a dismissed offer does not return")
    }

    func testAcceptingTheOfferAsksMacOSAndTheOfferDoesNotReturn() async throws {
        try useStandIn()
        browser.startDefaultBrowserOffer()
        window.sidebar.defaultBrowserButton.performClick(nil)
        XCTAssertTrue(window.sidebar.defaultBrowserButton.isHiddenOrHasHiddenAncestor)
        try await wait("macOS's answer") { self.browser.defaultBrowserRequest == nil }
        XCTAssertEqual(handlers.requests, ["http", "https"])

        // Accepted, even when the person then keeps Arc in macOS's confirmation: the menu item still offers it.
        try relaunch()
        try useStandIn()
        browser.startDefaultBrowserOffer()
        XCTAssertTrue(window.sidebar.defaultBrowserButton.isHiddenOrHasHiddenAncestor)
    }

    /// Plan for renaming Crescent to Loon, part 1: "If macOS's default browser still names the old identifier, offer
    /// once to make Loon the default again." The offer returns once in a library that answered it, and an answer
    /// to that ends it.
    func testAMacStillChoosingTheEarlierIdentifierIsOfferedOnceMore() throws {
        let suite = "loon-default-browser-\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let earlier = "io.github.picturesuo.crs"
        try useStandIn(preferences: preferences)
        browser.startDefaultBrowserOffer()
        window.sidebar.dismissDefaultBrowser.performClick(nil)
        XCTAssertTrue(browser.store.defaultBrowserOfferEnded)
        XCTAssertFalse(preferences.bool(forKey: DefaultBrowser.renameOfferEndedKey), "Arc's choice is no reason to ask again")

        try relaunch()
        try useStandIn(chosen: earlier, preferences: preferences)
        browser.startDefaultBrowserOffer()
        XCTAssertFalse(window.sidebar.defaultBrowserButton.isHiddenOrHasHiddenAncestor, "offered again for the earlier identifier")

        window.sidebar.dismissDefaultBrowser.performClick(nil)
        try relaunch()
        try useStandIn(chosen: earlier, preferences: preferences)
        browser.startDefaultBrowserOffer()
        XCTAssertTrue(window.sidebar.defaultBrowserButton.isHiddenOrHasHiddenAncestor, "offered once more, not every launch")
        XCTAssertTrue(handlers.requests.isEmpty)
    }

    func testNothingIsOfferedWhenLoonIsTheDefaultOrCannotBeChosen() throws {
        try useStandIn()
        handlers.handlers = ["http": loonIdentifier, "https": loonIdentifier]
        browser.startDefaultBrowserOffer()
        XCTAssertTrue(window.sidebar.defaultBrowserButton.isHiddenOrHasHiddenAncestor)

        var copy = try Self.packagedInfo()
        copy["CFBundleURLTypes"] = nil
        try useStandIn(info: copy)
        browser.startDefaultBrowserOffer()
        XCTAssertTrue(window.sidebar.defaultBrowserButton.isHiddenOrHasHiddenAncestor)

        // Neither ended it: once Loon can be chosen and is not the default, the offer is made.
        try useStandIn()
        browser.startDefaultBrowserOffer()
        XCTAssertFalse(window.sidebar.defaultBrowserButton.isHiddenOrHasHiddenAncestor)
    }

    func testAHiddenRunNeverAsksMacOS() async throws {
        // Unwrapped first, so a hidden run given the real handlers fails here instead of asking macOS below.
        let handlers = try XCTUnwrap(browser.defaultBrowser.handlers as? NoWebLinkHandlers)
        XCTAssertFalse(browser.defaultBrowser.isDefault)
        do {
            try await handlers.makeHandler(dataDirectory, forScheme: "http")
            XCTFail("a hidden run's handlers refuse")
        } catch is NoWebLinkHandlers.Refused {}
    }

    /// Screenshots of each width go to LOON_TEST_ARTIFACTS.
    func testTheOfferSitsAboveWhatsNewAndTheSpaceBarAtEveryWidth() async throws {
        try useStandIn()
        let resource = dataDirectory.appending(path: "BuildNotes.json")
        try JSONEncoder().encode(ReleaseNotes(id: "fieldwork.1", title: "Loon 1.0", body: "A synthetic note.")).write(to: resource)
        // A library that saw earlier notes announces the new ones.
        try "fieldwork.0".write(to: dataDirectory.appending(path: "SeenReleaseNotesID"), atomically: true, encoding: .utf8)
        browser.shutDown()
        browser = try BrowserApplication(dataDirectory: dataDirectory, downloadsDirectory: downloadsDirectory,
                                         hidden: true, releaseNotes: resource)
        try useStandIn()
        window = browser.openWindow()
        browser.startDefaultBrowserOffer()
        let sidebar = window.sidebar
        var shown: [CGFloat] = []
        for width in [180.0, 220, 260] {
            var settings = try XCTUnwrap(browser.state.spaces[window.spaceID]).settings
            settings.sidebarWidth = width
            browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            let offer = sidebar.defaultBrowserCard.convert(sidebar.defaultBrowserCard.bounds, to: sidebar.view)
            let button = sidebar.defaultBrowserButton.convert(sidebar.defaultBrowserButton.bounds, to: sidebar.view)
            let dismiss = sidebar.dismissDefaultBrowser.convert(sidebar.dismissDefaultBrowser.bounds, to: sidebar.view)
            let news = sidebar.newsButton.convert(sidebar.newsButton.bounds, to: sidebar.view)
            let bar = sidebar.spaceBar.convert(sidebar.spaceBar.bounds, to: sidebar.view)
            shown.append(sidebar.view.frame.width)
            // The bigger offer asked for on Dec 18: a card with a full-width button, its title whole at every width.
            XCTAssertEqual(sidebar.defaultBrowserButton.title, "Make Loon Default", "at \(width) pt")
            XCTAssertGreaterThanOrEqual(button.width, sidebar.defaultBrowserButton.intrinsicContentSize.width, "the title shows whole at \(width) pt")
            XCTAssertGreaterThanOrEqual(button.width, offer.width - 20.5, "the button spans the card at \(width) pt")
            XCTAssertGreaterThanOrEqual(button.height, 28, "at \(width) pt")
            XCTAssertTrue(offer.contains(dismiss), "the dismiss button is inside the card at \(width) pt")
            XCTAssertLessThanOrEqual(offer.maxX, sidebar.view.bounds.maxX - 8, "the card is inside the sidebar at \(width) pt")
            XCTAssertFalse(offer.intersects(news) || offer.intersects(bar) || news.intersects(bar), "rows overlap at \(width) pt")
            // The view is flipped or not; either way the offer is the farthest of the three from the space bar.
            let order = sidebar.view.isFlipped ? [offer.midY, news.midY, bar.midY] : [-offer.midY, -news.midY, -bar.midY]
            XCTAssertEqual(order, order.sorted(), "offer, What's New, then the space bar at \(width) pt")
            // A test run has no app icon of its own: the card shows Beanie, the default, for the screenshots.
            if let artwork = AppIconShellTests.artwork {
                sidebar.defaultBrowserCard.iconView.image = NSImage(contentsOf: artwork.appending(path: "beanie.png"))
            }
            try await saveScreenshot("default-browser-offer-\(Int(width))", appearance: .aqua)
            try await saveScreenshot("default-browser-offer-\(Int(width))-dark", appearance: .darkAqua)
        }
        // Each width was shown, not only asked for: the sidebar is wider at every step. (macOS adds its own margin
        // around a sidebar, so the shown width is not the stored one.)
        XCTAssertEqual(shown, shown.sorted(), "\(shown)")
        XCTAssertEqual(Set(shown).count, 3, "\(shown)")
    }
}
