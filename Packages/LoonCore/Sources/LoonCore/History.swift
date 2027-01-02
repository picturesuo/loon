// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// One page a profile showed, as History lists it.
public struct HistoryVisit: Hashable, Sendable, Identifiable {
    /// The row's id in `history_visits`; stable until the visit is deleted.
    public let id: Int64
    public var profileID: ProfileID
    /// The page's address without a user name or password.
    public var url: URL
    public var title: String
    /// When it was last loaded: a load of the same address within `History.repeatWindow` moves this forward.
    public var visitedAt: Date

    public init(id: Int64, profileID: ProfileID, url: URL, title: String, visitedAt: Date) {
        self.id = id
        self.profileID = profileID
        self.url = url
        self.title = title
        self.visitedAt = visitedAt
    }
}

/// The parts of a profile's browsing data kept in the library, which `LoonStore.clearBrowsingData` removes. Cookies,
/// site data and cached files live in the profile's website data store instead, which the shell clears.
public struct LibraryBrowsingData: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// History visits.
    public static let history = LibraryBrowsingData(rawValue: 1 << 0)
    /// The sites site completion remembers.
    public static let siteSuggestions = LibraryBrowsingData(rawValue: 1 << 1)
    /// Archived tabs, with their saved back and forward history.
    public static let archivedTabs = LibraryBrowsingData(rawValue: 1 << 2)
}

/// The ranges History > Clear History… and Clear Browsing Data… offer, as Arc and Chromium name them.
public enum HistoryClearRange: String, CaseIterable, Sendable {
    case lastHour
    case today
    case todayAndYesterday
    case all

    /// The earliest visit time the range removes, or nil for every visit. Today and yesterday start at
    /// midnight in `calendar`'s time zone.
    public func start(now: Date, calendar: Calendar) -> Date? {
        let today = calendar.startOfDay(for: now)
        switch self {
        case .lastHour: return now.addingTimeInterval(-60 * 60)
        case .today: return today
        case .todayAndYesterday: return calendar.date(byAdding: .day, value: -1, to: today) ?? today.addingTimeInterval(-86_400)
        case .all: return nil
        }
    }
}

public enum History {
    /// How long a visit is kept: 90 days, as Chromium (and so Arc) keeps history.
    public static let retention: TimeInterval = 90 * 86_400
    /// Loads of the same address this close together are one visit.
    public static let repeatWindow: TimeInterval = 30 * 60

    /// The address History records for a committed page: an HTTP(S) address with a host, without its user
    /// name or password. Nil for any other page (`about:`, `file:`, `data:`, an extension's page).
    public static func address(of url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(), !host.isEmpty,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.user = nil
        components.password = nil
        return components.url
    }

    /// The words of a search, folded as `searchText` is. Blank text has none and matches every visit.
    static func terms(of query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }.filter { !$0.isEmpty }
    }

    /// What a search looks in: the title and the address, folded so a word matches regardless of case and
    /// accents. Stored with the row because SQLite's own matching folds neither non-ASCII case nor accents.
    static func searchText(title: String, url: URL) -> String {
        fold(title + "\n" + url.absoluteString)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}

/// Searches one library's history on its own SQLite connection and queue, so a search over many visits never
/// holds the main thread. It reads only what the store committed; the store does every write.
public final class HistoryReader: @unchecked Sendable {
    // Touched only on `queue`.
    private let database: Database
    private let queue = DispatchQueue(label: "Loon.HistoryReader")
    private var isClosed = false

    init(path: String) throws(CoreError) {
        database = try Database(path: path, busyTimeoutMilliseconds: 2000, readOnly: true)
    }

    /// The profile's visits whose title or address holds every word of `query` (ignoring case and accents),
    /// newest first, at most `limit`.
    public func visits(in profile: ProfileID, matching query: String = "", limit: Int = .max) async throws -> [HistoryVisit] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do throws(CoreError) {
                    guard !isClosed else { throw .closed }
                    continuation.resume(returning: try Persistence.historyVisits(database, in: profile, matching: query, limit: limit))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// The profile's often visited pages that typing may suggest, as of `now` (`OftenPages`), most visited first.
    /// `searchEngine` is the profile's, whose results pages are never suggested when it is a custom address.
    public func oftenPages(in profile: ProfileID, now: Date = Date(), searchEngine: SearchEngine?) async throws -> [OftenPage] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do throws(CoreError) {
                    guard !isClosed else { throw .closed }
                    let pages = try Persistence.oftenPages(database, in: profile, now: now)
                    continuation.resume(returning: OftenPages.suggested(pages, searchEngine: searchEngine))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Releases the connection once searches already asked for have finished. Later searches throw `closed`.
    public func close() {
        queue.async { [self] in
            isClosed = true
            database.close()
        }
    }
}
