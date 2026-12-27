// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// ⌃⇥ as in Arc, as the plan for matching Arc asks: a tap goes back to the tab shown before; holding ⌃ shows up to
/// nine recent tabs of the window's space and its profile's favorites as cards, newest first; ⌃⇥, ⌃⇧⇥ and ⌃` move,
/// wrapping; releasing ⌃ shows the chosen tab's live page; Escape cancels; W closes the highlighted tab. Every key
/// and modifier change goes through the hidden window's own event path: its key equivalents, then `sendEvent`.
@MainActor
final class RecentTabsTests: ShortcutTestCase {
    let tabKeyCode: CGKeyCode = 48, graveKey: CGKeyCode = 50, escapeKey: CGKeyCode = 53, controlKey: CGKeyCode = 59
    /// Whether the switcher finds ⌃ down when its hold delay ends; a hidden test window has no keyboard of its own.
    var controlIsDown = true

    override func setUp() async throws {
        try await super.setUp()
        installMenu(for: window)
        window.recentTabs.isControlDown = { [unowned self] in self.controlIsDown }
    }

    var switcher: RecentTabsSwitcher { window.recentTabs }

    /// A key press as NSApplication hands it to the key window: its key equivalents first, then the menu bar,
    /// then the window's `sendEvent`, which gives it to the first responder.
    func send(_ keyCode: CGKeyCode, _ flags: CGEventFlags, to controller: BrowserWindowController? = nil) throws {
        let nsWindow = try XCTUnwrap((controller ?? window).window)
        let event = try hardwareKey(keyCode, flags)
        if !nsWindow.performKeyEquivalent(with: event), NSApp.mainMenu?.performKeyEquivalent(with: event) != true {
            nsWindow.sendEvent(event)
        }
    }

