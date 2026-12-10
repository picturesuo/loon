// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Sound and video from the sidebar, as in Arc (the Arc comparison's media-controls part): a row whose page plays sound
/// shows a speaker that mutes it, the row menu has Mute Tab, rows show the camera and microphone in use, and a strip at
/// the sidebar's foot plays, pauses and shows a page out of view. The fixtures play silence, so the runs make no noise.
/// While the display sleeps, WebKit leaves an `<audio>` element in these hidden windows at its first frame and the
/// element tests time out, so run them with the display awake (`caffeinate -u -d`).
@MainActor
final class MediaControlsTests: ShellTestCase {
    override func setUp() async throws {
        try await super.setUp()
        browser.mediaWatch.interval = 0.3
    }

    /// Opens `path` in a new tab and clicks its Play button, a real click and so a user gesture.
    private func openAndPlay(_ path: String) async throws -> BrowserTab {
        let tab = try XCTUnwrap(window.newTab(url: server.url(path)))
        try await waitForLoad(tab)
        try await click(elementID: "play", in: tab)
        return tab
    }

    private func media(of tab: BrowserTab) -> [String]? {
        window.sidebar.rowStates().first { $0.id == tab.nodeID }?.media
    }

    private func clip(_ property: String, in tab: BrowserTab) async throws -> Bool? {
        try await js("return document.getElementById('clip').\(property)", in: tab) as? Bool
    }

    func testTheSpeakerMutesAPagesMediaThroughItsSiteUntilUnmuted() async throws {
        let tab = try await openAndPlay("/media-loop/one")
        try await wait("the speaker") { self.media(of: tab) == ["Mute Tab"] }
        try await saveScreenshot("media-speaker")

        try XCTUnwrap(cell(of: tab)).speakerButton.performClick(nil)
        try await wait("the muted speaker") { self.media(of: tab) == ["Unmute Tab"] }
        XCTAssertTrue(tab.isMuted)
        let muted = try await clip("muted", in: tab)
        XCTAssertEqual(muted, true, "the page's own clip is muted")
        try await saveScreenshot("media-muted")

        // Another page of the same site, played after the navigation, starts muted.
        tab.load(server.url("/media-loop/two"))
        try await waitForLoad(tab, title: "Media two")
        try await click(elementID: "play", in: tab)
        try await waitAsync("the next page's clip to be muted") { (try? await self.clip("muted", in: tab)) == true }
        XCTAssertEqual(media(of: tab), ["Unmute Tab"])
        // The page unmuting itself is muted again.
        _ = try await js("document.getElementById('clip').muted = false", in: tab)
        try await waitAsync("the clip muted again") { (try? await self.clip("muted", in: tab)) == true }

        // A muted page that plays still never sleeps.
        let other = try XCTUnwrap(window.newTab(url: server.url("/page/other")))
        try await waitForLoad(other)
        browser.pageSleep.now = { Date().addingTimeInterval(3_600) }
        let protection = await browser.pageSleep.protection(of: tab.nodeID, trigger: .pressure)
        XCTAssertEqual(protection, .mediaPlaying)
        browser.pageSleep.now = Date.init

        try performContextMenu("Unmute Tab", for: tab.nodeID)
        try await waitAsync("the clip unmuted") { (try? await self.clip("muted", in: tab)) == false }
        XCTAssertFalse(tab.isMuted)
        try performContextMenu("Mute Tab", for: tab.nodeID)
        try await waitAsync("the clip muted from the menu") { (try? await self.clip("muted", in: tab)) == true }
        try performContextMenu("Unmute Tab", for: tab.nodeID)

        _ = try await js("document.getElementById('clip').pause()", in: tab)
        try await wait("the speaker to go") { self.media(of: tab) == [] }
    }

