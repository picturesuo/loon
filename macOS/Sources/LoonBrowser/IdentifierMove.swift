// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// Moves what macOS and WebKit keep under the app's earlier bundle identifier (`StorageNames.earlierIdentifier`) to
/// its current one, at launch, before any WebKit object exists and while the library's locks are held
/// (`LibraryRename.run`'s `whileLocked`):
///
/// 1. `~/Library/WebKit/<earlier>`, which holds every WebKit profile's cookies, sign-ins and site storage and the
///    extensions' saved data, and `~/Library/HTTPStorages/<earlier>`, each in one `rename(2)` on the same volume.
/// 2. The preferences (window frames, the App Icon choice): each key the current domain lacks is copied from the
///    earlier one, then the earlier domain is removed.
/// 3. Once all of that is done, the earlier `Caches` folder and macOS's `Saved Application State`, which are
///    rebuilt on their own.
///
/// Each step leaves everything under one name, so a stop after any of them is finished by the next launch. A
/// folder already under the current identifier is taken as the move's place only while it holds no file; when
/// both names hold data the move is refused, naming both, before anything moves.
struct IdentifierMove: Equatable, Sendable {
    var earlier: String
    var current: String
    /// The home's `Library` folder.
    var library: URL

    /// A point after which a test can stop the move, as a crash there would.
    enum Step: Sendable, CaseIterable { case movedWebKit, movedHTTPStorages, copiedPreferences, removedEarlierPreferences, removedCaches }

    /// The move a launch of the app running as `bundleIdentifier` makes, or nil when it has no earlier identifier.
    /// Preferences are kept under the account's own home (`accountHome`) even when a process is given another one
    /// (`CFFIXED_USER_HOME`), while WebKit's folders follow the home it was given. So the app's own identifier moves
    /// only when the two homes are the same, and a run with a stand-in home never moves the person's preferences;
    /// a copy under an identifier of its own has preferences no one else uses.
    static func forLaunch(bundleIdentifier: String?, home: URL, accountHome: URL?) -> IdentifierMove? {
        guard let bundleIdentifier, let earlier = StorageNames.earlierIdentifier(of: bundleIdentifier) else { return nil }
        if bundleIdentifier.lowercased() == StorageNames.bundleIdentifier,
           accountHome?.standardizedFileURL.resolvingSymlinksInPath().path != home.standardizedFileURL.resolvingSymlinksInPath().path {
            return nil
        }
        return IdentifierMove(earlier: earlier, current: bundleIdentifier,
                              library: home.appending(path: "Library", directoryHint: .isDirectory))
    }

    /// The account's own home folder, which `CFFIXED_USER_HOME` does not change.
    static var accountHome: URL? {
        guard let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir else { return nil }
        return URL(filePath: String(cString: directory), directoryHint: .isDirectory)
    }

    /// The folders that move whole, in order: under the earlier identifier, and under the current one.
    var folders: [(earlier: URL, current: URL, step: Step)] {
        [("WebKit", Step.movedWebKit), ("HTTPStorages", .movedHTTPStorages)].map { kind, step in
            (library.appending(path: "\(kind)/\(earlier)", directoryHint: .isDirectory),
             library.appending(path: "\(kind)/\(current)", directoryHint: .isDirectory), step)
        }
    }

    /// What is removed once everything else moved.
    var leftovers: [URL] {
        [library.appending(path: "Caches/\(earlier)", directoryHint: .isDirectory),
         library.appending(path: "Saved Application State/\(earlier).savedState", directoryHint: .isDirectory)]
    }

    /// Whether a copy of the app under `identifier` is running.
    static func isRunning(_ identifier: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty
    }

