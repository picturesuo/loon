// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonChromium
import LoonCore
import LoonRuntime
import WebKit

/// The hidden file one download writes into, named with that download. What a stopped download left is removed only
/// through `DownloadCenter.removeLeftover`, which reads the owner from here, never from the download current then.
struct PartialFile: Hashable, Sendable {
    let url: URL
    /// The id of the download (`DownloadCenter.Item.id`) the path was given to.
    let owner: UUID
}

/// Owns every download, WebKit's `WKDownload`s and Chromium's alike: writes into a hidden partial file inside the
/// caller-chosen directory, then moves the finished file to a safe, unique name and marks it
/// as quarantined. Incomplete or unquarantined files never appear under their real name.
@MainActor
public final class DownloadCenter: NSObject {
    @MainActor public final class Item: Identifiable {
        public enum State: Equatable, Sendable { case inProgress, finished, failed(String), cancelled }

        public let id: UUID
        /// The profile of the tab that started the download, fixed when the download is adopted.
        /// Moving or closing the tab, or switching a window to another profile, never changes it.
        public let profileID: ProfileID
        public internal(set) var filename: String
        public internal(set) var sourceURL: URL?
        public internal(set) var pageURL: URL?
        /// A private window's download, whose saved file does not say where it came from.
        let isPrivate: Bool
        /// Its phase, progress and end, as LoonRuntime's `DownloadsCore` keeps them (machine 7 of
        /// docs/state-machines.md). Changed only through `DownloadCenter.send`, and directly by tests.
        var core: DownloadItem
        public var state: State {
            switch core.phase {
            case .adopted, .writing: .inProgress
            case .finished: .finished
            case .failed(let reason): .failed(reason)
            case .cancelled: .cancelled
            }
        }
        /// The finished file. Set only once the download completed and was quarantined.
        public var destination: URL? { if case .finished(let file) = core.phase { file } else { nil } }
        /// The hidden file the engine writes into while the download runs.
        var partial: PartialFile? {
            if case .writing(let url) = core.phase { PartialFile(url: url, owner: id) } else { nil }
        }
        public var progress: Double { core.progress }
        /// When the download was adopted, and when it finished, failed or was cancelled.
        public let startedAt = Date()
        public var endedAt: Date? { core.endedAt }
        /// What the panel's row draws its icon from.
        public var rowKey: RowKey { DownloadsCore.rowKey(core) }
        /// The engine's own download.
        enum Transfer {
            case webkit(WKDownload)
            /// Chromium's download identifier (`LCDownloads`).
            case chromium(UInt32)
        }
        let transfer: Transfer
        var webKitDownload: WKDownload? { if case .webkit(let download) = transfer { download } else { nil } }
        var progressObservation: NSKeyValueObservation?

        init(transfer: Transfer, profileID: ProfileID, sourceURL: URL?, pageURL: URL?, isPrivate: Bool = false) {
            let id = UUID()
            self.id = id
            self.core = DownloadItem(id: id)
            self.transfer = transfer
            self.profileID = profileID
            self.filename = sourceURL?.lastPathComponent ?? "download"
            self.sourceURL = sourceURL
            self.pageURL = pageURL
            self.isPrivate = isPrivate
        }
    }

    /// Where finished files go. Created on demand.
    public let directory: URL
    public private(set) var items: [Item] = []
    /// Called on the main actor whenever an item is added or changes state.
    public var onChange: ((Item) -> Void)?
    /// Test seam: replaces the system write of the record built for a finished download (the file
    /// and `quarantineProperties`), so tests never add records to the system's LaunchServices
    /// quarantine database.
    var quarantineWriteOverride: ((URL, [String: Any]) throws -> Void)?
    private let stops = DownloadStops()

    public init(directory: URL) {
        self.directory = directory
    }

