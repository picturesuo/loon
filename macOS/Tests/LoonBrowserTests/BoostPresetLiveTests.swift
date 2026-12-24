// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Each ready-made Boost is checked on its live site before it ships. This probe opens each preset's real site,
/// signed out, in a hidden window, turns the preset on through the site controls as a person would, and checks that
/// something its hidden parts match was on the page and is hidden now, and that each look it claims was not on the
/// page and is now.
/// It reaches the public sites, which change without Loon changing, so it runs only with `LOON_LIVE_PRESETS=1`,
/// before a release or a change to the presets. With `LOON_TEST_ARTIFACTS` set it keeps a before and after picture
/// of each. `BoostPresetProbeTests` shows on a local page that the same check rejects a Boost that changes nothing.
@MainActor
final class BoostPresetLiveTests: ShellTestCase {
    override var boostPresets: URL? { BoostPresetTests.appBoosts }
    override var searchTemplate: String? { nil }

    /// A page of each preset's site that shows what the preset changes, signed out.
    static let pages = [
        "youtube-hide-shorts": "https://www.youtube.com/results?search_query=pasta+recipe",
        "youtube-hide-comments": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
        "hacker-news-readable": "https://news.ycombinator.com/",
        "reddit-hide-promoted": "https://www.reddit.com/r/AskReddit/",
        "github-wide-pages": "https://github.com/swiftlang/swift/issues/86000",
        "stack-overflow-focus": "https://stackoverflow.com/questions/11227809",
    ]

    /// Each look a preset's CSS or look settings claim, as a named script returning true once the page shows it.
    static let looks: [String: [(String, String)]] = [
        "hacker-news-readable": [
            ("Charter titles", "getComputedStyle(document.querySelector('.titleline a')).fontFamily.includes('Charter')"),
            ("16 px titles", "getComputedStyle(document.querySelector('.titleline a')).fontSize === '16px'"),
            ("centred column", """
                (box => box.width <= 860 && Math.abs(box.left - (document.documentElement.clientWidth - box.right)) <= 2)(
                  document.querySelector('#hnmain').getBoundingClientRect())
                """),
            ("amber tint", "getComputedStyle(document.documentElement, '::after').backgroundColor.startsWith('rgba(255, 173, 51,')"),
        ],
        "github-wide-pages": [
            ("wide content", "document.querySelector('[class*=\"contentContainer__\"]').getBoundingClientRect().width > 1280"),
        ],
        "stack-overflow-focus": [
            ("full-width answers", """
                (bar => { const box = getComputedStyle(bar.parentElement);
                  return bar.getBoundingClientRect().width >= bar.parentElement.clientWidth
                    - parseFloat(box.paddingLeft) - parseFloat(box.paddingRight) - 1 })(document.querySelector('#mainbar'))
                """),
        ],
    ]

    func testEachReadyMadeBoostOnItsLiveSite() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LOON_LIVE_PRESETS"] == "1", "reaches public websites")
        XCTAssertEqual(Set(browser.presets.map(\.file)), Set(Self.pages.keys), "every preset has a live page")
        // Wide enough that GitHub's and Stack Overflow's columns stop growing before the page does, as on a desktop.
        window.window?.setContentSize(NSSize(width: 1800, height: 1000))
        var report = [String: Any]()
        for preset in browser.presets {
            // Each site is its own check: one site that changed or turned the probe away leaves the others checked.
            let url = try XCTUnwrap(Self.pages[preset.file].flatMap(URL.init(string:)))
            let tab = try XCTUnwrap(window.newTab(url: url))
            do {
                report[preset.file] = try await checkPreset(preset, on: tab, at: url, looks: Self.looks[preset.file] ?? [])
            } catch {
                report[preset.file] = ["url": url.absoluteString, "title": tab.title, "failed": "\(error)"]
                try? await saveScreenshot("live-\(preset.file)-failed")
            }
            if browser.state.boosts.contains(where: { $0.id == preset.id }) { try browser.tryPerform([.deleteBoost(preset.id)]) }
            window.close(tab)
        }
        if let directory = artifactsDirectory() {
            try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                .write(to: directory.appending(path: "live-presets.json"))
        }
    }
}

/// The live probe's check on a local page that never changes: it passes a ready-made Boost that works, and fails one
/// whose effect never reaches the page, so a pass on the live sites means the presets worked there.
@MainActor
final class BoostPresetProbeTests: ShellTestCase {
    static let looks = [("28 px text", "getComputedStyle(document.querySelector('p')).fontSize === '28px'")]

    /// This test's ready-made Boosts: one for the local fixture site that hides its links and sets its text to 28 px.
    var presets: URL!
    override var boostPresets: URL? { presets }

