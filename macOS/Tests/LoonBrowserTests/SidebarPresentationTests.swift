// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// How the sidebar presents its state, read from the real views of a hidden window: the selection plate over
/// every accent and tint, the selected row after a
/// reload, titles that use the space of hidden buttons, closed rows, the address field while it is edited,
/// keyboard focus in the list, the space bar with many spaces at narrow widths, and moves out of view.
@MainActor
final class SidebarPresentationTests: ShellTestCase {
    var state: BrowserState { browser.state }
    var outline: SidebarOutlineView { window.sidebar.outlineView }

    private func setSidebar(width: Double, compact: Bool = false) {
        browser.perform([.setSidebarWidth(width), .setCompactSidebar(compact)], in: window)
        window.window?.contentView?.layoutSubtreeIfNeeded()
    }

    private func lightnessApart(_ fill: NSColor, over background: NSColor) -> Double {
        abs(SidebarChrome.lightness(SidebarChrome.composite(fill, over: background)) - SidebarChrome.lightness(background))
    }

    private func weight(_ field: NSTextField) -> CGFloat {
        let traits = field.font?.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        return traits?[.weight] as? CGFloat ?? 0
    }

    /// Where a view's content ends, as its constraints place it (a text field's frame reaches past it).
    private func trailing(_ view: NSView) -> CGFloat { view.alignmentRect(forFrame: view.frame).maxX }
    private func leading(_ view: NSView) -> CGFloat { view.alignmentRect(forFrame: view.frame).minX }

    private func selectedRowView() throws -> TabRowView {
        try XCTUnwrap(outline.rowView(atRow: outline.selectedRow, makeIfNecessary: false) as? TabRowView)
    }

    private func hover(_ row: NSTableRowView, _ entered: Bool) throws {
        let event = try XCTUnwrap(NSEvent.enterExitEvent(with: entered ? .mouseEntered : .mouseExited, location: .zero,
                                                         modifierFlags: [], timestamp: 0,
                                                         windowNumber: window.window!.windowNumber, context: nil,
                                                         eventNumber: 0, trackingNumber: 0, userData: nil))
        if entered { row.mouseEntered(with: event) } else { row.mouseExited(with: event) }
    }

    // MARK: The shipped window

    /// Tests draw the window people get (asked for once test pictures showed another design): the sidebar fills its
    /// side of the window from edge to edge, in the views and in the pictures tests save. Outside
    /// `scripts/test-runner.sh`, macOS 26 floats it 8 pt inside the window as a glass panel.
    func testTheSidebarFillsItsSideOfTheWindowInViewsAndPictures() async throws {
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        let sidebar = window.sidebar.view
        XCTAssertEqual(sidebar.convert(sidebar.bounds, to: root), NSRect(x: 0, y: 0, width: 250, height: 820))
        let png = try await WindowSnapshot.png(of: window)
        let picture = try XCTUnwrap(NSBitmapImageRep(data: png))
        let scale = picture.pixelsWide / 1280
        let colors = [(1, 1), (248, 1), (1, 818), (248, 818), (125, 410)].map { picture.shownColor(x: $0.0 * scale, y: $0.1 * scale) }
        XCTAssertEqual(Set(colors).count, 1, "one flat color in all four corners and the empty middle: \(colors)")
    }

    // MARK: Popups

    /// The request that no title or link come up over the sidebar when the pointer rests on what it lists: favorites,
    /// tabs and folders. AppKit shows the tooltip of the view under the pointer, or of the nearest one around it.
    func testRestingOnAFavoriteTabOrFolderRaisesNoPopup() throws {
        let favorite = NodeID(), kept = NodeID(), folder = NodeID(), tab = NodeID(), space = window.spaceID
        try browser.tryPerform([
            .openTab(id: favorite, url: server.url("/page/favorite"), title: "Favorite", at: Location(.favorites(window.profileID))),
            .openTab(id: kept, url: server.url("/page/kept"), title: "Kept", at: Location(.kept(window.profileID))),
            .createFolder(id: folder, title: "Folder", at: Location(.kept(window.profileID))),
            .openTab(id: tab, url: server.url("/page/tab"), title: "Tab", at: Location(.temporary(space))),
        ])
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let tile = try XCTUnwrap(window.sidebar.favoritesGrid.tiles.first { $0.nodeID == favorite })
        let rows = try [kept, folder, tab].map { try XCTUnwrap(cell(of: $0)) }
        let places: [(String, NSView)] = [("favorite", tile.icon), ("kept tab", rows[0].titleLabel), ("folder", rows[1].titleLabel),
                                          ("tab", rows[2].titleLabel)]
        for (name, place) in places {
            XCTAssertEqual(sequence(first: place, next: \.superview).compactMap(\.toolTip), [], name)
        }
    }

    // MARK: Selection

