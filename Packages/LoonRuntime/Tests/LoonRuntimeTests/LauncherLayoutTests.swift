// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import Foundation
import LoonRuntime
import Testing

/// Where the launcher goes, case by case, then 1,000 seeded random windows: the card lies wholly inside the
/// region it is placed in (the focused pane or the page area), is centered there within half a point, and
/// keeps the width rules and the 280 pt fallback.
@Suite struct LauncherLayoutTests {
    typealias L = LauncherLayout

    func place(_ width: CGFloat = 1280, _ height: CGFloat = 820, sidebar: CGFloat = 260, collapsed: Bool = false,
               panes: [CGRect] = [], focused: Int? = nil) -> L.Placement {
        L.placement(contentSize: CGSize(width: width, height: height), sidebarWidth: sidebar, isSidebarCollapsed: collapsed,
                    paneFrames: panes, focusedPane: focused)
    }

    /// Panes the way the page area lays a split out: one row of two or three, or two rows of two, a 1 pt divider between.
    func panes(in page: CGRect, shares: [CGFloat], topShare: CGFloat = 0.5) -> [CGRect] {
        let rows: [[Int]] = shares.count == 4 ? [[0, 1], [2, 3]] : [Array(shares.indices)]
        let top = rows.count == 2 ? ((page.height - 1) * topShare).rounded() : page.height
        let heights = rows.count == 2 ? [top, page.height - 1 - top] : [page.height]
        var frames = Array(repeating: CGRect.zero, count: shares.count)
        var y = page.minY
        for (row, positions) in rows.enumerated() {
            let available = page.width - CGFloat(positions.count - 1)
            var x = page.minX
            for (column, position) in positions.enumerated() {
                let width = column == positions.count - 1 ? page.maxX - x : (available * shares[position]).rounded()
                frames[position] = CGRect(x: x, y: y, width: width, height: heights[row])
                x += width + 1
            }
            y += heights[row] + 1
        }
        return frames
    }

    // MARK: The page area

    @Test func onePageCentersTheCardInThePageAreaNotTheWindow() {
        let placed = place()
        #expect(placed.region == CGRect(x: 260, y: 0, width: 1020, height: 820))
        #expect(placed.frame == CGRect(x: 450, y: 148, width: 640, height: 648))
        #expect(placed.frame.midX == placed.region.midX)
        #expect(placed.targetPane == nil && !placed.isOverPane)
    }

    @Test func theCardFollowsTheSidebarsWidth() {
        #expect(place(sidebar: 180).frame.minX == 410)
        #expect(place(sidebar: 320).frame.minX == 480)
        #expect(place(sidebar: 261).frame.minX == 451, "a half point is rounded, never past half a point off center")
        for sidebar in stride(from: CGFloat(180), through: 320, by: 7) {
            let placed = place(sidebar: sidebar)
            #expect(abs(placed.frame.midX - (sidebar + 1280) / 2) <= 0.5)
            #expect(placed.frame.width == 640)
        }
    }

    @Test func aHiddenSidebarGivesThePageAreaTheWholeWindow() {
        let placed = place(sidebar: 260, collapsed: true)
        #expect(placed.region == CGRect(x: 0, y: 0, width: 1280, height: 820))
        #expect(placed.frame == CGRect(x: 320, y: 148, width: 640, height: 648))
    }

    @Test func aNarrowPageAreaKeepsTheCardsMargins() {
        let placed = place(720, 420, sidebar: 288)
        #expect(placed.frame == CGRect(x: 312, y: 76, width: 384, height: 320), "24 pt each side, and room below")
        #expect(placed.frame.maxY == 420 - L.bottomMargin)
    }

    @Test func theTopIsAsBeforeNeverUnderTheWindowButtons() {
        #expect(place(1280, 820).frame.minY == 148)
        #expect(place(1280, 1000).frame.minY == 180)
        #expect(place(1280, 200).frame.minY == L.minimumTop)
    }

    @Test func onePaneIsNoSplit() {
        let page = CGRect(x: 260, y: 0, width: 1020, height: 820)
        let placed = place(panes: [page], focused: 0)
        #expect(placed == place())
        #expect(placed.targetPane == nil)
    }

