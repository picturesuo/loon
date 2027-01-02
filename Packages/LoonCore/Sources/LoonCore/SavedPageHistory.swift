// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Takes what a person typed or sent out of the back and forward history WebKit hands over to be saved
/// (`WKWebView.interactionState`).
///
/// WebKit keeps more than addresses there: for each page and each of its frames, the values left in its form fields,
/// the body of the form that was sent to open it (a password included), and the object the page's script gave
/// `history.pushState`, in which some sites keep a half-filled form. The format is WebKit's own, version 2 on macOS,
/// written and read by `LegacySessionStateCoding.cpp`: a big-endian version number, then a property list whose entries
/// each hold a binary record of the page and its frames.
public enum SavedPageHistory {
    /// How a page was shrunk to stay whole in its room (`PageFit`): its zoom and the width it needed at actual size.
    /// WebKit records each entry's scroll position in the zoom its page showed and scrolls a page from its history in
    /// whatever zoom it shows then, during or after its load, so a shrunk page comes back at the zoom it left at.
    public struct Fit: Equatable, Sendable {
        public var zoom: Double
        public var needed: Double

        public init(zoom: Double, needed: Double) {
            self.zoom = zoom
            self.needed = needed
        }
    }

    /// `data` with every address, title, frame, scroll position and zoom kept and no form values, sent bodies or
    /// script state, and with `fits`, by entry index, beside them. Nil when any of it is not in the form this reads,
    /// so what cannot be checked is never saved.
    public static func withoutFormText(_ data: Data, fits: [Int: Fit] = [:]) -> Data? {
        let data = Data(data)
        // Edited in place: a Swift dictionary written out again changes order, and equal histories must give equal bytes.
        guard data.prefix(4) == version,
              let state = try? PropertyListSerialization.propertyList(from: data.dropFirst(4), options: .mutableContainers,
                                                                      format: nil) as? NSMutableDictionary,
              let history = state["SessionHistory"] as? NSMutableDictionary,
              history["SessionHistoryVersion"] as? Int == 1 else { return nil }
        keep(["SessionHistory", "RenderTreeSize", "IsAppInitiated", fitsKey, fitZoomKey, fitNeededKey], in: state)
        if !fits.isEmpty, let count = (history["SessionHistoryEntries"] as? NSArray)?.count {
            state[fitsKey] = (0..<count).map { fits[$0].map { [$0.zoom, $0.needed] } ?? [] }
            state.removeObject(forKey: fitZoomKey)
            state.removeObject(forKey: fitNeededKey)
        }
        keep(["SessionHistoryVersion", "SessionHistoryCurrentIndex", "SessionHistoryEntries"], in: history)
        if let entries = history["SessionHistoryEntries"] {
            guard let entries = entries as? [NSMutableDictionary] else { return nil }
            for entry in entries {
                keep(entryFields, in: entry)
                guard let record = entry[recordField] else { continue }
                guard let record = record as? Data, let rewritten = PageRecord.rewrite(record) else { return nil }
                entry[recordField] = rewritten
            }
        }
        guard let list = try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0) else { return nil }
        return version + list
    }

    /// The fits `withoutFormText` kept with `data`, by entry index, for the pages that were shrunk.
    public static func fits(of data: Data) -> [Int: Fit] {
        guard data.prefix(4) == version,
              let state = try? PropertyListSerialization.propertyList(from: data.dropFirst(4), format: nil) as? [String: Any]
        else { return [:] }
        if let saved = state[fitsKey] as? [[Double]] {
            var fits: [Int: Fit] = [:]
            for (index, pair) in saved.enumerated() where pair.count == 2 {
                if let fit = valid(zoom: pair[0], needed: pair[1]) { fits[index] = fit }
            }
            return fits
        }
        // Saved before every entry kept its fit: one fit, the current page's.
        guard let zoom = state[fitZoomKey] as? Double, let needed = state[fitNeededKey] as? Double,
              let index = (state["SessionHistory"] as? [String: Any])?["SessionHistoryCurrentIndex"] as? Int,
              let fit = valid(zoom: zoom, needed: needed) else { return [:] }
        return [index: fit]
    }

    /// The fit of the page `data` opens at, if it was shrunk.
    public static func fit(of data: Data) -> Fit? {
        guard data.prefix(4) == version,
              let state = try? PropertyListSerialization.propertyList(from: data.dropFirst(4), format: nil) as? [String: Any],
              let index = (state["SessionHistory"] as? [String: Any])?["SessionHistoryCurrentIndex"] as? Int
        else { return nil }
        return fits(of: data)[index]
    }

    private static func valid(zoom: Double, needed: Double) -> Fit? {
        zoom > 0 && zoom < 1 && needed.isFinite && needed > 0 ? Fit(zoom: zoom, needed: needed) : nil
    }

    /// Loon's own entries, which WebKit does not read: a fit for each history entry, or, in histories saved before
    /// those, the current page's alone.
    private static let fitsKey = "LoonFits", fitZoomKey = "LoonFitZoom", fitNeededKey = "LoonFitNeeded"

    /// Only fields known to hold no text of the person's are carried over, so one a later WebKit adds is left out.
    private static func keep(_ fields: Set<String>, in dictionary: NSMutableDictionary) {
        for case let field as String in dictionary.allKeys where !fields.contains(field) { dictionary.removeObject(forKey: field) }
    }

    private static let version = Data([0, 0, 0, 2])
    private static let recordField = "SessionHistoryEntryData"
    private static let entryFields: Set<String> = [
        "SessionHistoryEntryURL", "SessionHistoryEntryTitle", "SessionHistoryEntryOriginalURL",
        "SessionHistoryEntryShouldOpenExternalURLsPolicyKey", "SessionHistoryEntryNavigatedFrameID",
        "SessionHistoryEntryWasCreatedByJSWithoutUserInteraction", recordField,
    ]
}