    func testAWebAudioPageSaysMutingCannotSilenceIt() async throws {
        let tab = try await openAndPlay("/web-audio")
        try await wait("the speaker") { self.media(of: tab) == ["Mute Tab"] }
        let speaker = try XCTUnwrap(cell(of: tab)).speakerButton
        try await wait("the Web Audio note") { speaker.toolTip?.contains("Web Audio") == true }
        XCTAssertEqual(speaker.toolTip, NodeCellView.speakerHelp(muted: false, unmutable: true))
        speaker.performClick(nil)
        try await wait("the muted speaker") { self.media(of: tab) == ["Unmute Tab"] }
        XCTAssertEqual(speaker.toolTip, NodeCellView.speakerHelp(muted: true, unmutable: true))
        _ = try await js("await window.audioContext.close()", in: tab)
    }

    func testTheStripPlaysPausesAndShowsAPageOutOfView() async throws {
        let strip = window.sidebar.nowPlaying
        let first = try await openAndPlay("/media-loop/first")
        try await wait("first plays") { first.playsSound }
        XCTAssertTrue(strip.isHidden, "a page on screen is not in the strip")

        let reading = try XCTUnwrap(window.newTab(url: server.url("/page/reading")))
        try await waitForLoad(reading)
        try await wait("the strip") { !strip.isHidden && strip.nodeID == first.nodeID }
        XCTAssertEqual(strip.titleLabel.stringValue, "Media first")
        XCTAssertTrue(strip.countLabel.isHidden)
        XCTAssertEqual(strip.playPauseButton.toolTip, "Pause")
        try await saveScreenshot("media-strip")

        strip.playPauseButton.performClick(nil)
        try await waitAsync("the clip paused") { (try? await self.clip("paused", in: first)) == true }
        try await wait("Play") { strip.playPauseButton.toolTip == "Play" }
        XCTAssertFalse(strip.isHidden, "a page Loon paused stays in the strip")
        strip.playPauseButton.performClick(nil)
        try await waitAsync("the clip playing again") { (try? await self.clip("paused", in: first)) == false }
        try await wait("Pause") { strip.playPauseButton.toolTip == "Pause" }

        // A second page out of view: the strip shows the one that started last and counts the other.
        let second = try await openAndPlay("/media-loop/second")
        try await wait("second plays") { second.playsSound }
        window.select(node: reading.nodeID)
        try await wait("the newest page and a count") {
            strip.nodeID == second.nodeID && !strip.countLabel.isHidden && strip.countLabel.stringValue == "+1"
        }
        try await saveScreenshot("media-strip-two")

        strip.showButton.performClick(nil)
        XCTAssertEqual(window.selectedNodeID, second.nodeID, "Show brings the page up")
        try await wait("the strip to show the other page") { strip.nodeID == first.nodeID && strip.countLabel.isHidden }

        _ = try await js("document.getElementById('clip').pause()", in: first)
        try await wait("the strip to go") { strip.isHidden }
        _ = try await js("document.getElementById('clip').pause()", in: second)
    }

    func testRowsShowTheCameraAndMicrophoneThePageUses() async throws {
        let tab = try XCTUnwrap(window.newTab(url: server.url("/page/call")))
        try await waitForLoad(tab)
        XCTAssertEqual(media(of: tab), [])
        // WebKit holds camera requests until a page is in a visible window, so the states come through the seam.
        tab.captureStateOverride = (camera: .active, microphone: .active)
        try await wait("both glyphs") { self.media(of: tab) == ["Using camera", "Using microphone"] }
        XCTAssertTrue(cell(of: tab)?.accessibilityLabel()?.hasSuffix("using camera, using microphone") == true)
        try await saveScreenshot("media-capture")
        tab.captureStateOverride = (camera: .none, microphone: .muted)
        try await wait("the paused microphone") { self.media(of: tab) == ["Microphone paused"] }
        tab.captureStateOverride = (camera: .none, microphone: .none)
        try await wait("no glyphs") { self.media(of: tab) == [] }
    }
}