    override func setUp() async throws {
        // The browser reads its ready-made Boosts as it starts, in the setUp below.
        presets = FileManager.default.temporaryDirectory.appending(path: "loon-probe-presets-\(UUID().uuidString)",
                                                                  directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: presets, withIntermediateDirectories: true)
        try Data(#"{"loonBoost": 1, "name": "Fixture", "site": "127.0.0.1", "hidden": ["a"], "look": {"textSize": 28}}"#.utf8)
            .write(to: presets.appending(path: "fixture.loonboost"))
        try await super.setUp()
    }

    override func tearDown() async throws {
        try await super.tearDown()
        try? FileManager.default.removeItem(at: presets)
    }

    func testTheProbePassesABoostThatWorks() async throws {
        let preset = try XCTUnwrap(browser.presets.first)
        let url = server.url("/page/one")
        let tab = try XCTUnwrap(window.newTab(url: url))
        let report = try await checkPreset(preset, on: tab, at: url, looks: Self.looks)
        XCTAssertEqual(report["visibleAfter"] as? [Int], [0])
    }

    func testTheProbeRejectsABoostWhoseEffectNeverReachesThePage() async throws {
        let preset = try XCTUnwrap(browser.presets.first)
        let url = server.url("/page/one")
        let tab = try XCTUnwrap(window.newTab(url: url))
        XCTExpectFailure("the Boost is switched back off before it can hide or restyle anything")
        _ = try? await checkPreset(preset, on: tab, at: url, looks: Self.looks, effectTimeout: 2) {
            try self.browser.tryPerform([.switchBoost(preset.id, enabled: false)])
        }
    }
}

extension ShellTestCase {
    /// Turns `preset` on in `tab` through the site controls and checks its effect: at least one element its hidden
    /// parts match showed before and none shows after (a selector may match nothing on the sampled page), and each
    /// of `looks` was not on the page before and is after. A script that returns nothing, a picture that cannot be
    /// taken, or any other error fails the test; `afterTurningOn` runs once the preset is on, for a check that
    /// undoes its effect.
    func checkPreset(_ preset: BoostPreset, on tab: BrowserTab, at url: URL, looks: [(String, String)],
                     effectTimeout: TimeInterval = 10, afterTurningOn: (() throws -> Void)? = nil) async throws -> [String: Any] {
        do {
            return try await checkPresetSteps(preset, on: tab, at: url, looks: looks, effectTimeout: effectTimeout,
                                              afterTurningOn: afterTurningOn)
        } catch {
            // A wait that timed out has already failed the test with its reason and throws CancellationError.
            if !(error is CancellationError) { XCTFail("\(preset.file) on \(url): \(error)") }
            throw error
        }
    }

    private func checkPresetSteps(_ preset: BoostPreset, on tab: BrowserTab, at url: URL, looks: [(String, String)],
                                  effectTimeout: TimeInterval, afterTurningOn: (() throws -> Void)?) async throws -> [String: Any] {
        // Video and post pages start playing on their own; a check plays no sound.
        tab.setMuted(true)
        try await wait("load of \(url)", timeout: 45) { !tab.isLoading && tab.committedNavigationCount > 0 }
        let selectors = preset.shared.hidden
        let strings = String(decoding: try JSONSerialization.data(withJSONObject: selectors), as: UTF8.self)
        let visible = "return \(strings).map(s => [...document.querySelectorAll(s)].filter(e => getComputedStyle(e).display !== 'none').length)"
        var before = [Int]()
        if !selectors.isEmpty {
            // A site's bot check can hold its page back for half a minute before the page draws its parts.
            try await waitAsync("\(preset.file): its hidden parts show on \(url)", timeout: 45) {
                before = (try? await self.js(visible, in: tab) as? [Int]) ?? []
                return before.count == selectors.count && before.reduce(0, +) > 0
            }
        }
        for (name, script) in looks {
            var shown: Bool?
            try await waitAsync("\(preset.file): the page has drawn what its \(name) changes", timeout: 45) {
                shown = try? await self.js("return " + script, in: tab) as? Bool
                return shown != nil
            }
            XCTAssertEqual(shown, false, "\(preset.file): no \(name) before it is on")
        }
        try await saveScreenshot("live-\(preset.file)-before")

        window.sidebar.addressField.securityIcon.performClick(nil)
        let panel = try XCTUnwrap(window.sitePanel)
        XCTAssertTrue(panel.boostRow.choose("Ready-Made: \(preset.shared.name)"), "\(preset.file) is offered on \(url.host() ?? "")")
        XCTAssertTrue(browser.state.boosts.contains { $0.id == preset.id && $0.enabled }, preset.file)
        panel.close()
        try afterTurningOn?()

        var after = [Int]()
        if !selectors.isEmpty {
            try await waitAsync("\(preset.file) hides its parts", timeout: effectTimeout) {
                after = (try? await self.js(visible, in: tab) as? [Int]) ?? []
                return after.count == selectors.count && after.allSatisfy { $0 == 0 }
            }
        }
        for (name, script) in looks {
            try await waitAsync("\(preset.file) shows its \(name)", timeout: effectTimeout) {
                (try? await self.js("return " + script, in: tab)) as? Bool == true
            }
        }
        try await saveScreenshot("live-\(preset.file)-after")
        return ["url": url.absoluteString, "title": tab.title, "selectors": selectors,
                "visibleBefore": before, "visibleAfter": after, "looksChecked": looks.map(\.0)]
    }
}
