// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The File Library: this session's downloads, page captures and screenshots together in one list, newest first. A
/// click on the strip's File Library button, View > Show File Library or the launcher widens the sidebar over the page
/// into the Library, with search, a date filter, a two-column grid, Back and Capture Page; Escape or Back returns to
/// the tabs. Capture Page saves through the standard save sheet, which the test answers.
@MainActor
final class DownloadsPanelTests: ShellTestCase {
    var shelf: ShelfController { window.shelf! }
    var root: NSView { window.window!.contentView!.superview! }

    private func setSidebarWidth(_ width: CGFloat) {
        var settings = window.space.settings
        settings.sidebarWidth = width
        browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
        root.layoutSubtreeIfNeeded()
    }

    private func hits(_ point: NSPoint, in view: NSView, _ target: NSView) -> Bool {
        let hit = root.hitTest(view.convert(point, to: root.superview))
        return hit === target || hit?.isDescendant(of: target) == true
    }

    private func tile(_ index: Int, section: Int = 0) throws -> LibraryTileView {
        root.layoutSubtreeIfNeeded()
        let item = try XCTUnwrap(shelf.overlay.grid.item(at: IndexPath(item: index, section: section)) as? LibraryTile,
                                 "tile \(index) of section \(section)")
        return item.tileView
    }

