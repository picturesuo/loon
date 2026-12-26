// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Everything the library wrote to disk: the database and its write-ahead log, as raw bytes.
@MainActor
extension ShellTestCase {
    func libraryBytes() throws -> Data {
        let names = try FileManager.default.contentsOfDirectory(atPath: dataDirectory.path(percentEncoded: false))
        var bytes = Data()
        for name in names.sorted() where name.hasPrefix(StorageNames.database) {
            bytes.append(try Data(contentsOf: dataDirectory.appending(path: name)))
        }
        return bytes
    }

    func libraryHolds(_ text: String) throws -> Bool {
        try libraryBytes().range(of: Data(text.utf8)) != nil
    }

    /// Lets restored pages load (or not) after a launch before the test counts requests.
    func settle(_ seconds: Double = 1.5) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }

    func downloadedFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: downloadsDirectory.path(percentEncoded: false)).sorted()
    }

    func item(named prefix: String) -> DownloadCenter.Item? {
        browser.downloads.items.first { $0.filename.hasPrefix(prefix) }
    }

    func waitForDownload(_ prefix: String, _ state: DownloadCenter.Item.State,
                         file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait("download \(prefix) to be \(state)", file: file, line: line) {
            self.item(named: prefix)?.state == state
        }
    }
}

/// A navigation that turns into a download never shows a page, so it must not leave an address
/// behind that downloads the file again at every launch.
@MainActor
final class DownloadOnlyTabTests: ShellTestCase {
    private func fileNodes() -> [Node] {
        browser.state.nodes.values.filter { $0.url?.path() == "/file" || $0.homeURL?.path() == "/file" }
    }

    func testTemporaryTabOpenedOnADownloadClosesAndIsNotReplayedAtLaunch() async throws {
        let url = server.url("/file?name=statement.pdf")
        // How a launch argument, a command-click or a dropped link opens a tab.
        let tab = try XCTUnwrap(window.newTab(url: url))
        try await waitForDownload("statement.pdf", .finished)
        try await wait("download-only tab closed") { tab.isClosed }

        XCTAssertEqual(fileNodes(), [], "no node keeps the download address")
        XCTAssertTrue(browser.state.archiveEntries(in: window.profileID).allSatisfy { $0.url?.path() != "/file" },
                      "closing it did not archive the address for Reopen Closed Tab")
        XCTAssertEqual(server.count("/file"), 1)
        XCTAssertEqual(try downloadedFiles(), ["statement.pdf"])

        for launch in 1...3 {
            try relaunch()
            try await settle()
            XCTAssertEqual(server.count("/file"), 1, "launch \(launch) did not download again")
            XCTAssertEqual(try downloadedFiles(), ["statement.pdf"], "launch \(launch) left no extra copy")
            XCTAssertEqual(fileNodes(), [])
        }
    }

    func testKeptTabKeepsItsRowButForgetsTheDownloadAddress() async throws {
        let id = NodeID()
        try browser.tryPerform([.openTab(id: id, url: server.url("/file?name=kept.pdf"), title: "Quarterly",
                                         at: Location(.kept(window.profileID), index: 0))])
        window.select(node: id)
        try await waitForDownload("kept.pdf", .finished)
        try await wait("address forgotten") { BrowserTab.isBlankURL(self.browser.state.nodes[id]?.url) }

        let node = try XCTUnwrap(browser.state.nodes[id], "the kept row stays")
        XCTAssertTrue(node.isKept)
        XCTAssertEqual(node.title, "Quarterly")
        XCTAssertEqual(node.container, .kept(window.profileID))
        XCTAssertEqual(server.count("/file"), 1)

        for _ in 1...2 {
            try relaunch()
            try await settle()
            XCTAssertEqual(server.count("/file"), 1, "a launch does not download again")
        }
        XCTAssertEqual(try downloadedFiles(), ["kept.pdf"])
    }

