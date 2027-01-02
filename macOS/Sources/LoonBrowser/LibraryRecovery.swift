// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import SQLite3

/// Why the library did not open, sorted by what can put it right. The error window says the summary and offers
/// only the actions that can help with it.
enum LibraryOpenProblem: Equatable {
    /// There is no library file, or an empty one, where copies say there was a library.
    case missing
    /// The file is damaged, or is a database Loon did not make. Reading it again gives the same answer.
    case damaged(String)
    /// The file reads fine, but this Loon could not bring it to its own format, so it is as an earlier Loon left it.
    case notUpdated
    /// The file is in a format a newer Loon wrote, which this one cannot read.
    case tooNew(found: Int, supported: Int)
    /// Another copy of Loon holds the library's lock.
    case inUse
    /// The disk had no room for what opening the library writes.
    case diskFull
    /// The disk failed to read or write the file.
    case unreadable(String)
    /// Anything else, such as a permission, a drive or libraries under two names, which can be put right outside Loon
    /// and then tried again.
    case other(String)

    @MainActor init(_ error: Error) {
        switch error {
        case CoreError.storeLocked: self = .inUse
        case CoreError.libraryMissing: self = .missing
        case CoreError.upgradeFailed: self = .notUpdated
        case CoreError.schemaTooNew(let found, let supported): self = .tooNew(found: found, supported: supported)
        case CoreError.notALoonDatabase: self = .damaged("The library file isn’t a Loon library.")
        case CoreError.invalidState: self = .damaged(Self.damagedFile)
        case CoreError.database(let code, let message):
            let text = "Loon couldn’t read the library file (\(message))."
            if Self.isSystemError(code: code, message: message) {
                self = code == ENOSPC ? .diskFull : code == EIO ? .unreadable(text) : .other(text)
            } else {
                switch code & 0xff {
                case SQLITE_CORRUPT, SQLITE_NOTADB: self = .damaged(Self.damagedFile)
                case SQLITE_FULL: self = .diskFull
                case SQLITE_IOERR: self = .unreadable(text)
                default: self = .other(text)
                }
            }
        default:
            self = Self.isOutOfSpace(error as NSError) ? .diskFull : .other(BrowserApplication.describe(error))
        }
    }

    private static let damagedFile = "The library file is damaged."

    /// The core reports both SQLite's result codes and the system's `errno` values (from the lock file and from moving
    /// libraries) as `CoreError.database`, and the two overlap: 13 is SQLite's "disk is full" and the system's
    /// "permission denied". The core writes a system error's message as "<what>: <strerror(code)>", which SQLite's
    /// own messages never end with, so that ending tells them apart.
    private static func isSystemError(code: Int32, message: String) -> Bool {
        code > 0 && message.hasSuffix(": " + String(cString: strerror(code)))
    }

    /// Foundation's file errors: out of space, or the system's ENOSPC, at any depth of underlying errors.
    private static func isOutOfSpace(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError { return true }
        if error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isOutOfSpace) ?? false
    }

    /// What happened, in one or two sentences.
    var summary: String {
        switch self {
        case .missing: "The library file is missing or empty."
        case .damaged(let text), .unreadable(let text), .other(let text): text
        case .notUpdated: "This version of Loon couldn’t update the library. An earlier version may still open it."
        case .tooNew(let found, let supported):
            "This library was made by a newer version of Loon. It is in library format \(found), and this Loon reads "
                + "formats up to \(supported)."
        case .inUse: "Another copy of Loon is open and using this library."
        case .diskFull: "Your Mac’s disk is full, so Loon couldn’t open the library."
        }
    }

    /// Whether going back to a copy can help.
    var offersCopies: Bool {
        switch self {
        case .missing, .damaged, .notUpdated, .tooNew, .unreadable: true
        case .inUse, .diskFull, .other: false
        }
    }

    /// What the library is set aside as when a copy or a new library takes its place.
    var setAside: LibraryBackup.SetAside {
        switch self {
        case .tooNew: .newer
        case .notUpdated: .older
        default: .damaged
        }
    }

    /// Why the window lists a copy that failed this way but does not offer it, in a word or a few.
    var reasonNotOffered: String {
        switch self {
        case .missing: "Empty"
        case .damaged: "Damaged"
        case .notUpdated: "Can’t be updated"
        case .tooNew: "Needs a newer Loon"
        case .diskFull: "Not enough disk space"
        case .inUse, .unreadable, .other: "Can’t be read"
        }
    }

    /// The buttons, left to right: Quit first and the one that helps most last. Try Again only where opening again can
    /// succeed once the cause is dealt with: a damaged file or one from a newer Loon reads the same however often it is
    /// tried.
    func actions(copies: [LibraryCopy], runningCopy: Bool) -> [LibraryErrorView.Action] {
        let openCopy: [LibraryErrorView.Action] = copies.contains(where: \.isOffered) ? [.openCopy] : []
        return switch self {
        case .missing, .damaged, .notUpdated: [.quit, .showInFinder, .startNew] + openCopy
        case .tooNew: [.quit, .showInFinder] + openCopy
        case .unreadable: [.quit, .showInFinder, .tryAgain] + openCopy
        case .inUse: [.quit, .tryAgain] + (runningCopy ? [.switchToRunningCopy] : [])
        case .diskFull: [.quit, .tryAgain]
        case .other: [.quit, .showInFinder, .tryAgain]
        }
    }

    /// The error window's words: the summary, then what its buttons can do about it.
    func message(copies: [LibraryCopy], runningCopy: Bool) -> String {
        [summary, remedy(copies: copies, runningCopy: runningCopy)].compactMap(\.self).joined(separator: " ")
    }

    /// What the buttons can do about it, or nil when the summary says it.
    private func remedy(copies: [LibraryCopy], runningCopy: Bool) -> String? {
        switch self {
        case .inUse:
            return runningCopy ? "Switch to it, or quit it and choose Try Again." : "Quit it, then choose Try Again."
        case .diskFull:
            return "Free some space, then choose Try Again."
        case .other:
            return nil
        case .missing, .damaged, .notUpdated, .tooNew, .unreadable:
            var words: [String] = []
            if case .tooNew = self { words.append("Open it with that newer Loon.") }
            if copies.contains(where: \.isOffered) {
                words.append("You can go back to a copy; backups leave out History.")
            } else if !copies.isEmpty {
                words.append("None of these copies can be opened.")
            }
            if self != .missing { words.append("Loon keeps the file that didn’t open.") }
            return words.isEmpty ? nil : words.joined(separator: " ")
        }
    }
}

