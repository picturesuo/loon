// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CoreServices
import ImageIO
import LoonChromium
import LoonCore
import UniformTypeIdentifiers
import WebKit

/// One profile's short names for rows, worked out off the main thread. A row asks with what it shows today and
/// keeps showing that until its name arrives; names come from `DisplayName`'s string rules and, for a file with
/// a generic name, from that file's Spotlight title, PDF title or photo date. Everything lives in memory for the
/// session: nothing is saved, fetched or written to a file.
@MainActor
final class DisplayNames {
    struct PageKey: Hashable, Sendable {
        var title: String
        var url: URL?
        var siteName: String?
    }

    struct FileKey: Hashable, Sendable {
        var id: UUID
        var filename: String
        /// Whether the finished file is there to read a title or date from. Not its URL: every row drawn hashes
        /// this key.
        var present: Bool
    }

    /// Page names kept, oldest dropped first.
    static let pageLimit = 2000
    private var pages: [PageKey: DisplayName.Page] = [:]
    private var pageOrder: [PageKey] = []
    private var pendingPages: Set<PageKey> = []
    private var files: [FileKey: String] = [:]
    private var pendingFiles: Set<FileKey> = []
    /// The names sites give themselves (`og:site_name`), by host, as their pages said after loading.
    private var siteNames: [String: String] = [:]
    /// One item at a time, below anything a person is waiting on.
    private let queue = DispatchQueue(label: "app.loon.display-names", qos: .utility)
    private var arrivedPages: Set<PageKey> = []
    private var arrivedFiles: Set<FileKey> = []
    private var flushScheduled = false
    /// Off, rows keep the text they showed before short names, as timing comparisons need.
    var isEnabled = true
    /// Called on the main actor once per batch of names that arrived. Returns true when rows are left to update,
    /// which it is called again for, with no names, on a later turn of the run loop.
    var onArrival: (_ pages: Set<PageKey>, _ files: Set<FileKey>) -> Bool = { _, _ in false }

    /// How many times a page's name was worked out, and a file read for one, this session (for tests).
    private(set) var pagesNamed = 0
    private(set) var filesRead = 0
    /// The longest stretch of naming work the main thread did, from storing an arrival to redrawing its rows.
    /// Counted in the main thread's own processor time: on a busy Mac the wall clock also counts time other
    /// programs held the processor, which is no work of Loon's.
    private(set) var longestMainSlice: Duration = .zero