    /// The current space's button and the pick-one controls keep the accent fill. A space's tint is its accent, so an
    /// accent fill can almost vanish into a strongly tinted sidebar: it is washed toward the ink until it stands apart
    /// from the sidebar at least as much as macOS's own unfocused selection stands apart from the window background,
    /// unless what is drawn on it would then fall below 4.5:1, over the estimated background or one a little closer
    /// to the ink (the glass is not exactly the estimate). Over the brightest washes in Dark the plain accent is already
    /// below that and is washed no further; it shows only on a space's button under a drag, behind its icon or initial,
    /// which keeps WCAG's 3:1 for graphics.
    func testTheAccentFillStandsApartLikeTheSystemsOwnOverEveryAccentAndTint() {
        for name in [NSAppearance.Name.vibrantLight, .vibrantDark] {
            let appearance = NSAppearance(named: name)!
            var target = 0.0, label = NSColor.black
            appearance.performAsCurrentDrawingAppearance {
                target = SelectionStyle.systemTarget()
                label = NSColor.labelColor.usingColorSpace(.sRGB)!
            }
            let ink = label.withAlphaComponent(1)
            XCTAssertGreaterThan(target, 5, "the system's unfocused selection is a visible step: \(name.rawValue)")
            for preset in Theme.accentPresets {
                for strength in [0, 0.12, 0.35] {
                    let tint = SpaceSettings(accent: preset).shownTint(under: strength == 0 ? .neutral : .tinted, strength: strength)
                    let chrome = SidebarChrome.make(tint: tint, appearance: appearance)
                    let what = "\(name.rawValue) accent \(preset) tint \(strength)"
                    let style = SelectionStyle.make(accent: NSColor(preset), background: chrome.background, appearance: appearance)
                    func contrast(on fill: NSColor) -> Double {
                        [chrome.background, SidebarChrome.mix(chrome.background, ink, SelectionStyle.backgroundTolerance)].map { base in
                            let surface = SidebarChrome.composite(fill, over: base)
                            return SidebarChrome.contrast(SidebarChrome.composite(label, over: surface), surface)
                        }.min()!
                    }
                    let content = contrast(on: style.fill), plainFill = NSColor(preset).withAlphaComponent(SelectionStyle.accentAlpha)
                    let apart = lightnessApart(style.fill, over: chrome.background)
                    XCTAssertGreaterThanOrEqual(content, 3, "the icon drawn on it reads: \(what)")
                    XCTAssertGreaterThanOrEqual(content, min(4.5, contrast(on: plainFill)) - 0.001, "washed no further than that allows: \(what)")
                    if apart < target {
                        XCTAssertLessThan(content, SidebarChrome.minimumContrast + 0.3, "stopped short only for what is drawn on it: \(what)")
                        let plain = lightnessApart(plainFill, over: chrome.background)
                        XCTAssertGreaterThanOrEqual(apart, plain, "never fainter than the plain accent: \(what)")
                    }
                }
            }
        }
    }

