// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit
import XCTest
@testable import LoonBrowser

/// The ask: "when you make downloads, I want it to pop out for a few seconds and showcase to the user that the download
/// has been there". A finished download's picture pops out over the File Library button, as a new screenshot's does, for
/// a few seconds, then goes into it. It never takes the keyboard or a click, and never sits under the pointer. The
/// downloads are real ones from the fixture server.
@MainActor
final class DownloadHoverTests: ShellTestCase {
    private var tray: TrayButton { window.sidebar.spaceBar.trayButton }
    /// The downloads' pictures in view over the sidebar, oldest first.
    private var pictures: [FileHover] { window.hoveringFiles.filter { $0.window != nil } }
    private var center: DownloadCenter { browser.downloads }

    override func setUp() async throws {
        try await super.setUp()
        Motion.reducedOverride = false
        // The pointer rests on the page, away from the sidebar, whatever the real one does.
        RecentFilesController.pointerOverride = { window in NSPoint(x: window.frame.width - 40, y: window.frame.height / 2) }
    }

    override func tearDown() async throws {
        // Its web view would keep the test profile's data store in use, which WebKit then refuses to delete.
        host = nil
        RecentFilesController.pointerOverride = nil
        Motion.reducedOverride = nil
        try await super.tearDown()
    }

    private var host: BrowserTab?

    /// The page the downloads start from, opened once.
    private func openHost() async throws -> BrowserTab {
        if let host { return host }
        let tab = try await openTab("/page/notes", title: "Page notes")
        host = tab
        return tab
    }

    /// Starts each download at once from a page, as a site's links do, and returns them once adopted.
    private func download(_ paths: String...) async throws -> [DownloadCenter.Item] {
        let tab = try await openHost()
        let web = try XCTUnwrap(tab.webView)
        let center = center, profile = window.profileID, count = center.items.count
        for path in paths {
            web.startDownload(using: URLRequest(url: server.url(path))) { download in
                _ = MainActor.assumeIsolated { center.adopt(download, profileID: profile, pageURL: nil) }
            }
        }
        try await wait("the downloads to start") { center.items.count == count + paths.count }
        return Array(center.items.suffix(paths.count))
    }

    private func frame(_ view: NSView) -> NSRect { view.convert(view.bounds, to: nil) }

    /// The ask's main case, with a download that is done almost as soon as it starts: its picture pops out just above
    /// the button, stays a few seconds without the button's dot, then goes in and the dot shows.
    func testAQuickDownloadPopsOutOverTheButtonForAFewSecondsThenGoesIn() async throws {
        _ = try await openHost()
        let responder = window.window?.firstResponder
        let item = try await download("/picture")[0]
        try await wait("the picture to pop out") { self.pictures.count == 1 }
        let shown = Date(), picture = try XCTUnwrap(pictures.first)
        XCTAssertEqual(item.state, .finished)
        XCTAssertEqual(picture.id, item.id)
        let root = try XCTUnwrap(window.sidebar.contentView)
        root.layoutSubtreeIfNeeded()
        let button = frame(tray), out = frame(picture)
        XCTAssertGreaterThan(out.minY, button.maxY, "it is above the button")
        XCTAssertLessThan(out.minY - button.maxY, 30, "and close to it")
        XCTAssertEqual(out.minX, button.minX, accuracy: 0.5)
        XCTAssertTrue(frame(root).contains(out), "all of it is in the sidebar")
        // The fixture picture is 64 by 40 pixels, smaller than an icon, so it is drawn 72 points wide at its own shape.
        XCTAssertEqual(picture.image?.size, NSSize(width: 72, height: 45), "it shows the downloaded picture, big enough to see")
        XCTAssertFalse(tray.hasUnseen, "the dot waits for it")
        try await saveScreenshot("download-pops-out")

        XCTAssertTrue(window.window?.firstResponder === responder, "the keyboard stays where it was")
        XCTAssertFalse(picture.acceptsFirstResponder)
        let content = try XCTUnwrap(window.window?.contentView)
        let middle = content.convert(NSPoint(x: out.midX, y: out.midY), from: nil)
        let hit = try XCTUnwrap(content.hitTest(middle), "a click there reaches what is under it")
        XCTAssertFalse(hit === picture || hit.isDescendant(of: picture))

        try await wait("it to go in") { picture.layer?.animation(forKey: FileHover.landingAnimationKey) != nil }
        let stayed = Date().timeIntervalSince(shown)
        XCTAssertGreaterThan(stayed, 2.8, "it stayed a few seconds: 3, where a screenshot stays 1")
        try await wait("it to be gone") { self.pictures.isEmpty }
        XCTAssertTrue(tray.hasUnseen, "the button says something new is in it")
        XCTAssertTrue(window.window?.firstResponder === responder)
    }

    /// Several downloads at once each pop out, each newer one higher and on top, in a pile that grows no higher than
    /// `pileTop` steps. A file that is no picture shows its type's icon. Each goes in, and the dot shows after.
    func testSeveralDownloadsAtOncePileUpAndEachGoesIn() async throws {
        let names = (1...5).map { "/file?name=report-\($0).bin" }
        _ = try await download(names[0], names[1], names[2], names[3], names[4])
        try await wait("all five to pop out") { self.pictures.count == 5 }
        let root = try XCTUnwrap(window.sidebar.contentView)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(pictures.map(\.step), [0, 1, 2, 3, 3])
        let bottoms = pictures.map { frame($0).minY }
        XCTAssertEqual(bottoms[1] - bottoms[0], FileHover.pileStep, accuracy: 0.5)
        XCTAssertEqual(bottoms[4], bottoms[3], accuracy: 0.5, "the pile stops growing")
        XCTAssertEqual(bottoms[4] - bottoms[0], 30, accuracy: 0.5, "three steps of 10 points at most")
        let order = pictures.compactMap { root.subviews.firstIndex(of: $0) }
        XCTAssertEqual(order, order.sorted(), "each newer one over the one before")
        for picture in pictures {
            XCTAssertEqual(picture.image?.size, NSSize(width: FileHover.iconSide, height: FileHover.iconSide), "a file type's icon")
            XCTAssertTrue(frame(root).contains(frame(picture)))
        }
        XCTAssertFalse(tray.hasUnseen)
        try await saveScreenshot("downloads-pile-up")
        try await wait("all of them to go in") { self.pictures.isEmpty }
        XCTAssertTrue(tray.hasUnseen)
        XCTAssertEqual(window.hoveringFiles, [])
    }

