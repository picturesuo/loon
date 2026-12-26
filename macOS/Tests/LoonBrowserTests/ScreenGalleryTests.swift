// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import Darwin
import LoonCore
import LoonExtensions
import WebKit
import XCTest
@testable import LoonBrowser

/// Renders every screen and state of the shell offscreen into labelled contact sheets and a manifest, so the
/// interface can be reviewed without the app ever appearing on screen. Runs only when `LOON_SCREEN_GALLERY`
/// names a directory; each sheet is one test, which rewrites its own files and its part of `manifest.json`.
///
/// Component cells are crops of a `WindowSnapshot` image of the hidden browser window (the component's frame
/// plus 8 pt of what surrounds it), so tints and selections are the real ones. Every state is drawn in Light
/// and Dark, side by side. Pixels are never resampled.
@MainActor
final class ScreenGalleryTests: ShellTestCase {
    // MARK: Gallery plumbing

    private func galleryDirectory() throws -> URL {
        let path = ProcessInfo.processInfo.environment["LOON_SCREEN_GALLERY"] ?? ""
        try XCTSkipUnless(!path.isEmpty, "set LOON_SCREEN_GALLERY to a directory to render the screen gallery")
        let url = URL(filePath: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private var root: NSView { window.window!.contentView!.superview! }

    private var appearances: [(name: NSAppearance.Name, suffix: String, label: String)] {
        [(.aqua, "L", "light"), (.darkAqua, "D", "dark")]
    }

    /// Writes a finished sheet and its part of the manifest.
    private func finish(_ sheet: GallerySheet, in directory: URL) throws {
        let scale = window?.window?.backingScaleFactor ?? 2
        try sheet.write(to: directory, scale: scale)
    }

    /// Runs one state; a state that cannot be produced is listed as missing with the reason, and the sheet goes on.
    private func attempt(_ sheet: GallerySheet, _ state: String, _ body: () async throws -> Void) async {
        do {
            try await body()
        } catch {
            sheet.miss(state, "\(error)")
        }
    }

    /// Crops a window image to `rect` (window coordinates, points), clamped to the window, without resampling.
    private func crop(windowPNG rep: NSBitmapImageRep, rectInWindow rect: NSRect) throws -> CGImage {
        let root = self.root
        let scale = CGFloat(rep.pixelsWide) / root.bounds.width
        var r = NSRect(x: rect.minX.rounded(.down), y: rect.minY.rounded(.down),
                       width: rect.maxX.rounded(.up) - rect.minX.rounded(.down),
                       height: rect.maxY.rounded(.up) - rect.minY.rounded(.down))
        r = r.intersection(root.bounds)
        guard r.width >= 1, r.height >= 1 else { throw Unavailable("the component is outside the window: \(rect)") }
        let top = root.isFlipped ? r.minY : root.bounds.height - r.maxY
        let pixels = CGRect(x: r.minX * scale, y: top * scale, width: r.width * scale, height: r.height * scale).integral
        guard let image = rep.cgImage?.cropping(to: pixels) else { throw Unavailable("the window image could not be cropped") }
        return image
    }

    /// A view's frame in window coordinates with 8 pt of its surroundings.
    private func around(_ view: NSView, by inset: CGFloat = 8) -> NSRect {
        view.convert(view.bounds, to: root).insetBy(dx: -inset, dy: -inset)
    }

    /// Renders the browser window in Light and Dark and adds the crop of each (`rect` is asked after the
    /// window was laid out in that appearance). `before` runs before each render, to put back state that
    /// only a seam holds; `after` runs once both are taken.
    private func windowPair(_ sheet: GallerySheet, _ state: String, view: String, note: String? = nil,
                            appearances: [(name: NSAppearance.Name, suffix: String, label: String)]? = nil,
                            before: () throws -> Void = {}, waitForFiles: Bool = false, after: () -> Void = {},
                            rect: () throws -> NSRect) async throws {
        defer {
            after()
            window.window?.appearance = nil
        }
        var made: [GallerySheet.Cell] = []
        for appearance in appearances ?? self.appearances {
            try before()
            if waitForFiles { try await filesSettled() }
            let data = try await WindowSnapshot.png(of: window, appearance: NSAppearance(named: appearance.name))
            guard let rep = NSBitmapImageRep(data: data) else { throw Unavailable("the window snapshot did not decode") }
            let target = try rect()
            let image = try crop(windowPNG: rep, rectInWindow: target)
            made.append(GallerySheet.Cell(label: "\(state) \(appearance.suffix)", state: state, appearance: appearance.label,
                                          view: view, image: image, scale: CGFloat(rep.pixelsWide) / root.bounds.width, note: note))
        }
        made.forEach(sheet.add)
    }

    /// Draws any view offscreen over the window background, as `saveViewScreenshot` does, and returns the pixels.
    private func render(_ view: NSView) throws -> (CGImage, CGFloat) {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard view.bounds.width >= 1, view.bounds.height >= 1,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw Unavailable("the view has no size") }
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let output = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { throw Unavailable("no bitmap for the view") }
        output.size = view.bounds.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: output)
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: view.bounds.size).fill()
        }
        // Over the background, not in place of it: a plain draw copies the view's transparent pixels too.
        rep.draw(in: NSRect(origin: .zero, size: view.bounds.size), from: .zero, operation: .sourceOver, fraction: 1,
                 respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        guard let image = output.cgImage else { throw Unavailable("no image for the view") }
        return (image, CGFloat(output.pixelsWide) / view.bounds.width)
    }

    /// Renders a view of its own window (a panel, sheet or settings window that is never shown) in Light and Dark.
    private func viewPair(_ sheet: GallerySheet, _ state: String, view: NSView, note: String? = nil,
                          before: () throws -> Void = {}) throws {
        let host = view.window
        defer { host?.appearance = nil }
        var made: [GallerySheet.Cell] = []
        for appearance in appearances {
            host?.appearance = NSAppearance(named: appearance.name)
            try before()
            let (image, scale) = try render(view)
            made.append(GallerySheet.Cell(label: "\(state) \(appearance.suffix)", state: state, appearance: appearance.label,
                                          view: String(describing: type(of: view)), image: image, scale: scale, note: note))
        }
        made.forEach(sheet.add)
    }

    /// A titled window that is never shown, holding a view controller's view (the `savePanel` pattern).
    private func hostWindow(_ controller: NSViewController) -> NSWindow {
        let host = NSWindow(contentRect: controller.view.bounds, styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.contentViewController = controller
        return host
    }

    // MARK: Fixture helpers

    struct Unavailable: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private func need<T>(_ value: T?, _ reason: String) throws -> T {
        guard let value else { throw Unavailable(reason) }
        return value
    }

    /// Waits without failing the test; false when the time ran out.
    private func poll(_ timeout: TimeInterval = 20, until condition: () -> Bool) async -> Bool {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        while !condition() {
            if clock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    private func pollAsync(_ timeout: TimeInterval = 20, until condition: () async -> Bool) async -> Bool {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        while !(await condition()) {
            if clock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    private func expect(_ description: String, timeout: TimeInterval = 20, until condition: () -> Bool) async throws {
        guard await poll(timeout, until: condition) else { throw Unavailable("timed out waiting for \(description)") }
    }

    /// Waits for the Library's files in view to show the pictures and short names that are worked out after they are listed.
    private func filesSettled() async throws {
        let shelf = try need(window.shelf, "no Library"), view = shelf.view
        try await expect("the files' pictures and names") {
            view.layoutSubtreeIfNeeded()
            if shelf.section == .media {
                return view.grid.visibleItems().allSatisfy { ($0 as? LibraryTile)?.tileView.showsPicture == true }
            }
            let list = view.downloads, rows = list.rows(in: list.visibleRect)
            return (rows.location..<NSMaxRange(rows)).allSatisfy { row in
                guard let cell = list.view(atColumn: 0, row: row, makeIfNecessary: false) as? ShelfRowView,
                      let item = cell.item else { return true }
                return cell.nameLabel.stringValue == item.shortName(from: window.context.displayNames, exists: item.fileExists)
            }
        }
    }

    private func settled(_ tab: BrowserTab) async throws {
        try await expect("the page to load") { !tab.isLoading && tab.committedNavigationCount > 0 }
    }

    @discardableResult
    private func selectAndLoad(_ id: NodeID) async throws -> BrowserTab {
        window.select(node: id)
        let tab = try need(window.selectedTab, "the node has no page")
        try await settled(tab)
        return tab
    }

    /// A window with no tab opens its launcher on a later turn. The states of the empty page show it as it
    /// is after Escape, so the launcher is offered now and dismissed before the picture.
    private func dismissOfferedLauncher() {
        window.offerLauncherIfEmpty()
        window.commandBar?.close(restoringFocus: true)
    }

    private func setWindow(_ width: CGFloat, _ height: CGFloat) {
        window.window?.setContentSize(NSSize(width: width, height: height))
        root.layoutSubtreeIfNeeded()
    }

    private func setSidebar(_ width: Double, compact: Bool = false) {
        browser.perform([.setSidebarWidth(width), .setCompactSidebar(compact)], in: window)
        root.layoutSubtreeIfNeeded()
    }

    private func hover(_ view: NSView, _ entered: Bool) {
        guard let event = NSEvent.enterExitEvent(with: entered ? .mouseEntered : .mouseExited, location: .zero,
                                                 modifierFlags: [], timestamp: 0, windowNumber: window.window?.windowNumber ?? 0,
                                                 context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) else { return }
        if entered { view.mouseEntered(with: event) } else { view.mouseExited(with: event) }
    }

    private func closedPort() throws -> Int {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(socket) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                guard Darwin.bind(socket, raw, length) == 0, Darwin.getsockname(socket, raw, &length) == 0 else {
                    throw POSIXError(.EADDRNOTAVAIL)
                }
            }
        }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    /// Ends a page's web content process, as a crash does.
    private func crash(_ tab: BrowserTab) async throws {
        let pid = try need(tab.webView?.value(forKey: "_webProcessIdentifier") as? pid_t, "the page has no process")
        guard pid > 0, kill(pid, SIGKILL) == 0 else { throw Unavailable("the page's process could not be ended") }
        try await expect("the crash to be noticed") { tab.isCrashed }
    }

    /// Fails the selected tab's navigation by sending it to a closed port.
    private func failNavigation(_ tab: BrowserTab) async throws {
        try typeAddress("http://127.0.0.1:\(try closedPort())/unreachable")
        try await expect("the navigation error") { tab.pageError != nil && !tab.isLoading }
    }

    /// The window's space with the populated library: favorites, a kept tree, a web app and temporary tabs.
    struct Library {
        var favorites: [NodeID] = []
        var research = NodeID(), fieldNotes = NodeID(), readingList = NodeID(), archive = NodeID(), oldDraft = NodeID()
        var planning = NodeID(), roadmap = NodeID(), budget = NodeID()
        var teamCalendar = NodeID(), longTitle = NodeID(), tracker = NodeID()
        var searchResults = NodeID(), releaseChecklist = NodeID(), weather = NodeID()
    }

    static let favoriteTitles = ["Mail", "Calendar", "Docs", "Chat", "Music", "Maps", "Notes"]

    private func slug(_ title: String) -> String {
        title.lowercased().replacingOccurrences(of: " ", with: "-")
    }

    private func favoriteCommands(_ titles: [String], ids: [NodeID]) -> [Command] {
        zip(titles, ids).flatMap { title, id -> [Command] in
            [.openTab(id: id, url: server.url("/page/\(slug(title))"), title: title, at: Location(.favorites(window.profileID))),
             .setCustomTitle(id, title)]
        }
    }

    private func populate(favorites count: Int = 7) throws -> Library {
        var lib = Library()
        lib.favorites = (0..<count).map { _ in NodeID() }
        let space = window.spaceID
        let kept = Location(.kept(window.profileID)), temporary = Location(.temporary(space))
        func tab(_ id: NodeID, _ title: String, _ location: Location) -> [Command] {
            [.openTab(id: id, url: server.url("/page/\(slug(title))"), title: title, at: location), .setCustomTitle(id, title)]
        }
        let long = "A very long kept tab title that must truncate with an ellipsis at the end"
        var commands = favoriteCommands(Array(Self.favoriteTitles.prefix(count)), ids: lib.favorites)
        commands += [.createFolder(id: lib.research, title: "Research", at: kept)]
        commands += tab(lib.fieldNotes, "Field notes", Location(.kept(window.profileID), parent: lib.research))
        commands += tab(lib.readingList, "Reading list", Location(.kept(window.profileID), parent: lib.research))
        commands += [.createFolder(id: lib.archive, title: "Archive", at: Location(.kept(window.profileID), parent: lib.research))]
        commands += tab(lib.oldDraft, "Old draft", Location(.kept(window.profileID), parent: lib.archive))
        commands += [.createFolder(id: lib.planning, title: "Planning", at: kept)]
        commands += tab(lib.roadmap, "Roadmap", Location(.kept(window.profileID), parent: lib.planning))
        commands += tab(lib.budget, "Budget", Location(.kept(window.profileID), parent: lib.planning))
        commands += tab(lib.teamCalendar, "Team calendar", kept)
        commands += [.openTab(id: lib.longTitle, url: server.url("/page/long-title"), title: long, at: kept), .setCustomTitle(lib.longTitle, long)]
        commands += [.addWebApp(id: lib.tracker, url: server.url("/page/tracker"), title: "Tracker", displayMode: .tab, at: kept)]
        commands += tab(lib.searchResults, "Search results", temporary)
        commands += tab(lib.releaseChecklist, "Release checklist", temporary)
        commands += tab(lib.weather, "Weather", temporary)
        commands += [.setFolderExpanded(lib.research, true), .setFolderExpanded(lib.archive, false),
                     .setFolderExpanded(lib.planning, false)]
        try browser.tryPerform(commands)
        root.layoutSubtreeIfNeeded()
        return lib
    }

    private func rowRect(_ id: NodeID) throws -> NSRect {
        let outline = window.sidebar.outlineView
        let row = window.sidebar.row(of: id)
        guard row >= 0 else { throw Unavailable("the node has no visible row") }
        return outline.convert(outline.rect(ofRow: row), to: root).insetBy(dx: -8, dy: -8)
    }

    private func rowView(_ id: NodeID) throws -> TabRowView {
        let outline = window.sidebar.outlineView
        let row = window.sidebar.row(of: id)
        guard row >= 0, let view = outline.rowView(atRow: row, makeIfNecessary: true) as? TabRowView else {
            throw Unavailable("the node has no row view")
        }
        return view
    }

    /// The row view holding the New Tab row, which draws its hover pill.
    private func newTabRowView() throws -> NSTableRowView {
        try need(try newTabRow().superview as? NSTableRowView, "the New Tab row has no row view")
    }

    private func newTabRowRect() -> NSRect {
        let sidebar = window.sidebar
        let outline = sidebar.outlineView
        let row = outline.row(forItem: sidebar.item(.section(.temporary)))
        return outline.convert(outline.rect(ofRow: row), to: root).insetBy(dx: -8, dy: -8)
    }

    // MARK: 01 Window

    func test01Window() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "01-window", onePerFile: true)
        let lib = try populate()
        setWindow(1280, 820)
        try await selectAndLoad(lib.fieldNotes)
        let view = "BrowserWindowController (WindowSnapshot)"
        for (state, width, compact) in [("s260", 260.0, false), ("s180", 180, false), ("s320", 320, false), ("s260-compact", 260, true)] {
            await attempt(sheet, state) {
                setSidebar(width, compact: compact)
                try await windowPair(sheet, state, view: view) { self.root.bounds }
            }
        }
        await attempt(sheet, "small-s180") {
            setSidebar(180)
            setWindow(760, 460)
            try await windowPair(sheet, "small-s180", view: view) { self.root.bounds }
        }
        setWindow(1280, 820)
        await attempt(sheet, "empty-s260") {
            let empty = try need(window.createSpace(in: window.profileID, name: "Empty"), "no new space")
            window.show(space: empty)
            setSidebar(260)
            dismissOfferedLauncher()
            try await windowPair(sheet, "empty-s260", view: view) { self.root.bounds }
        }
        try finish(sheet, in: directory)
    }

    // MARK: 02 Rows

    func test02Rows() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "02-rows")
        let lib = try populate()
        setWindow(1280, 820)
        setSidebar(260)
        try await selectAndLoad(lib.searchResults)
        try await selectAndLoad(lib.weather)
        try await selectAndLoad(lib.releaseChecklist)
        let fieldNotes = try await selectAndLoad(lib.fieldNotes)
        let blank = window.newTab(activate: false)
        root.layoutSubtreeIfNeeded()
        let view = "TabRowView + NodeCellView (crop)"
        func row(_ state: String, _ id: NodeID, before: () throws -> Void = {}, after: () -> Void = {}) async {
            await attempt(sheet, state) {
                try await windowPair(sheet, state, view: view, before: before, after: after) { try rowRect(id) }
            }
        }
        await row("tab-loaded", lib.searchResults)
        await row("tab-closed-kept", lib.teamCalendar)
        await row("selected", lib.fieldNotes)
        await row("selected-emphasized", lib.fieldNotes, before: { try rowView(lib.fieldNotes).isEmphasized = true },
                  after: { try? self.rowView(lib.fieldNotes).isEmphasized = false })
        await row("hovered", lib.searchResults, before: { self.hover(try self.rowView(lib.searchResults), true) },
                  after: { (try? self.rowView(lib.searchResults)).map { self.hover($0, false) } })
        await row("selected-hovered", lib.fieldNotes, before: { self.hover(try self.rowView(lib.fieldNotes), true) },
                  after: { (try? self.rowView(lib.fieldNotes)).map { self.hover($0, false) } })
        if let blank { await row("blank-new-tab", blank.nodeID) } else { sheet.miss("blank-new-tab", "no blank tab was made") }
        await row("folder-open", lib.research)
        await row("folder-closed", lib.planning)
        await row("web-app-badge", lib.tracker)
        await row("long-title", lib.longTitle)

        // Split badges come from the space's split view, shown or not.
        let space = window.spaceID
        let splits: [(String, [NodeID], [(String, NodeID)])] = [
            ("split2", [lib.searchResults, lib.releaseChecklist], [("split2-left", lib.searchResults), ("split2-right", lib.releaseChecklist)]),
            ("split3", [lib.searchResults, lib.releaseChecklist, lib.weather], [("split3-middle", lib.releaseChecklist)]),
            ("split4", [lib.searchResults, lib.releaseChecklist, lib.weather, lib.teamCalendar], [("split4-bottom-right", lib.teamCalendar)]),
        ]
        for (name, members, rows) in splits {
            do {
                try browser.tryPerform([.setSplitView(space, SplitView(members: members))])
                for (state, id) in rows { await row(state, id) }
            } catch {
                rows.forEach { sheet.miss($0.0, "the \(name) split view could not be made: \(error)") }
            }
        }
        _ = try? browser.tryPerform([.setSplitView(space, nil)])

        await attempt(sheet, "away-from-home") {
            let reading = try await selectAndLoad(lib.readingList)
            reading.load(server.url("/page/elsewhere"))
            try await expect("the kept tab to leave its home page") {
                !reading.isLoading && self.browser.state.nodes[lib.readingList]?.url?.path() == "/page/elsewhere"
            }
            window.select(node: lib.fieldNotes)
            try await windowPair(sheet, "away-from-home", view: view) { try rowRect(lib.readingList) }
        }
        await attempt(sheet, "loading") {
            let release = try need(browser.liveTabs[lib.releaseChecklist], "no page")
            window.select(node: lib.releaseChecklist)
            release.load(server.url("/slow-page?gallery-row"))
            try await expect("the slow page to be held") { release.isLoading && self.server.isHolding("slow-gallery-row") }
            window.select(node: lib.fieldNotes)
            try await windowPair(sheet, "loading", view: view) { try rowRect(lib.releaseChecklist) }
        }
        await attempt(sheet, "crashed") {
            let weather = try need(browser.liveTabs[lib.weather], "no page")
            try await crash(weather)
            try await windowPair(sheet, "crashed", view: view) { try rowRect(lib.weather) }
        }
        await attempt(sheet, "failed-load") {
            let search = try await selectAndLoad(lib.searchResults)
            try await failNavigation(search)
            window.select(node: lib.fieldNotes)
            try await windowPair(sheet, "failed-load", view: view) { try rowRect(lib.searchResults) }
        }
        await attempt(sheet, "inline-rename") {
            window.sidebar.beginRename(lib.teamCalendar)
            let editor = try need(window.window?.firstResponder as? NSTextView, "the rename editor did not open")
            editor.insertText("Renamed", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try await windowPair(sheet, "inline-rename", view: view, after: {
                editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            }) { try rowRect(lib.teamCalendar) }
        }
        await attempt(sheet, "new-tab-row") {
            try await windowPair(sheet, "new-tab-row", view: "NewTabRowView (crop)") { newTabRowRect() }
        }
        await attempt(sheet, "new-tab-row-hovered") {
            try await windowPair(sheet, "new-tab-row-hovered", view: "NewTabRowView (crop)",
                                 before: { self.hover(try self.newTabRowView(), true) },
                                 after: { (try? self.newTabRowView()).map { self.hover($0, false) } }) { newTabRowRect() }
        }
        await attempt(sheet, "compact-tab") {
            setSidebar(260, compact: true)
            try await windowPair(sheet, "compact-tab", view: view) { try rowRect(lib.readingList) }
        }
        await row("compact-selected", lib.fieldNotes)
        await attempt(sheet, "deepest-nested-180") {
            setSidebar(180)
            window.setFolder(lib.archive, expanded: true)
            root.layoutSubtreeIfNeeded()
            try await windowPair(sheet, "deepest-nested-180", view: view) { try rowRect(lib.oldDraft) }
        }
        server.release("slow-gallery-row")
        _ = fieldNotes
        try finish(sheet, in: directory)
    }

    // MARK: 03 Favorites

    func test03Favorites() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "03-favorites")
        let lib = try populate(favorites: 0)
        setWindow(1280, 820)
        setSidebar(260)
        try await selectAndLoad(lib.fieldNotes)
        let grid = window.sidebar.favoritesGrid
        let view = "FavoritesGridView (crop)"
        func pair(_ state: String, before: () throws -> Void = {}, after: () -> Void = {}) async {
            await attempt(sheet, state) {
                root.layoutSubtreeIfNeeded()
                try await windowPair(sheet, state, view: view, before: {
                    try before()
                    self.root.layoutSubtreeIfNeeded()
                }, after: after) { around(grid) }
            }
        }
        await pair("placeholder-during-drag", before: { self.window.sidebar.sidebarDragDidBegin() },
                   after: { self.window.sidebar.sidebarDragDidEnd() })
        let favorites = (0..<7).map { _ in NodeID() }
        try browser.tryPerform(favoriteCommands(Array(Self.favoriteTitles.prefix(1)), ids: Array(favorites.prefix(1))))
        await pair("1-tile")
        try browser.tryPerform(favoriteCommands(Array(Self.favoriteTitles.dropFirst()), ids: Array(favorites.dropFirst())))
        for width in [180.0, 260, 320] {
            await attempt(sheet, "7-tiles-\(Int(width))") { setSidebar(width) }
            await pair("7-tiles-\(Int(width))")
        }
        setSidebar(260)
        // Each favorite's page opens, so the tiles read as open; then the states one at a time.
        for id in favorites { _ = try? await selectAndLoad(id) }
        window.select(node: favorites[0])
        await pair("selected")
        window.select(node: lib.fieldNotes)
        window.closeNode(favorites[2])
        await pair("closed-tile")
        await pair("hovered", before: { self.hover(try self.need(grid.tiles[safe: 1], "no tile"), true) },
                   after: { grid.tiles[safe: 1].map { self.hover($0, false) } })
        await attempt(sheet, "keyboard-focus-2") {
            guard window.window?.makeFirstResponder(grid) == true else { throw Unavailable("the grid did not take the keyboard") }
            grid.moveFocus(by: 1 - grid.focusedIndex)
            try await windowPair(sheet, "keyboard-focus-2", view: view, after: { self.window.window?.makeFirstResponder(nil) }) { around(grid) }
        }
        await attempt(sheet, "drop-bar-before-3") {
            let drag = try dragPasteboard(for: [lib.searchResults])
            try await windowPair(sheet, "drop-bar-before-3", view: view, before: {
                guard grid.validateDrop(drag, at: 2) == .move else { throw Unavailable("the grid refused the drop") }
            }, after: { grid.draggingExited(nil) }) { around(grid) }
        }
        await attempt(sheet, "loading-tile") {
            let chat = try await selectAndLoad(favorites[3])
            chat.load(server.url("/slow-page?gallery-favorite"))
            try await expect("the slow page to be held") { chat.isLoading && self.server.isHolding("slow-gallery-favorite") }
            window.select(node: lib.fieldNotes)
            try await windowPair(sheet, "loading-tile", view: view) { around(grid) }
        }
        server.release("slow-gallery-favorite")
        if let chat = browser.liveTabs[favorites[3]] { _ = await poll { !chat.isLoading } }
        await attempt(sheet, "compact-7-tiles-260") { setSidebar(260, compact: true) }
        await pair("compact-7-tiles-260")
        try finish(sheet, in: directory)
    }

    // MARK: 04 Address

    func test04Address() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "04-address")
        let lib = try populate()
        setWindow(1280, 820)
        setSidebar(260)
        let fieldNotes = try await selectAndLoad(lib.fieldNotes)
        let sidebar = window.sidebar
        let field = sidebar.addressField
        let view = "AddressField (crop from the sidebar's top)"
        func rect() -> NSRect {
            let side = sidebar.view.convert(sidebar.view.bounds, to: root)
            let lowest: NSView = sidebar.suggestions.isShown ? sidebar.suggestions.view : field
            let bottomView = lowest.convert(lowest.bounds, to: root)
            if root.isFlipped {
                let bottom = bottomView.maxY + 8
                return NSRect(x: side.minX, y: side.minY, width: side.width, height: bottom - side.minY)
            }
            let bottom = bottomView.minY - 8
            return NSRect(x: side.minX, y: bottom, width: side.width, height: side.maxY - bottom)
        }
        func pair(_ state: String, before: () throws -> Void = {}, after: () -> Void = {}) async {
            await attempt(sheet, state) { try await windowPair(sheet, state, view: view, before: before, after: after) { rect() } }
        }
        func edit(_ text: String) throws -> NSTextView {
            if !field.isEditing { guard window.window?.makeFirstResponder(field.textField) == true else { throw Unavailable("the field did not take the keyboard") } }
            let editor = try need(field.textField.currentEditor() as? NSTextView, "the field is not being edited")
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            return editor
        }
        func endEditing() {
            if let editor = field.textField.currentEditor() as? NSTextView {
                editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
                editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            }
            field.abandonEditing()
            root.layoutSubtreeIfNeeded()
        }
        /// A query that lists exactly four suggestions in this library.
        func fourSuggestions() -> String? {
            // Every short piece of a title in the library, shortest first.
            var pieces: [String] = []
            for title in browser.state.nodes.values.map({ $0.displayTitle.lowercased() }) {
                let letters = Array(title)
                for length in 1...3 where letters.count >= length {
                    for start in 0...(letters.count - length) {
                        let piece = String(letters[start..<start + length])
                        if !piece.contains(" "), !pieces.contains(piece) { pieces.append(piece) }
                    }
                }
            }
            return pieces.sorted { ($0.count, $0) < ($1.count, $1) }.first { query in
                CommandBarSearch.addressSuggestions(in: browser.state, profile: window.profileID, currentSpace: window.spaceID,
                                                    query: query).count == 4
            }
        }
        func suggestions(_ state: String) async {
            await attempt(sheet, state) {
                let query = try need(fourSuggestions(), "no query lists exactly four suggestions")
                let editor = try edit(query)
                editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
                editor.doCommand(by: #selector(NSResponder.moveDown(_:)))
                guard sidebar.suggestions.isShown, sidebar.suggestions.entries.count == 4, sidebar.suggestions.highlightedIndex == 1 else {
                    throw Unavailable("the suggestions did not show four with the second chosen")
                }
                root.layoutSubtreeIfNeeded()
                try await windowPair(sheet, state, view: "AddressField + AddressSuggestionsView (crop)", after: endEditing) { rect() }
            }
        }

        // The fixture pages are on 127.0.0.1, which shows as a local address; a not-secure page is shown through the field.
        func show(_ address: String, secure: Bool = true) {
            field.show(AddressDisplay.make(url: URL(string: address), hasOnlySecureContent: secure))
        }
        await pair("idle-http", before: { show("http://example.com/field-notes", secure: false) },
                   after: { sidebar.refreshNavigation() })
        await pair("loopback-http")
        await attempt(sheet, "editing") {
            _ = try edit("field no")
            sidebar.suggestions.dismiss()
            guard field.isEditing else { throw Unavailable("the field is not being edited") }
            try await windowPair(sheet, "editing", view: view, after: endEditing) { rect() }
        }
        await suggestions("suggestions-4-second-chosen")
        await attempt(sheet, "loading-stop") {
            fieldNotes.load(server.url("/slow-page?gallery-address"))
            try await expect("the slow page to be held") { fieldNotes.isLoading && self.server.isHolding("slow-gallery-address") }
            try await windowPair(sheet, "loading-stop", view: view) { rect() }
        }
        server.release("slow-gallery-address")
        _ = await poll { !fieldNotes.isLoading }
        await attempt(sheet, "failed-loopback") {
            try await failNavigation(fieldNotes)
            try await windowPair(sheet, "failed-loopback", view: view) { rect() }
            sidebar.backButton.performClick(nil)
        }
        for (state, secure) in [("secure", true), ("mixed", false)] {
            await pair(state, before: { show("https://docs.example/field-notes", secure: secure) },
                       after: { sidebar.refreshNavigation() })
        }
        await pair("hover-copy", before: { show("https://www.docs.example/field-notes"); self.hover(field, true) },
                   after: { self.hover(field, false); sidebar.refreshNavigation() })
        await pair("long-host", before: { show("https://www.coastal-birds-field-notes.docs.example/field-notes") },
                   after: { sidebar.refreshNavigation() })
        await attempt(sheet, "blank-placeholder") {
            window.newTab()
            field.abandonEditing()
            try await windowPair(sheet, "blank-placeholder", view: view) { rect() }
        }
        window.select(node: lib.fieldNotes)
        setSidebar(180, compact: true)
        await pair("idle-180-compact")
        await suggestions("suggestions-180-compact")
        for width in [180.0, 260.0, 320.0] {
            setSidebar(width)
            await pair("secure-www-\(Int(width))", before: { show("https://www.docs.example/field-notes/coastal-birds") },
                       after: { sidebar.refreshNavigation() })
            await pair("hover-copy-\(Int(width))", before: { show("https://www.docs.example/field-notes/coastal-birds"); self.hover(field, true) },
                       after: { self.hover(field, false); sidebar.refreshNavigation() })
        }
        try finish(sheet, in: directory)
    }

    // MARK: 05 Space bar

    func test05Spacebar() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "05-spacebar")
        // No page is loaded here, so a render never waits on WebKit and no timer fires between a drag's start and its end.
        let lib = try populate()
        setWindow(1280, 820)
        setSidebar(260)
        let bar = window.sidebar.spaceBar
        let view = "SpaceBar (crop)"
        func pair(_ state: String, before: () throws -> Void = {}, after: () -> Void = {}) async {
            await attempt(sheet, state) {
                try await windowPair(sheet, state, view: view, before: {
                    try before()
                    bar.needsLayout = true
                    self.root.layoutSubtreeIfNeeded()
                }, after: after) { around(bar) }
            }
        }
        await pair("1-space")
        await attempt(sheet, "tray-idle-visible") {
            guard !bar.trayButton.isHidden else { throw Unavailable("Downloads is missing from the idle sidebar") }
            try await windowPair(sheet, "tray-idle-visible", view: view) { around(bar) }
        }
        // The tray's ring and dot through its own properties, set after the window's last sync.
        await pair("tray-ring-40-closed", before: {
            bar.trayButton.state = .off
            bar.trayButton.progressValue = 0.4
            bar.trayButton.hasUnseen = false
        }, after: { self.window.updateTray() })
        await pair("tray-dot-unseen-closed", before: {
            bar.trayButton.state = .off
            bar.trayButton.progressValue = nil
            bar.trayButton.hasUnseen = true
        }, after: { self.window.updateTray() })
        await attempt(sheet, "tray-panel-open") {
            window.showDownloads(nil)
            guard window.shelf?.isOpen == true else { throw Unavailable("the panel did not open") }
            try await windowPair(sheet, "tray-panel-open", view: view, after: { self.window.shelf?.close(restoringFocus: false) }) { around(bar) }
        }
        let home = window.spaceID
        let work = try need(window.createSpace(in: window.profileID, name: "Work"), "no space")
        let reading = try need(window.createSpace(in: window.profileID, name: "Reading"), "no space")
        window.show(space: work)
        setSidebar(260)
        await pair("3-spaces-second-current")
        await attempt(sheet, "chip-drop-highlight") {
            let drag = try dragPasteboard(for: [lib.searchResults])
            let chip = try need(bar.chips.first { $0.spaceID == reading }, "no chip")
            try await windowPair(sheet, "chip-drop-highlight", view: view, before: {
                guard chip.draggingEntered(drag) == .move else { throw Unavailable("the chip refused the drop") }
            }, after: { chip.draggingExited(nil) }) { around(bar) }
        }
        var spaces = [home, work, reading]
        for index in 4...9 { spaces.append(try need(window.createSpace(in: window.profileID, name: "Space \(index)"), "no space")) }
        window.show(space: spaces[4])
        setSidebar(180)
        await pair("9-spaces-180-current-middle")
        try finish(sheet, in: directory)
    }

    // MARK: 06 Page states

    func test06PageStates() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "06-page-states")
        setWindow(1000, 640)
        setSidebar(180)
        let home = window.spaceID
        let page = window.pageArea.view
        func pair(_ state: String, view: String) async throws {
            try await windowPair(sheet, state, view: view) { around(page) }
        }
        await attempt(sheet, "new-tab-start") { try await pair("new-tab-start", view: "StartView (page area crop)") }
        await attempt(sheet, "nothing-selected") {
            let errands = try need(window.createSpace(in: window.profileID, name: "Errands"), "no space")
            try browser.tryPerform([
                .openTab(id: NodeID(), url: server.url("/page/groceries"), title: "Groceries", at: Location(.temporary(errands))),
                .openTab(id: NodeID(), url: server.url("/page/pharmacy"), title: "Pharmacy", at: Location(.temporary(errands))),
            ])
            window.show(space: errands)
            setSidebar(180)
            guard window.selectedNodeID == nil, window.placeholder == .nothingSelected else {
                throw Unavailable("the space selected a tab (\(window.placeholder))")
            }
            dismissOfferedLauncher()
            try await pair("nothing-selected", view: "StartView (page area crop)")
        }
        await attempt(sheet, "empty-space") {
            let empty = try need(window.createSpace(in: window.profileID, name: "Empty"), "no space")
            window.show(space: empty)
            setSidebar(180)
            dismissOfferedLauncher()
            try await pair("empty-space", view: "StartView (page area crop)")
        }
        window.show(space: home)
        setSidebar(180)
        await attempt(sheet, "unloaded-kept-open-again") {
            let kept = NodeID()
            try browser.tryPerform([.openTab(id: kept, url: server.url("/page/team-calendar"), title: "Team calendar",
                                             at: Location(.kept(window.profileID))), .setCustomTitle(kept, "Team calendar")])
            try await selectAndLoad(kept)
            window.closeNode(kept)
            guard window.selectedNodeID == kept, !window.content.startView.actionButton.isHidden else {
                throw Unavailable("the closed kept tab did not stay selected with Open Again")
            }
            dismissOfferedLauncher()
            try await pair("unloaded-kept-open-again", view: "StartView (page area crop)")
        }
        await attempt(sheet, "web-app-download") {
            let app = NodeID()
            try browser.tryPerform([.addWebApp(id: app, url: server.url("/file?name=ledger.pdf"), title: "Ledger", displayMode: .tab,
                                               at: Location(.kept(window.profileID)))])
            window.select(node: app)
            let downloads = window.context.downloads
            try await expect("the download") { downloads.items.contains { $0.filename == "ledger.pdf" && $0.state == .finished } }
            try await expect("the address to be forgotten") { BrowserTab.isBlankURL(self.browser.state.nodes[app]?.url) }
            try await pair("web-app-download", view: "StartView (page area crop)")
        }
        await attempt(sheet, "navigation-error") {
            let tab = try await openTab("/page/before-error", title: "Page before-error")
            try await failNavigation(tab)
            try await pair("navigation-error", view: "ProblemView (page area crop)")
        }
        await attempt(sheet, "crashed") {
            let tab = try await openTab("/page/crash", title: "Page crash")
            try await crash(tab)
            try await pair("crashed", view: "ProblemView (page area crop)")
        }
        await attempt(sheet, "progress-mid-load") {
            let tab = try await openTab("/page/progress", title: "Page progress")
            tab.load(server.url("/slow-page?gallery-progress"))
            try await expect("the slow page to be held") { tab.isLoading && self.server.isHolding("slow-gallery-progress") }
            try await pair("progress-mid-load", view: "ProgressLine over the page (page area crop)")
        }
        server.release("slow-gallery-progress")
        try finish(sheet, in: directory)
    }

    // MARK: 07 Prompts

    func test07Prompts() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "07-prompts")
        let tab = try await openTab("/page/prompts", title: "Page prompts")
        let content = window.content
        let page = window.pageArea.view
        let origin = SiteOrigin(url: tab.url)
        let frameOrigin = SiteOrigin(scheme: "https", host: "video.example", port: nil)
        func make(_ kind: PagePrompt.Kind, _ message: String, from asking: SiteOrigin? = origin) -> PagePrompt {
            PagePrompt(kind: kind, origin: asking, embeddingOrigin: origin, message: message) { _ in }
        }
        func prompt(_ state: String, _ prompt: PagePrompt, typed: String? = nil) async {
            await attempt(sheet, state) {
                tab.enqueue(prompt)
                content.refresh(tab)
                content.view.layoutSubtreeIfNeeded()
                defer { tab.answer(prompt, with: prompt.safeDefault) }
                guard !content.promptBar.isHidden else { throw Unavailable("the prompt did not show") }
                try await windowPair(sheet, state, view: "PromptBar (page area crop)", before: {
                    if let typed { content.promptBar.inputField.stringValue = typed }
                }) { around(page) }
            }
        }
        func find(_ text: String) throws {
            if content.findBar.field.currentEditor() == nil { window.findInPage(nil) }
            let editor = try need(content.findBar.field.currentEditor() as? NSTextView, "the find field is not being edited")
            editor.selectAll(nil)
            if text.isEmpty { editor.delete(nil) } else { editor.insertText(text, replacementRange: editor.selectedRange()) }
        }
        let confirmText = "Delete the draft “Weekly plan”? This can’t be undone."
        // The narrowest window Loon allows, a wide one, and the narrow left side of a three-page split, where the
        // sheet is narrower than 400 pt. `window.content` is the split's left pane, which shows the prompts' page.
        setSidebar(180)
        let narrowest = BrowserWindowController.minimumWindowSize.width
        for (size, width, inSplit) in [("narrow", narrowest, false), ("wide", 1440, false), ("split-side", 1440, true)] {
            setWindow(width, 640)
            if inSplit {
                let others = [try await openTabAlone("/page/split-b", title: "Page split-b"),
                              try await openTabAlone("/page/split-c", title: "Page split-c")]
                try browser.tryPerform([.setSplitView(window.spaceID, SplitView(members: ([tab] + others).map(\.nodeID),
                                                                                widths: [0.24, 0.52, 0.24]))])
                window.select(others[0])
                window.select(tab)
                root.layoutSubtreeIfNeeded()
                guard window.pageArea.panes.count == 3, window.pageArea.panes.first === content else {
                    throw Unavailable("the split shows \(window.pageArea.panes.count) panes")
                }
            }
            await prompt("permission-camera-\(size)", make(.permission(.camera), ""))
            await prompt("permission-microphone-\(size)", make(.permission(.microphone), ""))
            await prompt("permission-embedded-\(size)", make(.permission(.cameraAndMicrophone), "", from: frameOrigin))
            await prompt("alert-\(size)", make(.alert, "Your changes were saved."))
            await prompt("confirm-\(size)", make(.confirm, confirmText))
            await prompt("text-input-typed-\(size)", make(.textInput(defaultText: nil), "Name the new list"), typed: "Ada")
            await prompt("external-app-\(size)", make(.externalApp(scheme: "example-notes"), ""))
            window.findInPage(nil)
            await prompt("confirm-with-find-\(size)", make(.confirm, confirmText))

            await attempt(sheet, "find-match-\(size)") {
                try find("page")
                guard await pollAsync(until: {
                    let selected = try? await self.js("return getSelection().toString()", in: tab) as? String
                    return selected?.lowercased() == "page"
                }) else { throw Unavailable("no match was selected") }
                try await windowPair(sheet, "find-match-\(size)", view: "FindBar (page area crop)") { around(page) }
            }
            await attempt(sheet, "find-no-matches-\(size)") {
                try find("zzqx")
                try await expect("No matches") { content.findBar.statusLabel.stringValue == "No matches" }
                try await windowPair(sheet, "find-no-matches-\(size)", view: "FindBar (page area crop)") { around(page) }
            }
            await attempt(sheet, "find-empty-\(size)") {
                try find("")
                try await expect("the status to clear") { content.findBar.statusLabel.stringValue.isEmpty }
                try await windowPair(sheet, "find-empty-\(size)", view: "FindBar (page area crop)") { around(page) }
            }
            content.dismissFind()
        }
        try finish(sheet, in: directory)
    }

    // MARK: 08 Split

    /// After-only pressure fixture: real cache hits across six profile favorites and several
    /// same-origin kept rows, without contacting any of their sites.
    private func populateStudio(_ tabs: [BrowserTab]) throws {
        let space = window.spaceID, profile = window.profileID
        let sites: [(String, String, NSColor)] = [
            ("Atlas", "map.fill", .systemTeal), ("Mail", "envelope.fill", .systemBlue),
            ("Journal", "book.fill", .systemPurple), ("Studio", "paintbrush.fill", .systemOrange),
            ("Weather", "cloud.sun.fill", .systemIndigo), ("Garden", "leaf.fill", .systemGreen),
        ]
        var commands: [Command] = [.renameSpace(space, name: "Fieldwork")]
        let titles = ["Hiking routes", "Inbox", "Research journal", "Field sketches", "Weather station", "Garden notes"]
        for (index, site) in sites.enumerated() {
            let (name, mark, color) = site
            let url = URL(string: "https://\(name.lowercased()).invalid/")!
            let artwork = NSImage(size: .init(width: 32, height: 32), flipped: false) { rect in
                color.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 8, yRadius: 8).fill()
                let symbol = NSImage(systemSymbolName: mark, accessibilityDescription: nil)?
                    .withSymbolConfiguration(.init(paletteColors: [.white]))
                if let symbol {
                    let scale = 19 / max(symbol.size.width, symbol.size.height)
                    let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
                    symbol.draw(in: NSRect(x: (32 - size.width) / 2, y: (32 - size.height) / 2, width: size.width, height: size.height))
                }
                return true
            }
            let thumb = try need(artwork.cgImage(forProposedRect: nil, context: nil, hints: nil), "no fixture tile")
            window.context.favoriteIcons.store(thumb, origin: try need(FavoriteIcons.origin(url), "no site"), persistent: true)
            if index >= 3 { commands.append(.openTab(url: url, title: name, at: Location(.favorites(profile)))) }
            commands.append(.openTab(url: url.appending(path: "notes"), title: titles[index], at: Location(.kept(window.profileID))))
        }
        commands += zip(tabs, ["Reading for the weekend", "Expedition packing checklist", "Trip budget", "Shared itinerary"]).map {
            .setCustomTitle($0.0.nodeID, $0.1)
        }
        try browser.tryPerform(commands)
    }

    func test08Split() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "08-split")
        setWindow(1280, 820)
        setSidebar(180)
        var tabs: [BrowserTab] = []
        for name in ["split-a", "split-b", "split-c", "split-d"] { tabs.append(try await openTab("/page/\(name)", title: "Page \(name)")) }
        let space = window.spaceID
        let page = window.pageArea.view
        let view = "PageAreaController.view (crop)"
        func split(_ members: [BrowserTab]?) throws {
            try browser.tryPerform([.setSplitView(space, members.map { SplitView(members: $0.map(\.nodeID)) })])
        }
        func pair(_ state: String, members: [BrowserTab], focus: BrowserTab, panes: Int) async {
            await attempt(sheet, state) {
                try split(members)
                window.select(members[0])
                window.select(focus)
                root.layoutSubtreeIfNeeded()
                guard window.pageArea.panes.count == panes, window.selectedTab === focus else {
                    throw Unavailable("the split shows \(window.pageArea.panes.count) panes")
                }
                try await windowPair(sheet, state, view: view) { around(page) }
            }
        }
        await pair("2-panes-focus-left", members: Array(tabs.prefix(2)), focus: tabs[0], panes: 2)
        await pair("2-panes-focus-right", members: Array(tabs.prefix(2)), focus: tabs[1], panes: 2)
        // The complete window, not just the grid: compare sidebar actions, membership and the divider together.
        let workspace = GallerySheet(id: "08-workspace", onePerFile: true)
        let notes = try await openTab("/split-docs", title: "Project Notes")
        let chat = try await openTab("/split-chat", title: "Team Chat")
        // Unvisited favorite origins give the tiles distinct native monograms without any network traffic.
        try browser.tryPerform(["Atlas", "Mail", "Journal"].map { name in
            .openTab(url: URL(string: "https://\(name.lowercased()).invalid/")!, title: name,
                     at: Location(.favorites(window.profileID)))
        })
        try split([notes, chat])
        window.select(notes)
        for width in [180.0, 260, 320] {
            setSidebar(width)
            try await windowPair(workspace, "split-\(Int(width))", view: "BrowserWindowController") { root.bounds }
        }
        // Journey after opening the tray in a split. Only the cached preview artwork is seeded;
        // the download, capture, category switch and two visible pages are real.
        let atlas = URL(string: "https://atlas.invalid/")!
        let picture = FixtureServer.route(path: "/picture", query: nil, cookie: nil).body
        window.context.favoriteIcons.store(try need(FavoriteIcons.thumbnail(picture), "no fixture artwork"),
                                           origin: try need(FavoriteIcons.origin(atlas), "no fixture origin"), persistent: true)
        window.sidebar.favoritesGrid.reload()
        setSidebar(260)
        let center = browser.downloads, profile = window.profileID
        let webView = try need(notes.webView, "no document")
        webView.startDownload(using: URLRequest(url: server.url("/picture"))) { download in
            _ = MainActor.assumeIsolated { center.adopt(download, profileID: profile, pageURL: nil) }
        }
        try await expect("the landscape download") { center.items(for: profile).first?.state == .finished }
        window.sidebar.spaceBar.trayButton.performClick(nil)
        let shelf = try need(window.shelf, "no tray")
        browser.captureFolderOverride = dataDirectory
        shelf.view.captureButton.performClick(nil)
        try await expect("the document screenshot") { self.browser.captures.count == 1 }
        try await windowPair(workspace, "split-with-tray-260", view: "BrowserWindowController") { root.bounds }
        shelf.close(restoringFocus: true)
        try populateStudio(tabs)
        for width in [180.0, 260] {
            setSidebar(width)
            try await windowPair(workspace, "studio-\(Int(width))", view: "BrowserWindowController") { root.bounds }
        }
        window.sidebar.spaceBar.trayButton.performClick(nil)
        try await windowPair(workspace, "studio-tray-260", view: "BrowserWindowController") { root.bounds }
        shelf.close(restoringFocus: true)
        // The same populated workspace, first with a pending fourth pane, then four clipped live cards.
        let itinerary = try await openTabAlone("/form", title: "Form")
        let budget = try await openTabAlone("/page/budget", title: "Page budget")
        try split([notes, chat, itinerary])
        window.select(itinerary)
        window.openSplitView()
        let chooser = try need(window.commandBar, "no add-pane launcher")
        guard chooser.addingPane != nil else { throw Unavailable("no pending fourth pane") }
        try await windowPair(workspace, "studio-add-fourth-260", view: "BrowserWindowController") { root.bounds }
        chooser.setQuery("Page budget")
        chooser.activateSelection()
        guard window.shownSplit?.members == [notes, chat, itinerary, budget].map(\.nodeID) else { throw Unavailable("fourth pane was not added") }
        try await windowPair(workspace, "studio-four-panes-260", view: "BrowserWindowController") { root.bounds }
        // Tucked, nothing but the cards' own bars is left: no window buttons and no strip. Include the entire window
        // so the gutter, the top and the lack of a duplicate title show together.
        window.sidebarItem.isCollapsed = true
        try await expect("the tucked cards to settle") {
            self.root.layoutSubtreeIfNeeded()
            let grid = self.window.pageArea.grid
            // A split keeps Arc's 10 pt margins with the sidebar hidden.
            return abs(grid.convert(grid.bounds, to: self.root).minX - 10) < 1
        }
        try await windowPair(workspace, "studio-four-panes-tucked", view: "BrowserWindowController") { root.bounds }
        try split([notes, chat]); window.select(notes)
        try await windowPair(workspace, "studio-two-panes-tucked", view: "BrowserWindowController") { root.bounds }
        window.sidebarItem.isCollapsed = false
        try finish(workspace, in: directory)
        setSidebar(180)
        await pair("3-panes-focus-middle", members: Array(tabs.prefix(3)), focus: tabs[1], panes: 3)
        await pair("4-panes-focus-top-right", members: tabs, focus: tabs[1], panes: 4)

        await attempt(sheet, "too-narrow-notice") {
            let nsWindow = try need(window.window, "no window")
            try split(Array(tabs.prefix(2)))
            window.select(tabs[2])
            nsWindow.maxSize = NSSize(width: 800, height: 2000)
            nsWindow.setFrame(NSRect(x: 0, y: 0, width: 760, height: 700), display: false)
            defer {
                nsWindow.maxSize = NSSize(width: 10_000, height: 10_000)
                setWindow(1280, 820)
            }
            window.select(tabs[0])
            root.layoutSubtreeIfNeeded()
            root.layoutSubtreeIfNeeded()
            guard window.isSplitTooNarrow, window.sidebar.noticeView.text != nil else { throw Unavailable("the window did not say it is too narrow") }
            try await windowPair(sheet, "too-narrow-notice", view: "NoticeView (crop)") { around(window.sidebar.noticeView) }
        }
        window.sidebar.noticeView.hide()

        await attempt(sheet, "hidden-sidebar-one-page") {
            try split(nil)
            window.select(tabs[0])
            window.sidebarItem.isCollapsed = true
            try await expect("the sidebar to hide") { self.window.sidebarItem.isCollapsed }
            _ = await poll(2) { false }
            root.layoutSubtreeIfNeeded()
            guard window.peek.edge.superview != nil, !window.peek.edge.isHidden else { throw Unavailable("the hidden sidebar's edge did not listen") }
            try await windowPair(sheet, "hidden-sidebar-one-page", view: "page alone (page area crop)") { around(page) }
        }
        await attempt(sheet, "hidden-sidebar-split-2") {
            try split(Array(tabs.prefix(2)))
            window.select(tabs[1])
            window.select(tabs[0])
            root.layoutSubtreeIfNeeded()
            guard window.sidebarItem.isCollapsed, window.pageArea.panes.count == 2 else { throw Unavailable("the split did not show with the sidebar hidden") }
            try await windowPair(sheet, "hidden-sidebar-split-2", view: "split (page area crop)") { around(page) }
        }
        window.sidebarItem.isCollapsed = false
        _ = await poll(2) { false }
        try finish(sheet, in: directory)
    }

    // MARK: 09 Launcher

    func test09Launcher() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "09-launcher", onePerFile: true)
        let lib = try populate()
        setSidebar(260)
        try await selectAndLoad(lib.fieldNotes)
        let view = "CommandBarView over the window (WindowSnapshot)"
        for (width, height) in [(1280.0, 820.0), (760, 460)] {
            setWindow(width, height)
            let size = "\(Int(width))"
            if window.commandBar?.isOpen != true { window.showCommandBar(nil) }
            let bar = try need(window.commandBar, "no launcher")
            await attempt(sheet, "empty-\(size)") {
                bar.setQuery("")
                try await windowPair(sheet, "empty-\(size)", view: view) { self.root.bounds }
            }
            await attempt(sheet, "re-second-chosen-\(size)") {
                bar.setQuery("re")
                guard bar.rows.count >= 2 else { throw Unavailable("“re” lists fewer than two rows") }
                bar.moveSelection(by: 1 - (bar.selectedIndex ?? -1))
                guard bar.selectedIndex == 1 else { throw Unavailable("the second row is not chosen") }
                try await windowPair(sheet, "re-second-chosen-\(size)", view: view) { self.root.bounds }
            }
            await attempt(sheet, "no-match-\(size)") {
                bar.setQuery("zzzzqq")
                try await windowPair(sheet, "no-match-\(size)", view: view) { self.root.bounds }
            }
            await attempt(sheet, "open-address-\(size)") {
                bar.setQuery("example.com/path")
                try await windowPair(sheet, "open-address-\(size)", view: view) { self.root.bounds }
            }
            await attempt(sheet, "blocked-port-notice-\(size)") {
                bar.setQuery("localhost:22")
                guard bar.selectedEntry?.title == "Open address" else { throw Unavailable("the typed address is not the chosen row") }
                bar.activateSelection()
                guard bar.isOpen, bar.overlay.noticeText != nil else { throw Unavailable("the launcher did not show its notice") }
                try await windowPair(sheet, "blocked-port-notice-\(size)", view: view) { self.root.bounds }
            }
        }
        window.commandBar?.close(restoringFocus: false)

        // The list at its fullest: tabs last active at different moments in three spaces, a closed tab
        // to reopen, and a visited site with a tab open on it.
        let work = SpaceID(), studio = SpaceID(), tides = NodeID(), closed = NodeID()
        try browser.tryPerform([.createSpace(id: work, profileID: window.profileID, name: "Work"),
                                .createSpace(id: studio, profileID: window.profileID, name: "Studio")])
        for (title, location) in [("Standup notes", Location(.temporary(work))), ("Trip budget", Location(.kept(window.profileID)))] {
            try browser.tryPerform([.openTab(url: URL(string: "https://docs.example/\(slug(title))")!, title: title, at: location)])
        }
        try browser.tryPerform([.openTab(id: tides, url: URL(string: "https://tides.example/stations/9415020")!,
                                         title: "Tide tables – Point Reyes", at: Location(.temporary(window.spaceID)))])
        try browser.tryPerform([.openTab(id: closed, url: URL(string: "https://weather.example/forecast")!, title: "Forecast",
                                         at: Location(.temporary(window.spaceID)))])
        try browser.tryPerform([.closeTab(closed)])
        try browser.store.recordSiteVisit(to: URL(string: "https://tides.example/stations/9415020")!, typed: true, in: window.profileID)
        for (width, height) in [(1280.0, 820.0), (760, 460)] {
            setWindow(width, height)
            let size = "\(Int(width))"
            if window.commandBar?.isOpen != true { window.showCommandBar(nil) }
            let bar = try need(window.commandBar, "no launcher")
            /// Types into the launcher's field as a person does, so a visited site completes.
            func type(_ text: String) throws {
                let editor = try need(bar.overlay.field.currentEditor() as? NSTextView, "the launcher's field is not being edited")
                editor.selectAll(nil)
                editor.insertText(text, replacementRange: editor.selectedRange())
            }
            await attempt(sheet, "empty-three-spaces-\(size)") {
                bar.setQuery("")
                guard bar.rows.count >= 3, bar.rows.allSatisfy(\.isRecent) else {
                    throw Unavailable("the empty list is not the recent tabs: \(bar.rows.map(\.rowTitle))")
                }
                try await windowPair(sheet, "empty-three-spaces-\(size)", view: view) { self.root.bounds }
            }
            await attempt(sheet, "empty-second-chosen-\(size)") {
                bar.setQuery("")
                bar.moveSelection(by: 2)
                guard bar.selectedIndex == 1 else { throw Unavailable("the second recent tab is not chosen") }
                try await windowPair(sheet, "empty-second-chosen-\(size)", view: view) { self.root.bounds }
            }
            await attempt(sheet, "typed-five-\(size)") {
                bar.setQuery("st")
                guard bar.rows.count == 5 else { throw Unavailable("“st” lists \(bar.rows.count) rows, not five") }
                try await windowPair(sheet, "typed-five-\(size)", view: view) { self.root.bounds }
            }
            await attempt(sheet, "typed-site-tab-top-\(size)") {
                bar.setQuery("")
                try type("tid")
                guard bar.rows.first?.target == .node(tides), bar.rows.dropFirst().first?.kind == .visitedSite else {
                    throw Unavailable("the open tab on the visited site is not the top hit: \(bar.rows.map(\.rowTitle))")
                }
                try await windowPair(sheet, "typed-site-tab-top-\(size)", view: view) { self.root.bounds }
            }
        }
        window.commandBar?.close(restoringFocus: false)
        // With nothing to list and nothing typed the card is its field alone: a profile with no items.
        _ = window.createProfile()
        for (width, height) in [(1280.0, 820.0), (760, 460)] {
            let state = "field-alone-empty-profile-\(Int(width))"
            await attempt(sheet, state) {
                setWindow(width, height)
                if window.commandBar?.isOpen != true { window.showCommandBar(nil) }
                let bar = try need(window.commandBar, "no launcher")
                bar.setQuery("")
                guard bar.rows.isEmpty, bar.overlay.messageText == nil else {
                    throw Unavailable("the new profile lists \(bar.rows.count) rows")
                }
                try await windowPair(sheet, state, view: view) { self.root.bounds }
            }
        }
        window.commandBar?.close(restoringFocus: false)
        setWindow(1280, 820)
        try finish(sheet, in: directory)
    }

    // MARK: 10 Downloads

    func test10Downloads() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "10-downloads")
        setWindow(1280, 820)
        let downloads = browser.downloads
        let view = "LibraryView (crop)"

        /// Media or Downloads in one state. The Library is as wide whatever the sidebar's own width, so one picture
        /// shows it. `selectRow` chooses a file of the first day in place of the one the app chose.
        func panel(_ state: String, _ section: LibrarySection = .downloads, selectRow: Int? = nil,
                   before: () throws -> Void = {}) async {
            await attempt(sheet, state) {
                let shelf = window.library
                shelf.show(section)
                guard shelf.isOpen, shelf.section == section else { throw Unavailable("the Library did not open") }
                defer { shelf.close(restoringFocus: false) }
                shelf.reload()
                try await windowPair(sheet, state, view: view, before: {
                    try before()
                    if let selectRow { shelf.select(IndexPath(item: selectRow, section: 0)) }
                    self.root.layoutSubtreeIfNeeded()
                }, waitForFiles: true) { around(shelf.view) }
            }
        }
        /// The recent files at all three sidebar widths, as the pointer's rest on the File Library button shows them.
        func recent(_ state: String) async {
            for width in [260.0, 180, 320] {
                let name = "\(state)-\(Int(width))"
                await attempt(sheet, name) {
                    setSidebar(width)
                    let list = window.recentFilesList
                    list.show()
                    guard list.isOpen else { throw Unavailable("the recent files did not show") }
                    defer { list.hide() }
                    try await windowPair(sheet, name, view: "RecentFilesView (crop)", before: {
                        list.reload()
                        self.root.layoutSubtreeIfNeeded()
                    }) { around(list.view) }
                }
            }
        }
        func item(_ name: String) -> DownloadCenter.Item? { downloads.items(for: window.profileID).first { $0.filename == name } }
        func download(_ name: String, mode: String = "ok", from tab: BrowserTab) {
            tab.load(server.url("/file?name=\(name)&mode=\(mode)"))
        }
        /// A new profile, so the panel lists only what the next state adds.
        func freshProfile() async throws -> BrowserTab {
            _ = try need(window.createProfile(), "no new profile")
            return try await openTab("/page/downloads", title: "Page downloads")
        }

        var host = try await openTab("/page/downloads", title: "Page downloads")
        await panel("empty")
        await panel("media-empty", .media)
        await recent("recent-empty")
        await attempt(sheet, "one-finished") {
            download("field-notes.pdf", from: host)
            try await expect("the download") { item("field-notes.pdf")?.state == .finished }
        }
        await panel("one-finished")
        await panel("no-matching", before: {
            let shelf = try need(self.window.shelf, "no panel")
            shelf.view.search.stringValue = "quarterly"
            shelf.reload()
        })
        await attempt(sheet, "moved-or-deleted") {
            let file = try need(item("field-notes.pdf")?.destination, "no file")
            try FileManager.default.removeItem(at: file)
        }
        await panel("moved-or-deleted")

        host = try await freshProfile()
        var running: DownloadCenter.Item?
        await attempt(sheet, "in-progress-40") {
            download("draft-report.pdf", mode: "slow", from: host)
            try await expect("the held download") {
                self.server.isHolding("draft-report.pdf") && item("draft-report.pdf")?.state == .inProgress
            }
            running = item("draft-report.pdf")
        }
        if let running {
            await panel("in-progress-40", before: {
                running.core.progress = 0.4
                self.window.shelf?.refresh(running)
            })
            downloads.cancel(running)
            await panel("cancelled")
        } else {
            for name in ["in-progress-40", "cancelled"] { sheet.miss(name, "the held download did not start") }
        }
        server.release("draft-report.pdf")

        host = try await freshProfile()
        await attempt(sheet, "failed") {
            download("budget.xlsx", mode: "broken", from: host)
            try await expect("the failure") {
                if case .failed = item("budget.xlsx")?.state { return true }
                return false
            }
        }
        await panel("failed")

        _ = try await freshProfile()
        await attempt(sheet, "capture") {
            let file = dataDirectory.appending(path: "Field notes.png")
            let data = try await WindowSnapshot.png(of: window)
            window.window?.appearance = nil
            try data.write(to: file)
            browser.captures.append(PageCapture(profileID: window.profileID, file: file, savedAt: Date()))
        }
        await panel("media-capture", .media)

        host = try await freshProfile()
        let names = ["agenda.pdf", "budget-2026.xlsx", "field-notes.pdf", "map-tiles.zip", "meeting-notes.txt", "photo-set.zip", "team-calendar.ics"]
        await attempt(sheet, "full-list-7") {
            for name in names {
                download(name, from: host)
                try await expect("the download of \(name)") { item(name)?.state == .finished }
            }
        }
        // The older screenshot is Media's alone.
        let screenshot = dataDirectory.appending(path: "Project notes.png")
        try await WindowSnapshot.png(of: window).write(to: screenshot)
        browser.captures.append(PageCapture(profileID: window.profileID, file: screenshot, savedAt: .distantPast))
        XCTAssertEqual(downloads.items(for: window.profileID).count, 7)
        await panel("seven-downloads")
        await panel("media-beside-seven-downloads", .media)
        await recent("recent-mixed")
        await panel("selected-row", selectRow: 1)
        // The search pill holding a query, and the date pill once it filters.
        await panel("search-and-today", before: {
            let shelf = try need(self.window.shelf, "no panel")
            shelf.view.search.stringValue = "notes"
            shelf.view.dateFilter.selectItem(withTitle: "Today")
            shelf.reload()
        })
        // A screenshot macOS saved joins Media, newest first.
        await attempt(sheet, "macos-screenshot") {
            let file = dataDirectory.appending(path: "Screenshot 2026-12-07 at 5.22.19 PM.png")
            try await WindowSnapshot.png(of: window).write(to: file)
            browser.screenshots.append(Screenshot(file: file, takenAt: Date()))
        }
        await panel("media-macos-screenshot", .media)
        await panel("media-selected", .media, selectRow: 0)
        await recent("recent-macos-screenshot")
        try finish(sheet, in: directory)
    }

    // MARK: 11 Customize

    func test11Customize() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "11-customize")
        window.customizeSpace(nil)
        let panel = try XCTUnwrap(window.customization)
        let host = hostWindow(panel)
        defer { host.contentViewController = nil }
        let view = try XCTUnwrap(host.contentView)
        try viewPair(sheet, "default", view: view)
        await attempt(sheet, "compact-custom-accent") {
            panel.compactCheckbox.performClick(nil)
            panel.accentWell.color = NSColor(srgbRed: 0.82, green: 0.33, blue: 0.55, alpha: 1)
            panel.accentWellChanged()
            guard browser.state.sidebar.isCompact == true else { throw Unavailable("compact did not turn on") }
            try viewPair(sheet, "compact-custom-accent", view: view)
        }
        await attempt(sheet, "emoji-icon") {
            panel.emojiField.stringValue = "🌙"
            panel.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: panel.emojiField))
            guard browser.state.spaces[window.spaceID]?.icon == "🌙" else { throw Unavailable("the emoji was not taken") }
            try viewPair(sheet, "emoji-icon", view: view)
        }
        window.customization = nil
        // The sidebar look editor, Neutral and then Tinted Glass at the accepted hue and strength.
        window.presentSidebarLook()
        let look = try XCTUnwrap(window.sidebarLook)
        for state in ["sidebar-look-neutral", "sidebar-look-tinted"] {
            if state == "sidebar-look-tinted" { look.tintedButton.performClick(nil) }
            XCTAssertEqual(look.tintedButton.state, state == "sidebar-look-tinted" ? .on : .off)
            XCTAssertEqual(look.strengthSlider.isHiddenOrHasHiddenAncestor, state == "sidebar-look-neutral")
            let lookHost = hostWindow(look)
            lookHost.setContentSize(look.preferredContentSize)
            try viewPair(sheet, state, view: try XCTUnwrap(lookHost.contentView))
            lookHost.contentViewController = nil
        }
        browser.setSidebarGlass(.neutral, in: window)
        window.sidebarLook = nil
        try finish(sheet, in: directory)
    }

    // MARK: 12 Web app sheet

    func test12WebAppSheet() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "12-webapp-sheet")
        _ = try await openTab("/page/tracker", title: "Page tracker")
        window.newWebApp(nil)
        let controller = try XCTUnwrap(window.webAppSheet)
        let host = hostWindow(controller)
        defer { host.contentViewController = nil }
        let view = try XCTUnwrap(host.contentView)
        await attempt(sheet, "filled-valid") {
            controller.urlField.stringValue = server.url("/page/tracker").absoluteString
            controller.nameField.stringValue = "Tracker"
            guard controller.validate() else { throw Unavailable("the address was refused") }
            try viewPair(sheet, "filled-valid", view: view)
        }
        await attempt(sheet, "invalid-error") {
            controller.urlField.stringValue = "not a url with spaces"
            guard !controller.validate() else { throw Unavailable("the address was accepted") }
            try viewPair(sheet, "invalid-error", view: view)
        }
        window.webAppSheet = nil
        try finish(sheet, in: directory)
    }

    // MARK: 13 Extensions

    static let extensionFixtures = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../Packages/LoonExtensions/Tests/LoonExtensionsTests/Fixtures", directoryHint: .isDirectory)
        .standardizedFileURL

    func test13Extensions() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "13-extensions")
        let settings = ExtensionsSettingsController.show(for: browser, profile: window.profileID)
        defer { settings.window?.close() }
        let view = try XCTUnwrap(settings.window?.contentView)
        func fixture(_ name: String) -> URL { Self.extensionFixtures.appending(path: name, directoryHint: .isDirectory) }
        func select(_ id: ExtensionID) async throws {
            settings.select(profile: window.profileID)
            settings.open(id)
            await settings.refreshTask?.value
        }
        await attempt(sheet, "empty") {
            settings.reload()
            await settings.refreshTask?.value
            try viewPair(sheet, "empty", view: view)
        }
        var messenger: ExtensionID?
        await attempt(sheet, "review-before-turning-on") {
            let id = try need(await settings.installPackage(at: fixture("messenger")), "the extension was not added: \(settings.lastError ?? "")")
            messenger = id
            guard settings.reviewingID == id else { throw Unavailable("no review") }
            try viewPair(sheet, "review-before-turning-on", view: view)
        }
        await attempt(sheet, "list-selected-detail") {
            let id = try need(messenger, "no extension")
            if settings.reviewingID == id { await settings.approveReview() }
            settings.reload()
            await settings.refreshTask?.value
            try await select(id)
            try viewPair(sheet, "list-selected-detail", view: view)
        }
        await attempt(sheet, "startup-error") {
            let id = try need(await settings.installPackage(at: fixture("broken-worker")), "the extension was not added")
            await settings.approveReview()
            let host = try need(window.context.profile.extensions, "no extension host")
            guard host.installedExtension(id)?.loadError != nil else { throw Unavailable("no startup error was reported") }
            try await select(id)
            try viewPair(sheet, "startup-error", view: view)
        }
        await attempt(sheet, "list") {
            settings.showList()
            let host = try need(window.context.profile.extensions, "no extension host")
            guard settings.rows.count == host.installedExtensions.count else { throw Unavailable("the list is short") }
            try viewPair(sheet, "list", view: view)
        }
        try finish(sheet, in: directory)
    }

    // MARK: 14 Library

    /// The Library's rail with each section chosen, in the whole window and in a short one, then Archived Tabs with 0, 5
    /// and 500 archived tabs and its search, no-match, stale and deleted-space states.
    func test14Library() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "14-library")
        setWindow(1280, 820)
        let view = "LibraryView (crop)"
        let profile = window.profileID
        let work = SpaceID()
        try browser.tryPerform([.renameSpace(window.spaceID, name: "Studio"),
                                .createSpace(id: work, profileID: profile, name: "Work"), .selectSpace(window.spaceID)])
        let home = window.spaceID

        func panel(_ state: String, before: @escaping () throws -> Void = {}) async {
            await attempt(sheet, state) {
                if window.shelf?.isOpen != true || window.shelf?.section != .archived { window.showLibrary(nil) }
                let shelf = try need(window.shelf, "no Library")
                guard shelf.isOpen else { throw Unavailable("the Library did not open") }
                try before()
                try await windowPair(sheet, state, view: view, before: { self.root.layoutSubtreeIfNeeded() }) {
                    around(shelf.view)
                }
            }
        }
        /// Archived tabs closed at known times, written through the store as the browser closes tabs, then the
        /// browser opened again on that library.
        func seed(_ pages: [(title: String, site: String, at: Date, space: SpaceID)]) throws {
            window.shelf?.close(restoringFocus: false)
            profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
            browser.shutDown()
            var clock = Date()
            let store = try LoonStore(url: dataDirectory.appending(path: StorageNames.database), clock: { clock })
            for start in stride(from: 0, to: pages.count, by: 50) {
                var commands: [Command] = []
                for page in pages[start..<min(start + 50, pages.count)] {
                    clock = page.at
                    let id = NodeID()
                    commands = [.openTab(id: id, url: URL(string: "https://\(page.site)/")!, title: page.title,
                                         at: Location(.temporary(page.space))), .closeTab(id)]
                    try store.perform(commands)
                }
            }
            store.close()
            try openBrowser()
            window = browser.openWindow(space: home)
            setWindow(1280, 820)
        }
        let calendar = Calendar.autoupdatingCurrent, now = Date(), today = calendar.startOfDay(for: now)
        func ago(days: Int, hours: Double) -> Date {
            days == 0 ? max(today, now.addingTimeInterval(-hours * 3600))
                : calendar.date(byAdding: .day, value: -days, to: today)!.addingTimeInterval(12 * 3600 - hours * 600)
        }

        await panel("archive-0")
        await attempt(sheet, "seed-5") {
            try seed([("Campsite map", "parks.example", ago(days: 3, hours: 2), work),
                      ("Ferry schedule", "ferry.example", ago(days: 1, hours: 4), home),
                      ("Gear checklist with a title long enough to need truncating", "docs.example", ago(days: 1, hours: 1), work),
                      ("Trail conditions", "maps.example", ago(days: 0, hours: 2), home),
                      ("Birding hotspots", "fieldguide.example", ago(days: 0, hours: 0.2), home)])
        }
        await panel("archive-5")
        await panel("archive-5-second-selected", before: { self.window.shelf?.view.archive.moveSelection(by: 1) })
        await attempt(sheet, "seed-files") {
            let host = try await openTab("/page/downloads", title: "Page downloads")
            let files = ["/file?name=field-notes.pdf", "/picture", "/file?name=map-tiles.zip"]
            for (index, path) in files.enumerated() {
                host.load(server.url(path))
                try await expect("the download of \(path)") {
                    let items = self.browser.downloads.items(for: self.window.profileID)
                    return items.count == index + 1 && items.allSatisfy { $0.state == .finished }
                }
            }
            for (name, days) in [("Field notes.png", 0), ("Ferry timetable.png", 1), ("Trail map.png", 1)] {
                let file = dataDirectory.appending(path: name)
                try await WindowSnapshot.png(of: window).write(to: file)
                browser.captures.append(PageCapture(profileID: profile, file: file, savedAt: ago(days: days, hours: 1)))
            }
            window.window?.appearance = nil
        }
        /// The whole window, so the page beside the Library shows too.
        func whole(_ state: String, _ section: LibrarySection) async {
            await attempt(sheet, state) {
                window.library.show(section)
                try await windowPair(sheet, state, view: "BrowserWindowController", before: { self.root.layoutSubtreeIfNeeded() },
                                     waitForFiles: section.isFiles) { root.bounds }
            }
        }
        for section in LibrarySection.allCases { await whole("window-\(section)", section) }
        setWindow(1000, 400)
        await whole("short-window", .media)
        setWindow(1280, 820)
        await panel("archive-5-search", before: {
            let shelf = try self.need(self.window.shelf, "no Library")
            shelf.view.archive.search.stringValue = "ferry"
            shelf.reload()
        })
        await panel("archive-5-no-match", before: {
            let shelf = try self.need(self.window.shelf, "no Library")
            shelf.view.archive.search.stringValue = "quarterly report"
            shelf.reload()
        })
        await panel("archive-5-stale", before: {
            let shelf = try self.need(self.window.shelf, "no Library")
            shelf.view.archive.search.stringValue = ""
            shelf.reload()
            let tab = try self.need(shelf.view.archive.tabs.first { $0.title == "Ferry schedule" }, "no Ferry schedule")
            try self.browser.tryPerform([.deleteArchived([tab.id])], refresh: false)
            _ = shelf.restore(tab)
        })
        await panel("archive-5-stale-long-title", before: {
            let shelf = try self.need(self.window.shelf, "no Library")
            let tab = try self.need(shelf.view.archive.tabs.first { $0.title.hasPrefix("Gear checklist") }, "no Gear checklist")
            try self.browser.tryPerform([.deleteArchived([tab.id])], refresh: false)
            _ = shelf.restore(tab)
        })
        await panel("archive-5-message-cleared", before: { self.window.shelf?.view.archive.moveSelection(by: 1) })
        await panel("archive-5-space-deleted", before: {
            self.window.shelf?.close(restoringFocus: false)
            try self.browser.tryPerform([.deleteSpace(work)])
            self.window.showLibrary(nil)
        })
        await attempt(sheet, "seed-500") {
            let sites = ["parks.example", "ferry.example", "docs.example", "maps.example", "fieldguide.example", "news.example"]
            let spaces = [home, self.window.spaceID]
            try self.browser.tryPerform([.deleteArchived(self.browser.state.archiveEntries(in: self.window.profileID).map(\.id))])
            try seed((0..<500).map { index in
                (title: "Archived page \(500 - index)", site: sites[index % sites.count],
                 at: ago(days: index / 40, hours: Double(40 - index % 40) / 4), space: spaces[index % spaces.count])
            })
        }
        await panel("archive-500")
        await panel("archive-500-scrolled", before: {
            let archive = try self.need(self.window.shelf?.view.archive, "no Library")
            archive.select(row: archive.rows.count - 1, scroll: true)
        })
        try finish(sheet, in: directory)
    }

    // MARK: 15 Arc import

    func test15ArcImport() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "15-arc-import")
        let export = dataDirectory.appending(path: "Arc Data Export.md")
        try Data("""
            # Personal
            ## Favorites
            - \(server.url("/page/field-notes"))
            - [Reading list](\(server.url("/page/reading-list")))
            - mailto:someone@example.test
            ## Projects
            A note that is not a link.
            - <\(server.url("/page/roadmap"))>

            """.utf8).write(to: export)
        var preview: ArcImportController.Preview?
        ArcImportController.chooseFileOverride = { export }
        ArcImportController.previewHandler = { asked in
            preview = asked
            return false
        }
        defer {
            ArcImportController.chooseFileOverride = nil
            ArcImportController.previewHandler = nil
        }
        try performMenu("File", "Import Arc Export File…")
        await attempt(sheet, "preview-alert") {
            let alert = ArcImportController.alert(for: try need(preview, "no preview was asked"))
            alert.layout()
            try viewPair(sheet, "preview-alert", view: try need(alert.window.contentView, "no alert view"))
        }
        try finish(sheet, in: directory)
    }

    // MARK: 16 Library error

    func test16LibraryError() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "16-library-error")
        let problem = LibraryOpenProblem(CoreError.database(code: 11, message: "database disk image is malformed"))
        let view = LibraryErrorView(message: problem.message(backup: nil, runningCopy: false),
                                    location: "~/Library/Application Support/Loon", actions: problem.actions(backup: nil, runningCopy: false))
        let host = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: [.titled, .closable],
                            backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.contentView = view
        await attempt(sheet, "damaged-library") { try viewPair(sheet, "damaged-library", view: view) }
        host.contentView = nil
        try finish(sheet, in: directory)
    }

    // MARK: 17 Web app window

    func test17WebAppWindow() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "17-webapp-window")
        let id = NodeID()
        try browser.tryPerform([.addWebApp(id: id, url: server.url("/page/tracker"), title: "Tracker", displayMode: .window,
                                           at: Location(.kept(window.profileID)))])
        let appWindow = try XCTUnwrap(browser.openAppWindow(id))
        defer { appWindow.window?.close() }
        await attempt(sheet, "tracker") {
            let page = try need(appWindow.tab, "no page")
            try await settled(page)
            guard appWindow.window?.isVisible == false else { throw Unavailable("the app window became visible") }
            try viewPair(sheet, "tracker", view: try need(appWindow.window?.contentView, "no content view"),
                         note: "page pixels are not composited: the web page is only what the view cache draws")
        }
        try finish(sheet, in: directory)
    }

    // MARK: 18 Notices

    func test18Notices() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "18-notices")
        setWindow(1280, 820)
        let sidebar = window.sidebar
        let notice = sidebar.noticeView
        let notices: [(String, NoticeView.Style, Bool, String, [String])] = [
            ("error", .error, false, "Names can’t be empty. Nothing changed.", []),
            ("refusal", .refusal, false, "A folder can’t go inside itself.", []),
            ("info", .info, false, "“Field notes” moved to Work.", []),
            ("hint", .info, true, "Moves to “Work” and reloads there.", []),
            ("arc-offer", .info, false, ArcImportController.offerText, ["Bring Over", "Not Now"]),
            ("arc-summary", .info, false, "Brought over 1 profile, 3 spaces, 2 favorites, 4 tabs and 1 folder, and 1 archived tab from Arc. "
                + "Skipped 1 easel.", ["Undo", ArcMoveCheckIn.buttonTitle]),
            ("arc-summary-extensions", .info, false, "Brought over 1 profile, 3 spaces, 2 favorites, 4 tabs and 1 folder, and 1 archived tab "
                + "from Arc. Skipped 1 easel. 4 extensions found.",
             ["Undo", "Review…", ArcMoveCheckIn.buttonTitle]),
            ("arc-move-reminder", .info, false, ArcMoveCheckIn.reminderText, ["Yes", "No"]),
            ("arc-summary-sign-ins", .info, false, "Brought over 1 profile, 3 spaces, 2 favorites, 4 tabs and 1 folder, and 1 archived tab "
                + "from Arc. " + (ArcImportController.signInSummary(.imported(
                    added: ["github.com": 9, "notion.so": 7, "figma.com": 5, "linear.app": 1, "slack.com": 1, "zoom.us": 1,
                            "dropbox.com": 1, "stripe.com": 1, "vercel.com": 1, "x.com": 1, "reddit.com": 1, "apple.com": 1],
                    alreadyInLoon: 0, leftOut: 0, leftInArc: 6)) ?? ""), ["Undo", ArcMoveCheckIn.buttonTitle]),
            ("arc-summary-sign-ins-denied", .info, false, "Brought over 1 profile, 3 spaces, 2 favorites, 4 tabs and 1 folder, and 1 archived "
                + "tab from Arc. Sign-ins stayed in Arc, because macOS didn’t give Loon Arc’s key.", ["Undo", ArcMoveCheckIn.buttonTitle]),
        ]
        for width in [260.0, 180] {
            for (name, style, isHint, text, actions) in notices {
                let state = "\(name)-\(Int(width))"
                await attempt(sheet, state) {
                    setSidebar(width)
                    if isHint {
                        notice.showHint(text, style: style)
                    } else {
                        let buttons = actions.map { NoticeView.Action(title: $0) {} }
                        if buttons.count > 1 {
                            notice.show(text, style: style, duration: 600, choices: buttons)
                        } else {
                            sidebar.showNotice(text, style: style, duration: 600, action: buttons.first)
                        }
                    }
                    defer { notice.hide() }
                    for _ in 0..<3 { root.layoutSubtreeIfNeeded() }
                    try await windowPair(sheet, state, view: "NoticeView (crop)", before: {
                        for _ in 0..<3 { self.root.layoutSubtreeIfNeeded() }
                    }) { around(notice) }
                }
            }
        }
        try finish(sheet, in: directory)
    }

    // MARK: 19 Short names

    /// Short names from the approved sidebar plan (piece 5) once they have filled in: sidebar rows for a search, a
    /// site's front page, a page that names its site and two rows that read alike, none showing its site, then File Library rows for
    /// tidied and generic file names. Invented titles and addresses; the kept tabs stay unloaded.
    func test19ShortNames() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "19-short-names")
        setWindow(1280, 820)
        let pages: [(String, String)] = [
            ("lofi beats - YouTube", "https://www.youtube.com/results?search_query=lofi+beats"),
            ("GitHub · Build software better, together", "https://github.com/"),
            ("(3) Inbox - Example Mail", "https://mail.example.com/inbox"),
            ("Inbox", "https://work.example.org/inbox"),
            ("Loon - Wikipedia", "https://en.wikipedia.org/wiki/Loon"),
            ("Week 3 Reflection: Discussion Topic | CHEM 210 | Course Site", "https://learn.example.edu/courses/210/topics/3"),
            ("Quarterly plan", "https://plans.example.com/q4"),
        ]
        var ids: [NodeID] = []
        for (title, address) in pages {
            let id = NodeID()
            try browser.tryPerform([.openTab(id: id, url: URL(string: address)!, title: title, at: Location(.kept(window.profileID)))])
            ids.append(id)
        }
        let outline = window.sidebar.outlineView
        func cell(_ id: NodeID) -> NodeCellView? {
            let row = window.sidebar.row(of: id)
            return row < 0 ? nil : outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? NodeCellView
        }
        func rows() throws -> NSRect {
            var rect = try rowRect(ids[0])
            for id in ids.dropFirst() { rect = rect.union(try rowRect(id)) }
            return rect
        }
        for width in [260.0, 180] {
            let state = "sidebar-\(Int(width))"
            await attempt(sheet, state) {
                setSidebar(width)
                try await expect("short names in the rows") {
                    self.root.layoutSubtreeIfNeeded()
                    return ids.allSatisfy { id in cell(id).map { !$0.awaitsName } ?? false }
                }
                root.layoutSubtreeIfNeeded()
                try await windowPair(sheet, state, view: "NodeCellView rows (crop)") { try rows() }
            }
        }

        let files: [(String, String)] = [
            ("Q3_Report_FINAL_v2 (1).pdf", ""),
            ("document.pdf", "&pdfTitle=Lease%20Agreement%20%E2%80%93%2014%20Elm%20St"),
            ("IMG_4821.jpg", "&photoTaken=2026:12:01%2015:12:00"),
            ("a8f3e1c2-77b0.bin", ""),
            ("team-calendar.ics", ""),
        ]
        let host = try await openTab("/page/downloads", title: "Page downloads")
        for (name, query) in files {
            let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
            host.load(server.url("/file?name=\(encoded)\(query)"))
            try await expect("\(name) to finish", timeout: 60) {
                self.browser.downloads.items(for: self.window.profileID).contains { $0.filename == name && $0.state == .finished }
            }
        }
        let state = "file-library"
        await attempt(sheet, state) {
            let shelf = window.library
            shelf.show(.downloads)
            defer { shelf.close(restoringFocus: false) }
            shelf.reload()
            try await expect("the files' short names", timeout: 30) {
                let names = Set(shelf.downloadRowStates().map(\.name))
                return names.contains("Q3 Report FINAL v2") && names.contains("Lease Agreement – 14 Elm St")
                    && names.contains("team-calendar") && names.contains { $0.hasPrefix("Photo, ") }
            }
            try await windowPair(sheet, state, view: "LibraryView (crop)", before: {
                shelf.view.downloads.deselectAll(nil)
                self.root.layoutSubtreeIfNeeded()
            }) { around(shelf.view) }
        }
        try finish(sheet, in: directory)
    }

    // MARK: 20 Selection plate

    /// The selection plate on every surface that draws it (sidebar rows, a selected favorite, a split row whose pages
    /// share a list, the launcher's chosen result), with Neutral Glass, Tinted Glass at the default look and at teal's
    /// 18 % and 40 %, Reduce Transparency, and Increase Contrast with the high-contrast appearances it gives.
    func test20SelectionPlate() async throws {
        let directory = try galleryDirectory()
        let sheet = GallerySheet(id: "20-selection-plate", onePerFile: true)
        let lib = try populate()
        setWindow(1280, 820)
        setSidebar(260)
        for id in [lib.searchResults, lib.releaseChecklist, lib.weather, lib.favorites[0]] { try await selectAndLoad(id) }
        let sidebar = window.sidebar
        let space = window.spaceID
        let highContrast: [(name: NSAppearance.Name, suffix: String, label: String)] =
            [(.accessibilityHighContrastAqua, "L", "light high contrast"), (.accessibilityHighContrastDarkAqua, "D", "dark high contrast")]
        func setDisplay(reduceTransparency: Bool, increaseContrast: Bool) async throws {
            sidebar.accessibilityDisplayOptions = { (reduceTransparency, increaseContrast) }
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
            try await expect("the sidebar to follow the display options") {
                sidebar.drawsSolidBackground == (reduceTransparency || increaseContrast) && sidebar.chrome.increaseContrast == increaseContrast
            }
            root.layoutSubtreeIfNeeded()
        }
        // The sidebar look's teal thins the plate's wash in Dark at its default 18 % and leaves none at its 40 % maximum.
        let surfaces: [(String, SidebarGlass, RGBAColor, Bool, Bool, [(name: NSAppearance.Name, suffix: String, label: String)]?)] = [
            ("neutral", .neutral, RGBAColor(sidebarHue: 232, alpha: 0.18), false, false, nil),
            ("tinted", .tinted, RGBAColor(sidebarHue: 232, alpha: 0.18), false, false, nil),
            ("teal-18", .tinted, RGBAColor(sidebarHue: 175, alpha: 0.18), false, false, nil),
            ("teal-40", .tinted, RGBAColor(sidebarHue: 175, alpha: 0.40), false, false, nil),
            ("reduce-transparency", .tinted, RGBAColor(sidebarHue: 232, alpha: 0.18), true, false, nil),
            ("increase-contrast", .neutral, RGBAColor(sidebarHue: 232, alpha: 0.18), false, true, highContrast),
        ]
        for (surface, glass, tint, reduce, contrast, looks) in surfaces {
            if glass == .tinted { drawSidebar(with: tint) } else { browser.setSidebarGlass(glass, in: window) }
            try await setDisplay(reduceTransparency: reduce, increaseContrast: contrast)
            let sidebarRect = { sidebar.view.convert(sidebar.view.bounds, to: self.root) }
            await attempt(sheet, "\(surface)-rows") {
                window.select(node: lib.fieldNotes)
                try await windowPair(sheet, "\(surface)-rows", view: "Sidebar (crop)", appearances: looks) { sidebarRect() }
            }
            await attempt(sheet, "\(surface)-row-keyboard") {
                window.select(node: lib.fieldNotes)
                try await windowPair(sheet, "\(surface)-row-keyboard", view: "TabRowView (crop)", appearances: looks,
                                     before: { try self.rowView(lib.fieldNotes).isEmphasized = true },
                                     after: { try? self.rowView(lib.fieldNotes).isEmphasized = false }) { try rowRect(lib.fieldNotes) }
            }
            await attempt(sheet, "\(surface)-favorite") {
                window.select(node: lib.favorites[0])
                try await windowPair(sheet, "\(surface)-favorite", view: "FavoritesGridView (crop)", appearances: looks) {
                    around(sidebar.favoritesGrid)
                }
            }
            await attempt(sheet, "\(surface)-split-row") {
                try browser.tryPerform([.setSplitView(space, SplitView(members: [lib.searchResults, lib.releaseChecklist]))])
                window.select(node: lib.releaseChecklist)
                root.layoutSubtreeIfNeeded()
                try await windowPair(sheet, "\(surface)-split-row", view: "SplitRowCellView (crop)", appearances: looks,
                                     after: { _ = try? self.browser.tryPerform([.setSplitView(space, nil)]) }) {
                    try rowRect(lib.searchResults)
                }
            }
            await attempt(sheet, "\(surface)-launcher") {
                window.select(node: lib.fieldNotes)
                if window.commandBar?.isOpen != true { window.showCommandBar(nil) }
                let bar = try need(window.commandBar, "no launcher")
                bar.setQuery("re")
                guard bar.rows.count >= 2 else { throw Unavailable("“re” lists fewer than two rows") }
                bar.moveSelection(by: 1 - (bar.selectedIndex ?? -1))
                try await windowPair(sheet, "\(surface)-launcher", view: "CommandBarView (crop)", appearances: looks,
                                     after: { self.window.commandBar?.close(restoringFocus: false) }) { around(bar.overlay.card) }
            }
        }
        try await setDisplay(reduceTransparency: false, increaseContrast: false)
        browser.setSidebarGlass(.neutral, in: window)
        try finish(sheet, in: directory)
    }
}