    func testDownloadTypedIntoANewTabLeavesNothingToReplay() async throws {
        let blank = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/file?name=typed.pdf").absoluteString)
        try await waitForDownload("typed.pdf", .finished)
        try await wait("tab settled") { blank.isClosed || self.window.selectedTab?.isBlank == true }
        XCTAssertEqual(fileNodes(), [])
        for _ in 1...2 {
            try relaunch()
            try await settle()
        }
        XCTAssertEqual(server.count("/file"), 1)
        XCTAssertEqual(try downloadedFiles(), ["typed.pdf"])
    }

    func testDownloadFromAPageLeavesThePageAndItsHistoryAlone() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/first").absoluteString)
        try await waitForLoad(tab, title: "Page first")
        try typeAddress(server.url("/file-link?name=from-page.pdf").absoluteString)
        try await waitForLoad(tab, title: "File Link")
        try await click(elementID: "dl", in: tab)
        try await waitForDownload("from-page.pdf", .finished)

        XCTAssertFalse(tab.isClosed, "a normal page that started a download stays")
        XCTAssertEqual(tab.url, server.url("/file-link?name=from-page.pdf"))
        XCTAssertTrue(tab.canGoBack)
        try await wait("page recorded") {
            self.browser.state.nodes[tab.nodeID]?.url == self.server.url("/file-link?name=from-page.pdf")
        }
        XCTAssertEqual(fileNodes().map(\.id), [], "only the page address is recorded, not the file")

