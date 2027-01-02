// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import SQLite3
import WebKit
import XCTest
@testable import LoonBrowser

/// Compatibility coverage for the old canvas and the data it wrote. Normal windows cannot open it;
/// HiddenEaselTests covers their behavior when they encounter these libraries.
@MainActor
final class EaselShellTests: ShellTestCase {
    override var startsWithBlankTab: Bool { false }
    var state: BrowserState { browser.state }

    override func openBrowser(persistsExtensionStorage: Bool = false) throws {
        try super.openBrowser(persistsExtensionStorage: persistsExtensionStorage)
        browser.testsLegacyCanvas = true
    }

    var canvas: EaselViewController { window.easel! }
    func shown() throws -> EaselDestination { try XCTUnwrap(canvas.destination) }

    func easelFolder(_ easel: NodeID, profile: ProfileID? = nil) -> URL {
        browser.easelStorage.folder(profile: profile ?? window.profileID, easel: easel)
    }

    func files(in folder: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [])
    }

    /// A pasteboard of the test's own, so the person's clipboard is never read or changed.
    func pasteboard(_ fill: (NSPasteboard) -> Void) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("loon-easel-test-\(UUID().uuidString)"))
        board.clearContents()
        fill(board)
        addTeardownBlock { @MainActor in board.releaseGlobally() }
        return board
    }

    /// A 300 × 200 picture: a teal field with an orange block in its top left corner.
    func fixtureImage() -> NSImage {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 200, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(srgbRed: 0.1, green: 0.6, blue: 0.6, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 300, height: 200).fill()
        NSColor(srgbRed: 0.95, green: 0.55, blue: 0.1, alpha: 1).setFill()
        NSRect(x: 0, y: 120, width: 120, height: 80).fill()
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: 300, height: 200))
        image.addRepresentation(rep)
        return image
    }

    func newEasel(file: StaticString = #filePath, line: UInt = #line) throws -> NodeID {
        let before = Set(state.nodes.keys)
        window.newEasel(nil)
        let made = state.nodes.values.filter { !before.contains($0.id) }
        XCTAssertEqual(made.count, 1, "one node was made, and no tab", file: file, line: line)
        return try XCTUnwrap(made.first { $0.kind == .easel }, file: file, line: line).id
    }

    func mouse(_ type: NSEvent.EventType, atWindowPoint point: NSPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                           windowNumber: window.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    /// The view a click at `point` (in window points) reaches, as the window finds it.
    func hit(_ point: NSPoint) -> NSView? {
        guard let frameView = window.window?.contentView?.superview else { return nil }
        return frameView.hitTest(frameView.convert(point, from: nil))
    }

    /// Presses at `start` in the item's own coordinates and drags by `offset` (right and down), as the pointer
    /// does: the press goes to the view the window finds there, and the drag and release follow it.
    func drag(_ item: EaselItemView, from start: NSPoint, by offset: NSSize,
              file: StaticString = #filePath, line: UInt = #line) throws {
        // Window points are worked out before the press: the item moves under the pointer while it drags.
        let pressed = item.convert(start, to: nil)
        func moved(_ fraction: CGFloat) -> NSPoint {
            NSPoint(x: pressed.x + offset.width * fraction, y: pressed.y - offset.height * fraction)
        }
        let target = try XCTUnwrap(hit(pressed), file: file, line: line)
        XCTAssertTrue(target === item, "the press reaches the item, not \(target)", file: file, line: line)
        target.mouseDown(with: mouse(.leftMouseDown, atWindowPoint: pressed))
        target.mouseDragged(with: mouse(.leftMouseDragged, atWindowPoint: moved(0.5)))
        target.mouseDragged(with: mouse(.leftMouseDragged, atWindowPoint: moved(1)))
        target.mouseUp(with: mouse(.leftMouseUp, atWindowPoint: moved(1)))
    }

    /// A click on the canvas at `point` (canvas points) where no item is, which gives the canvas the keyboard.
    func clickEmptyCanvas(at point: NSPoint, file: StaticString = #filePath, line: UInt = #line) throws {
        let pressed = canvas.canvas.convert(point, to: nil)
        let target = try XCTUnwrap(hit(pressed), file: file, line: line)
        XCTAssertTrue(target === canvas.canvas, "the click reaches the canvas, not \(target)", file: file, line: line)
        target.mouseDown(with: mouse(.leftMouseDown, atWindowPoint: pressed))
        target.mouseUp(with: mouse(.leftMouseUp, atWindowPoint: pressed))
    }

    /// ⌘V as the window sends it: Paste goes to the first responder and up its chain. Returns whether an item
    /// was added.
    func paste(_ board: NSPasteboard, file: StaticString = #filePath, line: UInt = #line) throws -> Bool {
        canvas.canvas.pasteboard = board
        let before = state.easelItems.count
        let responder = try XCTUnwrap(window.window?.firstResponder, file: file, line: line)
        XCTAssertTrue(responder.tryToPerform(#selector(EaselCanvasView.paste(_:)), with: nil), file: file, line: line)
        return state.easelItems.count > before
    }

    /// A drop on the canvas at `point` (canvas points), as AppKit delivers one: the canvas first says whether it
    /// takes what is dragged, and only then is handed the drop. Returns whether the drop was taken.
    func drop(_ board: NSPasteboard, at point: NSPoint) -> Bool {
        let info = FakeDrag(pasteboard: board, source: nil, location: canvas.canvas.convert(point, to: nil))
        guard canvas.canvas.draggingEntered(info) == .copy else { return false }
        return canvas.canvas.performDragOperation(info)
    }

    /// The hidden test app shows no menu, so this makes the call AppKit makes as the button's menu opens: it asks
    /// the menu's own delegate to update it. Returns the titles the menu then holds.
    @discardableResult
    func openSnapshotMenu(_ menu: NSMenu, file: StaticString = #filePath, line: UInt = #line) throws -> [String] {
        XCTAssertTrue(canvas.snapshotButton.menu === menu, "the menu is the one the button opens", file: file, line: line)
        let delegate = try XCTUnwrap(menu.delegate, "the menu has a delegate", file: file, line: line)
        delegate.menuNeedsUpdate?(menu)
        return menu.items.map(\.title)
    }

    /// Chooses the page `id` in the Snapshot of a Tab menu, as a person picks it, and returns at once: the
    /// picture is taken after.
    func chooseSnapshot(of id: NodeID, file: StaticString = #filePath, line: UInt = #line) throws {
        let menu = try XCTUnwrap(canvas.snapshotButton.menu, file: file, line: line)
        try openSnapshotMenu(menu)
        let index = try XCTUnwrap(menu.items.firstIndex { $0.representedObject as? NodeID == id }, file: file, line: line)
        menu.performActionForItem(at: index)
    }

    func offeredSnapshots() throws -> Set<NodeID> {
        let menu = try XCTUnwrap(canvas.snapshotButton.menu)
        try openSnapshotMenu(menu)
        return Set(menu.items.compactMap { $0.representedObject as? NodeID })
    }

    /// The colour of a saved picture at a point given as fractions of its width and height from the top left.
    func color(ofPicture url: URL, at x: CGFloat, _ y: CGFloat, file: StaticString = #filePath, line: UInt = #line) throws -> NSColor {
        let rep = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: url)), file: file, line: line)
        let color = rep.colorAt(x: Int(CGFloat(rep.pixelsWide - 1) * x), y: Int(CGFloat(rep.pixelsHigh - 1) * y))
        return try XCTUnwrap(color?.usingColorSpace(.sRGB), file: file, line: line)
    }

    /// Another program's connection taking the library's write lock, so Loon's saves fail until it is released.
    func holdWriteLock(file: StaticString = #filePath, line: UInt = #line) -> OpaquePointer? {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dataDirectory.appending(path: StorageNames.database).path(percentEncoded: false), &handle),
                       SQLITE_OK, file: file, line: line)
        XCTAssertEqual(sqlite3_exec(handle, "BEGIN EXCLUSIVE", nil, nil, nil), SQLITE_OK, file: file, line: line)
        return handle
    }

    func releaseWriteLock(_ handle: OpaquePointer?, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(sqlite3_exec(handle, "ROLLBACK", nil, nil, nil), SQLITE_OK, file: file, line: line)
        sqlite3_close(handle)
    }

    func deleteKey() -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.window!.windowNumber,
                         context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
    }

    // MARK: Journeys

    func testNewEaselTakesNotesPicturesAndSnapshotsAndKeepsThemAcrossRelaunch() async throws {
        let page = try await openTabAlone("/page/one", title: "Page one")
        try openBlankTab()
        let blank = try XCTUnwrap(window.selectedTab)

        let easel = try newEasel()
        let node = try XCTUnwrap(state.nodes[easel])
        XCTAssertEqual(node.container, .kept(window.profileID))
        XCTAssertEqual(node.displayTitle, "Easel")
        XCTAssertEqual(window.selectedNodeID, easel)
        XCTAssertNil(window.selectedTab)
        XCTAssertNil(browser.liveTabs[easel], "an easel has no page")
        XCTAssertTrue(window.content.shownEasel === canvas.view, "the canvas shows in the page area")
        XCTAssertTrue(window.window?.firstResponder === canvas.canvas, "the canvas takes the keyboard, so ⌘V reaches it")
        XCTAssertEqual(window.window?.title, "Easel")
        XCTAssertNil(state.nodes[blank.nodeID], "the untouched blank tab left when the easel was selected")
        let cell = try XCTUnwrap(cell(of: easel))
        XCTAssertEqual(cell.accessibilityLabel(), "Easel, easel")
        XCTAssertEqual([canvas.noteButton.title, canvas.pictureButton.title], ["Note", "Picture…"])

        // Only tabs with a page loaded are offered to snapshot.
        XCTAssertEqual(try offeredSnapshots(), [page.nodeID])

        // A note, typed into; its text is saved once typing pauses.
        canvas.noteButton.performClick(nil)
        let noteID = try XCTUnwrap(state.items(onEasel: easel).last?.id)
        XCTAssertEqual(state.easelItems[noteID]?.kind, .note)
        XCTAssertEqual(state.easelItems[noteID]?.text, "", "an empty note is a note")
        let text = try XCTUnwrap(canvas.itemViews[noteID]?.textView)
        text.insertText("Compare the two hotels", replacementRange: text.selectedRange())
        try await wait("the note's text to be saved") { self.state.easelItems[noteID]?.text == "Compare the two hotels" }

        // A pasted picture and a dropped image file; text and a file that is not an image add nothing. A click on
        // the empty canvas takes the keyboard from the note, so ⌘V pastes onto the canvas, not into the note.
        canvas.view.layoutSubtreeIfNeeded()
        let visible = canvas.scrollView.contentView.bounds
        try clickEmptyCanvas(at: NSPoint(x: visible.maxX - 30, y: visible.maxY - 30))
        let itemsBefore = state.items(onEasel: easel).count
        XCTAssertFalse(try paste(pasteboard { $0.setString("just words", forType: .string) }))
        let notImage = dataDirectory.appending(path: "notes.txt")
        try "plain".write(to: notImage, atomically: true, encoding: .utf8)
        XCTAssertFalse(drop(pasteboard { $0.writeObjects([notImage as NSURL]) }, at: NSPoint(x: 600, y: 420)))
        XCTAssertFalse(try paste(pasteboard { $0.writeObjects([notImage as NSURL]) }))
        XCTAssertEqual(state.items(onEasel: easel).count, itemsBefore)

        let image = fixtureImage()
        XCTAssertTrue(try paste(pasteboard { $0.writeObjects([image]) }))
        let pasted = try XCTUnwrap(state.items(onEasel: easel).last)
        XCTAssertEqual(pasted.kind, .picture)
        XCTAssertEqual(pasted.frame.width, 300, "a small picture shows at its own size")
        XCTAssertEqual(pasted.frame.height, 200)

        // A dropped file's bytes are read as a picture and written again, never copied as they came.
        let droppedFile = dataDirectory.appending(path: "dropped.tiff")
        try XCTUnwrap(image.tiffRepresentation).write(to: droppedFile)
        XCTAssertTrue(drop(pasteboard { $0.writeObjects([droppedFile as NSURL]) }, at: NSPoint(x: 600, y: 420)))
        let dropped = try XCTUnwrap(state.items(onEasel: easel).last)
        XCTAssertEqual(dropped.frame, EaselFrame(x: 450, y: 320, width: 300, height: 200), "centered where it was dropped")
        let droppedPNG = easelFolder(easel).appending(path: "\(dropped.id.rawValue.uuidString).png")
        let stored = try Data(contentsOf: droppedPNG)
        XCTAssertEqual(Array(stored.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], "stored as a PNG")
        XCTAssertNotEqual(stored, try Data(contentsOf: droppedFile))

        // A snapshot of the open page, chosen from the menu and pictured while the easel (not the page) is on screen.
        let known = Set(state.easelItems.keys)
        try chooseSnapshot(of: page.nodeID)
        try await wait("the snapshot") { self.state.items(onEasel: easel).contains { !known.contains($0.id) } }
        let snap = try XCTUnwrap(state.items(onEasel: easel).first { !known.contains($0.id) })
        let snapID = snap.id
        XCTAssertEqual(snap.kind, .snapshot)
        XCTAssertEqual(snap.sourceURL, server.url("/page/one"))
        XCTAssertEqual(snap.text, "Page one")
        XCTAssertEqual(canvas.itemViews[snapID]?.caption.stringValue, "Page one — \(server.url("/").host()!)")
        let snapImage = try XCTUnwrap(NSImage(contentsOf: easelFolder(easel).appending(path: "\(snapID.rawValue.uuidString).png")))
        XCTAssertGreaterThan(snapImage.size.width, 100)
        XCTAssertTrue(page.webView?.window == nil || page.webView?.window === window.window, "the page went back where it was")

        XCTAssertEqual(files(in: easelFolder(easel)), Set([pasted.id, dropped.id, snapID].map { "\($0.rawValue.uuidString).png" }))
        try await saveScreenshot("easel-filled")

        // Arranging: drag the note, resize it by its corner, and click the covered pasted picture to the front.
        canvas.view.layoutSubtreeIfNeeded()
        let noteView = try XCTUnwrap(canvas.itemViews[noteID])
        let noteFrame = try XCTUnwrap(state.easelItems[noteID]?.frame)
        try drag(noteView, from: NSPoint(x: noteFrame.width / 2, y: 8), by: NSSize(width: 120, height: 60))
        XCTAssertEqual(state.easelItems[noteID]?.frame,
                       EaselFrame(x: noteFrame.x + 120, y: noteFrame.y + 60, width: noteFrame.width, height: noteFrame.height))
        try drag(noteView, from: NSPoint(x: noteFrame.width - 4, y: noteFrame.height - 4), by: NSSize(width: 80, height: 40))
        XCTAssertEqual(state.easelItems[noteID]?.frame.width, noteFrame.width + 80)
        XCTAssertEqual(state.easelItems[noteID]?.frame.height, noteFrame.height + 40)
        // Neither smaller than it can be grabbed, nor past the canvas's top left.
        try drag(noteView, from: NSPoint(x: noteFrame.width + 76, y: noteFrame.height + 36), by: NSSize(width: -2000, height: -2000))
        XCTAssertEqual(state.easelItems[noteID]?.frame.width, EaselFrame.minimumSide)
        XCTAssertEqual(state.easelItems[noteID]?.frame.height, EaselFrame.minimumSide)
        try drag(noteView, from: NSPoint(x: 24, y: 8), by: NSSize(width: -5000, height: -5000))
        XCTAssertEqual(state.easelItems[noteID]?.frame.x, 0)
        XCTAssertEqual(state.easelItems[noteID]?.frame.y, 0)

        let pastedView = try XCTUnwrap(canvas.itemViews[pasted.id])
        try drag(pastedView, from: NSPoint(x: 20, y: 20), by: .zero)
        XCTAssertEqual(state.items(onEasel: easel).last?.id, pasted.id, "clicked to the front")
        XCTAssertTrue(canvas.canvas.subviews.last === pastedView)
        let arranged = state.items(onEasel: easel)

        // A relaunch brings back the row, every item, its text, place, size and stacking, and the pictures.
        try relaunch()
        XCTAssertEqual(window.selectedNodeID, easel, "the easel is shown again")
        XCTAssertEqual(state.items(onEasel: easel), arranged)
        XCTAssertEqual(state.easelItems[noteID]?.text, "Compare the two hotels")
        let reopened = try XCTUnwrap(window.easel)
        reopened.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(Set(reopened.itemViews.keys), Set(arranged.map(\.id)))
        for item in arranged {
            let view = try XCTUnwrap(reopened.itemViews[item.id])
            XCTAssertEqual(EaselFrame(view.frame), item.frame)
            if item.kind != .note { XCTAssertNotNil(view.imageView.image, "\(item.kind) picture came back") }
        }
        XCTAssertEqual(reopened.itemViews[noteID]?.textView?.string, "Compare the two hotels")
    }

    /// With the sidebar hidden nothing stays above an easel either (the hidden state "Nothing"): its
    /// canvas fills the island, and docking the sidebar from its peek keeps the easel shown.
    func testAnEaselFillsTheWindowWhileTheSidebarIsHidden() async throws {
        _ = try newEasel()
        window.sidebarItem.isCollapsed = true
        try await wait("sidebar hidden") { self.window.sidebarItem.isCollapsed }
        let frameView = try XCTUnwrap(window.window?.contentView?.superview)
        frameView.layoutSubtreeIfNeeded()
        XCTAssertNotEqual(window.content.paneHeader?.isHidden, false, "no bar above the canvas")
        let island = window.pageArea.grid.convert(window.pageArea.grid.bounds, to: nil)
        XCTAssertEqual(island, frameView.bounds, "the easel reaches every edge of the window, as a page does")
        XCTAssertEqual(canvas.view.convert(canvas.view.bounds, to: nil).maxY, island.maxY, accuracy: 0.5, "the canvas starts at the island's top")

        window.peek.show()
        finishRunLoopTurn()
        window.splitController.toggleSidebar(nil)
        try await wait("sidebar shown") { !self.window.sidebarItem.isCollapsed }
        XCTAssertFalse(window.peek.isShown)
        XCTAssertTrue(window.content.shownEasel === canvas.view, "the easel stays shown")
    }

    func testAnEaselStaysInTheKeptItems() async throws {
        let page = try await openTabAlone("/page/one", title: "Page one")
        let easel = try newEasel()
        // Dragging the easel into Favorites or Tabs is refused and changes nothing.
        let drag = try dragPasteboard(for: [easel])
        XCTAssertEqual(validateDrop(drag, item: window.sidebar.item(.section(.favorites)), index: 0), [])
        XCTAssertFalse(acceptDrop(drag, item: window.sidebar.item(.section(.temporary)), index: 0))
        XCTAssertEqual(state.nodes[easel]?.container, .kept(window.profileID))
        // Tab shortcuts name tabs: with the easel above the one page, there is no next tab and ⌘1 is the page.
        let next = NSMenuItem(title: "Next Tab", action: #selector(BrowserWindowController.selectNextTab(_:)), keyEquivalent: "")
        XCTAssertFalse(window.validateMenuItem(next), "one tab has no next tab, whatever easels there are")
        let first = NSMenuItem(title: "", action: #selector(BrowserWindowController.selectTabByNumber(_:)), keyEquivalent: "1")
        first.tag = 1
        window.selectTabByNumber(first)
        XCTAssertEqual(window.selectedNodeID, page.nodeID)
        window.select(node: easel)
        // Closing it only moves on; its row stays.
        try performMenu("File", "Close Tab")
        XCTAssertNotNil(state.nodes[easel])
        XCTAssertEqual(window.selectedNodeID, page.nodeID)
        XCTAssertNil(window.content.shownEasel, "a page took the easel's place")
        // Its menu offers what fits an easel: with no folder kept there is no Move to Folder, and every space shows it
        // already, so there is no Move to Space.
        let titles = window.contextMenuItems(for: easel).map(\.title).filter { !$0.isEmpty }
        XCTAssertEqual(titles, ["Open", "Rename…", "New Folder with Item", "Delete…"])
        // Rename… keeps the name you set on the easel's row, as it does for a page.
        window.rename(easel, to: "Garden plan")
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.sidebar.rowStates().first { $0.id == easel }?.title, "Garden plan")
    }

    func testRemovingItemsEaselsAndProfilesRemovesTheirPictures() async throws {
        browser.confirmationHandler = { _ in true }
        let easel = try newEasel()
        let image = fixtureImage()
        let first = try XCTUnwrap(canvas.add(image: image, to: shown()))
        let second = try XCTUnwrap(canvas.add(image: image, to: shown()))
        let folder = easelFolder(easel)
        XCTAssertEqual(files(in: folder).count, 2)

        // Delete removes the selected item and its file only.
        canvas.canvas.selectedItem = first
        canvas.canvas.keyDown(with: deleteKey())
        XCTAssertNil(state.easelItems[first])
        XCTAssertEqual(files(in: folder), ["\(second.rawValue.uuidString).png"])

        // Another easel's files stay when this one goes; deleting it asks first, as for kept work.
        window.newEasel(nil)
        let other = try XCTUnwrap(window.selectedEaselID)
        let kept = try XCTUnwrap(canvas.add(image: image, to: shown()))
        window.deleteNode(easel)
        XCTAssertEqual(browser.confirmationsAsked.last?.message, "It can’t be restored.")
        XCTAssertNil(state.nodes[easel])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
        XCTAssertEqual(files(in: easelFolder(other)), ["\(kept.rawValue.uuidString).png"])

        // An easel belongs to the profile, so deleting the space it was made in asks nothing and leaves its pictures.
        let second2 = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Trips"))
        window.show(space: second2)
        let inSpace = try newEasel()
        try canvas.add(image: image, to: shown())
        let asked = browser.confirmationsAsked.count
        window.deleteSpace(second2)
        XCTAssertNil(state.spaces[second2])
        XCTAssertEqual(browser.confirmationsAsked.count, asked)
        XCTAssertNotNil(state.nodes[inSpace])
        XCTAssertEqual(files(in: easelFolder(inSpace)).count, 1)

        // Pictures the library no longer names are swept at launch: a leftover folder's, whose easel is gone (the
        // folder goes once empty), and one beside a kept picture. A file Loon never names as a picture stays, and
        // so does whatever a linked folder leads to outside Loon's own folders.
        let stray = browser.easelStorage.folder(profile: window.profileID, easel: NodeID())
        try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: stray.appending(path: "\(UUID().uuidString).png"))
        try Data([1, 2, 3]).write(to: easelFolder(other).appending(path: "\(UUID().uuidString).png"))
        try Data([1, 2, 3]).write(to: easelFolder(other).appending(path: "notes.txt"))
        let outside = dataDirectory.appending(path: "Elsewhere/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let outsideFile = outside.appending(path: "\(UUID().uuidString).png")
        try Data([1, 2, 3]).write(to: outsideFile)
        let linkedProfile = browser.easelStorage.profilesDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: linkedProfile, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkedProfile.appending(path: "Easels"),
                                                   withDestinationURL: outside.deletingLastPathComponent())
        try relaunch()
        // The sweep runs once the launch's first window is up.
        try await wait("the launch's upkeep") { !self.browser.launchUpkeepIsPending }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stray.path(percentEncoded: false)))
        XCTAssertEqual(files(in: easelFolder(other)), ["\(kept.rawValue.uuidString).png", "notes.txt"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path(percentEncoded: false)), "the link was not followed")

        // Deleting the profile takes its easels' pictures at once, and its whole folder once its data is removed.
        // The relaunch made a new application, so it is told again to answer yes.
        browser.confirmationHandler = { $0.kind == .deleteProfile }
        let profile = window.profileID
        let spare = ProfileID()
        browser.perform([.createProfile(id: spare, name: "Spare")], in: window)
        window.deleteProfile(profile)
        XCTAssertNil(state.profiles[profile])
        XCTAssertEqual(files(in: easelFolder(other, profile: profile)), ["notes.txt"], "only the picture went at once")
        await browser.waitForProfileRemovals()
        XCTAssertFalse(FileManager.default.fileExists(atPath: browser.profileDirectory(profile).path(percentEncoded: false)))
    }

    func testAMissingPictureShowsAPlaceholder() throws {
        let easel = try newEasel()
        let id = try XCTUnwrap(canvas.add(image: fixtureImage(), to: shown()))
        try FileManager.default.removeItem(at: easelFolder(easel).appending(path: "\(id.rawValue.uuidString).png"))
        try relaunch()
        let view = try XCTUnwrap(window.easel?.itemViews[id])
        XCTAssertNil(view.imageView.image)
        XCTAssertEqual(view.caption.stringValue, "Picture missing")
        XCTAssertFalse(view.caption.isHidden)
        window.easel?.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.bounds.contains(view.caption.frame), "\(view.caption.frame) is inside the card \(view.bounds)")
    }

    func testSnapshotsOfferEveryLoadedPageOfTheProfileAndLandOnTheEaselTheyWereChosenOn() async throws {
        browser.confirmationHandler = { _ in true }
        let home = window.spaceID
        let page = try await openTabAlone("/page/one", title: "Page one")
        let trips = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Trips"))
        window.show(space: trips)
        // A page whose first response never comes: it has a view but no document to picture.
        let pending = try XCTUnwrap(window.newTab(url: server.url("/slow-page?never")))
        try await wait("the held page") { self.server.isHolding("slow-never") }
        XCTAssertNotNil(pending.webView)
        // A loaded page of another profile, in a window of its own.
        let otherProfile = ProfileID()
        browser.perform([.createProfile(id: otherProfile, name: "Work")], in: window)
        let workSpace = try XCTUnwrap(state.spaces.values.first { $0.profileID == otherProfile }?.id)
        let workWindow = browser.openWindow(space: workSpace)
        let foreign = try await openTabAlone("/page/three", title: "Page three", in: workWindow)

        window.show(space: home)
        let first = try newEasel()
        let second = try newEasel()
        window.select(node: first)
        // The easel's view filled its menu as it loaded. A pull-down menu's first item is the button's own title.
        let menu = try XCTUnwrap(canvas.snapshotButton.menu)
        XCTAssertEqual(menu.items.map(\.title), ["Snapshot of a Tab", "Page one"])
        // A page loaded after that, in another space of this profile shown in a second window, so this sidebar
        // does not list it: the first opening must read the pages again to offer it.
        let tripsWindow = browser.openWindow(space: trips)
        let away = try await openTabAlone("/swatch?c8322a", title: "Swatch c8322a", in: tripsWindow)
        window.select(node: first)
        let firstOpening = try openSnapshotMenu(menu)
        XCTAssertEqual(firstOpening.first, "Snapshot of a Tab")
        XCTAssertEqual(Set(firstOpening.dropFirst()), ["Page one", "Swatch c8322a"])
        XCTAssertEqual(try offeredSnapshots(), [page.nodeID, away.nodeID])
        XCTAssertNotNil(foreign.webView, "the other profile's page is open, and not offered")

        // Chosen on the first easel, then the second shown before the picture is taken: it lands on the first.
        try chooseSnapshot(of: away.nodeID)
        window.select(node: second)
        try await wait("the snapshot on the first easel") { !self.state.items(onEasel: first).isEmpty }
        let snap = try XCTUnwrap(state.items(onEasel: first).first)
        XCTAssertEqual(snap.sourceURL, server.url("/swatch?c8322a"))
        XCTAssertEqual(state.items(onEasel: second), [])
        XCTAssertEqual(files(in: easelFolder(first)), ["\(snap.id.rawValue.uuidString).png"])
        // The picture is of that page: its colour fills the page below the heading. WebKit pictures in the
        // display's colour space, so a channel reads up to about 0.09 off once converted back to sRGB; every
        // other fixture page is near white (#fbfbfa), far outside that.
        let picture = easelFolder(first).appending(path: "\(snap.id.rawValue.uuidString).png")
        for (x, y) in [(0.5, 0.6), (0.85, 0.9), (0.15, 0.75)] as [(CGFloat, CGFloat)] {
            let seen = try color(ofPicture: picture, at: x, y)
            XCTAssertEqual(seen.redComponent, 0xc8 / 255, accuracy: 0.12, "red at \(x), \(y)")
            XCTAssertEqual(seen.greenComponent, 0x32 / 255, accuracy: 0.12, "green at \(x), \(y)")
            XCTAssertEqual(seen.blueComponent, 0x2a / 255, accuracy: 0.12, "blue at \(x), \(y)")
        }

        // The menu AppKit holds is refilled each time it opens, as the pages are then.
        func entry(_ id: NodeID) -> NSMenuItem? { menu.items.first { $0.representedObject as? NodeID == id } }
        server.release("slow-never")
        try await waitForLoad(pending, title: "Slow never")
        try openSnapshotMenu(menu)
        XCTAssertEqual(entry(pending.nodeID)?.title, "Slow never", "a page that has since loaded is offered")
        page.load(server.url("/page/four"))
        try await waitForLoad(page, title: "Page four")
        try openSnapshotMenu(menu)
        XCTAssertEqual(entry(page.nodeID)?.title, "Page four", "a page that went elsewhere shows its new title")
        browser.unload(away.nodeID)
        try openSnapshotMenu(menu)
        XCTAssertNil(entry(away.nodeID), "a page that closed is no longer offered")
        XCTAssertTrue(canvas.snapshotButton.menu === menu, "the menu refilled is the one the button opens")

        // An easel deleted before its picture arrives takes nothing, and no file is left for it.
        let destination = try XCTUnwrap(canvas.destination)
        XCTAssertEqual(destination.easelID, second)
        window.deleteNode(second)
        XCTAssertNil(state.nodes[second])
        let late = await canvas.snapshot(of: page.nodeID, to: destination)
        XCTAssertNil(late)
        XCTAssertFalse(FileManager.default.fileExists(atPath: easelFolder(second).path(percentEncoded: false)))
    }

    func testAPictureIsKeptOnlyIfItsPageStillShowsTheSameDocument() async throws {
        let page = try await openTabAlone("/page/one", title: "Page one")
        let easel = try newEasel()
        // WebKit's real picture, handed back only when the test says so, so the page can change in between.
        let held = HeldPicture()
        let real = canvas.takePicture
        canvas.takePicture = { view in
            let image = try await real(view)
            await held.hold()
            return image
        }
        func snapshot(changingPage change: () async throws -> Void) async throws -> EaselItemID? {
            held.close()
            let destination = try shown()
            let taking = Task { await self.canvas.snapshot(of: page.nodeID, to: destination) }
            do {
                try await wait("the picture taken and held") { held.isHolding }
                try await change()
            } catch {
                held.open()
                _ = await taking.value
                throw error
            }
            held.open()
            return await taking.value
        }
        let rejected = "That tab went to another page while it was pictured. Try again."

        let kept = try await snapshot(changingPage: {})
        XCTAssertNotNil(kept, "an unchanged page keeps its picture")

        let navigated = try await snapshot {
            page.load(self.server.url("/page/four"))
            try await self.waitForLoad(page, title: "Page four")
        }
        XCTAssertNil(navigated)
        XCTAssertEqual(window.sidebar.noticeView.text, rejected)

        // The content process ends, and a new load starts and clears the crash view before anything commits:
        // the tab keeps its view, commit count and address, but shows no document.
        window.sidebar.showNotice("", style: .info)
        let lost = try await snapshot {
            let view = try XCTUnwrap(page.webView)
            let before = (page.committedNavigationCount, page.committedURL)
            page.webViewWebContentProcessDidTerminate(view)
            page.load(self.server.url("/slow-page?after-crash"))
            try await self.wait("a load after the crash") { self.server.isHolding("slow-after-crash") && !page.isCrashed }
            XCTAssertTrue(page.webView === view)
            XCTAssertEqual(page.committedNavigationCount, before.0)
            XCTAssertEqual(page.committedURL, before.1)
            XCTAssertFalse(try self.offeredSnapshots().contains(page.nodeID), "a page with no document is not offered")
        }
        XCTAssertNil(lost)
        XCTAssertEqual(window.sidebar.noticeView.text, rejected)
        // The next case needs a page with a document again: the recovered load commits before it starts.
        server.release("slow-after-crash")
        try await waitForLoad(page, title: "Slow after-crash")

        let closed = try await snapshot { self.browser.unload(page.nodeID) }
        XCTAssertNil(closed)
        XCTAssertEqual(state.items(onEasel: easel).map(\.id), [try XCTUnwrap(kept)])
        XCTAssertEqual(files(in: easelFolder(easel)), ["\(try XCTUnwrap(kept).rawValue.uuidString).png"])
    }

    func testAnExtensionClosingTheWindowKeepsUnsavedNoteTextUnlessThePersonLetsItGo() async throws {
        _ = try newEasel()
        canvas.noteButton.performClick(nil)
        let noteID = try XCTUnwrap(canvas.canvas.selectedItem)
        let text = try XCTUnwrap(canvas.itemViews[noteID]?.textView)
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[window.profileID])
        let extensionWindow = window.extensionWindow(for: window.profileID)
        let handle = holdWriteLock()
        text.insertText("Kept from the extension", replacementRange: text.selectedRange())

        browser.confirmationHandler = { _ in false }
        do {
            try await coordinator.close(extensionWindow)
            XCTFail("the close was refused")
        } catch {
            XCTAssertEqual(error as? ExtensionHostError, .windowKeptOpen)
        }
        XCTAssertEqual(browser.confirmationsAsked.last?.kind, .discardNoteText)
        XCTAssertTrue(browser.windows.contains { $0 === window }, "the window stayed open")
        XCTAssertEqual(text.string, "Kept from the extension")
        releaseWriteLock(handle)

        // With the lock gone the text saves, and the window closes without asking.
        let asked = browser.confirmationsAsked.count
        let closing = try XCTUnwrap(window)
        try await coordinator.close(extensionWindow)
        XCTAssertEqual(browser.confirmationsAsked.count, asked)
        XCTAssertFalse(browser.windows.contains { $0 === closing }, "the window closed")
        XCTAssertEqual(state.easelItems[noteID]?.text, "Kept from the extension")
    }

    func testClickingANotesTextBringsItToTheFront() throws {
        _ = try newEasel()
        canvas.noteButton.performClick(nil)
        let noteID = try XCTUnwrap(canvas.canvas.selectedItem)
        let note = try XCTUnwrap(state.easelItems[noteID]?.frame)
        // A picture over the note's right half, added after it, so on top.
        let picture = try XCTUnwrap(canvas.add(image: fixtureImage(), at: NSPoint(x: note.x + note.width, y: note.y + note.height / 2),
                                               to: shown()))
        XCTAssertEqual(state.items(onEasel: canvas.easelID).map(\.id), [noteID, picture])
        canvas.view.layoutSubtreeIfNeeded()
        let visible = canvas.scrollView.contentView.bounds
        try clickEmptyCanvas(at: NSPoint(x: visible.maxX - 30, y: visible.maxY - 30))

        // A click in the note's text that the picture leaves uncovered.
        let noteView = try XCTUnwrap(canvas.itemViews[noteID])
        let point = noteView.convert(NSPoint(x: 24, y: note.height / 2), to: nil)
        let target = try XCTUnwrap(hit(point))
        XCTAssertTrue(target === noteView.textView, "the click reaches the note's text, not \(target)")
        // The text view follows the press until the release, which is queued first.
        NSApp.postEvent(mouse(.leftMouseUp, atWindowPoint: point), atStart: false)
        target.mouseDown(with: mouse(.leftMouseDown, atWindowPoint: point))
        XCTAssertEqual(state.items(onEasel: canvas.easelID).map(\.id), [picture, noteID], "the note came to the front")
        XCTAssertTrue(canvas.canvas.subviews.last === noteView)
        XCTAssertEqual(canvas.canvas.selectedItem, noteID)
        XCTAssertTrue(window.window?.firstResponder === noteView.textView, "the text still takes the typing")
    }

    func testATypedNoteSurvivesAFailedSaveAndAnImmediateQuit() async throws {
        let easel = try newEasel()
        canvas.noteButton.performClick(nil)
        let noteID = try XCTUnwrap(canvas.canvas.selectedItem)
        let text = try XCTUnwrap(canvas.itemViews[noteID]?.textView)
        text.insertText("First draft", replacementRange: text.selectedRange())

        // Another program holds the library's write lock, so this save fails: the text stays as typed and pending.
        let handle = holdWriteLock()
        canvas.saveTextNow()
        XCTAssertEqual(state.easelItems[noteID]?.text, "")
        XCTAssertEqual(text.string, "First draft")
        XCTAssertNotNil(browser.lastNotice, "the failed save was reported")
        releaseWriteLock(handle)
        // The next save writes it.
        canvas.saveTextNow()
        XCTAssertEqual(state.easelItems[noteID]?.text, "First draft")

        // Typed and quit at once, before typing pauses long enough to save: closing the window saves it.
        text.insertText(" and second", replacementRange: NSRange(location: (text.string as NSString).length, length: 0))
        try relaunch()
        XCTAssertEqual(state.easelItems[noteID]?.text, "First draft and second")
        XCTAssertEqual(state.items(onEasel: easel).count, 1)
    }

    func testClosingOrQuittingWithNoteTextThatCannotBeSavedAsksFirst() async throws {
        _ = try newEasel()
        canvas.noteButton.performClick(nil)
        let noteID = try XCTUnwrap(canvas.canvas.selectedItem)
        let text = try XCTUnwrap(canvas.itemViews[noteID]?.textView)
        text.insertText("Kept draft", replacementRange: text.selectedRange())
        let handle = holdWriteLock()

        // Close, with the lock still held, answered "keep the window".
        browser.confirmationHandler = { _ in false }
        let shown = try XCTUnwrap(window.window)
        shown.performClose(nil)
        XCTAssertEqual(browser.confirmationsAsked.last?.kind, .discardNoteText)
        XCTAssertTrue(browser.windows.contains { $0 === window }, "the window stayed open")
        XCTAssertEqual(text.string, "Kept draft")
        XCTAssertEqual(state.easelItems[noteID]?.text, "")

        // Quit, answered the same way: Loon stays open.
        let delegate = AppDelegate(options: LaunchOptions.defaults(home: dataDirectory))
        delegate.browser = browser
        delegate.replyToTerminate = { _ in }
        let asked = browser.confirmationsAsked.count
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApp), .terminateCancel)
        XCTAssertEqual(browser.confirmationsAsked.count, asked + 1)

        // Once the lock is gone, closing saves the text without asking.
        releaseWriteLock(handle)
        XCTAssertNotEqual(delegate.applicationShouldTerminate(NSApp), .terminateCancel)
        XCTAssertEqual(browser.confirmationsAsked.count, asked + 1)
        XCTAssertEqual(state.easelItems[noteID]?.text, "Kept draft")
    }

    func testClosingWithoutTheUnsavedNoteTextLosesOnlyThatText() async throws {
        let easel = try newEasel()
        canvas.noteButton.performClick(nil)
        let noteID = try XCTUnwrap(canvas.canvas.selectedItem)
        let text = try XCTUnwrap(canvas.itemViews[noteID]?.textView)
        text.insertText("Lost draft", replacementRange: text.selectedRange())
        let handle = holdWriteLock()
        browser.confirmationHandler = { $0.kind == .discardNoteText }
        let closing = try XCTUnwrap(window)
        closing.window?.performClose(nil)
        XCTAssertFalse(browser.windows.contains { $0 === closing }, "the window closed")
        releaseWriteLock(handle)
        try relaunch()
        XCTAssertEqual(state.easelItems[noteID]?.text, "")
        XCTAssertEqual(state.items(onEasel: easel).count, 1, "the note itself stays")
    }

    func testUnsavedNoteTextComesBackWhenTheEaselIsShownAgain() async throws {
        let first = try newEasel()
        canvas.noteButton.performClick(nil)
        let noteID = try XCTUnwrap(canvas.canvas.selectedItem)
        let second = try newEasel()
        window.select(node: first)
        let text = try XCTUnwrap(canvas.itemViews[noteID]?.textView)
        let handle = holdWriteLock()
        text.insertText("Typed while locked", replacementRange: text.selectedRange())
        canvas.saveTextNow()
        XCTAssertEqual(state.easelItems[noteID]?.text, "")

        // Away to the other easel and back, as selecting its row does; selecting would also save the selection,
        // which the lock refuses, so the canvas is told directly.
        canvas.show(easel: second)
        XCTAssertNil(canvas.itemViews[noteID])
        canvas.show(easel: first)
        let shown = try XCTUnwrap(canvas.itemViews[noteID]?.textView)
        XCTAssertFalse(shown === text, "the note's view was made again")
        XCTAssertEqual(shown.string, "Typed while locked", "the note shows the text not saved yet")

        releaseWriteLock(handle)
        shown.insertText("!", replacementRange: NSRange(location: (shown.string as NSString).length, length: 0))
        canvas.saveTextNow()
        XCTAssertEqual(state.easelItems[noteID]?.text, "Typed while locked!")
    }

    func testACancelledQuitKeepsUnsavedNoteTextInEveryWindow() async throws {
        _ = try newEasel()
        canvas.noteButton.performClick(nil)
        let firstNote = try XCTUnwrap(canvas.canvas.selectedItem)
        let other = browser.openWindow(space: window.spaceID)
        let otherEasel = NodeID()
        browser.perform([.createEasel(id: otherEasel, at: Location(.kept(other.profileID)))], in: other)
        other.select(node: otherEasel)
        let otherCanvas = try XCTUnwrap(other.easel)
        otherCanvas.noteButton.performClick(nil)
        let secondNote = try XCTUnwrap(otherCanvas.canvas.selectedItem)
        XCTAssertEqual(browser.windows.map { $0 === other }, [false, true], "the first window is asked first")

        // Both notes are typed in while their saves fail.
        let handle = holdWriteLock()
        try XCTUnwrap(canvas.itemViews[firstNote]?.textView).insertText("First window", replacementRange: NSRange(location: 0, length: 0))
        try XCTUnwrap(otherCanvas.itemViews[secondNote]?.textView).insertText("Second window", replacementRange: NSRange(location: 0, length: 0))

        // The first window says close without its text, the second says Cancel.
        let asked = browser.confirmationsAsked.count
        browser.confirmationHandler = { [unowned self] _ in browser.confirmationsAsked.count == asked + 1 }
        let delegate = AppDelegate(options: LaunchOptions.defaults(home: dataDirectory))
        delegate.browser = browser
        delegate.replyToTerminate = { _ in }
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApp), .terminateCancel)
        XCTAssertEqual(browser.confirmationsAsked.count, asked + 2, "both windows were asked")

        // Loon stays open, so neither window's text is lost: both are saved once the lock goes.
        releaseWriteLock(handle)
        XCTAssertNotEqual(delegate.applicationShouldTerminate(NSApp), .terminateCancel)
        XCTAssertEqual(state.easelItems[firstNote]?.text, "First window")
        XCTAssertEqual(state.easelItems[secondNote]?.text, "Second window")
    }

    func testALinkedProfilesFolderIsNeverReadWrittenOrSwept() throws {
        let outside = dataDirectory.appending(path: "Elsewhere-\(UUID().uuidString)", directoryHint: .isDirectory)
        let profile = ProfileID(), easel = NodeID(), item = EaselItemID()
        let folder = outside.appending(path: "\(profile.rawValue.uuidString)/Easels/\(easel.rawValue.uuidString)",
                                       directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picture = folder.appending(path: EaselItem.fileName(for: item))
        let png = try XCTUnwrap(fixtureImage().tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?
            .representation(using: .png, properties: [:]))
        try png.write(to: picture)
        let link = dataDirectory.appending(path: "LinkedProfiles-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let storage = EaselStorage(profilesDirectory: link)

        XCTAssertNil(storage.image(profile: profile, easel: easel, item: item), "nothing is read through the link")
        XCTAssertFalse(storage.write(png, profile: profile, easel: easel, item: EaselItemID()))
        storage.remove([EaselFiles(profileID: profile, easelID: easel, itemID: item), EaselFiles(profileID: profile, easelID: easel)])
        storage.sweep(keeping: state)
        XCTAssertEqual(files(in: folder), [EaselItem.fileName(for: item)], "the linked folder's picture is untouched")
    }

    /// Before and after pictures for the gallery, in Light and Dark, when `LOON_SCREEN_GALLERY` names a folder.
    func testEaselGallery() async throws {
        let path = ProcessInfo.processInfo.environment["LOON_SCREEN_GALLERY"] ?? ""
        try XCTSkipUnless(!path.isEmpty, "set LOON_SCREEN_GALLERY to a directory to render the gallery")
        let directory = URL(filePath: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        func snapshot(_ name: String) async throws {
            window.window?.contentView?.superview?.layoutSubtreeIfNeeded()
            for (suffix, appearance) in [("L", NSAppearance.Name.aqua), ("D", .darkAqua)] {
                let data = try await WindowSnapshot.png(of: window, appearance: NSAppearance(named: appearance))
                try data.write(to: directory.appending(path: "easel-\(name)-\(suffix).png"))
            }
        }
        let page = try await openTabAlone("/page/one", title: "Page one")
        _ = try newEasel()
        try await snapshot("empty")
        canvas.noteButton.performClick(nil)
        let note = try XCTUnwrap(canvas.canvas.selectedItem)
        canvas.itemViews[note]?.textView?.insertText("Trip ideas: compare the two hotels before Friday", replacementRange: NSRange(location: 0, length: 0))
        canvas.saveTextNow()
        try canvas.add(image: fixtureImage(), at: NSPoint(x: 520, y: 170), to: shown())
        _ = try await canvas.snapshot(of: page.nodeID, to: shown())
        try await snapshot("filled")
    }
}

@MainActor
final class HeldPicture {
    private var waiting: CheckedContinuation<Void, Never>?
    private var isOpen = false
    var isHolding: Bool { waiting != nil }

    /// Waits until `open()`, or returns at once when it was already called.
    func hold() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiting = $0 }
    }

    func open() {
        isOpen = true
        waiting?.resume()
        waiting = nil
    }

    func close() { isOpen = false }
}
