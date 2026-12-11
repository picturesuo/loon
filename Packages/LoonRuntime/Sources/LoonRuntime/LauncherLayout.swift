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
/// The card is centered on the whole window, a little above its middle, whether the sidebar shows or not and
/// in a split, as Arc's is; in a split what it opens goes to the pane with the keyboard. Only while a split's
/// new empty pane waits for its page does the card sit inside that pane, so it never covers the other pages.
public enum LauncherLayout {
    /// The card's width where there is room for it, Arc's measured from its screenshots at 2 pixels a point.
    public static let standardWidth: CGFloat = 765
    /// The room kept clear on each side of a card centered on the window.
    public static let windowMargin: CGFloat = 24
    /// The room kept clear on each side of, and below, a card inside a pane.
    public static let paneMargin: CGFloat = 16
    /// How far down the window the card's top sits, Arc's measured share. The top stays there while the
    /// list grows or shrinks; only the card's bottom moves.
    public static let topShare: CGFloat = 0.345
    /// How far down a waiting pane the card's top sits.
    public static let paneTopShare: CGFloat = 0.18
    /// The least room above a card on the window, so it is never under the window buttons.
    public static let minimumTop: CGFloat = 52
    /// The room kept clear below a card on the window.
    public static let bottomMargin: CGFloat = 24

    public struct Placement: Equatable, Sendable {
        /// The card's frame at its tallest: its left edge, top and width are exact, and its height is the room
        /// it has, down to the margin at the bottom of its region. A card with less to list is shorter.
        public var frame: CGRect
        /// What the card is centered in: the window, or the pane it waits in.
        public var region: CGRect
        /// The pane (an index into the pane frames) that takes what the launcher opens; nil when the window
        /// shows no split or none of its panes has the keyboard.
        public var targetPane: Int?
        /// Whether the card sits inside the target pane, not on the window.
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
    ///   - contentSize: the size of the window's content, sidebar included.
    ///   - paneFrames: the frames of the page area's panes in reading order; fewer than two is no split.
    ///   - focusedPane: the index of the pane with the keyboard, if one has it.
    ///   - staysOverPane: the card belongs inside the target pane however narrow it is (the empty pane a split
    ///     adds before its page is chosen), so it never covers the other panes' pages.
    public static func placement(contentSize: CGSize, paneFrames: [CGRect], focusedPane: Int?,
                                 staysOverPane: Bool = false) -> Placement {
        let width = max(0, contentSize.width), height = max(0, contentSize.height)
        let target = paneFrames.count >= 2 ? focusedPane.flatMap { paneFrames.indices.contains($0) ? $0 : nil } : nil
        if let target, staysOverPane {
            let pane = paneFrames[target]
            let cardWidth = max(0, min(standardWidth, pane.width - 2 * paneMargin))
            let top = max(paneMargin, (pane.height * paneTopShare).rounded())
            let frame = card(in: pane, width: cardWidth, top: top, bottom: paneMargin)
            return Placement(frame: frame, region: pane, targetPane: target, isOverPane: true)
        }
        let window = CGRect(x: 0, y: 0, width: width, height: height)
        let cardWidth = min(standardWidth, width - 2 * windowMargin)
        let top = max(minimumTop, (height * topShare).rounded())
        return Placement(frame: card(in: window, width: cardWidth, top: top, bottom: bottomMargin), region: window,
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