    /// The selection is a neutral plate (the approved selection redesign): white at 0.85 with a shadow in Light,
    /// white at 0.20 in Dark (Arc's strength), whatever the accent, with a hairline ring and no accent at rest, over the
    /// colors spaces with the accent presets draw, up to the 40 % maximum. Its title reads at 4.5:1 over the
    /// estimated background or one a little closer to the ink (the glass is not exactly the estimate) wherever the sidebar's own
    /// titles do: over a strong tint in Dark the wash thins only as far as the title needs, and reaches none only where
    /// even the faintest wash (1 %) would hold the title below 4.5:1. As the wash thins its edge strengthens in step,
    /// from the hairline to a neutral 1 pt edge at 3:1 against the sidebar with no wash left, so the selection still
    /// shows; it never takes the accent, whichever accent the space has. With
    /// the keyboard in the list, a 1.5 pt accent ring reads at 3:1 against the sidebar and the plate it borders.
    func testThePlateKeepsTheTitleReadableOverEveryAccentAndTint() {
        let strengths = [0.05, 0.12, 0.18, 0.25, 0.30, 0.35, 0.40]
        let spaces = Theme.accentPresets.map { SpaceSettings(accent: $0) }
        for name in [NSAppearance.Name.vibrantLight, .vibrantDark] {
            let appearance = NSAppearance(named: name)!
            let dark = name == .vibrantDark
            var label = NSColor.black
            appearance.performAsCurrentDrawingAppearance { label = NSColor.labelColor.usingColorSpace(.sRGB)! }
            let ink = label.withAlphaComponent(1)
            let plate = NSColor(white: 1, alpha: dark ? 0.20 : 0.85)
            let ring = dark ? NSColor(white: 1, alpha: 0.06) : NSColor(white: 0, alpha: 0.07)
            func titleContrast(_ fill: NSColor, _ background: NSColor) -> Double {
                [background, SidebarChrome.mix(background, ink, SelectionStyle.backgroundTolerance)].map { base in
                    let surface = SidebarChrome.composite(fill, over: base)
                    return SidebarChrome.contrast(SidebarChrome.composite(label, over: surface), surface)
                }.min()!
            }
            for preset in Theme.accentPresets {
                for space in spaces {
                    // Stronger tints thin the wash more; the edge must never weaken as they do.
                    var previous: (alpha: CGFloat, width: CGFloat, contrast: Double)?
                    for strength in [0] + strengths {
                        let chrome = SidebarChrome.make(tint: space.shownTint(under: strength == 0 ? .neutral : .tinted, strength: strength),
                                                        appearance: appearance)
                        let what = "\(name.rawValue) accent \(preset) space \(space.accent) at \(strength)"
                        let resting = SelectionStyle.plate(accent: NSColor(preset), background: chrome.background,
                                                           appearance: appearance, increaseContrast: false, emphasized: false)
                        let other = SelectionStyle.plate(accent: NSColor(Theme.accentPresets[0]), background: chrome.background,
                                                         appearance: appearance, increaseContrast: false, emphasized: false)
                        XCTAssertEqual(resting, other, "the resting plate and its edge take nothing from the accent: \(what)")
                        let fill = resting.fill.usingColorSpace(.sRGB)!
                        XCTAssertEqual([fill.redComponent, fill.greenComponent, fill.blueComponent], [1, 1, 1], "the plate is neutral: \(what)")
                        XCTAssertEqual(resting.shadowAlpha, dark ? 0 : 0.13, what)
                        let title = titleContrast(resting.fill, chrome.background)
                        let edgeContrast = SidebarChrome.contrast(SidebarChrome.composite(resting.edge, over: chrome.background), chrome.background)
                        if fill.alphaComponent > 0.001 {
                            XCTAssertGreaterThanOrEqual(title, SidebarChrome.minimumContrast, "the title reads on the plate: \(what)")
                        } else {
                            XCTAssertLessThan(titleContrast(NSColor(white: 1, alpha: 0.01), chrome.background), SidebarChrome.minimumContrast,
                                              "the wash is gone only where even 1 % would cost the title its 4.5:1: \(what)")
                            XCTAssertGreaterThanOrEqual(edgeContrast, 3, "with no wash the edge stands apart: \(what)")
                            XCTAssertEqual(resting.edgeWidth, 1, accuracy: 0.001, what)
                        }
                        if fill.alphaComponent < plate.alphaComponent - 0.001 {
                            XCTAssertTrue(dark, "only Dark's light wash can cost the title contrast: \(what)")
                            if fill.alphaComponent > 0.001 {
                                XCTAssertLessThan(title, SidebarChrome.minimumContrast + 0.3, "thinned only for the title: \(what)")
                            }
                        } else {
                            XCTAssertEqual(fill.alphaComponent, plate.alphaComponent, accuracy: 0.001, what)
                            XCTAssertEqual(resting.edge, ring, "the hairline, no accent, at the full wash: \(what)")
                            XCTAssertEqual(resting.edgeWidth, 0.5)
                        }
                        // Compared only where the wash fell: with none left the 3:1 edge moves a little with the background.
                        if let previous, fill.alphaComponent < previous.alpha - 0.001 {
                            XCTAssertGreaterThanOrEqual(resting.edgeWidth, previous.width - 0.001, "the edge never thins: \(what)")
                            XCTAssertGreaterThanOrEqual(edgeContrast, min(previous.contrast, 3) - 0.01, "the edge never fades: \(what)")
                        }
                        previous = (fill.alphaComponent, resting.edgeWidth, edgeContrast)

                        let focused = SelectionStyle.plate(accent: NSColor(preset), background: chrome.background,
                                                           appearance: appearance, increaseContrast: false, emphasized: true)
                        let surface = SidebarChrome.composite(focused.fill, over: chrome.background)
                        XCTAssertGreaterThanOrEqual(SidebarChrome.contrast(focused.edge, chrome.background), 3, what)
                        XCTAssertGreaterThanOrEqual(SidebarChrome.contrast(focused.edge, surface), 3, what)
                        XCTAssertEqual(focused.edgeWidth, 1.5)
                    }
                }
            }
        }
    }

