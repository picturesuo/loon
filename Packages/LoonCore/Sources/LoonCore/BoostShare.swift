// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Compression
import Foundation

extension Boost {
    /// The fonts a Boost offers, in the editor's grid order: five sans-serif, five serif, then five with character.
    /// Each ships with macOS, so the page shows the font the tile showed. Only these names and `genericFonts` reach
    /// the CSS a look makes.
    public static let fonts = ["Helvetica Neue", "Arial", "Avenir Next", "Verdana", "Gill Sans",
                               "Georgia", "Charter", "Palatino", "Baskerville", "Didot",
                               "Futura", "Rockwell", "Optima", "American Typewriter", "Menlo"]
    /// The fonts a shared Boost carries: generic families, which name no font a page can declare. A page's
    /// `@font-face` can take any family name, Loon's fonts' included, and the page then fetches that face wherever
    /// the name is used, perhaps by a rule on a typed value; a generic family always means the Mac's own font.
    public static let genericFonts = ["serif", "sans-serif", "monospace", "ui-serif", "ui-sans-serif",
                                      "ui-monospace", "ui-rounded", "system-ui"]

    /// The generic family a shared copy of `font`, one of `fonts`, carries in its place.
    public static func genericFont(for font: String) -> String {
        switch font {
        case "Georgia", "Charter", "Palatino", "Baskerville", "Didot", "Rockwell", "American Typewriter": "serif"
        case "Menlo": "monospace"
        default: genericFonts.contains(font) ? font : "sans-serif"
        }
    }
    public static let sizes = [12, 14, 16, 18, 20, 24, 28, 32]
    public static let cases = ["uppercase", "lowercase", "capitalize"]
    /// The text sizes a Boost's CSS accepts, in pixels; the editor offers `sizes` within it.
    public static let sizeRange = 6.0...96.0
}

/// A Boost as it travels between people: a `.loonboost` file, or a `loon://boost#…` link that carries the same
/// bytes after its `#`, deflated (raw DEFLATE, RFC 1951) and base64url, so no server ever sees it.
///
/// The format is a promise. Version 1 is read the same way for as long as Loon reads Boosts; a change to what a
/// field means takes a new version, and a file of a version this Loon does not know is refused, never guessed at.
/// It has no field for a script: a shared Boost changes how a site looks and nothing else.
public struct SharedBoost: Equatable, Sendable {
    public static let version = 1
    public static let fileExtension = "loonboost"
    public static let typeIdentifier = "io.github.picturesuo.loon.boost"
    public static let linkScheme = "loon"
    public static let linkHost = "boost"

    public static let nameLimit = 80
    public static let noteLimit = 280
    public static let cssLimit = 32 * 1024
    public static let hiddenLimit = 100
    public static let selectorLimit = 500
    /// The most bytes a Boost's file may hold, and a link's Boost once decoded. Loon reads a file only up to one
    /// byte past this and refuses it if there is more. JSON escapes can make a Boost within every text limit larger
    /// than this, so Loon also refuses to write or link one whose file would pass it: whatever Loon shares, it opens.
    public static let fileLimit = 256 * 1024

    public var name: String
    public var site: String
    /// One sentence on what the Boost does, shown before it is added.
    public var about: String
    /// Who made it, as they chose to sign it.
    public var by: String
    public var hidden: [String]
    public var look: Boost.Look
    public var css: String

    public init(name: String, site: String, about: String = "", by: String = "", hidden: [String] = [],
                look: Boost.Look = .init(), css: String = "") {
        self.name = name
        self.site = site
        self.about = about
        self.by = by
        self.hidden = hidden
        self.look = look
        self.css = css
    }

    /// What `boost` would share. Its script text is never part of it, and its font travels as the generic family
    /// nearest it (`Boost.genericFont(for:)`).
    public init(_ boost: Boost, about: String = "", by: String = "") {
        var look = boost.look
        look.font = look.font.map(Boost.genericFont(for:))
        self.init(name: boost.name, site: boost.site, about: about, by: by, hidden: boost.selectors,
                  look: look, css: boost.css)
    }

