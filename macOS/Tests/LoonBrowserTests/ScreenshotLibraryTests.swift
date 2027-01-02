// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest
@testable import LoonBrowser

/// The ask: whenever a screenshot is taken it goes into Loon's Library, in Media.
/// macOS saves each screenshot into the folder its Screenshot setting names and marks it as a screen capture;
/// Loon lists every one saved there while it runs. The tests watch a folder of their own, never the Desktop.
@MainActor
final class ScreenshotLibraryTests: ShellTestCase {
    private var folder: URL { dataDirectory.appending(path: "Screenshots", directoryHint: .isDirectory) }
    private var tray: TrayButton { window.sidebar.spaceBar.trayButton }
    /// The screenshots' pictures in view over the sidebar, oldest first.
    private var pictures: [FileHover] { window.hoveringFiles.filter { $0.window != nil } }

    override func setUp() async throws {
        try await super.setUp()
        Motion.reducedOverride = false
        // A picture never comes out under the pointer, so the pointer rests on the page whatever the real one does.
        RecentFilesController.pointerOverride = { window in NSPoint(x: window.frame.width - 40, y: window.frame.height / 2) }
    }

    override func tearDown() async throws {
        RecentFilesController.pointerOverride = nil
        Motion.reducedOverride = nil
        try await super.tearDown()
    }

    private func png(_ color: NSColor) throws -> Data {
        let image = NSImage(size: NSSize(width: 160, height: 100), flipped: false) { rect in
            color.setFill()
            rect.fill()
            return true
        }
        return try XCTUnwrap(BrowserWindowController.png(of: image))
    }

    /// Marks a file as macOS marks a screenshot: `kMDItemIsScreenCapture` true, as a binary property list in its
    /// extended attribute. These are the bytes macOS's own metadata call, MDItemSetAttributes, leaves on a file.
    private func markAsScreenshot(_ file: URL) throws {
        let value = try PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
        let written = value.withUnsafeBytes {
            setxattr(file.path(percentEncoded: false), ScreenshotWatcher.markerAttribute, $0.baseAddress, value.count, 0, 0)
        }
        XCTAssertEqual(written, 0, "the screenshot marker was written to \(file.lastPathComponent)")
    }

    func testEachScreenshotMacOSSavesJoinsTheFileLibraryOnce() async throws {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        // A screenshot taken an hour before Loon started is not one of this session's.
        let earlier = folder.appending(path: "Screenshot 2026-12-07 at 4.10.00 PM.png")
        try png(.systemGray).write(to: earlier)
        try markAsScreenshot(earlier)
        try files.setAttributes([.creationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: earlier.path(percentEncoded: false))
        _ = try await openTab("/field-notes", title: "Atlas field notes")
        browser.captureFolderOverride = folder
        window.capturePage(nil)
        try await wait("the page capture joined Files") { self.browser.captures.count == 1 }
        browser.watchScreenshots(in: folder)
        let watcher = try XCTUnwrap(browser.screenshotWatcher)
        try await wait("the first look in the folder") { watcher.lastLook != nil }

        // With its floating thumbnail on, macOS saves the screenshot elsewhere and then moves the finished file in.
        let staging = dataDirectory.appending(path: "Staging", directoryHint: .isDirectory)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        let first = "Screenshot 2026-12-07 at 5.22.19 PM.png"
        let snapshot = try await WindowSnapshot.png(of: window, appearance: NSAppearance(named: .darkAqua))
        try snapshot.write(to: staging.appending(path: first))
        try markAsScreenshot(staging.appending(path: first))
        try files.moveItem(at: staging.appending(path: first), to: folder.appending(path: first))
        try await wait("the screenshot moved into the folder is listed") { self.browser.screenshots.count == 1 }
        XCTAssertEqual(browser.screenshots.first?.file.lastPathComponent, first)
        try await wait("the File Library button to say something new arrived") { self.window.sidebar.spaceBar.trayButton.hasUnseen }

        window.library.show(.media)
        let grid = try XCTUnwrap(window.shelf?.view.grid)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let latest = try XCTUnwrap(grid.item(at: IndexPath(item: 0, section: 0)) as? LibraryTile)
        try await wait("the saved window screenshot has a thumbnail") { latest.tileView.showsPicture }
        XCTAssertEqual(window.shelf?.items.first?.name, first)
        try await saveScreenshot("session-files", appearance: .darkAqua)
        window.shelf?.close(restoringFocus: false)

        // A picture that is not a screenshot is passed over, and a screenshot marked after its file landed is still seen.
        try png(.systemBlue).write(to: folder.appending(path: "Holiday.png"))
        let second = "Screenshot 2026-12-07 at 5.23.02 PM.png"
        try png(.systemPurple).write(to: folder.appending(path: second))
        let landed = try XCTUnwrap(files.attributesOfItem(atPath: folder.appending(path: second).path(percentEncoded: false))[.creationDate] as? Date)
        try await wait("a look that saw the unmarked file") { (watcher.lastLook ?? .distantPast) > landed }
        XCTAssertEqual(browser.screenshots.count, 1, "an unmarked file is not a screenshot")
        try markAsScreenshot(folder.appending(path: second))
        try await wait("the screenshot marked in place is listed") { self.browser.screenshots.count == 2 }

        // Renaming a screenshot in the folder keeps it one entry, under its new name.
        try files.moveItem(at: folder.appending(path: first), to: folder.appending(path: "Pricing page.png"))
        try await wait("the rename is followed") {
            self.browser.screenshots.contains { $0.file.lastPathComponent == "Pricing page.png" }
        }
        XCTAssertEqual(browser.screenshots.map(\.file.lastPathComponent).sorted(), ["Pricing page.png", second].sorted())

        // One list, newest first: screenshots and the page capture together, the earlier screenshot and the holiday
        // picture left out.
        let expected = [second, "Pricing page.png", "Atlas field notes.png"]
        window.library.show(.media)
        let shelf = try XCTUnwrap(window.shelf)
        XCTAssertEqual(shelf.items.map(\.name), expected)
        XCTAssertFalse(window.sidebar.spaceBar.trayButton.hasUnseen, "opening the Library shows what was new")
        XCTAssertEqual(shelf.items.first.map { $0.status(exists: $0.fileExists) }, "Just now")
        let tile = try XCTUnwrap(shelf.view.grid.item(at: IndexPath(item: 0, section: 0)) as? LibraryTile)
        try await wait("the tile's short name") { tile.tileView.shownName == "Screenshot 2026-12-07 at 5.23.02 PM" }
        XCTAssertTrue(tile.tileView.accessibilityLabel()?.hasPrefix("Screenshot 2026-12-07 at 5.23.02 PM, screenshot, Just now, ") == true,
                      tile.tileView.accessibilityLabel() ?? "no label")
        let listed = shelf.items.map(\.id)
        shelf.close(restoringFocus: false)
        let recent = window.recentFilesList
        recent.show()
        XCTAssertEqual(recent.rowStates().map(\.id), listed, "the recent files list the same files in the same order")
        recent.hide()

        // A screenshot was taken outside any profile, so another profile's Library lists it too, without the first
        // profile's capture.
        _ = try XCTUnwrap(window.createProfile())
        XCTAssertEqual(ShelfController.items(for: window).map(\.name), [second, "Pricing page.png"])
    }

    // MARK: On its way into the File Library

    private func watchFolder() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        browser.watchScreenshots(in: folder)
        let watcher = try XCTUnwrap(browser.screenshotWatcher)
        try await wait("the first look in the folder") { watcher.lastLook != nil }
    }

