// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// A space swipe draws the space it brings in from the store, with no second sidebar. The approved plan to start the
/// swipe without its freeze allows that only if nothing looks different: "only a pixel check in Light and Dark shows it
/// still matches the real rows". Each test swipes to a space and compares what the swipe drew beside the fingers with
/// the window's own heading and rows once it has switched, pixel by pixel. Hidden window, WebKit; open pages are the
/// fixture server's and the other rows are never loaded.
@MainActor
final class SpaceSwipeDrawingTests: ShellTestCase {
    private var home: SpaceID!, trip: SpaceID!

    override func setUp() async throws {
        try await super.setUp()
        home = window.spaceID
        trip = SpaceID()
        let homeTab = NodeID()
        try browser.tryPerform([
            .createSpace(id: trip, profileID: window.profileID, name: "Lisbon", icon: "airplane"),
            .openTab(id: homeTab, url: server.url("/page/home"), title: "Home page", at: Location(.temporary(home))),
        ])
        window.select(node: homeTab)
        try showFarOffScreen(window)
        Motion.reducedOverride = false
        // AppKit keeps a window's icons in its display's own colors and size, so how a pixel rounds depends on the display.
        // An exact match has been seen only on a wide-color one at 2 pixels a point.
        let shown = try XCTUnwrap(window.window)
        try XCTSkipUnless(shown.backingScaleFactor == 2 && shown.canRepresent(.p3),
                          "the pixels are compared only on a wide-color display at 2 pixels a point")
    }

    override func tearDown() async throws {
        Motion.reducedOverride = nil
        window?.window?.orderOut(nil)
        try await super.tearDown()
    }

    private var sidebar: SidebarViewController { window.sidebar }
    private var list: NSScrollView { sidebar.outlineView.enclosingScrollView! }

    /// Two folders every space of the profile shows above its own tabs.
    private func keepFolders() throws {
        try browser.tryPerform(["Recipes", "Essays"].map { .createFolder(id: NodeID(), title: $0, at: Location(.kept(window.profileID))) })
    }

    /// A row of a page not opened in this session.
    @discardableResult
    private func row(_ title: String, _ address: String, in space: SpaceID? = nil) throws -> NodeID {
        let id = NodeID()
        try browser.tryPerform([.openTab(id: id, url: URL(string: address)!, title: title, at: Location(.temporary(space ?? trip!)))])
        return id
    }

    /// A row whose page is open, after the trip's other rows: the fixture server's page `name`.
    private func page(_ name: String) async throws -> BrowserTab {
        window.show(space: trip)
        let tab = try XCTUnwrap(window.newTab(url: server.url("/page/\(name)"), index: Int.max))
        try await waitForLoad(tab)
        return tab
    }

    /// The cells of the rows in view, a split row's halves each.
    private var cells: [NodeCellView] {
        let outline = sidebar.outlineView, rows = outline.rows(in: outline.visibleRect)
        return (rows.location..<NSMaxRange(rows)).flatMap { row -> [NodeCellView] in
            switch outline.view(atColumn: 0, row: row, makeIfNecessary: false) {
            case let cell as NodeCellView: return [cell]
            case let cell as SplitRowCellView: return cell.halves
            default: return []
            }
        }
    }

    /// Waits for what changes a row after it first shows: the switch's motion, a page loading and the short names.
    private func rest() async throws {
        try await wait("the sidebar to rest") {
            self.window.window?.contentView?.layoutSubtreeIfNeeded()
            return self.spacePictures.isEmpty && self.browser.liveTabs.values.allSatisfy { !$0.isLoading }
                && self.cells.allSatisfy { !$0.awaitsName }
        }
    }