        try relaunch()
        let restored = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(restored, title: "File Link")
        XCTAssertTrue(restored.canGoBack, "history survives")
        XCTAssertEqual(server.count("/file"), 1)
        XCTAssertEqual(try downloadedFiles(), ["from-page.pdf"])
    }

    // MARK: Web apps

    private func addApp(_ file: String, mode: WebAppDisplayMode, title: String = "Statements",
                        in container: Container? = nil) throws -> NodeID {
        let id = NodeID()
        try browser.tryPerform([.addWebApp(id: id, url: server.url("/file?name=\(file)"), title: title, displayMode: mode,
                                           at: Location(container ?? .kept(window.profileID), index: 0))])
        return id
    }

    /// The row, its name, its profile and its home all stay; only the address that downloads goes.
    private func assertSettledApp(_ id: NodeID, title: String = "Statements", file: StaticString = #filePath, line: UInt = #line) throws {
        let node = try XCTUnwrap(browser.state.nodes[id], "the web app row stays", file: file, line: line)
        XCTAssertEqual(node.kind, .webApp, file: file, line: line)
        XCTAssertEqual(node.title, title, file: file, line: line)
        XCTAssertTrue(BrowserTab.isBlankURL(node.url), "the address that downloads is forgotten: \(String(describing: node.url))",
                      file: file, line: line)
        XCTAssertEqual(node.homeURL?.path(), "/file", "the home action keeps its address", file: file, line: line)
        XCTAssertNil(try browser.store.sessionState(for: id), "no saved page state to replay", file: file, line: line)
    }

    func testWebAppShownAsATabDoesNotDownloadAgainAtLaunch() async throws {
        let id = try addApp("app-tab.pdf", mode: .tab)
        window.select(node: id)
        try await waitForDownload("app-tab.pdf", .finished)
        try await wait("address forgotten") { BrowserTab.isBlankURL(self.browser.state.nodes[id]?.url) }
        try assertSettledApp(id)
        XCTAssertEqual(browser.state.nodes[id]?.container, .kept(window.profileID))
        XCTAssertEqual(server.count("/file"), 1)
        let shown = try XCTUnwrap(window.selectedTab)
        XCTAssertNil(shown.webView?.backForwardList.currentItem, "no page was committed")
        XCTAssertTrue(BrowserTab.isBlankURL(shown.webView?.url), "the page is blank")
        try assertTitles(of: shown, "Statements")
        try await saveScreenshot("70-download-only-web-app-tab")

        for launch in 1...2 {
            try relaunch()
            try await settle()
            XCTAssertEqual(server.count("/file"), 1, "launch \(launch) did not download again")
            try assertSettledApp(id)
        }
        XCTAssertEqual(try downloadedFiles(), ["app-tab.pdf"])

        // After a launch the blank app still reads as itself, and a page it shows names itself.
        window.select(node: id)
        let restored = try XCTUnwrap(window.selectedTab)
        try assertTitles(of: restored, "Statements")
        XCTAssertEqual(window.content.startView.titleLabel.stringValue, "Statements", "the blank page names the app, not a new tab")
        try await saveScreenshot("72-download-only-web-app-tab-after-launch")
        restored.load(server.url("/page/statement"))
        try await waitForLoad(restored, title: "Page statement")
        try assertTitles(of: restored, "Page statement")
        XCTAssertEqual(server.count("/file"), 1)

        // A temporary blank tab is still a new tab.
        window.newTab()
        XCTAssertEqual(window.selectedTab?.displayTitle, "New Tab")
        XCTAssertEqual(window.window?.title, "New Tab")
    }

    /// The native window title names the shown page for macOS without drawing a title band.
    private func assertTitles(of tab: BrowserTab, _ title: String, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertTrue(window.selectedTab === tab, file: file, line: line)
        XCTAssertEqual(tab.displayTitle, title, file: file, line: line)
        XCTAssertEqual(window.window?.title, title, file: file, line: line)
        XCTAssertEqual(window.window?.titleVisibility, .hidden, file: file, line: line)
    }

    func testWebAppInItsOwnWindowStaysOpenOnANeutralPageAndIsNotReplayed() async throws {
        let id = try addApp("app-window.pdf", mode: .window)
        let appWindow = try XCTUnwrap(browser.openAppWindow(id))
        try await waitForDownload("app-window.pdf", .finished)
        try await wait("address forgotten") { BrowserTab.isBlankURL(self.browser.state.nodes[id]?.url) }
        try assertSettledApp(id)
        XCTAssertTrue(browser.appWindows[id] === appWindow, "the window stays open")
        let page = try XCTUnwrap(appWindow.tab)
        XCTAssertNil(page.webView?.backForwardList.currentItem, "no page was committed")
        XCTAssertTrue(BrowserTab.isBlankURL(page.webView?.url), "the window shows a blank page")
        XCTAssertEqual(appWindow.titleLabel.stringValue, "Statements", "the blank app window still reads as the app")
        XCTAssertEqual(appWindow.window?.title, "Statements")
        try saveViewScreenshot("71-download-only-web-app-window", view: try XCTUnwrap(appWindow.window?.contentView?.superview))
        XCTAssertEqual(server.count("/file"), 1)

        // Closing and reopening it, then quitting and opening it again, never fetches the file.
        appWindow.window?.close()
        XCTAssertNotNil(browser.openAppWindow(id))
        try await settle()
        XCTAssertEqual(server.count("/file"), 1, "reopening the window did not download again")
        for launch in 1...2 {
            try relaunch()
            XCTAssertNotNil(browser.openAppWindow(id))
            try await settle()
            XCTAssertEqual(server.count("/file"), 1, "launch \(launch) did not download again")
            try assertSettledApp(id)
        }
        let reopened = try XCTUnwrap(browser.appWindows[id])
        XCTAssertEqual(reopened.titleLabel.stringValue, "Statements", "a relaunched blank app window reads as the app")
        XCTAssertEqual(try downloadedFiles(), ["app-window.pdf"])
    }

    func testGoToHomePageOnASettledWebAppFetchesOnPurpose() async throws {
        let id = try addApp("app-home.pdf", mode: .tab)
        window.select(node: id)
        try await waitForDownload("app-home.pdf", .finished)
        try await wait("address forgotten") { BrowserTab.isBlankURL(self.browser.state.nodes[id]?.url) }

        window.goHomeAction(window.sidebar.addressField)
        try await wait("second, deliberate download") { self.server.count("/file") == 2 }
        try await wait("two files") { (try? self.downloadedFiles().count) == 2 }
        try await wait("settled again") { BrowserTab.isBlankURL(self.browser.state.nodes[id]?.url) }
        try assertSettledApp(id)
        try relaunch()
        try await settle()
        XCTAssertEqual(server.count("/file"), 2, "only the explicit action fetched it again")
    }

    func testWebAppPageThatStartsADownloadKeepsItsPageInTabAndWindow() async throws {
        for mode in [WebAppDisplayMode.tab, .window] {
            let id = NodeID()
            let page = server.url("/file-link?name=app-\(mode).pdf")
            try browser.tryPerform([.addWebApp(id: id, url: page, title: "Linked \(mode)", displayMode: mode,
                                               at: Location(.kept(window.profileID), index: 0))])
            let tab: BrowserTab
            if mode == .tab { window.select(node: id); tab = try XCTUnwrap(window.selectedTab) }
            else { tab = try XCTUnwrap(browser.openAppWindow(id)?.tab) }
            try await waitForLoad(tab, title: "File Link")
            try await click(elementID: "dl", in: tab)
            try await waitForDownload("app-\(mode)", .finished)
            try await settle(0.5)
            XCTAssertFalse(tab.isClosed)
            XCTAssertEqual(tab.url, page, "a committed page that started a download stays")
            XCTAssertEqual(browser.state.nodes[id]?.url, page)
            XCTAssertEqual(browser.state.nodes[id]?.homeURL, page)
        }
        XCTAssertEqual(server.count("/file"), 2)
    }

    func testDownloadOnlyWebAppBelongsToItsOwnProfile() async throws {
        let work = browser.openWindow(space: window.spaceID)
        work.newProfile(nil)
        XCTAssertNotEqual(work.profileID, window.profileID)
        let id = NodeID()
        try browser.tryPerform([.addWebApp(id: id, url: server.url("/file?name=work-app.pdf"), title: "Work App", displayMode: .tab,
                                           at: Location(.kept(work.profileID), index: 0))])
        work.select(node: id)
        try await waitForDownload("work-app.pdf", .finished)
        try await wait("address forgotten") { BrowserTab.isBlankURL(self.browser.state.nodes[id]?.url) }
        XCTAssertEqual(item(named: "work-app")?.profileID, work.profileID)
        XCTAssertEqual(browser.state.profileID(ofNode: id), work.profileID)
        try assertSettledApp(id, title: "Work App")
        XCTAssertNil(browser.state.nodes.values.first { $0.title == "Work App" && $0.url?.path() == "/file" })
    }
}