    /// Letting go of ⌃: the modifier change the keyboard sends, through the window's `sendEvent`.
    func releaseControl(_ remaining: CGEventFlags = []) throws {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: controlKey, keyDown: false))
        event.type = .flagsChanged
        event.flags = remaining
        let flags = try XCTUnwrap(NSEvent(cgEvent: event))
        XCTAssertEqual(flags.type, .flagsChanged)
        controlIsDown = false
        try XCTUnwrap(window.window).sendEvent(flags)
    }

    func controlTab() throws { try send(tabKeyCode, .maskControl) }

    /// ⌃⇥ held past the hold delay: the cards show.
    func holdControlTab() async throws {
        controlIsDown = true
        try controlTab()
        XCTAssertFalse(switcher.isShowingCards, "no cards before the hold delay")
        try await wait("the cards after ⌃ is held") { self.switcher.isShowingCards }
    }

    var cardTargets: [NodeID] { switcher.cards.map(\.target) }
    var cardViews: [RecentTabCardView] { switcher.view?.cardViews ?? [] }

    // MARK: A tap

    func testATapGoesBackToTheTabShownBeforeAndASecondTapForth() async throws {
        let a = try await openTab("/page/a", title: "Page a")
        let b = try await openTab("/page/b", title: "Page b")
        let aView = a.webView, aCommits = a.committedNavigationCount
        XCTAssertTrue(window.selectedTab === b)

        try controlTab()
        XCTAssertTrue(window.selectedTab === b, "nothing changes while ⌃ is down")
        try releaseControl()
        XCTAssertTrue(window.selectedTab === a, "a tap shows the tab shown before")
        XCTAssertFalse(switcher.isShowingCards, "a tap draws no cards")
        XCTAssertTrue(a.webView === aView, "the same live page")
        XCTAssertEqual(a.committedNavigationCount, aCommits, "without a reload")
        XCTAssertTrue(window.window?.firstResponder === a.webView, "the page has the keyboard, as after a sidebar click")

        try controlTab()
        try releaseControl()
        XCTAssertTrue(window.selectedTab === b, "a second tap goes back to the tab before that")

        // The hold delay ending without ⌃ down (its release went elsewhere) ends the switch as a tap.
        controlIsDown = false
        try controlTab()
        try await wait("the switch to end on its own") { !self.switcher.isActive }
        XCTAssertTrue(window.selectedTab === a)
        XCTAssertFalse(switcher.isShowingCards)
    }

    /// Chosen from the Tabs menu, the command is a tap.
    func testTheMenuItemIsATap() async throws {
        let a = try await openTab("/page/a", title: "Page a")
        _ = try await openTab("/page/b", title: "Page b")
        try performMenu("Tabs", "Recent Tabs Forward")
        XCTAssertTrue(window.selectedTab === a)
        XCTAssertFalse(switcher.isActive)
    }

    // MARK: Holding ⌃

    func testHoldingShowsTheRecentTabsNewestFirstAndReleaseShowsTheChosenOne() async throws {
        let a = try await openTab("/page/a", title: "Page a")
        let b = try await openTab("/page/b", title: "Page b")
        let c = try await openTab("/page/c", title: "Page c")
        // A favorite belongs to every space of the profile; a tab of another space is not this window's.
        let favorite = NodeID(), elsewhere = NodeID(), other = SpaceID()
        try browser.tryPerform([
            .openTab(id: favorite, url: server.url("/page/fav"), title: "Page fav", at: Location(.favorites(window.profileID))),
            .createSpace(id: other, profileID: window.profileID, name: "Other"),
            .openTab(id: elsewhere, url: server.url("/page/elsewhere"), title: "Page elsewhere", at: Location(.temporary(other))),
        ])
        window.select(node: favorite)
        window.select(node: b.nodeID)
        let d = try await openTab("/page/d", title: "Page d")
        let cView = c.webView, cCommits = c.committedNavigationCount

        try await holdControlTab()
        XCTAssertEqual(cardTargets, [d.nodeID, b.nodeID, favorite, c.nodeID, a.nodeID],
                       "the shown tab, then the space's tabs and favorites, newest first; never another space's")
        XCTAssertEqual(switcher.highlighted, 1)
        XCTAssertEqual(cardViews.count, 5)
        XCTAssertEqual(cardViews.map(\.isHighlighted), [false, true, false, false, false])
        XCTAssertTrue(window.selectedTab === d, "the page under the cards stays until ⌃ is let go")

        try controlTab()
        XCTAssertEqual(switcher.highlighted, 2)
        try send(tabKeyCode, [.maskControl, .maskShift])
        XCTAssertEqual(switcher.highlighted, 1, "⌃⇧⇥ goes back")
        try send(graveKey, .maskControl)
        XCTAssertEqual(switcher.highlighted, 0, "so does ⌃`")
        try send(graveKey, .maskControl)
        XCTAssertEqual(switcher.highlighted, 4, "wrapping to the oldest")
        try controlTab()
        XCTAssertEqual(switcher.highlighted, 0, "and forward to the first")
        try controlTab()
        try controlTab()
        try controlTab()
        XCTAssertEqual(cardViews.map(\.isHighlighted), [false, false, false, true, false])

        try releaseControl()
        XCTAssertTrue(window.selectedTab === c, "releasing ⌃ shows the highlighted card's tab")
        XCTAssertTrue(c.webView === cView, "its live page")
        XCTAssertEqual(c.committedNavigationCount, cCommits, "without a reload")
        XCTAssertFalse(switcher.isShowingCards)
        XCTAssertNil(switcher.view?.superview, "the cards leave the window")
    }

    func testTheSwitcherShowsAtMostNineTabs() async throws {
        for index in 0..<11 { window.newTab(url: server.url("/page/n\(index)")) }
        let newest = Array(window.state.children(of: .temporary(window.spaceID)).prefix(9).map(\.id))
        try await holdControlTab()
        XCTAssertEqual(cardTargets, newest)
        XCTAssertEqual(cardViews.count, 9)
        try send(escapeKey, .maskControl)
    }

    /// The bug this guards: in a window 760 points wide the nine cards made a row 968 points wide, so the
    /// oldest cards ran past the window's edge. Six of the narrowest cards fit: 760 less two 40-point margins
    /// and two 12-point paddings leaves 656, and each card takes 96 plus a 10-point gap.
    func testANarrowWindowShowsOnlyTheCardsThatFitInsideIt() async throws {
        for index in 0..<11 { window.newTab(url: server.url("/page/n\(index)")) }
        window.window?.setContentSize(NSSize(width: 760, height: 560))
        let newest = Array(window.state.children(of: .temporary(window.spaceID)).prefix(6).map(\.id))
        try await holdControlTab()
        XCTAssertEqual(cardTargets, newest, "the six newest")
        let overlay = try XCTUnwrap(switcher.view)
        XCTAssertEqual(overlay.bounds.width, 760)
        XCTAssertTrue(overlay.bounds.insetBy(dx: 40, dy: 0).contains(overlay.row.frame),
                      "the row \(overlay.row.frame) stays inside the window's 40-point margins")
        try await saveScreenshot("recent-tabs-narrow", appearance: .aqua)
        try send(graveKey, .maskControl)
        try send(graveKey, .maskControl)
        XCTAssertEqual(switcher.highlighted, 5, "going back from the first card wraps to the last one shown")
        try send(escapeKey, .maskControl)
    }

    func testEscapeCancelsAndWClosesTheHighlightedTab() async throws {
        let a = try await openTab("/page/a", title: "Page a")
        let b = try await openTab("/page/b", title: "Page b")
        let c = try await openTab("/page/c", title: "Page c")

        try await holdControlTab()
        XCTAssertEqual(cardTargets, [c.nodeID, b.nodeID, a.nodeID])
        try send(wKey, .maskControl)
        XCTAssertNil(window.state.children(of: .temporary(window.spaceID)).first { $0.id == b.nodeID },
                     "W closes the highlighted tab")
        XCTAssertTrue(window.state.archiveEntries(in: window.profileID).contains { $0.id == b.nodeID }, "to the archive, as ⌘W does")
        XCTAssertEqual(cardTargets, [c.nodeID, a.nodeID], "its card goes; the switch goes on")
        XCTAssertEqual(switcher.highlighted, 1)
        XCTAssertEqual(cardViews.count, 2)
        XCTAssertTrue(window.selectedTab === c)

        try send(escapeKey, .maskControl)
        XCTAssertFalse(switcher.isActive, "Escape cancels")
        XCTAssertFalse(switcher.isShowingCards)
        try releaseControl()
        XCTAssertTrue(window.selectedTab === c, "where the switch started")
    }

    /// A key pressed while the cards show is the switcher's: the page under them never gets it.
    func testThePageNeverGetsTheKeysOfASwitch() async throws {
        let a = try await openTab("/page/a", title: "Page a")
        let b = try await openTab("/page/b", title: "Page b")
        try await js("""
            window.seen = [];
            addEventListener('keydown', e => { window.seen.push(e.code); e.preventDefault(); }, true);
            """, in: b)
        XCTAssertTrue(window.window?.makeFirstResponder(b.webView) == true)
        try await holdControlTab()
        try send(fKey, .maskControl)
        try releaseControl()
        XCTAssertTrue(window.selectedTab === a, "a page that cancels keys does not keep ⌃⇥")
        try await Task.sleep(for: .milliseconds(300))
        let seen = try await js("return window.seen.join(',')", in: b) as? String
        XCTAssertEqual(seen, "")
    }

    // MARK: Pictures

    func testCardsShowThePageAsLastSeenAndASleepingPageItsIcon() async throws {
        let a = try await openTab("/page/a", title: "Page a")
        let b = try await openTab("/page/b", title: "Page b")
        let c = try await openTab("/page/c", title: "Page c")
        try await wait("pictures of the pages that left the screen") {
            self.switcher.pictures.image(for: a.nodeID) != nil && self.switcher.pictures.image(for: b.nodeID) != nil
        }
        XCTAssertEqual(switcher.pictures.image(for: a.nodeID)?.size.width, PagePictures.width)
        XCTAssertNil(switcher.pictures.image(for: c.nodeID), "the page on screen has none yet")

        browser.sleep(a.nodeID)
        XCTAssertNil(browser.liveTabs[a.nodeID], "the page sleeps")
        XCTAssertNil(switcher.pictures.image(for: a.nodeID), "its picture goes with it")

        try await holdControlTab()
        XCTAssertEqual(cardTargets, [c.nodeID, b.nodeID, a.nodeID])
        // The shown page's picture is taken as the switch starts, and its card updated when it arrives.
        try await wait("each card drawn: pictures, and a sleeping page's icon on the accent") {
            self.cardViews.map(\.panesShowPictures) == [[true], [true], [false]]
        }
        try await saveScreenshot("recent-tabs-cards")
        try await saveScreenshot("recent-tabs-cards-dark", appearance: .darkAqua)
        try controlTab()
        try releaseControl()
        let woken = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(woken.nodeID, a.nodeID)
        try await waitForLoad(woken, title: "Page a")
        XCTAssertEqual(woken.url, server.url("/page/a"), "choosing it wakes the page")
    }

    func testPicturesAreCappedAtNineAndGoWhenTheWindowCloses() async throws {
        var tabs: [BrowserTab] = []
        for index in 0..<11 { tabs.append(try await openTabAlone("/page/p\(index)", title: "Page p\(index)")) }
        try await wait("a picture of each page that left the screen, nine kept") {
            self.switcher.pictures.image(for: tabs[9].nodeID) != nil
        }
        XCTAssertEqual(switcher.pictures.count, 9)
        XCTAssertNil(switcher.pictures.image(for: tabs[0].nodeID), "the oldest picture goes first")

        // Closing a page takes its picture.
        window.closeNode(tabs[5].nodeID)
        XCTAssertNil(switcher.pictures.image(for: tabs[5].nodeID))

        let pictures = switcher.pictures
        window.window?.close()
        XCTAssertEqual(pictures.count, 0, "nothing is kept once the window closes")
    }

    // MARK: Split views

    func testASplitIsOneCardAndComesBackWhole() async throws {
        let a = try await openTab("/page/a", title: "Page a")
        let b = try await openTabAlone("/page/b", title: "Page b")
        window.select(node: a.nodeID)
        window.openSplitView(with: b.nodeID)
        let members = try XCTUnwrap(window.shownSplit?.members)
        XCTAssertEqual(Set(members), [a.nodeID, b.nodeID])
        let c = try await openTabAlone("/page/c", title: "Page c")
        XCTAssertNil(window.shownSplit, "a tab outside the split shows alone")

        try await holdControlTab()
        XCTAssertEqual(switcher.cards.count, 2, "the split's pages are one card")
        XCTAssertEqual(switcher.cards.first?.members, [c.nodeID])
        XCTAssertEqual(switcher.cards.last?.members, members)
        XCTAssertEqual(cardViews.last?.panesShowPictures.count, 2, "drawn side by side")
        try releaseControl()
        XCTAssertEqual(window.shownSplit?.members, members, "the split comes back whole")
        XCTAssertEqual(window.pageArea.panes.compactMap(\.shownTab).map(\.nodeID), members)

        try controlTab()
        try releaseControl()
        XCTAssertTrue(window.selectedTab === c)
        XCTAssertNil(window.shownSplit)
    }
}