    // MARK: A split

    @Test func aSplitOfTwoPutsTheCardOverTheFocusedPane() {
        let frames = panes(in: CGRect(x: 260, y: 0, width: 1020, height: 820), shares: [0.5, 0.5])
        #expect(frames == [CGRect(x: 260, y: 0, width: 510, height: 820), CGRect(x: 771, y: 0, width: 509, height: 820)])
        let right = place(panes: frames, focused: 1)
        #expect(right.targetPane == 1 && right.isOverPane)
        #expect(right.region == frames[1])
        #expect(right.frame == CGRect(x: 787, y: 148, width: 477, height: 656), "the pane's width less 32 pt")
        let left = place(panes: frames, focused: 0)
        #expect(left.targetPane == 0 && left.frame == CGRect(x: 276, y: 148, width: 478, height: 656))
    }

    @Test func aSplitOfFourPutsTheCardOverTheFocusedPane() {
        let frames = panes(in: CGRect(x: 260, y: 0, width: 1020, height: 820), shares: [0.5, 0.5, 0.5, 0.5])
        #expect(frames[3] == CGRect(x: 771, y: 411, width: 509, height: 409))
        let placed = place(panes: frames, focused: 3)
        #expect(placed.targetPane == 3 && placed.isOverPane)
        #expect(placed.frame == CGRect(x: 787, y: 485, width: 477, height: 319))
        #expect(frames[3].contains(placed.frame))
        for index in frames.indices {
            let other = place(panes: frames, focused: index)
            #expect(other.targetPane == index && frames[index].contains(other.frame))
        }
    }

    @Test func aWidePaneKeepsTheStandardWidth() {
        let frames = panes(in: CGRect(x: 0, y: 32, width: 2000, height: 1000), shares: [0.5, 0.5])
        let placed = place(2000, 1032, collapsed: true, panes: frames, focused: 0)
        #expect(placed.frame.width == L.standardWidth)
        #expect(placed.frame.midX == frames[0].midX)
        #expect(placed.frame.minY == 212, "0.18 of the pane's height below its top")
    }

    @Test func aPaneTooNarrowForItsOwnCardGetsThePageAreasStillAimedAtIt() {
        // Three side by side at their narrowest: 260 pt each, a card of 228 pt.
        let frames = panes(in: CGRect(x: 260, y: 0, width: 782, height: 820), shares: [1 / 3, 1 / 3, 1 / 3])
        let placed = place(1042, 820, panes: frames, focused: 1)
        #expect(placed.targetPane == 1 && !placed.isOverPane)
        #expect(placed.region == CGRect(x: 260, y: 0, width: 782, height: 820))
        #expect(placed.frame == place(1042, 820).frame)
    }

    @Test func theFallbackStartsBelow280Points() {
        func pair(_ rightWidth: CGFloat) -> [CGRect] {
            [CGRect(x: 0, y: 0, width: 600, height: 700), CGRect(x: 601, y: 0, width: rightWidth, height: 700)]
        }
        let fits = place(601 + 312, 700, collapsed: true, panes: pair(312), focused: 1)
        #expect(fits.isOverPane && fits.frame.width == 280)
        let narrow = place(601 + 311, 700, collapsed: true, panes: pair(311), focused: 1)
        #expect(!narrow.isOverPane && narrow.targetPane == 1 && narrow.frame.width == L.standardWidth)
    }

    @Test func aSplitWithoutAFocusedPaneUsesThePageArea() {
        let frames = panes(in: CGRect(x: 260, y: 0, width: 1020, height: 820), shares: [0.5, 0.5])
        for focused in [nil, -1, 2] as [Int?] {
            let placed = place(panes: frames, focused: focused)
            #expect(placed.targetPane == nil && !placed.isOverPane && placed.frame == place().frame)
        }
    }