    @discardableResult
    func adopt(_ download: WKDownload, profileID: ProfileID, pageURL: URL?, isPrivate: Bool = false) -> Item {
        let item = Item(transfer: .webkit(download), profileID: profileID, sourceURL: download.originalRequest?.url,
                        pageURL: pageURL, isPrivate: isPrivate)
        items.append(item)
        download.delegate = self
        let id = item.id
        item.progressObservation = download.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
            let fraction = progress.fractionCompleted
            Task { @MainActor in
                guard let self, let item = self.items.first(where: { $0.id == id }) else { return }
                self.send(.progress(fraction), to: item)
            }
        }
        onChange?(item)
        return item
    }

    /// The items one profile's windows list, oldest first. The folder is shared by every
    /// profile, so this is a view filter and not a disk boundary.
    public func items(for profileID: ProfileID) -> [Item] {
        items.filter { $0.profileID == profileID }
    }

    public func cancel(_ item: Item) {
        send(.cancel(at: Date()), to: item)
    }

    /// The downloads still running, oldest first.
    public var running: [Item] { items.filter { $0.state == .inProgress } }

    /// Cancels every running download before a quit, and calls `done` once WebKit has stopped each one and what it
    /// left in the folder is removed: a process that ended sooner would leave the hidden partial files behind for
    /// good, since nothing looks for them at the next launch. `done` runs after `patience` at the latest, so a WebKit
    /// that never answers cannot keep Loon from quitting, and never before this returns, so the caller can tell
    /// AppKit to wait for it first.
    func cancelAll(patience: Duration = .seconds(5), then done: @escaping @MainActor () -> Void) {
        running.forEach(cancel)
        Task { @MainActor [stops] in
            stops.wait(then: done)
            try? await Task.sleep(for: patience)
            stops.goOn()
        }
    }

    func item(for download: WKDownload) -> Item? {
        items.first { if case .webkit(let transfer) = $0.transfer { transfer === download } else { false } }
    }

    /// Adopts a download Chromium is about to start and returns the hidden partial file it should write into, or
    /// nil to refuse it. Chromium hands over the file name it would use; the rest is as for WebKit's downloads.
    func adoptChromium(_ identifier: UInt32, sourceURL: URL?, suggestedFilename: String, profileID: ProfileID,
                       pageURL: URL?) -> Item? {
        let item = Item(transfer: .chromium(identifier), profileID: profileID, sourceURL: sourceURL, pageURL: pageURL)
        items.append(item)
        onChange?(item)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            send(.failed(error.localizedDescription, at: Date()), to: item)
            return nil
        }
        item.filename = DownloadFilename.sanitize(suggestedFilename)
        let partial = DownloadFilename.uniqueDestination(for: ".\(item.filename).loondownload", in: directory)
        guard send(.destinationRequested(partial: partial), to: item) != nil else { return nil }
        let id = item.id
        LCDownloads.observe(identifier) { [weak self] update in
            guard let self, let item = self.items.first(where: { $0.id == id }) else { return }
            self.chromiumDownload(item, changed: update)
        }
        return item
    }

    private func chromiumDownload(_ item: Item, changed update: LCDownloadUpdate) {
        if update.isComplete {
            let destination = item.core.phase.isTerminal ? directory
                : DownloadFilename.uniqueDestination(for: item.filename, in: directory)
            send(.finished(destination: destination, at: Date()), to: item)
        } else if update.isCanceled || update.isInterrupted {
            // A cancel Loon asked for already ended the item; this one came from Chromium.
            send(.failed(update.isCanceled ? "The download was cancelled." : "The download was interrupted.",
                         at: Date()), to: item)
            if !update.fullPath.isEmpty {
                removeLeftover(PartialFile(url: URL(filePath: update.fullPath), owner: item.id))
            }
        } else if update.totalBytes > 0 {
            send(.progress(Double(update.receivedBytes) / Double(update.totalBytes)), to: item)
        }
    }

    /// Runs one event through the item's core and does the work its effects ask for. Returns the answer to a
    /// destination request, if the event was one.
    @discardableResult
    private func send(_ event: DownloadEvent, to item: Item) -> URL? {
        let before = item.core
        let (next, effects) = DownloadsCore.reduce(before, event)
        item.core = next
        var answer: URL?
        for effect in effects {
            switch effect {
            case .answerDestination(let url):
                answer = url
            case .cancelWebKit:
                // WebKit may still flush bytes into the partial file while it stops; remove what it leaves.
                let partial = item.partial ?? {
                    if case .writing(let url) = before.phase { PartialFile(url: url, owner: item.id) } else { nil }
                }()
                let removePartial: @MainActor () -> Void = { [weak self] in
                    if let partial { self?.removeLeftover(partial) }
                }
                switch item.transfer {
                case .webkit(let download):
                    stops.began()
                    download.cancel { [stops] _ in
                        Task { @MainActor in
                            removePartial()
                            stops.ended()
                        }
                    }
                case .chromium(let identifier):
                    LCDownloads.cancel(identifier)
                    removePartial()
                }
            case .deleteFile(let file):
                try? FileManager.default.removeItem(at: file)
            case .moveAndQuarantine(let partial, let destination):
                do {
                    try moveAndQuarantine(partial, to: destination, for: item)
                } catch {
                    // The save failed, so the failure is what happened instead of the finish.
                    item.core = before
                    return send(.failed("Could not save the file: \(error.localizedDescription)", at: Date()), to: item)
                }
            case .changed:
                onChange?(item)
            }
        }
        return answer
    }

    /// Removes what `file`'s download left behind, unless another download now writes to the same path: one started
    /// after a cancel may be given that path once it is free, and its file must stay.
    private func removeLeftover(_ file: PartialFile) {
        guard !items.contains(where: { $0.id != file.owner && $0.partial?.url == file.url }) else { return }
        try? FileManager.default.removeItem(at: file.url)
    }

    /// Moves a finished partial file to its name and quarantines it; a file that cannot be quarantined is not
    /// handed to the person.
    private func moveAndQuarantine(_ partial: URL, to destination: URL, for item: Item) throws {
        // The rename detaches the file from WebKit's own late bookkeeping on the partial path.
        try FileManager.default.moveItem(at: partial, to: destination)
        do {
            let properties = Self.quarantineProperties(sourceURL: item.isPrivate ? nil : item.sourceURL,
                                                       pageURL: item.isPrivate ? nil : item.pageURL)
            if let override = quarantineWriteOverride {
                try override(destination, properties)
            } else {
                try Self.quarantine(destination, properties: properties)
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        item.filename = destination.lastPathComponent
    }

    /// The `com.apple.quarantine` record written for a finished download. The source and page URLs
    /// name where the file came from for Gatekeeper, but their `user:password@` credentials are
    /// stripped so the record never persists them. Only web URLs are recorded.
    nonisolated static func quarantineProperties(sourceURL: URL?, pageURL: URL?) -> [String: Any] {
        var properties: [String: Any] = [
            kLSQuarantineAgentNameKey as String: "Loon",
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
        ]
        if let sourceURL, sourceURL.scheme == "http" || sourceURL.scheme == "https" {
            properties[kLSQuarantineDataURLKey as String] = sourceURL.removingUserInfo
        }
        if let pageURL, pageURL.scheme == "http" || pageURL.scheme == "https" {
            properties[kLSQuarantineOriginURLKey as String] = pageURL.removingUserInfo
        }
        return properties
    }

    /// Sets `com.apple.quarantine` so Gatekeeper treats the file as downloaded from the web.
    nonisolated static func quarantine(_ file: URL, properties: [String: Any]) throws {
        // WebKit's sandboxed network process leaves a generic "sandboxed" record; replace it with
        // a web-download record that names Loon and the source.
        var target = file
        if (try? target.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties != nil {
            removexattr(target.path(percentEncoded: false), "com.apple.quarantine", 0)
        }
        var values = URLResourceValues()
        values.quarantineProperties = properties
        try target.setResourceValues(values)
        target.removeAllCachedResourceValues()
        let written = try target.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
        guard written?[kLSQuarantineAgentNameKey as String] as? String == "Loon" else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

extension DownloadCenter: WKDownloadDelegate {
    public func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                         suggestedFilename: String) async -> URL? {
        guard let item = item(for: download) else { return nil }
        // Only a download that has not been told where to write yet gets a file; a late request is refused.
        guard item.core.phase == .adopted else { return send(.destinationRequested(partial: directory), to: item) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            send(.failed(error.localizedDescription, at: Date()), to: item)
            return nil
        }
        item.filename = DownloadFilename.sanitize(suggestedFilename)
        if let url = response.url { item.sourceURL = url }
        let partial = DownloadFilename.uniqueDestination(for: ".\(item.filename).loondownload", in: directory)
        return send(.destinationRequested(partial: partial), to: item)
    }

    public func downloadDidFinish(_ download: WKDownload) {
        guard let item = item(for: download) else { return }
        item.progressObservation = nil
        let destination = item.core.phase.isTerminal ? directory : DownloadFilename.uniqueDestination(for: item.filename, in: directory)
        send(.finished(destination: destination, at: Date()), to: item)
    }

    public func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let item = item(for: download) else { return }
        item.progressObservation = nil
        send(.failed(error.localizedDescription, at: Date()), to: item)
    }
}

/// The cancelled downloads WebKit is still stopping, which end in any order, and the quit held back until all have.
@MainActor
final class DownloadStops {
    private var inFlight = 0
    private var held: (@MainActor () -> Void)?

    func began() { inFlight += 1 }

    func ended() {
        inFlight -= 1
        if inFlight == 0 { goOn() }
    }

    /// Runs `done` once nothing is still stopping, which may be now.
    func wait(then done: @escaping @MainActor () -> Void) {
        held = done
        if inFlight == 0 { goOn() }
    }

    /// Runs what is held, once: the last download stopped, or the wait for it ran out.
    func goOn() {
        let done = held
        held = nil
        done?()
    }
}