    /// Waits up to `limit` for every copy of the app under the earlier identifier to quit, as the launch does
    /// before taking the library's locks. Returns whether none is running.
    func waitForEarlierApp(limit: Duration = .seconds(5), isRunning: (String) -> Bool = IdentifierMove.isRunning) -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        while isRunning(earlier) {
            guard clock.now < deadline else { return false }
            // Before the first window: the launch has nothing else to do meanwhile.
            Thread.sleep(forTimeInterval: 0.1)
        }
        return true
    }

    /// Runs the move; see the type. Throws `earlierAppRunning` while a copy of the app under the earlier identifier
    /// runs, `conflictingAppData` when both identifiers hold data, and `database` when the file system refuses a
    /// step. Nothing has moved past the last completed step.
    func run(preferences: PreferenceDomains = SystemPreferenceDomains(), isRunning: (String) -> Bool = IdentifierMove.isRunning,
             afterStep: ((Step) -> CoreError?)? = nil) throws(CoreError) {
        func stop(_ step: Step) throws(CoreError) {
            if let error = afterStep?(step) { throw error }
        }
        if isRunning(earlier) { throw .earlierAppRunning(earlier) }
        let moves = folders.filter { exists($0.earlier) }
        if let both = moves.first(where: { holdsData($0.current) }) {
            throw .conflictingAppData([path(both.earlier), path(both.current)])
        }
        for move in moves {
            // An empty folder under the current name, such as one an earlier launch that stopped before this step
            // left, holds nothing to keep.
            if exists(move.current) {
                do { try FileManager.default.removeItem(at: move.current) } catch {
                    throw .database(code: EIO, message: "cannot remove the empty \(path(move.current)): \(error.localizedDescription)")
                }
            }
            guard Darwin.rename(path(move.earlier), path(move.current)) == 0 else {
                let code = errno
                throw .database(code: code, message: "cannot rename \(path(move.earlier)) to \(path(move.current)): \(String(cString: strerror(code)))")
            }
            try LibraryRename.fullSync(move.current.deletingLastPathComponent())
            try stop(move.step)
        }

        if let earlierValues = preferences.domain(earlier) {
            let currentValues = preferences.domain(current) ?? [:]
            // A key the current build already saved is its own; only what it lacks comes over.
            let missing = earlierValues.filter { currentValues[$0.key] == nil }
            if !missing.isEmpty { preferences.setDomain(currentValues.merging(missing) { kept, _ in kept }, named: current) }
            try stop(.copiedPreferences)
            preferences.removeDomain(earlier)
            try stop(.removedEarlierPreferences)
        }

        for leftover in leftovers where exists(leftover) {
            // Rebuilt on their own; one that cannot go now goes on a later launch.
            try? FileManager.default.removeItem(at: leftover)
        }
        try stop(.removedCaches)
    }

    /// Whether `folder` holds any file, at any depth.
    private func holdsData(_ folder: URL) -> Bool {
        guard exists(folder) else { return false }
        guard let items = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) else { return true }
        for case let item as URL in items where (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
            return true
        }
        return false
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: path(url)) }

    private func path(_ url: URL) -> String {
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

/// An app's preferences, by domain (its bundle identifier).
protocol PreferenceDomains {
    func domain(_ name: String) -> [String: Any]?
    /// Saves `values` as the whole domain and waits until macOS has written it.
    func setDomain(_ values: [String: Any], named name: String)
    /// Removes the domain and waits until macOS has written that.
    func removeDomain(_ name: String)
}

/// The account's real preferences, through `cfprefsd`, which keeps them under the account's own home.
struct SystemPreferenceDomains: PreferenceDomains {
    func domain(_ name: String) -> [String: Any]? {
        CFPreferencesAppSynchronize(name as CFString)
        return UserDefaults.standard.persistentDomain(forName: name)
    }

    func setDomain(_ values: [String: Any], named name: String) {
        UserDefaults.standard.setPersistentDomain(values, forName: name)
        CFPreferencesAppSynchronize(name as CFString)
    }

    func removeDomain(_ name: String) {
        UserDefaults.standard.removePersistentDomain(forName: name)
        CFPreferencesAppSynchronize(name as CFString)
    }
}
