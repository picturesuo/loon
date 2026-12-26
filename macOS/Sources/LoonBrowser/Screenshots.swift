// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CoreServices
import Foundation

/// A screenshot macOS saved while Loon runs, in the folder macOS saves screenshots to. It was taken outside any
/// profile, so every profile's File Library lists it, with that profile's downloads and page captures. Like them it
/// is listed for the session only.
struct Screenshot: Identifiable, Equatable {
    let id = UUID()
    /// Where it is now: renaming it in its folder moves it here rather than listing it twice.
    var file: URL
    let takenAt: Date
}

/// Where macOS saves screenshots: the folder chosen under Options > Save to in the Screenshot app, kept as
/// `location` in the `com.apple.screencapture` defaults, or the Desktop when none was chosen.
///
/// The Desktop is the signed-in account's. macOS saves there whatever home folder this process was started with,
/// and a launcher can start Loon with another (`CFFIXED_USER_HOME` moves Foundation's home, though not the
/// defaults), so Foundation's home is asked only when the account's cannot be read.
enum ScreenshotLocation {
    static let defaultsDomain = "com.apple.screencapture"

    static func folder(defaults: UserDefaults? = UserDefaults(suiteName: defaultsDomain),
                       home: URL = IdentifierMove.accountHome ?? FileManager.default.homeDirectoryForCurrentUser) -> URL {
        guard let path = defaults?.string(forKey: "location")?.trimmingCharacters(in: .whitespaces), !path.isEmpty else {
            return home.appending(path: "Desktop", directoryHint: .isDirectory)
        }
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home.appending(path: String(path.dropFirst(2)), directoryHint: .isDirectory) }
        return URL(filePath: path, directoryHint: .isDirectory)
    }
}

/// Finds the screenshots macOS saves into one folder from the time it starts. macOS marks every screenshot with the
/// Spotlight attribute `kMDItemIsScreenCapture`, which it keeps on the file as an extended attribute; other files in
/// the folder, and screenshots taken before the watch began, are passed over. A screenshot it already reported that
/// is renamed in the folder is reported as moved, by its file system identity.
///
/// The folder is watched with FSEvents file events, which also report a change of a file's extended attributes, so
/// a marker set after the file lands is still seen. Every look at the folder runs on the watcher's own queue: the
/// first look into a protected folder such as the Desktop waits there until the person answers macOS's request for
/// access, and a refusal lists nothing.
final class ScreenshotWatcher: @unchecked Sendable {
    enum Event: Equatable, Sendable {
        case taken(URL, at: Date)
        case moved(from: URL, to: URL)
    }

    /// The extended attribute macOS stores `kMDItemIsScreenCapture` in, as a binary property list holding true.
    static let markerAttribute = "com.apple.metadata:kMDItemIsScreenCapture"

    private let since: Date
    private let onEvent: @MainActor @Sendable (Event) -> Void
    private let queue = DispatchQueue(label: "Loon.ScreenshotWatcher")
    // Only touched on `queue`.
    private var folder: URL?
    private var stream: FSEventStreamRef?
    private var reported: [UInt64: URL] = [:]
    private var lastLookStarted: Date?

    /// `onEvent` is called on the main actor, in the order the screenshots were found.
    init(since: Date = Date(), onEvent: @escaping @MainActor @Sendable (Event) -> Void) {
        self.since = since
        self.onEvent = onEvent
    }

    /// Watches `folder` from now on, in place of any folder watched before, and looks in it once.
    func watch(_ folder: URL) {
        queue.async { [self] in
            let path = folder.standardizedFileURL.path(percentEncoded: false)
            guard path != self.folder?.path(percentEncoded: false) || stream == nil else { return }
            stopStream()
            self.folder = folder.standardizedFileURL
            startStream(path: path)
            scan()
        }
    }

    /// When the watcher last began to look in the folder, for tests: a file made before then was in that look.
    var lastLook: Date? { queue.sync { lastLookStarted } }

    /// Stops watching. Returns once no further event can be delivered from the folder.
    func stop() {
        queue.sync { stopStream() }
    }

    private func startStream(path: String) {
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            // The stream keeps the watcher alive until it is invalidated in `stopStream`.
            retain: { info in info.map { UnsafeRawPointer(Unmanaged<ScreenshotWatcher>.fromOpaque($0).retain().toOpaque()) } },
            release: { info in info.map { Unmanaged<ScreenshotWatcher>.fromOpaque($0).release() } },
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<ScreenshotWatcher>.fromOpaque(info).takeUnretainedValue().scan()
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
                                             | kFSEventStreamCreateFlagWatchRoot)
        guard let stream = FSEventStreamCreate(nil, callback, &context, [path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.1, flags) else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        self.stream = stream
    }

    private func stopStream() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func scan() {
        guard let folder else { return }
        lastLookStarted = Date()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .creationDateKey, .fileIdentifierKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                                          options: [.skipsHiddenFiles]) else { return }
        var found: [(file: URL, created: Date, identity: UInt64)] = []
        for entry in entries {
            guard let values = try? entry.resourceValues(forKeys: keys), values.isRegularFile == true,
                  let created = values.creationDate, created >= since, let identity = values.fileIdentifier else { continue }
            found.append((entry, created, identity))
        }
        var events: [Event] = []
        for (file, created, identity) in found.sorted(by: { $0.created < $1.created }) {
            if let known = reported[identity] {
                guard known.path(percentEncoded: false) != file.path(percentEncoded: false) else { continue }
                reported[identity] = file
                events.append(.moved(from: known, to: file))
            } else if Self.isScreenshot(file) {
                reported[identity] = file
                events.append(.taken(file, at: created))
            }
        }
        guard !events.isEmpty else { return }
        let delivered = events, onEvent = onEvent
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                for event in delivered { onEvent(event) }
            }
        }
    }

    /// Whether macOS marked the file as a screenshot.
    static func isScreenshot(_ file: URL) -> Bool {
        let path = file.path(percentEncoded: false)
        let size = getxattr(path, markerAttribute, nil, 0, 0, 0)
        guard size > 0, size <= 1024 else { return false }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(path, markerAttribute, $0.baseAddress, size, 0, 0) }
        guard read == size, let value = try? PropertyListSerialization.propertyList(from: data, format: nil) else { return false }
        return (value as? Bool) == true
    }
}
