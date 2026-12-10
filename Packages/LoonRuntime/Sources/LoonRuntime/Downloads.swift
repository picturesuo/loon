// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

// The downloads core: machine 7 of docs/state-machines.md, one value per download, hosted by DownloadCenter,
// which does the file and WebKit work its effects ask for. Rows D1 to D12 of the target table are cited at
// each branch. A finished, failed or cancelled download absorbs every later event, except that a late request
// for a destination is answered with nil, so nothing WebKit reports after the end writes a file.

public enum DownloadPhase: Hashable, Sendable {
    /// Adopted from a page; WebKit has not asked where to write yet.
    case adopted
    /// Writing into the hidden partial file.
    case writing(partial: URL)
    /// Saved and quarantined under its final name.
    case finished(URL)
    case failed(String)
    case cancelled

    public var isTerminal: Bool {
        switch self {
        case .adopted, .writing: false
        case .finished, .failed, .cancelled: true
        }
    }
}

public struct DownloadItem: Hashable, Sendable {
    public let id: UUID
    public var phase: DownloadPhase
    public var progress: Double
    public var endedAt: Date?

    public init(id: UUID, phase: DownloadPhase = .adopted, progress: Double = 0, endedAt: Date? = nil) {
        self.id = id
        self.phase = phase
        self.progress = progress
        self.endedAt = endedAt
    }
}

public enum DownloadEvent: Hashable, Sendable {
    /// WebKit asks where to write; the host chose the hidden partial path.
    case destinationRequested(partial: URL)
    case progress(Double)
    /// WebKit wrote the whole file; the host chose the unique final name.
    case finished(destination: URL, at: Date)
    case failed(String, at: Date)
    case cancel(at: Date)
}

public enum DownloadEffect: Hashable, Sendable {
    /// The answer to WebKit's destination request; nil refuses it.
    case answerDestination(URL?)
    case cancelWebKit
    case deleteFile(URL)
    case moveAndQuarantine(from: URL, to: URL)
    /// Tell the windows the item changed.
    case changed
}

/// What a row of the downloads panel draws its icon from: rebuilt whenever it changes.
public struct RowKey: Hashable, Sendable {
    public let id: UUID
    public let phase: DownloadPhase
    public init(id: UUID, phase: DownloadPhase) {
        self.id = id
        self.phase = phase
    }
}

public enum DownloadsCore {
    public static func reduce(_ state: DownloadItem, _ event: DownloadEvent) -> (DownloadItem, [DownloadEffect]) {
        var next = state
        if state.phase.isTerminal {
            // D1: a late request after the end is refused, so WebKit writes nothing; D2: everything else is ignored.
            if case .destinationRequested = event { return (state, [.answerDestination(nil)]) }
            return (state, [])
        }
        switch (state.phase, event) {
        case (.adopted, .destinationRequested(let partial)):
            // D3.
            next.phase = .writing(partial: partial)
            return (next, [.answerDestination(partial), .changed])
        case (.writing, .destinationRequested):
            // D4: WebKit asks once; a second request is refused and the first file stays the one.
            return (state, [.answerDestination(nil)])
        case (_, .progress(let fraction)):
            // D5.
            next.progress = min(max(fraction, state.progress), 1)
            return (next, next == state ? [] : [.changed])
        case (.writing(let partial), .finished(let destination, let at)):
            // D6: the host moves the partial to its name and quarantines it; if that fails it keeps D9 instead.
            next.phase = .finished(destination)
            next.progress = 1
            next.endedAt = at
            return (next, [.moveAndQuarantine(from: partial, to: destination), .changed])
        case (.adopted, .finished(_, let at)):
            // D7: WebKit finished without ever asking where to write: there is no file.
            next.phase = .failed("The download ended before it was saved")
            next.endedAt = at
            return (next, [.changed])
        case (.adopted, .failed(let reason, let at)):
            // D8.
            next.phase = .failed(reason)
            next.endedAt = at
            return (next, [.changed])
        case (.writing(let partial), .failed(let reason, let at)):
            // D9: the partial file goes with the failure.
            next.phase = .failed(reason)
            next.endedAt = at
            return (next, [.deleteFile(partial), .changed])
        case (.adopted, .cancel(let at)):
            // D10.
            next.phase = .cancelled
            next.endedAt = at
            return (next, [.cancelWebKit, .changed])
        case (.writing(let partial), .cancel(let at)):
            // D11: WebKit stops, and the partial file goes.
            next.phase = .cancelled
            next.endedAt = at
            return (next, [.cancelWebKit, .deleteFile(partial), .changed])
        default:
            // D12: every pair not listed (none today for a non-terminal phase) leaves the item as it is.
            return (state, [])
        }
    }

    public static func rowKey(_ state: DownloadItem) -> RowKey { RowKey(id: state.id, phase: state.phase) }
}