/// A copy of the library the error window lists, tested before it shows.
struct LibraryCopy {
    let copy: LibraryBackup.Copy
    /// What it holds, or why this Loon cannot open it.
    let test: Result<LibraryBackup.Contents, Error>

    /// Every copy of the library at `library`, newest first.
    @MainActor
    static func all(of library: URL) -> [LibraryCopy] {
        LibraryBackup.copies(of: library).map { copy in LibraryCopy(copy: copy, test: Result { try LibraryBackup.test(copy) }) }
    }

    /// Only a copy that loads is offered.
    var isOffered: Bool { if case .success = test { true } else { false } }

    var date: String {
        copy.saved.formatted(Date.FormatStyle(date: .long, time: .shortened, calendar: .autoupdatingCurrent, timeZone: .autoupdatingCurrent))
    }

    /// What tells copies apart besides their date: how much each holds, or why it is not offered.
    @MainActor var detail: String {
        switch test {
        case .success(let contents):
            "\(contents.spaces.formatted()) \(contents.spaces == 1 ? "space" : "spaces"), "
                + "\(contents.tabs.formatted()) \(contents.tabs == 1 ? "tab" : "tabs")"
        case .failure(let error): LibraryOpenProblem(error).reasonNotOffered
        }
    }
}

/// What the error window's recovery buttons do to the library's files. Nothing is deleted: `LibraryBackup` keeps the
/// file that did not open beside the one that takes its place, and the profiles and easel pictures it may name are
/// recorded here first, so the library opened in its place leaves them alone.
enum LibraryRecovery {
    /// The record, in the library's folder, of profiles whose files only a set-aside library may name: one id a line.
    static let setAsideProfilesFile = "SetAsideProfiles"

    /// The record, in the library's folder, of the easel pictures present when a library was set aside: one a line, as
    /// `<profile>/Easels/<easel>/<item>.png` under the profiles folder.
    static let setAsidePicturesFile = "SetAsidePictures"

    /// Sets aside whatever is at `library`, for a new library to open in its place.
    @MainActor
    static func setAside(_ library: URL, as kind: LibraryBackup.SetAside, on date: Date) throws {
        try record(beside: library)
        try LibraryBackup.setAside(library, as: kind, on: date)
    }

    /// Sets the library at `library` aside and puts `copy` in its place.
    @MainActor
    static func putBack(_ copy: LibraryBackup.Copy, to library: URL, settingAsideAs kind: LibraryBackup.SetAside, on date: Date) throws {
        try record(beside: library)
        try LibraryBackup.putBack(copy, to: library, settingAsideAs: kind, on: date)
    }

    /// The recorded profiles `known` (the opened library's profiles and those it is removing) does not name. At launch
    /// Loon deletes the easel pictures and Chromium folder of a profile the library does not name, which after a
    /// recovery are those of the library set aside; these are kept for it in case it is brought back. A recorded
    /// profile `known` names is the opened library's to look after, and leaves the record (at a later launch, when the
    /// record cannot be written now).
    static func setAsideProfiles(in folder: URL, besides known: Set<ProfileID>) -> Set<ProfileID> {
        let recorded = recordedProfiles(in: folder)
        let setAside = recorded.subtracting(known)
        if setAside != recorded { try? write(setAside.map(\.rawValue.uuidString), as: setAsideProfilesFile, in: folder) }
        return setAside
    }

