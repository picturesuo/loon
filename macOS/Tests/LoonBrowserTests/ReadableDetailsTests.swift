// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// Secondary text that carries information (the command bar's domains, what Return does and shortcuts, the address
/// field's suggestion details) reads at 4.5:1 on the surface it is drawn on, in Light and Dark; small controls
/// have a full hit area and a name for VoiceOver.
@MainActor
final class ReadableDetailsTests: ShellTestCase {
    private let appearances: [NSAppearance.Name] = [.aqua, .darkAqua]

    /// The contrast `color` gets over the opaque `surface`, both resolved in `appearance`.
    private func contrast(_ color: NSColor, over surface: NSColor, in appearance: NSAppearance) -> Double {
        var result = 0.0
        appearance.performAsCurrentDrawingAppearance {
            let base = SidebarChrome.composite(surface, over: NSColor.windowBackgroundColor)
            result = SidebarChrome.contrast(SidebarChrome.composite(color, over: base), base)
        }
        return result
    }

    private func labels(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { subview -> [NSTextField] in
            ((subview as? NSTextField).map { [$0] } ?? []) + labels(in: subview)
        }
    }

    private func buildLibrary() {
        let profile = window.profileID
        browser.perform([
            .openTab(id: NodeID(), url: URL(string: "https://mail.example/")!, title: "Mail", at: Location(.favorites(profile))),
            .openTab(id: NodeID(), url: URL(string: "https://food.example/")!, title: "Recipe: lentil soup", at: Location(.temporary(window.spaceID))),
            .openTab(id: NodeID(), url: URL(string: "https://design.example/")!, title: "Design review", at: Location(.kept(window.profileID))),
        ], in: window)
    }

    func testCommandBarDetailsAddressesAndHintsAreReadable() throws {
        buildLibrary()
        window.showCommandBar(nil)
        let bar = try XCTUnwrap(window.commandBar)
        let overlay = bar.overlay
        for name in appearances {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            window.window?.appearance = appearance
            // "e" lists the open tab, the kept tab, the favorite and commands.
            bar.setQuery("e")
            overlay.layoutSubtreeIfNeeded()
            var checked = 0
            for row in 0..<overlay.table.numberOfRows where row != bar.selectedIndex {
                guard let cell = overlay.table.view(atColumn: 0, row: row, makeIfNecessary: true) as? CommandBarCell else { continue }
                // A page's domain after its title, and what Return does or a command's shortcut at its right; the
                // chosen row is white on the accent.
                for label in [cell.suffixLabel, cell.cueLabel] where !label.isHidden && !label.stringValue.isEmpty {
                    XCTAssertGreaterThanOrEqual(contrast(label.textColor ?? .clear, over: .windowBackgroundColor, in: appearance), 4.5,
                                                "\(name.rawValue): “\(label.stringValue)”")
                    XCTAssertGreaterThanOrEqual(label.font?.pointSize ?? 0, 11)
                    checked += 1
                }
            }
            XCTAssertGreaterThanOrEqual(checked, 2, "domains, cues and shortcuts were checked")
        }
        try saveViewScreenshotOfWindow("readable-command-bar")
        bar.close(restoringFocus: false)
    }

