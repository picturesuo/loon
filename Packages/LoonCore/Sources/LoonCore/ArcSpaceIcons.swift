// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// An Arc space's icon, as Loon stores a space's icon: an emoji or a system symbol's name.
extension ArcSidebarImport {
    /// The icons Arc's picker offers besides emoji, by the name Arc saves (`colorPallete` is its spelling), each with
    /// the system symbol that looks most like Arc's own, filled where Arc's is. macOS has no ringed planet, pizza or
    /// skull, so those three are emoji. Arc also knows `github`, `linear` and `figma`, brand marks with no counterpart.
    static let symbolIcons: [String: String] = [
        "star": "star.fill", "bookmark": "bookmark.fill", "heart": "heart.fill", "flag": "flag.fill",
        "flash": "bolt.fill", "triangle": "triangle.fill", "medical": "staroflife.fill", "notifications": "bell.fill",
        "bulb": "lightbulb.fill", "shapes": "triangle.circle.fill", "grid": "square.grid.2x2.fill",
        "apps": "circle.grid.3x3.fill", "layers": "square.stack.3d.up.fill", "server": "cylinder.split.1x2.fill",
        "albums": "rectangle.stack.fill", "copy": "square.fill.on.square.fill", "folder": "folder.fill",
        "fileTrayFull": "tray.full.fill", "calendar": "calendar", "mail": "envelope.fill",
        "checkbox": "checkmark.square.fill", "document": "doc.fill", "book": "book.fill",
        "chatBubbleEllipses": "ellipsis.message.fill", "people": "person.2.fill", "terminal": "terminal.fill",
        "construction": "wrench.and.screwdriver.fill", "square": "square.fill", "egg": "oval.portrait.fill",
        "ellipse": "circle.fill", "moon": "moon.fill", "sunny": "sun.max.fill", "planet": "🪐", "leaf": "leaf.fill",
        "cloud": "cloud.fill", "paw": "pawprint.fill", "bag": "bag.fill", "gift": "gift.fill", "bed": "bed.double.fill",
        "restaurant": "fork.knife", "barbell": "dumbbell.fill", "airplane": "airplane", "musicalNote": "music.note",
        "colorPallete": "paintpalette.fill", "video": "video.fill", "bandage": "bandage.fill",
        "code": "chevron.left.forwardslash.chevron.right", "baseball": "baseball.fill", "cloudOutline": "cloud",
        "map": "map.fill", "bonfire": "flame.fill", "pizza": "🍕", "skull": "💀", "receipt": "scroll.fill",
        "thumbsUp": "hand.thumbsup.fill", "train": "tram.fill", "rss": "dot.radiowaves.up.forward",
        "search": "magnifyingglass",
    ]

    /// `customInfo.iconType`: `{"emoji_v2": "🦊"}`, `{"emoji": "🦊"}` or `{"emoji": 129418}` give the emoji, and
    /// `{"icon": "sunny"}` the symbol matching Arc's. Nil for no icon, or one Loon has no match for.
    static func icon(_ customInfo: Any?) -> String? {
        guard let icon = (customInfo as? [String: Any])?["iconType"] as? [String: Any] else { return nil }
        for key in ["emoji_v2", "emoji"] {
            if let text = icon[key] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
            if let number = icon[key] as? NSNumber, let scalar = Unicode.Scalar(number.uint32Value), scalar.properties.isEmoji {
                return String(Character(scalar))
            }
        }
        return (icon["icon"] as? String).flatMap { symbolIcons[$0] }
    }

    /// Gives Arc's icon to each space in `state` that an import of `sidebar` made and that has none, as builds that
    /// dropped Arc's symbol icons left it. Which Loon profile Arc's went into is not recorded, so each is tried.
    static func missingIcons(from sidebar: Sidebar, state: BrowserState) -> [Command] {
        sidebar.spaces.flatMap { arcSpace -> [Command] in
            guard let icon = arcSpace.icon else { return [] }
            return state.orderedProfiles.compactMap { profile in
                let id = spaceID(for: arcSpace, in: loonProfileID(for: arcSpace.profile, into: profile.id))
                guard let space = state.spaces[id], space.icon == nil else { return nil }
                return .setSpaceIcon(id, icon: icon)
            }
        }
    }
}
