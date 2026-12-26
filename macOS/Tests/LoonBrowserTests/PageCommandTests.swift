// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import PDFKit
import XCTest
@testable import LoonBrowser

/// Print… (⌘P), Share…, Copy Link as Markdown (⌥⇧⌘C) and Duplicate Tab, four commands Arc has that Loon lacked:
/// in the menu bar and the launcher, acting on the page with the keyboard, and off without a loaded page; Copy Link
/// as Markdown and Duplicate Tab also in a page row's menu. Print, Share and Copy Link as Markdown work in web app
/// windows too.
@MainActor
final class PageCommandTests: ShortcutTestCase {
    let optionShiftCommand: CGEventFlags = [.maskCommand, .maskAlternate, .maskShift]
    let pageCommands: Set<LauncherCommand> = [.printPage, .sharePage, .copyMarkdownLink, .duplicateTab]

    /// A pasteboard of the test's own for Copy Link as Markdown, so the person's clipboard is never read or changed.
    func ownPasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        browser.pasteboard = pasteboard
        return pasteboard
    }

    func menuItem(_ menu: String, _ title: String) throws -> NSMenuItem {
        try XCTUnwrap(NSApp.mainMenu?.item(withTitle: menu)?.submenu?.item(withTitle: title), "\(menu) › \(title)")
    }

    /// Whether the menu bar offers the item now, validated by its target as when the menu opens.
    func isEnabled(_ item: NSMenuItem) -> Bool {
        item.menu?.update()
        return item.isEnabled
    }

    func choose(_ item: NSMenuItem) throws {
        let menu = try XCTUnwrap(item.menu)
        menu.update()
        XCTAssertTrue(item.isEnabled, "\(item.title) is on")
        menu.performActionForItem(at: menu.index(of: item))
    }

    func focusPage(_ tab: BrowserTab, in controller: NSWindowController? = nil) throws {
        XCTAssertTrue(try XCTUnwrap((controller ?? window).window).makeFirstResponder(try XCTUnwrap(tab.webView)))
    }

    /// The PDFs that answered the print panels so far, in order.
    var printedFiles: [URL] = []
    var everyPDFIsWritten: Bool { printedFiles.allSatisfy { (PDFDocument(url: $0)?.pageCount ?? 0) > 0 } }

    /// Answers each print panel with Save as PDF, numbering the files; the function returned waits until every PDF
    /// so far is written and gives each one's text.
    func printToPDF(_ label: String) -> @MainActor () async throws -> [String] {
        let folder = artifactsDirectory() ?? dataDirectory!
        browser.printPanelAnswer = { [unowned self] operation in
            let file = folder.appending(path: "printed-\(label)-\(printedFiles.count + 1).pdf")
            printedFiles.append(file)
            operation.showsPrintPanel = false
            operation.showsProgressPanel = false
            operation.printInfo.jobDisposition = .save
            operation.printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL.rawValue] = file
        }
        return { [unowned self] in
            try await wait("every PDF is written") { everyPDFIsWritten }
            return printedFiles.map { PDFDocument(url: $0)?.string ?? "" }
        }
    }

    /// Runs the main thread as an open menu does until the PDFs so far are written: pages print, while what WebKit
    /// leaves to a timer of the default mode, turning the window's drawing back on after a job, stays pending.
    func keepAMenuOpenUntilEveryPDFIsWritten() {
        let deadline = Date(timeIntervalSinceNow: 15)
        while !everyPDFIsWritten, Date() < deadline {
            RunLoop.main.run(mode: .eventTracking, before: Date(timeIntervalSinceNow: 0.02))
        }
        XCTAssertTrue(everyPDFIsWritten, "the page printed while the menu was open")
    }

    // MARK: Menu bar, keys and when they apply

    func testEachCommandHasItsKeyAndIsOffOnABlankOrFailedPage() async throws {
        installMenu(for: window)
        let print = try menuItem("File", "Print…"), share = try menuItem("File", "Share…")
        let markdown = try menuItem("Edit", "Copy Link as Markdown"), duplicate = try menuItem("Tabs", "Duplicate Tab")
        XCTAssertEqual(print.keyEquivalent, "p")
        XCTAssertEqual(print.keyEquivalentModifierMask, [.command])
        XCTAssertEqual(markdown.keyEquivalent, "c", "Arc's key")
        XCTAssertEqual(markdown.keyEquivalentModifierMask, [.command, .option, .shift])
        XCTAssertEqual(share.keyEquivalent, "")
        XCTAssertEqual(duplicate.keyEquivalent, "")
        let items = [print, share, markdown, duplicate]

        XCTAssertTrue(try XCTUnwrap(window.selectedTab).isBlank, "the window starts on a blank tab")
        for item in items { XCTAssertFalse(isEnabled(item), "\(item.title) is off on a blank page") }
        XCTAssertTrue(pageCommands.isDisjoint(with: window.launcherCommands), "the launcher offers none of them")

        let tab = try await openTab("/page/loaded", title: "Page loaded")
        for item in items { XCTAssertTrue(isEnabled(item), "\(item.title) is on for a loaded page") }
        XCTAssertTrue(pageCommands.isSubset(of: window.launcherCommands), "the launcher offers all four")

        // Port 6000 is one browsers refuse, so the load fails without reaching a server.
        window.navigate(addressText: "http://127.0.0.1:6000/")
        try await wait("the load failed") { tab.pageError != nil && !tab.isLoading }
        for item in items { XCTAssertFalse(isEnabled(item), "\(item.title) is off on a failed page") }
        XCTAssertTrue(pageCommands.isDisjoint(with: window.launcherCommands))
    }

    // MARK: Copy Link as Markdown

    func testCopyLinkAsMarkdownGivesTheTitleAndTheAddressWithoutItsCredentials() async throws {
        installMenu(for: window)
        let address = server.url("/page/notes")
        var withCredentials = try XCTUnwrap(URLComponents(url: address, resolvingAgainstBaseURL: false))
        withCredentials.user = "name"
        withCredentials.password = "secret"
        try openBlankTab()
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(try XCTUnwrap(withCredentials.url).absoluteString)
        try await waitForLoad(tab, title: "Page notes")
        XCTAssertEqual(tab.url?.user, "name", "the page was opened with credentials in its address")
        _ = try await js("document.title = '[Draft] Tide tables [v2]'", in: tab)
        try await wait("the page's new title") { tab.title == "[Draft] Tide tables [v2]" }
        let expected = #"[\[Draft\] Tide tables \[v2\]]"# + "(\(address.absoluteString))"

        var pasteboard = ownPasteboard()
        try focusPage(tab)
        try await expectPress(cKey, optionShiftCommand, performs: ["Copy Link as Markdown"], "⌥⇧⌘C with the page focused")
        XCTAssertEqual(pasteboard.string(forType: .string), expected)

        pasteboard = ownPasteboard()
        try performContextMenu("Copy Link as Markdown", for: tab.nodeID)
        XCTAssertEqual(pasteboard.string(forType: .string), expected, "the row's menu copies the same")

        pasteboard = ownPasteboard()
        window.showCommandBar(nil)
        let launcher = try XCTUnwrap(window.commandBar)
        XCTAssertTrue(launcher.isOpen)
        launcher.setQuery("markdown")
        XCTAssertEqual(launcher.results.map(\.title), ["Copy Link as Markdown"])
        XCTAssertEqual(launcher.selectedEntry?.title, "Copy Link as Markdown")
        launcher.activateSelection()
        XCTAssertEqual(pasteboard.string(forType: .string), expected, "and so does the launcher")
    }

    // MARK: Duplicate Tab

    func testDuplicateTabOpensOneTemporaryTabJustBelowAndLeavesTheOriginalLoaded() async throws {
        installMenu(for: window)
        let first = try await openTabAlone("/page/first", title: "Page first")
        _ = try await openTabAlone("/page/second", title: "Page second")
        window.select(first)
        let view = try XCTUnwrap(first.webView)
        let commits = first.committedNavigationCount
        let before = temporaryNodes.map(\.id)
        let index = try XCTUnwrap(before.firstIndex(of: first.nodeID))

        try choose(try menuItem("Tabs", "Duplicate Tab"))
        let after = temporaryNodes.map(\.id)
        XCTAssertEqual(after.count, before.count + 1, "exactly one tab more")
        let copy = after[index + 1]
        XCTAssertFalse(before.contains(copy), "the tab just below the original is the new one")
        XCTAssertEqual(after.filter { $0 != copy }, before, "the other tabs keep their places")
        XCTAssertEqual(window.selectedNodeID, copy, "the duplicate is shown")
        let duplicate = try XCTUnwrap(browser.liveTabs[copy])
        try await waitForLoad(duplicate, title: "Page first")
        XCTAssertEqual(duplicate.url, first.url)
        XCTAssertTrue(first.webView === view, "the original keeps its page")
        XCTAssertEqual(first.committedNavigationCount, commits, "and is not reloaded")
    }

    func testAKeptTabsDuplicateIsATemporaryTabAtTheTopOfTheTabs() async throws {
        let page = try await openTabAlone("/page/kept", title: "Page kept")
        window.toggleKeep(page.nodeID)
        XCTAssertTrue(try XCTUnwrap(browser.state.nodes[page.nodeID]).isKept)
        let other = try await openTabAlone("/page/other", title: "Page other")
        let before = temporaryNodes.map(\.id)
        XCTAssertTrue(before.contains(other.nodeID), "a temporary tab for the duplicate to land above")

        try performContextMenu("Duplicate Tab", for: page.nodeID)
        let after = temporaryNodes.map(\.id)
        XCTAssertEqual(after.count, before.count + 1)
        XCTAssertEqual(Array(after.dropFirst()), before, "the duplicate is at the top of the Tabs list")
        let copy = try XCTUnwrap(browser.state.nodes[after[0]])
        XCTAssertFalse(copy.isKept, "a kept tab's duplicate is temporary")
        XCTAssertTrue(try XCTUnwrap(browser.state.nodes[page.nodeID]).isKept, "the original stays kept")
        try await waitForLoad(try XCTUnwrap(browser.liveTabs[copy.id]), title: "Page kept")
    }

    // MARK: Print and Share

    func testPrintPrintsThePageWithTheKeyboard() async throws {
        installMenu(for: window)
        let printed = printToPDF("split")
        let docs = try await openTabAlone("/split-docs", title: "Project Notes")
        let chat = try await openTabAlone("/split-chat", title: "Team Chat")
        window.select(docs)
        window.openSplitView(with: chat.nodeID)

        window.focusRightSplitSide(nil)
        XCTAssertTrue(window.focusedPane.shownTab === chat)
        try await expectPress(pKey, performs: ["Print…"])
        let first = try await printed()
        XCTAssertEqual(first.count, 1)
        window.focusLeftSplitSide(nil)
        XCTAssertTrue(window.focusedPane.shownTab === docs)
        try choose(try menuItem("File", "Print…"))

        let texts = try await printed()
        XCTAssertEqual(texts.count, 2)
        let (chatText, docsText) = (texts[0], texts[1])
        XCTAssertTrue(chatText.contains("Can you check the plan?"), "the chat printed: \(chatText)")
        XCTAssertFalse(chatText.contains("Last edited just now"), "and not the other side")
        XCTAssertTrue(docsText.contains("Last edited just now"), "the notes printed: \(docsText)")
        XCTAssertFalse(docsText.contains("Can you check the plan?"))
    }

    /// A crash that ended a full test run: the end of one print job turned the window's drawing back on under the next,
    /// whose thread then drew the window. An open menu holds that end back until Print is chosen again.
    func testPrintingAgainFromAMenuOpenAsTheLastJobEndedPrintsBoth() async throws {
        installMenu(for: window)
        let printed = printToPDF("again")
        _ = try await openTab("/split-docs", title: "Project Notes")
        let print = try menuItem("File", "Print…")

        try choose(print)
        keepAMenuOpenUntilEveryPDFIsWritten()
        try choose(print)

        let texts = try await printed()
        XCTAssertEqual(texts.count, 2)
        for text in texts { XCTAssertTrue(text.contains("Last edited just now"), "the notes printed: \(text)") }
    }

    func testShareOffersThePagesAddressAndTitle() async throws {
        installMenu(for: window)
        var shared: [NSPreviewRepresentingActivityItem] = []
        browser.shareRecorder = { shared.append($0) }
        let tab = try await openTab("/page/share", title: "Page share")
        try choose(try menuItem("File", "Share…"))
        XCTAssertEqual(shared.count, 1)
        XCTAssertEqual(shared.first?.title, "Page share")
        XCTAssertEqual(shared.first?.item as? URL, server.url("/page/share"))
        XCTAssertTrue(window.selectedTab === tab)
    }

    // MARK: Web app windows

    func testPrintShareAndCopyLinkAsMarkdownWorkInAWebAppWindow() async throws {
        let printed = printToPDF("web-app")
        var shared: [NSPreviewRepresentingActivityItem] = []
        browser.shareRecorder = { shared.append($0) }
        let appID = NodeID()
        let address = server.url("/app?\(server.port)")
        try browser.tryPerform([.addWebApp(id: appID, url: address, title: "Fixture App", at: Location(.kept(window.profileID)))])
        let appWindow = try XCTUnwrap(browser.openAppWindow(appID))
        let app = try XCTUnwrap(appWindow.tab)
        try await waitForLoad(app, title: "Fixture App")
        installMenu(for: appWindow)
        let tabs = browser.liveTabs.count

        let pasteboard = ownPasteboard()
        try focusPage(app, in: appWindow)
        try await expectPress(cKey, optionShiftCommand, in: appWindow, performs: ["Copy Link as Markdown"])
        XCTAssertEqual(pasteboard.string(forType: .string), "[Fixture App](\(address.absoluteString))")
        try focusPage(app, in: appWindow)
        try await expectPress(pKey, in: appWindow, performs: ["Print…"])
        let texts = try await printed()
        XCTAssertEqual(texts.count, 1)
        XCTAssertTrue(texts.first?.contains("Elsewhere") == true, "the app's page printed: \(texts)")
        try choose(try menuItem("File", "Share…"))
        XCTAssertEqual(shared.first?.title, "Fixture App")
        XCTAssertFalse(isEnabled(try menuItem("Tabs", "Duplicate Tab")), "a web app window has no tabs to duplicate")
        XCTAssertEqual(browser.liveTabs.count, tabs, "nothing opened")
    }
}

/// The text Copy Link as Markdown copies.
final class MarkdownLinkTests: XCTestCase {
    func testTheTitlesBracketsAndBackslashesAreEscaped() {
        XCTAssertEqual(PageCommands.markdownLink(title: "Tide tables", link: "https://tides.example/"),
                       "[Tide tables](https://tides.example/)")
        XCTAssertEqual(PageCommands.markdownLink(title: #"[Draft] C:\Tides [v2]"#, link: "https://tides.example/a?b=c"),
                       #"[\[Draft\] C:\\Tides \[v2\]](https://tides.example/a?b=c)"#)
    }
}
