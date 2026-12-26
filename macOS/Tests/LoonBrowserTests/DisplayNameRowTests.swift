// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonChromium
import LoonCore
import XCTest
@testable import LoonBrowser

/// Short names in the sidebar, the launcher and the File Library, from the approved sidebar plan (piece 5):
/// rows draw at once with today's text and take their short names from a background queue; the original title,
/// address or file name stays in VoiceOver's help or tooltips, search and the library; a name you set always wins;
/// names are worked out once a session and nothing is saved. Hidden window; the kept tabs are unloaded rows with invented titles
/// and addresses, so no page outside the local fixture server is ever requested.
@MainActor
final class DisplayNameRowTests: ShellTestCase {
    private var names: DisplayNames { window.context.displayNames }

    private func row(_ id: NodeID) -> SidebarRowState? { window.sidebar.rowStates().first { $0.id == id } }

    private func cell(_ id: NodeID) throws -> NodeCellView {
        let sidebar = window.sidebar
        return try XCTUnwrap(sidebar.outlineView.view(atColumn: 0, row: sidebar.row(of: id), makeIfNecessary: false) as? NodeCellView)
    }

    /// Every piece of text the row draws.
    private func shownTexts(_ id: NodeID) throws -> [String] {
        try cell(id).subviews.compactMap { $0 as? NSTextField }.filter { !$0.isHidden }.map(\.stringValue)
    }

    private func keep(_ title: String, _ address: String) throws -> NodeID {
        let id = NodeID()
        try browser.tryPerform([.openTab(id: id, url: URL(string: address)!, title: title,
                                         at: Location(.kept(window.profileID)))])
        return id
    }

    private func settle(_ ids: [NodeID]) async throws {
        window.window?.contentView?.layoutSubtreeIfNeeded()
        try await wait("short names in the rows") {
            ids.allSatisfy { id in (try? self.cell(id)).map { !$0.awaitsName } ?? false }
        }
        window.window?.contentView?.layoutSubtreeIfNeeded()
    }

    // The approved sidebar plan's short names, and the request that followed them to drop the site under a name
    // altogether: a row draws its short name and nothing under it.
    func testRowsShowOnlyTheirShortNameAndNoSite() async throws {
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        let search = try keep("doc - Google Search", "https://www.google.com/search?q=doc")
        let home = try keep("GitHub · Build software better, together", "https://github.com/")
        let inbox = try keep("(3) Inbox - Example Mail", "https://mail.example.com/inbox")
        let plain = try keep("Quarterly plan", "https://plans.example.com/q4")
        let workInbox = try keep("Inbox", "https://work.example.org/inbox")
        let ids = [search, home, inbox, plain, workInbox]
        window.window?.contentView?.layoutSubtreeIfNeeded()
        // Today's text first: nothing waits for a name before the row is drawn.
        XCTAssertEqual(row(inbox)?.title, "(3) Inbox - Example Mail")
        try await settle(ids)
        XCTAssertEqual(row(search)?.title, "doc")
        XCTAssertEqual(row(home)?.title, "GitHub")
        XCTAssertEqual(row(inbox)?.title, "Inbox")
        XCTAssertEqual(row(workInbox)?.title, "Inbox")
        XCTAssertEqual(row(plain)?.title, "Quarterly plan")
        // Neither a row whose name left its site out nor two rows that read alike show their site.
        XCTAssertEqual(try shownTexts(inbox), ["Inbox"])
        XCTAssertEqual(try shownTexts(workInbox), ["Inbox"])
        XCTAssertEqual(Set(ids.compactMap { row($0)?.height }), [Theme.rowHeight], "every row stands as tall as any other")
        // The icon shows the site; VoiceOver hears the site a short name left out instead.
        XCTAssertEqual(row(inbox)?.accessibilityLabel?.hasPrefix("Inbox, mail.example.com"), true)
        XCTAssertEqual(row(workInbox)?.accessibilityLabel?.contains("work.example.org"), false)
        // The original title and address stay in VoiceOver's help, the store and launcher search.
        XCTAssertEqual(try cell(inbox).accessibilityHelp(), "(3) Inbox - Example Mail\nhttps://mail.example.com/inbox")
        XCTAssertEqual(browser.state.nodes[inbox]?.title, "(3) Inbox - Example Mail")
        XCTAssertEqual(browser.state.nodes[inbox]?.url, URL(string: "https://mail.example.com/inbox"))
        window.showCommandBar(nil)
        let bar = try XCTUnwrap(window.commandBar)
        bar.setQuery("Example Mail")
        XCTAssertEqual(bar.results.map(\.target), [.node(inbox)], "the launcher finds a row by words only its title has")
        // The launcher's row shows the same short name as the sidebar's, with the original title in its tooltip.
        let line = 0
        try await wait("the launcher's row") {
            bar.overlay.layoutSubtreeIfNeeded()
            return bar.overlay.table.view(atColumn: 0, row: line, makeIfNecessary: false) is CommandBarCell
        }
        let launcherRow = try XCTUnwrap(bar.overlay.table.view(atColumn: 0, row: line, makeIfNecessary: false) as? CommandBarCell)
        XCTAssertEqual(launcherRow.accessibilityLabel()?.components(separatedBy: ", ").first, "Inbox")
        XCTAssertEqual(launcherRow.toolTip, "(3) Inbox - Example Mail")
    }

