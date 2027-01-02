// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What a profile remembers about one website it visited, so typing the site's start completes it.
/// The site is an HTTP(S) origin (`PageZoom.site(of:)`): scheme, host and any non-default port, never
/// a path, query, fragment or user name, so the memory records which sites were visited, not which pages.
public struct SiteVisit: Hashable, Sendable {
    public var site: String
    /// Committed top-level pages of the site.
    public var visitCount: Int
    /// Of those, the ones opened from text typed in the address field or the launcher.
    public var typedCount: Int
    public var lastVisit: Date

    public init(site: String, visitCount: Int, typedCount: Int, lastVisit: Date) {
        self.site = site
        self.visitCount = visitCount
        self.typedCount = typedCount
        self.lastVisit = lastVisit
    }

    /// The site's home page: its origin with the path `/`.
    public var homeURL: URL { URL(string: site + "/")! }

    /// The site as a person types it: without the scheme.
    public var address: String {
        guard let range = site.range(of: "://") else { return site }
        return String(site[range.upperBound...])
    }
}

/// A visited site that what was typed is the start of.
public struct SiteCompletion: Hashable, Sendable {
    /// What was typed, exactly as typed.
    public var typed: String
    /// The text the field shows: `typed` followed by `suffix`.
    public var text: String
    /// The added part, shown selected after the typed text; empty when the whole address was typed.
    public var suffix: String
    public var site: SiteVisit
    /// The site's often visited page the completion opens instead of its home page (`OftenPages.completion`); its
    /// address after the site ends `text`.
    public var page: OftenPage?

    public var homeURL: URL { site.homeURL }
    /// What the completion opens: its often page, else the site's home page.
    public var url: URL { page?.url ?? homeURL }
}

public enum SiteMemory {
    /// The most sites one profile remembers; recording one more forgets the least recently visited.
    public static let capacity = 500

    /// The site a committed page belongs to, or nil when it is not an HTTP(S) page with a host.
    public static func site(of url: URL?) -> String? { PageZoom.site(of: url) }

    /// The visited site `typed` names or is the start of, compared without regard to case. A site is matched
    /// by its address without the scheme (`localhost:8080`, `www.youtube.com`) and, unless the typed text
    /// itself starts with `www.`, by that address without its `www.` (`youtube.com`), which is the form shown.
    ///
    /// Text that already reads as a whole address of its own completes nothing, so it opens as the address
    /// field resolves it (`https://` for a public host) and never as a remembered origin or a longer host:
    /// its last dotted label has two letters or more or is an IDNA `xn--` label, a leading `www.` counting as
    /// a label too, it ends in a port, or it is a whole IPv4 or bracketed IPv6 address (`example.co`,
    /// `www.you`, `localhost:80`, `127.0.0.1`). Text with blanks, a scheme, a path or nothing at all completes
    /// nothing either.
    ///
    /// Otherwise what was typed decides before how often a site was visited, so a popular site never replaces
    /// the one asked for. A bare word (no `.` or `:`) means its `.com` site first when one is remembered, so
    /// `youtube` gives youtube.com or www.youtube.com over any other remembered host, a one-label
    /// `https://youtube/` included. Then: a site whose address is exactly what was typed (`https://docs/` for
    /// `docs` when no docs.com is remembered); else one whose shown form is (`https://www.docs/` for `docs`);
    /// else a site whose name (its form after any `www.`, up to the first `.` or `:`) is exactly what was
    /// typed, the name with one other label after it before the name with more, so `youtube` gives
    /// youtube.test over youtube.co.uk or youtube.example.org; else a site the text is the start of.
    ///
    /// Text that names a local host the address field opens on this Mac (`localhost`, `dev.localhost`)
    /// completes only to that same stored host, with a port (`localhost:8080`), never to a public host it
    /// starts or to a `www.` alias of it.
    /// The shown form always starts with what was typed. Within a tier the site visited most often wins
    /// (typed visits counting twice), then the most recent, the shortest and the first alphabetically.
    public static func completion(for typed: String, among visits: some Collection<SiteVisit>) -> SiteCompletion? {
        guard !typed.isEmpty, !typed.contains(where: { $0.isWhitespace || "/?#@".contains($0) }),
              !typed.contains("://") else { return nil }
        let wanted = typed.lowercased()
        guard !readsAsWholeAddress(wanted) else { return nil }
        let typesWWW = wanted.hasPrefix("www.")
        let wantedName = String(withoutWWW(wanted))
        let localHost = wantedName == "localhost" || wantedName.hasSuffix(".localhost")
        let dotCom = wanted.contains(where: { $0 == "." || $0 == ":" }) || localHost ? nil : wanted + ".com"
        var best: (visit: SiteVisit, form: String, tier: Int)?
        for visit in visits {
            let address = visit.address.lowercased()
            let form = !typesWWW && address.hasPrefix("www.") ? String(address.dropFirst(4)) : address
            // The field shows what was typed followed by the rest of the form, so the form must start with it.
            guard form.hasPrefix(wanted) else { continue }
            // The stored host, not the shown form, so a `www.` alias never stands in for the host typed.
            guard !localHost || address == wanted || address.hasPrefix(wanted + ":") else { continue }
            let tier: Int
            if let dotCom, withoutWWW(form).prefix(while: { $0 != ":" }) == dotCom { tier = -1 }
            else if address == wanted { tier = 0 }
            else if form == wanted { tier = 1 }
            else if name(of: form) == wantedName { tier = withoutWWW(form).filter { $0 == "." }.count <= 1 ? 2 : 3 }
            else { tier = 4 }
            if let current = best,
               tier > current.tier || (tier == current.tier && !ranks(visit, form, before: current.visit, current.form)) {
                continue
            }
            best = (visit, form, tier)
        }
        guard let best else { return nil }
        let suffix = String(best.form.dropFirst(wanted.count))
        return SiteCompletion(typed: typed, text: typed + suffix, suffix: suffix, site: best.visit)
    }