    /// The chosen row is filled with the space's color and its words are white, as in Arc. Those words are held to
    /// the same 4.5:1 as the rest of the bar, so a light color (the presets, or a custom yellow) is deepened just
    /// enough for them, and no further, while a dark one (a custom navy) keeps its exact shade.
    func testTheChosenRowsWhiteWordsReadOnEverySpaceColor() throws {
        buildLibrary()
        window.showCommandBar(nil)
        let bar = try XCTUnwrap(window.commandBar)
        let table = bar.overlay.table
        let customYellow = RGBAColor(red: 1, green: 0.85, blue: 0.2), customNavy = RGBAColor(red: 0.12, green: 0.18, blue: 0.5)
        for accent in Theme.accentPresets + [customYellow, customNavy] {
            var settings = window.space.settings
            settings.accent = accent
            browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
            bar.setQuery("")
            bar.setQuery("design")
            bar.overlay.layoutSubtreeIfNeeded()
            let row = try XCTUnwrap(bar.selectedIndex)
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: true) as? CommandBarCell)
            let plate = try XCTUnwrap(table.rowView(atRow: row, makeIfNecessary: true) as? CommandBarRowView)
            XCTAssertEqual(cell.titleLabel.stringValue, "Design review")
            let raw = NSColor(accent)
            if SidebarChrome.contrast(.white, raw) >= SidebarChrome.minimumContrast {
                let (kept, given) = (try XCTUnwrap(plate.accent.usingColorSpace(.sRGB)), try XCTUnwrap(raw.usingColorSpace(.sRGB)))
                for (k, g) in [(kept.redComponent, given.redComponent), (kept.greenComponent, given.greenComponent),
                               (kept.blueComponent, given.blueComponent)] {
                    XCTAssertEqual(k, g, accuracy: 0.002, "a color white already reads on is kept: \(accent)")
                }
            } else {
                XCTAssertLessThan(SidebarChrome.contrast(.white, plate.accent), 4.6, "a light color deepens only just past 4.5:1: \(accent)")
            }
            let words = [cell.titleLabel, cell.suffixLabel, cell.cueLabel].filter { !$0.isHidden && !$0.stringValue.isEmpty }
            XCTAssertEqual(words.count, 3, "the title, its site and what Return does")
            for label in words {
                let drawn = SidebarChrome.composite(label.textColor ?? .clear, over: plate.accent)
                XCTAssertGreaterThanOrEqual(SidebarChrome.contrast(drawn, plate.accent), SidebarChrome.minimumContrast,
                                            "“\(label.stringValue)” on \(accent)")
            }
        }
        bar.close(restoringFocus: false)
    }

    /// The line that says why the bar did not open something (here a blocked port) shows under the list; its
    /// words read at 4.5:1 too, while it still looks like a warning.
    func testCommandBarNoticeIsReadable() throws {
        window.showCommandBar(nil)
        let bar = try XCTUnwrap(window.commandBar)
        let overlay = bar.overlay
        for name in appearances {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            window.window?.appearance = appearance
            bar.setQuery("localhost:22")
            bar.activateSelection()
            XCTAssertEqual(overlay.noticeText, "Port 22 is blocked for web pages for security reasons.")
            overlay.layoutSubtreeIfNeeded()
            let notice = try XCTUnwrap(labels(in: overlay).first { $0.identifier?.rawValue == "commandbar.notice" })
            XCTAssertFalse(notice.isHidden)
            let text = notice.attributedStringValue
            XCTAssertTrue(text.string.hasSuffix("Port 22 is blocked for web pages for security reasons."))
            let ink = try XCTUnwrap(text.attribute(.foregroundColor, at: text.length - 1, effectiveRange: nil) as? NSColor)
            XCTAssertGreaterThanOrEqual(contrast(ink, over: .windowBackgroundColor, in: appearance), 4.5,
                                        "\(name.rawValue): the notice's words")
            try saveViewScreenshotOfWindow("readable-command-bar-notice-\(name == .aqua ? "light" : "dark")")
            bar.setQuery("")
            XCTAssertNil(overlay.noticeText, "editing clears the notice")
        }
        bar.close(restoringFocus: false)
    }

    func testAddressSuggestionDetailsAreReadable() throws {
        buildLibrary()
        let field = window.sidebar.addressField
        for name in appearances {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            window.window?.appearance = appearance
            window.window?.contentView?.superview?.layoutSubtreeIfNeeded()
            XCTAssertTrue(window.window!.makeFirstResponder(field.textField))
            let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            editor.insertText("e", replacementRange: editor.selectedRange())
            let rows = window.sidebar.suggestions.view.shownRows
            XCTAssertGreaterThanOrEqual(rows.count, 2)
            let surface = window.sidebar.chrome.field
            for row in rows {
                XCTAssertGreaterThanOrEqual(row.detailLabel.font?.pointSize ?? 0, 11, "details use the 11 pt detail size")
                XCTAssertGreaterThanOrEqual(contrast(row.detailLabel.textColor ?? .clear, over: surface, in: appearance), 4.5,
                                            "\(name.rawValue): “\(row.detailLabel.stringValue)”")
            }
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        }
    }

    func testSmallControlsHaveFullTargetsAndNames() async throws {
        window.window?.contentView?.superview?.layoutSubtreeIfNeeded()
        let newTab = window.sidebar.newTabButton
        XCTAssertGreaterThanOrEqual(newTab.frame.height, Theme.rowHeight - 1, "the whole New Tab row is its button")
        XCTAssertGreaterThan(newTab.frame.width, 100)
        XCTAssertEqual(newTab.accessibilityLabel(), "New Tab")

        window.customizeSpace(nil)
        let panel = try XCTUnwrap(window.customization)
        XCTAssertFalse((panel.accentWell.accessibilityLabel() ?? "").isEmpty, "the custom accent color has a name")
        window.customization = nil

        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/slow-page").absoluteString)
        try await wait("loading") { tab.isLoading }
        let cell = try XCTUnwrap(self.cell(of: tab))
        XCTAssertFalse((cell.spinner.accessibilityLabel() ?? "").isEmpty, "a row's loading spinner has a name")
        XCTAssertFalse((window.content.progressBar.accessibilityLabel() ?? "").isEmpty, "the load progress has a name")
        tab.stopLoading()
    }

    private func saveViewScreenshotOfWindow(_ name: String) throws {
        guard let root = window.window?.contentView else { return }
        try saveViewScreenshot(name, view: root)
    }
}