    @Test func sizesNoWindowHasStillGiveACardInsideIt() {
        for (width, height, sidebar) in [(0, 0, 0), (40, 30, 260), (300, 100, 500), (720, 420, -20)] as [(CGFloat, CGFloat, CGFloat)] {
            let placed = place(width, height, sidebar: sidebar)
            let frame = placed.frame
            #expect(frame.width >= 0 && frame.height >= 0)
            #expect(frame.minX >= 0 && frame.minY >= 0 && frame.maxX <= width && frame.maxY <= height,
                    "\(width) by \(height), sidebar \(sidebar): \(frame)")
        }
    }

    // MARK: Properties

    @Test("The card is inside its region, centered and of the right width", arguments: Array(UInt64(1)...1000))
    func randomWindows(seed: UInt64) {
        var random = SeededRandom(seed: seed)
        let width = CGFloat(720 + random.next(1841))
        let height = CGFloat(420 + random.next(1181))
        let collapsed = random.next(4) == 0
        let widest = Int(SidebarWidth.maximum(inWindowOfWidth: width))
        let sidebar = CGFloat(180 + random.next(widest - 180 + 1))
        let strip: CGFloat = collapsed ? 32 : 0
        let page = CGRect(x: collapsed ? 0 : sidebar, y: strip, width: width - (collapsed ? 0 : sidebar), height: height - strip)
        let count = 1 + random.next(4)
        func share(_ range: ClosedRange<Int>) -> CGFloat { CGFloat(range.lowerBound + random.next(range.count)) / 100 }
        let shares: [CGFloat]
        switch count {
        case 1: shares = [1]
        case 2:
            let first = share(20...80)
            shares = [first, 1 - first]
        case 3:
            let first = share(10...45), second = share(10...45)
            shares = [first, second, 1 - first - second]
        default:
            let top = share(20...80), bottom = share(20...80)
            shares = [top, 1 - top, bottom, 1 - bottom]
        }
        let frames = panes(in: page, shares: shares, topShare: share(20...80))
        let focused: Int? = random.next(8) == 0 ? nil : random.next(count)
        let placed = L.placement(contentSize: CGSize(width: width, height: height), sidebarWidth: sidebar,
                                 isSidebarCollapsed: collapsed, paneFrames: frames, focusedPane: focused)
        let what = "seed \(seed): \(Int(width)) by \(Int(height)), sidebar \(collapsed ? "hidden" : "\(Int(sidebar))"), \(count) panes, focused \(focused.map(String.init) ?? "none") -> \(placed)"

        let pageArea = CGRect(x: collapsed ? 0 : sidebar, y: 0, width: width - (collapsed ? 0 : sidebar), height: height)
        let isSplit = count >= 2
        let target = isSplit ? focused : nil
        #expect(placed.targetPane == target, "the focused pane of a split is the target: \(what)")
        let ownWidth = target.map { min(L.standardWidth, frames[$0].width - 2 * L.paneMargin) }
        let overPane = (ownWidth ?? 0) >= L.minimumWidthOverPane
        #expect(placed.isOverPane == overPane, "a pane with room for 280 pt has its own card: \(what)")
        let region = overPane ? frames[target!] : pageArea
        #expect(placed.region == region, "\(what)")
        #expect(placed.frame.width == (overPane ? ownWidth! : min(L.standardWidth, pageArea.width - 2 * L.pageMargin)), "the width rule: \(what)")
        #expect(placed.frame.width >= L.minimumWidthOverPane, "never narrower than 280 pt in a real window: \(what)")
        #expect(abs(placed.frame.midX - region.midX) <= 0.5, "centered within half a point: \(what)")
        #expect(region.contains(placed.frame), "wholly inside its region: \(what)")
        #expect(placed.frame.height > 0, "\(what)")
        let margin = overPane ? L.paneMargin : L.pageMargin
        #expect(placed.frame.minX - region.minX >= margin - 0.5 && region.maxX - placed.frame.maxX >= margin - 0.5, "its side margins: \(what)")
        #expect(region.maxY - placed.frame.maxY == (overPane ? L.paneMargin : L.bottomMargin), "room below: \(what)")
        if !overPane {
            #expect(placed.frame.minY == max(L.minimumTop, (height * L.topShare).rounded()), "the top as before: \(what)")
        }
    }
}
