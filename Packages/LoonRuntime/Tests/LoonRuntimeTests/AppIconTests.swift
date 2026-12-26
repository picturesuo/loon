// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonRuntime
import Testing

/// The app icon rule (docs/macos.md, "App icon"), as asked for: the icon follows the seasons, with Spring from
/// March, Summer from June, Autumn from September and Winter from December, and a person can pin any of
/// the eight instead.
@Suite struct AppIconTests {
    static func calendar(_ identifier: Calendar.Identifier = .gregorian, zone: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    /// A moment given as a Gregorian wall-clock time in `zone`.
    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0, _ second: Int = 0,
                     zone: String = "UTC") -> Date {
        calendar(zone: zone).date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute,
                                                       second: second))!
    }

    @Test("the eight icons, in the order the menu lists them, with the names on the design sheet") func icons() {
        #expect(AppIcon.allCases.map(\.id) == ["spring", "summer", "autumn", "winter", "classic", "beanie", "sailor", "stargazer"])
        #expect(AppIcon.allCases.map(\.displayName) == ["Spring", "Summer", "Autumn", "Winter", "Classic", "Beanie", "Sailor", "Stargazer"])
    }

    /// The last and first day of each season, in both hemispheres.
    static let boundaries: [(year: Int, month: Int, day: Int, north: AppIcon, south: AppIcon)] = [
        (2025, 2, 28, .winter, .summer),
        (2024, 2, 29, .winter, .summer),
        (2024, 3, 1, .spring, .autumn),
        (2025, 5, 31, .spring, .autumn),
        (2025, 6, 1, .summer, .winter),
        (2025, 8, 31, .summer, .winter),
        (2025, 9, 1, .autumn, .spring),
        (2025, 11, 30, .autumn, .spring),
        (2025, 12, 1, .winter, .summer),
        (2025, 12, 31, .winter, .summer),
        (2026, 1, 1, .winter, .summer),
    ]

    @Test("following the seasons, at the first and last second of every season's first and last day") func seasonBoundaries() {
        let utc = Self.calendar()
        for row in Self.boundaries {
            for (hour, minute, second) in [(0, 0, 0), (12, 0, 0), (23, 59, 59)] {
                let moment = Self.date(row.year, row.month, row.day, hour, minute, second)
                let label: Comment = "\(row.year)-\(row.month)-\(row.day) \(hour):\(minute):\(second)"
                #expect(AppIcon.icon(for: .seasonal, on: moment, calendar: utc, isSouthern: false) == row.north, label)
                #expect(AppIcon.icon(for: .seasonal, on: moment, calendar: utc, isSouthern: true) == row.south, label)
            }
        }
    }

    @Test("following the seasons, every month in both hemispheres") func everyMonth() {
        let north: [AppIcon] = [.winter, .winter, .spring, .spring, .spring, .summer, .summer, .summer,
                                .autumn, .autumn, .autumn, .winter]
        let south: [AppIcon] = [.summer, .summer, .autumn, .autumn, .autumn, .winter, .winter, .winter,
                                .spring, .spring, .spring, .summer]
        for month in 1...12 {
            let moment = Self.date(2026, month, 15)
            #expect(AppIcon.icon(for: .seasonal, on: moment, calendar: Self.calendar(), isSouthern: false) == north[month - 1], "month \(month)")
            #expect(AppIcon.icon(for: .seasonal, on: moment, calendar: Self.calendar(), isSouthern: true) == south[month - 1], "month \(month)")
        }
    }

    @Test("the day is the one in the calendar's time zone") func timeZoneOnABoundaryDay() {
        // 00:30 on 1 March in Auckland is still 28 February in UTC and in Los Angeles.
        let moment = Self.date(2025, 3, 1, 0, 30, zone: "Pacific/Auckland")
        #expect(AppIcon.season(for: moment, calendar: Self.calendar(zone: "Pacific/Auckland"), isSouthern: false) == .spring)
        #expect(AppIcon.season(for: moment, calendar: Self.calendar(zone: "UTC"), isSouthern: false) == .winter)
        #expect(AppIcon.season(for: moment, calendar: Self.calendar(zone: "America/Los_Angeles"), isSouthern: false) == .winter)
        // 19:00 on 31 August in Los Angeles is already 1 September in UTC.
        let evening = Self.date(2025, 8, 31, 19, zone: "America/Los_Angeles")
        #expect(AppIcon.season(for: evening, calendar: Self.calendar(zone: "America/Los_Angeles"), isSouthern: false) == .summer)
        #expect(AppIcon.season(for: evening, calendar: Self.calendar(zone: "UTC"), isSouthern: false) == .autumn)
    }

    @Test("a calendar that is not Gregorian gives the same seasons: its months are not the seasons' months",
          arguments: [Calendar.Identifier.hebrew, .islamicUmmAlQura, .buddhist, .japanese, .chinese, .persian])
    func nonGregorianCalendar(_ identifier: Calendar.Identifier) {
        for zone in ["UTC", "Asia/Tokyo"] {
            let calendar = Self.calendar(identifier, zone: zone)
            for row in Self.boundaries {
                for (hour, minute) in [(0, 30), (23, 30)] {
                    let moment = Self.date(row.year, row.month, row.day, hour, minute, zone: zone)
                    let label: Comment = "\(identifier) \(zone) \(row.year)-\(row.month)-\(row.day) \(hour):\(minute)"
                    #expect(AppIcon.icon(for: .seasonal, on: moment, calendar: calendar, isSouthern: false) == row.north, label)
                    #expect(AppIcon.icon(for: .seasonal, on: moment, calendar: calendar, isSouthern: true) == row.south, label)
                }
            }
        }
    }

    @Test("the hemisphere of a region") func hemisphere() {
        let southern = ["AR", "AU", "BO", "BR", "BW", "CL", "FJ", "LS", "MG", "MZ", "NA", "NZ", "PE", "PY", "SZ", "UY",
                        "ZA", "ZM", "ZW"]
        #expect(southern.allSatisfy { AppIcon.isSouthern(regionCode: $0) })
        #expect(AppIcon.isSouthern(regionCode: "au"), "a region code's case does not matter")
        for northern in ["US", "GB", "CN", "JP", "DE", "IN", "KE", "ID", "EC", "001", "419", "", "AUS", "Australia"] {
            #expect(!AppIcon.isSouthern(regionCode: northern), "\(northern)")
        }
        #expect(!AppIcon.isSouthern(regionCode: nil), "an unknown region counts as northern")
    }

    /// The owner asked that the loon in the hat be the icon from the start, with the others still a choice away.
    @Test("the stored choice: seasonal, an icon's id, and anything else as Beanie") func storedChoice() {
        #expect(AppIcon.Choice.key == "appIconChoice")
        #expect(AppIcon.Choice.default == .pinned(.beanie))
        #expect(AppIcon.Choice(stored: nil) == .pinned(.beanie), "a person who never chose sees the loon in the hat")
        #expect(AppIcon.Choice(stored: "seasonal") == .seasonal)
        #expect(AppIcon.Choice(stored: "") == .pinned(.beanie))
        #expect(AppIcon.Choice(stored: "toque") == .pinned(.beanie))
        #expect(AppIcon.Choice(stored: "Seasonal") == .pinned(.beanie), "ids are exact")
        for icon in AppIcon.allCases {
            #expect(AppIcon.Choice(stored: icon.id) == .pinned(icon))
            #expect(AppIcon.Choice.pinned(icon).stored == icon.id)
        }
        #expect(AppIcon.Choice.seasonal.stored == "seasonal")
    }

    @Test("a pinned icon ignores the date and the hemisphere") func pinnedIgnoresTheDate() {
        let utc = Self.calendar()
        for icon in AppIcon.allCases {
            for month in 1...12 {
                for southern in [false, true] {
                    #expect(AppIcon.icon(for: .pinned(icon), on: Self.date(2026, month, 1), calendar: utc, isSouthern: southern) == icon)
                }
            }
        }
    }
}