    /// The approved design: the Library opens where the sidebar is, from its leading edge, 420 pt wide, over the
    /// page, and the page keeps its frame underneath.
    func testTheLibraryWidensTheSidebarOverThePageWithoutMovingIt() async throws {
        _ = try await openTab("/page/guide", title: "Page guide")
        browser.captureFolderOverride = dataDirectory
        for width in [180.0, 260, 320] {
            setSidebarWidth(width)
            let page = window.content.view.convert(window.content.view.bounds, to: nil)
            window.sidebar.spaceBar.trayButton.performClick(nil)
            XCTAssertTrue(shelf.isOpen)
            root.layoutSubtreeIfNeeded()
            let overlay = shelf.overlay, panel = overlay.panel
            let sidebar = window.sidebar.view.convert(window.sidebar.view.bounds, to: nil)
            let drawn = panel.convert(panel.bounds, to: nil)
            XCTAssertEqual(drawn.minX, sidebar.minX, accuracy: 0.5, "the Library starts at the sidebar's edge at \(width) pt")
            XCTAssertEqual(drawn.width, 420, accuracy: 0.5, "420 pt wide at \(width) pt")
            XCTAssertEqual(drawn.height, try XCTUnwrap(window.window?.contentView).bounds.height, accuracy: 0.5, "as tall as the window")
            XCTAssertEqual(window.content.view.convert(window.content.view.bounds, to: nil), page, "the page keeps its frame")
            // The window's buttons keep the top-left corner, beside the search, as they do over the sidebar.
            for (x, y) in [(panel.bounds.minX + 12, panel.bounds.minY + 12), (panel.bounds.maxX - 12, panel.bounds.minY + 12),
                           (panel.bounds.maxX - 12, panel.bounds.maxY - 12)] {
                XCTAssertTrue(hits(NSPoint(x: x, y: y), in: panel, panel), "the Library's corner \(x), \(y) is in front at \(width) pt")
            }
            let search = overlay.search
            XCTAssertTrue(hits(NSPoint(x: 4, y: search.bounds.midY), in: search, search), "the search's left end takes the click at \(width) pt")
            let back = overlay.backButton
            XCTAssertTrue(hits(NSPoint(x: 3, y: back.bounds.midY), in: back, back), "Back's left edge takes the click at \(width) pt")
            let button = overlay.captureButton
            XCTAssertTrue(hits(NSPoint(x: 3, y: button.bounds.midY), in: button, button),
                          "Capture Page's left edge takes the click at \(width) pt")
            XCTAssertEqual(overlay.grid.convert(overlay.grid.bounds, to: nil).minX, drawn.minX, accuracy: 0.5,
                           "the grid starts at the Library's edge, with no rail of collections beside it")
            if width == 320 { button.performClick(nil) }
            overlay.backButton.performClick(nil)
            XCTAssertFalse(shelf.isOpen, "Back returns to the tabs")
            root.layoutSubtreeIfNeeded()
            XCTAssertEqual(window.content.view.convert(window.content.view.bounds, to: nil), page)
        }
        try await wait("Capture Page saves the capture") { self.browser.captures.count == 1 }

        // With the sidebar hidden, the Library opens at the window's edge.
        window.sidebarItem.isCollapsed = true
        root.layoutSubtreeIfNeeded()
        window.showDownloads(nil)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(shelf.overlay.panel.convert(shelf.overlay.panel.bounds, to: nil).minX, 0, accuracy: 0.5)
        shelf.close(restoringFocus: false)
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
        let overlay = shelf.overlay
        XCTAssertEqual(shelf.sections.map(\.title),
                       ["Today", "Yesterday", ShelfController.dayHeading(nineDaysAgo, calendar: calendar, today: today)])
        XCTAssertEqual(shelf.sections.map { $0.items.map(\.name) }, [["Coast.png"], ["Coast detail.png"], ["Mountain.png"]])
        XCTAssertTrue(window.window!.makeFirstResponder(overlay.search))
        let editor = try XCTUnwrap(overlay.search.currentEditor() as? NSTextView)
        editor.insertText("coast", replacementRange: editor.selectedRange())
        XCTAssertEqual(shelf.items.map(\.name), ["Coast.png", "Coast detail.png"])
        overlay.dateFilter.selectItem(withTitle: "Today")
        XCTAssertTrue(overlay.dateFilter.sendAction(overlay.dateFilter.action, to: overlay.dateFilter.target))
        XCTAssertEqual(shelf.items.map(\.name), ["Coast.png"])
        editor.insertText(" nope", replacementRange: editor.selectedRange())
        XCTAssertEqual(overlay.emptyText, "No matching files")
        XCTAssertEqual(overlay.emptyHint, "Try another name or date.")
        XCTAssertTrue(overlay.control(overlay.search, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        XCTAssertFalse(shelf.isOpen, "Escape in the search returns to the tabs")
        XCTAssertNotNil(field.currentEditor(), "returning to the tabs restores the previous responder")
        window.showDownloads(nil)
        XCTAssertEqual(shelf.items.count, 3, "reopening resets the search and the date filter")
    }

    /// The search says Search files, and the date filter's menu checks the current choice and tints the pill once it
    /// filters.
    func testSearchSaysSearchFilesAndTheDateFilterShowsItsChoice() throws {
        window.showDownloads(nil)
        let overlay = shelf.overlay, search = overlay.search, filter = overlay.dateFilter
        XCTAssertEqual(search.placeholderAttributedString?.string ?? search.placeholderString, "Search files")
        XCTAssertEqual(search.accessibilityLabel(), "Search files")
        XCTAssertEqual(filter.itemTitles, ["All Dates", "Today", "Last 7 Days"])
        XCTAssertEqual(filter.accessibilityLabel(), "Filter by date")
        XCTAssertEqual(filter.toolTip, "Filter files by date")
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

    /// Every control of the Library is in reach of the keyboard: Tab goes round the search, date filter, grid, Back and
    /// Capture Page; Command-F searches; the arrows move through the grid; Return opens; Escape returns.
    func testTheKeyboardReachesEveryPartOfTheLibrary() throws {
        try answerTabAndSpaceAsTheActiveApp()
        let nsWindow = try XCTUnwrap(window.window)
        for (index, name) in ["one.png", "two.png", "three.png"].enumerated() {
            // Only a file that is there opens.
            try Data().write(to: dataDirectory.appending(path: name))
            browser.captures.append(PageCapture(profileID: window.profileID, file: dataDirectory.appending(path: name),
                                                savedAt: Date().addingTimeInterval(TimeInterval(-index))))
        }
        func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
                                                       charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
            // As AppKit delivers it: a Command press is offered to the window's views as a key equivalent first.
            if modifiers.contains(.command), nsWindow.performKeyEquivalent(with: event) { return }
            nsWindow.sendEvent(event)
        }
        var searchIsFocused: Bool { (nsWindow.firstResponder as? NSTextView) === shelf.overlay.search.currentEditor() &&
                                    shelf.overlay.search.currentEditor() != nil }
        window.showDownloads(nil)
        let overlay = shelf.overlay
        XCTAssertTrue(nsWindow.firstResponder === overlay.grid, "the grid has the keyboard on open")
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

        // The loop links each control to the next and back to the first; Archived tabs' search and list are in it
        // too, hidden while the files show.
        let links: [NSView] = overlay.librarySwitch.buttons
            + [overlay.search, overlay.dateFilter, overlay.grid, overlay.archive.search, overlay.archive.table,
               overlay.backButton, overlay.captureButton]
        for (view, next) in zip(links, links.dropFirst() + [links[0]]) {
            XCTAssertTrue(view.nextKeyView === next, "after \(view.identifier?.rawValue ?? "\(view)") comes \(next.identifier?.rawValue ?? "\(next)")")
        }
        let loop = links.filter { !$0.isHiddenOrHasHiddenAncestor }
        // Tab itself takes each control in turn, with Keyboard Navigation off as macOS ships, and comes back round.
        XCTAssertTrue(nsWindow.makeFirstResponder(overlay.grid))
        for expected in loop[(loop.firstIndex(of: overlay.grid)! + 1)...] + loop[...loop.firstIndex(of: overlay.grid)!] {
            try press("\t", keyCode: 48)
            let reached = expected === overlay.search ? searchIsFocused : nsWindow.firstResponder === expected
            XCTAssertTrue(reached, "Tab reaches \(expected.identifier?.rawValue ?? "\(expected)"), not \(String(describing: nsWindow.firstResponder))")
        }
        XCTAssertTrue(nsWindow.makeFirstResponder(overlay.grid))
        try press("f", keyCode: 3, modifiers: .command)
        XCTAssertTrue(searchIsFocused, "Command-F from the grid focuses the search field")
        XCTAssertTrue(shelf.isOpen, "Command-F does not open Find in page over the Library")
        XCTAssertTrue(nsWindow.makeFirstResponder(overlay.grid))
        try press("\u{1b}", keyCode: 53)
        XCTAssertFalse(shelf.isOpen, "Escape returns to the tabs")
    }

    /// Closed, the Library stays in the window hidden, where it leaves Command-F to Find in page, as before the
    /// Library has ever opened, rather than searching the hidden Library.
    func testTheClosedLibraryLeavesCommandFToFindInPage() throws {
        window.showDownloads(nil)
        XCTAssertTrue(shelf.isOpen)
        shelf.close(restoringFocus: true)
        let nsWindow = try XCTUnwrap(window.window)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: nsWindow.windowNumber, context: nil, characters: "f",
                                                   charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
        XCTAssertFalse(shelf.overlay.performKeyEquivalent(with: event), "the hidden Library passes Command-F on")
        XCTAssertNil(shelf.overlay.search.currentEditor(), "the hidden Library's search does not take the keyboard")
    }

    func testTheLibraryOpensFromTheButtonTheMenuAndTheLauncherAndSaysWhenEmpty() async throws {
        _ = try await openTab("/page/one", title: "Page one")
        let tray = window.sidebar.spaceBar.trayButton
        XCTAssertFalse(tray.isHidden, "the File Library is always reachable from the sidebar")
        XCTAssertEqual(tray.accessibilityLabel(), "File Library")
        XCTAssertNil(tray.toolTip, "resting the pointer shows the recent files, so no tooltip covers them")
        try performMenu("View", "Show File Library")
        XCTAssertTrue(shelf.isOpen)
        XCTAssertEqual(shelf.overlay.accessibilityLabel(), "Library")
        XCTAssertEqual(tray.state, .on, "the button shows the Library is open")
        XCTAssertEqual(shelf.overlay.emptyText, "No files this session")
        XCTAssertEqual(shelf.overlay.emptyHint, "Downloads and screenshots show up here.")
        XCTAssertTrue(window.window?.firstResponder === shelf.overlay.grid, "the grid has the keyboard")
        try await saveScreenshot("file-library-empty")
        shelf.overlay.cancelOperation(nil)
        XCTAssertFalse(shelf.isOpen)
        XCTAssertEqual(tray.state, .off)

        try performMenu("View", "Show File Library")
        XCTAssertTrue(shelf.isOpen)
        let outside = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: root.bounds.maxX - 4, y: root.bounds.maxY - 40),
                                                       modifierFlags: [], timestamp: 0, windowNumber: window.window!.windowNumber,
                                                       context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        shelf.overlay.mouseDown(with: outside)
        XCTAssertFalse(shelf.isOpen, "a click on the page beside the Library returns to the tabs")

        // Only one overlay at a time: the launcher and the Library take each other's place.
        try performMenu("View", "Show File Library")
        window.showCommandBar(nil)
        XCTAssertFalse(shelf.isOpen)
        XCTAssertEqual(window.commandBar?.isOpen, true)
        window.commandBar?.setQuery("downl")
        XCTAssertEqual(window.commandBar?.selectedEntry?.title, "File Library")
        window.commandBar?.activateSelection()
        XCTAssertTrue(shelf.isOpen, "the launcher's File Library opens the Library")
        XCTAssertEqual(window.commandBar?.isOpen, false)
        let menu = MainMenu.make()
        let show = try XCTUnwrap(menu.item(withTitle: "View")?.submenu?.item(withTitle: "Show File Library"))
        XCTAssertEqual(show.keyEquivalent, "j")
        XCTAssertEqual(show.keyEquivalentModifierMask, [.command, .shift])
    }

    /// The ask: screenshots and downloads go together in one list, with no split into Downloads and Screenshots. The
    /// Library lists both kinds newest first, and offers no choice of collection.
    func testDownloadsAndScreenshotsShareOneListNewestFirst() async throws {
        let tab = try await openTab("/page/notes", title: "Page notes")
        browser.captureFolderOverride = dataDirectory
        let web = try XCTUnwrap(tab.webView)
        let center = browser.downloads, profile = window.profileID
        func download(_ n: Int) async throws {
            web.startDownload(using: URLRequest(url: server.url("/file?name=notes-\(n).txt"))) { download in
                _ = MainActor.assumeIsolated { center.adopt(download, profileID: profile, pageURL: nil) }
            }
            try await wait("download \(n)") { center.items.filter { $0.state == .finished }.count == n }
        }
        for n in 1...3 { try await download(n) }
        window.capturePage(nil)
        try await wait("the screenshot") { self.browser.captures.count == 1 }
        for n in 4...5 { try await download(n) }
        setSidebarWidth(180)
        window.sidebar.spaceBar.trayButton.performClick(nil)
        let overlay = shelf.overlay
        let names = ["notes-5.txt", "notes-4.txt", "Page notes.png", "notes-3.txt", "notes-2.txt", "notes-1.txt"]
        XCTAssertEqual(shelf.items.map(\.name), names)
        XCTAssertEqual(shelf.sections.map(\.title), ["Today"])
        XCTAssertEqual(overlay.grid.numberOfItems(inSection: 0), names.count, "one grid shows both kinds")
        XCTAssertEqual(shelfRows().first, "notes-5.txt|Just now")
        // Every control the Library offers, by what VoiceOver calls it: none chooses Downloads or Screenshots.
        func controls(in view: NSView) -> [String] {
            view.subviews.flatMap { sub -> [String] in
                ((sub as? NSControl).flatMap { $0.accessibilityLabel() }.map { [$0] } ?? []) + controls(in: sub)
            }
        }
        let labels = controls(in: overlay.panel).filter { !$0.isEmpty }
        XCTAssertEqual(Set(labels).intersection(["All", "Downloads", "Screenshots"]), [], "no collections to choose: \(labels)")
        XCTAssertEqual(overlay.backButton.accessibilityLabel(), "Back to Tabs")

        // The tile's menu acts on its own file.
        var opened: [URL] = [], revealed: [URL] = []
        ShelfController.openOverride = { opened.append($0) }
        ShelfController.revealOverride = { revealed.append($0) }
        defer { ShelfController.openOverride = nil; ShelfController.revealOverride = nil }
        let item = try XCTUnwrap(shelf.items.first)
        let menu = ShelfController.menu(for: item, in: window)
        XCTAssertEqual(menu.items.map(\.title), ["Open", "Show in Finder"], "a finished file has nothing to cancel")
        XCTAssertEqual(menu.items.map(\.isEnabled), [true, true])
        for title in ["Open", "Show in Finder"] {
            let entry = try XCTUnwrap(menu.item(withTitle: title))
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(entry.action), to: entry.target, from: entry))
        }
        XCTAssertEqual(opened, [try XCTUnwrap(item.file)])
        XCTAssertEqual(revealed, opened)
        // A tile drags its file, as a row does.
        let writer = try XCTUnwrap(ShelfController.pasteboardWriter(for: item) as? NSURL)
        XCTAssertEqual(writer as URL, item.file)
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
        XCTAssertEqual(shelfRows(), ["Page capture.png|Just now"])
        XCTAssertEqual(window.sidebar.noticeView.label.stringValue, "Saved “Page capture.png” to Screenshots.",
                       "with no sheet to name the place, the sidebar says where the picture went")
        try await saveScreenshot("saved", appearance: .darkAqua)
        let downloadsFolder = (try? FileManager.default.contentsOfDirectory(atPath: downloadsDirectory.path(percentEncoded: false))) ?? []
        XCTAssertEqual(downloadsFolder, [], "nothing is put in the download folder")

