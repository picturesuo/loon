// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

extension ShellTestCase {
    /// Sends `target` one two-finger scroll event: `x` is the fingers' sideways movement in points (negative to the
    /// left, whichever way the Mac scrolls) and `time` its timestamp in seconds, which a swipe's speed is measured from.
    func trackpadScroll(_ target: NSView, _ phase: NSEvent.Phase, _ x: Int32, _ y: Int32 = 0, momentum: Int64 = 0,
                        flags: CGEventFlags = [], time: TimeInterval = 0) throws {
        // Synthetic gestures must not inherit the active desktop's modifier keys. The real handler
        // intentionally rejects a modified swipe, including a modifier held only on its first event.
        let source = try XCTUnwrap(CGEventSource(stateID: .privateState))
        func event(_ dx: Int32) throws -> NSEvent {
            let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                           wheel1: y, wheel2: dx, wheel3: 0))
            cg.flags = flags
            cg.timestamp = CGEventTimestamp(time * 1_000_000_000)
            // CG and NSEvent have different phase bit layouts.
            let cgPhase: CGScrollPhase? = switch phase {
            case .began: .began; case .changed: .changed; case .ended: .ended; case .cancelled: .cancelled
            default: nil
            }
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(cgPhase?.rawValue ?? 0))
            cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            return try XCTUnwrap(NSEvent(cgEvent: cg))
        }
        let raw = try event(x)
        let e = raw.isDirectionInvertedFromDevice ? raw : try event(-x)
        XCTAssertTrue(e.hasPreciseScrollingDeltas)
        XCTAssertEqual(e.modifierFlags.contains(.shift), flags.contains(.maskShift))
        XCTAssertEqual(e.phase, phase)
        XCTAssertEqual(e.momentumPhase.isEmpty, momentum == 0)
        XCTAssertEqual(e.timestamp, time, accuracy: 0.000_001)
        target.scrollWheel(with: e)
    }

    /// One turn of a mouse's wheel, which carries no gesture phases: `x` and `y` are AppKit's deltas (negative toward
    /// what lies to the right or below), in lines for a notched wheel or points for a smooth one.
    func wheelEvent(_ units: CGScrollEventUnit, x: Int32 = 0, y: Int32 = 0, flags: CGEventFlags = [],
                    time: TimeInterval) throws -> NSEvent {
        let source = try XCTUnwrap(CGEventSource(stateID: .privateState))
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: source, units: units, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0))
        cg.flags = flags
        cg.timestamp = CGEventTimestamp(time * 1_000_000_000)
        let event = try XCTUnwrap(NSEvent(cgEvent: cg))
        XCTAssertTrue(event.phase.isEmpty && event.momentumPhase.isEmpty)
        XCTAssertEqual(event.hasPreciseScrollingDeltas, units == .pixel)
        return event
    }

    /// The pictures a space swipe or switch lays over the sidebar while it shows another space's rows.
    var spacePictures: [CALayer] {
        let views = Set(window.sidebar.contentView.subviews.compactMap { $0.layer.map(ObjectIdentifier.init) })
        return (window.sidebar.contentView.layer?.sublayers ?? []).filter { !views.contains(ObjectIdentifier($0)) && $0.contents != nil }
    }

    /// Puts a window on screen, where alone motion plays and a swipe is followed, but far off every display and fully
    /// transparent.
    func showFarOffScreen(_ target: BrowserWindowController) throws {
        let shown = try XCTUnwrap(target.window)
        shown.setFrame(NSRect(x: -30000, y: -30000, width: 1000, height: 640), display: false)
        shown.alphaValue = 0
        shown.orderBack(nil)
    }
}

/// The two-finger space swipe follows the fingers and lets go early to cancel: the answer to "Should the sidebar
/// follow your fingers during a two-finger swipe?" on the plan for Loon's space-switch animation, and the request to
/// be able to swipe from space to space and make sure it works.
@MainActor
final class SpaceSwipeTests: ShellTestCase {
    private var home: SpaceID!, reading: SpaceID!
    private var homeTab: NodeID!, readingTab: NodeID!

