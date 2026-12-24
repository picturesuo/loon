// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Ready-made Boosts ship in the app, off until turned on, listed in Settings and offered in the site controls on
/// their site.
@MainActor
final class BoostPresetTests: ShellTestCase {
    static let appBoosts = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "App/Boosts", directoryHint: .isDirectory)

    override var boostPresets: URL? { Self.appBoosts }

    var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory.appending(path: "loon-boosts-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    func expect(_ expression: String, in tab: BrowserTab, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await waitAsync(expression, timeout: 5, file: file, line: line) {
            (try? await self.js("return " + expression, in: tab)) as? Bool == true
        }
    }

    func openPanel() throws -> SitePanelController {
        window.sidebar.addressField.securityIcon.performClick(nil)
        return try XCTUnwrap(window.sitePanel, "the site panel opened")
    }

    /// The ready-made Boosts are in the app, all off; Settings lists them under Ready-made, and a switch turns one on.
    func testReadyMadeBoostsWaitOffInSettings() async throws {
        XCTAssertEqual(browser.presets.map(\.shared.name),
                       ["Wide Pages", "Readable", "Hide Promoted Posts", "Just the Answers", "Hide Comments", "Hide Shorts"])
        XCTAssertEqual(browser.presets.map(\.shared.site),
                       ["github.com", "news.ycombinator.com", "reddit.com", "stackoverflow.com", "youtube.com", "youtube.com"])
        XCTAssertTrue(browser.state.boosts.isEmpty, "nothing is on until turned on")
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.appBoosts.path(percentEncoded: false))
        XCTAssertEqual(browser.presets.count, files.count, "every file the app ships passes the looks-only checks")

        let settings = SettingsWindowController.show(for: browser, pane: .boosts)
        let pane = try XCTUnwrap(settings.boostsIfShown)
        let rows = pane.readyMadeRows
        XCTAssertEqual(rows.count, 6)
        XCTAssertTrue(rows.allSatisfy { $0.enabled.state == .off })
        XCTAssertTrue(rows.allSatisfy { $0.edit.superview == nil }, "Edit is on the person's own Boosts")
        XCTAssertTrue(pane.yourRows.isEmpty)
        XCTAssertNotNil(pane.emptyTile.superview, "with none of their own, a tile says how to make one")
        let content = try XCTUnwrap(settings.window?.contentView)
        try saveViewScreenshot("boost-settings-ready-made", view: content)
        // The list may scroll past the window's bottom edge.
        if let last = rows.last { last.scrollToVisible(last.bounds) }
        try saveViewScreenshot("boost-settings-ready-made-end", view: content)

        let readable = try XCTUnwrap(rows.first { $0.titleLabel.stringValue == "Readable" })
        readable.enabled.performClick(nil)
        let added = try XCTUnwrap(browser.state.boosts.first)
        XCTAssertEqual(added.id, readable.id)
        XCTAssertEqual(added.source, .preset)
        XCTAssertTrue(added.enabled)
        XCTAssertEqual(added.look.font, "Charter")
        XCTAssertTrue(pane.readyMadeRows.elementsEqual(rows, by: ===), "a ready-made Boost keeps its place when on")
        XCTAssertEqual(readable.enabled.state, .on)
        XCTAssertTrue(pane.yourRows.isEmpty, "and is not listed among the person's own")
        try saveViewScreenshot("boost-settings-turned-on", view: content)
        XCTAssertEqual(readable.more.choiceTitles, ["Copy Link", "Save as File…"], "it can be shared, not deleted")

        readable.enabled.performClick(nil)
        XCTAssertFalse(browser.state.boosts.contains(where: \.enabled))
        XCTAssertEqual(readable.enabled.state, .off, "off in the same place")
    }

    /// Filtering Settings > Boosts keeps a kept Boost's row while the library changes, so the keyboard stays on it, and a
    /// filter that finds only ready-made Boosts lists them without saying nothing matched. The search field is there
    /// from ten of the person's own Boosts, when the list no longer fits the window.
    func testFilteredBoostSettingsKeepTheirRows() throws {
        func add(_ name: String) throws -> Boost {
            var boost = try XCTUnwrap(Boost(name: name, url: server.url("/page/one")))
            boost.css = "body { font-size: 20px }"
            try browser.tryPerform([.addBoost(boost)])
            return boost
        }
        let boost = try add("Big type")
        let settings = SettingsWindowController.show(for: browser, pane: .boosts)
        let pane = try XCTUnwrap(settings.boostsIfShown)
        for number in 2...9 { _ = try add("Boost \(number)") }
        XCTAssertEqual(pane.yourRows.count, 9)
        XCTAssertTrue(pane.filter.isHidden, "nine Boosts need no search field")
        _ = try add("Boost 10")
        XCTAssertFalse(pane.filter.isHidden, "ten do")
        try saveViewScreenshot("boost-settings-many", view: try XCTUnwrap(settings.window?.contentView))
        func search(_ text: String) {
            pane.filter.stringValue = text
            pane.reload()
        }

        search("big")
        let row = try XCTUnwrap(pane.yourRows.first)
        XCTAssertEqual(pane.yourRows.count, 1)
        XCTAssertTrue(pane.readyMadeRows.isEmpty)
        try browser.tryPerform([.switchBoost(boost.id, enabled: false)])
        XCTAssertTrue(pane.yourRows.first === row, "the row the keyboard may be in stays")
        XCTAssertEqual(row.enabled.state, .off)

        search("youtube")
        XCTAssertEqual(pane.readyMadeRows.map(\.titleLabel.stringValue), ["Hide Comments", "Hide Shorts"])
        XCTAssertTrue(pane.yours.isHidden)
        XCTAssertTrue(pane.noMatch.isHidden, "no word that nothing matched above the ones that do")
        search("nothing like this")
        XCTAssertTrue(pane.yours.isHidden && pane.readyMade.isHidden)
        XCTAssertFalse(pane.noMatch.isHidden)
    }

    /// On a ready-made Boost's own site, the site controls offer it; choosing it turns it on there.
    func testSiteControlsOfferTheSitesReadyMadeBoost() async throws {
        let presetFolder = folder.appending(path: "presets", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: presetFolder, withIntermediateDirectories: true)
        try Data(#"{"loonBoost": 1, "name": "Large Print", "site": "127.0.0.1", "about": "Bigger text.", "look": {"textSize": 24}}"#.utf8)
            .write(to: presetFolder.appending(path: "large-print.loonboost"))
        try Data(#"{"loonBoost": 1, "name": "Elsewhere", "site": "example.com", "look": {"textSize": 12}}"#.utf8)
            .write(to: presetFolder.appending(path: "elsewhere.loonboost"))
        browser.boostPresets = BoostPreset.load(from: presetFolder)
        let tab = try await openTab("/page/one", title: "Page one")
        let panel = try openPanel()
        let titles = panel.boostRow.choices().map(\.title)
        XCTAssertTrue(titles.contains("Ready-Made: Large Print"), "\(titles)")
        XCTAssertFalse(titles.contains("Ready-Made: Elsewhere"), "only this site's")
        XCTAssertTrue(panel.boostRow.choose("Ready-Made: Large Print"))
        try await expect("getComputedStyle(document.querySelector('p')).fontSize === '24px'", in: tab)
        XCTAssertEqual(browser.state.boosts.map(\.name), ["Large Print"])
        XCTAssertFalse(panel.boostRow.choices().map(\.title).contains("Ready-Made: Large Print"), "offered only while off the list")
    }
}
