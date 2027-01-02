// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CryptoKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// File › New Private Window (⇧⌘N), as Arc's private windows: each window's own website data, gone when it closes,
/// nothing written to the library or the data folder except a download, and nothing offered that would keep a page.
@MainActor
final class PrivateWindowTests: ShellTestCase {
    /// The profile's library has an Arc folder to read, so the private window's lack of one is what the sidebar test
    /// sees; the folder is never created, so no offer shows and nothing of Arc is read.
    override var arcDirectory: URL? { FileManager.default.temporaryDirectory.appending(path: "loon-private-tests-arc") }

    /// Opens a private window from the test's profile window, as ⇧⌘N there does.
    private func openPrivateWindow(file: StaticString = #filePath, line: UInt = #line) throws -> BrowserWindowController {
        let before = browser.privateBrowsers.count
        try performMenu("File", "New Private Window")
        XCTAssertEqual(browser.privateBrowsers.count, before + 1, "one private window more", file: file, line: line)
        return try XCTUnwrap(browser.privateBrowsers.last?.windows.first, file: file, line: line)
    }

    /// Closes a private window and waits until its controller, its browser and its pages are gone. The caller's
    /// reference is cleared first: a private window's controller holds its browser, so only the app may still hold it.
    private func close(_ privateWindow: inout BrowserWindowController?) async throws {
        let (controller, privateBrowser, pages) = try released(&privateWindow)
        try await wait("the private window's controller to be released") { controller() == nil }
        try await wait("the private browser to be released") { privateBrowser() == nil }
        try await wait("the private window's pages to be released") { pages.allObjects.isEmpty }
    }

    /// Closes `privateWindow` when `closing` (quitting closes it otherwise), clears it, and returns only weak
    /// references to it, its browser and its pages.
    private func released(_ privateWindow: inout BrowserWindowController?, closing: Bool = true) throws
        -> (() -> BrowserWindowController?, () -> BrowserApplication?, NSHashTable<WKWebView>) {
        let pages = NSHashTable<WKWebView>.weakObjects()
        weak var controller = try XCTUnwrap(privateWindow)
        weak var privateBrowser = controller?.application
        privateBrowser?.liveTabs.values.compactMap(\.webView).forEach { pages.add($0) }
        if closing { controller?.window?.performClose(nil) }
        privateWindow = nil
        return ({ controller }, { privateBrowser }, pages)
    }