// MARK: - Contact sheets

/// One sheet's cells, laid out as Light and Dark pairs on a grey canvas at their own pixels, split into files
/// no longer than 1568 px on either side, with the manifest's account of where each cell went.
@MainActor
private final class GallerySheet {
    struct Cell {
        var label: String
        var state: String
        var appearance: String
        var view: String
        var image: CGImage
        var scale: CGFloat
        var note: String?
    }

    static let limit = 1568
    static let margin = 12
    static let gap = 12
    static let labelGap = 4

    let id: String
    /// Every cell in its own file, named for its state (full-window cells).
    let onePerFile: Bool
    private(set) var cells: [Cell] = []
    private(set) var missing: [(state: String, reason: String)] = []

    init(id: String, onePerFile: Bool = false) {
        self.id = id
        self.onePerFile = onePerFile
    }

    func add(_ cell: Cell) { cells.append(cell) }
    func miss(_ state: String, _ reason: String) { missing.append((state, reason)) }

    private func font(_ scale: CGFloat) -> NSFont { .monospacedSystemFont(ofSize: 11 * scale, weight: .regular) }

    private func label(_ cell: Cell) -> NSAttributedString {
        NSAttributedString(string: cell.label, attributes: [.font: font(cell.scale), .foregroundColor: NSColor.white])
    }

