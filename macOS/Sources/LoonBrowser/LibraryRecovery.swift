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
    /// The file is damaged, or is a database Loon did not make. Reading it again gives the same answer.
    case damaged(String)
    /// The file is in a format a newer Loon wrote, which this one cannot read.
    case tooNew(found: Int, supported: Int)
    /// Another copy of Loon holds the library's lock.
    case inUse
    /// The disk had no room for what opening the library writes.
    case diskFull
    /// Anything else, such as a permission, a drive or libraries under two names, which can be put right outside Loon
    /// and then tried again.
    case other(String)

    @MainActor init(_ error: Error) {
        switch error {
        case CoreError.storeLocked: self = .inUse
        case CoreError.schemaTooNew(let found, let supported): self = .tooNew(found: found, supported: supported)
        case CoreError.notALoonDatabase: self = .damaged("The library file isn’t a Loon library, so Loon can’t read it.")
        case CoreError.invalidState: self = .damaged(Self.damagedFile)
        case CoreError.database(let code, let message):
            if Self.isSystemError(code: code, message: message) {
                self = code == ENOSPC ? .diskFull : .other("Loon couldn’t read the library file (\(message)).")
            } else {
                switch code & 0xff {
                case SQLITE_CORRUPT, SQLITE_NOTADB: self = .damaged(Self.damagedFile)
                case SQLITE_FULL: self = .diskFull
                default: self = .other("Loon couldn’t read the library file (\(message)).")
                }
            }
        default:
            self = Self.isOutOfSpace(error as NSError) ? .diskFull : .other(BrowserApplication.describe(error))
        }
    }

    private static let damagedFile = "The library file is damaged, so Loon can’t read it."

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
        case .damaged(let text), .other(let text): text
        case .tooNew(let found, let supported):
            "This library was made by a newer version of Loon. It is in library format \(found), and this Loon reads "
                + "formats up to \(supported)."
        case .inUse: "Another copy of Loon is open and using this library."
        case .diskFull: "Your Mac’s disk is full, so Loon couldn’t open the library."
        }
    }

    /// The copy of the library to offer: for a damaged file the newest copy of any kind; for a newer library only a
    /// copy saved before an upgrade, in a format this Loon reads. Nil when nothing in the folder can help.
    func backupToOffer(in backups: [LibraryBackup.Copy]) -> LibraryBackup.Copy? {
        switch self {
        case .damaged: backups.max { $0.saved < $1.saved }
        case .tooNew(_, let supported):
            backups.filter { ($0.versionBeforeUpgrade ?? .max) <= supported }.max { $0.saved < $1.saved }
        case .inUse, .diskFull, .other: nil
        }
    }

    /// The buttons, left to right: Quit first and the one that helps most last. Try Again only where opening again can
    /// succeed once the cause is dealt with: a damaged file or one from a newer Loon reads the same however often it is
    /// tried.
    func actions(backup: LibraryBackup.Copy?, runningCopy: Bool) -> [LibraryErrorView.Action] {
        switch self {
        case .damaged:
            [.quit, .showInFinder, .startNew] + (backup == nil ? [] : [.openBackup])
        case .tooNew:
            [.quit, .showInFinder] + (backup == nil ? [] : [.openBackup])
        case .inUse:
            [.quit, .tryAgain] + (runningCopy ? [.switchToRunningCopy] : [])
        case .diskFull:
            [.quit, .tryAgain]
        case .other:
            [.quit, .showInFinder, .tryAgain]
        }
    }

    /// The error window's words: the summary, then what its buttons can do about it.
    func message(backup: LibraryBackup.Copy?, runningCopy: Bool) -> String {
        [summary, remedy(backup: backup, runningCopy: runningCopy)].compactMap(\.self).joined(separator: " ")
    }

    /// What the buttons can do about it, or nil when the summary says it.
    private func remedy(backup: LibraryBackup.Copy?, runningCopy: Bool) -> String? {
        let saved = backup.map { $0.saved.formatted(date: .long, time: .shortened) }
        switch self {
        case .damaged:
            let start = "Start with a New Library opens an empty one."
            guard let saved else { return "\(start) Loon keeps this file, renamed, in the same folder." }
            return "Open Last Backup brings back the copy saved on \(saved), without History. \(start) Either way, Loon keeps "
                + "this file, renamed, in the same folder."
        case .tooNew:
            guard let saved else { return "Open it with that newer Loon." }
            return "Open it with that newer Loon, or choose Open Last Backup for the copy saved before the upgrade, on "
                + "\(saved); changes made since then and History aren’t in it. Loon keeps the newer library, renamed, in the "
                + "same folder."
        case .inUse:
            return runningCopy ? "Switch to it, or quit it and choose Try Again." : "Quit it, then choose Try Again."
        case .diskFull:
            return "Free some space, then choose Try Again."
        case .other:
            return nil
        }
    }
}