/// One entry's binary record, read and written again side by side. Numbers are little-endian and, like the characters
/// of a string, start at a multiple of their size, counted from the record's start.
private struct PageRecord {
    private struct Malformed: Error {}

    private let input: [UInt8]
    private var position = 0
    private var output: [UInt8] = []

    static func rewrite(_ record: Data) -> Data? {
        var page = PageRecord(input: [UInt8](record))
        do {
            try page.keep(UInt64.self)
            guard try page.keep(UInt32.self) == 2 else { return nil }
            try page.frame(depth: 0)
        } catch { return nil }
        return page.position == page.input.count ? Data(page.output) : nil
    }

    private init(input: [UInt8]) { self.input = input }

    private mutating func frame(depth: Int) throws {
        // Far deeper than WebKit nests frames; a damaged record must not exhaust the stack.
        guard depth < 512 else { throw Malformed() }
        let children = try keep(UInt64.self)
        var child: UInt64 = 0
        while child < children {
            try keepString() // the address first asked for
            try keepString() // the address
            try frame(depth: depth + 1)
            child += 1
        }
        let document = try read(UInt64.self)

        let values = try read(UInt64.self)
        var value: UInt64 = 0
        while value < values {
            _ = try readString()
            value += 1
        }
        _ = try readString() // the sent body's content type
        if try readFlag() { try skipSentBody() }

        let item = try read(UInt64.self)
        let referrer = try readString()
        let scrollX = try read(UInt32.self), scrollY = try read(UInt32.self), scale = try read(UInt32.self)
        let hasScriptState = try readFlag()
        if hasScriptState { _ = try readBytes() }
        let target = try readString()

        // Entries with one document number are one loaded page to WebKit, which moves between them by handing the page
        // its script state. Without that state the page would stay as it is under another address, so such an entry
        // becomes a document of its own and is loaded. Both numbers come from one counter, so none is used twice.
        write(hasScriptState ? item : document)
        write(UInt64(0))
        write(string: nil)
        output.append(0)
        write(item)
        write(string: referrer)
        write(scrollX)
        write(scrollY)
        write(scale)
        output.append(0)
        write(string: target)
    }

    private mutating func skipSentBody() throws {
        _ = try readFlag()
        _ = try readBytes()
        let parts = try read(UInt64.self)
        var part: UInt64 = 0
        while part < parts {
            switch try read(UInt32.self) {
            case 0:
                _ = try readBytes()
            case 1: // a file: its path, an old name, an old flag, where it starts, its length and its date
                _ = try readString()
                _ = try readString()
                _ = try readFlag()
                for _ in 0..<3 { _ = try read(UInt64.self) }
            case 2:
                _ = try readString()
            default:
                throw Malformed()
            }
            part += 1
        }
        _ = try readFlag()
        _ = try read(UInt64.self)
    }

    // MARK: Reading

    private mutating func take(_ count: UInt64, alignedTo alignment: Int) throws -> ArraySlice<UInt8> {
        let start = (position + alignment - 1) / alignment * alignment
        guard start <= input.count, count <= UInt64(input.count - start) else { throw Malformed() }
        position = start + Int(count)
        return input[start..<position]
    }

    private mutating func read<Number: FixedWidthInteger>(_: Number.Type) throws -> Number {
        let size = MemoryLayout<Number>.size
        return try take(UInt64(size), alignedTo: size).reversed().reduce(0) { $0 << 8 | Number($1) }
    }

    private mutating func readFlag() throws -> Bool { try take(1, alignedTo: 1).first != 0 }

    private mutating func readBytes() throws -> ArraySlice<UInt8> { try take(try read(UInt64.self), alignedTo: 1) }

    /// A string's UTF-16 bytes, or nil for WebKit's null string.
    private mutating func readString() throws -> ArraySlice<UInt8>? {
        let length = try read(UInt32.self)
        guard length != .max else { return nil }
        let size = try read(UInt64.self)
        guard size == UInt64(length) * 2 else { throw Malformed() }
        return try take(size, alignedTo: 2)
    }

    // MARK: Writing

    private mutating func pad(to alignment: Int) {
        while output.count % alignment != 0 { output.append(0) }
    }

    private mutating func write<Number: FixedWidthInteger>(_ number: Number) {
        pad(to: MemoryLayout<Number>.size)
        withUnsafeBytes(of: number.littleEndian) { output.append(contentsOf: $0) }
    }

    private mutating func write(string: ArraySlice<UInt8>?) {
        guard let string else { return write(UInt32.max) }
        write(UInt32(string.count / 2))
        write(UInt64(string.count))
        output.append(contentsOf: string)
    }

    @discardableResult
    private mutating func keep<Number: FixedWidthInteger>(_ type: Number.Type) throws -> Number {
        let number = try read(type)
        write(number)
        return number
    }

    private mutating func keepString() throws { write(string: try readString()) }
}