    override func setUp() async throws {
        try await super.setUp()
        home = window.spaceID
        reading = SpaceID()
        homeTab = NodeID()
        readingTab = NodeID()
        try browser.tryPerform([
            .createSpace(id: reading, profileID: window.profileID, name: "Reading"),
            .createFolder(id: NodeID(), title: "Recipes", at: Location(.kept(window.profileID))),
            .createFolder(id: NodeID(), title: "Essays", at: Location(.kept(window.profileID))),
            .openTab(id: homeTab, url: server.url("/page/home"), title: "Home page", at: Location(.temporary(home))),
            .openTab(id: readingTab, url: server.url("/page/reading"), title: "Reading page", at: Location(.temporary(reading))),
        ])
        window.show(space: reading)
        window.select(node: readingTab)
        window.show(space: home)
        window.select(node: homeTab)
        try showFarOffScreen(window)
        Motion.reducedOverride = false
    }

    override func tearDown() async throws {
        Motion.reducedOverride = nil
        window?.window?.orderOut(nil)
        try await super.tearDown()
    }

    private var list: NSView { window.sidebar.outlineView.enclosingScrollView! }
    /// The first row of the shown space's own tabs: these rows and the heading move between spaces, not the whole list.
    private var tabRow: CALayer? { window.sidebar.visibleOwnRows(from: false).first?.layer }
    private var width: CGFloat { window.sidebar.contentView.bounds.width }