    func testALongNameIsCutAtAColonOrDashThatFits() async throws {
        browser.perform([.setSidebarWidth(180)], in: window)
        let title = "Week 3 Reflection: Discussion Topic | CHEM 210 | Course Site"
        let week = try keep(title, "https://learn.example.edu/courses/210/topics/3")
        // Loon has read no name for this site, so the short name is the whole title, the very text the row already
        // shows: it still has to be cut once the name arrives.
        let same = try keep("Week 4 Reflection: Discussion Topic – CHEM 210 – Course Site", "https://learn.example.edu/courses/210/topics/4")
        try await settle([week, same])
        XCTAssertEqual(row(week)?.title, "Week 3 Reflection", "at 180 pt only the part before the colon fits")
        XCTAssertEqual(row(same)?.title, "Week 4 Reflection", "a name that equals the title shown is cut too")
    }

    func testANameYouSetWinsSurvivesRelaunchAndClearingItBringsTheShortName() async throws {
        let notes = try keep("Untitled note 8841 — Notes", "https://notes.example.org/n/8841")
        try await settle([notes])
        XCTAssertEqual(row(notes)?.title, "Untitled note 8841")
        try browser.tryPerform([.setCustomTitle(notes, "Packing list - for the trip")])
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(row(notes)?.title, "Packing list - for the trip", "your name is never shortened")
        try relaunch()
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(row(notes)?.title, "Packing list - for the trip")
        try browser.tryPerform([.setCustomTitle(notes, nil)])
        try await settle([notes])
        XCTAssertEqual(row(notes)?.title, "Untitled note 8841")
        XCTAssertEqual(browser.state.nodes[notes]?.title, "Untitled note 8841 — Notes")
    }

    func testAPageThatNamesItsSiteLosesThatNameFromItsRowAndItsCapture() async throws {
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        let tab = try await openTab("/journal-article", title: "Tide tables for March - Atlas Journal")
        try await settle([tab.nodeID])
        // Until the page's og:site_name is read the row keeps "Atlas Journal".
        try await wait("the row to leave out the site's own name") { self.row(tab.nodeID)?.title == "Tide tables for March" }
        XCTAssertEqual(try shownTexts(tab.nodeID), ["Tide tables for March"], "the row shows no site in its place")
        browser.captureFolderOverride = dataDirectory
        window.capturePage(nil)
        try await wait("capture saved") { !self.browser.captures.isEmpty }
        XCTAssertEqual(browser.captures.first?.file.lastPathComponent, "Tide tables for March - Atlas Journal.png")
        window.library.show(.media)
        let shelf = window.library
        try await wait("the capture's tile to take its page's name") {
            shelf.tileStates().first?.name == "Tide tables for March"
        }
        XCTAssertEqual(shelf.tileStates().first?.status, "Just now", "the time line is the File Library's own")
        shelf.close(restoringFocus: false)
        let recent = showRecentFiles()
        try await wait("the capture's recent row to take its page's name") {
            recent.rowStates().first?.name == "Tide tables for March"
        }
        XCTAssertEqual(recent.rowStates().first?.site, "127.0.0.1")
    }

    // MARK: File Library

    /// Downloads `name` from the fixture server; `query` asks it for a titled PDF or a dated photo.
    private func download(_ name: String, _ query: [URLQueryItem] = []) async throws -> DownloadCenter.Item {
        let host = try XCTUnwrap(window.newTab(url: server.url("/page/downloads-host")))
        try await wait("the host page", timeout: 30) { !host.isLoading && host.committedNavigationCount > 0 }
        let center = browser.downloads, profile = window.profileID, before = center.items.count
        var components = URLComponents()
        components.queryItems = [URLQueryItem(name: "name", value: name)] + query
        let path = "/file?" + (components.percentEncodedQuery ?? "")
        try XCTUnwrap(host.webView).startDownload(using: URLRequest(url: server.url(path))) { download in
            _ = MainActor.assumeIsolated { center.adopt(download, profileID: profile, pageURL: nil) }
        }
        try await wait("\(name) to finish", timeout: 60) {
            center.items.count == before + 1 && center.items.last?.state == .finished
        }
        return try XCTUnwrap(center.items.last)
    }

