// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The approved plan for smoother motion: "The press changes Loon at once; only the picture catches up, with one fade
/// and one slide." These tests own the two lengths, and what the sidebar's rows and tiles do.
@MainActor
final class ListMotionTests: ShellTestCase {
    override var startsWithBlankTab: Bool { false }
    private var home: SpaceID!, reading: SpaceID!, folder: NodeID!
    private var kept: [NodeID] = [], inFolder: [NodeID] = [], tabs: [NodeID] = [], elsewhere: [NodeID] = [], stars: [NodeID] = []
    private var state: BrowserState { browser.state }
    private var sidebar: SidebarViewController { window.sidebar }
    private var outline: NSOutlineView { sidebar.outlineView }

    override func setUp() async throws {
        try await super.setUp()
        home = window.spaceID
        reading = SpaceID()
        try browser.tryPerform([.createSpace(id: reading, profileID: window.profileID, name: "Reading")])
        try showFarOffScreen(window)
        // Tall enough for every row, so none is pushed out of view.
        window.window?.setFrame(NSRect(x: -30000, y: -30000, width: 1000, height: 1000), display: false)
        Motion.reducedOverride = false
    }

    override func tearDown() async throws {
        Motion.reducedOverride = nil
        window?.window?.orderOut(nil)
        try await super.tearDown()
    }

    /// Four tabs in each space, two pinned tabs and an open folder of two, with the first tab of each space selected.
    /// `staged` shows pages without creating them.
    private func fill(staged: Bool = false) throws {
        window.show(space: home)
        let old = state.nodes.values.filter { $0.parentID == nil }.map { Command.deleteNode($0.id, discardKeptItems: true) }
        func ids(_ count: Int) -> [NodeID] { (0..<count).map { _ in NodeID() } }
        kept = ids(2); inFolder = ids(2); tabs = ids(4); elsewhere = ids(4); stars = ids(1); folder = NodeID()
        let profile = window.profileID
        func open(_ ids: [NodeID], _ name: String, at place: (Int) -> Location) -> [Command] {
            ids.enumerated().map { .openTab(id: $1, url: server.url("/page/\(name)\($0)"), title: "\(name) \($0)", at: place($0)) }
        }
        var commands = old + open(kept, "kept") { Location(.kept(profile), index: $0) }
        commands.append(.createFolder(id: folder, title: "Recipes", at: Location(.kept(profile), index: 2)))
        commands += open(inFolder, "recipe") { Location(.kept(profile), parent: folder, index: $0) }
        commands.append(.setFolderExpanded(folder, true))
        commands += open(tabs, "tab") { Location(.temporary(home), index: $0) }
        commands += open(elsewhere, "read") { Location(.temporary(reading), index: $0) }
        commands += open(stars, "star") { _ in Location(.favorites(profile)) }
        try browser.tryPerform(commands)
        window.show(space: reading)
        window.select(node: elsewhere[0], staged: staged)
        window.show(space: home)
        window.select(node: tabs[0], staged: staged)
    }

    private func settle() async throws {
        try await wait("the motion to end") { outline.window != nil && slides().isEmpty && leaving.isEmpty && fading.isEmpty && passing.isEmpty }
    }

    // MARK: Reading what is drawn