    private func box(_ cell: Cell) -> (w: Int, h: Int, labelH: Int) {
        let size = label(cell).size()
        let labelH = Int(size.height.rounded(.up))
        return (max(cell.image.width, Int(size.width.rounded(.up))), cell.image.height + Self.labelGap + labelH, labelH)
    }

    struct Placed { var cell: Cell; var x: Int; var y: Int }
    struct Page { var placed: [Placed] = []; var oversize = false }

    private struct Block { var items: [(cell: Cell, dx: Int, dy: Int)]; var w: Int; var h: Int; var oversize: Bool }

    private func blocks() -> [Block] {
        let inner = Self.limit - 2 * Self.margin
        var result: [Block] = []
        func single(_ cell: Cell) -> Block {
            let b = box(cell)
            return Block(items: [(cell, 0, 0)], w: b.w, h: b.h, oversize: b.w > inner || b.h > inner)
        }
        var index = 0
        while index < cells.count {
            var unit = [cells[index]]
            if index + 1 < cells.count, cells[index + 1].state == cells[index].state { unit.append(cells[index + 1]) }
            index += unit.count
            if onePerFile || unit.count == 1 {
                result += unit.map(single)
                continue
            }
            let boxes = unit.map(box)
            let rowW = boxes.map { $0.w }.reduce(0, +) + Self.gap, rowH = boxes.map { $0.h }.max() ?? 0
            let columnW = boxes.map { $0.w }.max() ?? 0, columnH = boxes.map { $0.h }.reduce(0, +) + Self.gap
            if rowW <= inner, rowH <= inner {
                result.append(Block(items: [(unit[0], 0, 0), (unit[1], boxes[0].w + Self.gap, 0)], w: rowW, h: rowH, oversize: false))
            } else if columnW <= inner, columnH <= inner {
                result.append(Block(items: [(unit[0], 0, 0), (unit[1], 0, boxes[0].h + Self.gap)], w: columnW, h: columnH, oversize: false))
            } else {
                result += unit.map(single)
            }
        }
        return result
    }