/// `name:password@` in a URL is not shown ahead of the true host and is never written down.
@MainActor
final class UserInfoTests: ShellTestCase {
    private let password = "synthetic-secret-7f3a"
    private var spoof: String { "www.mybank.example:\(password)" }

    private func userinfoURL(_ path: String, user: String? = nil) -> String {
        "http://\(user ?? spoof)@127.0.0.1:\(server.port)\(path)"
    }

    func testAddressFieldShowsTheTrueHostNotTheUserinfo() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(userinfoURL("/page/landed?x=1#frag"))
        try await waitForLoad(tab, title: "Page landed")

        let expected = "http://127.0.0.1:\(server.port)/page/landed?x=1#frag"
        XCTAssertEqual(tab.addressDisplay.text, expected)
        let field = window.sidebar.addressField
        XCTAssertEqual(field.textField.stringValue, expected)
        XCTAssertEqual(field.display.security, .loopback)

        // Even in the narrowest sidebar the first thing visible is the real host.
        window.splitController.splitView.setPosition(SidebarLayout.widthRange.lowerBound, ofDividerAt: 0)
        window.sidebar.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(field.textField.stringValue.hasPrefix("http://127.0.0.1"))
        XCTAssertFalse(field.textField.stringValue.contains("@"))
        XCTAssertFalse(field.textField.stringValue.contains("mybank"))
        try await saveScreenshot("40-userinfo-narrow-sidebar")
        XCTAssertEqual(tab.url?.query(), "x=1")
        XCTAssertEqual(tab.url?.fragment(), "frag")
    }

    func testHTTPSDisplayHidesUserinfoAndKeepsTheRest() {
        let url = URL(string: "https://www.mybank.example:\(password)@attacker.example:8443/login/a?b=1&c=%40#top")!
        let display = AddressDisplay.make(url: url, hasOnlySecureContent: true)
        XCTAssertEqual(display.text, "attacker.example:8443/login/a?b=1&c=%40#top")
        XCTAssertEqual(display.security, .secure)
        XCTAssertEqual(AddressDisplay.make(url: URL(string: "https://user@example.com/")!, hasOnlySecureContent: true).text,
                       "example.com")
        XCTAssertEqual(AddressDisplay.make(url: URL(string: "https://example.com/p@th?q=a@b")!, hasOnlySecureContent: true).text,
                       "example.com/p@th?q=a@b", "an @ outside the authority is ordinary content")
        XCTAssertEqual(AddressDisplay.make(url: URL(string: "http://u:p@host.test/x")!, hasOnlySecureContent: false).text,
                       "http://host.test/x")
    }

    func testCredentialsAreNeverWrittenToTheLibraryOrSessionState() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(userinfoURL("/page/landed"))
        try await waitForLoad(tab, title: "Page landed")
        let id = tab.nodeID
        try await wait("page recorded") { self.browser.state.nodes[id]?.url == self.server.url("/page/landed") }
        XCTAssertEqual(browser.state.nodes[id]?.url?.absoluteString, "http://127.0.0.1:\(server.port)/page/landed")

        browser.flushSessionSaves()
        browser.saveSessionNow(id)
        let saved = try browser.store.sessionState(for: id)
        if let saved { XCTAssertNil(saved.range(of: Data(password.utf8)), "saved history has no credentials") }
        XCTAssertNil(saved, "a history holding userinfo is not saved")

        // Keep it, archive it: every copy of the address is clean.
        try browser.tryPerform([.keepTab(id)])
        try browser.tryPerform([.setHomeURL(id, URL(string: userinfoURL("/home"))!)])
        XCTAssertEqual(browser.state.nodes[id]?.homeURL?.absoluteString, "http://127.0.0.1:\(server.port)/home")
        try browser.tryPerform([.unkeepTab(id)])
        window.closeNode(id)
        XCTAssertTrue(browser.state.archiveEntries(in: window.profileID).allSatisfy { $0.url?.hasUserInfo != true })

        browser.shutDown()
        XCTAssertFalse(try libraryHolds(password), "the library file holds no password")
        XCTAssertFalse(try libraryHolds("mybank"), "the library file holds no user name")
        try openBrowser()
        window = browser.openWindow()
    }

    func testNormalReloadAndHistoryStillWorkAfterUserinfoIsDropped() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(tab, title: "Page one")
        try typeAddress(userinfoURL("/page/two"))
        try await waitForLoad(tab, title: "Page two")
        try typeAddress(server.url("/page/three").absoluteString)
        try await waitForLoad(tab, title: "Page three")
        XCTAssertTrue(tab.canGoBack)
        tab.reload()
        try await wait("reloaded") { !tab.isLoading && self.server.count("/page/three") == 2 }
        tab.goBack()
        try await waitForLoad(tab, title: "Page two")
        XCTAssertEqual(tab.addressDisplay.text, "http://127.0.0.1:\(server.port)/page/two")

        // A history without userinfo is saved and restored with its back list.
        let other = try XCTUnwrap(window.newTab(url: server.url("/page/plain")))
        try await waitForLoad(other, title: "Page plain")
        try typeAddress(server.url("/page/plain-2").absoluteString)
        try await waitForLoad(other, title: "Page plain-2")
        browser.saveSessionNow(other.nodeID)
        XCTAssertNotNil(try browser.store.sessionState(for: other.nodeID))
        try relaunch()
        let restored = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(restored, title: "Page plain-2")
        XCTAssertTrue(restored.canGoBack)
        XCTAssertFalse(try libraryHolds(password))
    }

    func testCredentialsStillAuthenticateTheNavigationTheyWereTypedFor() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(userinfoURL("/auth", user: "robin:open-sesame"))
        try await waitForLoad(tab, title: "Authorized robin")
        XCTAssertEqual(tab.addressDisplay.text, "http://127.0.0.1:\(server.port)/auth")

        // Opened as a new tab (launch argument, command-click, drop) it authenticates the same way.
        let second = try XCTUnwrap(window.newTab(url: URL(string: userinfoURL("/auth", user: "kim:pw"))!))
        try await waitForLoad(second, title: "Authorized kim")
        try await wait("recorded") { self.browser.state.nodes[second.nodeID]?.url == self.server.url("/auth") }
        XCTAssertFalse(try libraryHolds("open-sesame"))
        XCTAssertFalse(try libraryHolds("kim:pw"))
        XCTAssertEqual(server.requests.filter { $0.path == "/auth" && $0.authorization != nil }.count, 2)
    }
}