    /// Swipes from `start` to the space beside it, with the list scrolled `scrolled` points past the top of the space's
    /// own tabs, or of its own `folders`, and compares what the swipe drew of that space with what the window shows once it is there, in Light
    /// and in Dark.
    private func check(_ scene: String, from start: SpaceID? = nil, scrolled: CGFloat? = nil, folders: Bool = false,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        let start = start ?? home!, other = start == home ? trip! : home!
        let clip = list.contentView
        func scroll() async throws {
            try await rest()
            guard let scrolled else { return }
            let aim = NSPoint(x: clip.bounds.minX, y: sidebar.ownRowsRect(from: folders).minY + scrolled)
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: aim, size: clip.bounds.size)).origin)
            list.reflectScrolledClipView(clip)
            try await rest()
        }
        // A first visit opens the space's page, and a row's first time in view asks for its short name. The swipe draws
        // what is known by then.
        window.show(space: other)
        try await scroll()
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            window.window?.appearance = NSAppearance(named: look)
            window.show(space: start)
            try await scroll()
            if let scrolled {
                XCTAssertEqual(clip.bounds.minY, sidebar.ownRowsRect(from: folders).minY + scrolled, "\(scene): the list is scrolled", file: file, line: line)
            }
            try trackpadScroll(list, .began, -4, time: 1)
            try trackpadScroll(list, .changed, -Int32(sidebar.contentView.bounds.width * 0.6), time: 1.2)
            let drawing = try XCTUnwrap(window.spaceMotion.swipeDrawings[other], "\(scene): the swipe drew nothing", file: file, line: line)
            try trackpadScroll(list, .ended, 0, time: 1.5)
            XCTAssertEqual(window.spaceID, other, "\(scene): past half the sidebar's width switches", file: file, line: line)
            try await rest()
            let name = "\(scene), \(look == .aqua ? "Light" : "Dark")"
            // The rows without the scroller, which shows over them for a moment after a scroll.
            let tabs = clip.convert(sidebar.ownRowsRect(from: folders), from: sidebar.outlineView)
            try compare(drawing.heading, with: sidebar.spaceHeading, in: sidebar.spaceHeading.bounds, "\(name), heading", file: file, line: line)
            // Where the list fades at an edge with rows past it, the drawing carries the same fade (the sidebar looks
            // review found the list cut by hard lines there); the rows inside the fades match pixel for pixel.
            let scroller = try XCTUnwrap(list as? OverlayScrollView)
            let fades = scroller.edgeOpacity
            let drawnFade = (drawing.list?.mask as? CAGradientLayer)?.colors?.map { ($0 as! CGColor).alpha }
            XCTAssertEqual(drawnFade ?? [1, 1, 1, 1], [fades.top, 1, 1, fades.bottom], "\(name): the drawing fades where the list does",
                           file: file, line: line)
            var inside = clip.bounds
            if fades.top == 0 { inside.origin.y += OverlayScrollView.edgeFade; inside.size.height -= OverlayScrollView.edgeFade }
            if fades.bottom == 0 { inside.size.height -= OverlayScrollView.edgeFade }
            try compare(drawing.list, with: clip, in: inside.intersection(tabs),
                        corners: plateCorners.map { clip.convert($0, from: sidebar.outlineView) }, "\(name), rows", file: file, line: line)
        }
    }

    /// The corners of the chosen row's plate, with the half of its edge's line that falls outside it, in the outline.
    private var plateCorners: [NSRect] {
        let outline = sidebar.outlineView
        guard outline.selectedRow >= 0 else { return [] }
        let row = outline.rect(ofRow: outline.selectedRow), edge = SelectionStyle.contrastEdgeWidth / 2
        let plate = row.insetBy(dx: Theme.sidebarInset - edge, dy: max(0, (row.height - Theme.rowPlateHeight) / 2) - edge)
        let side = Theme.sidebarCorner + edge
        return [plate.minX, plate.maxX - side].flatMap { x in
            [plate.minY, plate.maxY - side].map { NSRect(x: x, y: $0, width: side, height: side) }
        }
    }

    /// Fails for each pixel of `part` in `shown` that the swipe's `layer` shows differently, or does not cover while the
    /// window draws something there. In the plate's `corners` a pixel may be one step of 255 off: how Core Graphics rounds
    /// a curve's edge depends on where in a picture it falls, so there the real row, photographed one row lower, differs
    /// from itself by as much.
    private func compare(_ layer: CALayer?, with part: NSView, in shown: NSRect, corners: [NSRect] = [], _ name: String,
                         file: StaticString, line: UInt) throws {
        let shownIn = try XCTUnwrap(part.window)
        let scale = shownIn.backingScaleFactor, colors = try XCTUnwrap(shownIn.colorSpace)
        let real = try XCTUnwrap(SpaceSwipeDrawing.bitmap(shown.size, scale: scale, colors: colors), file: file, line: line)
        SpaceSwitchMotion.photograph(part, in: shown, to: real)
        let drawn = try XCTUnwrap(SpaceSwipeDrawing.bitmap(shown.size, scale: scale, colors: colors), file: file, line: line)
        if let layer {
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: drawn)).cgContext
            let place = part.convert(layer.frame, from: sidebar.contentView)
            // The picture's own pixels, where the layer puts them; Core Graphics counts up from the bitmap's bottom.
            context.setBlendMode(.copy)
            context.interpolationQuality = .none
            let below = part.isFlipped ? shown.maxY - place.maxY : place.minY - shown.minY
            context.draw(layer.contents as! CGImage, in: CGRect(x: place.minX - shown.minX, y: below, width: place.width, height: place.height))
        }
        XCTAssertEqual([drawn.pixelsWide, drawn.pixelsHigh, drawn.bytesPerRow], [real.pixelsWide, real.pixelsHigh, real.bytesPerRow],
                       file: file, line: line)
        let mine = try XCTUnwrap(drawn.bitmapData), theirs = try XCTUnwrap(real.bitmapData)
        var differing = 0, inked = 0, most = 0, rounded = 0
        for y in 0..<real.pixelsHigh {
            for x in 0..<real.pixelsWide {
                let at = y * real.bytesPerRow + 4 * x
                if memcmp(mine + at, theirs + at, 4) != 0 {
                    let off = (0..<4).reduce(0) { max($0, abs(Int(mine[at + $1]) - Int(theirs[at + $1]))) }
                    let place = NSPoint(x: shown.minX + (CGFloat(x) + 0.5) / scale, y: shown.minY + (CGFloat(y) + 0.5) / scale)
                    if off == 1, corners.contains(where: { $0.contains(place) }) {
                        rounded += 1
                    } else {
                        differing += 1
                        most = max(most, off)
                    }
                }
                if theirs[at + 3] != 0 { inked += 1 }
            }
        }
        XCTAssertGreaterThan(inked, 0, "\(name): the window shows something to compare with", file: file, line: line)
        XCTAssertEqual(differing, 0, "\(name): pixels that differ, by \(most) of 255 at most, of \(real.pixelsWide * real.pixelsHigh)",
                       file: file, line: line)
        guard let directory = artifactsDirectory() else { return }
        let stem = "swipe-drawing-" + name.lowercased().replacingOccurrences(of: ", ", with: "-").replacingOccurrences(of: " ", with: "-")
        for (bitmap, kind) in [(drawn, "drawn"), (real, "window")] {
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: directory.appending(path: "\(stem)-\(kind).png"))
        }
        let counts = directory.appending(path: "swipe-drawing-pixels.txt")
        let said = (try? String(contentsOf: counts, encoding: .utf8)) ?? ""
        try (said + "\(name): \(differing) of \(real.pixelsWide * real.pixelsHigh) pixels differ, \(inked) drawn on, "
             + "\(rounded) a step off in the plate's corners\n")
            .write(to: counts, atomically: true, encoding: .utf8)
    }

    func testPlainRowsTheChosenRowAndShortNamesMatch() async throws {
        try keepFolders()
        try row("Flights from Chicago to Lisbon in May - Google Search", "https://www.google.com/search?q=flights+chicago+lisbon+may")
        try row("Lisbon - Wikipedia", "https://en.wikipedia.org/wiki/Lisbon")
        try row("Week 3 Reflection: Discussion Topic | PORT 101 | Course Site", "https://learn.example.edu/courses/101/topics/3")
        let packing = try row("Untitled document - Example Docs", "https://docs.example.com/d/8841")
        // A site whose icon Loon has saved, a name you set, and a tab with no page yet.
        let route = try XCTUnwrap(URL(string: "https://maps.example.org/route/belem-alfama"))
        let picture = FixtureServer.route(path: "/picture", query: nil, cookie: nil).body
        try window.context.favoriteIcons.store(XCTUnwrap(FavoriteIcons.thumbnail(picture)), origin: XCTUnwrap(FavoriteIcons.origin(route)),
                                               persistent: false)
        try row("Belém to Alfama on foot - Example Maps", route.absoluteString)
        try browser.tryPerform([.setCustomTitle(packing, "Packing list - for the trip"),
                                .openTab(url: BrowserTab.blank, at: Location(.temporary(trip!)))])
        // The open page is the chosen row, with a row under its plate's shadow.
        _ = try await page("itinerary")
        try row("Tram 28 timetable - Carris", "https://www.carris.example/tram-28")
        try await check("plain rows")
    }

    func testCompactRowsInTheNarrowestSidebarUnderTintedGlassMatch() async throws {
        try keepFolders()
        try row("Flights from Chicago to Lisbon in May - Google Search", "https://www.google.com/search?q=flights+chicago+lisbon+may")
        try row("Week 3 Reflection: Discussion Topic | PORT 101 | Course Site", "https://learn.example.edu/courses/101/topics/3")
        let mail = try await page("mail")
        mail.setMuted(true)
        try row("Tram 28 timetable - Carris", "https://www.carris.example/tram-28")
        browser.setSidebarGlass(.tinted, in: window)
        try browser.tryPerform([.setCompactSidebar(true), .setSidebarWidth(Double(SidebarViewController.minimumWidth))])
        try await check("compact rows")
    }

    func testASpaceInItsOwnColorMatches() async throws {
        try keepFolders()
        try row("Lisbon - Wikipedia", "https://en.wikipedia.org/wiki/Lisbon")
        // At this strength quiet text takes more ink over Home's blue than over the trip's yellow in Light, 0.60 against
        // 0.55, and less in Dark. So a drawing in Home's color differs in both.
        browser.setAccent(RGBAColor(accentHue: 232), of: home, in: window)
        browser.setAccent(RGBAColor(accentHue: 38), of: trip, in: window)
        browser.setSidebarGlass(.tinted, in: window)
        browser.setSidebarStrength(0.24, in: window)
        _ = try await page("itinerary")
        try await check("a space in its own color")
    }

    func testSplitRowsAndASplitPagesBadgeMatch() async throws {
        try keepFolders()
        try row("Lisbon - Wikipedia", "https://en.wikipedia.org/wiki/Lisbon")
        var pages: [BrowserTab] = []
        for name in ["hotels", "map", "weather", "trains"] { pages.append(try await page(name)) }
        try row("Tram 28 timetable - Carris", "https://www.carris.example/tram-28")
        // The keyboard's page is outlined in the space's own accent.
        var settings = try XCTUnwrap(browser.state.spaces[trip]).settings
        settings.accent = RGBAColor(red: 0.85, green: 0.25, blue: 0.2)
        try browser.tryPerform([.updateSpaceSettings(trip, settings)])
        for count in 2...SplitView.maximumPages {
            try browser.tryPerform([.setSplitView(trip, SplitView(members: pages.prefix(count).map(\.nodeID)))])
            window.select(node: pages[count - 1].nodeID)
            try await check("a split of \(count)")
        }
        // A split with a kept page has no row of its own: its tab shows which side it is on.
        try browser.tryPerform([.keepTab(pages[0].nodeID), .setSplitView(trip, SplitView(members: pages.prefix(2).map(\.nodeID)))])
        window.select(node: pages[1].nodeID)
        try await check("a split with a kept page")
    }

    func testCameraMicrophoneAndSpeakerGlyphsMatch() async throws {
        try keepFolders()
        let call = try await page("call"), camera = try await page("camera"), song = try await page("song")
        // WebKit holds camera requests until a page is in a visible window, so the states come through the seam.
        call.captureStateOverride = (camera: .active, microphone: .muted)
        call.setMuted(true)
        camera.captureStateOverride = (camera: .muted, microphone: .none)
        song.setMuted(true)
        try row("Fado playlist for the flight - Example Music", "https://music.example.com/playlist/fado")
        try await check("media glyphs")
    }

    /// Folders only one space shows, each with everything a kept row can be: the list is drawn from the first of them
    /// down, with the line and New Tab where that space has them.
    func testFoldersOnlyOneSpaceShowsMatchAndMoveTheRowsBelow() async throws {
        try keepFolders()
        let kept = Container.kept(window.profileID), plans = NodeID(), museums = NodeID(), shut = NodeID(), tiles = NodeID(), home = home!
        try browser.tryPerform([
            .createFolder(id: plans, title: "Lisbon plans", at: Location(kept)),
            .createFolder(id: museums, title: "Museums and other places for a rainy afternoon", at: Location(kept, parent: plans)),
            .openTab(id: tiles, url: server.url("/page/tiles"), title: "Page tiles", at: Location(kept, parent: museums)),
            .addWebApp(url: URL(string: "https://maps.example.org/")!, title: "Maps", at: Location(kept, parent: plans)),
            .createFolder(id: shut, title: "Packing", at: Location(kept)),
            .openTab(url: URL(string: "https://shoes.example/")!, title: "Walking shoes", at: Location(kept, parent: shut)),
            .setFolderExpanded(plans, true), .setFolderExpanded(museums, true),
            .setFolderSpace(plans, trip), .setFolderSpace(shut, trip),
        ])
        try row("Lisbon - Wikipedia", "https://en.wikipedia.org/wiki/Lisbon")
        _ = try await page("itinerary")
        try await check("one-space folders", folders: true)
        try await check("back from one-space folders", from: trip, folders: true)
        // The chosen page is in the folder, in a list scrolled into it.
        try browser.tryPerform((1...40).flatMap { day in [home, trip!].map {
            .openTab(url: URL(string: "https://lisbon-guide.example/day/\(day)")!, title: "Lisbon, day \(day)", at: Location(.temporary($0)))
        } })
        window.show(space: trip)
        window.select(node: tiles)
        try await rest()
        try await check("a chosen page in a one-space folder", folders: true)
        try browser.tryPerform([.setCompactSidebar(true)])
        try await check("one-space folders in a scrolled compact list", scrolled: 30, folders: true)
        // The one space has nothing else kept: no line, and no room for the caret, in the other.
        try browser.tryPerform([.setCompactSidebar(false)] + browser.state.children(of: kept).map(\.id).filter { $0 != plans && $0 != shut }
            .map { .deleteNode($0, discardKeptItems: true) })
        try await check("nothing else kept", folders: true)
        try await check("back to nothing kept", from: trip, folders: true)
        // The caret is for kept items only: over the heading, and always while they are hidden.
        let entered = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                           windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        sidebar.spaceHeading.mouseEntered(with: entered)
        try await check("the pointer over the heading, nothing else kept", folders: true)
        try await check("the pointer over the heading, back to nothing kept", from: trip, folders: true)
        sidebar.spaceHeading.mouseExited(with: entered)
        try browser.tryPerform([.setHidesKeptItems(true)])
        try await check("the only kept items hidden")
        try await check("back from the only kept items, hidden", from: trip)
    }

    func testAScrolledListMatchesWhereTheSwitchLeavesIt() async throws {
        try keepFolders()
        for space in [home!, trip!] {
            try browser.tryPerform((1...40).map {
                .openTab(url: URL(string: "https://lisbon-guide.example/day/\($0)")!, title: "Lisbon, day \($0): what to see and where to eat",
                         at: Location(.temporary(space)))
            })
        }
        _ = try await page("itinerary")
        // Two rows and half of the third, to the half point a trackpad leaves the list at.
        try await check("scrolled", scrolled: 100.5)
    }

    func testAShortSpaceBesideAScrolledOneIsDrawnFromItsTop() async throws {
        try keepFolders()
        try browser.tryPerform((1...40).map {
            .openTab(url: URL(string: "https://lisbon-guide.example/day/\($0)")!, title: "Lisbon, day \($0)", at: Location(.temporary(home)))
        })
        try row("Lisbon - Wikipedia", "https://en.wikipedia.org/wiki/Lisbon")
        _ = try await page("itinerary")
        try await check("a short space beside a scrolled one", scrolled: 600)
    }

    func testHeadingsMatch() async throws {
        // With nothing kept there is no caret, and a long name runs to the heading's end.
        try row("Lisbon - Wikipedia", "https://en.wikipedia.org/wiki/Lisbon")
        try browser.tryPerform([.renameSpace(trip, name: "Lisbon and Porto in May with the whole family"), .setSpaceIcon(trip, icon: "🌲")])
        try await check("a long name and an emoji")
        try keepFolders()
        try await check("a long name beside the caret's room")
        try browser.tryPerform([.renameSpace(trip, name: "Lisbon"), .setSpaceIcon(trip, icon: nil), .setHidesKeptItems(true)])
        try await check("an initial, the kept items hidden")
        // Home's loon.
        try await check("the first space", from: trip)
    }

    /// The plan for smoother motion has a closed row fade "as a picture". The picture is drawn from a note of the row's
    /// views, and nothing may look different as it takes the row's place.
    func testARowDrawnFromItsNoteMatchesTheRow() async throws {
        window.show(space: trip)
        try keepFolders()
        let kept = try row("Lisbon - Wikipedia", "https://en.wikipedia.org/wiki/Lisbon")
        try browser.tryPerform([.keepTab(kept)])
        let hovered = try row("Tram 28 timetable - Carris", "https://www.carris.example/tram-28")
        let song = try await page("song"), pages = [try await page("hotels"), try await page("map")]
        song.setMuted(true)
        try browser.tryPerform([.setSplitView(trip, SplitView(members: pages.map(\.nodeID)))])
        let outline = sidebar.outlineView
        for look in [NSAppearance.Name.aqua, .darkAqua] {
            window.window?.appearance = NSAppearance(named: look)
            for chosen in [song.nodeID, pages[1].nodeID] {
                window.select(node: chosen)
                try await wait("the last highlight to fade") {
                    (0..<outline.numberOfRows).allSatisfy { row in
                        outline.rowView(atRow: row, makeIfNecessary: false)?.layer?.sublayers?.contains { $0.name == Motion.leavingName } != true
                    }
                }
                try await rest()
                let event = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
                                                                 windowNumber: window.window!.windowNumber, context: nil, eventNumber: 0,
                                                                 trackingNumber: 0, userData: nil))
                outline.rowView(atRow: sidebar.row(of: hovered), makeIfNecessary: false)?.mouseEntered(with: event)
                try await rest()
                var seen = 0
                for row in 0..<outline.numberOfRows where outline.rect(ofRow: row).height > SidebarViewController.keptPlaceHeight * 2 {
                    let view = try XCTUnwrap(outline.rowView(atRow: row, makeIfNecessary: false) as? TabRowView)
                    let picture = try XCTUnwrap(RowNote(of: view).picture(in: outline))
                    picture.frame = sidebar.contentView.convert(view.bounds, from: view)
                    let corners = view.isSelected ? plateCorners.map { view.convert($0, from: outline) } : []
                    try compare(picture, with: view, in: view.bounds, corners: corners,
                                "row \(row), \(chosen == song.nodeID ? "a tab" : "a split") chosen, \(look == .aqua ? "Light" : "Dark")",
                                file: #filePath, line: #line)
                    seen += 1
                }
                XCTAssertEqual(seen, 7, "two folders, the kept tab, New Tab, two tabs and the split")
            }
        }
    }
}