    /// A download that fails or is cancelled saved nothing: nothing pops out and the dot stays off.
    func testADownloadThatFailsOrIsCancelledPopsNothingOut() async throws {
        let broken = try await download("/file?name=broken.png&mode=broken")[0]
        try await wait("the broken download to fail") { if case .failed = broken.state { true } else { false } }
        let slow = try await download("/file?name=slow.zip&mode=slow")[0]
        try await wait("the slow download running") { self.server.isHolding("slow.zip") && slow.state == .inProgress }
        center.cancel(slow)
        XCTAssertEqual(slow.state, .cancelled)
        server.release("slow.zip")
        XCTAssertEqual(window.hoveringFiles, [])
        XCTAssertFalse(tray.hasUnseen)
    }

    /// With the sidebar hidden, nothing comes out over the page; the dot says so once the sidebar is back.
    func testWithTheSidebarHiddenNothingPopsOut() async throws {
        _ = try await openHost()
        window.sidebarItem.isCollapsed = true
        let item = try await download("/picture")[0]
        try await wait("the download to finish") { item.state == .finished }
        XCTAssertEqual(window.hoveringFiles, [])
        XCTAssertFalse(window.peek.isShown)
        XCTAssertTrue(tray.hasUnseen)
    }

    /// With Reduce Motion on, the picture shows and goes without travel.
    func testWithReduceMotionThePictureShowsAndGoesWithoutMoving() async throws {
        Motion.reducedOverride = true
        _ = try await download("/picture")
        try await wait("the picture") { self.pictures.count == 1 }
        let picture = try XCTUnwrap(pictures.first)
        var moved = false
        try await wait("the picture to go") {
            let motions = (picture.layer?.animationKeys() ?? []).compactMap { picture.layer?.animation(forKey: $0) }
            moved = moved || motions.contains { ($0 as? CABasicAnimation)?.keyPath != "opacity" }
            return self.pictures.isEmpty
        }
        XCTAssertFalse(moved)
        XCTAssertTrue(tray.hasUnseen)
    }

    /// The pointer never has a picture under it: with the pointer already where one would pop out, it does not come out
    /// and the dot shows at once; one that is out goes in as soon as the pointer comes onto it.
    func testThePictureNeverSitsUnderThePointer() async throws {
        let button = tray.convert(tray.bounds, to: nil)
        RecentFilesController.pointerOverride = { _ in NSPoint(x: button.minX + 10, y: button.maxY + FileHover.aboveButton + 10) }
        let first = try await download("/picture")[0]
        var cameOut = false
        try await wait("the first to go straight in") {
            cameOut = cameOut || !self.pictures.isEmpty
            return first.state == .finished && self.window.hoveringFiles.isEmpty && self.tray.hasUnseen
        }
        XCTAssertFalse(cameOut, "nothing came out under the pointer")

        window.markDownloadsSeen()
        RecentFilesController.pointerOverride = { window in NSPoint(x: window.frame.width - 40, y: window.frame.height / 2) }
        _ = try await download("/file?name=notes.txt")
        try await wait("the second to pop out") { self.pictures.count == 1 }
        let picture = try XCTUnwrap(pictures.first), shown = Date()
        let nsWindow = try XCTUnwrap(window.window)
        let onto = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseEntered, location: frame(picture).origin, modifierFlags: [],
                                                         timestamp: 0, windowNumber: nsWindow.windowNumber, context: nil,
                                                         eventNumber: 0, trackingNumber: 0, userData: nil))
        picture.mouseEntered(with: onto)
        XCTAssertNotNil(picture.layer?.animation(forKey: FileHover.landingAnimationKey), "it goes in at once")
        try await wait("it to be gone") { self.pictures.isEmpty }
        XCTAssertLessThan(Date().timeIntervalSince(shown), 3, "before its 3 seconds were up")
        XCTAssertTrue(tray.hasUnseen)
    }
}

/// A page in full screen covers the window: a download then pops nothing out over it.
@MainActor
final class DownloadHoverFullScreenTests: WebKitVideoTestCase {
    func testADownloadDuringAFullScreenVideoPopsNothingOut() async throws {
        let tab = try await openVideo(), page = try XCTUnwrap(tab.webView)
        let video = try await goFullScreen(page)
        let center = browser.downloads, profile = window.profileID
        page.startDownload(using: URLRequest(url: server.url("/picture"))) { download in
            _ = MainActor.assumeIsolated { center.adopt(download, profileID: profile, pageURL: nil) }
        }
        try await wait("the download to finish") { center.items.first?.state == .finished }
        XCTAssertEqual(window.hoveringFiles, [])
        XCTAssertTrue(window.sidebar.spaceBar.trayButton.hasUnseen, "the dot says so")
        _ = try await js("await document.exitFullscreen()", in: tab)
        try await waitForTheEnd(of: page, in: video)
    }
}
