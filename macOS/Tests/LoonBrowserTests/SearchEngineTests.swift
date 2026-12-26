// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// People choose, per profile, which engine their typed searches go to, in Settings › General: eight named engines or
/// an https address of their own with %s, which is refused with a reason otherwise. The address field
/// and the launcher of a window search with its profile's engine, the launcher's search row names it, and an
/// address given at launch with --search-template still overrides every profile's.
///
/// Searches to the named engines go through a loopback proxy that refuses every host and records which one each
/// tab asked for, and a search meant for the fixture server is sent only once the window is seen to search there,
/// so nothing leaves this Mac.
@MainActor
final class SearchEngineTests: ShellTestCase {
    /// Whether the browser opens the way `--search-template` opens it, with every search sent to the fixture server.
    private var searchesWithLaunchTemplate = false

    override var searchTemplate: String? { searchesWithLaunchTemplate ? super.searchTemplate : nil }

    private var proxy: CheckProxy?

    override func tearDown() async throws {
        for id in browser?.state.profiles.keys.map({ $0 }) ?? [] {
            browser?.existingContext(for: id)?.profile.dataStore.proxyConfigurations = []
        }
        proxy?.stop()
        try await super.tearDown()
    }

    // MARK: Helpers

    /// Settings › General, opened from `target` as ⌘, opens it there.
    private func general(from target: BrowserWindowController) throws -> GeneralSettingsPane {
        target.showSettings(pane: .general)
        let general = try XCTUnwrap(SettingsWindowController.shared(for: browser)).general
        _ = general.view
        return general
    }

    /// The tile of `profile`, the window's when nil.
    private func tile(in general: GeneralSettingsPane, of profile: ProfileID? = nil) throws -> BoostMenuTile {
        try XCTUnwrap(general.searchEngineTile(for: profile ?? window.profileID), "the profile has its tile")
    }

    /// Picks `title` in a tile's menu, as a click on it does.
    private func pick(_ title: String, in tile: BoostMenuTile, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(tile.choose(title), "\(title) is offered", file: file, line: line)
    }

    /// The engine menu as the tile shows it: each title, the chosen one marked with a leading ✓.
    private func ticks(in tile: BoostMenuTile) -> [String] {
        tile.choicesMenu().items.filter { !$0.isSeparatorItem }.map { ($0.state == .on ? "✓ " : "") + $0.title }
    }

    private func chosen(in tile: BoostMenuTile) -> String? {
        ticks(in: tile).first { $0.hasPrefix("✓") }
    }

    /// A second profile with its own window.
    private func otherProfileWindow() throws -> BrowserWindowController {
        let other = ProfileID(), space = SpaceID()
        try browser.tryPerform([.createProfile(id: other, name: "Work", firstSpaceID: space, firstSpaceName: "Desk")])
        profileIDs.insert(other.rawValue)
        let work = browser.openWindow(space: space)
        work.newTab()
        return work
    }

    /// Sends every page request of the windows' profiles to a proxy that refuses them all.
    private func routeThroughRefusingProxy(_ windows: [BrowserWindowController]) throws -> CheckProxy {
        let proxy = try CheckProxy(allow: ["nothing.invalid"])
        self.proxy = proxy
        let route = try XCTUnwrap(BackgroundCheck.proxy(port: proxy.port))
        for target in windows { BackgroundCheck.route(target.context, through: route) }
        return proxy
    }

    /// Waits until `tab`'s request was refused by the proxy and returns the address the tab asked for.
    private func searchedAddress(of tab: BrowserTab, host: String, proxy: CheckProxy,
                                 file: StaticString = #filePath, line: UInt = #line) async throws -> String? {
        try await wait("the proxy to refuse \(host)", file: file, line: line) { proxy.lines.contains("refused \(host):443") }
        return try await refusedAddress(of: tab, file: file, line: line)
    }

    /// Waits until `tab` shows that its request failed and returns the address it asked for.
    private func refusedAddress(of tab: BrowserTab, file: StaticString = #filePath, line: UInt = #line) async throws -> String? {
        try await wait("the tab to show the failed load", file: file, line: line) { tab.pageError != nil }
        guard case .navigationFailed(let url, _, _, _) = tab.pageError else { return nil }
        return url?.absoluteString
    }

    private func launcher(of target: BrowserWindowController, typing text: String) throws -> CommandBarController {
        if target.commandBar?.isOpen != true { target.showCommandBar(nil) }
        let bar = try XCTUnwrap(target.commandBar)
        bar.setQuery(text)
        return bar
    }

