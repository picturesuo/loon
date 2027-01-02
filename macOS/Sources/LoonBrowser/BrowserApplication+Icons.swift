// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// What the browser's favorite-icon work keeps between calls. Only the extension below changes it.
@MainActor
final class IconUpkeep {
    fileprivate(set) var looksUnderWay = 0
    fileprivate(set) var looksStarted = 0
    /// The sites each profile's passes have asked this launch: a later pass asks only sites added since.
    fileprivate var fetchedSites: [ProfileID: Set<String>] = [:]
    fileprivate(set) var fetchPasses: [ProfileID: Task<Void, Never>] = [:]
    /// Set by an ordinary launch, so a profile whose runtime starts later in it gets its pass too. Tests
    /// and background checks leave it off.
    fileprivate(set) var fetchesMissing = false
}

/// Favorite icons: looking for a shown page's icon, fetching kept rows' icons once per launch, and pruning icon
/// files of sites no row names and the launcher no longer suggests.
extension BrowserApplication {
    /// Whether `command`, about to be applied, can leave an icon file nothing names (`iconSites(in:)`): by taking rows
    /// away or moving them, or by moving a page or a home to another site. A title change, or a step within one site, as a
    /// single-page app makes all the time, keeps every row's site.
    func mayOrphanIconFiles(_ command: Command) -> Bool {
        switch command {
        case .updatePage(let id, let url, _): FavoriteIcons.origin(url) != FavoriteIcons.origin(state.nodes[id]?.url)
        case .setHomeURL, .deleteSpace, .move, .deleteNode, .archiveIdleTabs: true
        default: false
        }
    }

    func pruneIconFiles(in context: BrowserContext) {
        guard context.favoriteIcons.hasArtwork else { return }
        context.favoriteIcons.retainArtwork(for: iconSites(in: context.profile.id))
    }

    /// The sites whose icons `profile` keeps: those its rows name, and those the launcher suggests, whose tabs may
    /// be closed.
    private func iconSites(in profile: ProfileID) -> Set<String> {
        let rows = state.nodes.values.lazy.filter { self.state.profileID(of: $0.container) == profile && $0.kind != .folder }
            .flatMap { [$0.url, $0.homeURL] }
        let visited = (store.siteVisits[profile] ?? [:]).keys.lazy.map { URL(string: $0) }
        return Set(rows.compactMap(FavoriteIcons.site)).union(visited.compactMap(FavoriteIcons.site))
    }

    /// Keeps the shown page's icon for the site whose address opened it too, when that address redirected to another
    /// site: the launcher suggests gmail.com, whose page is at mail.google.com. Only a site's own address counts,
    /// since that is what the launcher opens: a link that passes through a redirecting path says nothing about
    /// its site.
    private func keepIconForRedirectingSite(of tab: BrowserTab) {
        let profile = tab.context.profile.id
        guard let asked = tab.redirectedFrom, asked.path().isEmpty || asked.path() == "/", asked.query() == nil,
              let page = tab.committedURL, let site = FavoriteIcons.site(asked), site != FavoriteIcons.site(page),
              iconSites(in: profile).contains(site), tab.context.favoriteIcons.storeLanding(page, for: site) else { return }
        for window in windows where window.profileID == profile { window.sidebar.favoriteIconArrived(origin: site) }
    }

    /// Icon looks started and not yet ended, so a check can wait for them before reading the sidebar.
    var iconLooksUnderWay: Int { iconUpkeep.looksUnderWay }
    /// Every icon look ever started, so a check can tell whether one began while it was capturing.
    var iconLooksStarted: Int { iconUpkeep.looksStarted }