/// A finished download is quarantined so Gatekeeper treats it as web content, but the record it
/// leaves on disk must never carry the `user:password@` credentials from the address it came from.
/// These tests check the record Loon hands to the quarantine writer through the test recorder; the
/// real writer, which adds a system LaunchServices record, runs in `PackagedAppTests`' downloads.
@MainActor
final class DownloadQuarantineTests: ShellTestCase {
    private let password = "synthetic-secret-7f3a"

    private func text(_ properties: [String: Any], _ key: String) -> String? {
        guard let value = properties[key] else { return nil }
        if let url = value as? URL { return url.absoluteString }
        return value as? String ?? "\(value)"
    }

    /// The record every download's finish writes. Built from a source and page URL that carry
    /// `user:password@` credentials, it still names only the clean host.
    func testQuarantineRecordDropsUserinfoFromSourceAndPageURLs() throws {
        let source = URL(string: "http://robin:\(password)@127.0.0.1:\(server.port)/file?name=creds.pdf")!
        let page = URL(string: "http://robin:\(password)@127.0.0.1:\(server.port)/file-link?name=creds.pdf")!
        XCTAssertTrue(source.hasUserInfo)
        XCTAssertTrue(page.hasUserInfo)

        let properties = DownloadCenter.quarantineProperties(sourceURL: source, pageURL: page)

        let data = try XCTUnwrap(text(properties, kLSQuarantineDataURLKey as String), "the record names the source")
        let origin = try XCTUnwrap(text(properties, kLSQuarantineOriginURLKey as String), "the record names the page")
        XCTAssertEqual(data, source.removingUserInfo.absoluteString)
        XCTAssertEqual(origin, page.removingUserInfo.absoluteString)
        for field in [data, origin] {
            XCTAssertFalse(field.contains(password), "the quarantine record holds no password")
            XCTAssertFalse(field.contains("robin"), "the quarantine record holds no user name")
            XCTAssertFalse(field.contains("@"), "the quarantine record holds no userinfo")
        }
    }