        // A second capture of the same page keeps the first: it takes the next name, is listed first and chosen.
        window.showDownloads(nil)
        shelf.overlay.captureButton.performClick(nil)
        try await wait("second capture") { self.browser.captures.count == 2 }
        XCTAssertEqual(try Data(contentsOf: file), data, "the first picture is as it was")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted(),
                       ["Page capture 2.png", "Page capture.png"])
        XCTAssertEqual(shelf.items.first?.name, "Page capture 2.png", "newest first")
        XCTAssertEqual(shelf.selectedItem?.name, "Page capture 2.png", "the new capture is chosen")
        let first = try tile(0)
        XCTAssertTrue(first.accessibilityLabel()?.hasPrefix("\(first.nameLabel.stringValue), page capture, 127.0.0.1, Just now, ") == true,
                      first.accessibilityLabel() ?? "no label")
        try await wait("a picture of the capture") { first.image.image.map { $0.size.width > 100 } ?? false }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            try await saveScreenshot("file-library-captures-\(appearance == .aqua ? "light" : "dark")", appearance: appearance)
        }
        window.window?.appearance = nil

        // Nothing to capture without a page on screen.
        window.select(node: try XCTUnwrap(window.newTab(activate: true)?.nodeID))
        XCTAssertFalse(window.canCapturePage)
        XCTAssertFalse(window.launcherCommands.contains(.capturePage))
    }

    /// A downloaded picture fills its tile's 4:3 box rather than sitting small in it.
    func testADownloadedPictureFillsItsTile() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/picture-link").absoluteString)
        try await waitForLoad(tab, title: "Picture Link")
        try await click(elementID: "dl", in: tab)
        try await wait("PNG download finished") { self.browser.downloads.items.first?.state == .finished }
        let data = try Data(contentsOf: try XCTUnwrap(browser.downloads.items.first?.destination))
        XCTAssertEqual(NSImage(data: data)?.size, NSSize(width: 64, height: 40))
        window.showDownloads(nil)
        let shown = try tile(0)
        try await wait("the tile's short name") { shown.nameLabel.stringValue == "landscape" }
        XCTAssertTrue(shown.accessibilityLabel()?.hasPrefix("landscape, download, 127.0.0.1, Just now, ") == true,
                      shown.accessibilityLabel() ?? "no label")
        // Two tiles across the Library's 420 pt: (420 - 2 × 12 - 10) / 2 = 193 pt, a 4:3 picture 144.75 pt tall.
        try await wait("the picture fills the box") { shown.image.image?.size == NSSize(width: 193, height: 144.75) }
        XCTAssertEqual(shown.picture.frame.width, 193)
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
        try await wait("named tile") { self.shelfRows().first?.hasPrefix("slow-panel.bin|") == true }
        window.showDownloads(nil)
        let shown = try tile(0)
        XCTAssertFalse(shown.progress.isHidden, "a running download shows its progress")
        XCTAssertFalse(shown.cancelButton.isHidden, "and can be cancelled from its tile")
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

    /// A running download's tile has a Cancel button over its picture, which cancels it as the menu does.
    func testARunningDownloadsTileHasACancelButton() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/file-link?name=slow-button.bin&mode=slow").absoluteString)
        try await waitForLoad(tab, title: "File Link")
        try await click(elementID: "dl", in: tab)
        let downloads = browser.downloads
        try await wait("download running") { self.server.isHolding("slow-button.bin") && downloads.items.first?.state == .inProgress }
        try await wait("named tile") { self.shelfRows().first?.hasPrefix("slow-button.bin|") == true }
        window.showDownloads(nil)
        let shown = try tile(0)
        XCTAssertEqual(shown.cancelButton.accessibilityLabel(), "Cancel Download")
        shown.cancelButton.performClick(nil)
        XCTAssertEqual(downloads.items.first?.state, .cancelled)
        XCTAssertTrue(try tile(0).cancelButton.isHidden, "a cancelled download has nothing to cancel")
        XCTAssertEqual(shelf.tileStates().first?.status, "Cancelled")
        server.release("slow-button.bin")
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
        shelf.overlay.search.stringValue = "newer"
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

    /// A page capture's picture is the top of the page at the tile's shape, large enough to make out the page,
    /// not the whole page shrunk.
    func testACapturesPictureShowsTheTopOfThePage() async throws {
        let tab = try await openTab("/field-notes", title: "Atlas field notes")
        browser.captureFolderOverride = dataDirectory
        window.showDownloads(nil)
        shelf.overlay.captureButton.performClick(nil)
        try await wait("the capture") { self.browser.captures.count == 1 }
        let shown = try tile(0)
        try await wait("named after the captured page") { shown.nameLabel.stringValue == "Atlas field notes" }
        try await wait("the capture's picture") { shown.image.image?.size == NSSize(width: 193, height: 144.75) }
        let picture = try XCTUnwrap(shown.image.image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let bitmap = NSBitmapImageRep(cgImage: picture)
        if let directory = artifactsDirectory() {
            try bitmap.representation(using: .png, properties: [:])?.write(to: directory.appending(path: "file-library-capture-picture.png"))
        }
        // The picture spans the page's full width, so a page point lies at the same fraction of its width.
        // The page's logo, #0a7d74, fills 16 to 112 points across and down with a white letter in its middle,
        // so the logo is read left of the letter; white lies below it.
        let pageWidth = try XCTUnwrap(tab.webView).bounds.width
        func pixel(_ point: CGFloat) -> Int { Int(point / pageWidth * CGFloat(bitmap.pixelsWide)) }
        let logo = try XCTUnwrap(bitmap.colorAt(x: pixel(28), y: pixel(64))?.usingColorSpace(.sRGB), "page point 28, 64")
        let below = try XCTUnwrap(bitmap.colorAt(x: pixel(28), y: pixel(140))?.usingColorSpace(.sRGB), "page point 28, 140")
        XCTAssertLessThan(logo.redComponent, 0.2, "the logo: \(logo)")
        XCTAssertGreaterThan(logo.greenComponent, 0.35, "the logo: \(logo)")
        XCTAssertGreaterThan(logo.blueComponent, 0.3, "the logo: \(logo)")
        for component in [below.redComponent, below.greenComponent, below.blueComponent] {
            XCTAssertGreaterThan(component, 0.9, "the white under the logo: \(below)")
        }
    }

    /// The approved design: the Library widens from the sidebar's width to its own in 0.2 s, easing out, with the
    /// panel in its final place from the first frame; with Reduce Motion it is simply there.
    func testTheLibraryWidensIntoPlaceUnlessReduceMotionIsOn() async throws {
        defer { ShelfController.reduceMotionOverride = nil }
        _ = try await openTab("/page/one", title: "Page one")
        setSidebarWidth(220)
        let sidebarWidth = window.sidebar.view.bounds.width
        ShelfController.reduceMotionOverride = false
        window.sidebar.spaceBar.trayButton.performClick(nil)
        let overlay = shelf.overlay
        let opening = try XCTUnwrap(overlay.openingAnimation as? CABasicAnimation)
        XCTAssertEqual(opening.keyPath, "bounds")
        XCTAssertEqual(opening.duration, 0.2)
        XCTAssertEqual(opening.timingFunction, CAMediaTimingFunction(name: .easeOut))
        let from = try XCTUnwrap((opening.fromValue as? NSValue)?.rectValue)
        let to = try XCTUnwrap((opening.toValue as? NSValue)?.rectValue)
        // The mask reaches 40 pt past the panel's leading edge for its shadow: it starts as wide as the sidebar.
        XCTAssertEqual(from.width - 40, sidebarWidth, accuracy: 0.5)
        XCTAssertEqual(to.width - 80, overlay.panel.bounds.width, accuracy: 0.5)
        XCTAssertEqual(overlay.panel.bounds.width, 420)
        let point = overlay.panel.convert(NSPoint(x: overlay.panel.bounds.maxX - 20, y: overlay.panel.bounds.midY), to: root.superview)
        XCTAssertTrue(root.hitTest(point)?.isDescendant(of: overlay.panel) == true, "the whole panel takes clicks while it opens")
        shelf.close(restoringFocus: true)

        ShelfController.reduceMotionOverride = true
        window.showDownloads(nil)
        XCTAssertTrue(shelf.isOpen)
        XCTAssertNil(overlay.openingAnimation, "Reduce Motion shows the Library at once")
        XCTAssertNil(overlay.panel.layer?.mask)
    }

    /// The Library is drawn like the sidebar: the space's tint over the sidebar material, or the sidebar's solid
    /// color when Reduce Transparency is on.
    func testTheLibraryIsDrawnSolidWithReduceTransparency() async throws {
        let sidebar = window.sidebar
        sidebar.accessibilityDisplayOptions = { (false, false) }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        try await wait("the sidebar is translucent") { !sidebar.drawsSolidBackground }
        window.showDownloads(nil)
        XCTAssertFalse(shelf.overlay.surface.isSolid)
        XCTAssertEqual(RGBAColor(shelf.overlay.surface.washColor), RGBAColor(sidebar.background.tint))
        shelf.close(restoringFocus: false)

        sidebar.accessibilityDisplayOptions = { (true, false) }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        try await wait("the sidebar is solid") { sidebar.drawsSolidBackground }
        window.showDownloads(nil)
        XCTAssertTrue(shelf.overlay.surface.isSolid)
        XCTAssertEqual(RGBAColor(shelf.overlay.surface.washColor), RGBAColor(sidebar.chrome.background))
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
        window.showDownloads(nil)
        let recent = window.recentFilesList
        for name in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
            window.window?.appearance = NSAppearance(named: name)
            root.layoutSubtreeIfNeeded()
            let sidebar = window.sidebar.chrome
            XCTAssertEqual(shelf.overlay.chrome, sidebar, "the Library's colors in \(name.rawValue)")
            let caption = try tile(0).statusLabel
            XCTAssertGreaterThanOrEqual(sidebar.contrast(of: caption.textColor ?? .clear), 4.5, "the tile's age reads in \(name.rawValue)")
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
        window.showDownloads(nil)
        let scroll = shelf.overlay.scroll
        scroll.scrollerStyle = .legacy
        scroll.autohidesScrollers = false
        root.layoutSubtreeIfNeeded()
        XCTAssertLessThan(scroll.contentView.bounds.width, 420, "the scroll bar takes room from the grid")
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
        let name = "d12-report.txt"
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/file-link?name=\(name)&mode=slow").absoluteString)
        try await waitForLoad(tab, title: "File Link")
        try await click(elementID: "dl", in: tab)
        let downloads = browser.downloads
        try await wait("download running") {
            self.server.isHolding(name) && downloads.items.first?.state == .inProgress && downloads.items.first?.partialURL != nil
        }
        window.showDownloads(nil)
        // The tile the Library shows (not a fresh one made for the test, which would configure itself anew).
        let shown = try tile(0)
        XCTAssertEqual(shown.nameLabel.stringValue, name)
        XCTAssertFalse(shown.progress.isHidden, "the tile shows a download in progress")
        let before = try XCTUnwrap(shown.image.image)

        server.release(name)
        try await wait("download finished") { downloads.items.first?.state == .finished }
        let arrived = try tile(0)
        try await wait("the tile says the file arrived") { arrived.statusLabel.stringValue == "Just now" }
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
