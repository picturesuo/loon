// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

@MainActor
final class QuietSidebarScreenGalleryTests: ShellTestCase {
    override var startsWithBlankTab: Bool { false }

    func testFirstWindowPageEdgeAndDrawer() async throws {
        let key = ProcessInfo.processInfo.environment["LOON_SCREEN_GALLERY"]
        func snapshot(_ name: String) async throws {
            guard let key, !key.isEmpty else { return }
            let dir = URL(filePath: key, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for (suffix, appearance) in [("L", NSAppearance.Name.aqua), ("D", .darkAqua)] {
                let data = try await WindowSnapshot.png(of: window, appearance: NSAppearance(named: appearance))
                try data.write(to: dir.appending(path: "quiet-\(name)-\(suffix).png"))
            }
        }
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        let tray = window.sidebar.spaceBar.trayButton
        root.layoutSubtreeIfNeeded()
        XCTAssertFalse(tray.isHiddenOrHasHiddenAncestor)
        try await snapshot("new-window")
        let tab = try await openTab("/page/one", title: "Page one")
        _ = try await js("document.title = 'Field guide to coastal birds and their winter habitats'; document.body.style.backgroundColor = 'white';", in: tab)
        try await wait("synthetic window title") { self.window.window?.title.contains("coastal birds") == true }
        let web = try XCTUnwrap(tab.webView)
        for width in [180.0, 260, 320] {
            var settings = window.space.settings
            settings.sidebarWidth = width
            browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
            root.layoutSubtreeIfNeeded()
            let toggle = window.sidebar.toggleButton, back = window.sidebar.backButton
            let toggleRect = toggle.convert(toggle.bounds, to: root), backRect = back.convert(back.bounds, to: root)
            XCTAssertLessThan(toggleRect.maxX, backRect.minX)
            let zoom = try XCTUnwrap(window.window?.standardWindowButton(.zoomButton))
            XCTAssertFalse(toggleRect.intersects(zoom.convert(zoom.bounds, to: root)))
            XCTAssertEqual(root.bounds.maxY - web.convert(web.bounds, to: root).maxY, PageAreaController.islandInset, accuracy: 1)
            XCTAssertTrue(toggle.target === window.splitController)
            XCTAssertFalse(window.sidebar.view.subviews.contains { $0.identifier?.rawValue == "profiles.menu" })
            try await snapshot("first-load-\(Int(width))")
        }
        tray.performClick(nil)
        try await snapshot("drawer-empty")
        let panel = try XCTUnwrap(window.shelf?.overlay.panel)
        let rect = panel.convert(panel.bounds, to: nil)
        let sidebarRect = window.sidebar.view.convert(window.sidebar.view.bounds, to: nil)
        XCTAssertEqual(rect.minX, sidebarRect.minX, accuracy: 0.5, "the Library starts where the sidebar does")
        XCTAssertGreaterThan(rect.maxX, sidebarRect.maxX, "and widens over the page")
        window.shelf?.close(restoringFocus: true)
        browser.captureDestinationOverride = { [dataDirectory] _ in dataDirectory!.appending(path: "Field guide.png") }
        window.capturePage(nil)
        try await wait("synthetic saved capture") { !self.browser.captures.isEmpty }
        tray.performClick(nil)
        try await snapshot("drawer-filled")
        window.shelf?.close(restoringFocus: true)
        // A local gallery of session captures, not a scan of the Downloads folder.
        let home = window.spaceID
        for name in ["Reading", "Fieldwork", "Archive"] { _ = window.createSpace(in: window.profileID, name: name) }
        window.show(space: home)
        let today = Calendar.current.startOfDay(for: Date())
        for (index, name) in ["Tide observations.png", "Habitat survey.png", "Wetland transect.png"].enumerated() {
            let file = dataDirectory.appending(path: name)
            let image = NSImage(size: NSSize(width: 168, height: 100), flipped: false) { rect in
                NSColor(calibratedWhite: 0.94, alpha: 1).setFill(); rect.fill()
                [NSColor.systemTeal, .systemOrange, .systemBlue][index].setFill()
                for n in 0..<6 {
                    NSBezierPath(roundedRect: NSRect(x: 10 + n * 25, y: 10, width: 17, height: 14 + ((n + index) * 17) % 69),
                                 xRadius: 3, yRadius: 3).fill()
                }
                return true
            }
            try XCTUnwrap(BrowserWindowController.png(of: image)).write(to: file)
            browser.captures.append(PageCapture(profileID: window.profileID, file: file,
                savedAt: today.addingTimeInterval(-Double(2 * index + 1) * 3600)))
        }
        tray.performClick(nil)
        for width in [180.0, 260, 320] {
            var settings = window.space.settings
            settings.sidebarWidth = width
            browser.perform([.updateSpaceSettings(home, settings)], in: window)
            root.layoutSubtreeIfNeeded()
            try await snapshot("file-library-\(Int(width))")
        }
        window.shelf?.close(restoringFocus: true)
        // The recent files the pointer's rest on the File Library button shows, at each width.
        for width in [180.0, 260, 320] {
            var settings = window.space.settings
            settings.sidebarWidth = width
            browser.perform([.updateSpaceSettings(home, settings)], in: window)
            showRecentFiles()
            try await snapshot("recent-files-\(Int(width))")
            window.recentFiles?.hide()
        }
        try await snapshot("multiple-spaces-neutral")
        // A Mac set to reduce transparency or increase contrast, as CI runners are, paints the solid
        // composited fill instead of the glass tint these checks read.
        window.sidebar.accessibilityDisplayOptions = { (false, false) }
        window.presentSidebarLook()
        let editor = try XCTUnwrap(window.sidebarLook)
        editor.tintedButton.performClick(nil)
        XCTAssertEqual(RGBAColor(window.sidebar.background.tint), RGBAColor(sidebarHue: 232, alpha: 0.18), "the accepted look")
        try await snapshot("multiple-spaces-tinted")
        let violet = try XCTUnwrap(zip(editor.hueButtons, SidebarLookController.hues).first { $0.1 == 330 }?.0)
        violet.performClick(nil)
        editor.strengthSlider.doubleValue = 40
        editor.strengthChanged()
        XCTAssertEqual(RGBAColor(window.sidebar.background.tint), RGBAColor(sidebarHue: 330, alpha: 0.4))
        try await snapshot("multiple-spaces-tinted-330-40")
        window.sidebar.toggleButton.performClick(nil)
        XCTAssertTrue(window.sidebarItem.isCollapsed)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.window?.titleVisibility, .hidden, "macOS retains the title but cannot draw an inactive title strip")
        try await snapshot("tucked")
        let zoom = try XCTUnwrap(window.window?.standardWindowButton(.zoomButton))
        XCTAssertTrue(zoom.isHidden, "the window buttons wait on the peek")
        XCTAssertEqual(root.bounds.maxY - web.convert(web.bounds, to: root).maxY, PageAreaController.islandInset, accuracy: 1,
                       "nothing stays above the page")
        window.windowDidEnterFullScreen(.init(name: NSWindow.didEnterFullScreenNotification))
        XCTAssertEqual(window.pageArea.grid.layer?.cornerRadius, PageAreaController.islandRadius)
    }
}