    /// Only a committed main document can ask for artwork, and its read waits until its head is parsed.
    /// Painting a sidebar never starts a request; unopened rows are only fetched once at launch
    /// (`fetchMissingIcons(in:)`).
    func discoverFavoriteIcon(of tab: BrowserTab) {
        let profile = tab.context.profile.id, document = tab.committedNavigationCount
        guard let url = tab.committedURL, let origin = FavoriteIcons.origin(url), let view = tab.pageView else { return }
        func current() -> Bool {
            guard liveTabs[tab.nodeID] === tab, let node = state.nodes[tab.nodeID], state.profileID(ofNode: tab.nodeID) == profile,
                  tab.showsCommittedDocument, tab.committedNavigationCount == document,
                  FavoriteIcons.origin(tab.committedURL) == origin else { return false }
            return node.kind != .webApp || FavoriteIcons.origin(node.homeURL ?? node.url) == origin
        }
        guard current() else { return }
        keepIconForRedirectingSite(of: tab)
        guard tab.iconAttemptedForDocument != document else { return }
        let icons = tab.context.favoriteIcons, extensions = tab.context.profile.extensionStore
        // A shell read would skip the profile's request blockers, so while one may apply only the page's own
        // WebKit fetches look for the icon. Asked at each request, since a blocker can arrive mid-look.
        let shellAllowed: @Sendable @MainActor () -> Bool = { extensions?.mayBlockRequests != true }
        guard icons.image(for: url) == nil, let attempt = icons.beginDiscovery(origin: origin, limited: !shellAllowed()) else { return }
        tab.iconAttemptedForDocument = document
        iconUpkeep.looksUnderWay += 1
        iconUpkeep.looksStarted += 1
        Task { @MainActor in
            defer { iconUpkeep.looksUnderWay -= 1 }
            switch await icons.read(in: view, origin: origin, shellAllowed: shellAllowed, stillCurrent: current) {
            case .found(let image) where current():
                // Do not leave a history of transient navigations. Persist only if this origin is
                // already present in the profile's stored open/kept row; prune once nothing names it (`iconSites(in:)`).
                let node = state.nodes[tab.nodeID]
                let referenced = [node?.url, node?.homeURL].contains { FavoriteIcons.origin($0) == origin }
                icons.store(image, origin: origin, persistent: referenced)
                for window in windows where window.profileID == profile { window.sidebar.favoriteIconArrived(origin: origin) }
                // Another tab may have opened this site by a redirect while this one looked.
                for shown in liveTabs.values where shown.context.profile.id == profile && shown.showsCommittedDocument
                    && FavoriteIcons.origin(shown.committedURL) == origin { keepIconForRedirectingSite(of: shown) }
            case .missing(let limited):
                // A read a blocker refused or stopped taught nothing about that icon, so a look without
                // the blocker may try it within the miss window.
                if limited { icons.limitMiss(origin: origin, attempt: attempt) }
            case .found, .superseded:
                // A page that replaces itself right after it finishes (a search results page does) would
                // otherwise hold its own final document off for the ten-minute miss window.
                icons.abandonDiscovery(origin: origin, attempt: attempt)
                // A navigation that starts stops the look, but one stopped before it commits leaves this
                // document in place; it may look again once it is current.
                if tab.committedNavigationCount == document, tab.iconAttemptedForDocument == document { tab.iconAttemptedForDocument = nil }
                for other in liveTabs.values where other.context.profile.id == profile && FavoriteIcons.origin(other.committedURL) == origin {
                    discoverFavoriteIcon(of: other)
                }
            }
        }
    }

    /// Each profile's latest pass; the next one waits for it, so a profile never asks more than
    /// `launchIconFetches` sites at once.
    var iconFetchPasses: [ProfileID: Task<Void, Never>] { iconUpkeep.fetchPasses }
    static let launchIconFetches = 4

    /// Starts the launch pass for every profile with a runtime now and each one started later.
    func startFetchingMissingIcons() {
        iconUpkeep.fetchesMissing = true
        for context in contexts.values { fetchMissingIcons(in: context) }
    }

    /// Rows an import or the starter set just added fetch their sites' icons now rather than at the next launch.
    func fetchIconsOfAddedRows(in context: BrowserContext) {
        if iconUpkeep.fetchesMissing { fetchMissingIcons(in: context) }
    }

