// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

@MainActor
final class IslandShellTests: ShellTestCase {
    /// Arc's page card, measured from its screenshots: 10 pt from the window's top, right and bottom while the
    /// sidebar shows, 8 pt from the sidebar.
    func testThePageAndSplitPanesShareOneClippedIsland() async throws {
        let area = window.pageArea!
        let root = area.view
        root.layoutSubtreeIfNeeded()
        let grid = area.grid
        XCTAssertEqual(grid.frame.minX, 8, accuracy: 0.5)
        XCTAssertEqual(grid.frame.minY, 10, accuracy: 0.5)
        XCTAssertEqual(root.bounds.maxX - grid.frame.maxX, 10, accuracy: 0.5)
        XCTAssertEqual(root.bounds.maxY - grid.frame.maxY, 10, accuracy: 0.5)
        XCTAssertEqual(grid.layer?.cornerRadius, PageAreaController.islandRadius)
        XCTAssertEqual(grid.layer?.masksToBounds, true)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            window.window?.appearance = NSAppearance(named: name)
            var expected: CGColor?
            root.effectiveAppearance.performAsCurrentDrawingAppearance {
                expected = NSColor.windowBackgroundColor.cgColor
            }
            XCTAssertEqual(try XCTUnwrap(grid.layer?.backgroundColor), try XCTUnwrap(expected),
                          "the island backing follows the window's \(name.rawValue) appearance")
        }
        window.window?.appearance = nil