    /// The recorded easel pictures still in `profilesDirectory`. At launch Loon deletes the pictures the library does
    /// not name, and a copy put back names the set-aside library's profiles but not the
    /// pictures added since it was saved; these are kept for the set-aside library in case it is brought back. A
    /// recorded picture no longer there, such as one whose profile was deleted, leaves the record.
    static func setAsidePictures(in folder: URL, profilesDirectory: URL) -> Set<String> {
        let recorded = recordedPictures(in: folder)
        let present = recorded.filter {
            FileManager.default.fileExists(atPath: profilesDirectory.appending(path: $0).path(percentEncoded: false))
        }
        if present != recorded { try? write(present, as: setAsidePicturesFile, in: folder) }
        return present
    }

    /// Adds every profile that keeps files in a folder named by its id, and every easel picture there, to the records
    /// in `library`'s folder. Throws when a record cannot be written, so nothing is set aside that the next launch would
    /// take files from.
    @MainActor
    private static func record(beside library: URL) throws {
        let folder = library.deletingLastPathComponent()
        // Chromium's folder is not set yet when no library has opened in this launch.
        let profileFolders = [folder.appending(path: StorageNames.profiles, directoryHint: .isDirectory),
                              ChromiumEngine.rootFolder ?? ChromiumEngine.rootFolder(in: folder)]
        func names(in url: URL) -> [String] {
            (try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []
        }
        var profiles = Set<ProfileID>(), pictures = Set<String>()
        for root in profileFolders {
            for name in names(in: root) {
                guard let profile = UUID(uuidString: name).map(ProfileID.init) else { continue }
                profiles.insert(profile)
                let easels = root.appending(path: "\(name)/Easels", directoryHint: .isDirectory)
                for easel in names(in: easels) where UUID(uuidString: easel) != nil {
                    let items = easels.appending(path: easel, directoryHint: .isDirectory)
                    for picture in names(in: items) where EaselStorage.isPictureName(picture) {
                        pictures.insert("\(name)/Easels/\(easel)/\(picture)")
                    }
                }
            }
        }
        let profilesBefore = recordedProfiles(in: folder)
        if !profilesBefore.isSuperset(of: profiles) {
            try write(profilesBefore.union(profiles).map(\.rawValue.uuidString), as: setAsideProfilesFile, in: folder)
        }
        let picturesBefore = recordedPictures(in: folder)
        if !picturesBefore.isSuperset(of: pictures) {
            try write(picturesBefore.union(pictures), as: setAsidePicturesFile, in: folder)
        }
    }

    private static func recordedProfiles(in folder: URL) -> Set<ProfileID> {
        Set(lines(of: setAsideProfilesFile, in: folder).compactMap { UUID(uuidString: $0).map(ProfileID.init) })
    }

    /// Only lines naming an item picture in an easel folder, so the record never points outside the profiles folder.
    private static func recordedPictures(in folder: URL) -> Set<String> {
        Set(lines(of: setAsidePicturesFile, in: folder).filter { line in
            let parts = line.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            return parts.count == 4 && UUID(uuidString: parts[0]) != nil && parts[1] == "Easels"
                && UUID(uuidString: parts[2]) != nil && EaselStorage.isPictureName(parts[3])
        })
    }

    private static func lines(of record: String, in folder: URL) -> [String] {
        let text = (try? String(contentsOf: folder.appending(path: record), encoding: .utf8)) ?? ""
        return text.split(whereSeparator: \.isNewline).map(String.init)
    }

    private static func write(_ lines: some Sequence<String>, as record: String, in folder: URL) throws {
        try lines.sorted().map { $0 + "\n" }.joined()
            .write(to: folder.appending(path: record), atomically: true, encoding: .utf8)
    }
}

/// Another running copy of Loon, which the error window can bring forward.
protocol RunningCopy: AnyObject {
    /// Brings the copy's windows to the front; false when it could not.
    func bringForward() -> Bool
}

extension NSRunningApplication: RunningCopy {
    func bringForward() -> Bool { activate(from: .current, options: []) }

    /// Makes this app active with its windows in front after a Finder, Dock or `open` launch.
    ///
    /// The bundle starts as a UI element, and macOS does not hand a launch's activation to a
    /// UI element that later turns regular: a plain `NSApp.activate()` is refused and the window
    /// opens behind the launching app. Activating as if from the app that is in front at launch
    /// is accepted. Dropping `LSUIElement` instead would make the background check a regular app,
    /// with a Dock icon, for its first moments.
    @MainActor
    static func comeForwardAtLaunch() {
        if let front = NSWorkspace.shared.frontmostApplication, front != .current,
           current.activate(from: front, options: []) {
            return
        }
        NSApp.activate()
    }

    /// Another process of this app, found by its bundle identifier, or nil when none runs (or this build has none).
    static func otherCopyOfThisApp() -> NSRunningApplication? {
        guard let identifier = Bundle.main.bundleIdentifier else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        return runningApplications(withBundleIdentifier: identifier).first { $0.processIdentifier != me && !$0.isTerminated }
    }
}
