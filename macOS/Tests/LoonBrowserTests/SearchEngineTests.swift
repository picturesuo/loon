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

    /// Picks `title` in one of the pane's pop-up menus, as a click on it does.
    private func pick(_ title: String, in popup: NSPopUpButton, file: StaticString = #filePath, line: UInt = #line) throws {
        let item = try XCTUnwrap(popup.item(withTitle: title), "\(title) is offered", file: file, line: line)
        popup.select(item)
        XCTAssertTrue(popup.sendAction(popup.action, to: popup.target), file: file, line: line)
    }

    /// The engine menu as the pane shows it: each title, the chosen one marked with a leading ✓.
    private func ticks(in general: GeneralSettingsPane) -> [String] {
        let popup = general.searchEnginePopup
        return popup.itemArray.filter { !$0.isSeparatorItem }.map { ($0 === popup.selectedItem ? "✓ " : "") + $0.title }
    }

    private func chosen(in general: GeneralSettingsPane) -> String? {
        ticks(in: general).first { $0.hasPrefix("✓") }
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

    /// Waits until `tab`'s search was refused by the proxy and returns the address the tab asked for.
    private func searchedAddress(of tab: BrowserTab, host: String, proxy: CheckProxy,
                                 file: StaticString = #filePath, line: UInt = #line) async throws -> String? {
        try await wait("the proxy to refuse \(host)", file: file, line: line) { proxy.lines.contains("refused \(host):443") }
        try await wait("the tab to show the failed search", file: file, line: line) { tab.pageError != nil }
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

    // MARK: Choosing

    func testEachProfileSearchesWithItsOwnEngineFromTheAddressFieldAndTheLauncher() async throws {
        let home = try XCTUnwrap(window)
        let work = try otherProfileWindow()
        let homeName = try XCTUnwrap(browser.state.profiles[home.profileID]?.name)
        let general = try self.general(from: home)
        XCTAssertEqual(general.searchProfilePopup.titleOfSelectedItem, homeName, "Settings opens on the window's profile")
        XCTAssertEqual(general.searchProfilePopup.itemTitles, [homeName, "Work"])
        XCTAssertEqual(ticks(in: general), ["✓ Google", "DuckDuckGo", "Bing", "Brave Search", "Ecosia", "Kagi", "Startpage",
                                            "Perplexity", "Custom…"], "a profile that chose nothing searches with Google")

        try pick("DuckDuckGo", in: general.searchEnginePopup)
        try pick("Work", in: general.searchProfilePopup)
        XCTAssertEqual(chosen(in: general), "✓ Google", "the other profile still searches with Google")
        try pick("Kagi", in: general.searchEnginePopup)
        XCTAssertEqual(browser.store.searchEngine(for: home.profileID), .duckDuckGo)
        XCTAssertEqual(browser.store.searchEngine(for: work.profileID), .kagi)
        XCTAssertEqual(chosen(in: try self.general(from: home)), "✓ DuckDuckGo")
        XCTAssertEqual(chosen(in: try self.general(from: work)), "✓ Kagi")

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
        try pick("Custom…", in: general.searchEnginePopup)
        let prompt = try XCTUnwrap(general.customSearchEnginePrompt, "Custom… asks for an address")
        XCTAssertEqual(chosen(in: general), "✓ Google", "the engine in use stays chosen while the address is asked for")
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
        XCTAssertEqual(chosen(in: general), "✓ Custom (find.test)…")
        XCTAssertEqual(try searchRowTitle(of: window, typing: "loon birds"), "Search find.test for “loon birds”")
        window.commandBar?.close(restoringFocus: false)

        let proxy = try routeThroughRefusingProxy([window])
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress("loon birds", in: window)
        let searched = try await searchedAddress(of: tab, host: "find.test", proxy: proxy)
        XCTAssertEqual(searched, "https://find.test/search?q=loon%20birds")

        try pick("Custom (find.test)…", in: general.searchEnginePopup)
        let again = try XCTUnwrap(general.customSearchEnginePrompt)
        XCTAssertEqual(again.field.stringValue, "https://find.test/search?q=%s", "the address in use is there to edit")
    }

    func testAPrivateWindowSearchesWithTheEngineOfTheProfileItWasOpenedFrom() throws {
        try pick("Ecosia", in: try general(from: window).searchEnginePopup)
        try performMenu("File", "New Private Window")
        let privateWindow = try XCTUnwrap(browser.privateBrowsers.last?.windows.first)
        XCTAssertEqual(privateWindow.context.addressInput.searchTemplate, SearchEngine.ecosia.template)
        let fromPrivate = try general(from: privateWindow)
        XCTAssertEqual(fromPrivate.searchProfilePopup.titleOfSelectedItem, browser.state.profiles[window.profileID]?.name,
                       "Settings opened from the private window shows the profile it was opened from")
        XCTAssertEqual(chosen(in: fromPrivate), "✓ Ecosia")

        try pick("Brave Search", in: fromPrivate.searchEnginePopup)
        XCTAssertEqual(browser.store.searchEngine(for: window.profileID), .braveSearch, "the opening profile's engine changed")
        XCTAssertEqual(window.context.addressInput.searchTemplate, SearchEngine.braveSearch.template)
        XCTAssertEqual(privateWindow.context.addressInput.searchTemplate, SearchEngine.braveSearch.template)
    }

    func testASearchTemplateGivenAtLaunchOverridesEveryProfilesEngine() async throws {
        searchesWithLaunchTemplate = true
        try relaunch()
        window.newTab()
        try pick("Perplexity", in: try general(from: window).searchEnginePopup)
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