    /// The title of the launcher's row that searches for what `target`'s launcher was given.
    private func searchRowTitle(of target: BrowserWindowController, typing text: String) throws -> String? {
        try launcher(of: target, typing: text).rows.first { $0.kind == .searchWeb }?.rowTitle
    }

    // MARK: Addresses

    /// A little window on a fixture page of the window's profile, and its tab.
    private func openLittleWindow() async throws -> (LittleWindowController, BrowserTab) {
        let little = try XCTUnwrap(browser.openLittleWindow(url: server.url("/page/little"))), tab = try XCTUnwrap(little.tab)
        try await waitForLoad(tab, title: "Page little")
        return (little, tab)
    }

    /// Shows a page at `address` in `tab`, then presses Return in its address field, after replacing `old` with `new`
    /// there when an edit is given.
    private func pressReturn(on address: String, replacing edit: (old: String, new: String)? = nil,
                             in tab: BrowserTab, field: AddressField) async throws {
        let url = try XCTUnwrap(URL(string: address))
        try XCTUnwrap(tab.webView).loadSimulatedRequest(URLRequest(url: url), responseHTML: "<title>Private</title><h1>Private page</h1>")
        try await waitForLoad(tab, title: "Private")
        field.focus()
        XCTAssertEqual("https://" + field.stringValue, address, "the field hides the scheme")
        let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView)
        if let edit {
            let range = (editor.string as NSString).range(of: edit.old)
            XCTAssertNotEqual(range.location, NSNotFound, "\(edit.old) is in the address")
            editor.insertText(edit.new, replacementRange: range)
        }
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    /// Intent: ⌘L then Return opens the page's own address and never searches for it (docs/privacy.md, Searches), in
    /// a browser window's address field and in a little window's.
    func testReturnOnThePagesUneditedAddressOpensItInFullAndSearchesNothing() async throws {
        let tab = try await openTab("/page/seed", title: "Page seed")
        let (little, littleTab) = try await openLittleWindow()
        let proxy = try routeThroughRefusingProxy([window])

        try await pressReturn(on: "https://intranet/hr/salaries?id=7", in: tab, field: window.sidebar.addressField)
        let reopened = try await searchedAddress(of: tab, host: "intranet", proxy: proxy)
        XCTAssertEqual(reopened, "https://intranet/hr/salaries?id=7")
        try await saveScreenshot("return-on-unedited-address")

        try await pressReturn(on: "https://nas.local/files", in: littleTab, field: little.addressField)
        let littleReopened = try await searchedAddress(of: littleTab, host: "nas.local", proxy: proxy)
        XCTAssertEqual(littleReopened, "https://nas.local/files", "not over plain http")
        try saveViewScreenshot("return-on-unedited-address-little", view: try XCTUnwrap(little.window?.contentView))
        XCTAssertEqual(Set(proxy.lines), ["refused intranet:443", "refused nas.local:443"], "no search engine was asked")
    }

    /// Intent: an edit of the page's address that keeps its host opens over https and is never searched for
    /// (docs/privacy.md, Searches), in a browser window's address field and in a little window's.
    func testReturnOnThePagesEditedAddressOpensTheEditOverHTTPSAndSearchesNothing() async throws {
        let tab = try await openTab("/page/seed", title: "Page seed")
        let (little, littleTab) = try await openLittleWindow()
        let proxy = try routeThroughRefusingProxy([window])

        try await pressReturn(on: "https://intranet/hr/salaries?id=7", replacing: ("7", "8"), in: tab, field: window.sidebar.addressField)
        let opened = try await refusedAddress(of: tab)
        try await saveScreenshot("return-on-edited-address")
        XCTAssertEqual(opened, "https://intranet/hr/salaries?id=8")

        try await pressReturn(on: "https://nas.local/files", replacing: ("files", "photos"), in: littleTab, field: little.addressField)
        let littleOpened = try await refusedAddress(of: littleTab)
        try saveViewScreenshot("return-on-edited-address-little", view: try XCTUnwrap(little.window?.contentView))
        XCTAssertEqual(littleOpened, "https://nas.local/photos", "not over plain http")
        XCTAssertEqual(Set(proxy.lines), ["refused intranet:443", "refused nas.local:443"], "no search engine was asked")
    }