    /// Every file under `folder` but its Downloads folder, with a SHA-256 of its bytes.
    private func fileDigests(in folder: URL) throws -> [String: String] {
        var digests: [String: String] = [:]
        let base = folder.standardizedFileURL.path(percentEncoded: false)
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]))
        for case let url as URL in enumerator {
            let path = String(url.standardizedFileURL.path(percentEncoded: false).dropFirst(base.count))
            if path.hasPrefix("Downloads") || path.hasPrefix("/Downloads") {
                enumerator.skipDescendants()
                continue
            }
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            digests[path] = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        }
        return digests
    }

    // MARK: Website data

    /// The brief: two private windows do not share a cookie set by a loopback fixture, neither shares with the profile,
    /// and a private window's cookies go with it.
    func testPrivateWindowsShareNoCookiesWithEachOtherOrTheProfile() async throws {
        var first: BrowserWindowController! = try openPrivateWindow()
        let second = try openPrivateWindow()
        XCTAssertTrue(first.application.isPrivate)
        XCTAssertFalse(first.context.profile.dataStore.isPersistent, "a private window's website data stays in memory")
        XCTAssertFalse(first.context.profile.dataStore === second.context.profile.dataStore, "each private window has its own")

        _ = try await openTab("/set-cookie?alpha", title: "Set alpha", in: first)
        _ = try await openTab("/cookie", title: "Cookie loon_private=alpha", in: first)
        _ = try await openTab("/cookie", title: "Cookie none", in: second)
        _ = try await openTab("/cookie", title: "Cookie none", in: window)

        // The other way: the profile's cookie reaches neither private window.
        _ = try await openTab("/set-cookie?profile", title: "Set profile", in: window)
        _ = try await openTab("/cookie", title: "Cookie loon_private=profile", in: window)
        _ = try await openTab("/cookie", title: "Cookie none", in: second)
        _ = try await openTab("/cookie", title: "Cookie loon_private=alpha", in: first)

        // Closing the first discards its cookie: a new private window starts with none.
        try await close(&first)
        let third = try openPrivateWindow()
        _ = try await openTab("/cookie", title: "Cookie none", in: third)
        XCTAssertEqual(browser.privateBrowsers.count, 2)
    }

    /// The file's extended attributes that hold the test server's address.
    private func attributesNamingTheServer(of file: URL) -> [String] {
        let path = file.path(percentEncoded: false)
        var names = [CChar](repeating: 0, count: max(0, listxattr(path, nil, 0, 0)))
        let length = listxattr(path, &names, names.count, 0)
        XCTAssertGreaterThanOrEqual(length, 0, "the file's attributes can be read")
        return names.prefix(max(0, length)).split(separator: 0).map { String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self) }
            .filter { name in
                var value = [UInt8](repeating: 0, count: max(0, getxattr(path, name, nil, 0, 0, 0)))
                let read = getxattr(path, name, &value, value.count, 0, 0)
                return Data(value.prefix(max(0, read))).range(of: Data("127.0.0.1".utf8)) != nil
            }
    }

    /// The brief: after closing, the library file is byte-for-byte unchanged by the private browsing, nothing in Loon's
    /// data folder changes beyond downloads, and a download still saves to the download folder and says so, marked as from
    /// the web with neither its address nor its page's.
    func testPrivateBrowsingLeavesTheLibraryAndDataFolderUnchangedButSavesItsDownload() async throws {
        // The profile window's own pending writes land before the snapshot, not during the private browsing.
        browser.flushSessionSaves()
        browser.saveWindowsNow()
        let files = try fileDigests(in: dataDirectory)
        XCTAssertNotNil(files["/" + StorageNames.database] ?? files[StorageNames.database], "the library is among them")
        let state = browser.state, visits = browser.store.siteVisits, zooms = browser.store.pageZooms

        var privateWindow: BrowserWindowController! = try openPrivateWindow()
        let privateFolder = privateWindow.application.dataDirectory
        let typed = try await openTab("/page/one", title: "Page one", in: privateWindow)
        try performMenu("View", "Zoom In", in: privateWindow)
        XCTAssertGreaterThan(typed.webView?.pageZoom ?? 1, 1, "the page zooms")
        _ = try await openTab("/page/two", title: "Page two", in: privateWindow)
        try performMenu("File", "Close Tab", in: privateWindow)
        try performMenu("File", "Reopen Closed Tab", in: privateWindow)
        try await waitForLoad(try XCTUnwrap(privateWindow.selectedTab), title: "Page two")

        // Icons are read only for HTTPS sites: a simulated HTTPS page declaring one, its fetch answered in the
        // client world as FavoriteIconTests does, gets its icon in memory and none on disk.
        // In a scope of its own: the page's web view must not outlive it, or the release wait below never ends.
        do {
            let icons = privateWindow.context.favoriteIcons
            let view = try XCTUnwrap(typed.webView)
            view.configuration.userContentController.addUserScript(WKUserScript(source: """
                globalThis.fetch = async () => new Response(Uint8Array.from(atob('\(try favoriteIconArtwork().base64EncodedString())'), c => c.charCodeAt(0)));
                """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
            let site = try XCTUnwrap(URL(string: "https://field.invalid/survey"))
            view.loadSimulatedRequest(URLRequest(url: site), responseHTML: "<meta http-equiv='Content-Security-Policy' content=\"default-src 'none'\"><link rel='apple-touch-icon' type='image/png' href='/mark.png'><title>field</title>")
            try await waitForLoad(typed, title: "field")
            try await wait("the private tab's icon to arrive in memory") { icons.image(for: site) != nil }
            XCTAssertNil(FavoriteIcons(directory: icons.directory).image(for: site), "no icon file was written")
        }

        let link = try await openTab("/file-link?name=private-report.txt", title: "File Link", in: privateWindow)
        try await click(elementID: "dl", in: link)
        try await wait("the private download to finish") {
            self.browser.downloads.items.contains { $0.filename == "private-report.txt" && $0.state == .finished }
        }
        let download = try XCTUnwrap(browser.downloads.items.first { $0.filename == "private-report.txt" })
        let saved = try XCTUnwrap(download.destination)
        XCTAssertEqual(saved.deletingLastPathComponent().standardizedFileURL, downloadsDirectory.standardizedFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path(percentEncoded: false)))
        let record = try XCTUnwrap(quarantineCalls.first { $0.file == saved }, "the file is marked as from the web")
        XCTAssertEqual(record.text(kLSQuarantineAgentNameKey), "Loon")
        XCTAssertEqual(record.text(kLSQuarantineTypeKey), kLSQuarantineTypeWebDownload as String)
        XCTAssertFalse(record.properties.values.contains { "\($0)".contains("127.0.0.1") },
                       "the mark names neither the file's address nor the page's")
        XCTAssertEqual(attributesNamingTheServer(of: saved), [], "nor does anything else WebKit left on the file")
        XCTAssertEqual(shelfRows(in: privateWindow).first?.hasPrefix("private-report.txt|"), true,
                       "the private window's File Library lists its download")
        XCTAssertFalse(shelfRows().contains { $0.hasPrefix("private-report.txt|") }, "the profile's File Library does not")

        try await close(&privateWindow)
        XCTAssertTrue(browser.privateBrowsers.isEmpty)
        XCTAssertEqual(try fileDigests(in: dataDirectory), files, "every file in the data folder but Downloads is unchanged")
        XCTAssertEqual(browser.state, state, "the library's rows are unchanged")
        XCTAssertEqual(browser.store.siteVisits, visits, "no visited site was remembered")
        XCTAssertEqual(browser.store.pageZooms, zooms, "no zoom was remembered")
        XCTAssertFalse(FileManager.default.fileExists(atPath: privateFolder.path(percentEncoded: false)),
                       "the private window's own folder was never made")
    }

    /// The brief: quitting discards private windows, and nothing of them comes back at the next launch.
    func testQuittingDiscardsPrivateWindowsAndTheNextLaunchShowsNoneOfThem() async throws {
        let state = browser.state
        var privateWindow: BrowserWindowController? = try openPrivateWindow()
        _ = try await openTab("/page/one", title: "Page one", in: privateWindow)
        let (controller, privateBrowser, pages) = try released(&privateWindow, closing: false)
        try relaunch()
        // AppKit lets go of a closed window's controller on a later turn, so the release is waited for.
        try await wait("quitting to release the private window's controller") { controller() == nil }
        try await wait("quitting to release the private window's browser") { privateBrowser() == nil }
        try await wait("quitting to release the private window's pages") { pages.allObjects.isEmpty }
        XCTAssertTrue(browser.privateBrowsers.isEmpty)
        XCTAssertEqual(browser.state.nodes, state.nodes, "the relaunched library has no private tab")
        XCTAssertFalse(browser.state.nodes.values.contains { $0.url == server.url("/page/one") })
    }

    // MARK: Keys

    /// The brief: ⇧⌘N, ⌘T, ⌘W and find work in a private window.
    func testNewPrivateWindowNewTabFindAndCloseTabWorkThere() async throws {
        let shortcut = try XCTUnwrap(MainMenu.make().item(withTitle: "File")?.submenu?.items.first {
            $0.keyEquivalent == "n" && $0.keyEquivalentModifierMask == [.command, .shift]
        }, "a File item takes ⇧⌘N")
        XCTAssertEqual(shortcut.title, "New Private Window")
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(shortcut.action), to: window, from: shortcut))
        let privateWindow = try XCTUnwrap(browser.privateBrowsers.first?.windows.first)
        XCTAssertEqual(browser.windows.count, 1, "no profile window opened")

        // ⌘T opens the launcher; Return with nothing typed gives a tab, and the address opens there.
        let newTab = try XCTUnwrap(MainMenu.make().item(withTitle: "File")?.submenu?.item(withTitle: "New Tab"))
        XCTAssertEqual(newTab.keyEquivalent, "t")
        try performMenu("File", "New Tab", in: privateWindow)
        let launcher = try XCTUnwrap(privateWindow.commandBar)
        XCTAssertTrue(launcher.isOpen)
        launcher.activateSelection()
        let tab = try XCTUnwrap(privateWindow.selectedTab)
        try typeAddress(server.url("/find?a").absoluteString, in: privateWindow)
        try await waitForLoad(tab, title: "Find a")
        XCTAssertTrue(tab.context.profile.isPrivate)

        // ⌘F finds on the private page.
        let find = try XCTUnwrap(MainMenu.make().item(withTitle: "Edit")?.submenu?.item(withTitle: "Find")?.submenu?
            .item(withTitle: "Find…"))
        XCTAssertTrue(privateWindow.validateMenuItem(find))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(find.action), to: privateWindow, from: find))
        XCTAssertTrue(privateWindow.content.isFindOpen)
        let editor = try XCTUnwrap(privateWindow.content.findBar.field.currentEditor() as? NSTextView)
        editor.insertText("needle", replacementRange: editor.selectedRange())
        try await waitAsync("the first match selected") {
            (try? await self.js("return getSelection().anchorNode.parentElement.id", in: tab)) as? String == "n1"
        }

        // ⌘W closes the private tab, in the private window only.
        try performMenu("File", "Close Tab", in: privateWindow)
        XCTAssertNil(privateWindow.selectedNodeID)
        XCTAssertTrue(privateWindow.state.nodes.isEmpty, "the private window has no tab left")
        XCTAssertNotNil(window.selectedNodeID, "the profile window keeps its tab")

        // ⇧⌘N in a private window opens another private window.
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(shortcut.action), to: privateWindow, from: shortcut))
        XCTAssertEqual(browser.privateBrowsers.count, 2)
        XCTAssertEqual(browser.windows.count, 1)
    }

    // MARK: Sidebar and menus

    /// A private window has no space to edit: its heading has no menu and no Edit Space button, and the empty sidebar's
    /// menu offers no Edit Space….
    func testAPrivateWindowsHeadingHasNoMenuOrEditSpace() throws {
        let privateWindow = try openPrivateWindow()
        let heading = privateWindow.sidebar.spaceHeading
        privateWindow.window?.contentView?.layoutSubtreeIfNeeded()
        let point = heading.convert(NSPoint(x: heading.nameField.frame.midX, y: heading.bounds.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: privateWindow.window?.windowNumber ?? 0, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1))
        XCTAssertNil(heading.menu(for: event), "no menu on the Private heading")
        XCTAssertTrue(heading.editButton.isHidden, "no Edit Space button")
        XCTAssertFalse(privateWindow.contextMenuItems(for: nil).contains { $0.title == "Edit Space…" })
    }

    /// The brief: the sidebar has no spaces, favorites or kept items, only a "Private" heading on a dark fill and its own
    /// tabs, and keep, favorite, Move to Space and Open as Web App are not offered.
    func testThePrivateSidebarShowsItsTabsUnderAPrivateHeadingAndOffersNothingThatKeeps() async throws {
        let privateWindow = try openPrivateWindow()
        let tab = try await openTab("/page/one", title: "Page one", in: privateWindow)
        let sidebar = privateWindow.sidebar
        privateWindow.window?.contentView?.layoutSubtreeIfNeeded()

        XCTAssertEqual(sidebar.spaceHeading.nameField.stringValue, "Private")
        XCTAssertTrue(sidebar.favoritesGrid.isHidden, "no favorites")
        XCTAssertTrue(sidebar.spaceBar.chipStrip.isHidden, "no spaces")
        XCTAssertTrue(sidebar.spaceBar.createButton.isHidden, "nothing to create")
        XCTAssertFalse(sidebar.spaceBar.trayButton.isHidden, "the File Library stays")
        XCTAssertEqual(sidebar.contentView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .darkAqua)
        XCTAssertTrue(sidebar.drawsSolidBackground)
        let fill = try XCTUnwrap(sidebar.chrome.background.usingColorSpace(.sRGB))
        let expected = SidebarViewController.privateFill
        XCTAssertEqual(fill.redComponent, expected.red, accuracy: 0.01)
        XCTAssertEqual(fill.greenComponent, expected.green, accuracy: 0.01)
        XCTAssertEqual(fill.blueComponent, expected.blue, accuracy: 0.01)
        XCTAssertEqual(sidebar.rowSummaries().filter { $0["row"] as? String != "section" }.count, 1, "one row: the private tab")
        try await saveScreenshot("private-window", of: privateWindow)

        func titles(_ items: [NSMenuItem]) -> [String] { items.flatMap { [$0.title] + titles($0.submenu?.items ?? []) } }
        let rowMenu = titles(privateWindow.contextMenuItems(for: tab.nodeID))
        for refused in ["Keep Tab", "Add to Favorites", "Move to Space", "Move to Folder", "Add Page as Web App", "Open as Tab"] {
            XCTAssertFalse(rowMenu.contains(refused), "the row's menu does not offer \(refused)")
        }
        XCTAssertTrue(rowMenu.contains("Close Tab"))
        XCTAssertTrue(rowMenu.contains("Rename…"))
        XCTAssertFalse(titles(privateWindow.contextMenuItems(for: nil)).contains("New Folder"))
        // Several rows chosen at once: their menu keeps closing and copying but offers nothing that keeps either.
        let second = try await openTab("/page/two", title: "Page two", in: privateWindow)
        let chosenMenu = titles(privateWindow.contextMenuItems(forChosen: [tab.nodeID, second.nodeID]))
        for refused in ["Keep 2 Tabs", "Move 2 Tabs to Space", "Move 2 Tabs to Folder", "New Folder with 2 Tabs"] {
            XCTAssertFalse(chosenMenu.contains(refused), "the chosen rows' menu does not offer \(refused)")
        }
        XCTAssertTrue(chosenMenu.contains("Close 2 Tabs"))
        XCTAssertTrue(chosenMenu.contains("Copy 2 Links"))
        XCTAssertTrue(privateWindow.profileMenuItems().isEmpty)

        let menu = MainMenu.make()
        for (menuTitle, itemTitle) in [("Tabs", "Keep Tab"), ("Tabs", "Add to Favorites"), ("Tabs", "Add Page as Web App"),
                                       ("File", "New Web App…"), ("File", "New Space"), ("File", "New Folder"),
                                       ("File", "Import from Arc"), ("File", "Import Arc Export File…"), ("File", "Import Bookmarks…"),
                                       ("History", "Show Library"),
                                       ("History", "Show History"),
                                       ("History", "Clear Browsing Data…")] {
            let item = try XCTUnwrap(menu.item(withTitle: menuTitle)?.submenu?.item(withTitle: itemTitle), itemTitle)
            XCTAssertFalse(privateWindow.validateMenuItem(item), "\(itemTitle) is not offered")
        }
        XCTAssertFalse(privateWindow.launcherCommands.contains(.importFromArc), "the launcher offers no Arc import")
        let keep = try XCTUnwrap(menu.item(withTitle: "Tabs")?.submenu?.item(withTitle: "Keep Tab"))
        XCTAssertTrue(window.validateMenuItem(keep), "a profile window still offers Keep Tab")

        // Whatever asks, the private library itself refuses to keep a page.
        XCTAssertThrowsError(try privateWindow.application.tryPerform([.keepTab(tab.nodeID)]))
        XCTAssertEqual(privateWindow.state.nodes[tab.nodeID]?.isKept, false)
    }

    // MARK: Links

    /// The brief's "nothing is written" beside little windows and the link choices: ⌥⌘-clicking a link in a
    /// private window opens a private tab, not a little window of the profile's library, and a link choice changed
    /// from there, in Settings > General, is the library's, saved in its folder and nowhere beside the private window.
    func testAPrivateWindowsLinksStayInItAndItsLinkSettingsAreTheLibrarys() async throws {
        let privateWindow = try openPrivateWindow()
        let tab = try await openTab("/page/one", title: "Page one", in: privateWindow)
        privateWindow.tab(tab, openInLittleWindow: server.url("/page/two"))
        XCTAssertTrue(browser.littleWindows.isEmpty, "no little window opened")
        XCTAssertTrue(privateWindow.application.littleWindows.isEmpty)
        let opened = try XCTUnwrap(privateWindow.selectedTab)
        XCTAssertFalse(opened === tab)
        try await waitForLoad(opened, title: "Page two")
        XCTAssertTrue(opened.context.profile.isPrivate)
        XCTAssertEqual(privateWindow.state.nodes.count, 2, "both pages are the private window's tabs")

        let peeks = browser.linkSettings.peeksOtherSites
        // A private window's Settings… is the opening library's.
        let general = SettingsWindowController.show(for: privateWindow.application, pane: .general).general
        general.peekOtherSitesSwitch.performClick(nil)
        XCTAssertEqual(browser.linkSettings.peeksOtherSites, !peeks, "the library's setting changed")
        XCTAssertEqual(privateWindow.application.linkSettings, browser.linkSettings)
        XCTAssertEqual(LinkSettings.load(from: browser.dataDirectory).peeksOtherSites, !peeks, "saved in the library's folder")
        XCTAssertFalse(FileManager.default.fileExists(atPath: privateWindow.application.dataDirectory.path),
                       "nothing is saved beside the private window")
        // A change made for the library reaches the private window too.
        browser.linkSettings.peeksOtherSites.toggle()
        XCTAssertEqual(privateWindow.application.linkSettings.peeksOtherSites, peeks)
    }

    // MARK: Sound

    /// The sidebar's sound controls (the Arc comparison's media-controls part) work in a private window as in any:
    /// a page whose sound comes from Web Audio, which no element shows, gets its speaker.
    func testAPrivateWindowsWebAudioPageShowsItsSpeaker() async throws {
        try skipWhileTheSpeakerIsOff()
        let privateWindow = try openPrivateWindow()
        let tab = try await openTab("/web-audio", title: "Web Audio", in: privateWindow)
        try await click(elementID: "play", in: tab)
        func media() -> [String]? { privateWindow.sidebar.rowStates().first { $0.id == tab.nodeID }?.media }
        try await wait("the speaker") { media() == ["Mute Tab"] }
        _ = try await js("await window.audioContext.close()", in: tab)
    }
}
