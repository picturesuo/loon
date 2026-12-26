// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Loon's eight app icons and the rule that picks one (docs/macos.md, "App icon"). Pure: the date, the
/// calendar and the hemisphere are arguments, so the shell supplies the clock and the system region.
/// The cases are in the order the App Icon menu lists them.
public enum AppIcon: String, CaseIterable, Hashable, Sendable {
    case spring, summer, autumn, winter, classic, beanie, sailor, stargazer

    /// The stored value of a pinned icon, and its artwork's file name without `.png`.
    public var id: String { rawValue }

    /// The name shown to the person.
    public var displayName: String { rawValue.capitalized }

    public enum Season: String, CaseIterable, Hashable, Sendable {
        case spring, summer, autumn, winter

        /// The icon a season shows. Classic, Beanie, Sailor and Stargazer belong to no season, so they are
        /// only ever pinned.
        public var icon: AppIcon {
            switch self {
            case .spring: .spring
            case .summer: .summer
            case .autumn: .autumn
            case .winter: .winter
            }
        }
    }

    /// The app-wide preference: always show one icon (Beanie unless the person picks another), or follow the seasons.
    public enum Choice: Hashable, Sendable {
        case seasonal
        case pinned(AppIcon)

        /// The preference's key.
        public static let key = "appIconChoice"

        /// The choice before the person makes one: Beanie, the loon in the hat, which is also the bundle's own icon,
        /// so the Dock shows the same loon before and after Loon starts.
        public static let `default`: Choice = .pinned(.beanie)

        /// `seasonal`, or an icon's id; a missing value, and any other, is `default`.
        public init(stored: String?) {
            if stored == Choice.seasonal.stored {
                self = .seasonal
            } else {
                self = stored.flatMap(AppIcon.init(rawValue:)).map(Choice.pinned) ?? .default
            }
        }

        public var stored: String {
            switch self {
            case .seasonal: "seasonal"
            case .pinned(let icon): icon.id
            }
        }
    }

    /// Regions whose seasons are the Southern Hemisphere's. Every other region, and an unknown one, is northern.
    static let southernRegions: Set<String> = ["AR", "AU", "BO", "BR", "BW", "CL", "FJ", "LS", "MG", "MZ", "NA", "NZ",
                                               "PE", "PY", "SZ", "UY", "ZA", "ZM", "ZW"]

    public static func isSouthern(regionCode: String?) -> Bool {
        regionCode.map { southernRegions.contains($0.uppercased()) } ?? false
    }

    /// The meteorological season of `date`: March to May is spring, June to August summer, September to
    /// November autumn and December to February winter, six months later in the Southern Hemisphere.
    /// The month is the Gregorian one on that day in `calendar`'s time zone, whatever calendar it is:
    /// another calendar's months do not line up with the seasons.
    public static func season(for date: Date, calendar: Calendar, isSouthern: Bool) -> Season {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let month = gregorian.component(.month, from: date)
        switch isSouthern ? (month + 5) % 12 + 1 : month {
        case 3...5: return .spring
        case 6...8: return .summer
        case 9...11: return .autumn
        default: return .winter
        }
    }

    /// The icon `choice` shows on `date`: the pinned one, or the season's.
    public static func icon(for choice: Choice, on date: Date, calendar: Calendar, isSouthern: Bool) -> AppIcon {
        switch choice {
        case .pinned(let icon): icon
        case .seasonal: season(for: date, calendar: calendar, isSouthern: isSouthern).icon
        }
    }
}