    /// A download driven all the way through WebKit hands the writer the record `DownloadCenter` built
    /// from that download's own source and page addresses, without their `user:password@` part.
    /// WebKit already hands a download over without userinfo, so the test puts credentials on the
    /// held download's addresses itself before letting it finish.
    func testARealDownloadIsQuarantinedAsLoonWithoutUserinfo() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/file-link?name=receipt.pdf&mode=slow").absoluteString)
        try await waitForLoad(tab, title: "File Link")
        try await click(elementID: "dl", in: tab)
        try await wait("download held mid-transfer") {
            self.server.isHolding("receipt.pdf") && self.item(named: "receipt.pdf")?.partialURL != nil
        }
        let download = try XCTUnwrap(item(named: "receipt.pdf"))
        let source = try XCTUnwrap(download.sourceURL)
        let page = try XCTUnwrap(tab.url)
        func withCredentials(_ url: URL) throws -> URL {
            let credentialed = try XCTUnwrap(URL(string: url.absoluteString.replacingOccurrences(
                of: "http://", with: "http://robin:\(password)@")))
            XCTAssertTrue(credentialed.hasUserInfo)
            return credentialed
        }
        download.sourceURL = try withCredentials(source)
        download.pageURL = try withCredentials(page)
        server.release("receipt.pdf")
        try await waitForDownload("receipt.pdf", .finished)

