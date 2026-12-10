// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreGraphics
import Foundation

/// Where a browser window's launcher (the command bar) goes: a pure function of the window's measurements,
/// which `CommandBarController` asks and `CommandBarView` applies. Every rectangle is in the coordinates of
/// the window's content, in points, with the origin at the top left and y growing downwards.
///
/// The card is centered in the page area, the window less its sidebar, so it moves with the sidebar. While
/// the window shows a split and one of its panes has the keyboard, the card sits over that pane and what it
/// opens goes there; a pane too narrow for a card of its own gets the page area's, still aimed at the pane.
public enum LauncherLayout {
    /// The card's width where there is room for it.
    public static let standardWidth: CGFloat = 640
    /// The room kept clear on each side of a card centered in the page area.
    public static let pageMargin: CGFloat = 24
    /// The room kept clear on each side of, and below, a card over a pane.
    public static let paneMargin: CGFloat = 16
    /// A pane whose own card would be narrower than this gets the page area's card.
    public static let minimumWidthOverPane: CGFloat = 280
    /// How far down its region the card's top sits: a little above the middle third, as a launcher does.
    public static let topShare: CGFloat = 0.18
    /// The least room above a card in the page area, so it is never under the window buttons.
    public static let minimumTop: CGFloat = 52
    /// The room kept clear below a card in the page area.
    public static let bottomMargin: CGFloat = 24

    public struct Placement: Equatable, Sendable {
        /// The card's frame at its tallest: its left edge, top and width are exact, and its height is the room
        /// it has, down to the margin at the bottom of its region. A card with less to list is shorter.
        public var frame: CGRect
        /// What the card is centered in: the target pane, or the page area.
        public var region: CGRect
        /// The pane (an index into the pane frames) that takes what the launcher opens; nil when the window
        /// shows no split or none of its panes has the keyboard.
        public var targetPane: Int?
        /// Whether the card sits over the target pane, not over the page area.
        public var isOverPane: Bool

        public init(frame: CGRect, region: CGRect, targetPane: Int?, isOverPane: Bool) {
            self.frame = frame
            self.region = region
            self.targetPane = targetPane
            self.isOverPane = isOverPane
        }
    }

    /// Where the card goes.
    /// - Parameters:
    ///   - contentSize: the size of the window's content.
    ///   - sidebarWidth: how much of the content's width the sidebar takes, from its left edge.
    ///   - isSidebarCollapsed: whether the sidebar is hidden, which leaves the page area the whole width.
    ///   - paneFrames: the frames of the page area's panes in reading order; fewer than two is no split.
    ///   - focusedPane: the index of the pane with the keyboard, if one has it.
    ///   - staysOverPane: the card belongs inside the target pane however narrow it is (the empty pane a split
    ///     adds before its page is chosen), so it never falls back over the other panes' pages.
    public static func placement(contentSize: CGSize, sidebarWidth: CGFloat, isSidebarCollapsed: Bool,
                                 paneFrames: [CGRect], focusedPane: Int?, staysOverPane: Bool = false) -> Placement {
        let width = max(0, contentSize.width), height = max(0, contentSize.height)
        let target = paneFrames.count >= 2 ? focusedPane.flatMap { paneFrames.indices.contains($0) ? $0 : nil } : nil
        if let target {
            let pane = paneFrames[target]
            let cardWidth = max(0, min(standardWidth, pane.width - 2 * paneMargin))
            if cardWidth >= minimumWidthOverPane || staysOverPane {
                let top = max(paneMargin, (pane.height * topShare).rounded())
                let frame = card(in: pane, width: cardWidth, top: top, bottom: paneMargin)
                return Placement(frame: frame, region: pane, targetPane: target, isOverPane: true)
            }
        }
        let left = isSidebarCollapsed ? 0 : min(max(0, sidebarWidth), width)
        let page = CGRect(x: left, y: 0, width: width - left, height: height)
        let cardWidth = min(standardWidth, page.width - 2 * pageMargin)
        let top = max(minimumTop, (height * topShare).rounded())
        return Placement(frame: card(in: page, width: cardWidth, top: top, bottom: bottomMargin), region: page,
                         targetPane: target, isOverPane: false)
    }

    /// A card `width` wide in the middle of `region`, on a whole point, its top `top` below the region's and
    /// its tallest reaching `bottom` above the region's bottom. A region with no room gives an empty card
    /// inside it.
    private static func card(in region: CGRect, width: CGFloat, top: CGFloat, bottom: CGFloat) -> CGRect {
        let width = min(max(0, width), region.width)
        let x = min(max((region.minX + (region.width - width) / 2).rounded(), region.minX), region.maxX - width)
        let top = min(max(0, top), region.height)
        return CGRect(x: x, y: region.minY + top, width: width, height: max(0, region.height - top - bottom))
    }
}
