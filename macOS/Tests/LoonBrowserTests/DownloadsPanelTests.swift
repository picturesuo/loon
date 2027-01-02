// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The Library's Media and Downloads. A click on the strip's File Library button, View > Show File Library or the
/// launcher opens it in the sidebar's place, with a rail of sections, search, a date filter and Back; the page beside it
/// makes room. Escape or Back returns to the tabs. Archived Tabs is `ArchivedTabsTests`'.
@MainActor
final class DownloadsPanelTests: ShellTestCase {
    var shelf: ShelfController { window.shelf! }
    var root: NSView { window.window!.contentView!.superview! }

    private func setSidebarWidth(_ width: CGFloat) {
        browser.perform([.setSidebarWidth(width)], in: window)
        root.layoutSubtreeIfNeeded()
    }

    private func hits(_ point: NSPoint, in view: NSView, _ target: NSView) -> Bool {
        let hit = root.hitTest(view.convert(point, to: root.superview))
        return hit === target || hit?.isDescendant(of: target) == true
    }

    private func tile(_ index: Int, section: Int = 0) throws -> LibraryTileView {
        root.layoutSubtreeIfNeeded()
        let item = try XCTUnwrap(shelf.view.grid.item(at: IndexPath(item: index, section: section)) as? LibraryTile,
                                 "tile \(index) of section \(section)")
        return item.tileView
    }