        let destination = try XCTUnwrap(download.destination, "the finished file")
        let call = try XCTUnwrap(quarantineCalls.first { $0.file == destination }, "the finished file is quarantined")
        XCTAssertTrue(call.fileExisted, "quarantined under its final name")
        XCTAssertEqual(call.text(kLSQuarantineAgentNameKey), "Loon")
        XCTAssertEqual(call.text(kLSQuarantineTypeKey), kLSQuarantineTypeWebDownload as String)
        XCTAssertEqual(call.text(kLSQuarantineDataURLKey), source.absoluteString)
        XCTAssertEqual(call.text(kLSQuarantineOriginURLKey), page.absoluteString)
        for field in call.properties.values.map({ "\($0)" }) {
            XCTAssertFalse(field.contains(password), "the quarantine record holds no password")
            XCTAssertFalse(field.contains("robin"), "the quarantine record holds no user name")
            XCTAssertFalse(field.contains("@"), "the quarantine record holds no userinfo")
        }
    }

    /// A file the writer cannot quarantine is never handed over: the download fails and neither the
    /// file nor its partial copy stays in the folder.
    func testADownloadThatCannotBeQuarantinedFailsAndLeavesNoFile() async throws {
        browser.downloads.quarantineWriteOverride = { _, _ in throw CocoaError(.fileWriteUnknown) }
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/file-link?name=refused.pdf").absoluteString)
        try await waitForLoad(tab, title: "File Link")
        try await click(elementID: "dl", in: tab)
        try await wait("download failed") {
            if case .failed = self.item(named: "refused.pdf")?.state { return true }
            return false
        }

        XCTAssertNil(item(named: "refused.pdf")?.destination)
        XCTAssertEqual(try downloadedFiles(), [], "no file and no partial copy")
        XCTAssertEqual(shelfRows().first?.hasPrefix("refused.pdf|Failed"), true)
    }

    /// The app's own launch path keeps the real LaunchServices writer: only tests set the seam.
    func testTheAppsDownloadCenterUsesTheRealQuarantineWriter() throws {
        XCTAssertNil(DownloadCenter(directory: downloadsDirectory).quarantineWriteOverride)
        let data = dataDirectory.appending(path: "app-default", directoryHint: .isDirectory)
        let app = try BrowserApplication(dataDirectory: data, downloadsDirectory: data.appending(path: "Downloads"),
                                         hidden: true)
        defer { app.shutDown() }
        XCTAssertNil(app.downloads.quarantineWriteOverride)
        XCTAssertNotNil(browser.downloads.quarantineWriteOverride, "the test's own browser records instead")
    }
}

/// A download belongs to the profile of the tab that started it.
@MainActor
final class DownloadProfileTests: ShellTestCase {
    private func rows(in target: BrowserWindowController) -> [String] { shelfRows(in: target) }

    private func names(in target: BrowserWindowController) -> Set<String> {
        Set(rows(in: target).map { String($0.split(separator: "|")[0]) })
    }

    /// Opens `path` in the window's selected tab and clicks its link.
    private func startDownload(_ query: String, in target: BrowserWindowController) async throws -> BrowserTab {
        let tab: BrowserTab
        if let selected = target.selectedTab { tab = selected }
        else { tab = try XCTUnwrap(target.newTab()) }
        try typeAddress(server.url("/file-link?\(query)").absoluteString, in: target)
        try await waitForLoad(tab, title: "File Link")
        try await click(elementID: "dl", in: tab)
        return tab
    }