    /// Once per launch for each site, fetches an icon for each kept tab, web app and favorite whose site has none
    /// saved, so its row shows one before it is opened: the icons its home page's head declares, then the icon address a
    /// starter favorite names for that site (`StarterSet.Favorite.icon`), else the site's `/favicon.ico`, through the profile-free cookie-free `fetcher`, at most `launchIconFetches` sites at
    /// a time. Skipped while the profile's extensions may block requests, since these requests pass by them.
    @discardableResult
    func fetchMissingIcons(in context: BrowserContext) -> Task<Void, Never>? {
        let id = context.profile.id
        let icons = context.favoriteIcons
        // Also asked before each request, so a profile removed during the pass contacts no more of its sites.
        // It reaches the profile only through the weakly held context: WebKit cannot remove a deleted profile's
        // store while the pass keeps the context or its extension host, which holds the same store.
        let allowed: @Sendable @MainActor () -> Bool = { [weak self, weak context] in
            guard let context else { return false }
            return context.profile.extensionStore?.mayBlockRequests != true && self?.contexts[id] === context
        }
        guard allowed() else { return nil }
        var sites: [(origin: String, home: URL)] = []
        var asked = iconUpkeep.fetchedSites[id, default: []]
        let nodes = state.nodes.values.filter { $0.kind.isPage && $0.isKept && self.state.profileID(ofNode: $0.id) == id }
        for node in nodes.sorted(by: { $0.lastActiveAt > $1.lastActiveAt }) {
            let shown = node.kind == .webApp ? node.homeURL ?? node.url : node.url
            guard let origin = FavoriteIcons.origin(shown), !asked.contains(origin),
                  !icons.hasSaved(shown), let root = URL(string: origin + "/") else { continue }
            let home = [node.homeURL, shown].compactMap { $0 }.first { FavoriteIcons.origin($0) == origin } ?? root
            sites.append((origin, home))
            asked.insert(origin)
        }
        guard !sites.isEmpty else { return nil }
        iconUpkeep.fetchedSites[id] = asked
        let fetcher = icons.fetcher, previous = iconUpkeep.fetchPasses[id]
        let pass = Task { @MainActor [weak self] in
            await previous?.value
            await withTaskGroup(of: (String, CGImage?).self) { group in
                var next = sites.makeIterator()
                func add() -> Bool {
                    guard let site = next.next() else { return false }
                    group.addTask { (site.origin, await Self.launchIcon(origin: site.origin, home: site.home, fetcher: fetcher, allowed: allowed)) }
                    return true
                }
                for _ in 0..<Self.launchIconFetches where !add() { break }
                while let done = await group.next() {
                    let (origin, image) = done
                    if let image, let self, allowed(), icons.image(for: URL(string: origin)) == nil {
                        icons.store(image, origin: origin, persistent: true)
                        for window in self.windows where window.profileID == id { window.sidebar.favoriteIconArrived(origin: origin) }
                    }
                    _ = add()
                }
            }
        }
        iconUpkeep.fetchPasses[id] = pass
        return pass
    }

    private nonisolated static func launchIcon(origin: String, home: URL, fetcher: SiteIconFetcher,
                                               allowed: @escaping @Sendable @MainActor () -> Bool) async -> CGImage? {
        let named = StarterSet.favorites.first { FavoriteIcons.origin($0.url) == origin }?.icon
        var candidates: [URL] = []
        // A cookie-free request for a signed-in page often ends on a sign-in host; that page's icons are
        // not the row's, so only a page that stayed on the row's origin names them.
        if let page = await fetcher.fetchPrefix(home, limit: FavoriteIcons.headByteLimit, mayRequest: allowed),
           FavoriteIcons.origin(page.url) == origin {
            candidates = FavoriteIcons.declaredIcons(inHTML: String(decoding: page.data, as: UTF8.self), base: page.url)
        }
        if let named, !candidates.contains(named) { candidates.append(named) }
        if let fallback = URL(string: origin + "/favicon.ico"), !candidates.contains(fallback) { candidates.append(fallback) }
        for url in candidates {
            if let data = await fetcher.fetch(url, limit: FavoriteIcons.byteLimit, mayRequest: allowed),
               let image = FavoriteIcons.thumbnail(data) { return image }
        }
        return nil
    }
}