    func testFileLibraryRowsTidyNamesAndNameGenericFilesFromTheFileItself() async throws {
        let stamp = "2026:12:01 15:12:00"
        let report = try await download("Q3_Report_FINAL_v2 (1).pdf")
        let lease = try await download("document.pdf", [URLQueryItem(name: "pdfTitle", value: "Lease Agreement – 14 Elm St")])
        let picture = try await download("IMG_4821.jpg", [URLQueryItem(name: "photoTaken", value: stamp)])
        let unknown = try await download("a8f3e1c2-77b0.bin")
        let leaseFile = try XCTUnwrap(lease.destination)
        // The fixture writes the stamp as Exif does, in the Mac's local time with no zone.
        let taken = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 15, minute: 12)))
        window.showDownloads(nil)
        let shelf = window.library
        func shownRows() -> [ShelfController.RowState] {
            window.window?.contentView?.layoutSubtreeIfNeeded()
            return shelf.downloadRowStates()
        }
        func name(_ item: DownloadCenter.Item) -> String? { shownRows().first { $0.id == item.id }?.name }
        let expected = [report.id: "Q3 Report FINAL v2", lease.id: "Lease Agreement – 14 Elm St",
                        picture.id: DisplayName.photoName(taken), unknown.id: "a8f3e1c2-77b0.bin"]
        try? await wait("the rows' short names") { expected.allSatisfy { pair in shownRows().first(where: { $0.id == pair.key })?.name == pair.value } }
        XCTAssertEqual(name(report), "Q3 Report FINAL v2", "the copy marker, extension and underscores go")
        XCTAssertEqual(name(lease), "Lease Agreement – 14 Elm St", "a generic PDF takes its own title")
        XCTAssertEqual(name(picture), DisplayName.photoName(taken), "a generic photo takes the day it was taken")
        XCTAssertEqual(name(unknown), "a8f3e1c2-77b0.bin", "nothing names it, so its own name stays")
        XCTAssertEqual(names.filesRead, 3, "only the generic names were read, once each")
        // The original file name stays in search and on disk.
        shelf.view.search.stringValue = "document"
        shelf.reload()
        XCTAssertEqual(shownRows().map(\.id), [lease.id])
        XCTAssertEqual(leaseFile.lastPathComponent, "document.pdf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: leaseFile.path(percentEncoded: false)))
        shelf.view.search.stringValue = ""
        shelf.close(restoringFocus: false)
        window.showDownloads(nil)
        try await wait("rows drawn again") { name(lease) == "Lease Agreement – 14 Elm St" }
        XCTAssertEqual(names.filesRead, 3, "reopening reads no file again")
        shelf.close(restoringFocus: false)
        let recent = showRecentFiles()
        XCTAssertEqual(Set(recent.rowStates().map(\.site)), ["127.0.0.1"], "each recent row says the site it came from")
    }

    /// macOS's Spotlight service can stop answering, and a call to it then never returns (intent: page and file rows
    /// still get their short names). The page's name is asked for while the file's read waits on Spotlight, on the
    /// queue that read holds.
    func testRowsAreNamedWhileSpotlightGivesNoAnswer() async throws {
        LCSpotlight.shared.givesNoAnswer = true
        addTeardownBlock { LCSpotlight.shared.givesNoAnswer = false }
        let asked = LCSpotlight.shared.asked
        let lease = try await download("document.pdf", [URLQueryItem(name: "pdfTitle", value: "Lease Agreement – 14 Elm St")])
        window.showDownloads(nil)
        let shelf = try XCTUnwrap(window.shelf)
        func tileName() -> String? { shelf.tileStates().first { $0.id == lease.id }?.name }
        try await wait("the file's read to ask Spotlight") {
            _ = tileName()
            return LCSpotlight.shared.asked > asked
        }
        shelf.close(restoringFocus: false)
        let inbox = try keep("(3) Inbox - Example Mail", "https://mail.example.com/inbox")
        try await settle([inbox])
        XCTAssertEqual(row(inbox)?.title, "Inbox", "a page's name does not wait for Spotlight")
        window.showDownloads(nil)
        try await wait("the PDF's tile to take the PDF's own title") { tileName() == "Lease Agreement – 14 Elm St" }
    }

    // MARK: Budgets

    /// The plan's budgets on a disposable library of 5,000 kept tabs: each title is named once a session,
    /// redraws and scrolling reuse names, a title change names one row again, the main thread's share of the
    /// naming work stays under 4 ms, and the profile's folder does not grow.
    func testFiveThousandRowsAreNamedOnceWithoutSavingAnything() async throws {
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        var items: [NewNode] = []
        for index in 0..<5_000 {
            items.append(NewNode(.tab(url: URL(string: "https://site\(index % 40).example.com/topics/\(index)")!,
                                      title: "Topic \(index): notes and links - Site \(index % 40)"), at: Location(.kept(window.profileID))))
        }
        let ids = items.map(\.id)
        // One bulk append, as an Arc import adds a large library; 5,000 single inserts each re-sort the space's rows.
        try browser.tryPerform([.appendNodes(items)])
        window.window?.contentView?.layoutSubtreeIfNeeded()
        // The resize above, and the window's opening, scheduled the open-windows record a second later
        // (`BrowserApplication.windowsDidChange`). Saved now, it is in the baseline instead of landing mid-test,
        // where under load it grew the folder; naming must then save nothing.
        browser.saveWindowsNow()
        let folderBefore = try folderSize(dataDirectory)
        let sidebar = window.sidebar
        let kept = Set(ids)
        func visibleIDs() -> [NodeID] {
            let rows = sidebar.outlineView.rows(in: sidebar.outlineView.visibleRect)
            return (rows.location..<NSMaxRange(rows)).compactMap { (sidebar.outlineView.item(atRow: $0) as? SidebarItem)?.nodeID }
                .filter(kept.contains)
        }
        // Brings `id`'s row into view and waits until the outline shows it there.
        func scroll(to id: NodeID) async throws {
            let row = sidebar.row(of: id)
            XCTAssertGreaterThanOrEqual(row, 0, "the row is in the outline")
            sidebar.outlineView.scrollRowToVisible(row)
            window.window?.contentView?.layoutSubtreeIfNeeded()
            try await wait("row \(row) in view") { visibleIDs().contains(id) }
        }
        // Waits until every row in view shows its short name. Rows grow when their site line appears, so the rows
        // in view are read again on each look rather than kept from before the names arrived.
        func settleView() async throws {
            try await wait("short names in the rows in view") {
                self.window.window?.contentView?.layoutSubtreeIfNeeded()
                let ids = visibleIDs()
                return !ids.isEmpty && ids.allSatisfy { id in (try? self.cell(id)).map { !$0.awaitsName } ?? false }
            }
        }
        // The outline opens on its newest rows; start from the oldest, then visit the middle, which no earlier view held.
        try await scroll(to: ids[0])
        let first = visibleIDs()
        XCTAssertFalse(first.isEmpty)
        try await settleView()
        let named = names.pagesNamed
        // The outline may also make views for a few rows just past the edge.
        XCTAssertGreaterThanOrEqual(named, first.count, "each row in view was named")
        XCTAssertLessThan(named, 200, "rows out of view are not named")
        // A rebuild reveals the selected row, so the test returns to the rows it named.
        sidebar.reload()
        try await scroll(to: ids[0])
        try await settleView()
        XCTAssertEqual(names.pagesNamed, named, "a redraw reuses the names")
        try await scroll(to: ids[2_500])
        let last = visibleIDs()
        XCTAssertTrue(Set(last).isDisjoint(with: first), "the outline scrolled away from its first rows")
        try await settleView()
        let afterScroll = names.pagesNamed
        XCTAssertGreaterThanOrEqual(afterScroll, named + last.count, "new rows in view are named")
        XCTAssertLessThan(afterScroll, 400)
        try await scroll(to: try XCTUnwrap(first.first))
        try await settleView()
        XCTAssertEqual(names.pagesNamed, afterScroll, "scrolling back reuses the names")
        XCTAssertEqual(try folderSize(dataDirectory), folderBefore, "naming saved nothing in the profile's folder")
        let changed = try XCTUnwrap(first.first)
        try browser.tryPerform([.updatePage(changed, url: URL(string: "https://site0.example.com/topics/0")!,
                                            title: "Topic 0 revised: notes - Site 0")])
        try await scroll(to: changed)
        try await wait("the changed row's new name") {
            self.window.window?.contentView?.layoutSubtreeIfNeeded()
            return self.row(changed)?.title == "Topic 0 revised: notes"
        }
        XCTAssertEqual(names.pagesNamed, afterScroll + 1, "a title change names that one row again")
        XCTAssertLessThan(names.longestMainSlice, .milliseconds(4), "no naming work over 4 ms on the main thread")
    }

    private func folderSize(_ folder: URL) throws -> Int {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        var total = 0
        for case let file as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) ?? .init() {
            let values = try file.resourceValues(forKeys: Set(keys))
            if values.isRegularFile == true { total += values.fileSize ?? 0 }
        }
        return total
    }
}