    private func takeScreenshots(_ shots: (name: String, color: NSColor)...) async throws {
        let count = browser.screenshots.count + shots.count
        for shot in shots {
            let file = folder.appending(path: shot.name)
            try png(shot.color).write(to: file)
            try markAsScreenshot(file)
        }
        try await wait("the new screenshots to be found") { self.browser.screenshots.count == count }
    }

    /// The ask: a screenshot shows over the Downloads button for about a second before it goes in, and two taken close
    /// together both land.
    func testTwoScreenshotsHoverOverTheButtonForASecondAndBothGoIn() async throws {
        try await watchFolder()
        try await takeScreenshots(("First.png", .systemOrange), ("Second.png", .systemTeal))
        try await wait("both pictures") { self.pictures.count == 2 }
        let shown = Date(), first = try XCTUnwrap(pictures.first), second = try XCTUnwrap(pictures.last)
        let root = try XCTUnwrap(window.sidebar.contentView)
        root.layoutSubtreeIfNeeded()
        let button = tray.convert(tray.bounds, to: nil)
        for picture in [first, second] {
            let frame = picture.convert(picture.bounds, to: nil)
            XCTAssertGreaterThan(frame.minY, button.maxY, "it is above the button")
            XCTAssertLessThan(frame.minY - button.maxY, 30, "and close to it")
            XCTAssertEqual(frame.minX, button.minX, accuracy: 0.5)
            XCTAssertTrue(root.convert(root.bounds, to: nil).contains(frame), "all of it is in the sidebar")
        }
        XCTAssertNotEqual(first.frame.minY, second.frame.minY, "each can be seen")
        XCTAssertFalse(tray.hasUnseen, "nothing has gone in yet")

        for picture in [first, second] {
            try await wait("a picture to go in") { picture.layer?.animation(forKey: FileHover.landingAnimationKey) != nil }
            let layer = try XCTUnwrap(picture.layer)
            let landing = try XCTUnwrap(layer.animation(forKey: FileHover.landingAnimationKey) as? CAAnimationGroup)
            let shrink = try XCTUnwrap(landing.animations?.first as? CABasicAnimation)
            // Core Animation itself says where the layer ends up.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.transform = try XCTUnwrap(shrink.toValue as? CATransform3D)
            let end = layer.convert(layer.bounds, to: tray.layer)
            layer.transform = CATransform3DIdentity
            CATransaction.commit()
            XCTAssertEqual(end.midX, tray.bounds.midX, accuracy: 0.5, "it goes into the middle of the button")
            XCTAssertEqual(end.midY, tray.bounds.midY, accuracy: 0.5, "it goes into the middle of the button")
            XCTAssertLessThan(end.width, tray.bounds.width)
        }
        XCTAssertGreaterThan(Date().timeIntervalSince(shown), 0.7, "they stayed for about a second")
        try await wait("both pictures to be gone") { self.pictures.isEmpty }
        XCTAssertTrue(tray.hasUnseen, "the button says something new is in it")
        window.recentFilesList.show()
        XCTAssertEqual(window.recentFilesList.items.map(\.name), ["Second.png", "First.png"])
    }