        _ = try await openTab("/page/one", title: "Page one")
        try performMenu("Tabs", "Open in Split View")
        window.commandBar?.setQuery(server.url("/page/two").absoluteString)
        window.commandBar?.activateSelection()
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(area.panes.count, 2)
        XCTAssertTrue(area.panes.allSatisfy { $0.view.isDescendant(of: grid) })
        for pane in area.panes {
            if let webView = pane.shownTab?.webView, webView.superview != nil {
                XCTAssertTrue(webView.isDescendant(of: grid))
            }
            XCTAssertEqual(pane.focusRing.cornerRadius, PageAreaController.islandRadius)
        }
    }

    /// The page sits in a visible rounded inset (asked for with the quiet sidebar), and new spaces start
    /// in Neutral Glass with no tint (asked for with the glass sidebar). Together they left the gutter
    /// the same white as an ordinary page in Light, so the inset and its corners vanished.
    func testTheRoundedPageStaysVisibleInNeutralGlass() async throws {
        defer { window.window?.appearance = nil }
        var settings = window.space.settings
        settings.tint = RGBAColor(red: 0.36, green: 0.42, blue: 0.95, alpha: 0)
        browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
        _ = try await openTab("/page/one", title: "Page one")
        let area = window.pageArea!
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            let png = try await WindowSnapshot.png(of: window, appearance: appearance)
            let rep = try XCTUnwrap(NSBitmapImageRep(data: png))
            let scale = CGFloat(rep.pixelsWide) / root.bounds.width
            let areaRect = area.view.convert(area.view.bounds, to: root)
            let gridRect = area.grid.convert(area.grid.bounds, to: root)
            // Halfway across the gutter to the right of the page, and inside the page below its text.
            let gutter = try XCTUnwrap(rep.colorAt(x: Int((areaRect.maxX - 5) * scale),
                                                   y: Int(root.bounds.height * 0.5 * scale))?.usingColorSpace(.sRGB))
            let page = try XCTUnwrap(rep.colorAt(x: Int(gridRect.midX * scale),
                                                 y: Int(root.bounds.height * 0.7 * scale))?.usingColorSpace(.sRGB))
            let step = max(abs(gutter.redComponent - page.redComponent), abs(gutter.greenComponent - page.greenComponent),
                           abs(gutter.blueComponent - page.blueComponent)) * 255
            XCTAssertGreaterThanOrEqual(step, 8, "the gutter stands apart from a white page in \(name.rawValue): \(gutter) vs \(page)")
        }
    }

    /// Asked for as Loon being brighter, set beside Arc in Light: Arc's sidebar reads (247, 248, 250), the frame around
    /// its page (250, 250, 250) and its search card (248, 248, 248), with no shade over the page while it searches;
    /// Loon's read 233, 220 and 236. The sidebar and card are now within 4 levels of Arc's in every channel, and the
    /// frame within 12: it keeps standing apart from a white page, which `testTheRoundedPageStaysVisibleInNeutralGlass`
    /// owns. That nothing shades the page in Light is `CommandBarTests.testTheBarShadesTheWindowAndKeepsItsKeys`'s.
    func testTheLightWindowAndLauncherAreAsBrightAsArcs() async throws {
        defer { window.window?.appearance = nil }
        _ = try await openTab("/page/one", title: "Page one")
        let light = try XCTUnwrap(NSAppearance(named: .aqua))
        window.window?.appearance = light
        await Task.yield()
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        root.layoutSubtreeIfNeeded()
        func levels(_ color: NSColor?, _ what: String) throws -> [Int] {
            let c = try XCTUnwrap(color?.usingColorSpace(.sRGB), "\(what) has a color")
            return [c.redComponent, c.greenComponent, c.blueComponent].map { Int(($0 * 255).rounded()) }
        }
        func assertNear(_ loon: [Int], _ arc: [Int], _ what: String, within: Int = 4, line: UInt = #line) {
            XCTAssertTrue(zip(loon, arc).allSatisfy { abs($0 - $1) <= within }, "\(what): Loon \(loon), Arc \(arc)", line: line)
        }

        // The sidebar's fills (the near-white wash, then the look's tint, none under Neutral Glass) drawn over macOS's
        // light glass, which drew Loon's sidebar 233 on its own.
        let glass = NSColor(srgbRed: 233 / 255.0, green: 233 / 255.0, blue: 233 / 255.0, alpha: 1)
        let sidebar = [window.sidebar.lightWash.tint, window.sidebar.background.tint].reduce(glass) { SidebarChrome.composite($1, over: $0) }
        assertNear(try levels(sidebar, "sidebar"), [247, 248, 250], "sidebar")

        var frame: NSColor?
        light.performAsCurrentDrawingAppearance { frame = (window.pageArea.view as? TintedView)?.tint.usingColorSpace(.sRGB) }
        assertNear(try levels(frame, "frame"), [250, 250, 250], "frame around the page", within: 12)

        window.showCommandBar(nil)
        let bar = try XCTUnwrap(window.commandBar)
        bar.setQuery("page")
        root.layoutSubtreeIfNeeded()
        // A hidden window draws only when pictured; the picture gives the card its fill.
        _ = try await WindowSnapshot.png(of: window, appearance: light)
        let card = bar.overlay.card.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) }
        assertNear(try levels(card, "card"), [248, 248, 248], "launcher card")

        bar.close(restoringFocus: false)
    }

    func testBrowserFullscreenDelegatePreservesTheReveal() async throws {
        _ = try await openTab("/page/one", title: "Page one")
        try performMenu("Tabs", "Open in Split View")
        window.commandBar?.setQuery(server.url("/page/two").absoluteString)
        window.commandBar?.activateSelection()
        let area = window.pageArea!
        XCTAssertEqual(area.panes.count, 2)
        let notification = Notification(name: NSWindow.didEnterFullScreenNotification, object: window.window)
        window.windowDidEnterFullScreen(notification)
        area.view.layoutSubtreeIfNeeded()
        XCTAssertTrue(area.isFullScreen)
        XCTAssertEqual(area.grid.frame.minX, 8, accuracy: 0.5)
        XCTAssertEqual(area.grid.frame.minY, 10, accuracy: 0.5)
        XCTAssertEqual(area.grid.layer?.cornerRadius, PageAreaController.islandRadius)
        XCTAssertEqual(area.grid.layer?.masksToBounds, false, "each pane clips itself, and the focused one's glow reaches past it")
        XCTAssertEqual(area.leading.focusRing.cornerRadius, PageAreaController.islandRadius, "the cards still have inner corners")
        XCTAssertEqual(area.panes.count, 2)

        window.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window.window))
        area.view.layoutSubtreeIfNeeded()
        XCTAssertFalse(area.isFullScreen)
        XCTAssertEqual(area.grid.frame.minX, 8, accuracy: 0.5)
        XCTAssertEqual(area.grid.layer?.cornerRadius, PageAreaController.islandRadius)
        XCTAssertEqual(area.leading.focusRing.cornerRadius, PageAreaController.islandRadius)
        XCTAssertEqual(area.panes.count, 2)
    }

    /// Arc's split view, from the approved plan matching it: 10 pt margins and gaps, 32 pt pane headers in the page's
    /// own top color with black or white text and glyphs, a centered link glyph and 13 pt semibold domain, and the
    /// pane with the keyboard outlined 2 pt in the accent with a soft glow that no other pane has.
    func testSplitPanesTakeArcsSpacingHeadersAndFocusGlow() async throws {
        let dark = try await openTab("/swatch?141414", title: "Swatch 141414")
        let light = try await openTab("/swatch?f6f7f9", title: "Swatch f6f7f9")
        try browser.tryPerform([.setSplitView(window.spaceID, SplitView(members: [dark.nodeID, light.nodeID]))])
        window.select(light)
        let area = window.pageArea!
        let root = area.view
        window.sidebarItem.isCollapsed = true
        try await wait("sidebar hidden") { self.window.sidebarItem.isCollapsed }
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(area.panes.count, 2)
        let left = area.panes[0], right = area.panes[1]
        XCTAssertEqual(area.grid.frame, root.bounds.insetBy(dx: 10, dy: 10), "10 pt margins on every side")
        XCTAssertEqual(right.view.frame.minX - left.view.frame.maxX, 10, accuracy: 0.5, "10 pt between the panes")

        let leftHeader = try XCTUnwrap(left.paneHeader), rightHeader = try XCTUnwrap(right.paneHeader)
        for (header, expected, ink) in [(leftHeader, [20.0, 20, 20], NSColor.white), (rightHeader, [246.0, 247, 249], NSColor.black)] {
            // A page can finish loading before it first paints, and until then WebKit gives the header a blank page's color.
            try await wait("the header to take its page's color, \(expected)") {
                (try? self.rgb(header.fill)).map { zip($0, expected).allSatisfy { abs($0 - $1) <= 2 } } ?? false
            }
            XCTAssertEqual(header.frame.height, 32)
            XCTAssertEqual(try rgb(header.site.textColor ?? .clear), try rgb(ink))
            XCTAssertEqual(try rgb(header.reload.contentTintColor ?? .clear), try rgb(ink))
            XCTAssertEqual(header.site.font, NSFont.systemFont(ofSize: 13, weight: .semibold))
            XCTAssertFalse(header.link.isHidden, "a link glyph before the domain")
            XCTAssertEqual(header.site.stringValue, "127.0.0.1:\(server.port)")
            XCTAssertEqual(header.address.frame.midX, header.bounds.midX, accuracy: 1, "the domain is centered")
        }

        XCTAssertTrue(right.isFocusedPane)
        XCTAssertFalse(right.focusRing.isHidden)
        XCTAssertTrue(left.focusRing.isHidden, "no outline on the pane without the keyboard")
        XCTAssertEqual(FocusRingView.width, 2)
        XCTAssertFalse(area.focusGlow.isHidden)
        XCTAssertEqual(area.focusGlow.frame, right.view.frame.insetBy(dx: -12, dy: -12), "the glow surrounds the focused pane")
        XCTAssertEqual(FocusGlowView.blur, 6)
        XCTAssertTrue(area.focusGlow.superview === area.grid && area.grid.subviews.first === area.focusGlow,
                      "the glow lies under every pane")
        window.focus(left)
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(area.focusGlow.frame, left.view.frame.insetBy(dx: -12, dy: -12), "the glow follows the keyboard")
        XCTAssertTrue(right.focusRing.isHidden)

        try performMenu("Tabs", "Close Split View")
        root.layoutSubtreeIfNeeded()
        XCTAssertTrue(area.focusGlow.isHidden, "a page shown alone has no glow")
        XCTAssertEqual(area.grid.frame, root.bounds, "and reaches every edge with the sidebar hidden")
    }

    /// Resizing the window or dragging the divider beside a focused pane painted that whole pane again at every step,
    /// most of a 60 Hz frame, to show a thin outline and a soft glow. Asked for as a split that resizes without it: the
    /// glow keeps the one picture it was drawn with, stretched around the pane at every size.
    func testResizingASplitNeverDrawsItsGlowAgain() async throws {
        let first = try await openTab("/page/one", title: "Page one")
        let second = try await openTab("/page/two", title: "Page two")
        try browser.tryPerform([.setSplitView(window.spaceID, SplitView(members: [first.nodeID, second.nodeID]))])
        window.select(second)
        let area = window.pageArea!
        /// The glow's picture. A hidden window draws only when pictured.
        func glow() async throws -> AnyObject {
            _ = try await WindowSnapshot.png(of: window)
            XCTAssertEqual(area.focusGlow.frame, area.panes[1].view.frame.insetBy(dx: -12, dy: -12))
            return try XCTUnwrap(area.focusGlow.layer?.contents) as AnyObject
        }
        window.window?.setContentSize(NSSize(width: 1280, height: 820))
        let drawn = try await glow()
        window.window?.setContentSize(NSSize(width: 1180, height: 760))
        let resized = try await glow()
        XCTAssertTrue(resized === drawn, "a new window size stretches the same picture")
        let pane = area.panes[1].view.frame
        drag(try XCTUnwrap(area.grid.dividers.first), toX: pane.minX - 60)
        let dragged = try await glow()
        XCTAssertGreaterThan(area.panes[1].view.frame.width, pane.width + 40)
        XCTAssertTrue(dragged === drawn, "a dragged divider stretches the same picture")
    }

    /// What `docs/macos.md` promises of the focused pane, a 2 pt outline in the space's accent and a soft 6 pt glow, in
    /// the window's picture: in Light and Dark, and after the space's color changes. Two points out, the glow is the color
    /// it was when it was painted at the pane's own size (`PaneSizedGlow`), in the same window: a color typed from one
    /// Mac failed on GitHub's, whose display has one pixel per point and an sRGB profile. It paints nothing under the
    /// pane, which is not opaque while it waits for its page.
    func testTheFocusedPanesOutlineAndGlowTakeTheSpacesColorInLightAndDark() async throws {
        defer { window.window?.appearance = nil }
        let first = try await openTab("/page/one", title: "Page one")
        let second = try await openTab("/page/two", title: "Page two")
        try browser.tryPerform([.setSplitView(window.spaceID, SplitView(members: [first.nodeID, second.nodeID]))])
        window.select(second)
        let area = window.pageArea!
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        // Red reads on a light and a dark window, so the outline is the accent itself; blue has to be lightened in Dark.
        let red = [255.0, 0, 0], blue = [0.0, 0, 255]
        let looks: [(accent: [Double], look: NSAppearance.Name, outline: [Double]?)] = [
            (red, .aqua, red), (red, .darkAqua, red), (blue, .aqua, blue), (blue, .darkAqua, nil),
        ]
        for (accent, look, outline) in looks {
            let what = "\(accent) in \(look.rawValue)"
            let tint = RGBAColor(red: accent[0] / 255, green: accent[1] / 255, blue: accent[2] / 255, alpha: 1)
            var settings = window.space.settings
            settings.accent = tint
            browser.perform([.updateSpaceSettings(window.spaceID, settings)], in: window)
            let pane = area.panes[1].view.convert(area.panes[1].view.bounds, to: root)
            /// The color `x` points right of the pane's left edge, a quarter of its height from an end (the divider's
            /// grip is at the middle), in a picture of the window.
            func color(_ x: CGFloat, in png: Data) throws -> [Double] {
                let picture = try XCTUnwrap(NSBitmapImageRep(data: png))
                let scale = CGFloat(picture.pixelsWide) / root.bounds.width
                return try rgb(try XCTUnwrap(picture.shownColor(x: Int((pane.minX + x) * scale),
                                                                y: Int((root.bounds.height - pane.midY - pane.height / 4) * scale))))
            }
            func assertNear(_ shown: [Double], _ wanted: [Double], _ part: String) {
                XCTAssertTrue(zip(shown, wanted).allSatisfy { abs($0 - $1) <= 6 }, "\(part), \(what): \(shown), not \(wanted)")
            }
            let png = try await WindowSnapshot.png(of: window, appearance: NSAppearance(named: look))

            let glow = area.focusGlow
            let sized = PaneSizedGlow(frame: glow.frame, color: NSColor(tint))
            area.grid.addSubview(sized, positioned: .below, relativeTo: nil)
            glow.isHidden = true
            let painted = try await WindowSnapshot.png(of: window, appearance: NSAppearance(named: look))
            sized.removeFromSuperview()
            glow.isHidden = false

            assertNear(try color(-1.75, in: png), try color(-1.75, in: painted), "the glow 2 pt out")
            if let outline {
                assertNear(try color(1, in: png), outline, "the outline")
            } else {
                XCTAssertGreaterThan(try color(1, in: png)[0], 20, "the outline is lighter than the accent, \(what)")
            }
        }
        let glow = area.focusGlow
        let alone = try XCTUnwrap(glow.bitmapImageRepForCachingDisplay(in: glow.bounds))
        glow.cacheDisplay(in: glow.bounds, to: alone)
        XCTAssertEqual(alone.colorAt(x: alone.pixelsWide / 2, y: alone.pixelsHigh / 2)?.alphaComponent, 0,
                       "nothing is painted under the pane")
    }

    /// A white header flashed over the dark blank page of a page newly opened in a split, until the page first painted.
    /// The header and the blank page are one color in the window's own appearance, and the header then follows the page.
    func testASplitPanesHeaderMatchesItsBlankPageAndThenFollowsThePage() async throws {
        let first = try await openTab("/page/one", title: "Page one")
        let opening = try XCTUnwrap(window.newTab(url: server.url("/slow-page?header")))
        try browser.tryPerform([.setSplitView(window.spaceID, SplitView(members: [first.nodeID, opening.nodeID]))])
        window.select(opening)
        let header = try XCTUnwrap(window.pageArea.panes[1].paneHeader), page = try XCTUnwrap(opening.webView)
        for (name, ink) in [(NSAppearance.Name.darkAqua, NSColor.white), (.aqua, .black), (.darkAqua, .white)] {
            window.window?.appearance = NSAppearance(named: name)
            window.pageArea.view.layoutSubtreeIfNeeded()
            // AppKit has a shown window's page fill itself like this; a hidden window never does.
            page.effectiveAppearance.performAsCurrentDrawingAppearance { page.updateLayer() }
            let blank = try XCTUnwrap(page.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) }, "WebKit fills the blank page")
            XCTAssertEqual(try rgb(header.fill), try rgb(blank), "\(name.rawValue): the header matches the blank page")
            XCTAssertEqual(try rgb(header.site.textColor ?? .clear), try rgb(ink), name.rawValue)
        }

        try await wait("the page's response to be held") { self.server.isHolding("slow-header") }
        server.release("slow-header")
        try await wait("the header to take the painted page's #fbfbfa") { (try? self.rgb(header.fill)) == [251, 251, 250] }
        XCTAssertEqual(try rgb(header.site.textColor ?? .clear), try rgb(.black))
    }

    private func rgb(_ color: NSColor) throws -> [Double] {
        let c = try XCTUnwrap(color.usingColorSpace(.sRGB))
        return [c.redComponent, c.greenComponent, c.blueComponent].map { Double($0 * 255).rounded() }
    }
}

/// The focused pane's glow as Loon drew it before it became one stretched picture: blurred at the pane's own size on
/// every draw, 6 pt as `docs/macos.md` gives it, in the accent at 70%. The test reads what the stretched picture must
/// still look like from it.
private final class PaneSizedGlow: NSView {
    let color: NSColor

    init(frame: NSRect, color: NSColor) {
        self.color = color
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        let card = bounds.insetBy(dx: FocusGlowView.reach, dy: FocusGlowView.reach)
        let radius = PageAreaController.islandRadius
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 6
        shadow.shadowOffset = .zero
        shadow.shadowColor = color.withAlphaComponent(0.7)
        let outline = NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius)
        let outside = NSBezierPath(rect: bounds)
        outside.append(outline)
        outside.windingRule = .evenOdd
        NSGraphicsContext.saveGraphicsState()
        outside.addClip()
        shadow.set()
        color.setFill()
        outline.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
}
