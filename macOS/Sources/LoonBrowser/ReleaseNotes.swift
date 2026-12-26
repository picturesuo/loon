// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Build-owned text only: no URLs, scripts, update feed or network requests.
struct ReleaseNotes: Codable, Equatable {
    let id: String
    let title: String
    let body: String

    static func load(_ url: URL?) -> Self? {
        guard let url, let data = try? Data(contentsOf: url),
              let notes = try? JSONDecoder().decode(Self.self, from: data),
              [notes.id, notes.title, notes.body].allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
        return notes
    }
}

@MainActor
final class BuildNews {
    let notes: ReleaseNotes?
    private(set) var announces = false

    init(resource: URL?, directory: URL) {
        notes = ReleaseNotes.load(resource)
        guard let notes else { return }
        let marker = directory.appending(path: "SeenReleaseNotesID")
        let previous = try? String(contentsOf: marker, encoding: .utf8)
        guard previous != notes.id else { return }
        // First install (including first version with notes) seeds silently. Mark at launch
        // so quitting before clicking does not repeat the notice on the same build.
        do {
            try notes.id.write(to: marker, atomically: true, encoding: .utf8)
            announces = previous != nil
        } catch { /* An unwritable library must not repeatedly announce. Help still works. */ }
    }
    func dismiss() { announces = false }
}

extension BrowserApplication {
    func dismissNews() {
        news.dismiss()
        windows.forEach { $0.sidebar.updateFooter() }
    }

    func presentNews(in window: NSWindow?) {
        guard let notes = news.notes else { return }
        dismissNews()
        let alert = NSAlert()
        alert.messageText = notes.title
        alert.informativeText = notes.body
        alert.addButton(withTitle: "Done")
        guard !isHidden else { return }
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }
}
