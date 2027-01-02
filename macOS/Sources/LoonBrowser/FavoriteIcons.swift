// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CryptoKit
import ImageIO
import LoonCore
import WebKit

/// Site artwork belongs to one profile and HTTPS origin, never a tab or a URL path.
/// Looking up a tile only reads a small local thumbnail. Network work follows visits, plus one pass at
/// launch for kept rows with none (`BrowserApplication.fetchMissingIcons(in:)`).
@MainActor
final class FavoriteIcons {
    let directory: URL
    /// False for a private window's icons, which stay in memory however they are stored.
    let writes: Bool
    /// Sites per profile, on disk and in memory alike.
    static let limit = 1_000
    /// Fetches icons a page names on other hosts, and the launch pass's home pages and icons.
    var fetcher = SiteIconFetcher.shared
    private struct Entry {
        var image: NSImage?
        var attempted: ContinuousClock.Instant?
        /// The last miss skipped another host's icon for the profile's request blockers.
        var limited = false
    }
    private var entries: [String: Entry] = [:]
    private var recent: [String] = []
    private var memoryOnly: [String] = []
    /// Only hashed, application-owned PNG names, including those left by earlier versions, oldest first. Listed
    /// when first needed (to store or to prune, never to read an icon), so a launch lists the folder after its
    /// first window.
    private var disk: [String] {
        get {
            if let listed { return listed }
            listed = Self.savedNames(in: directory)
            trimDisk()
            return listed!
        }
        set { listed = newValue }
    }
    private var listed: [String]?
    var hasArtwork: Bool { !disk.isEmpty || !memoryOnly.isEmpty }

    init(directory: URL, writes: Bool = true) {
        self.directory = directory
        self.writes = writes
    }