    private func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }

    /// The ask: the Library sits inside the sidebar with a rail, as Arc's does, at Arc's measured 417 pt with the page
    /// beside it, and leaves the sidebar's own width as the person set it.
    func testTheLibraryTakesTheSidebarsPlaceAndThePageMakesRoom() async throws {
        let guide = try await openTab("/page/guide", title: "Page guide")
        browser.captureFolderOverride = dataDirectory
        for width in [180.0, 260, 320] {
            setSidebarWidth(width)
            let page = frame(window.content.view)
            window.sidebar.spaceBar.trayButton.performClick(nil)
            XCTAssertTrue(shelf.isOpen)
            root.layoutSubtreeIfNeeded()
            let view = shelf.view, drawn = frame(view)
            XCTAssertTrue(view.isDescendant(of: window.sidebar.view), "the Library is in the sidebar's column at \(width) pt")
            XCTAssertTrue(window.sidebar.contentView.isHidden, "in place of the tabs")
            XCTAssertEqual(drawn.minX, 0, accuracy: 0.5)
            XCTAssertEqual(drawn.width, 417, accuracy: 0.5, "Arc's width at \(width) pt")
            XCTAssertEqual(drawn.height, try XCTUnwrap(window.window?.contentView).bounds.height, accuracy: 0.5, "as tall as the window")
            let divider = window.splitController.splitView.dividerThickness, beside = frame(window.content.view)
            XCTAssertEqual(beside.minX, 417 + divider + 8, accuracy: 0.5, "the page card starts beside the Library")
            XCTAssertEqual(beside.maxX, page.maxX, accuracy: 0.5, "and still ends at the window's margin")
            let search = view.search, back = view.rail.backButton, button = view.captureButton
            XCTAssertTrue(hits(NSPoint(x: 4, y: search.bounds.midY), in: search, search), "the search's left end takes the click at \(width) pt")
            XCTAssertTrue(hits(NSPoint(x: 3, y: back.bounds.midY), in: back, back), "Back's left edge takes the click at \(width) pt")
            XCTAssertTrue(hits(NSPoint(x: 3, y: button.bounds.midY), in: button, button),
                          "Capture Page's left edge takes the click at \(width) pt")
            if width == 320 { button.performClick(nil) }
            back.performClick(nil)
            XCTAssertFalse(shelf.isOpen, "Back returns to the tabs")
            root.layoutSubtreeIfNeeded()
            XCTAssertFalse(window.sidebar.contentView.isHidden)
            XCTAssertEqual(window.sidebarWidth, width, accuracy: 0.5, "the sidebar is as wide as before")
            XCTAssertEqual(frame(window.content.view), page, "and the page is back where it was")
        }
        try await wait("Capture Page saves the capture") { self.browser.captures.count == 1 }
        setSidebarWidth(260)
        window.sidebar.spaceBar.trayButton.performClick(nil)
        root.layoutSubtreeIfNeeded()
        // The sidebar saves a dragged width a moment later, so a width the open Library reported would be saved by now.
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(browser.state.sidebar.width, 260, "the Library's width is never saved as the sidebar's")
        shelf.view.rail.backButton.performClick(nil)
        XCTAssertEqual(guide.committedNavigationCount, 1, "the page was not reloaded")
    }

    /// With the sidebar hidden the Library comes out in the floating sidebar over the page, which keeps its frame, and a
    /// click anywhere else returns to the hidden sidebar without doing anything more.
    func testWithTheSidebarHiddenTheLibraryFloatsOverThePage() async throws {
        _ = try await openTab("/page/guide", title: "Page guide")
        SidebarPeek.reduceMotionOverride = true
        defer { SidebarPeek.reduceMotionOverride = nil }
        window.sidebarItem.isCollapsed = true
        root.layoutSubtreeIfNeeded()
        let page = frame(window.content.view)
        window.toggleLibrary(nil)
        root.layoutSubtreeIfNeeded()
        let panel = window.peek.hover.panel
        XCTAssertTrue(window.peek.isShown)
        XCTAssertTrue(shelf.view.isDescendant(of: panel))
        XCTAssertEqual(frame(panel).width, 417, accuracy: 0.5)
        XCTAssertEqual(frame(shelf.view), frame(panel))
        XCTAssertEqual(frame(window.content.view), page, "the page keeps its frame")
        func click(_ point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.window!.windowNumber, context: nil, eventNumber: 0,
                                             clickCount: 1, pressure: 1))
        }
        XCTAssertNotNil(window.passMouseDown(try click(NSPoint(x: 300, y: 300))), "a click in the Library is the Library's")
        XCTAssertTrue(shelf.isOpen)
        XCTAssertNil(window.passMouseDown(try click(NSPoint(x: page.maxX - 40, y: page.midY))), "a click on the page only puts it away")
        XCTAssertFalse(shelf.isOpen)
        try await wait("the floating sidebar left") { self.window.peek.phase == .hidden }
        XCTAssertTrue(window.sidebarItem.isCollapsed, "the sidebar stays hidden")
        XCTAssertFalse(window.sidebar.contentView.isHidden, "with its tabs back")
        XCTAssertNil(shelf.view.superview)
    }

    /// The File Library button opens the section this window showed last, Media at first, or the section of a file that
    /// arrived since; ⇧⌘J always opens Downloads.
    func testTheButtonOpensTheLastSectionOrANewFilesSection() async throws {
        let tab = try await openTab("/page/notes", title: "Page notes")
        let web = try XCTUnwrap(tab.webView), center = browser.downloads, profile = window.profileID
        window.toggleLibrary(nil)
        XCTAssertEqual(shelf.section, .media, "Media the first time")
        XCTAssertTrue(window.window?.firstResponder === shelf.view.grid)
        window.showDownloads(nil)
        XCTAssertEqual(shelf.section, .downloads, "⇧⌘J moves an open Library to Downloads")
        XCTAssertTrue(shelf.isOpen)
        window.showDownloads(nil)
        XCTAssertFalse(shelf.isOpen, "and returns to the tabs from there")
        window.toggleLibrary(nil)
        XCTAssertEqual(shelf.section, .downloads, "the section shown last")
        shelf.choose(.archived)
        window.toggleLibrary(nil)
        XCTAssertFalse(shelf.isOpen)
        window.toggleLibrary(nil)
        XCTAssertEqual(shelf.section, .archived)
        shelf.close(restoringFocus: false)

        func download(_ path: String) async throws {
            let count = center.items.count
            web.startDownload(using: URLRequest(url: server.url(path))) { download in
                _ = MainActor.assumeIsolated { center.adopt(download, profileID: profile, pageURL: nil) }
            }
            try await wait("\(path) to finish") { center.items.count == count + 1 && center.items.allSatisfy { $0.state == .finished } }
        }
        try await download("/file?name=agenda.pdf")
        try await wait("the dot, once the download's picture has gone in") { self.window.sidebar.spaceBar.trayButton.hasUnseen }
        window.toggleLibrary(nil)
        XCTAssertEqual(shelf.section, .downloads, "a new document opens Downloads")
        XCTAssertFalse(window.sidebar.spaceBar.trayButton.hasUnseen)
        shelf.close(restoringFocus: false)
        try await download("/picture")
        shelf.show(.archived)
        // Archived Tabs shows no file, so the new one stays new.
        try await wait("the dot, once the download's picture has gone in") { self.window.sidebar.spaceBar.trayButton.hasUnseen }
        shelf.close(restoringFocus: false)
        window.toggleLibrary(nil)
        XCTAssertEqual(shelf.section, .media, "a new picture opens Media")
        XCTAssertEqual(shelf.items.map(\.name), ["landscape.png"])
        XCTAssertFalse(window.sidebar.spaceBar.trayButton.hasUnseen)
    }

    func testFileSearchDateSectionsFilteringAndEscape() throws {
        let calendar = Calendar.autoupdatingCurrent, today = calendar.startOfDay(for: Date()), noon = today.addingTimeInterval(3600)
        for (name, daysAgo) in [("Coast.png", 0), ("Coast detail.png", 1), ("Mountain.png", 9)] {
            let file = dataDirectory.appending(path: name)
            browser.captures.append(PageCapture(profileID: window.profileID, file: file,
                savedAt: try XCTUnwrap(calendar.date(byAdding: .day, value: -daysAgo, to: noon))))
        }
        let nineDaysAgo = try XCTUnwrap(calendar.date(byAdding: .day, value: -9, to: today))
        let field = window.sidebar.addressField.textField
        XCTAssertTrue(window.window!.makeFirstResponder(field))
        window.sidebar.spaceBar.trayButton.performClick(nil)
        let view = shelf.view
        XCTAssertEqual(shelf.sections.map(\.title),
                       ["Today", "Yesterday", ShelfController.dayHeading(nineDaysAgo, calendar: calendar, today: today)])
        XCTAssertEqual(shelf.sections.map { $0.items.map(\.name) }, [["Coast.png"], ["Coast detail.png"], ["Mountain.png"]])
        XCTAssertTrue(window.window!.makeFirstResponder(view.search))
        let editor = try XCTUnwrap(view.search.currentEditor() as? NSTextView)
        editor.insertText("coast", replacementRange: editor.selectedRange())
        XCTAssertEqual(shelf.items.map(\.name), ["Coast.png", "Coast detail.png"])
        view.dateFilter.selectItem(withTitle: "Today")
        XCTAssertTrue(view.dateFilter.sendAction(view.dateFilter.action, to: view.dateFilter.target))
        XCTAssertEqual(shelf.items.map(\.name), ["Coast.png"])
        editor.insertText(" nope", replacementRange: editor.selectedRange())
        XCTAssertEqual(view.emptyText, "No matching files")
        XCTAssertEqual(view.emptyHint, "Try another name or date.")
        XCTAssertTrue(view.control(view.search, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertFalse(shelf.isOpen, "Escape in the search returns to the tabs")
        XCTAssertNotNil(field.currentEditor(), "returning to the tabs restores the previous responder")
        window.toggleLibrary(nil)
        XCTAssertEqual(shelf.items.count, 3, "reopening resets the search and the date filter")
    }

    /// The search names what it searches, and the date filter's menu checks the current choice and tints the pill once it
    /// filters.
    func testTheSearchNamesItsSectionAndTheDateFilterShowsItsChoice() throws {
        window.toggleLibrary(nil)
        let search = shelf.view.search, filter = shelf.view.dateFilter
        for (section, prompt) in [(LibrarySection.media, "Search media"), (.downloads, "Search downloads")] {
            shelf.choose(section)
            XCTAssertEqual(search.placeholderAttributedString?.string ?? search.placeholderString, prompt)
            XCTAssertEqual(search.accessibilityLabel(), prompt)
        }
        XCTAssertEqual(filter.itemTitles, ["All Dates", "Today", "Last 7 Days"])
        XCTAssertEqual(filter.accessibilityLabel(), "Filter by date")
        XCTAssertEqual(filter.toolTip, "Filter by date")
        root.layoutSubtreeIfNeeded()
        // A translucent pixel read back alone loses its hue in AppKit's color conversion, so each fill is drawn
        // over opaque white and compared with a plain rectangle of the expected color drawn the same way.
        func pixel(_ draw: (NSGraphicsContext) -> Void) throws -> [CGFloat] {
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 60, bitsPerSample: 8,
                                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
                                                     bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB))
            rep.size = filter.bounds.size
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            NSColor.white.setFill()
            NSRect(origin: .zero, size: rep.size).fill()
            NSGraphicsContext.restoreGraphicsState()
            draw(context)
            // The pill's left end, between its edge and the glyph.
            let color = try XCTUnwrap(rep.colorAt(x: Int(4 * CGFloat(rep.pixelsWide) / filter.bounds.width), y: rep.pixelsHigh / 2))
            let srgb = try XCTUnwrap(color.usingColorSpace(.sRGB))
            return [srgb.redComponent, srgb.greenComponent, srgb.blueComponent]
        }
        func pill() throws -> [CGFloat] { try pixel { filter.displayIgnoringOpacity(filter.bounds, in: $0) } }
        func plain(_ color: NSColor) throws -> [CGFloat] {
            try pixel { context in
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                filter.effectiveAppearance.performAsCurrentDrawingAppearance { color.setFill() }
                NSRect(origin: .zero, size: filter.bounds.size).fill()
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        func assertClose(_ drawn: [CGFloat], _ expected: [CGFloat], _ message: String, line: UInt = #line) {
            for (d, e) in zip(drawn, expected) { XCTAssertEqual(d, e, accuracy: 0.01, message, line: line) }
        }
        let gray = Theme.controlFillAlpha(filter.effectiveAppearance)
        let controlFill = Theme.isDark(filter.effectiveAppearance) ? NSColor(white: 1, alpha: gray) : NSColor(white: 0, alpha: gray)
        let accentFill = window.sidebar.accent.withAlphaComponent(0.16)
        assertClose(try pill(), try plain(controlFill), "All Dates draws the plain control fill")
        filter.selectItem(withTitle: "Today")
        XCTAssertTrue(filter.sendAction(filter.action, to: filter.target))
        XCTAssertEqual(filter.titleOfSelectedItem, "Today")
        XCTAssertEqual(filter.itemArray.map(\.state), [.off, .on, .off], "the menu checks the current choice")
        assertClose(try pill(), try plain(accentFill), "a filtering choice fills the pill with the space's accent at 16%")
    }

    /// Every control of the Library is in reach of the keyboard: Tab goes round the chosen rail button, the search, the
    /// date filter, the list, Capture Page and Back; the arrows move along the rail and through the grid; Command-F
    /// searches; Return opens; Escape returns.
    func testTheKeyboardReachesEveryPartOfTheLibrary() throws {
        let nsWindow = try XCTUnwrap(window.window)
        for (index, name) in ["one.png", "two.png", "three.png"].enumerated() {
            // Only a file that is there opens.
            try Data().write(to: dataDirectory.appending(path: name))
            browser.captures.append(PageCapture(profileID: window.profileID, file: dataDirectory.appending(path: name),
                                                savedAt: Date().addingTimeInterval(TimeInterval(-index))))
        }
        var searchIsFocused: Bool { (nsWindow.firstResponder as? NSTextView) === shelf.view.search.currentEditor() &&
                                    shelf.view.search.currentEditor() != nil }
        window.toggleLibrary(nil)
        let view = shelf.view
        XCTAssertTrue(nsWindow.firstResponder === view.grid, "the grid has the keyboard on open")
        XCTAssertEqual(shelf.selectedItem?.name, "one.png", "with the newest file chosen")
        try press("\u{F703}", keyCode: 124)
        XCTAssertEqual(shelf.selectedItem?.name, "two.png", "Right Arrow moves to the next tile")
        try press("\u{F701}", keyCode: 125)
        XCTAssertEqual(shelf.selectedItem?.name, "three.png", "Down Arrow moves to the row below")
        var opened: [URL] = []
        ShelfController.openOverride = { opened.append($0) }
        defer { ShelfController.openOverride = nil }
        try press("\r", keyCode: 36)
        XCTAssertEqual(opened, [dataDirectory.appending(path: "three.png")], "Return opens the chosen file")

        // Tab itself takes each control in turn, with Keyboard Navigation off as macOS ships, and comes back round.
        for (section, list) in [(LibrarySection.media, [view.grid, view.captureButton] as [NSView]), (.downloads, [view.downloads])] {
            shelf.choose(section)
            let button = view.rail.button(for: section)
            XCTAssertTrue(nsWindow.makeFirstResponder(button))
            for expected in [view.search, view.dateFilter] + list + [view.rail.backButton, button] {
                try press("\t", keyCode: 48)
                let reached = expected === view.search ? searchIsFocused : nsWindow.firstResponder === expected
                XCTAssertTrue(reached, "Tab reaches \(expected.identifier?.rawValue ?? "\(expected)"), not \(String(describing: nsWindow.firstResponder))")
            }
        }
        // Up and Down move the keyboard along the rail, stopping at its ends, and Space or Return chooses.
        shelf.choose(.media)
        let rail = view.rail
        XCTAssertTrue(nsWindow.makeFirstResponder(rail.button(for: .media)))
        try press("\u{F700}", keyCode: 126)
        XCTAssertTrue(nsWindow.firstResponder === rail.button(for: .media), "Up stops at the top")
        try press("\u{F701}", keyCode: 125)
        XCTAssertTrue(nsWindow.firstResponder === rail.button(for: .downloads))
        XCTAssertEqual(shelf.section, .media, "moving chooses nothing")
        try press(" ", keyCode: 49)
        XCTAssertEqual(shelf.section, .downloads, "Space chooses")
        XCTAssertTrue(nsWindow.firstResponder === rail.button(for: .downloads), "and the keyboard stays on the rail")
        try press("\u{F701}", keyCode: 125)
        try press("\r", keyCode: 36)
        XCTAssertEqual(shelf.section, .archived, "Return chooses")
        shelf.choose(.media)
        XCTAssertTrue(nsWindow.makeFirstResponder(view.grid))
        try press("f", keyCode: 3, modifiers: .command)
        XCTAssertTrue(searchIsFocused, "Command-F from the grid focuses the search field")
        XCTAssertTrue(shelf.isOpen, "Command-F does not open Find in page beside the Library")
        XCTAssertTrue(nsWindow.makeFirstResponder(view.grid))
        try press("\u{1b}", keyCode: 53)
        XCTAssertFalse(shelf.isOpen, "Escape returns to the tabs")
    }

    /// Sends a key as AppKit delivers it: a Command press is offered to the window's views as a key equivalent first.
    private func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) throws {
        let nsWindow = try XCTUnwrap(window.window)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        if modifiers.contains(.command), nsWindow.performKeyEquivalent(with: event) { return }
        nsWindow.sendEvent(event)
    }

    /// A reported fault: Show in Finder and Cancel Download came only from a right-click or a button Tab skips. ⌘Return
    /// and Delete do them for the chosen file in Media, Downloads and the recent files, and the menu names the keys.
    func testShowInFinderAndCancelDownloadWorkFromTheKeyboard() async throws {
        let tab = try XCTUnwrap(window.selectedTab), downloads = browser.downloads
        var revealed: [String] = []
        ShelfController.revealOverride = { revealed.append($0.lastPathComponent) }
        defer { ShelfController.revealOverride = nil }
        let capture = dataDirectory.appending(path: "Harbour.png")
        try Data().write(to: capture)
        browser.captures.append(PageCapture(profileID: window.profileID, file: capture, savedAt: Date()))
        func start(_ name: String) async throws -> DownloadCenter.Item {
            try typeAddress(server.url("/file-link?name=\(name)&mode=slow").absoluteString)
            try await waitForLoad(tab, title: "File Link")
            try await click(elementID: "dl", in: tab)
            try await wait("\(name) running") {
                self.server.isHolding(name) && downloads.items.first { $0.filename == name }?.state == .inProgress
            }
            return try XCTUnwrap(downloads.items.first { $0.filename == name })
        }
        // Media: a picture under way, then a saved one.
        let photo = try await start("slow-photo.png")
        shelfOpened(on: .media)
        try choose(photo.id)
        try press("\u{7F}", keyCode: 51)
        XCTAssertEqual(photo.state, .cancelled, "Delete cancels the chosen download in Media")
        try choose(try XCTUnwrap(browser.captures.first?.id))
        try press("\r", keyCode: 36, modifiers: .command)
        XCTAssertEqual(revealed, ["Harbour.png"], "⌘Return shows the chosen picture in Finder")
        try press("\u{7F}", keyCode: 51)
        XCTAssertTrue(FileManager.default.fileExists(atPath: capture.path(percentEncoded: false)), "Delete never deletes a file")
        shelf.close(restoringFocus: false)

        // Downloads.
        let report = try await start("slow-report.bin")
        server.release("slow-report.bin")
        try await wait("the report arrived") { report.state == .finished }
        let archive = try await start("slow-archive.bin")
        shelfOpened(on: .downloads)
        try choose(archive.id)
        let menu = ShelfController.menu(for: .download(archive), in: window)
        XCTAssertEqual(menu.items.map(\.title), ["Open", "Show in Finder", "Cancel Download"])
        XCTAssertEqual(menu.items.map(\.keyEquivalent), ["\r", "\r", "\u{8}"], "the menu names the keys")
        try press("\u{F728}", keyCode: 117)
        XCTAssertEqual(archive.state, .cancelled, "Forward Delete cancels the chosen download")
        try choose(report.id)
        try press("\r", keyCode: 36, modifiers: .command)
        XCTAssertEqual(revealed, ["Harbour.png", "slow-report.bin"])
        shelf.close(restoringFocus: false)

        // The recent files' list.
        let recent = window.recentFilesList
        recent.show()
        let row = try XCTUnwrap(recent.items.firstIndex { $0.id == report.id })
        recent.view.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        XCTAssertTrue(window.window!.makeFirstResponder(recent.view.table))
        try press("\r", keyCode: 36, modifiers: .command)
        XCTAssertEqual(revealed, ["Harbour.png", "slow-report.bin", "slow-report.bin"])
        recent.hide()
        server.release("slow-photo.png")
        server.release("slow-archive.bin")
    }

    private func shelfOpened(on section: LibrarySection) {
        window.library.show(section)
        root.layoutSubtreeIfNeeded()
    }

    private func choose(_ id: UUID) throws {
        shelf.select(try XCTUnwrap(shelf.indexPath(of: id), "the file is listed"))
        XCTAssertEqual(shelf.selectedItem?.id, id)
    }

    /// Closed, the Library leaves Command-F to Find in page, as before the
    /// Library has ever opened, rather than searching the closed Library.
    func testTheClosedLibraryLeavesCommandFToFindInPage() throws {
        window.showDownloads(nil)
        XCTAssertTrue(shelf.isOpen)
        shelf.close(restoringFocus: true)
        let nsWindow = try XCTUnwrap(window.window)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: nsWindow.windowNumber, context: nil, characters: "f",
                                                   charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        XCTAssertFalse(shelf.view.performKeyEquivalent(with: event), "the hidden Library passes Command-F on")
        XCTAssertNil(shelf.view.search.currentEditor(), "the hidden Library's search does not take the keyboard")
    }

    func testTheLibraryOpensFromTheButtonTheMenuAndTheLauncherAndSaysWhenEmpty() async throws {
        _ = try await openTab("/page/one", title: "Page one")
        let tray = window.sidebar.spaceBar.trayButton
        XCTAssertFalse(tray.isHidden, "the File Library is always reachable from the sidebar")
        XCTAssertEqual(tray.accessibilityLabel(), "File Library")
        XCTAssertNil(tray.toolTip, "resting the pointer shows the recent files, so no tooltip covers them")
        try performMenu("View", "Show File Library")
        XCTAssertTrue(shelf.isOpen)
        XCTAssertEqual(shelf.view.accessibilityLabel(), "Library")
        XCTAssertEqual(tray.state, .on, "the button shows the Library is open")
        XCTAssertEqual(shelf.view.emptyText, "No media this session")
        XCTAssertEqual(shelf.view.emptyHint, "Screenshots, page captures and downloaded pictures show up here.")
        XCTAssertTrue(window.window?.firstResponder === shelf.view.grid, "the grid has the keyboard")
        try await saveScreenshot("file-library-empty")
        shelf.view.cancelOperation(nil)
        XCTAssertFalse(shelf.isOpen)
        XCTAssertEqual(tray.state, .off)

        // The page beside the docked Library stays in use: a click there is the page's.
        try performMenu("View", "Show File Library")
        let beside = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: root.bounds.maxX - 40, y: root.bounds.midY),
                                                      modifierFlags: [], timestamp: 0, windowNumber: window.window!.windowNumber,
                                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        XCTAssertNotNil(window.passMouseDown(beside))
        XCTAssertTrue(shelf.isOpen, "a click on the page leaves the Library open")
        shelf.close(restoringFocus: false)

        // Only one overlay at a time: the launcher and the Library take each other's place.
        try performMenu("View", "Show File Library")
        window.showCommandBar(nil)
        XCTAssertFalse(shelf.isOpen)
        XCTAssertEqual(window.commandBar?.isOpen, true)
        window.commandBar?.setQuery("downl")
        XCTAssertEqual(window.commandBar?.selectedEntry?.title, "Downloads")
        window.commandBar?.activateSelection()
        XCTAssertEqual(shelf.section, .downloads, "the launcher's Downloads opens Downloads")
        window.showCommandBar(nil)
        window.commandBar?.setQuery("file lib")
        XCTAssertEqual(window.commandBar?.selectedEntry?.title, "File Library")
        window.commandBar?.activateSelection()
        XCTAssertTrue(shelf.isOpen, "the launcher's File Library opens the Library")
        XCTAssertEqual(window.commandBar?.isOpen, false)
        let menu = MainMenu.make()
        for (title, key, modifiers) in [("Show File Library", "l", [.command, .option] as NSEvent.ModifierFlags),
                                        ("Show Downloads", "j", [.command, .shift])] {
            let item = try XCTUnwrap(menu.item(withTitle: "View")?.submenu?.item(withTitle: title))
            XCTAssertEqual(item.keyEquivalent, key)
            XCTAssertEqual(item.keyEquivalentModifierMask, modifiers)
        }
    }

    /// The ask: a rail of Media, Downloads and Archived Tabs. Media lists screenshots, page captures and downloaded
    /// pictures and movies; Downloads lists every download, what is still running first; a downloaded picture is in both.
    func testMediaAndDownloadsListTheirOwnFiles() async throws {
        let tab = try await openTab("/page/notes", title: "Page notes")
        browser.captureFolderOverride = dataDirectory
        let web = try XCTUnwrap(tab.webView), center = browser.downloads, profile = window.profileID
        func download(_ path: String) async throws -> DownloadCenter.Item {
            let count = center.items.count
            web.startDownload(using: URLRequest(url: server.url(path))) { download in
                _ = MainActor.assumeIsolated { center.adopt(download, profileID: profile, pageURL: nil) }
            }
            try await wait("\(path) adopted") { center.items.count == count + 1 }
            return try XCTUnwrap(center.items.last)
        }
        let slow = try await download("/file?name=slow-clip.mov&mode=slow")
        try await wait("the clip running") { self.server.isHolding("slow-clip.mov") && slow.state == .inProgress }
        for path in ["/file?name=notes-1.txt", "/picture", "/file?name=notes-2.txt"] {
            let item = try await download(path)
            try await wait("\(path) finished") { item.state == .finished }
        }
        let broken = try await download("/file?name=broken.png&mode=broken")
        try await wait("the broken picture failed") { if case .failed = broken.state { true } else { false } }
        window.capturePage(nil)
        try await wait("the page capture") { self.browser.captures.count == 1 }

        window.library.show(.media)
        XCTAssertEqual(shelf.items.map(\.name), ["Page notes.png", "landscape.png", "slow-clip.mov"],
                       "newest first, without documents or a picture that never arrived")
        shelf.view.rail.button(for: .downloads).performClick(nil)
        XCTAssertEqual(shelf.section, .downloads)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(shelf.items.map(\.name), ["slow-clip.mov", "broken.png", "notes-2.txt", "landscape.png", "notes-1.txt"],
                       "every download, the running one first")
        XCTAssertEqual(shelf.sections.map(\.title), ["Today"])
        XCTAssertEqual(shelf.view.downloads.numberOfRows, 6, "one row for each under the day's heading")
        XCTAssertEqual(shelf.downloadRowStates().map(\.id), shelf.items.map(\.id))
        XCTAssertEqual(shelf.view.downloads.rect(ofRow: 1).height, 56, "Arc's row height")
        XCTAssertEqual(shelf.view.rail.buttons.map { $0.accessibilityLabel() }, ["Media", "Downloads", "Archived Tabs"])
        XCTAssertEqual(shelf.view.rail.buttons.map { $0.accessibilityValue() as? Int }, [0, 1, 0], "VoiceOver hears the chosen one")

        // The menu acts on its own file.
        var opened: [URL] = [], revealed: [URL] = []
        ShelfController.openOverride = { opened.append($0) }
        ShelfController.revealOverride = { revealed.append($0) }
        defer { ShelfController.openOverride = nil; ShelfController.revealOverride = nil }
        let item = shelf.items[2]
        let menu = ShelfController.menu(for: item, in: window)
        XCTAssertEqual(menu.items.map(\.title), ["Open", "Show in Finder"], "a finished file has nothing to cancel")
        XCTAssertEqual(menu.items.map(\.isEnabled), [true, true])
        for title in ["Open", "Show in Finder"] {
            let entry = try XCTUnwrap(menu.item(withTitle: title))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(entry.action), to: entry.target, from: entry))
        }
        XCTAssertEqual(opened, [try XCTUnwrap(item.file)])
        XCTAssertEqual(revealed, opened)
        // A row drags its file, as a tile does.
        let writer = try XCTUnwrap(shelf.tableView(shelf.view.downloads, pasteboardWriterForRow: 3) as? NSURL)
        XCTAssertEqual(writer as URL, item.file)
        // The arrows pass over the heading.
        XCTAssertTrue(window.window!.makeFirstResponder(shelf.view.downloads))
        shelf.select(IndexPath(item: 1, section: 0))
        try press("\u{F700}", keyCode: 126)
        try press("\u{F700}", keyCode: 126)
        XCTAssertEqual(shelf.selectedItem?.id, slow.id, "Up stops at the first download, never on its heading")
        try press("\u{F701}", keyCode: 125)
        XCTAssertEqual(shelf.selectedItem?.id, broken.id)
        center.cancel(slow)
        server.release("slow-clip.mov")
    }

    /// The ask: Capture Page should make more sense, built as saving at once with no save sheet. The picture goes
    /// into the folder macOS saves screenshots in, under the page's title, and the Library lists it.
    func testCapturePageSavesAtOnceBesideTheScreenshotsAndListsIt() async throws {
        let tab = try await openTab("/page/capture", title: "Page capture")
        let folder = dataDirectory.appending(path: "Screenshots", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        browser.captureFolderOverride = folder
        try performMenu("File", "Capture Page")
        try await wait("capture saved") { !self.browser.captures.isEmpty }
        let file = try XCTUnwrap(browser.captures.first?.file)
        XCTAssertEqual(file, folder.appending(path: "Page capture.png"), "named after the page, with nothing asked")
        let data = try Data(contentsOf: file)
        XCTAssertEqual(Array(data.prefix(4)), [0x89, 0x50, 0x4E, 0x47], "a PNG")
        XCTAssertNotNil(NSImage(data: data))
        XCTAssertEqual(tab.committedNavigationCount, 1, "the page was not reloaded")
        XCTAssertTrue(window.sidebar.spaceBar.trayButton.hasUnseen)
        XCTAssertEqual(shelfRows(.media), ["Page capture.png|Just now"])
        XCTAssertEqual(window.sidebar.noticeView.label.stringValue, "Saved “Page capture.png” to Screenshots.",
                       "with no sheet to name the place, the sidebar says where the picture went")
        try await saveScreenshot("saved", appearance: .darkAqua)
        let downloadsFolder = (try? FileManager.default.contentsOfDirectory(atPath: downloadsDirectory.path(percentEncoded: false))) ?? []
        XCTAssertEqual(downloadsFolder, [], "nothing is put in the download folder")

        // A second capture of the same page keeps the first: it takes the next name, is listed first and chosen.
        window.library.show(.media)
        shelf.view.captureButton.performClick(nil)
        try await wait("second capture") { self.browser.captures.count == 2 }
        XCTAssertEqual(try Data(contentsOf: file), data, "the first picture is as it was")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted(),
                       ["Page capture 2.png", "Page capture.png"])
        XCTAssertEqual(shelf.items.first?.name, "Page capture 2.png", "newest first")
        XCTAssertEqual(shelf.selectedItem?.name, "Page capture 2.png", "the new capture is chosen")
        let first = try tile(0)
        XCTAssertTrue(first.accessibilityLabel()?.hasPrefix("\(first.shownName), page capture, 127.0.0.1, Just now, ") == true,
                      first.accessibilityLabel() ?? "no label")
        try await wait("a picture of the capture") { first.showsPicture }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            try await saveScreenshot("file-library-captures-\(appearance == .aqua ? "light" : "dark")", appearance: appearance)
        }
        window.window?.appearance = nil

        // Nothing to capture without a page on screen.
        window.select(node: try XCTUnwrap(window.newTab(activate: true)?.nodeID))
        XCTAssertFalse(window.canCapturePage)
        XCTAssertFalse(window.launcherCommands.contains(.capturePage))
    }

    /// The approved tiles: square, two across the list's 304 pt, with the whole picture in its frame inside 9 pt of the
    /// plate and its name only in the tooltip and for VoiceOver.
    func testADownloadedPictureSitsWholeInItsSquareTile() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/picture-link").absoluteString)
        try await waitForLoad(tab, title: "Picture Link")
        try await click(elementID: "dl", in: tab)
        try await wait("PNG download finished") { self.browser.downloads.items.first?.state == .finished }
        let data = try Data(contentsOf: try XCTUnwrap(browser.downloads.items.first?.destination))
        XCTAssertEqual(NSImage(data: data)?.size, NSSize(width: 64, height: 40))
        window.library.show(.media)
        let shown = try tile(0)
        // (304 - 2 × 12 - 16) / 2 = 132 pt.
        XCTAssertEqual(shown.frame.size, NSSize(width: 132, height: 132))
        XCTAssertEqual(shown.image.frame.size, NSSize(width: 114, height: 114))
        try await wait("the tile's short name") { shown.shownName == "landscape" }
        XCTAssertTrue(shown.accessibilityLabel()?.hasPrefix("landscape, download, 127.0.0.1, Just now, ") == true,
                      shown.accessibilityLabel() ?? "no label")
        XCTAssertEqual(shown.toolTip, "landscape.png\nJust now")
        try await wait("the picture") { shown.showsPicture }
        let picture = try XCTUnwrap(shown.image.image).size
        XCTAssertLessThanOrEqual(max(picture.width, picture.height), 114, "inside the frame's room")
        XCTAssertEqual((picture.width - 8) / (picture.height - 8), 64.0 / 40, accuracy: 0.05, "whole, at its own shape")
    }

    func testTheButtonFollowsADownloadInProgressAndTheMenuCancelsIt() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/file-link?name=slow-panel.bin&mode=slow").absoluteString)
        try await waitForLoad(tab, title: "File Link")
        try await click(elementID: "dl", in: tab)
        let downloads = browser.downloads
        try await wait("initial tray feedback") { self.window.sidebar.spaceBar.trayButton.progressValue != nil }
        try await wait("download running") { self.server.isHolding("slow-panel.bin") && downloads.items.first?.state == .inProgress }
        let tray = window.sidebar.spaceBar.trayButton
        XCTAssertTrue((tray.accessibilityValue() as? String)?.hasPrefix("downloading") ?? false)
        try await wait("named row") { self.shelfRows().first?.hasPrefix("slow-panel.bin|") == true }
        window.showDownloads(nil)
        root.layoutSubtreeIfNeeded()
        let shown = try XCTUnwrap(shelf.downloadRowStates().first)
        XCTAssertFalse(shown.progressHidden, "a running download shows its progress")
        XCTAssertFalse(shown.cancelHidden, "and can be cancelled from its row")
        try await saveScreenshot("file-library-in-progress")
        let item = try XCTUnwrap(shelf.items.first)
        let menu = ShelfController.menu(for: item, in: window)
        let cancel = try XCTUnwrap(menu.items.first { $0.title == "Cancel Download" })
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(cancel.action), to: cancel.target, from: cancel))
        XCTAssertEqual(downloads.items.first?.state, .cancelled)
        XCTAssertEqual(shelfRows(), ["slow-panel.bin|Cancelled"])
        XCTAssertNil(tray.progressValue)
        server.release("slow-panel.bin")
    }

    /// A running download has a Cancel button on its row, and a picture on its tile too, which cancels it as the menu does.
    func testARunningDownloadsRowAndTileHaveACancelButton() async throws {
        let tab = try XCTUnwrap(window.selectedTab), downloads = browser.downloads
        for (section, name) in [(LibrarySection.downloads, "slow-button.bin"), (.media, "slow-button.png")] {
            try typeAddress(server.url("/file-link?name=\(name)&mode=slow").absoluteString)
            try await waitForLoad(tab, title: "File Link")
            try await click(elementID: "dl", in: tab)
            try await wait("download running") {
                self.server.isHolding(name) && downloads.items.first { $0.filename == name }?.state == .inProgress
            }
            let item = try XCTUnwrap(downloads.items.first { $0.filename == name })
            window.library.show(section)
            root.layoutSubtreeIfNeeded()
            let button = section == .media ? try tile(0).cancelButton
                : try XCTUnwrap(shelf.view.downloads.view(atColumn: 0, row: 1, makeIfNecessary: false) as? ShelfRowView).cancelButton
            XCTAssertFalse(button.isHidden)
            XCTAssertEqual(button.accessibilityLabel(), "Cancel Download")
            button.performClick(nil)
            XCTAssertEqual(item.state, .cancelled)
            shelf.show(.downloads)
            root.layoutSubtreeIfNeeded()
            let row = try XCTUnwrap(shelf.downloadRowStates().first { $0.id == item.id })
            XCTAssertTrue(row.cancelHidden, "a cancelled download has nothing to cancel")
            XCTAssertEqual(row.status, "Cancelled")
            shelf.close(restoringFocus: false)
            server.release(name)
        }
    }

    /// A progress tick of a download the Library or the recent list is not showing changes nothing on screen, so
    /// neither lists its files again for it.
    func testAProgressTickOfAHiddenDownloadListsNothingAgain() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/file-link?name=slow-hidden.bin&mode=slow").absoluteString)
        try await waitForLoad(tab, title: "File Link")
        try await click(elementID: "dl", in: tab)
        let downloads = browser.downloads
        try await wait("download running") { self.server.isHolding("slow-hidden.bin") && downloads.items.first?.state == .inProgress }
        let running = try XCTUnwrap(downloads.items.first)
        // Six captures newer than the download push it below the recent list's four.
        for index in 0..<6 {
            browser.captures.append(PageCapture(profileID: window.profileID, file: dataDirectory.appending(path: "newer-\(index).png"),
                                                savedAt: Date().addingTimeInterval(TimeInterval(60 + index))))
        }
        window.showDownloads(nil)
        shelf.view.search.stringValue = "newer"
        shelf.reload()
        XCTAssertFalse(shelf.items.contains { $0.id == running.id }, "the search hides the download")
        var reloads = shelf.reloadCount
        window.downloadDidChange(running)
        XCTAssertEqual(shelf.reloadCount, reloads, "a tick of the hidden download lists nothing again")
        shelf.close(restoringFocus: false)

        let recent = window.recentFilesList
        recent.show()
        XCTAssertFalse(recent.items.contains { $0.id == running.id }, "six newer files push the download out of the list")
        reloads = recent.reloadCount
        window.downloadDidChange(running)
        XCTAssertEqual(recent.reloadCount, reloads, "nor in the recent list")
        recent.hide()
        downloads.cancel(running)
        server.release("slow-hidden.bin")
    }

    /// The approved tiles show a picture whole: a page capture's tile holds the capture's full height, not its top.
    func testACapturesPictureShowsTheWholePage() async throws {
        _ = try await openTab("/field-notes", title: "Atlas field notes")
        browser.captureFolderOverride = dataDirectory
        window.library.show(.media)
        shelf.view.captureButton.performClick(nil)
        try await wait("the capture") { self.browser.captures.count == 1 }
        let shown = try tile(0)
        try await wait("named after the captured page") { shown.shownName == "Atlas field notes" }
        try await wait("the capture's picture") { shown.showsPicture }
        let capture = try XCTUnwrap(NSImageRep(contentsOf: try XCTUnwrap(browser.captures.first?.file)))
        let picture = try XCTUnwrap(shown.image.image).size
        // Inside the 4 pt frame on each side, at the capture's own shape; a point of rounding on a side this small.
        let shape = CGFloat(capture.pixelsHigh) / CGFloat(capture.pixelsWide)
        XCTAssertEqual(picture.height - 8, (picture.width - 8) * shape, accuracy: 1)
        XCTAssertEqual(max(picture.width, picture.height), 114, accuracy: 1, "as large as the tile's inset allows")
    }

    /// The wider sidebar and the page slide into place together in 0.2 s, easing out, with everything already where it
    /// ends; with Reduce Motion, or in a window out of sight, it is simply there.
    func testTheLibraryOpensAtOnceWithReduceMotion() async throws {
        defer { SidebarPeek.reduceMotionOverride = nil }
        _ = try await openTab("/page/one", title: "Page one")
        setSidebarWidth(220)
        SidebarPeek.reduceMotionOverride = true
        window.sidebar.spaceBar.trayButton.performClick(nil)
        XCTAssertFalse(window.sidebarSlide.isOpening, "nothing is left to move")
        XCTAssertEqual(window.sidebarWidth, 417, accuracy: 0.5)
        XCTAssertEqual(window.pageArea.overhang, 0)
        for column in window.splitController.splitView.arrangedSubviews {
            XCTAssertNil(column.layer?.animation(forKey: "sidebar.slide"))
        }
    }

    /// The Library is drawn like the sidebar: the space's tint over the same material, or the sidebar's solid color when
    /// Reduce Transparency is on, also when that changes while it is open.
    func testTheLibraryIsDrawnSolidWithReduceTransparency() async throws {
        let sidebar = window.sidebar
        func set(reduceTransparency: Bool) {
            sidebar.accessibilityDisplayOptions = { (reduceTransparency, false) }
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        }
        set(reduceTransparency: false)
        try await wait("the sidebar is translucent") { !sidebar.drawsSolidBackground }
        window.showDownloads(nil)
        XCTAssertEqual(RGBAColor(shelf.view.background.tint), RGBAColor(sidebar.background.tint))
        set(reduceTransparency: true)
        try await wait("the sidebar is solid") { sidebar.drawsSolidBackground }
        XCTAssertEqual(RGBAColor(shelf.view.background.tint), RGBAColor(sidebar.chrome.background))
        try await saveScreenshot("file-library-reduce-transparency")
    }

    /// An open Library and recent list take the sidebar's colors after a switch between Light and Dark, so their
    /// dates stay readable on the new surface.
    func testAnOpenLibraryAndRecentListFollowASwitchBetweenLightAndDark() throws {
        let file = dataDirectory.appending(path: "Harbour.png")
        try Data().write(to: file)
        browser.captures.append(PageCapture(profileID: window.profileID, file: file, savedAt: Date()))
        window.window?.appearance = NSAppearance(named: .darkAqua)
        root.layoutSubtreeIfNeeded()
        window.library.show(.media)
        let recent = window.recentFilesList
        for name in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
            window.window?.appearance = NSAppearance(named: name)
            root.layoutSubtreeIfNeeded()
            let sidebar = window.sidebar.chrome
            XCTAssertEqual(shelf.view.chrome, sidebar, "the Library's colors in \(name.rawValue)")
            let heading = try XCTUnwrap(shelf.view.grid.visibleSupplementaryViews(ofKind: NSCollectionView.elementKindSectionHeader).first
                                            as? DayHeadingView)
            XCTAssertGreaterThanOrEqual(sidebar.contrast(of: heading.label.textColor ?? .clear), 4.5, "the day reads in \(name.rawValue)")
        }
        shelf.close(restoringFocus: false)
        recent.show()
        window.window?.appearance = NSAppearance(named: .darkAqua)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(recent.view.chrome, window.sidebar.chrome, "the recent list's colors follow too")
        window.window?.appearance = nil
    }

    /// With scroll bars always shown (a mouse attached, or the setting) the bar takes its width from the grid,
    /// and the Library still fits two tiles per row in what is left.
    func testTheGridKeepsTwoTilesPerRowBesideAShownScrollBar() throws {
        for index in 0..<12 {
            browser.captures.append(PageCapture(profileID: window.profileID, file: dataDirectory.appending(path: "shot-\(index).png"),
                                                savedAt: Date().addingTimeInterval(TimeInterval(-index))))
        }
        window.library.show(.media)
        let scroll = shelf.view.scroll
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = false
        root.layoutSubtreeIfNeeded()
        XCTAssertLessThan(scroll.contentView.bounds.width, 304, "the scroll bar takes room from the grid")
        let first = try tile(0).convert(try tile(0).bounds, to: nil), second = try tile(1).convert(try tile(1).bounds, to: nil)
        XCTAssertEqual(first.minY, second.minY, accuracy: 0.5, "the second tile sits beside the first")
        XCTAssertLessThanOrEqual(second.maxX, scroll.convert(scroll.contentView.frame, to: nil).maxX + 0.5, "inside the grid")
    }

    // MARK: Known defects, fixed

    private func eventually(within timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    // MARK: D12 A finished download's icon

    func test_D12_downloadTilePictureRefreshesWhenTheFileArrives() async throws {
        let name = "d12-photo.png"
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/file-link?name=\(name)&mode=slow").absoluteString)
        try await waitForLoad(tab, title: "File Link")
        try await click(elementID: "dl", in: tab)
        let downloads = browser.downloads
        try await wait("download running") {
            self.server.isHolding(name) && downloads.items.first?.state == .inProgress && downloads.items.first?.partial != nil
        }
        window.library.show(.media)
        // The tile the Library shows (not a fresh one made for the test, which would configure itself anew).
        let shown = try tile(0)
        XCTAssertEqual(shown.shownName, name)
        XCTAssertFalse(shown.progress.isHidden, "the tile shows a download in progress")
        let before = try XCTUnwrap(shown.image.image)

        server.release(name)
        try await wait("download finished") { downloads.items.first?.state == .finished }
        let arrived = try tile(0)
        try await wait("the tile says the file arrived") { arrived.shownStatus == "Just now" }
        let refreshed = await eventually(within: 5) { arrived.image.image.map { $0 !== before } ?? false }
        XCTAssertTrue(refreshed, "D12: the tile's picture is the arrived file's, not the one shown while it downloaded")
    }
}

/// A framed download picture can be drawn on any thread, as AppKit may draw an image off the main thread.
final class FramedThumbnailTests: XCTestCase {
    func testAFramedThumbnailDrawsOffTheMainThread() async throws {
        let source = NSImage(size: NSSize(width: 64, height: 40), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let framed = await MainActor.run { ShelfRowView.framedThumbnail(source) }
        XCTAssertEqual(framed.size, NSSize(width: 48, height: 30), "aspect-fitted in the 48 pt box")
        let drawn: Bool = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 20, bitsPerSample: 8,
                                              samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                framed.draw(in: NSRect(x: 0, y: 0, width: 32, height: 20))
                NSGraphicsContext.restoreGraphicsState()
                let center = bitmap.colorAt(x: 16, y: 10)
                continuation.resume(returning: (center?.alphaComponent ?? 0) > 0.5)
            }
        }
        XCTAssertTrue(drawn, "the picture is drawn inside its frame")
    }
}
