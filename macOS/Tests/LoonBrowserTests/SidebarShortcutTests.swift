// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Focus Sidebar: real pages that cancel the shortcut still cannot take the browser command.
@MainActor
final class SidebarShortcutTests: ShortcutTestCase {
    func testWebKit() async throws { try await checkShortcuts() }

    func testChromium() async throws {
        ChromiumShutdown.registerOnce()
        let runtime = try XCTUnwrap(ProcessInfo.processInfo.environment["LOON_CHROMIUM_RUNTIME"])
        ChromiumEngine.runtimeFolder = URL(filePath: runtime, directoryHint: .isDirectory)
        let id = try XCTUnwrap(window.createProfile(engine: .chromium))
        profileIDs.insert(id.rawValue)
        window.newTab()
        try await checkShortcuts()
    }

    private func checkShortcuts() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/editor").absoluteString)
        try await waitForLoad(tab, title: "Page editor")
        try await waitForPaint(tab)
        let page = try XCTUnwrap(tab.pageView)
        let watch = """
            window.seen = [];
            addEventListener('keydown', event => {
                window.seen.push(event.code);
                if (!window.passSpace || event.metaKey) event.preventDefault();
            }, true);
            return true;
            """
        _ = try await page.runScript(watch, arguments: [:])
        installMenu(for: window)
        window.focusShownPage()
        try await expectPress(49, .maskControl, performs: [])
        try await expectPress(1, [.maskAlternate, .maskCommand], performs: ["Focus Sidebar"])
        XCTAssertTrue(window.window?.firstResponder === window.sidebar.outlineView)
        let seen = try await page.runScript("return window.seen", arguments: [:])
        XCTAssertEqual(seen as? [String], ["Space"])
        try await expectPress(1, [.maskAlternate, .maskCommand], performs: ["Focus Sidebar"])
        XCTAssertTrue(window.window?.firstResponder === page.keyView)

        _ = try await page.runScript("window.passSpace = true; return true", arguments: [:])
        try await expectPress(49, .maskControl, performs: ["Focus Sidebar"])
        XCTAssertTrue(window.window?.firstResponder === window.sidebar.outlineView)
        let after = try await page.runScript("return window.seen", arguments: [:])
        XCTAssertEqual(after as? [String], ["Space", "Space"])

        let appID = NodeID()
        try browser.tryPerform([.addWebApp(id: appID, url: server.url("/app?\(server.port)"), title: "Fixture App",
                                           at: Location(.kept(window.profileID)))])
        let appWindow = try XCTUnwrap(browser.openAppWindow(appID))
        let app = try XCTUnwrap(appWindow.tab)
        try await waitForLoad(app, title: "Fixture App")
        try await waitForPaint(app)
        let view = try XCTUnwrap(app.pageView)
        _ = try await view.runScript(watch, arguments: [:])
        installMenu(for: appWindow)
        XCTAssertTrue(appWindow.window!.makeFirstResponder(view.keyView))
        try await expectPress(1, [.maskAlternate, .maskCommand], in: appWindow, performs: [])
        let appKeys = try await view.runScript("return window.seen", arguments: [:])
        XCTAssertEqual(appKeys as? [String], ["KeyS"])
    }
}
