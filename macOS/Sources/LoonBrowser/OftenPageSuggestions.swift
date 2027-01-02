// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore

/// The often visited pages each profile's History holds (`OftenPages`), read off the main thread on the library's
/// `HistoryReader` when editing starts after History changed, and kept in memory for the address field and the
/// launcher to match each typed letter against. A private window's browser reads none.
@MainActor
final class OftenPageSuggestions {
    private weak var application: BrowserApplication?
    private struct Read {
        var pages: [OftenPage]
        /// `pages` by their site, which completion looks in for each typed letter.
        var bySite: [String: [OftenPage]]
        /// `pages` as rows a search reads, worked out once (`CommandBarSearch.historyPageRows`).
        var rows: [SearchRow]
        /// `LoonStore.historyRevision`, the profile's `historyRemovals(in:)` and its search engine when it was asked
        /// for: another engine has other results pages, which `OftenPages` leaves out.
        var revision: Int
        var removals: Int
        var engine: SearchEngine?

        init(pages: [OftenPage], revision: Int, removals: Int, engine: SearchEngine?) {
            self.pages = pages
            bySite = Dictionary(grouping: pages.filter { $0.site != nil }) { $0.site! }
            rows = CommandBarSearch.historyPageRows(pages)
            self.revision = revision
            self.removals = removals
            self.engine = engine
        }
    }
    private var reads: [ProfileID: Read] = [:]
    private var reading: Set<ProfileID> = []
    private var reader: HistoryReader?
    private var isClosed = false

    init(application: BrowserApplication) {
        self.application = application
    }

    /// The profile's last read when it still holds: none in a private window, nor after the profile's History or site
    /// suggestions were cleared since, until the next read, so nothing cleared is suggested meanwhile.
    private func read(in profile: ProfileID) -> Read? {
        guard let application, !application.isPrivate, let read = reads[profile],
              read.removals == application.store.historyRemovals(in: profile) else { return nil }
        return read
    }

    /// The profile's often pages, most visited first.
    func pages(in profile: ProfileID) -> [OftenPage] { read(in: profile)?.pages ?? [] }

    /// The profile's often pages as rows to match typed words against (`CommandBarSearch.historyPageEntries`).
    func rows(in profile: ProfileID) -> [SearchRow] { read(in: profile)?.rows ?? [] }

    /// Whether `url` is still one of the profile's often pages, as a completion showing it must be when it opens.
    func suggests(_ url: URL, in profile: ProfileID) -> Bool {
        pages(in: profile).contains { $0.url == url }
    }

    /// `completion` carrying the site's often page when it beats the home page (`OftenPages.completion`).
    func completion(_ completion: SiteCompletion?, in profile: ProfileID) -> SiteCompletion? {
        completion.map { OftenPages.completion($0, among: read(in: profile)?.bySite[$0.site.site] ?? []) }
    }

    /// Reads the profile's often pages again when History changed since the last read, off the main thread. Called
    /// as editing starts; the windows of the profile list what arrives.
    func refresh(in profile: ProfileID) {
        guard let application, !application.isPrivate else { return }
        let store = application.store
        guard !isClosed, store.keepsHistory, !reading.contains(profile) else { return }
        let revision = store.historyRevision, removals = store.historyRemovals(in: profile)
        let engine = store.searchEngine(for: profile)
        if let read = reads[profile], read.revision == revision, read.removals == removals, read.engine == engine { return }
        if reader == nil { reader = try? store.makeHistoryReader() }
        guard let reader else {
            // A library in memory has no second connection; its History is small and read here.
            reads[profile] = Read(pages: (try? store.oftenPages(in: profile)) ?? [], revision: revision, removals: removals,
                                  engine: engine)
            return
        }
        reading.insert(profile)
        Task { [weak self] in
            let pages = (try? await reader.oftenPages(in: profile, searchEngine: engine)) ?? []
            guard let self, !self.isClosed, let application = self.application else { return }
            self.reading.remove(profile)
            // A clear while it read may have removed what it found; the next editing start reads again.
            guard application.store.historyRemovals(in: profile) == removals else { return }
            self.reads[profile] = Read(pages: pages, revision: revision, removals: removals, engine: engine)
            for window in application.windows where window.profileID == profile { window.oftenPagesChanged() }
        }
    }

    func close() {
        isClosed = true
        reader?.close()
        reader = nil
        reads.removeAll()
    }
}