    private static func threadTime() -> Duration { .nanoseconds(Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))) }

    func key(title: String, url: URL?) -> PageKey {
        // Most profiles have read no site's name yet; parsing the host for every row drawn would buy nothing then.
        PageKey(title: title, url: url, siteName: siteNames.isEmpty ? nil : url.flatMap(Self.host).flatMap { siteNames[$0] })
    }

    /// The name of a page showing `title` at `url`, or nil while it is worked out; the row is told when it arrives.
    func page(title: String, url: URL?) -> DisplayName.Page? {
        guard isEnabled else { return nil }
        let key = key(title: title, url: url)
        if let page = pages[key] { return page }
        guard pendingPages.insert(key).inserted else { return nil }
        queue.async { [weak self] in
            let page = DisplayName.page(title: key.title, url: key.url, siteName: key.siteName)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.store(page, for: key) } }
        }
        return nil
    }

    /// Whether the name of a page showing `title` at `url` has arrived.
    func hasPage(title: String, url: URL?) -> Bool { pages[key(title: title, url: url)] != nil }

    private func store(_ page: DisplayName.Page, for key: PageKey) {
        let start = Self.threadTime()
        defer { note(Self.threadTime() - start) }
        pendingPages.remove(key)
        pagesNamed += 1
        if pages.updateValue(page, forKey: key) == nil { pageOrder.append(key) }
        if pageOrder.count > Self.pageLimit { pages[pageOrder.removeFirst()] = nil }
        arrivedPages.insert(key)
        scheduleFlush()
    }

    /// The name of a File Library row, or nil while it is worked out. Each file is read at most once a session.
    func file(id: UUID, filename: String, file: URL?) -> String? {
        guard isEnabled else { return nil }
        let key = FileKey(id: id, filename: filename, present: file != nil)
        if let name = files[key] { return name }
        guard pendingFiles.insert(key).inserted else { return nil }
        queue.async { [weak self] in
            let tidy = DisplayName.file(filename)
            let read = tidy.isGeneric ? file.map(Self.read) : nil
            let name = read.map { DisplayName.file(filename, spotlightTitle: $0.spotlight, documentTitle: $0.document,
                                                   photoDate: $0.photo) } ?? tidy.name
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.store(name, for: key, read: read != nil) } }
        }
        return nil
    }

    private func store(_ name: String, for key: FileKey, read: Bool) {
        let start = Self.threadTime()
        defer { note(Self.threadTime() - start) }
        pendingFiles.remove(key)
        if read { filesRead += 1 }
        files[key] = name
        arrivedFiles.insert(key)
        scheduleFlush()
    }

    /// Remembers the name a page gave its site. Rows of that site ask again with it the next time they draw.
    /// A page that names no site keeps the name another page of the host gave, so rows are not named twice.
    func noteSiteName(_ name: String?, for url: URL?) -> Bool {
        guard let host = url.flatMap(Self.host) else { return false }
        let trimmed = name?.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(80)
        guard let value = trimmed.flatMap({ $0.isEmpty ? nil : String($0) }), siteNames[host] != value else { return false }
        siteNames[host] = value
        return true
    }

    /// Arrivals of one turn of the run loop redraw their rows once.
    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let start = Self.threadTime()
                self.flushScheduled = false
                let (pages, files) = (self.arrivedPages, self.arrivedFiles)
                self.arrivedPages = []
                self.arrivedFiles = []
                let more = self.onArrival(pages, files)
                self.note(Self.threadTime() - start)
                if more { self.scheduleFlush() }
            }
        }
    }

    private func note(_ slice: Duration) {
        if slice > longestMainSlice { longestMainSlice = slice }
    }

    nonisolated static func host(_ url: URL) -> String? { url.host(percentEncoded: false)?.lowercased() }

    /// What a file says about itself, cheapest first, stopping at the first answer: Spotlight's title, then a
    /// PDF's own title, then when a photo was taken. Reads headers only, never a picture's pixels.
    nonisolated static func read(_ file: URL) -> (spotlight: String?, document: String?, photo: Date?) {
        // Through LCSpotlight's limit: a Spotlight that has stopped answering never returns from a call, and this
        // runs on the one queue that names every row.
        let spotlight = LCSpotlight.shared.ask {
            guard let item = MDItemCreateWithURL(nil, file as CFURL) else { return nil }
            return MDItemCopyAttribute(item, kMDItemTitle) as? String
        } as? String
        // Spotlight answers a file's own name when it knows no title; that says nothing, so look further.
        if let title = spotlight, !title.isEmpty, !DisplayName.file(title).isGeneric {
            return (title, nil, nil)
        }
        let type = UTType(filenameExtension: file.pathExtension)
        if type?.conforms(to: .pdf) == true {
            var title: String?
            if let document = CGPDFDocument(file as CFURL), let info = document.info {
                var value: CGPDFStringRef?
                if CGPDFDictionaryGetString(info, "Title", &value), let value,
                   let text = CGPDFStringCopyTextString(value) as String? { title = text }
            }
            return (nil, title, nil)
        }
        if type?.conforms(to: .image) == true,
           let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
               as? [CFString: Any] {
            let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
            let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            let stamp = (exif?[kCGImagePropertyExifDateTimeOriginal] ?? tiff?[kCGImagePropertyTIFFDateTime]) as? String
            return (nil, nil, stamp.flatMap(photoDate))
        }
        return (nil, nil, nil)
    }

    /// An Exif date ("2026:12:01 15:12:00"), which records the camera's local time without a zone, read as this
    /// Mac's local time.
    nonisolated static func photoDate(_ stamp: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: stamp)
    }

    /// Reads the name a page gives its site from its `og:site_name`, after it loaded.
    static func readSiteName(in view: any PageView) async -> String? {
        let script = """
        const meta = document.head?.querySelector('meta[property="og:site_name"]');
        const value = meta?.getAttribute('content') ?? '';
        return value.length <= 200 ? value : '';
        """
        return try? await view.runScript(script, arguments: [:]) as? String
    }
}