    // MARK: Choosing

    func testEachProfileSearchesWithItsOwnEngineFromTheAddressFieldAndTheLauncher() async throws {
        let home = try XCTUnwrap(window)
        let work = try otherProfileWindow()
        let homeName = try XCTUnwrap(browser.state.profiles[home.profileID]?.name)
        let general = try self.general(from: home)
        XCTAssertEqual(general.searchEngineTiles.map(\.tile.label), [homeName, "Work"], "a tile for each profile, named after it")
        let homeTile = try tile(in: general, of: home.profileID), workTile = try tile(in: general, of: work.profileID)
        XCTAssertEqual(ticks(in: homeTile), ["✓ Google", "DuckDuckGo", "Bing", "Brave Search", "Ecosia", "Kagi", "Startpage",
                                             "Perplexity", "Custom…"], "a profile that chose nothing searches with Google")

        pick("DuckDuckGo", in: homeTile)
        XCTAssertEqual(chosen(in: workTile), "✓ Google", "the other profile still searches with Google")
        pick("Kagi", in: workTile)
        XCTAssertEqual(browser.store.searchEngine(for: home.profileID), .duckDuckGo)
        XCTAssertEqual(browser.store.searchEngine(for: work.profileID), .kagi)
        XCTAssertEqual(chosen(in: homeTile), "✓ DuckDuckGo")
        XCTAssertEqual([homeTile.value, workTile.value], ["DuckDuckGo", "Kagi"], "each tile names its profile's engine")

        XCTAssertEqual(try searchRowTitle(of: home, typing: "loon birds"), "Search DuckDuckGo for “loon birds”")
        home.commandBar?.close(restoringFocus: false)
        XCTAssertEqual(try searchRowTitle(of: work, typing: "loon birds"), "Search Kagi for “loon birds”")

        let proxy = try routeThroughRefusingProxy([home, work])
        // The launcher's search row opens a new tab in the work window.
        let bar = try XCTUnwrap(work.commandBar)
        let searchRow = try XCTUnwrap(bar.rows.firstIndex { $0.kind == .searchWeb })
        bar.moveSelection(by: -bar.rows.count)
        bar.moveSelection(by: searchRow)
        XCTAssertEqual(bar.selectedEntry?.kind, .searchWeb)
        bar.activateSelection()
        let workTab = try XCTUnwrap(work.selectedTab)
        let workSearch = try await searchedAddress(of: workTab, host: "kagi.com", proxy: proxy)
        XCTAssertEqual(workSearch, "https://kagi.com/search?q=loon%20birds")

        let homeTab = try XCTUnwrap(home.selectedTab)
        try typeAddress("loon birds", in: home)
        let homeSearch = try await searchedAddress(of: homeTab, host: "duckduckgo.com", proxy: proxy)
        XCTAssertEqual(homeSearch, "https://duckduckgo.com/?q=loon%20birds")
        XCTAssertEqual(Set(proxy.lines), ["refused kagi.com:443", "refused duckduckgo.com:443"],
                       "each window asked for its own profile's engine and nothing else")

        // A window answers for its profile only while its browser is open.
        let homeProfile = home.profileID, workProfile = work.profileID
        // The next launch opens with no proxy, so no tab may be left to load a search there; the launcher's tab was
        // saved with its search address.
        try browser.tryPerform([.closeTab(workTab.nodeID), .closeTab(homeTab.nodeID)])
        try relaunch()
        XCTAssertEqual(browser.requireContext(for: homeProfile).addressInput.searchTemplate, SearchEngine.duckDuckGo.template,
                       "the choice is kept for the next launch")
        XCTAssertEqual(browser.requireContext(for: workProfile).addressInput.searchTemplate, SearchEngine.kagi.template)
    }