    /// The rows and tiles shown, top to bottom.
    private var listed: [NodeID] {
        sidebar.favoritesGrid.tiles.map(\.nodeID) + (0..<outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? SidebarItem)?.nodeID }
    }

    private var rowViews: [(id: NodeID, view: NSTableRowView)] {
        (0..<outline.numberOfRows).compactMap { row in
            guard let id = (outline.item(atRow: row) as? SidebarItem)?.nodeID, let view = outline.rowView(atRow: row, makeIfNecessary: false) else { return nil }
            return (id, view)
        }
    }

    /// How far from its place each row starts, below it when positive, summed over the slides still on it.
    private func slides() -> [NodeID: CGFloat] {
        var found: [NodeID: CGFloat] = [:]
        for (id, view) in rowViews {
            for slide in positionMotions(of: view) { found[id, default: 0] += (slide.fromValue as? NSValue)?.pointValue.y ?? 0 }
        }
        return found
    }

    private func positionMotions(of view: NSView) -> [CABasicAnimation] {
        (view.layer?.animationKeys() ?? []).compactMap { view.layer?.animation(forKey: $0) as? CABasicAnimation }
            .filter { $0.keyPath?.hasPrefix("position") == true }
    }

    /// The rows fading in. One hidden under its picture is held at 0 instead, as on a display too low for every row.
    private var fading: [NodeID] {
        rowViews.filter { row in
            (row.view.layer?.animationKeys() ?? []).contains {
                guard let fade = row.view.layer?.animation(forKey: $0) as? CABasicAnimation else { return false }
                return fade.keyPath == "opacity" && fade.toValue as? Double == 1
            }
        }.map(\.id)
    }

    /// The pictures of rows and tiles on their way out.
    private var leaving: [CALayer] {
        [outline.layer, sidebar.contentView.layer].flatMap { $0?.sublayers ?? [] }.filter { $0.name == Motion.leavingName }
    }

    /// The pictures that stand in for rows on their way past the list's end.
    private var passing: [CALayer] { (outline.layer?.sublayers ?? []).filter { $0.name == SidebarListMotion.passingName } }

    /// How far down `layer` its mask lets it show, at the start and at rest.
    private func wipe(of layer: CALayer) throws -> (start: CGFloat, end: CGFloat) {
        let mask = try XCTUnwrap(layer.mask)
        let slide = try XCTUnwrap(mask.animationKeys()?.compactMap { mask.animation(forKey: $0) as? CASpringAnimation }.first)
        return (mask.frame.maxY + (try XCTUnwrap(slide.fromValue as? NSValue)).pointValue.y, mask.frame.maxY)
    }

    private var rowHeight: CGFloat { Theme.rowHeight + outline.intercellSpacing.height }

    // MARK: Tests

    /// "One slide (220 ms, no bounce) and one fade (120 ms)."
    func testTheTwoMotionsHaveThePlansLengths() {
        let slide = Motion.slide("position", from: 0, to: 1), fade = Motion.fade(from: 0, to: 1)
        XCTAssertEqual(slide.perceptualDuration, 0.22, accuracy: 0.001)
        XCTAssertEqual(slide.bounce, 0, accuracy: 0.001)
        XCTAssertEqual(fade.duration, 0.12)
    }

    /// "4 presses at one point on a tab's x with no wait close 4 tabs."
    func testFourPressesAtOnePointCloseFourTabs() throws {
        try fill()
        sidebar.view.layoutSubtreeIfNeeded()
        let first = try XCTUnwrap(cell(of: tabs[0])), content = try XCTUnwrap(window.window?.contentView)
        let button = first.closeButton
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        for (press, tab) in tabs.enumerated() {
            try XCTUnwrap(cell(of: tab)).setHover(true)
            let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
            XCTAssertTrue(hit === cell(of: tab)?.closeButton, "press \(press + 1) lands on the next tab's x, not \(String(describing: hit))")
            try click(try XCTUnwrap(hit as? NSButton))
            XCTAssertFalse(listed.contains(tab), "press \(press + 1) closed its tab at once")
        }
        XCTAssertEqual(tabs.filter { state.nodes[$0]?.container == .temporary(home) }, [])
    }

    func testAClosedRowFadesWhileTheRowsBelowSlideUpAndTheNextPageShowsAtOnce() async throws {
        try fill()
        try await settle()
        window.closeNode(tabs[0])
        XCTAssertEqual(listed, stars + kept + [folder] + inFolder + Array(tabs[1...]))
        XCTAssertEqual(window.selectedNodeID, tabs[1])
        XCTAssertEqual(window.content.shownTab?.nodeID, tabs[1], "the page area shows the next page in the same turn")
        XCTAssertEqual(slides(), [tabs[1]: rowHeight, tabs[2]: rowHeight, tabs[3]: rowHeight], "only the rows below move, from one row down")
        XCTAssertEqual(leaving.count, 1, "the closed row fades out as a picture")
        XCTAssertEqual(fading, [])
        try await settle()
    }

    func testANewRowFadesInWhileTheOthersMakeRoom() async throws {
        try fill()
        try await settle()
        let new = try XCTUnwrap(window.newTab(url: server.url("/page/new"))).nodeID
        XCTAssertEqual(window.content.shownTab?.nodeID, new)
        XCTAssertEqual(fading, [new])
        XCTAssertEqual(slides(), Dictionary(uniqueKeysWithValues: tabs.map { ($0, -rowHeight) }))
        XCTAssertEqual(leaving.count, 0)
        // The row that leaves this place wipes the new one in, so the two titles are not read across each other.
        let layer = try XCTUnwrap(rowViews.first { $0.id == new }?.view.layer), edge = try wipe(of: layer)
        XCTAssertEqual(edge.start, 0, accuracy: 0.5)
        XCTAssertEqual(edge.end, rowHeight, accuracy: 0.5)
        try await wait("the wipe to go") { layer.mask == nil }
    }

    func testAFoldersRowsFadeAndTheRowsBelowSlide() async throws {
        try fill()
        try await settle()
        window.setFolder(folder, expanded: false)
        XCTAssertEqual(slides(), Dictionary(uniqueKeysWithValues: tabs.map { ($0, 2 * rowHeight) }))
        XCTAssertEqual(leaving.count, 2)
        // "Moving rows readable in every frame": New Tab, coming up over these rows, wipes them away and is not read across them.
        for picture in leaving {
            let edge = try wipe(of: picture)
            XCTAssertGreaterThanOrEqual(edge.start, picture.bounds.maxY - 0.5, "all of it is there at the start")
            XCTAssertLessThanOrEqual(edge.end, 0.5, "and nothing is left of it at rest")
        }
        try await settle()
        window.setFolder(folder, expanded: true)
        XCTAssertEqual(slides(), Dictionary(uniqueKeysWithValues: tabs.map { ($0, -2 * rowHeight) }))
        XCTAssertEqual(fading, inFolder)
    }

    /// "Moving rows readable in every frame": a list at its end scrolls as it shortens, and the closed row's picture goes
    /// from where the row was, not from where the list's new place puts it.
    func testARowClosedInAScrolledListFadesFromItsPlace() async throws {
        try fill()
        try await settle()
        let frame = try XCTUnwrap(window.window?.frame), scroll = try XCTUnwrap(outline.enclosingScrollView)
        window.window?.setFrame(NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - outline.visibleRect.height + 5 * rowHeight), display: true)
        outline.scrollRowToVisible(sidebar.row(of: tabs[3]))
        try await settle()
        let was = scroll.convert(outline.rect(ofRow: sidebar.row(of: tabs[2])), from: outline)
        window.closeNode(tabs[2])
        let picture = try XCTUnwrap(leaving.first), rest = scroll.convert(picture.frame, from: outline)
        XCTAssertGreaterThan(rest.minY, was.minY + 1, "the list scrolled")
        let slide = try XCTUnwrap(picture.animationKeys()?.compactMap { picture.animation(forKey: $0) as? CASpringAnimation }.first)
        XCTAssertEqual(rest.minY + (try XCTUnwrap(slide.fromValue as? NSValue)).pointValue.y, was.minY, accuracy: 0.5)
        XCTAssertLessThanOrEqual(try wipe(of: picture).end, 0.5, "the rows close over it")
    }

    /// "Moving rows readable in every frame": AppKit draws no words out of view, so a picture with its words stands in for
    /// a row pushed past the list's end, or half past it, until it is there.
    func testARowPushedPastTheEndKeepsItsWordsOnTheWay() async throws {
        try fill()
        window.setFolder(folder, expanded: false)
        try await settle()
        let end = outline.rect(ofRow: sidebar.row(of: tabs[3])).maxY + rowHeight / 2, frame = try XCTUnwrap(window.window?.frame)
        window.window?.setFrame(NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - outline.visibleRect.maxY + end), display: true)
        try await settle()
        XCTAssertEqual(outline.visibleRect.maxY, end, accuracy: 1, "there is room for half a row after the last tab")
        window.setFolder(folder, expanded: true)
        XCTAssertEqual(passing.map(\.frame.minY).sorted(), [tabs[2], tabs[3]].map { outline.rect(ofRow: sidebar.row(of: $0)).minY },
                       "the last two tabs, one of them half in view")
        for picture in passing {
            let slide = try XCTUnwrap(picture.animationKeys()?.compactMap { picture.animation(forKey: $0) as? CASpringAnimation }.first)
            XCTAssertEqual((slide.fromValue as? NSValue)?.pointValue.y ?? 0, -2 * rowHeight, accuracy: 0.5, "from where the row was")
        }
        let hidden = try XCTUnwrap(rowViews.first { $0.id == tabs[2] }).view
        XCTAssertTrue(hidden.layer?.animationKeys()?.contains("passing") == true, "the row is not drawn under its picture")
        window.setFolder(folder, expanded: false)
        XCTAssertEqual(passing.count, 0, "the rows are all in view again")
        XCTAssertFalse(rowViews.contains { $0.view.layer?.animationKeys()?.contains("passing") == true }, "and drawn themselves")
    }

    /// Two favorites on their way are never drawn across each other: the one that makes room wipes the new one in.
    func testANewFavoriteComesInBesideTheOneThatMakesRoom() async throws {
        try fill()
        try await settle()
        XCTAssertTrue(window.moveNodes([tabs[0]], to: Location(.favorites(window.profileID), index: 0), takeSelection: false))
        let tiles = sidebar.favoritesGrid.tiles
        XCTAssertEqual(tiles.map(\.nodeID), [tabs[0]] + stars)
        let mask = try XCTUnwrap(tiles[0].layer?.mask)
        let slide = try XCTUnwrap(mask.animationKeys()?.compactMap { mask.animation(forKey: $0) as? CASpringAnimation }.first)
        let next = try XCTUnwrap(positionMotions(of: tiles[1]).first?.fromValue as? NSValue).pointValue.x
        XCTAssertLessThan(next, -1, "the favorite that was there slides aside")
        XCTAssertEqual(mask.frame.maxX, tiles[1].frame.minX - tiles[0].frame.minX, accuracy: 0.5, "it shows up to that one, at rest")
        XCTAssertEqual((slide.fromValue as? NSValue)?.pointValue.x ?? 0, next, accuracy: 0.5, "and on the way there")
    }

    /// "The dropped row slides from the drop point."
    func testADroppedRowSlidesFromWhereItWasLetGo() async throws {
        try fill()
        try await settle()
        let drag = try dragPasteboard(for: [tabs[3]])
        let row = outline.rect(ofRow: sidebar.row(of: tabs[1]))
        // Let go over the lower half of the second tab, taken by its middle.
        let pointer = NSPoint(x: row.midX + 12, y: row.midY + 6)
        let drop = FakeDrag(pasteboard: drag.draggingPasteboard, source: outline, location: outline.convert(pointer, to: nil))
        XCTAssertTrue(acceptDrop(drop, item: sidebar.item(.section(.temporary)), index: 1))
        XCTAssertEqual(state.children(of: .temporary(home)).map(\.id), [tabs[0], tabs[3], tabs[1], tabs[2]])
        XCTAssertEqual(try XCTUnwrap(slides()[tabs[3]]), 6, accuracy: 0.5, "from under the pointer, not from its old place")
        XCTAssertEqual(try XCTUnwrap(slides()[tabs[1]]), -rowHeight, accuracy: 0.5)
        XCTAssertNil(slides()[tabs[0]])
    }

    /// "Rows go on from where they are drawn": a second close mid-slide adds to the first one's slide.
    func testASecondCloseMidSlideDoesNotJump() async throws {
        try fill()
        try await settle()
        window.closeNode(tabs[1])
        window.closeNode(tabs[2])
        XCTAssertEqual(slides(), [tabs[3]: 2 * rowHeight])
        try await settle()
    }

    /// "With Reduce Motion, slides become cuts and the 120 ms fades stay."
    func testReduceMotionKeepsTheFadesAndCutsTheSlides() async throws {
        try fill()
        try await settle()
        Motion.reducedOverride = true
        window.closeNode(tabs[1])
        XCTAssertEqual(slides(), [:])
        XCTAssertEqual(leaving.count, 1)
        let new = try XCTUnwrap(window.newTab(url: server.url("/page/new"))).nodeID
        XCTAssertEqual(slides(), [:])
        XCTAssertEqual(fading, [new])
    }

    /// "The new row lights at once, the old one's highlight fades."
    func testTheOldHighlightFadesOffItsRow() async throws {
        try fill()
        try await settle()
        window.select(node: tabs[2])
        let old = try XCTUnwrap(rowViews.first { $0.id == tabs[0] }).view, new = try XCTUnwrap(rowViews.first { $0.id == tabs[2] }).view
        XCTAssertTrue(new.isSelected)
        XCTAssertFalse(old.isSelected)
        XCTAssertEqual(old.layer?.sublayers?.filter { $0.name == Motion.leavingName }.count, 1)
        XCTAssertEqual(new.layer?.sublayers?.filter { $0.name == Motion.leavingName }.count ?? 0, 0)
        XCTAssertEqual(slides(), [:])
    }

    /// "The page itself still changes in one frame": filmed on a real screen, a page put back in the window sometimes
    /// missed its first frame, and the empty page area showed. The page before it lies behind it that long, without the
    /// keyboard, and is gone right after.
    func testThePageBeforeLiesBehindALoadedOneForAMoment() async throws {
        try fill()
        for id in [tabs[0], tabs[1]] {
            window.select(node: id)
            try await waitForLoad(try XCTUnwrap(browser.liveTabs[id]))
        }
        let first = try XCTUnwrap(browser.liveTabs[tabs[0]]?.pageView), second = try XCTUnwrap(browser.liveTabs[tabs[1]]?.pageView)
        let area = window.content.webContainer
        try await wait("the page before to go") { area.subviews == [second] }
        window.window?.makeFirstResponder(second.keyView)
        window.select(node: tabs[0])
        XCTAssertEqual(area.subviews, [second, first], "the new page on top, the old one behind it")
        XCTAssertFalse((window.window?.firstResponder as? NSView)?.isDescendant(of: second) == true, "a key press reaches no page left behind")
        // Back again at once: the page chosen last stays.
        window.select(node: tabs[1])
        XCTAssertEqual(area.subviews, [first, second])
        try await wait("the page before to go") { area.subviews == [second] }
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(area.subviews, [second], "the first switch's end takes nothing away")
    }

    // MARK: The rule

    private enum Press: CaseIterable { case close, open, pin, unpin, moveToTop, folder, space }

    /// What the sidebar must show, worked out from the presses alone.
    private struct Expected {
        var tiles: [NodeID], kept: [NodeID], folder: NodeID, inFolder: [NodeID], folderIsOpen = true
        var tabs: [SpaceID: [NodeID]], selected: [SpaceID: NodeID], space: SpaceID

        var rows: [NodeID] { tiles + kept + [folder] + (folderIsOpen ? inFolder : []) + tabs[space]! }
    }

    /// The rule: after any order of closing, opening, pinning, unpinning, moving, folder and space presses, the rows,
    /// selection and page are final at once, every moved row ends at its place, and no fading picture takes a click.
    /// Every order of three presses is tried, each on a library filled again, with no wait in between.
    func testAnyThreePressesLeaveTheSidebarFinalAtOnce() async throws {
        // Pages are shown but not created, as after a launch in safe mode: a thousand of them would only cost time.
        browser.launchRecovery = LaunchRecovery(directory: dataDirectory, shiftHeld: true)
        for first in Press.allCases {
            for second in Press.allCases {
                for third in Press.allCases {
                    try fill(staged: true)
                    var expected = Expected(tiles: stars, kept: kept, folder: folder, inFolder: inFolder,
                                            tabs: [home: tabs, reading: elsewhere], selected: [home: tabs[0], reading: elsewhere[0]], space: home)
                    var done: [Press] = []
                    for press in [first, second, third] {
                        done.append(press)
                        try perform(press, &expected)
                        try check(expected, after: done.map { "\($0)" }.joined(separator: ", "))
                    }
                    guard testRun?.failureCount == 0 else { return }
                }
            }
            try await settle()
        }
        XCTAssertTrue(sidebar.view.window?.isVisible == true, "the motion played")
    }

    private func perform(_ press: Press, _ expected: inout Expected) throws {
        let space = expected.space, profile = window.profileID
        switch press {
        case .close:
            let closed = expected.tabs[space]!.removeFirst()
            if expected.selected[space] == closed { expected.selected[space] = expected.tabs[space]![0] }
            window.closeNode(closed)
        case .open:
            // As opening a link does, without creating its page.
            let new = NodeID()
            expected.tabs[space]!.insert(new, at: 0)
            expected.selected[space] = new
            browser.perform([.openTab(id: new, url: server.url("/page/new"), title: "New", at: Location(.temporary(space), index: 0))], in: window)
            window.select(node: new, staged: true)
        case .pin:
            let pinned = expected.tabs[space]!.removeFirst()
            expected.kept.insert(pinned, at: 0)
            XCTAssertTrue(window.moveNodes([pinned], to: Location(.kept(profile), index: 0), takeSelection: false))
        case .unpin:
            guard !expected.kept.isEmpty else { return }
            let loosened = expected.kept.removeFirst()
            expected.tabs[space]!.insert(loosened, at: 0)
            XCTAssertTrue(window.moveNodes([loosened], to: Location(.temporary(space), index: 0), takeSelection: false))
        case .moveToTop:
            let moved = expected.tabs[space]!.removeLast()
            expected.tabs[space]!.insert(moved, at: 0)
            XCTAssertTrue(window.moveNodes([moved], to: Location(.temporary(space), index: 0), takeSelection: false))
        case .folder:
            expected.folderIsOpen.toggle()
            window.setFolder(folder, expanded: expected.folderIsOpen)
        case .space:
            expected.space = space == home ? reading : home
            window.show(space: expected.space)
        }
    }

    private func check(_ expected: Expected, after presses: String) throws {
        let selected = try XCTUnwrap(expected.selected[expected.space])
        XCTAssertEqual(listed, expected.rows, "the rows after \(presses)")
        XCTAssertEqual(window.selectedNodeID, selected, "the selection after \(presses)")
        XCTAssertEqual(window.content.shownTab?.nodeID, selected, "the page after \(presses)")
        let content = try XCTUnwrap(window.window?.contentView)
        for (id, view) in rowViews {
            let row = sidebar.row(of: id), place = outline.rect(ofRow: row)
            XCTAssertEqual(view.isSelected, id == selected, "the highlight after \(presses)")
            XCTAssertEqual(view.frame.minY, place.minY, accuracy: 0.5, "a row's place after \(presses)")
            for slide in positionMotions(of: view) {
                // The list's slides are added to the row's place; a space's slide says the place itself.
                let endsAtRest = slide.isAdditive ? (slide.toValue as? NSValue)?.pointValue == .zero
                    : slide.keyPath == "position.x" && slide.toValue as? CGFloat == view.layer?.position.x
                XCTAssertTrue(endsAtRest, "a slide ends at the row's place after \(presses), not \(String(describing: slide.toValue))")
            }
            guard outline.visibleRect.contains(place) else { continue }
            let middle = outline.convert(NSPoint(x: place.midX, y: place.midY), to: nil)
            let hit = content.hitTest(content.superview?.convert(middle, from: nil) ?? middle)
            XCTAssertTrue(hit?.isDescendant(of: view) == true || hit === outline, "a click on a row reaches it after \(presses), not \(String(describing: hit))")
        }
    }
}