    /// A Boost for the library holding what this one shares, on.
    public func boost(id: UUID = UUID(), source: Boost.Source) -> Boost {
        var boost = Boost(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), site: site)
        boost.selectors = hidden
        boost.look = look
        boost.css = css
        boost.source = source
        return boost
    }

    // MARK: Reading

    /// Which fonts a Boost being read may name: only generic families when it came from someone else, and Loon's
    /// own fonts too in the ready-made Boosts that ship inside Loon.
    public enum Fonts: Sendable { case generic, loons }

    /// Reads and checks a `.loonboost` file's bytes.
    public init(data: Data, fonts: Fonts = .generic) throws(Problem) {
        guard data.count <= Self.fileLimit else { throw .tooLarge }
        let version: Int?
        do {
            version = try JSONDecoder().decode(Probe.self, from: data).loonBoost
        } catch {
            throw .notABoost
        }
        guard let version else { throw .notABoost }
        guard version <= Self.version else { throw .newerVersion }
        guard version == 1 else { throw .notABoost }
        let file: File
        do {
            file = try JSONDecoder().decode(File.self, from: data)
        } catch {
            throw .notABoost
        }
        self.init(name: file.name, site: file.site, about: file.about ?? "", by: file.by ?? "",
                  hidden: file.hidden ?? [], look: file.look ?? .init(), css: file.css ?? "")
        try check(fonts: fonts)
    }

    /// Reads and checks a `loon://boost#…` link: base64url without padding of the file's bytes, deflated.
    public init(link: URL) throws(Problem) {
        guard Self.isLink(link), let fragment = link.fragment(percentEncoded: false), !fragment.isEmpty,
              fragment.count <= Self.linkLimit, let deflated = Self.base64URLDecoded(fragment) else { throw .notABoost }
        try self.init(data: try Self.inflated(deflated))
    }

    /// The longest fragment a link may carry: a file at `fileLimit` that deflate could not shrink, with room for
    /// deflate's block headers, in base64.
    static let linkLimit = (fileLimit + fileLimit / 1000 + 64) * 4 / 3 + 4

    /// Whether `url` is a Boost link, whatever it carries.
    public static func isLink(_ url: URL) -> Bool {
        url.scheme?.lowercased() == linkScheme && url.host()?.lowercased() == linkHost
    }

    /// Whether `url` names something Loon opens as a shared Boost: a link, or a file with the Boost extension.
    public static func isBoostAddress(_ url: URL) -> Bool {
        isLink(url) || (url.isFileURL && url.pathExtension.lowercased() == fileExtension)
    }

    // MARK: Writing

    /// The `.loonboost` file's bytes. Refuses a Boost the looks-only checks refuse, and one whose file would be over
    /// `fileLimit` (JSON escapes can make the file larger than the text it holds), so whatever Loon shares, Loon opens.
    public func data() throws(Problem) -> Data {
        try check()
        let file = File(loonBoost: Self.version, name: name, site: site, about: about.isEmpty ? nil : about,
                        by: by.isEmpty ? nil : by, hidden: hidden.isEmpty ? nil : hidden,
                        look: look == .init() ? nil : look, css: css.isEmpty ? nil : css)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data: Data
        do {
            data = try encoder.encode(file)
        } catch {
            throw .notABoost
        }
        guard data.count <= Self.fileLimit else { throw .tooLarge }
        return data
    }

    /// The link that carries this Boost after its `#`.
    public func link() throws(Problem) -> URL {
        // Apple's zlib compressor writes raw DEFLATE, with no zlib header, which is what the link carries.
        let file = try data()
        guard let deflated = try? (file as NSData).compressed(using: .zlib) as Data else { throw .notABoost }
        let encoded = deflated.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        guard let url = URL(string: "\(Self.linkScheme)://\(Self.linkHost)#\(encoded)") else { throw .notABoost }
        return url
    }

    // MARK: Looks-only checks

    /// Why Loon will not take or give a Boost, in a sentence a person can act on.
    public enum Problem: Error, Equatable, Sendable {
        case notABoost
        case newerVersion
        case tooLarge
        case badName
        case badSite
        case noteTooLong
        /// A font Loon does not have, a text size outside `Boost.sizeRange`, or a tint that is not `#rrggbb`.
        case badLook
        case tooManyHidden
        case badHiddenPart(String)
        /// The Boost uses something past a site's looks: a part of CSS `LooksOnlyCSS` does not list, or letter case.
        case notLooks(String)
        /// The Boost names a font that is not a generic family, in its CSS or its look.
        case pageFont(String)
        case unreadableCSS

        public var message: String {
            switch self {
            case .notABoost: "This isn’t a Boost Loon can read."
            case .newerVersion: "This Boost was made by a newer version of Loon. Update Loon to add it."
            case .tooLarge: "This Boost is larger than Loon allows."
            case .badName: "A Boost needs a name of 1 to \(SharedBoost.nameLimit) characters."
            case .badSite: "A Boost must name one website, such as youtube.com."
            case .noteTooLong: "A Boost’s description and author must each be \(SharedBoost.noteLimit) characters or fewer."
            case .badLook: "This Boost asks for a font, text size or tint that Loon doesn’t offer."
            case .tooManyHidden: "A Boost can hide at most \(SharedBoost.hiddenLimit) parts of a page."
            case .badHiddenPart(let part): "One of the parts this Boost hides isn’t a plain selector: \(part.prefix(60))"
            case .notLooks(let what): "This Boost uses \(what.prefix(60)). A shared Boost can change only colors, sizes, spacing and generic fonts, and hide parts of a page, so it loads nothing."
            case .pageFont(let name): "This Boost uses the font \(name.prefix(60)), which a page can load from the web. A shared Boost can use only generic fonts, such as serif, sans-serif or monospace."
            case .unreadableCSS: "Loon can’t read this Boost’s CSS. Check its brackets, quotes and semicolons."
            }
        }
    }

    /// Refuses anything a shared Boost could use to reach past the page's looks. A stylesheet that loads a file can
    /// report what a person types (a rule on a typed value with a background address sends the value to the
    /// address), so a shared Boost may change only what never loads one (`LooksOnlyCSS`).
    public func check(fonts: Fonts = .generic) throws(Problem) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, trimmedName.count <= Self.nameLimit else { throw .badName }
        guard Boost.site(of: URL(string: "https://\(site)/")) == site, !site.contains("/") else { throw .badSite }
        guard about.count <= Self.noteLimit, by.count <= Self.noteLimit else { throw .noteTooLong }
        if let font = look.font, !Boost.genericFonts.contains(font) {
            guard Boost.fonts.contains(font) else { throw .badLook }
            if fonts == .generic { throw .pageFont(font) }
        }
        if let size = look.textSize, !Boost.sizeRange.contains(size) { throw .badLook }
        // Another case draws other characters, which a page's own web font may keep in a file it has not loaded.
        if look.letterCase != nil { throw .notLooks("letter case") }
        if let tint = look.tint, tint.wholeMatch(of: /#[0-9A-Fa-f]{6}/) == nil { throw .badLook }
        guard hidden.count <= Self.hiddenLimit else { throw .tooManyHidden }
        for part in hidden {
            // Each part becomes `part { display: none }`; anything that could end that rule or open another,
            // or start a comment that swallows the rules after it, is not a selector Zap makes.
            let scalars = Array(part.unicodeScalars)
            guard !part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, scalars.count <= Self.selectorLimit,
                  !["{", "}", ";", "/*", "*/", "<", "@"].contains(where: { scalars.contains($0.unicodeScalars) })
            else { throw .badHiddenPart(part) }
            if let problem = LooksOnlyCSS.problem(inSelector: part) { throw problem }
        }
        guard css.utf8.count <= Self.cssLimit else { throw .tooLarge }
        if let problem = LooksOnlyCSS.problem(in: css) { throw problem }
    }

    // MARK: File shape

    private struct Probe: Decodable { let loonBoost: Int? }

    private struct File: Codable {
        let loonBoost: Int
        let name: String
        let site: String
        let about: String?
        let by: String?
        let hidden: [String]?
        let look: Boost.Look?
        let css: String?
    }

    /// `data` inflated from raw DEFLATE, stopping one byte past `fileLimit`, so a small link cannot unpack into a
    /// large Boost.
    static func inflated(_ data: Data) throws(Problem) -> Data {
        let result: Result<Data, Problem> = data.withUnsafeBytes { raw in
            guard let source = raw.bindMemory(to: UInt8.self).baseAddress else { return .failure(.notABoost) }
            let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
            defer { stream.deallocate() }
            guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
                return .failure(.notABoost)
            }
            defer { compression_stream_destroy(stream) }
            let chunk = 64 * 1024
            let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
            defer { buffer.deallocate() }
            stream.pointee.src_ptr = source
            stream.pointee.src_size = raw.count
            var output = Data()
            while true {
                // Never more room than one byte past the limit, so a Boost that would pass it is known as soon as
                // that byte arrives and no more is unpacked.
                stream.pointee.dst_ptr = buffer
                let room = min(chunk, fileLimit + 1 - output.count)
                stream.pointee.dst_size = room
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let made = room - stream.pointee.dst_size
                output.append(buffer, count: made)
                if output.count > fileLimit { return .failure(.tooLarge) }
                switch status {
                case COMPRESSION_STATUS_END: return .success(output)
                // A stream cut short stops making output with its input used up.
                case COMPRESSION_STATUS_OK where made > 0: continue
                default: return .failure(.notABoost)
                }
            }
        }
        return try result.get()
    }

    static func base64URLDecoded(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}