    func testACustomAddressIsUsedOnlyWhenItIsHTTPSWithThePlaceholderAndOtherwiseSaysWhy() async throws {
        let general = try self.general(from: window)
        try pick("Custom…", in: tile(in: general))
        let prompt = try XCTUnwrap(general.customSearchEnginePrompt, "Custom… asks for an address")
        XCTAssertEqual(chosen(in: try tile(in: general)), "✓ Google", "the engine in use stays chosen while the address is asked for")
        func enter(_ text: String) {
            prompt.field.stringValue = text
            prompt.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: prompt.field))
        }
        XCTAssertEqual(prompt.field.stringValue, "", "with a named engine chosen the field starts empty")
        XCTAssertFalse(prompt.useButton.isEnabled)
        XCTAssertEqual(prompt.reason.stringValue, SearchEngine.CustomAddressProblem.empty.description)

        enter("http://find.test/search?q=%s")
        XCTAssertFalse(prompt.useButton.isEnabled, "an http address is refused")
        XCTAssertEqual(prompt.reason.stringValue, SearchEngine.CustomAddressProblem.notHTTPS.description)
        // Drawn offscreen, the alert's background stays light in the dark look, which would hide its text.
        prompt.alert.window.appearance = NSAppearance(named: .aqua)
        try saveViewScreenshot("search-engine-custom-refused", view: try XCTUnwrap(prompt.alert.window.contentView))
        prompt.confirm()
        XCTAssertEqual(browser.store.searchEngine(for: window.profileID), .google, "a refused address changes nothing")

        enter("https://find.test/search")
        XCTAssertFalse(prompt.useButton.isEnabled, "an address without %s is refused")
        XCTAssertEqual(prompt.reason.stringValue, SearchEngine.CustomAddressProblem.noPlaceholder.description)

        enter("https://find.test/search?q=%s")
        XCTAssertTrue(prompt.useButton.isEnabled)
        XCTAssertEqual(prompt.reason.stringValue, "Searches will go to find.test.")
        try saveViewScreenshot("search-engine-custom-accepted", view: try XCTUnwrap(prompt.alert.window.contentView))
        prompt.confirm()

        XCTAssertEqual(browser.store.searchEngine(for: window.profileID).template, "https://find.test/search?q=%s")
        XCTAssertEqual(chosen(in: try tile(in: general)), "✓ Custom (find.test)…")
        XCTAssertEqual(try searchRowTitle(of: window, typing: "loon birds"), "Search find.test for “loon birds”")
        window.commandBar?.close(restoringFocus: false)

        let proxy = try routeThroughRefusingProxy([window])
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress("loon birds", in: window)
        let searched = try await searchedAddress(of: tab, host: "find.test", proxy: proxy)
        XCTAssertEqual(searched, "https://find.test/search?q=loon%20birds")

        try pick("Custom (find.test)…", in: tile(in: general))
        let again = try XCTUnwrap(general.customSearchEnginePrompt)
        XCTAssertEqual(again.field.stringValue, "https://find.test/search?q=%s", "the address in use is there to edit")
    }

    func testAPrivateWindowSearchesWithTheEngineOfTheProfileItWasOpenedFrom() throws {
        try pick("Ecosia", in: tile(in: general(from: window)))
        try performMenu("File", "New Private Window")
        let privateWindow = try XCTUnwrap(browser.privateBrowsers.last?.windows.first)
        XCTAssertEqual(privateWindow.context.addressInput.searchTemplate, SearchEngine.ecosia.template)
        let fromPrivate = try general(from: privateWindow)
        XCTAssertEqual(chosen(in: try tile(in: fromPrivate)), "✓ Ecosia")

        try pick("Brave Search", in: tile(in: fromPrivate))
        XCTAssertEqual(browser.store.searchEngine(for: window.profileID), .braveSearch, "the opening profile's engine changed")
        XCTAssertEqual(window.context.addressInput.searchTemplate, SearchEngine.braveSearch.template)
        XCTAssertEqual(privateWindow.context.addressInput.searchTemplate, SearchEngine.braveSearch.template)
    }

    func testASearchTemplateGivenAtLaunchOverridesEveryProfilesEngine() async throws {
        searchesWithLaunchTemplate = true
        try relaunch()
        window.newTab()
        try pick("Perplexity", in: tile(in: general(from: window)))
        XCTAssertEqual(browser.store.searchEngine(for: window.profileID), .perplexity, "the choice is still kept")
        XCTAssertEqual(try searchRowTitle(of: window, typing: "alpha"), "Search the web for “alpha”",
                       "the launch address has no engine to name")
        window.commandBar?.close(restoringFocus: false)
        // Without the override this search would go to Perplexity itself, over the network.
        guard window.context.addressInput.searchTemplate == searchTemplate else {
            return XCTFail("the window searches with \(window.context.addressInput.searchTemplate), not the launch address")
        }
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress("alpha")
        try await waitForLoad(tab, title: "Page search")
        XCTAssertEqual(server.requests.last { $0.path == "/page/search" }?.query, "q=alpha")
    }
}