    /// Increase Contrast, as the sidebar learns it from the system's display options, edges the selected row's and a
    /// favorite tile's resting plate with 1 pt of the window's separator color, which stands apart from the sidebar; the keyboard's accent ring still replaces it, and turning the
    /// option off brings back the hairline ring.
    func testIncreaseContrastEdgesThePlateInTheSeparatorColor() async throws {
        let sidebar = window.sidebar
        func set(_ contrast: Bool) async throws {
            sidebar.accessibilityDisplayOptions = { (false, contrast) }
            // The normal notification, delivered to this hidden test process without changing system settings.
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
            try await wait("the sidebar to follow Increase Contrast") { sidebar.chrome.increaseContrast == contrast }
        }
        let favorite = NodeID()
        try browser.tryPerform([.openTab(id: favorite, url: server.url("/page/favorite"), title: "Page favorite",
                                         at: Location(.favorites(window.profileID)))])
        try await set(true)
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        // The plan: "Increase Contrast adds a 1 pt separator-color edge" on rows and favorite tiles alike. The tile sits
        // in the sidebar's glass, where the separator resolves darker than the sidebar itself.
        for name in [NSAppearance.Name.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua] {
            window.window?.appearance = NSAppearance(named: name)
            root.displayIfNeeded()
            let row = try selectedRowView()
            let tile = try XCTUnwrap(sidebar.favoritesGrid.tiles.first { $0.nodeID == favorite })
            var separator = NSColor.gray
            try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                separator = NSColor.separatorColor.usingColorSpace(.sRGB)!
            }
            XCTAssertEqual(row.selectionStyle.edge, separator, name.rawValue)
            XCTAssertEqual(row.selectionStyle.edgeWidth, 1, name.rawValue)
            XCTAssertEqual(tile.selectionStyle.edge, row.selectionStyle.edge, "the favorite's edge is the row's in \(name.rawValue)")
            XCTAssertEqual(tile.selectionStyle.edgeWidth, 1, name.rawValue)
            let background = sidebar.chrome.background
            XCTAssertGreaterThan(abs(SidebarChrome.lightness(SidebarChrome.composite(separator, over: background))
                                     - SidebarChrome.lightness(background)), 5, "the edge stands apart from the sidebar in \(name.rawValue)")
        }
        window.window?.appearance = nil
        root.displayIfNeeded()
        let row = try selectedRowView()
        row.isEmphasized = true
        XCTAssertEqual(row.selectionStyle.edgeWidth, 1.5)
        row.isEmphasized = false
        try await set(false)
        XCTAssertEqual(try selectedRowView().selectionStyle.edgeWidth, 0.5)
    }

    /// The pixels the window draws for the selected row are the style's fill over the sidebar.
    func testTheSelectedRowIsDrawnWithItsStyle() async throws {
        drawSidebar(with: RGBAColor(sidebarHue: 232, alpha: 0.35))
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let data = try await WindowSnapshot.png(of: window, appearance: NSAppearance(named: name))
            let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
            let root = try XCTUnwrap(window.window?.contentView?.superview)
            let row = try selectedRowView()
            func sample(_ view: NSView) throws -> NSColor {
                let rect = view.convert(view.bounds, to: root)
                let scale = CGFloat(rep.pixelsWide) / root.bounds.width
                let y = root.isFlipped ? rect.midY : root.bounds.height - rect.midY
                return try XCTUnwrap(rep.shownColor(x: Int((rect.minX + 12) * scale), y: Int(y * scale)))
            }
            // The flat stand-in for the glass is not the chrome's estimate of the background, so the fill is
            // checked over the background the capture drew: the Tabs heading's row, which draws nothing itself.
            let headingRow = outline.row(forItem: window.sidebar.item(.section(.temporary)))
            let background = try sample(try XCTUnwrap(outline.rowView(atRow: headingRow, makeIfNecessary: false)))
            let drawn = try sample(row)
            let expected = SidebarChrome.composite(row.selectionStyle.fill, over: background)
            XCTAssertEqual(SidebarChrome.lightness(drawn), SidebarChrome.lightness(expected), accuracy: 4,
                           "the drawn selection matches its style in \(name.rawValue)")
            XCTAssertGreaterThan(abs(SidebarChrome.lightness(drawn) - SidebarChrome.lightness(background)), 7,
                                 "the drawn selection stands apart in \(name.rawValue)")
            // The title as drawn: over the pixels, not the estimate, which offscreen renders draw lighter in Dark.
            let cell = try XCTUnwrap(row.subviews.compactMap { $0 as? NodeCellView }.first)
            var title = NSColor.black
            cell.effectiveAppearance.performAsCurrentDrawingAppearance {
                title = cell.titleLabel.textColor?.usingColorSpace(.sRGB) ?? .black
            }
            XCTAssertGreaterThanOrEqual(SidebarChrome.contrast(SidebarChrome.composite(title, over: drawn), drawn),
                                        SidebarChrome.minimumContrast, "the selected title reads on the drawn selection in \(name.rawValue)")
        }
    }

    /// The approved plate's Light shadow is "y 1, blur 2": it falls below the plate in the flipped row view and in
    /// the favorite tile, which is not flipped, and never above it.
    func testThePlatesShadowFallsBelowTheRowAndTheFavorite() async throws {
        browser.setSidebarGlass(.neutral, in: window)
        var tabs: [BrowserTab] = []
        for name in ["one", "two", "three"] { tabs.append(try await openTab("/page/\(name)", title: "Page \(name)")) }
        let middle = tabs.sorted { outline.row(forItem: window.sidebar.item(.node($0.nodeID))) <
                                   outline.row(forItem: window.sidebar.item(.node($1.nodeID))) }[1]
        window.select(node: middle.nodeID)
        let favorite = NodeID()
        try browser.tryPerform([.openTab(id: favorite, url: server.url("/page/favorite"), title: "Page favorite",
                                         at: Location(.favorites(window.profileID)))])
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        root.layoutSubtreeIfNeeded()
        let row = try selectedRowView()
        XCTAssertTrue(row.isSelected)

        func shade(_ view: NSView, beyond: CGFloat) async throws -> (above: Double, below: Double) {
            let data = try await WindowSnapshot.png(of: window, appearance: NSAppearance(named: .aqua))
            let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
            let rect = view.convert(view.bounds, to: root)
            let scale = CGFloat(rep.pixelsWide) / root.bounds.width
            let top = root.isFlipped ? rect.minY : root.bounds.height - rect.maxY
            let bottom = root.isFlipped ? rect.maxY : root.bounds.height - rect.minY
            // On the plate's straight edge: under its rounded corners the shadow is too faint to tell apart.
            func at(_ y: CGFloat) throws -> Double {
                let color = try XCTUnwrap(rep.shownColor(x: Int(rect.midX * scale), y: Int(y * scale)))
                return SidebarChrome.lightness(color)
            }
            return (try at(top - beyond), try at(bottom + beyond))
        }
        // The row's plate is `Theme.rowPlateHeight` tall, centered in the row: 1 pt past its edge.
        let rowShade = try await shade(row, beyond: 1 - (row.bounds.height - Theme.rowPlateHeight) / 2)
        XCTAssertGreaterThan(rowShade.above - rowShade.below, 1, "the row's shadow lies below it: \(rowShade)")

        window.select(node: favorite)
        root.layoutSubtreeIfNeeded()
        let tile = try XCTUnwrap(window.sidebar.favoritesGrid.tiles.first { $0.nodeID == favorite })
        XCTAssertTrue(tile.isSelected)
        // The tile's plate is inset 0.75 pt from its bounds.
        let tileShade = try await shade(tile, beyond: 0.25)
        XCTAssertGreaterThan(tileShade.above - tileShade.below, 1, "the favorite's shadow lies below it: \(tileShade)")
    }

    /// AppKit marks a new row selected before it adds the row's cell, and the sidebar reloads its rows on
    /// every selection; the selected row still shows its close button and medium weight.
    func testTheSelectedRowShowsItsStateAfterReloads() async throws {
        let first = try await openTab("/page/one", title: "Page one")
        let second = try await openTab("/page/two", title: "Page two")
        window.sidebar.reload()
        var selected = try XCTUnwrap(cell(of: second)), other = try XCTUnwrap(cell(of: first))
        XCTAssertFalse(selected.closeButton.isHidden, "the selected row offers its close button")
        XCTAssertGreaterThan(weight(selected.titleLabel), 0, "the selected row's title is medium")
        XCTAssertTrue(other.closeButton.isHidden)
        XCTAssertEqual(weight(other.titleLabel), 0)

        clickRow(of: first)
        XCTAssertTrue(window.selectedTab === first)
        selected = try XCTUnwrap(cell(of: first))
        other = try XCTUnwrap(cell(of: second))
        XCTAssertFalse(selected.closeButton.isHidden)
        XCTAssertGreaterThan(weight(selected.titleLabel), 0)
        XCTAssertTrue(other.closeButton.isHidden)
        XCTAssertEqual(weight(other.titleLabel), 0)
    }

    /// With the keyboard in the list, the selection's edge turns solid; the row's text keeps its colors.
    func testKeyboardFocusInTheListShowsOnTheSelection() throws {
        window.window?.layoutIfNeeded()
        let row = try selectedRowView()
        let resting = row.selectionStyle
        let titleColor = try XCTUnwrap(row.subviews.compactMap { $0 as? NodeCellView }.first).titleLabel.textColor
        // AppKit emphasizes a selection only in the key window, which a hidden window never is.
        row.isEmphasized = true
        XCTAssertTrue(row.isEmphasized)
        let focused = row.selectionStyle
        XCTAssertNotEqual(resting.edge, focused.edge)
        XCTAssertEqual(focused.edgeWidth, SelectionStyle.focusedEdgeWidth)
        XCTAssertGreaterThanOrEqual(SidebarChrome.contrast(focused.edge, window.sidebar.chrome.background), SelectionStyle.focusedEdgeContrast)
        XCTAssertEqual(row.interiorBackgroundStyle, .normal)
        XCTAssertEqual(try XCTUnwrap(row.subviews.compactMap { $0 as? NodeCellView }.first).titleLabel.textColor, titleColor)
        row.isEmphasized = false
        XCTAssertEqual(row.selectionStyle, resting)
    }

    // MARK: Rows

    /// Intent: the owner's "There's a bit of lag, choppy still throughout", and the plan they approved for it: a row
    /// at rest holds no close button, since AppKit lays out a hidden button in every row as it does a shown one. The
    /// row under the pointer and the selected row hold theirs, and it closes the tab as before.
    func testARowAtRestHoldsNoCloseButton() async throws {
        let first = try await openTab("/page/one", title: "Page one")
        let second = try await openTab("/page/two", title: "Page two")
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let resting = try XCTUnwrap(cell(of: first)), selected = try XCTUnwrap(cell(of: second))
        XCTAssertNil(resting.closeButton.superview, "the row the selection left holds no close button")
        XCTAssertTrue(selected.closeButton.superview === selected, "the selected row holds its own")

        let row = try XCTUnwrap(outline.rowView(atRow: window.sidebar.row(of: first.nodeID), makeIfNecessary: false))
        try hover(row, true)
        resting.layoutSubtreeIfNeeded()
        XCTAssertFalse(resting.closeButton.isHidden)
        let button = resting.closeButton.frame
        XCTAssertEqual(button.size, NSSize(width: 24, height: 24), "under the pointer: 24 pt square")
        XCTAssertEqual(button.maxX, resting.bounds.maxX - 14, "14 pt from the row's end")
        // The row is an odd number of points high, so a display without half points cannot show the exact middle.
        let halfPixel = 0.5 / (try XCTUnwrap(window.window).backingScaleFactor)
        XCTAssertEqual(button.midY, resting.bounds.midY, accuracy: halfPixel, "on its middle line, to the nearest pixel")
        XCTAssertEqual(resting.closeButton.accessibilityLabel(), "Close Tab")
        // The order VoiceOver reads the row in. A page that has loaded leaves its stopped spinner in the row, last.
        XCTAssertEqual(resting.subviews.filter { !$0.isHidden }.prefix(3), [resting.icon, resting.titleLabel, resting.closeButton])
        try hover(row, false)
        XCTAssertNil(resting.closeButton.superview, "at rest again once the pointer left")

        try hover(row, true)
        resting.closeButton.performClick(nil)
        XCTAssertNil(state.nodes[first.nodeID], "its click closes the tab")
    }

    /// A hidden close button or badge no longer keeps its space at the end of the row, so short titles
    /// fit in a narrow sidebar; the title makes room again when the close button shows.
    func testTitlesUseTheSpaceOfHiddenButtons() async throws {
        setSidebar(width: 200)
        let id = NodeID(), app = NodeID()
        browser.perform([.openTab(id: id, url: URL(string: "https://design.example/")!, title: "Design review",
                                  at: Location(.temporary(window.spaceID), index: 1)),
                         .addWebApp(id: app, url: URL(string: "https://chat.example/")!, title: "Chat",
                                    at: Location(.kept(window.profileID)))], in: window)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let tab = try XCTUnwrap(cell(of: id))
        tab.layoutSubtreeIfNeeded()
        XCTAssertTrue(tab.closeButton.isHidden)
        XCTAssertTrue(tab.badge.isHidden)
        XCTAssertEqual(trailing(tab.titleLabel), tab.bounds.maxX - 14, accuracy: 0.5, "the title runs to the row's end")
        XCTAssertLessThanOrEqual(tab.titleLabel.cell!.cellSize.width, tab.titleLabel.frame.width, "“Design review” fits at 200 pt")

        let row = try XCTUnwrap(outline.rowView(atRow: window.sidebar.row(of: id), makeIfNecessary: false))
        try hover(row, true)
        tab.layoutSubtreeIfNeeded()
        XCTAssertFalse(tab.closeButton.isHidden)
        XCTAssertEqual(trailing(tab.titleLabel), leading(tab.closeButton) - 4, accuracy: 0.5, "the title makes room for the close button")
        try hover(row, false)
        tab.layoutSubtreeIfNeeded()
        XCTAssertEqual(trailing(tab.titleLabel), tab.bounds.maxX - 14, accuracy: 0.5)

        let appCell = try XCTUnwrap(cell(of: app))
        appCell.layoutSubtreeIfNeeded()
        XCTAssertFalse(appCell.badge.isHidden)
        XCTAssertEqual(trailing(appCell.badge), appCell.bounds.maxX - 14, accuracy: 0.5, "the badge sits at the row's end")
        XCTAssertEqual(trailing(appCell.titleLabel), leading(appCell.badge) - 4, accuracy: 0.5)
    }

    /// A kept tab whose page is closed reads quieter: its title, and its icon as in the Library.
    func testClosedKeptRowsAreQuieterIconAndTitle() async throws {
        let tab = try await openTab("/page/kept", title: "Page kept")
        try performMenu("Tabs", "Keep Tab")
        var row = try XCTUnwrap(cell(of: tab))
        XCTAssertEqual(row.icon.alphaValue, 1)
        XCTAssertEqual(row.titleLabel.textColor, .labelColor)
        window.closeNode(tab.nodeID)
        XCTAssertNil(browser.liveTabs[tab.nodeID]?.webView)
        row = try XCTUnwrap(cell(of: tab.nodeID))
        XCTAssertEqual(row.icon.alphaValue, 0.6, accuracy: 0.001)
        XCTAssertEqual(row.titleLabel.textColor, window.sidebar.chrome.secondary)
        XCTAssertTrue(row.accessibilityLabel()?.hasSuffix(", closed") ?? false)
    }

    /// A closed kept tab's title is quiet, but the text being typed into it while it is renamed is in the primary
    /// label color, read from the field editor itself; ending the rename brings the quiet title back.
    func testTheTextBeingRenamedIsInThePrimaryLabelColor() async throws {
        let tab = try await openTab("/page/renamed", title: "Page renamed")
        try performMenu("Tabs", "Keep Tab")
        window.closeNode(tab.nodeID)
        let id = tab.nodeID
        var row = try XCTUnwrap(cell(of: id))
        let quiet = try XCTUnwrap(row.titleLabel.textColor)
        XCTAssertEqual(quiet, window.sidebar.chrome.secondary, "a closed kept tab's title is quiet")

        func srgb(_ color: NSColor?, in view: NSView) throws -> [CGFloat] {
            var components: [CGFloat] = []
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                if let c = color?.usingColorSpace(.sRGB) {
                    components = [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent]
                }
            }
            return try XCTUnwrap(components.isEmpty ? nil : components, "the color resolves in sRGB")
        }
        func assertLabelColor(_ color: NSColor?, _ what: String, in view: NSView) throws {
            for (a, e) in zip(try srgb(color, in: view), try srgb(.labelColor, in: view)) {
                XCTAssertEqual(a, e, accuracy: 0.01, what)
            }
        }

        window.sidebar.beginRename(id)
        row = try XCTUnwrap(cell(of: id))
        let editor = try XCTUnwrap(row.titleLabel.currentEditor() as? NSTextView, "the rename is editing")
        editor.insertText("Renamed", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        try assertLabelColor(editor.textColor, "the field editor's text color", in: row)
        try assertLabelColor(editor.typingAttributes[.foregroundColor] as? NSColor, "the typing attributes' color", in: row)
        if editor.textStorage?.length ?? 0 > 0 {
            try assertLabelColor(editor.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
                                 "the typed text's color", in: row)
        }
        XCTAssertEqual(row.titleLabel.alphaValue, 1)
        XCTAssertEqual(row.alphaValue, 1)

        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertNil(row.titleLabel.currentEditor(), "Escape ends the rename")
        window.sidebar.reload()
        row = try XCTUnwrap(cell(of: id))
        XCTAssertEqual(row.titleLabel.textColor, quiet, "the quiet title comes back")
        XCTAssertTrue(row.renameWell.isHidden)
    }

    // MARK: Address field

    /// Editing the address field puts a ring in the space's accent around it, readable at 3:1 against the
    /// sidebar in Light and Dark; idle, there is none.
    func testTheAddressFieldShowsARingWhileItIsEdited() throws {
        let field = window.sidebar.addressField
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        drawSidebar(with: RGBAColor(sidebarHue: 232, alpha: 0.35))
        // The test's new blank tab put the caret in the field.
        XCTAssertTrue(field.isEditing)
        XCTAssertEqual(field.layer?.borderWidth, SelectionStyle.focusedEdgeWidth)
        field.abandonEditing()
        XCTAssertEqual(field.layer?.borderWidth, 0)

        XCTAssertTrue(window.window!.makeFirstResponder(field.textField))
        XCTAssertTrue(field.isEditing)
        for name in [NSAppearance.Name.darkAqua, .aqua] {
            window.window?.appearance = NSAppearance(named: name)
            root.displayIfNeeded()
            XCTAssertTrue(field.isEditing, "an appearance switch keeps the editing")
            XCTAssertEqual(field.layer?.borderWidth, SelectionStyle.focusedEdgeWidth)
            let ring = try XCTUnwrap(field.layer?.borderColor.flatMap(NSColor.init(cgColor:)))
            XCTAssertGreaterThanOrEqual(SidebarChrome.contrast(ring, window.sidebar.chrome.background),
                                        SelectionStyle.focusedEdgeContrast, name.rawValue)
        }

        let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        root.displayIfNeeded()
        XCTAssertFalse(field.isEditing)
        XCTAssertEqual(field.layer?.borderWidth, 0, "Escape ends the editing and its ring")

        XCTAssertTrue(window.window!.makeFirstResponder(field.textField))
        field.abandonEditing()
        root.displayIfNeeded()
        XCTAssertEqual(field.layer?.borderWidth, 0)
    }

    /// While the field is edited, what is typed is a search or a new address, so its icon says search; once the
    /// editing ends it shows the page's security again.
    func testTheAddressFieldShowsASearchIconWhileItIsEdited() async throws {
        let field = window.sidebar.addressField
        _ = try await openTab("/page/icon", title: "Page icon")
        field.abandonEditing()
        XCTAssertFalse(field.isEditing)
        let page = "Local address on this Mac"
        XCTAssertEqual(field.securityIcon.accessibilityLabel(), page)

        XCTAssertTrue(window.window!.makeFirstResponder(field.textField))
        XCTAssertTrue(field.isEditing)
        XCTAssertEqual(field.securityIcon.accessibilityLabel(), "Search")
        XCTAssertEqual(field.securityIcon.toolTip, "Search")
        XCTAssertEqual(field.securityIcon.contentTintColor, field.hintColor)

        field.abandonEditing()
        XCTAssertFalse(field.isEditing)
        XCTAssertEqual(field.securityIcon.accessibilityLabel(), page, "the page's icon comes back when the editing ends")
        XCTAssertEqual(field.securityIcon.toolTip, page)
    }

    /// Intent: the owner's "There's a bit of lag, choppy still throughout", and the plan they approved for it: a page's
    /// load brings several events, and one that leaves its security as it was draws no new icon.
    func testAPageEventDrawsNoNewSecurityIconForTheSameSecurity() async throws {
        let field = window.sidebar.addressField
        _ = try await openTab("/page/events", title: "Page events")
        field.abandonEditing()
        let icon = try XCTUnwrap(field.securityIcon.image)
        window.sidebar.refreshNavigation()
        XCTAssertTrue(field.securityIcon.image === icon, "the same page keeps the icon it has")

        window.newTab()
        XCTAssertFalse(field.securityIcon.image === icon, "a blank page has another icon")
        XCTAssertEqual(field.securityIcon.accessibilityLabel(), "Search")
    }

    // MARK: Space bar

    /// AppKit tells the sidebar of an appearance change before the chips, so the selected chip's icon was
    /// worked out with the old appearance until something reloaded the bar. Right after a switch it is
    /// already what a reload would draw.
    func testTheSelectedSpaceIconFollowsAnAppearanceSwitchAtOnce() throws {
        let bar = window.sidebar.spaceBar
        let chip = try XCTUnwrap(bar.chips.first { $0.isSelectedSpace })
        for (first, second) in [(NSAppearance.Name.darkAqua, NSAppearance.Name.aqua), (.aqua, .darkAqua)] {
            window.window?.appearance = NSAppearance(named: first)
            window.window?.appearance = NSAppearance(named: second)
            let switched = try XCTUnwrap(chip.image?.tiffRepresentation)
            bar.reload()
            XCTAssertTrue(bar.chips.contains { $0 === chip }, "the reload keeps the chip")
            let reloaded = try XCTUnwrap(chip.image?.tiffRepresentation)
            XCTAssertEqual(switched, reloaded, "the icon right after switching to \(second.rawValue) is the one a reload draws")
        }
    }

    /// Many spaces never widen the sidebar past its setting, down to the narrowest; every space's chip stays in
    /// view without scrolling, and the current one takes drops.
    func testManySpacesStayInViewWithoutWideningTheSidebar() async throws {
        let home = window.spaceID
        let tab = try await openTab("/page/far", title: "Page far")
        let bar = window.sidebar.spaceBar
        var spaces = [home]
        for index in 1...7 { spaces.append(try XCTUnwrap(window.createSpace(in: window.profileID, name: "Space \(index)"))) }
        for width in [160.0, 200, 260] {
            setSidebar(width: width)
            let narrowest = window.sidebarItem.minimumThickness + window.sidebarWidth - window.sidebar.view.frame.width
            XCTAssertEqual(window.sidebarWidth, max(width, narrowest), accuracy: 0.5, "eight spaces keep the sidebar at \(width) pt")
            XCTAssertTrue(bar.chips.allSatisfy(bar.showsWhole), "every chip shows at \(width) pt")
        }
        let last = try XCTUnwrap(spaces.last)
        window.show(space: last)
        setSidebar(width: 160)
        XCTAssertTrue(bar.chips.allSatisfy(bar.showsWhole), "every chip shows with the last space current")

        let drag = try dragPasteboard(for: [tab.nodeID])
        let chip = try XCTUnwrap(bar.chips.first { $0.spaceID == last })
        XCTAssertEqual(chip.draggingEntered(drag), .move)
        XCTAssertTrue(chip.performDragOperation(drag))
        XCTAssertEqual(state.nodes[tab.nodeID]?.container, .temporary(last))
    }

    // MARK: Moves

    /// Moving items to another space by a chip or by the menu says where they went; moves the sidebar
    /// shows say nothing.
    func testMovingOutOfViewSaysWhereItemsWent() async throws {
        let home = window.spaceID
        let work = try XCTUnwrap(window.createSpace(in: window.profileID, name: "Work"))
        let first = try await openTab("/page/first", title: "Page first")
        let second = try await openTab("/page/second", title: "Page second")
        let notice = window.sidebar.noticeView

        let drag = try dragPasteboard(for: [first.nodeID])
        let workChip = try XCTUnwrap(window.sidebar.spaceBar.chips.first { $0.spaceID == work })
        XCTAssertTrue(workChip.performDragOperation(drag))
        XCTAssertEqual(notice.text, "“Page first” moved to Work.")

        notice.hide()
        try performContextMenu("Home", for: first.nodeID)
        XCTAssertEqual(state.nodes[first.nodeID]?.container, .temporary(home))
        XCTAssertNil(notice.text, "a move into the shown space needs no words")

        try performContextMenu("Work", for: second.nodeID)
        XCTAssertEqual(notice.text, "“Page second” moved to Work.")
        XCTAssertTrue(browser.liveTabs[second.nodeID] === second, "the page stays loaded")
        XCTAssertEqual(second.committedNavigationCount, 1, "no reload")

        notice.hide()
        XCTAssertTrue(window.moveNodes([first.nodeID], to: Location(.kept(window.profileID)), takeSelection: false))
        XCTAssertNil(notice.text, "keeping a tab in the shown space needs no words")
        let folder = NodeID()
        browser.perform([.createFolder(id: folder, title: "Box", at: Location(.kept(window.profileID)))], in: window)
        let job = ProfileID()
        browser.perform([.createProfile(id: job, name: "Job")], in: window)
        profileIDs.insert(job.rawValue)
        browser.confirmationHandler = { _ in true }
        XCTAssertTrue(window.moveNodes([first.nodeID, folder], to: Location(.kept(job)), takeSelection: false))
        XCTAssertEqual(notice.text, "2 items moved to the kept tabs of “Job”.")
    }
}
