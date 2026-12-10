// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest
@testable import LoonBrowser

/// The ask: whenever a screenshot is taken it goes into Loon's File Library, together with the downloads, in one
/// list. macOS saves each screenshot into the folder its Screenshot setting names and marks it as a screen capture;
/// Loon lists every one saved there while it runs. The tests watch a folder of their own, never the Desktop.
@MainActor
final class ScreenshotLibraryTests: ShellTestCase {
    private var folder: URL { dataDirectory.appending(path: "Screenshots", directoryHint: .isDirectory) }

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
        let capture = dataDirectory.appending(path: "Field guide.png")
        try png(.systemTeal).write(to: capture)
        browser.captures.append(PageCapture(profileID: window.profileID, file: capture, savedAt: Date().addingTimeInterval(-60)))
        browser.watchScreenshots(in: folder)
        let watcher = try XCTUnwrap(browser.screenshotWatcher)
        try await wait("the first look in the folder") { watcher.lastLook != nil }

        // With its floating thumbnail on, macOS saves the screenshot elsewhere and then moves the finished file in.
        let staging = dataDirectory.appending(path: "Staging", directoryHint: .isDirectory)
        try files.createDirectory(at: staging, withIntermediateDirectories: true)
        let first = "Screenshot 2026-12-07 at 5.22.19 PM.png"
        try png(.systemOrange).write(to: staging.appending(path: first))
        try markAsScreenshot(staging.appending(path: first))
        try files.moveItem(at: staging.appending(path: first), to: folder.appending(path: first))
        try await wait("the screenshot moved into the folder is listed") { self.browser.screenshots.count == 1 }
        XCTAssertEqual(browser.screenshots.first?.file.lastPathComponent, first)
        XCTAssertTrue(window.sidebar.spaceBar.trayButton.hasUnseen, "the File Library button says something new arrived")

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
        let expected = [second, "Pricing page.png", "Field guide.png"]
        window.showDownloads(nil)
        let shelf = try XCTUnwrap(window.shelf)
        XCTAssertEqual(shelf.items.map(\.name), expected)
        XCTAssertFalse(window.sidebar.spaceBar.trayButton.hasUnseen, "opening the Library shows what was new")
        XCTAssertEqual(shelf.items.first?.status(), "Just now")
        let tile = try XCTUnwrap(shelf.overlay.grid.item(at: IndexPath(item: 0, section: 0)) as? LibraryTile)
        try await wait("the tile's short name") { tile.tileView.nameLabel.stringValue == "Screenshot 2026-12-07 at 5.23.02 PM" }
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
    }
}