    func testEachWindowListsOnlyItsOwnProfilesDownloads() async throws {
        let personal = window.profileID
        let secondPersonal = browser.openWindow(space: window.spaceID)
        let work = browser.openWindow(space: window.spaceID)
        work.newProfile(nil)
        let workID = work.profileID
        XCTAssertNotEqual(workID, personal)
        work.newTab()
        secondPersonal.newTab()

        _ = try await startDownload("name=alpha-personal.pdf", in: window)
        try await waitForDownload("alpha-personal", .finished)
        _ = try await startDownload("name=beta-work.pdf", in: work)
        try await waitForDownload("beta-work", .finished)

        XCTAssertEqual(names(in: window), ["alpha-personal.pdf"])
        XCTAssertEqual(names(in: secondPersonal), ["alpha-personal.pdf"], "every window of the profile lists it")
        XCTAssertEqual(names(in: work), ["beta-work.pdf"])
        XCTAssertEqual(rows(in: work), ["beta-work.pdf|Just now"])
        XCTAssertEqual(rows(in: window).count, 1)
        XCTAssertEqual(item(named: "alpha-personal")?.profileID, personal)
        XCTAssertEqual(item(named: "beta-work")?.profileID, workID)

        // Progress, then an error row, each in its own profile only.
        let slowTab = try await startDownload("name=gamma-slow.bin&mode=slow", in: secondPersonal)
        try await wait("slow download started") {
            self.server.isHolding("gamma-slow.bin") && self.item(named: "gamma-slow")?.state == .inProgress
        }
        try await wait("progress row") { self.rows(in: self.window).contains { $0.hasPrefix("gamma-slow.bin|") } }
        XCTAssertEqual(item(named: "gamma-slow")?.state, .inProgress)
        XCTAssertTrue(rows(in: secondPersonal).contains { $0.hasPrefix("gamma-slow.bin|") && $0.hasSuffix("%") })
        XCTAssertFalse(names(in: work).contains("gamma-slow.bin"))

        _ = try await startDownload("name=delta-broken.bin&mode=broken", in: work)
        try await wait("failed download") {
            if case .failed = self.item(named: "delta-broken")?.state { return true }
            return false
        }
        XCTAssertTrue(rows(in: work).contains { $0.hasPrefix("delta-broken.bin|Failed") })
        XCTAssertFalse(names(in: window).contains("delta-broken.bin"))
        XCTAssertFalse(names(in: secondPersonal).contains("delta-broken.bin"))

        // Moving the downloading tab to the other profile does not move the download.
        let drag = try dragPasteboard(for: [slowTab.nodeID], from: secondPersonal)
        let section = work.sidebar.item(.section(.temporary))
        browser.confirmationHandler = { $0.kind == .crossProfileMove }
        XCTAssertTrue(acceptDrop(drag, item: section, index: 0, in: work))
        XCTAssertEqual(browser.state.profileID(ofNode: slowTab.nodeID), workID)
        XCTAssertEqual(item(named: "gamma-slow")?.profileID, personal, "the download keeps its original profile")
        server.release("gamma-slow.bin")
        try await waitForDownload("gamma-slow", .finished)
        XCTAssertTrue(rows(in: window).contains("gamma-slow.bin|Just now"))
        XCTAssertFalse(names(in: work).contains("gamma-slow.bin"))

        // Closing the downloading tab changes nothing either.
        let closing = try await startDownload("name=epsilon-slow.bin&mode=slow", in: window)
        try await wait("second slow download") {
            self.server.isHolding("epsilon-slow.bin") && self.item(named: "epsilon-slow")?.state == .inProgress
        }
        window.closeNode(closing.nodeID)
        XCTAssertEqual(item(named: "epsilon-slow")?.profileID, personal)
        XCTAssertTrue(names(in: window).contains("epsilon-slow.bin"))
        XCTAssertFalse(names(in: work).contains("epsilon-slow.bin"))
        server.release("epsilon-slow.bin")
        try await waitForDownload("epsilon-slow", .finished)

        // Switching the work window to a personal space shows personal downloads, and back.
        work.show(space: window.spaceID)
        XCTAssertEqual(work.profileID, personal)
        XCTAssertEqual(names(in: work), ["alpha-personal.pdf", "gamma-slow.bin", "epsilon-slow.bin"])
        XCTAssertEqual(item(named: "beta-work")?.profileID, workID, "the switch reassigned nothing")
        let workSpace = try XCTUnwrap(browser.state.spaces(in: workID).first)
        work.show(space: workSpace.id)
        XCTAssertEqual(work.profileID, workID)
        XCTAssertEqual(names(in: work), ["beta-work.pdf", "delta-broken.bin"])

        // The folder is shared; only the lists are per profile.
        XCTAssertEqual(try downloadedFiles().filter { !$0.hasPrefix(".") }.sorted(),
                       ["alpha-personal.pdf", "beta-work.pdf", "epsilon-slow.bin", "gamma-slow.bin"])
        window.showDownloads(nil)
        try await saveScreenshot("41-downloads-personal")
        window.shelf?.close(restoringFocus: false)
        try saveViewScreenshot("42-downloads-work", view: try XCTUnwrap(work.window?.contentView))
    }
}