    func pages() -> [Page] {
        let inner = Self.limit - 2 * Self.margin
        var pages: [Page] = []
        var page = Page()
        var x = 0, y = 0, rowH = 0
        func flush() {
            if !page.placed.isEmpty { pages.append(page) }
            page = Page()
            x = 0; y = 0; rowH = 0
        }
        for block in blocks() {
            if onePerFile || block.oversize {
                flush()
                page.placed = block.items.map { Placed(cell: $0.cell, x: $0.dx, y: $0.dy) }
                page.oversize = block.oversize
                flush()
                continue
            }
            if x > 0, x + block.w > inner {
                x = 0
                y += rowH + Self.gap
                rowH = 0
            }
            if y > 0, y + block.h > inner { flush() }
            page.placed += block.items.map { Placed(cell: $0.cell, x: x + $0.dx, y: y + $0.dy) }
            x += block.w + Self.gap
            rowH = max(rowH, block.h)
        }
        flush()
        return pages
    }

    /// Writes the sheet's files, replacing any this sheet wrote before, and its entries in `manifest.json`.
    func write(to directory: URL, scale: CGFloat) throws {
        let fileManager = FileManager.default
        for name in (try? fileManager.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        where name.hasPrefix(id) && name.hasSuffix(".png") {
            try? fileManager.removeItem(at: directory.appending(path: name))
        }
        let pages = pages()
        var sheets: [[String: Any]] = []
        for (number, page) in pages.enumerated() {
            let file: String
            if onePerFile, let cell = page.placed.first?.cell {
                file = "\(id)-\(cell.state)-\(cell.label.suffix(1)).png"
            } else if pages.count == 1 {
                file = "\(id).png"
            } else {
                file = "\(id)-\(Self.letters(number)).png"
            }
            let (data, rects) = try render(page)
            try data.write(to: directory.appending(path: file))
            let entries: [[String: Any]] = zip(page.placed, rects).map { placed, rect in
                let cell = placed.cell
                var entry: [String: Any] = [
                    "label": cell.label, "state": cell.state, "appearance": cell.appearance, "view": cell.view,
                    "pointSize": [Double(cell.image.width) / Double(cell.scale), Double(cell.image.height) / Double(cell.scale)],
                    "pixelSize": [cell.image.width, cell.image.height],
                    "sheetRect": [rect.x, rect.y, cell.image.width, cell.image.height],
                ]
                var notes: [String] = []
                if let note = cell.note { notes.append(note) }
                if page.oversize { notes.append("larger than \(Self.limit) px at native pixels, so alone in its file") }
                if !notes.isEmpty { entry["note"] = notes.joined(separator: "; ") }
                return entry
            }
            sheets.append(["id": id, "file": file, "cells": entries])
        }
        let missingEntries: [[String: Any]] = missing.map { ["sheet": id, "state": $0.state, "reason": $0.reason] }
        try Self.record(sheets: sheets, missing: missingEntries, id: id, scale: scale, in: directory)
    }

    static func letters(_ number: Int) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz")
        return number < alphabet.count ? String(alphabet[number]) : "\(alphabet[number / alphabet.count - 1])\(alphabet[number % alphabet.count])"
    }

