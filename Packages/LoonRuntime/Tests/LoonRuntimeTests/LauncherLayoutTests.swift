// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import Foundation
import LoonRuntime
import Testing

/// Where the launcher goes. The numbers are Arc's ⌘T bar as the approved plan measured it from Arc's own
/// screenshots: a card 765 pt wide, never closer than 24 pt to the window's sides, centered on the whole
/// window whether the sidebar shows or not and in a split, its top 34.5 % down the window. While a split's
/// new pane waits for its page the card stays inside that pane. Then 1,000 seeded random windows.
@Suite struct LauncherLayoutTests {
    typealias L = LauncherLayout

    func place(_ width: CGFloat = 1280, _ height: CGFloat = 820, panes: [CGRect] = [], focused: Int? = nil,
               staysOverPane: Bool = false) -> L.Placement {
        L.placement(contentSize: CGSize(width: width, height: height), paneFrames: panes, focusedPane: focused,
                    staysOverPane: staysOverPane)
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

    // MARK: On the window

    @Test func theCardIsArcsWidthCenteredOnTheWholeWindow() {
        let placed = place()
        #expect(placed.region == CGRect(x: 0, y: 0, width: 1280, height: 820))
        // (1280 - 765) / 2 = 257.5, put on a whole point; 0.345 × 820 = 282.9; 820 - 283 - 24 = 513.
        #expect(placed.frame == CGRect(x: 258, y: 283, width: 765, height: 513))
        #expect(abs(placed.frame.midX - 640) <= 0.5)
        #expect(placed.targetPane == nil && !placed.isOverPane)
    }

    @Test func aNarrowWindowKeeps24PointsEachSide() {
        let placed = place(720, 420)
        #expect(placed.frame == CGRect(x: 24, y: 145, width: 672, height: 251))
        #expect(place(812, 600).frame.width == 764)
        #expect(place(813, 600).frame.width == 765)
    }

    @Test func theTopIsAThirdDownNeverUnderTheWindowButtons() {
        #expect(place(1280, 1000).frame.minY == 345)
        #expect(place(1280, 600).frame.minY == 207)
        #expect(place(1280, 140).frame.minY == L.minimumTop)
    }

    @Test func onePaneIsNoSplit() {
        let page = CGRect(x: 260, y: 0, width: 1020, height: 820)
        let placed = place(panes: [page], focused: 0)
        #expect(placed == place())
    }

    // MARK: A split

    @Test func aSplitKeepsTheCardOnTheWindowAimedAtTheFocusedPane() {
        let frames = panes(in: CGRect(x: 260, y: 0, width: 1020, height: 820), shares: [0.5, 0.5])
        #expect(frames == [CGRect(x: 260, y: 0, width: 510, height: 820), CGRect(x: 771, y: 0, width: 509, height: 820)])
        for focused in [0, 1] {
            let placed = place(panes: frames, focused: focused)
            #expect(placed.targetPane == focused && !placed.isOverPane)
            #expect(placed.frame == place().frame)
        }
        let four = panes(in: CGRect(x: 260, y: 0, width: 1020, height: 820), shares: [0.5, 0.5, 0.5, 0.5])
        let placed = place(panes: four, focused: 3)
        #expect(placed.targetPane == 3 && placed.frame == place().frame)
    }

    @Test func aSplitWithoutAFocusedPaneAimsAtNone() {
        let frames = panes(in: CGRect(x: 260, y: 0, width: 1020, height: 820), shares: [0.5, 0.5])
        for focused in [nil, -1, 2] as [Int?] {
            let placed = place(panes: frames, focused: focused)
            #expect(placed.targetPane == nil && !placed.isOverPane && placed.frame == place().frame)
        }
    }

    // MARK: A pane waiting for its page

    @Test func aWaitingPaneKeepsTheCardInside() {
        let frames = panes(in: CGRect(x: 260, y: 0, width: 1020, height: 820), shares: [0.5, 0.5])
        let placed = place(panes: frames, focused: 1, staysOverPane: true)
        #expect(placed.targetPane == 1 && placed.isOverPane && placed.region == frames[1])
        // 509 - 2 × 16 = 477 wide; 0.18 × 820 = 147.6 down; 820 - 148 - 16 = 656 tall.
        #expect(placed.frame == CGRect(x: 787, y: 148, width: 477, height: 656))
        let narrow = [CGRect(x: 0, y: 0, width: 900, height: 700), CGRect(x: 901, y: 0, width: 200, height: 700)]
        let inside = place(1101, 700, panes: narrow, focused: 1, staysOverPane: true)
        #expect(inside.isOverPane && inside.frame.width == 168 && narrow[1].contains(inside.frame))
        let wide = panes(in: CGRect(x: 0, y: 0, width: 2000, height: 1000), shares: [0.5, 0.5])
        #expect(place(2000, 1000, panes: wide, focused: 0, staysOverPane: true).frame.width == L.standardWidth)
    }

    @Test func sizesNoWindowHasStillGiveACardInsideIt() {
        for (width, height) in [(0, 0), (40, 30), (300, 100)] as [(CGFloat, CGFloat)] {
            let frame = place(width, height).frame
            #expect(frame.width >= 0 && frame.height >= 0)
            #expect(frame.minX >= 0 && frame.minY >= 0 && frame.maxX <= width && frame.maxY <= height,
                    "\(width) by \(height): \(frame)")
        }
    }

    // MARK: Properties

    @Test("The card is inside the window, centered on it and of the right width", arguments: Array(UInt64(1)...1000))
    func randomWindows(seed: UInt64) {
        var random = SeededRandom(seed: seed)
        let width = CGFloat(720 + random.next(1841))
        let height = CGFloat(420 + random.next(1181))
        let collapsed = random.next(4) == 0
        let widest = Int(SidebarWidth.maximum(inWindowOfWidth: width))
        let sidebar = CGFloat(180 + random.next(widest - 180 + 1))
        let page = CGRect(x: collapsed ? 0 : sidebar, y: 0, width: width - (collapsed ? 0 : sidebar), height: height)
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
        let placed = place(width, height, panes: frames, focused: focused)
        let what = "seed \(seed): \(Int(width)) by \(Int(height)), \(count) panes, focused \(focused.map(String.init) ?? "none") -> \(placed)"

        let window = CGRect(x: 0, y: 0, width: width, height: height)
        #expect(placed.targetPane == (count >= 2 ? focused : nil), "the focused pane of a split is the target: \(what)")
        #expect(!placed.isOverPane && placed.region == window, "\(what)")
        #expect(placed.frame.width == min(765, width - 48), "the width rule: \(what)")
        #expect(abs(placed.frame.midX - width / 2) <= 0.5, "centered within half a point: \(what)")
        #expect(window.contains(placed.frame) && placed.frame.height > 0, "\(what)")
        #expect(placed.frame.minY == max(52, (height * 0.345).rounded()), "the top: \(what)")
        #expect(height - placed.frame.maxY == 24, "room below: \(what)")
    }
}