/// What the error window's recovery buttons do to the library's files. Nothing is deleted: the file that did not open
/// is renamed beside it, a backup is copied, never moved, out of its folder, and the profiles and easel pictures the
/// set-aside library may name are recorded, so the library opened in its place leaves them alone.
enum LibraryRecovery {
    /// What the file set aside was, which its new name says.
    enum SetAside: String {
        case damaged
        case newer
    }

    /// The files SQLite keeps beside a database, which belong with it wherever it goes. The main file is renamed
    /// last, so that a new library never opens beside a write-ahead log left from the old one.
    private static let companions = ["-wal", "-shm", "-journal"]

    /// The record, in the library's folder, of profiles whose files only a set-aside library may name: one id a line.
    static let setAsideProfilesFile = "SetAsideProfiles"

    /// The record, in the library's folder, of the easel pictures present when a library was set aside: one a line, as
    /// `<profile>/Easels/<easel>/<item>.png` under the profiles folder.
    static let setAsidePicturesFile = "SetAsidePictures"

    /// Renames the library at `library`, and the files SQLite keeps beside it, to `<name>-<kind>-<date>`
    /// (`loon-damaged-2026-12-09.sqlite`) in the same folder, adding `-2`, `-3` and so on when that name is taken,
    /// after recording the profiles with a folder in
    /// `profileFolders` and the easel pictures in them. Throws `storeLocked` when another copy of Loon holds the library.
    static func setAside(_ library: URL, as kind: SetAside, on date: Date, keepingProfilesIn profileFolders: [URL]) throws {
        let lock = try Lock(library)
        defer { lock.release() }
        try record(profileFolders, beside: library)
        try rename(library, as: kind, on: date)
    }

    /// Sets the library at `library` aside as `kind`, as `setAside` does, and puts a copy of `backup` in its place,
    /// leaving the backup where it is. Throws, with the library as it was, when the copy cannot be made.
    static func restore(_ backup: LibraryBackup.Copy, to library: URL, settingAsideAs kind: SetAside, on date: Date,
                        keepingProfilesIn profileFolders: [URL]) throws {
        let lock = try Lock(library)
        defer { lock.release() }
        try record(profileFolders, beside: library)
        let folder = library.deletingLastPathComponent()
        let incoming = folder.appending(path: library.lastPathComponent + ".restoring")
        try? FileManager.default.removeItem(at: incoming)
        try FileManager.default.copyItem(at: backup.file, to: incoming)
        do {
            try rename(library, as: kind, on: date)
            try FileManager.default.moveItem(at: incoming, to: library)
        } catch {
            try? FileManager.default.removeItem(at: incoming)
            throw error
        }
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
    /// not name, and a copy brought back by Open Last Backup names the set-aside library's profiles but not the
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

    /// Adds every profile with a folder in `profileFolders`, and every easel picture in those folders, to the records
    /// in `library`'s folder. Throws when a record cannot be written, so nothing is set aside that the next launch would
    /// take files from.
    private static func record(_ profileFolders: [URL], beside library: URL) throws {
        let folder = library.deletingLastPathComponent()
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

    private static func rename(_ library: URL, as kind: SetAside, on date: Date) throws {
        let fileManager = FileManager.default
        let folder = library.deletingLastPathComponent()
        let name = library.lastPathComponent
        let present = (companions + [""]).filter { fileManager.fileExists(atPath: folder.appending(path: name + $0).path(percentEncoded: false)) }
        guard !present.isEmpty else { return }
        let stem = library.deletingPathExtension().lastPathComponent
        let suffix = library.pathExtension.isEmpty ? "" : "." + library.pathExtension
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: date)
        // The same suffix for every file, so the set stays together.
        var number = 1
        func target(_ companion: String) -> URL {
            folder.appending(path: "\(stem)-\(kind.rawValue)-\(day)\(number == 1 ? "" : "-\(number)")\(suffix)\(companion)")
        }
        while (companions + [""]).contains(where: { fileManager.fileExists(atPath: target($0).path(percentEncoded: false)) }) {
            number += 1
        }
        for companion in present {
            try fileManager.moveItem(at: folder.appending(path: name + companion), to: target(companion))
        }
    }

    /// The library's own lock (`LoonStore`'s `<file>.lock`), held while its files move, so that no copy of Loon opens
    /// them halfway.
    private struct Lock {
        private let descriptor: Int32

        init(_ library: URL) throws {
            descriptor = open(library.path(percentEncoded: false) + ".lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                Darwin.close(descriptor)
                throw CoreError.storeLocked
            }
        }

        func release() { Darwin.close(descriptor) }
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