    /// The ask: with Reduce Motion on, the picture shows and goes without travel.
    func testWithReduceMotionThePictureShowsAndGoesWithoutMoving() async throws {
        Motion.reducedOverride = true
        try await watchFolder()
        try await takeScreenshots(("Still.png", .systemOrange))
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

    /// The ask: with the sidebar hidden, nothing comes out over the page.
    func testWithTheSidebarHiddenNothingComesOut() async throws {
        window.sidebarItem.isCollapsed = true
        try await watchFolder()
        try await takeScreenshots(("Hidden.png", .systemOrange))
        XCTAssertEqual(window.hoveringFiles, [])
        XCTAssertFalse(window.peek.isShown)
        XCTAssertTrue(tray.hasUnseen, "the button says so once the sidebar is back")
    }

    /// A screenshot already seen in the recent files is not news: opening them takes its picture away, and one that
    /// arrives while they are open is listed there at once.
    func testTheOpenRecentFilesTakeThePicturesPlace() async throws {
        try await watchFolder()
        try await takeScreenshots(("Before.png", .systemOrange))
        try await wait("the picture") { self.pictures.count == 1 }
        window.recentFilesList.show()
        XCTAssertEqual(pictures, [])
        try await takeScreenshots(("During.png", .systemTeal))
        XCTAssertEqual(window.hoveringFiles, [])
        XCTAssertEqual(window.recentFilesList.items.map(\.name), ["During.png", "Before.png"])
        window.recentFilesList.hide()
        XCTAssertFalse(tray.hasUnseen)
    }
}

/// Loon looks for screenshots where macOS saves them: the folder chosen in the Screenshot app's Options, or the
/// Desktop when none was chosen.
final class ScreenshotLocationTests: XCTestCase {
    func testScreenshotsAreLookedForWhereMacOSSavesThem() throws {
        let suite = "loon-tests-screencapture-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let home = URL(filePath: "/Users/example", directoryHint: .isDirectory)
        XCTAssertEqual(ScreenshotLocation.folder(defaults: defaults, home: home),
                       URL(filePath: "/Users/example/Desktop", directoryHint: .isDirectory))
        defaults.set("/Users/example/Pictures/Screenshots", forKey: "location")
        XCTAssertEqual(ScreenshotLocation.folder(defaults: defaults, home: home),
                       URL(filePath: "/Users/example/Pictures/Screenshots", directoryHint: .isDirectory))
        defaults.set("~/Pictures/Shots", forKey: "location")
        XCTAssertEqual(ScreenshotLocation.folder(defaults: defaults, home: home),
                       URL(filePath: "/Users/example/Pictures/Shots", directoryHint: .isDirectory),
                       "a path kept with a tilde is under the same home")
    }

    /// The ask: a screenshot taken while Loon is open shows up in that session's Files list. The copy it was said of
    /// had been started with a home folder of its own (`CFFIXED_USER_HOME`), looked on that home's Desktop and
    /// listed nothing, because macOS saves on the account's Desktop whatever home an app was started with.
    /// scripts/test.sh starts every run the same way.
    func testTheAccountsDesktopIsWatchedWhenLoonIsStartedWithAnotherHome() throws {
        let entry = try XCTUnwrap(getpwnam(NSUserName()), "the account in the user database")
        let account = URL(filePath: String(cString: entry.pointee.pw_dir), directoryHint: .isDirectory)
        let started = FileManager.default.homeDirectoryForCurrentUser
        guard started.standardizedFileURL.path != account.standardizedFileURL.path else {
            throw XCTSkip("run through scripts/test.sh, which starts the test with a home folder of its own")
        }
        let suite = "loon-tests-screencapture-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ScreenshotLocation.folder(defaults: defaults).standardizedFileURL.path,
                       account.appending(path: "Desktop").standardizedFileURL.path)
        defaults.set("~/Pictures/Shots", forKey: "location")
        XCTAssertEqual(ScreenshotLocation.folder(defaults: defaults).standardizedFileURL.path,
                       account.appending(path: "Pictures/Shots").standardizedFileURL.path)
    }
}