    /// The part of a form before its first `.` or `:` after any `www.`: `youtube` for `youtube.com` and
    /// `www.youtube.com` alike.
    private static func name(of form: String) -> String {
        withoutWWW(form).prefix { $0 != "." && $0 != ":" }.lowercased()
    }

    private static func withoutWWW(_ text: String) -> Substring {
        text.hasPrefix("www.") ? text.dropFirst(4) : Substring(text)
    }

    /// Whether lowercased typed text is already a complete address: `example.co`, `localhost:80`. A leading
    /// `www.` counts as a label like any other, as the address field reads it, so `www.you` and
    /// `www.localhost` open as typed while `www.y` still completes.
    private static func readsAsWholeAddress(_ typed: String) -> Bool {
        let text = Substring(typed)
        // An IPv4 address with all four parts, or a bracketed IPv6 one.
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) { return true }
        if text.hasPrefix("["), text.hasSuffix("]") { return true }
        if let colon = text.lastIndex(of: ":"), text.index(after: colon) < text.endIndex,
           text[text.index(after: colon)...].allSatisfy(\.isNumber) { return true }
        guard let dot = text.lastIndex(of: ".") else { return false }
        let label = text[text.index(after: dot)...]
        return label.hasPrefix("xn--") || (label.count >= 2 && label.allSatisfy(\.isLetter))
    }

    private static func ranks(_ a: SiteVisit, _ aForm: String, before b: SiteVisit, _ bForm: String) -> Bool {
        let aScore = saturatingSum(a.visitCount, a.typedCount), bScore = saturatingSum(b.visitCount, b.typedCount)
        if aScore != bScore { return aScore > bScore }
        if a.lastVisit != b.lastVisit { return a.lastVisit > b.lastVisit }
        if aForm.count != bForm.count { return aForm.count < bForm.count }
        return a.site < b.site
    }

    /// Counts read from the library may be as large as `Int.max`; their sum stops there.
    static func saturatingSum(_ a: Int, _ b: Int) -> Int {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : sum
    }

    /// The sites `capacity` leaves over, least recently visited first: those to forget.
    static func overflow(of visits: some Collection<SiteVisit>) -> [SiteVisit] {
        guard visits.count > capacity else { return [] }
        let order = visits.sorted { a, b in
            if a.lastVisit != b.lastVisit { return a.lastVisit < b.lastVisit }
            if a.visitCount != b.visitCount { return a.visitCount < b.visitCount }
            return a.site < b.site
        }
        return Array(order.prefix(visits.count - capacity))
    }
}