    /// How far a layer is drawn from where it is laid out, as the screen shows it now.
    private func shift(_ layer: CALayer?) throws -> CGFloat {
        CATransaction.flush()
        let layer = try XCTUnwrap(layer)
        return (layer.presentation() ?? layer).position.x - layer.position.x
    }

    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(600))
        CATransaction.flush()
        // On a busy Mac the slide's completion can come later than that.
        try await wait("the slide to end") { spacePictures.isEmpty && tabRow?.animation(forKey: "spaceSwitch") == nil }
        CATransaction.flush()
    }

    /// Waits for the slide to have moved the rows but not yet put them in place, when a fade beside it would show too.
    private func waitUntilRowsAreOnTheirWay() async throws {
        var first: CGFloat?
        try await wait("the rows to be on their way") {
            guard let left = try? abs(shift(tabRow)), left > 1 else { return false }
            guard let start = first else { first = left; return false }
            return left < start - 1
        }
    }

    func testTheListFollowsTheFingersAndLettingGoEarlyKeepsTheSpace() async throws {
        let homeRows = window.sidebar.rowSummaries().map { $0["title"] as? String }
        try trackpadScroll(list, .began, -4, time: 1)
        try trackpadScroll(list, .changed, -56, time: 1.1)
        XCTAssertEqual(window.spaceID, home, "a followed swipe does not switch at 56 pt")
        XCTAssertTrue(window.spaceMotion.isFollowingSwipe)
        XCTAssertEqual(try shift(window.sidebar.spaceHeading.layer), -60, accuracy: 0.5)
        XCTAssertEqual(try shift(tabRow), -60, accuracy: 0.5)

        // The next space is drawn beside the list, from its own rows, with the page it would show selected.
        let drawn = try XCTUnwrap(window.spaceMotion.swipeDrawings[reading]).rows
        XCTAssertEqual(drawn, [SpaceSwipeDrawing.Row(pages: [readingTab], isSelected: true)])
        XCTAssertEqual(spacePictures.count, 2, "the heading and the tabs")
        for picture in spacePictures { XCTAssertEqual(try shift(picture), width - 60, accuracy: 0.5) }
        let chip = try XCTUnwrap(window.sidebar.spaceBar.chips.first { $0.spaceID == reading })
        CATransaction.flush()
        let quiet = SpaceChip.otherSpaceStrength
        XCTAssertEqual(CGFloat(try XCTUnwrap(chip.layer?.presentation()?.opacity)), quiet + (1 - quiet) * 60 / width, accuracy: 0.01)

        // The window itself still shows the first space until the fingers let go.
        XCTAssertEqual(window.sidebar.rowSummaries().map { $0["title"] as? String }, homeRows)
        XCTAssertEqual(window.selectedNodeID, homeTab)

        try trackpadScroll(list, .changed, -50, time: 1.2)
        // The fingers rest, then lift short of half the sidebar's width.
        try trackpadScroll(list, .ended, 0, time: 1.5)
        try trackpadScroll(list, [], -40, momentum: 1, time: 1.51)
        XCTAssertFalse(window.spaceMotion.isFollowingSwipe)
        XCTAssertEqual(window.spaceID, home)
        XCTAssertEqual(window.selectedNodeID, homeTab)
        try await settle()
        XCTAssertEqual(try shift(tabRow), 0, accuracy: 0.01)
        XCTAssertNil(tabRow?.animation(forKey: "spaceSwitch"))
        XCTAssertTrue(spacePictures.isEmpty)
        XCTAssertEqual(CGFloat(try XCTUnwrap(chip.layer?.presentation()?.opacity)), quiet, accuracy: 0.01)

        // What the swipe drew is what the window shows once it switches: under the two folders every space shows, the
        // Reading page, selected.
        window.show(space: reading)
        let shown = window.sidebar.rowSummaries().compactMap { row in (row["id"] as? String).map { [$0: row["selected"] as? Bool] } }
        XCTAssertEqual(shown.count, 3)
        XCTAssertEqual(shown.last, [readingTab.description: true])
    }

    /// The approved plan to start the swipe without its freeze: "Tests count work, never time: a swipe makes no second
    /// sidebar and no row views", and it draws its neighbor once, only the rows in view.
    func testASwipeDrawsTheRowsInViewOnceAndMakesNoSidebarOrRowViews() async throws {
        // Far more rows than the list shows, in the space the swipe brings in.
        let days = (1...200).map { _ in NodeID() }
        try browser.tryPerform(days.enumerated().map { day, id in
            .openTab(id: id, url: URL(string: "https://lisbon-guide.invalid/day/\(day + 1)")!, title: "Lisbon, day \(day + 1)",
                     at: Location(.temporary(reading)))
        })
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let windows = NSApp.windows.count, sidebars = count(SidebarRootView.self), rows = count(NSTableRowView.self)
        try trackpadScroll(list, .began, -4, time: 1)
        try trackpadScroll(list, .changed, -56, time: 1.1)
        let first = spacePictures.map(ObjectIdentifier.init)
        XCTAssertEqual(first.count, 2, "the heading and the tabs")
        for step in 1...6 { try trackpadScroll(list, .changed, -12, time: 1.1 + 0.02 * Double(step)) }
        XCTAssertEqual(try shift(tabRow), -132, accuracy: 0.5)
        XCTAssertEqual(spacePictures.map(ObjectIdentifier.init), first, "drawn once, however far the fingers go on")
        XCTAssertEqual(NSApp.windows.count, windows, "no window for a second sidebar")
        XCTAssertEqual(count(SidebarRootView.self), sidebars, "no second sidebar")
        XCTAssertEqual(count(NSTableRowView.self), rows, "no row views")
        // Reading's 201 rows start where this space's one tab does, and only those down to the list's end are drawn.
        let outline = window.sidebar.outlineView
        let room = list.convert(list.bounds, to: outline).maxY - window.sidebar.ownRowsRect(from: false).minY
        let drawn = try XCTUnwrap(window.spaceMotion.swipeDrawings[reading]).rows
        XCTAssertEqual(drawn.count, Int((room / (Theme.rowHeight + outline.intercellSpacing.height)).rounded(.up)))
        XCTAssertEqual(Array(drawn.prefix(2)), [SpaceSwipeDrawing.Row(pages: [readingTab], isSelected: true),
                                                SpaceSwipeDrawing.Row(pages: [days[0]], isSelected: false)])
        try trackpadScroll(list, .ended, 0, time: 1.5)
        try await settle()
    }

    /// The approved plan to start the swipe without its freeze keeps "private windows as now": a private window has one
    /// space, so its rows stay where they are.
    func testASwipeInAPrivateWindowMovesNothing() async throws {
        try performMenu("File", "New Private Window")
        let privateWindow = try XCTUnwrap(browser.privateBrowsers.last?.windows.first)
        _ = try await openTab("/page/one", title: "Page one", in: privateWindow)
        try showFarOffScreen(privateWindow)
        defer { privateWindow.window?.orderOut(nil) }
        try await settle()
        let sidebar = privateWindow.sidebar
        let rows = try XCTUnwrap(sidebar.outlineView.enclosingScrollView)
        try trackpadScroll(rows, .began, -4, time: 1)
        try trackpadScroll(rows, .changed, -Int32(sidebar.contentView.bounds.width * 0.6), time: 1.2)
        XCTAssertFalse(privateWindow.spaceMotion.isFollowingSwipe)
        XCTAssertEqual(try shift(sidebar.spaceHeading.layer), 0, accuracy: 0.01)
        XCTAssertEqual(try shift(sidebar.visibleOwnRows(from: false).first?.layer), 0, accuracy: 0.01)
        try trackpadScroll(rows, .ended, 0, time: 1.5)
    }

    /// How many views of a kind the app's windows hold, shown or not.
    private func count<Kind: NSView>(_ kind: Kind.Type) -> Int {
        func tally(_ view: NSView) -> Int { view.subviews.reduce(view is Kind ? 1 : 0) { $0 + tally($1) } }
        return NSApp.windows.reduce(0) { $0 + ($1.contentView.map(tally) ?? 0) }
    }

    func testLettingGoPastHalfwayOrWithAFlickSwitchesOnce() async throws {
        // Slowly past half the sidebar's width: the switch finishes from where the fingers left the list.
        try trackpadScroll(list, .began, -4, time: 1)
        for step in 1...7 { try trackpadScroll(list, .changed, -Int32(width / 12), time: 1 + 0.05 * Double(step)) }
        XCTAssertEqual(window.spaceID, home)
        let left = try shift(tabRow)
        XCTAssertLessThan(left, -width / 2)
        try trackpadScroll(list, .ended, 0, time: 1.8)
        XCTAssertEqual(window.spaceID, reading)
        XCTAssertEqual(window.selectedNodeID, readingTab)
        // The arriving list starts where the pictured one was, not a whole width away.
        // Read from the slide itself: it covers about a point each millisecond, so where the row is drawn is already past it.
        let row = try XCTUnwrap(tabRow)
        let slide = try XCTUnwrap(row.animation(forKey: "spaceSwitch") as? CABasicAnimation)
        XCTAssertEqual(try XCTUnwrap(slide.fromValue as? CGFloat) - row.position.x, width + left, accuracy: 0.5)
        try trackpadScroll(list, [], -100, momentum: 1, time: 1.81)
        XCTAssertEqual(window.spaceID, reading, "the swipe's momentum switches nothing more")
        try await settle()
        XCTAssertTrue(spacePictures.isEmpty)

        // A short, quick swipe to the right is a flick: the previous space shows.
        try trackpadScroll(list, .began, 2, time: 3)
        try trackpadScroll(list, .changed, 14, time: 3.01)
        try trackpadScroll(list, .changed, 20, time: 3.03)
        try trackpadScroll(list, .ended, 0, time: 3.04)
        XCTAssertEqual(window.spaceID, home)
        try await settle()

        // Past half, then a flick back toward where it began: nothing switches.
        try trackpadScroll(list, .began, -4, time: 5)
        for step in 1...7 { try trackpadScroll(list, .changed, -Int32(width / 12), time: 5 + 0.05 * Double(step)) }
        try trackpadScroll(list, .changed, 30, time: 5.37)
        try trackpadScroll(list, .changed, 30, time: 5.39)
        try trackpadScroll(list, .ended, 0, time: 5.4)
        XCTAssertEqual(window.spaceID, home)
        try await settle()
        XCTAssertTrue(spacePictures.isEmpty)
    }

    /// The sidebar and the gutter fade from one space's color to the next's, in a switch and under a swipe (the approved
    /// plan for Loon's space-switch animation, and the request to keep Arc's change of color between spaces).
    func testTheSidebarAndGutterFadeBetweenTheTwoSpacesColors() async throws {
        window.sidebar.accessibilityDisplayOptions = { (false, false) }
        browser.setAccent(RGBAColor(sidebarHue: 24), of: home, in: window)
        browser.setAccent(RGBAColor(sidebarHue: 175), of: reading, in: window)
        browser.setSidebarGlass(.tinted, in: window)
        let gutter = try XCTUnwrap(window.pageArea.view as? TintedView)
        /// The red the sidebar and the gutter are drawn with now: orange has more of it than teal in both.
        func reds() throws -> [CGFloat] {
            CATransaction.flush()
            return try [window.sidebar.background, gutter].map { view in
                let color = try XCTUnwrap(view.layer?.presentation()?.backgroundColor ?? view.layer?.backgroundColor)
                return try XCTUnwrap(NSColor(cgColor: color)?.usingColorSpace(.sRGB)).redComponent
            }
        }
        func assertBetween(_ now: [CGFloat], _ orange: [CGFloat], _ teal: [CGFloat], _ when: String) {
            for part in 0..<2 {
                XCTAssertLessThan(now[part], orange[part] - 0.001, "\(when), part \(part)")
                XCTAssertGreaterThan(now[part], teal[part] + 0.001, "\(when), part \(part)")
            }
        }
        try await settle()
        let orange = try reds()
        window.show(space: reading)
        try await waitUntilRowsAreOnTheirWay()
        let switching = try reds()
        try await settle()
        let teal = try reds()
        for part in 0..<2 { XCTAssertGreaterThan(orange[part], teal[part] + 0.01, "each space has its own color, part \(part)") }
        assertBetween(switching, orange, teal, "during the switch")
        window.show(space: home)
        try await settle()

        try trackpadScroll(list, .began, -4, time: 1)
        try trackpadScroll(list, .changed, -Int32(width / 4), time: 1.1)
        let quarter = try reds()
        assertBetween(quarter, orange, teal, "under the fingers")
        try trackpadScroll(list, .changed, -Int32(width / 4), time: 1.2)
        XCTAssertEqual(window.spaceID, home)
        assertBetween(try reds(), quarter, teal, "farther on")
        try trackpadScroll(list, .changed, Int32(width / 2) - 10, time: 1.4)
        try trackpadScroll(list, .ended, 0, time: 1.8)
        try await settle()
        XCTAssertEqual(try reds(), orange, "letting go early brings the first space's color back")
    }

    func testAModifierOrVerticalScrollNeverSwitchesAndReduceMotionSwitchesAt56Points() async throws {
        // A modifier pressed mid-swipe calls it off.
        try trackpadScroll(list, .began, -4, time: 1)
        try trackpadScroll(list, .changed, -80, time: 1.1)
        try trackpadScroll(list, .changed, -80, flags: .maskCommand, time: 1.2)
        XCTAssertFalse(window.spaceMotion.isFollowingSwipe)
        try trackpadScroll(list, .ended, 0, time: 1.3)
        XCTAssertEqual(window.spaceID, home)
        try await settle()
        // Scrolling the list up and down is never a swipe.
        try trackpadScroll(list, .began, 0, 6, time: 2)
        try trackpadScroll(list, .changed, -12, 20, time: 2.1)
        XCTAssertFalse(window.spaceMotion.isFollowingSwipe)
        try trackpadScroll(list, .ended, 0, time: 2.2)
        XCTAssertEqual(window.spaceID, home)

        // With Reduce Motion nothing follows the fingers: the space switches once, at 56 pt, as before.
        Motion.reducedOverride = true
        try trackpadScroll(list, .began, -4, time: 3)
        try trackpadScroll(list, .changed, -40, time: 3.1)
        XCTAssertFalse(window.spaceMotion.isFollowingSwipe)
        XCTAssertEqual(try shift(tabRow), 0, accuracy: 0.01)
        XCTAssertEqual(window.spaceID, home)
        try trackpadScroll(list, .changed, -16, time: 3.2)
        XCTAssertEqual(window.spaceID, reading)
        try trackpadScroll(list, .ended, 0, time: 3.3)
    }

    /// The requests that "folders should go across spaces" with the sidebar the same in each, and that nothing phase out between spaces: rows and the pictured neighbor keep their full strength and
    /// stay flat and in front of the sidebar's near-white wash, behind which they all but vanish in Light.
    func testRowsSlideFlatAtFullStrengthWhileWhatTheSpacesShareStaysStill() async throws {
        let sidebar = window.sidebar
        func check(_ when: String) throws {
            CATransaction.flush()
            let folders = try browser.state.children(of: .kept(window.profileID)).map {
                try XCTUnwrap(sidebar.outlineView.rowView(atRow: sidebar.row(of: $0.id), makeIfNecessary: false))
            }
            XCTAssertEqual(folders.count, 2)
            let still = folders + [list, sidebar.addressField, sidebar.reloadButton, sidebar.favoritesGrid.enclosingScrollView!, sidebar.spaceBar]
            XCTAssertGreaterThan(abs(try shift(tabRow)), 1, "\(when): the rows are moving")
            XCTAssertEqual(spacePictures.count, 2, "\(when): the other space's heading and rows")
            for layer in try [XCTUnwrap(sidebar.spaceHeading.layer), XCTUnwrap(tabRow)] + spacePictures {
                let shown = try XCTUnwrap(layer.presentation())
                XCTAssertEqual(shown.opacity, 1, "\(when)")
                XCTAssertTrue(CATransform3DIsIdentity(shown.transform), "\(when)")
            }
            // Core Animation draws siblings by `zPosition`, then in their order.
            let drawn = try XCTUnwrap(sidebar.contentView.layer?.sublayers).enumerated()
                .sorted { ($0.element.zPosition, $0.offset) < ($1.element.zPosition, $1.offset) }.map(\.element)
            let washes = [sidebar.lightWash, sidebar.background].map(\.layer)
            XCTAssertTrue(washes.allSatisfy { wash in drawn.prefix(2).contains { $0 === wash } }, "\(when): the washes are behind the rows")
            for view in still { XCTAssertEqual(try shift(view.layer), 0, "\(when): \(type(of: view))") }
        }
        try trackpadScroll(list, .began, -4, time: 1)
        try trackpadScroll(list, .changed, -Int32(width / 2), time: 1.2)
        try check("halfway through a swipe")
        try trackpadScroll(list, .ended, 0, time: 1.3)
        XCTAssertEqual(window.spaceID, reading)
        try await waitUntilRowsAreOnTheirWay()
        try check("finishing a swipe")
        try await settle()
        window.selectNextSpace(nil)
        try await waitUntilRowsAreOnTheirWay()
        try check("switching by key")
    }

    /// Folders specific to a space slide with it. Everything from the first of them down, the line and New Tab included,
    /// moves together; the shared folders above stay. Swiping back toward a space with none moves the tabs alone.
    func testAOneSpaceFolderSlidesWithTheLineNewTabAndTabsBelowIt() async throws {
        let sidebar = window.sidebar, plans = NodeID(), plain = SpaceID()
        let folders = browser.state.children(of: .kept(window.profileID)).map(\.id)
        // Swiping on from Home comes to Reading, which has the folder, and back to Plain, which has none.
        try browser.tryPerform([.createSpace(id: plain, profileID: window.profileID, name: "Plain"),
                                .createFolder(id: plans, title: "Plans", at: Location(.kept(window.profileID))),
                                .setFolderSpace(plans, reading)])
        window.window?.contentView?.layoutSubtreeIfNeeded()
        func shifts() throws -> (shared: [CGFloat], newTab: CGFloat, tab: CGFloat) {
            func layer(_ row: Int) -> CALayer? { sidebar.outlineView.rowView(atRow: row, makeIfNecessary: true)?.layer }
            return (try folders.map { try shift(layer(sidebar.row(of: $0))) },
                    try shift(layer(sidebar.outlineView.row(forItem: sidebar.item(.section(.temporary))))), try shift(tabRow))
        }
        try trackpadScroll(list, .began, -4, time: 1)
        try trackpadScroll(list, .changed, -96, time: 1.2)
        var now = try shifts()
        XCTAssertEqual(now.shared, [0, 0], "the shared folders stay")
        XCTAssertEqual(now.newTab, -100, accuracy: 0.5)
        XCTAssertEqual(now.tab, -100, accuracy: 0.5)
        XCTAssertEqual(window.spaceMotion.swipeDrawings[reading]?.rows.map(\.pages), [[plans], [], [readingTab]])
        // Turning back past the start brings the other neighbor in, beside which New Tab stays.
        try trackpadScroll(list, .changed, 200, time: 1.4)
        now = try shifts()
        XCTAssertEqual(now.shared, [0, 0])
        XCTAssertEqual(now.newTab, 0, "no folder on either side: New Tab stays")
        XCTAssertEqual(now.tab, 100, accuracy: 0.5)
        try trackpadScroll(list, .changed, -Int32(100 + width * 0.6), time: 1.6)
        try trackpadScroll(list, .ended, 0, time: 1.9)
        XCTAssertEqual(window.spaceID, reading)
        try await waitUntilRowsAreOnTheirWay()
        let folder = sidebar.outlineView.rowView(atRow: sidebar.row(of: plans), makeIfNecessary: false)?.layer
        XCTAssertGreaterThan(abs(try shift(folder)), 1, "the folder comes in with the rows below it")
        now = try shifts()
        XCTAssertEqual(now.shared, [0, 0])
        XCTAssertGreaterThan(abs(now.newTab), 1)
        try await settle()
        now = try shifts()
        XCTAssertEqual([now.newTab, now.tab, try shift(folder)], [0, 0, 0])
    }

    /// The request that sidebars be consistent across spaces: rows are pictured in the ink the window shows them in, so
    /// no text changes color as a space leaves or arrives.
    func testRowsArePicturedInTheInkTheWindowShowsThemIn() async throws {
        let homeRow = NodeID(), readingRow = NodeID()
        try browser.tryPerform([(homeRow, home!), (readingRow, reading!)].map { id, space in
            .openTab(id: id, url: URL(string: "https://same.invalid/")!, title: "Same page", at: Location(.temporary(space), index: 0))
        })
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            window.window?.appearance = NSAppearance(named: name)
            window.show(space: home)
            try await settle()
            let row = try ink(of: homeRow)
            try trackpadScroll(list, .began, -4, time: 1)
            try trackpadScroll(list, .changed, -Int32(width * 0.6), time: 1.2)
            // Both spaces have the page in the same place.
            XCTAssertEqual(try picturedStrength(at: row.place), row.strength, accuracy: 0.02, "arriving, \(name.rawValue)")
            try trackpadScroll(list, .ended, 0, time: 1.5)
            XCTAssertEqual(window.spaceID, reading)
            try await settle()
            XCTAssertEqual(try ink(of: readingRow).place, row.place)
            window.show(space: home)
            try await settle()
            window.selectNextSpace(nil)
            XCTAssertEqual(try picturedStrength(at: row.place), row.strength, accuracy: 0.02, "leaving, \(name.rawValue)")
            try await settle()
        }
    }

    /// Where a row's title is in the sidebar, and how see-through its color is.
    private func ink(of id: NodeID) throws -> (place: NSRect, strength: CGFloat) {
        let title = try XCTUnwrap(window.sidebar.nodeCell(of: id)).titleLabel
        let color = try XCTUnwrap(window.sidebar.rowStates().first { $0.id == id }?.titleColor)
        XCTAssertLessThan(color.alpha, 0.9, "see-through ink, which drawing twice would darken")
        return (title.convert(title.bounds, to: window.sidebar.contentView), color.alpha)
    }

    /// The least see-through point the pictures draw in `place` between them, were they all at rest.
    private func picturedStrength(at place: NSRect) throws -> CGFloat {
        let clear = try spacePictures.reduce(CGFloat(1)) { clear, layer in
            let picture = NSBitmapImageRep(cgImage: layer.contents as! CGImage)
            let scale = CGFloat(picture.pixelsWide) / layer.bounds.width
            let part = place.intersection(layer.frame)
            guard !part.isEmpty else { return clear }
            var most: CGFloat = 0
            for y in Int((layer.frame.maxY - part.maxY) * scale)..<Int((layer.frame.maxY - part.minY) * scale) {
                for x in Int((part.minX - layer.frame.minX) * scale)..<Int((part.maxX - layer.frame.minX) * scale) {
                    most = max(most, try XCTUnwrap(picture.colorAt(x: x, y: y)).alphaComponent)
                }
            }
            return clear * (1 - most)
        }
        return 1 - clear
    }

    /// The request that sidebar spacing be consistent: once the sidebar grew after a swipe, the arriving space's rows were
    /// scrolled 4 pt sideways, out of line with the heading.
    func testASwipeLeavesTheRowsLinedUpWithTheHeading() async throws {
        try XCTSkipIf(CGDisplayIsAsleep(CGMainDisplayID()) != 0, "AppKit scrolls the list only while the display is awake")
        // Rows past the list's height, as in the space it was found leaving.
        try browser.tryPerform((0..<40).map {
            .openTab(id: NodeID(), url: URL(string: "https://row-\($0).invalid/")!, title: "Row \($0)", at: Location(.temporary(home)))
        })
        window.show(space: home)
        try await settle()
        try trackpadScroll(list, .began, 4, time: 1)
        for step in 1...16 { try trackpadScroll(list, .changed, 9, time: 1 + 0.05 * Double(step)) }
        try trackpadScroll(list, .ended, 0, time: 2.4)
        XCTAssertEqual(window.spaceID, reading)
        try browser.tryPerform([.setSidebarWidth(300)])
        try await settle()
        let icon = try XCTUnwrap(window.sidebar.nodeCell(of: readingTab)).icon, heading = window.sidebar.spaceHeading.iconView
        XCTAssertEqual(icon.convert(NSPoint(x: icon.bounds.midX, y: 0), to: nil).x,
                       heading.convert(NSPoint(x: heading.bounds.midX, y: 0), to: nil).x, accuracy: 0.5)
    }

    /// The request to go between spaces with a horizontal scroll wheel, and Shift with an ordinary one: anywhere over the
    /// sidebar, one space for each push however many events it sends, with or without Reduce Motion.
    func testASidewaysWheelSwitchesOneSpaceForEachPushAnywhereOverTheSidebar() throws {
        try browser.tryPerform([.createSpace(id: SpaceID(), profileID: window.profileID, name: "Third")])
        let order = browser.state.spaces(in: window.profileID).map(\.id)
        XCTAssertEqual(order.count, 3, "with three, the next space and the previous one differ")
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let sidebar = window.sidebar
        func middle(_ view: NSView) -> NSPoint { view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil) }
        let places: [(String, NSPoint)] = try [
            ("a row", middle(XCTUnwrap(sidebar.nodeCell(of: homeTab)))),
            ("the room under the rows", list.convert(NSPoint(x: list.bounds.midX, y: list.bounds.maxY - 10), to: nil)),
            ("the heading", middle(sidebar.spaceHeading)),
            ("the address field", middle(sidebar.addressField)),
            ("the toolbar", middle(sidebar.reloadButton)),
            ("a space button", middle(XCTUnwrap(sidebar.spaceBar.chips.first))),
        ]
        let frame = try XCTUnwrap(window.window?.contentView?.superview)
        // To the view AppKit finds under the pointer while the event is the current one.
        func send(_ event: NSEvent, to point: NSPoint) throws {
            NSApp.postEvent(event, atStart: true)
            let current = try XCTUnwrap(NSApp.nextEvent(matching: .scrollWheel, until: .now + 1, inMode: .default, dequeue: true))
            try XCTUnwrap(frame.hitTest(point)).scrollWheel(with: current)
        }
        let wheels: [(String, CGScrollEventUnit, Int32, Int32, CGEventFlags)] = [
            ("notched", .line, 1, 0, []), ("smooth", .pixel, 12, 0, []),
            ("Shift, notched", .line, 0, 1, .maskShift), ("Shift, smooth", .pixel, 0, 12, .maskShift),
        ]
        var time = 10.0
        for reduce in [false, true] {
            Motion.reducedOverride = reduce
            for (place, point) in places {
                for (wheel, units, x, y, flags) in wheels {
                    for sign in [Int32(-1), 1] {
                        window.show(space: home)
                        // A window with no page is always editing its address.
                        if place == "the address field" { window.window?.makeFirstResponder(sidebar.addressField.textField) }
                        let start = try XCTUnwrap(order.firstIndex(of: home))
                        for push in 1...2 {
                            for _ in 0..<20 {
                                try send(wheelEvent(units, x: x * sign, y: y * sign, flags: flags, time: time), to: point)
                                time += 0.05
                            }
                            let expected = order[(start + 3 - Int(sign) * push + 3) % 3]
                            XCTAssertEqual(window.spaceID, expected, "\(wheel) wheel, \(sign), over \(place), push \(push)")
                            time += 1
                        }
                    }
                }
            }
        }
    }

    /// The request to make the wait between two pushes of the wheel shorter than the 0.25 seconds it was: a push 0.2 seconds
    /// after the last one switches again, while one long push with 0.1 seconds between its events stays one switch.
    func testASecondPushSoonAfterALongOneSwitchesAgain() throws {
        try browser.tryPerform([.createSpace(id: SpaceID(), profileID: window.profileID, name: "Third")])
        let order = browser.state.spaces(in: window.profileID).map(\.id)
        window.show(space: order[0])
        for event in 0..<20 {
            XCTAssertTrue(window.sidebar.handleSpaceSwipe(try wheelEvent(.line, x: -1, time: 10 + 0.1 * Double(event))))
        }
        XCTAssertEqual(window.spaceID, order[1], "one long push")
        XCTAssertTrue(window.sidebar.handleSpaceSwipe(try wheelEvent(.line, x: -1, time: 12.1)))
        XCTAssertEqual(window.spaceID, order[2], "a second push")
    }

    /// The constraint that the tab list still scrolls up and down: those turns, and any with ⌘, ⌥ or ⌃, stay the list's.
    func testAnUprightOrModifiedWheelIsLeftToTheList() throws {
        func turn(_ units: CGScrollEventUnit, x: Int32 = 0, y: Int32 = 0, flags: CGEventFlags = [], time: TimeInterval) throws {
            let event = try wheelEvent(units, x: x, y: y, flags: flags, time: time)
            XCTAssertFalse(window.sidebar.handleSpaceSwipe(event), "x \(x), y \(y), flags \(flags.rawValue)")
        }
        for step in 0..<10 {
            try turn(.pixel, x: step.isMultiple(of: 2) ? -3 : 0, y: -20, time: 1 + 0.02 * Double(step))
            try turn(.line, y: -1, time: 2 + 0.02 * Double(step))
        }
        for flags in [CGEventFlags.maskCommand, .maskAlternate, .maskControl] { try turn(.line, x: -1, flags: flags, time: 3) }
        XCTAssertEqual(window.spaceID, home)
    }
}