    /// Draws a page: the grey canvas, each cell at its own pixels, and its label in white under it.
    private func render(_ page: Page) throws -> (Data, [(x: Int, y: Int)]) {
        var width = 0, height = 0
        for placed in page.placed {
            let b = box(placed.cell)
            width = max(width, placed.x + b.w)
            height = max(height, placed.y + b.h)
        }
        width += 2 * Self.margin
        height += 2 * Self.margin
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ScreenGalleryTests.Unavailable("no canvas")
        }
        context.setFillColor(CGColor(srgbRed: 128 / 255, green: 128 / 255, blue: 128 / 255, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .none
        var rects: [(x: Int, y: Int)] = []
        let graphics = NSGraphicsContext(cgContext: context, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        for placed in page.placed {
            let image = placed.cell.image
            let left = Self.margin + placed.x, top = Self.margin + placed.y
            context.draw(image, in: CGRect(x: left, y: height - top - image.height, width: image.width, height: image.height))
            let b = box(placed.cell)
            label(placed.cell).draw(at: NSPoint(x: CGFloat(left), y: CGFloat(height - (top + image.height + Self.labelGap + b.labelH))))
            rects.append((left, top))
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ScreenGalleryTests.Unavailable("the sheet did not encode")
        }
        return (data, rects)
    }

    /// Replaces this sheet's entries in the manifest, keeping every other sheet's.
    static func record(sheets: [[String: Any]], missing: [[String: Any]], id: String, scale: CGFloat, in directory: URL) throws {
        let url = directory.appending(path: "manifest.json")
        var manifest = ((try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let keptSheets = (manifest["sheets"] as? [[String: Any]] ?? []).filter { $0["id"] as? String != id }
        let keptMissing = (manifest["missing"] as? [[String: Any]] ?? []).filter { $0["sheet"] as? String != id }
        manifest["sheets"] = (keptSheets + sheets).sorted { ($0["file"] as? String ?? "") < ($1["file"] as? String ?? "") }
        manifest["missing"] = (keptMissing + missing).sorted {
            ($0["sheet"] as? String ?? "", $0["state"] as? String ?? "") < ($1["sheet"] as? String ?? "", $1["state"] as? String ?? "")
        }
        manifest["scale"] = Double(scale)
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