    private static func savedNames(in directory: URL) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.lastPathComponent.range(of: #"^[0-9a-f]{64}\.png$"#, options: .regularExpression) != nil }
            .map { ($0.lastPathComponent, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    private func remember(_ entry: Entry, for origin: String) {
        recent.removeAll { $0 == origin }; recent.append(origin)
        entries[origin] = entry
        if recent.count > Self.limit {
            let expired = recent.removeFirst()
            entries[expired] = nil
            memoryOnly.removeAll { $0 == expired }
        }
    }

    /// A single bounded, profile-local ten-minute retry window follows a miss across documents.
    /// Returns the attempt, which only `abandonDiscovery` of that same attempt can take back; nil while
    /// the window is closed. A miss that skipped another host's icon keeps it closed only to looks
    /// that would skip it too (`limited`).
    func beginDiscovery(origin: String, limited: Bool = false, now: ContinuousClock.Instant = .now) -> ContinuousClock.Instant? {
        var entry = entries[origin] ?? Entry()
        guard entry.image == nil,
              entry.attempted.map({ $0.duration(to: now) >= .seconds(600) || (entry.limited && !limited) }) ?? true else { return nil }
        entry.attempted = now
        entry.limited = false
        remember(entry, for: origin)
        return now
    }

    /// The miss of `attempt` skipped another host's icon for the profile's request blockers.
    func limitMiss(origin: String, attempt: ContinuousClock.Instant) {
        guard var entry = entries[origin], entry.image == nil, entry.attempted == attempt else { return }
        entry.limited = true
        entries[origin] = entry
    }

    /// A look that ended because its document went away taught nothing about the site, so it is not a miss.
    /// A later attempt (after the entry was evicted, say) keeps its own window.
    func abandonDiscovery(origin: String, attempt: ContinuousClock.Instant) {
        guard var entry = entries[origin], entry.image == nil, entry.attempted == attempt else { return }
        entry.attempted = nil
        entries[origin] = entry
    }

    private func trimDisk() {
        // One artwork budget, including transient origins that were never written to disk.
        while disk.count + memoryOnly.count > Self.limit {
            if !memoryOnly.isEmpty { entries[memoryOnly.removeFirst()] = nil } else { removeDisk(disk[0]) }
        }
    }
    private func removeDisk(_ name: String) {
        try? FileManager.default.removeItem(at: directory.appending(path: name))
        disk.removeAll { $0 == name }
        for origin in entries.keys where entries[origin]?.image != nil && file(origin).lastPathComponent == name {
            entries[origin] = nil
        }
    }
    /// Keeps the artwork of `sites`, their own and what their addresses open, and deletes the rest.
    func retainArtwork(for sites: Set<String>) {
        let keys = sites.union(sites.map(Self.landingKey))
        // By key, so clearing hundreds of sites at once does not hash every entry again for each file.
        for (key, entry) in entries where entry.image != nil && !keys.contains(key) { entries[key] = nil }
        memoryOnly.removeAll { !keys.contains($0) }
        guard !disk.isEmpty else { return }
        let names = Set(keys.map(Self.fileName))
        for name in disk where !names.contains(name) { try? FileManager.default.removeItem(at: directory.appending(path: name)) }
        disk.removeAll { !names.contains($0) }
    }

    nonisolated static func origin(_ url: URL?) -> String? {
        guard let url, !url.hasUserInfo, let origin = SiteOrigin(url: url), origin.scheme == "https" else { return nil }
        var components = URLComponents()
        components.scheme = origin.scheme; components.host = origin.host; components.port = origin.port
        return components.string
    }

    /// The site `url`'s artwork is kept under: its origin, or an HTTP site's, which has no artwork of its own but
    /// may open an HTTPS page that does.
    nonisolated static func site(_ url: URL?) -> String? {
        guard let url, !url.hasUserInfo else { return nil }
        return origin(url) ?? SiteMemory.site(of: url)
    }

    /// Where the artwork of the page `site`'s address opens is kept. Apart from the site's own, so a sign-in page
    /// a site sends someone to for a while never replaces that site's icon. No origin holds a space.
    private nonisolated static func landingKey(_ site: String) -> String { "opens " + site }

    /// Hashed for up to 500 remembered sites each time files are pruned, so it formats no string per byte.
    private nonisolated static func fileName(_ key: String) -> String {
        let digits = Array("0123456789abcdef".utf8)
        let hex = SHA256.hash(data: Data(key.utf8)).flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }
        return String(decoding: hex, as: UTF8.self) + ".png"
    }

    private func file(_ key: String) -> URL { directory.appending(path: Self.fileName(key)) }

    /// Origins whose saved icon a page on `origin` may show until it has its own: the same host with or
    /// without `www.`, then each parent host down to two labels, each with and without `www.`, on the same
    /// port. A sign-in page on accounts.example.com so shows example.com's icon. Sibling hosts lend
    /// nothing: telling which hosts share an owner needs the public suffix list, which Loon does not carry.
    static func lenders(of origin: String) -> [String] {
        guard let components = URLComponents(string: origin), let host = components.host, !host.isEmpty,
              !host.contains(":"), host.contains(where: \.isLetter) else { return [] }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let labels = bare.split(separator: ".", omittingEmptySubsequences: false)
        var hosts = [host == bare ? "www." + bare : bare]
        if labels.count > 2 {
            for start in 1...(labels.count - 2) {
                let parent = labels[start...].joined(separator: ".")
                hosts += [parent, "www." + parent]
            }
        }
        return hosts.map { name in
            var lender = components
            lender.host = name
            return lender.string ?? ""
        }.filter { !$0.isEmpty && $0 != origin }
    }

    /// Whether a row showing `url` draws the icon saved for `origin`, its own or a lender's.
    static func shows(_ origin: String, for url: URL?) -> Bool {
        guard let own = Self.origin(url) else { return false }
        return own == origin || lenders(of: own).contains(origin)
    }

    /// The icon a row or tile shows for `url`: its own origin's, else that of the page its site's address last
    /// opened (`storeLanding`), else the first lender's (`lenders`).
    /// Nil leaves the site's letter. The sidebar, the Library, the History window and the recent tabs switcher draw
    /// one too dark to see on `SiteIconPlate`'s plate.
    func artwork(for url: URL?) -> NSImage? {
        if let own = image(for: url) { return own }
        if let site = Self.site(url), let landing = image(forKey: Self.landingKey(site)) { return landing }
        guard let origin = Self.origin(url) else { return nil }
        for lender in Self.lenders(of: origin) {
            if let image = image(forKey: lender) { return image }
        }
        return nil
    }

    /// The icon saved for `url`'s own origin only.
    func image(for url: URL?) -> NSImage? {
        Self.origin(url).flatMap(image(forKey:))
    }

    /// Whether an icon is saved for `url`'s own origin, without reading it: the launch pass asks this of every kept
    /// row's site before the first page is made, where reading and decoding each file took 341 ms for 1,000 sites.
    func hasSaved(_ url: URL?) -> Bool {
        guard let key = Self.origin(url) else { return false }
        if let entry = entries[key] { return entry.image != nil }
        return FileManager.default.fileExists(atPath: file(key).path(percentEncoded: false))
    }

    /// How many saved icon files this cache has read.
    private(set) var filesRead = 0

    private func image(forKey key: String) -> NSImage? {
        if let entry = entries[key] { return entry.image }
        let path = file(key)
        var image: NSImage?
        if let size = try? path.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.byteLimit {
            filesRead += 1
            if let bytes = try? Data(contentsOf: path), let thumb = Self.thumbnail(bytes) {
                image = NSImage(cgImage: thumb, size: NSSize(width: thumb.width, height: thumb.height))
            }
        }
        remember(Entry(image: image), for: key)
        return image
    }

    func store(_ thumb: CGImage, origin: String, persistent: Bool) {
        store(NSImage(cgImage: thumb, size: NSSize(width: thumb.width, height: thumb.height)), thumb, key: origin, persistent: persistent)
    }

    /// Keeps the icon saved for `page` for `site` too, whose address opened it (gmail.com opens mail.google.com).
    /// Whether that changed what is kept.
    func storeLanding(_ page: URL, for site: String) -> Bool {
        let key = Self.landingKey(site)
        guard let image = image(for: page), entries[key]?.image !== image,
              let thumb = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
        store(image, thumb, key: key, persistent: true)
        return true
    }

    private func store(_ image: NSImage, _ thumb: CGImage, key: String, persistent: Bool) {
        remember(Entry(image: image), for: key)
        if !persistent || !writes {
            if !memoryOnly.contains(key), !disk.contains(Self.fileName(key)) { memoryOnly.append(key) }
            trimDisk()
            return
        }
        guard let data = NSBitmapImageRep(cgImage: thumb).representation(using: .png, properties: [:]) else { return }
        let url = file(key)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            memoryOnly.removeAll { $0 == key }
            disk.removeAll { $0 == url.lastPathComponent }; disk.append(url.lastPathComponent)
            trimDisk()
        } catch { /* Still usable in this profile's memory. */ }
    }

    nonisolated static let byteLimit = 128 * 1024
    nonisolated static func thumbnail(_ data: Data) -> CGImage? {
        guard !data.isEmpty, data.count <= byteLimit, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              ["public.png", "public.jpeg", "com.microsoft.ico", "com.compuserve.gif", "org.webmproject.webp"].contains(type),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              (1...1024).contains(w), (1...1024).contains(h), CGImageSourceGetStatus(source) == .statusComplete else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: 64] as CFDictionary)
    }

    /// How much of a home page the launch pass reads for its head's icon declarations.
    nonisolated static let headByteLimit = 256 * 1024

    /// How many of a head's icon links one look reads. Only icon links count: a head may put any number of
    /// other links first (chatgpt.com names 67 alternate-language pages before its icons).
    nonisolated static let iconLinkLimit = 64

    /// The icons a page's head declares, as the in-page read picks them (`read`): raster `icon` links and
    /// PNG touch icons, HTTPS without a name or password, among its first `iconLinkLimit` icon links, first
    /// two kept. For the launch pass, which reads the home page's first bytes without running it.
    nonisolated static func declaredIcons(inHTML html: String, base: URL) -> [URL] {
        let head = html.range(of: "<body", options: .caseInsensitive).map { String(html[..<$0.lowerBound]) } ?? html
        let attribute = /([A-Za-z-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))/
        var icons: [URL] = [], iconLinks = 0
        for link in head.matches(of: /(?i)<link\b[^>]*>/) {
            var values: [String: String] = [:]
            for match in link.output.matches(of: attribute) {
                let value = match.output.2 ?? match.output.3 ?? match.output.4 ?? ""
                values[match.output.1.lowercased()] = String(value).replacingOccurrences(of: "&amp;", with: "&")
            }
            let rel = Set((values["rel"] ?? "").lowercased().split(whereSeparator: \.isWhitespace)), type = (values["type"] ?? "").lowercased()
            guard rel.contains("icon") || rel.contains("apple-touch-icon") else { continue }
            iconLinks += 1
            if iconLinks > iconLinkLimit { break }
            guard !type.contains("svg"), rel.contains("icon") || type.isEmpty || type == "image/png",
                  let href = values["href"], !href.isEmpty, href.count <= 4096,
                  let url = URL(string: href.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: base)?.absoluteURL,
                  url.scheme?.lowercased() == "https", !url.hasUserInfo, !icons.contains(url) else { continue }
            icons.append(url)
            if icons.count == 2 { break }
        }
        return icons
    }

    /// What one look for a document's icon came to.
    enum Discovery {
        case found(CGImage)
        /// Every candidate was tried while the document stayed current; `limited` when a read of one on
        /// another host was skipped or stopped because the profile's request blockers could not see it.
        case missing(limited: Bool)
        /// The document went away first (closed, reloaded or replaced), so nothing was learned.
        case superseded
    }

    /// A shell read under way, with the question of whether the document that named its icon is current.
    private final class ShellRead {
        let task: Task<Data?, Never>
        let stillCurrent: @MainActor () -> Bool
        var stale = false
        init(task: Task<Data?, Never>, stillCurrent: @escaping @MainActor () -> Bool) { self.task = task; self.stillCurrent = stillCurrent }
    }

    /// Shell reads under way, so a profile that starts blocking requests, or a page that goes away, can stop them.
    private var shellReads: [Int: ShellRead] = [:]
    private var nextShellRead = 0
    /// Scripts a look waits for in its page, each with the question of whether its document is current and a way to stop
    /// waiting. WebKit answers for a document that went away only once it clears that document's memory, or not at all.
    private var pageReads: [Int: (stillCurrent: @MainActor () -> Bool, stop: @MainActor () -> Void)] = [:]
    private var nextPageRead = 0
    /// How many times this profile has started blocking requests; a read that spans one was cut by it.
    private(set) var blockingStarts = 0

    func stopShellReads() {
        blockingStarts += 1
        for read in shellReads.values { read.task.cancel() }
    }

    /// Stops each read whose document is no longer current. Its page calls this on every change, so a shell
    /// read the fetcher already handed to URLSession is cancelled rather than relying on the next ask alone, and
    /// the document that took the place of another does not wait for that one's answer.
    func stopStaleReads() {
        for read in shellReads.values where !read.stale && !read.stillCurrent() {
            read.stale = true
            read.task.cancel()
        }
        for read in pageReads.values where !read.stillCurrent() { read.stop() }
    }

    /// What `script` returns in the page, nil when it fails; `stale` when its document went away first.
    private func pageRead<Value: Sendable>(_ script: String, arguments: [String: Any], in view: any PageView,
                                           stillCurrent: @escaping @MainActor () -> Bool) async -> (value: Value?, stale: Bool) {
        let id = nextPageRead
        nextPageRead += 1
        return await withCheckedContinuation { continuation in
            @MainActor func end(_ value: Value?, stale: Bool) {
                guard pageReads.removeValue(forKey: id) != nil else { return }
                continuation.resume(returning: (value, stale))
            }
            pageReads[id] = (stillCurrent, { end(nil, stale: true) })
            Task { end(try? await view.runScript(script, arguments: arguments) as? Value, stale: false) }
        }
    }

    /// The body, or nil; `stale` when the read was stopped because its document went away.
    private func shellRead(_ url: URL, stillCurrent: @escaping @MainActor () -> Bool,
                           mayRequest: @escaping @Sendable @MainActor () -> Bool) async -> (data: Data?, stale: Bool) {
        let id = nextShellRead, fetcher = self.fetcher
        nextShellRead += 1
        // Cancelling the task cancels its URLSession request.
        let read = ShellRead(task: Task { await fetcher.fetch(url, limit: Self.byteLimit, mayRequest: mayRequest) },
                             stillCurrent: stillCurrent)
        shellReads[id] = read
        defer { shellReads[id] = nil }
        let data = await read.task.value
        return (data, read.stale)
    }

    /// Whether a shell read was refused or stopped for the profile's request blockers during one look, how
    /// many requests its asks allowed, and whether one was refused or stopped because the document went away.
    /// The last stays set: a provisional navigation that is then cancelled makes the document current again,
    /// and a read skipped meanwhile taught nothing, so the look ends superseded rather than as a miss.
    @MainActor private final class PolicyCut { var happened = false; var allowed = 0; var superseded = false }

    /// The page's icon declarations on any HTTPS host are read in order, at most two of them, from the
    /// head's first `iconLinkLimit` icon links wherever they sit among its other links. One on its
    /// own origin is fetched inside the page, under its WebKit origin and network policy; one on another
    /// host is fetched by the shell's cookie-free `fetcher` while `shellAllowed` and `stillCurrent`, asked
    /// before each request and redirect; one refused before its GET, or on a port pages may not use, sends nothing and takes no place. `/favicon.ico` on the page's origin
    /// comes last. An own-origin icon that answers with a redirect (Google's sign-in page sends `/favicon.ico` on to
    /// www.google.com) is not followed inside the page; the shell reads it as it reads another host's icon, under the same
    /// asks. Never ambient credentials, a referrer, an SVG renderer or an icon aggregator.
    func read(in view: any PageView, origin: String, shellAllowed: @escaping @Sendable @MainActor () -> Bool,
              stillCurrent: @escaping @Sendable @MainActor () -> Bool) async -> Discovery {
        // A look starts at commit. The declarations are in the head, so it reads them once the parser has
        // made the body, or at DOMContentLoaded, rather than waiting for slow images to finish the page.
        let declaration = """
        if (location.origin !== origin) return [];
        if (!document.body && document.readyState === 'loading') {
          await new Promise(done => {
            const end = () => { watch.disconnect(); done(); };
            const watch = new MutationObserver(() => { if (document.body) end(); });
            watch.observe(document, {childList: true, subtree: true});
            document.addEventListener('DOMContentLoaded', end, {once: true});
          });
          if (location.origin !== origin) return [];
        }
        const icons = [], links = document.head?.querySelectorAll('link[rel~="icon" i], link[rel~="apple-touch-icon" i]');
        for (let i = 0; links && i < Math.min(limit, links.length); i++) {
          const link = links[i];
          const rel = link.rel.toLowerCase().split(/\\s+/), type = link.type.toLowerCase();
          if (type.includes('svg') || !(rel.includes('icon') || (rel.includes('apple-touch-icon') && (!type || type === 'image/png')))) continue;
          try {
            if (!link.getAttribute('href') || link.href.length > 4096) continue;
            const u = new URL(link.href);
            if (u.protocol === 'https:' && !u.username && !u.password && !icons.includes(u.href)) icons.push(u.href);
          } catch {}
        }
        return icons;
        """
        let cut = PolicyCut()
        // A document that went away sends nothing more, and its look ends superseded rather than limited.
        let ask: @Sendable @MainActor () -> Bool = {
            guard stillCurrent() else { cut.superseded = true; return false }
            if shellAllowed() { cut.allowed += 1; return true }
            cut.happened = true
            return false
        }
        guard stillCurrent() else { return .superseded }
        let (urls, left): ([String]?, Bool) = await pageRead(declaration, arguments: ["origin": origin, "limit": Self.iconLinkLimit],
                                                             in: view, stillCurrent: stillCurrent)
        guard let urls else { return stillCurrent() && !left ? .missing(limited: false) : .superseded }
        let fallback = origin + "/favicon.ico"
        var tried: [String] = []
        for (href, declared) in urls.map({ ($0, true) }) + [(fallback, false)] {
            guard stillCurrent(), !cut.superseded else { return .superseded }
            if declared ? tried.count == 2 : tried.contains(fallback) { continue }
            if let url = URL(string: href), Self.origin(url) != origin {
                guard SiteIconFetcher.allows(url) else { continue }
                let starts = blockingStarts, allowed = cut.allowed
                let (data, stale) = await shellRead(url, stillCurrent: stillCurrent, mayRequest: ask)
                if stale { cut.superseded = true }
                guard !cut.superseded else { return .superseded }
                // The fetcher asks before its GET; a declaration counts only once that ask let it go out.
                let sent = cut.allowed > allowed
                if sent { tried.append(href) }
                if sent, blockingStarts != starts { cut.happened = true; continue }
                if let data, ask(), let image = Self.thumbnail(data) {
                    return stillCurrent() ? .found(image) : .superseded
                }
                continue
            }
            tried.append(href)
            let get = """
            const u = new URL(href);
            if (location.origin !== origin || u.origin !== origin || u.protocol !== 'https:' || u.username || u.password) return '';
            const abort = new AbortController(), timer = setTimeout(() => abort.abort(), 2500);
            try {
              const r = await fetch(u, {mode:'same-origin', credentials:'omit', referrerPolicy:'no-referrer', redirect:'manual', signal:abort.signal});
              if (r.type === 'opaqueredirect') return 'redirect';
              if (!r.ok || !r.body || r.redirected || (r.url && new URL(r.url).origin !== origin) || +r.headers.get('content-length') > limit) return '';
              const reader = r.body.getReader(); let bytes = '', size = 0;
              for (;;) {
                const {value, done} = await reader.read(); if (done) break;
                size += value.length; if (size > limit) return '';
                for (let i=0; i<value.length; i+=8192) bytes += String.fromCharCode(...value.subarray(i,i+8192));
              }
              return btoa(bytes);
            } catch { return ''; } finally { clearTimeout(timer); abort.abort(); }
            """
            let (encoded, left): (String?, Bool) = await pageRead(get, arguments: ["href": href, "origin": origin, "limit": Self.byteLimit],
                                                                  in: view, stillCurrent: stillCurrent)
            guard !left else { return .superseded }
            if encoded == "redirect", let url = URL(string: href) {
                let starts = blockingStarts, allowed = cut.allowed
                let (data, stale) = await shellRead(url, stillCurrent: stillCurrent, mayRequest: ask)
                if stale { cut.superseded = true }
                guard !cut.superseded else { return .superseded }
                if cut.allowed > allowed, blockingStarts != starts { cut.happened = true; continue }
                if let data, ask(), let image = Self.thumbnail(data) {
                    return stillCurrent() ? .found(image) : .superseded
                }
            } else if let encoded, let data = Data(base64Encoded: encoded), let image = Self.thumbnail(data) {
                return stillCurrent() ? .found(image) : .superseded
            }
        }
        return stillCurrent() && !cut.superseded ? .missing(limited: cut.happened) : .superseded
    }
}
