// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore
import LoonWebKit
import WebKit

/// The app's library: Loon's store format in this app's own file. It holds the page to open at the next launch,
/// and its profile names the WebKit data store the sign-ins live in.
@MainActor
final class LivingLibrary {
    let store: LoonStore
    let dataStore: WKWebsiteDataStore

    init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        store = try LoonStore(url: url)
        dataStore = WKWebsiteDataStore(forIdentifier: store.state.selectedProfile.id.rawValue)
    }

    var addressInput: AddressInput { AddressInput(engine: store.searchEngine(for: store.state.selectedProfile.id)) }

    private var tab: Node? { store.state.children(of: .temporary(store.state.selectedSpaceID)).first }
    var lastPage: URL? { tab?.url }

    func record(_ url: URL, title: String) {
        guard AddressInput.isWebAddress(url) else { return }
        let command: Command = tab.map { .updatePage($0.id, url: url, title: title) }
            ?? .openTab(url: url, title: title, at: Location(.temporary(store.state.selectedSpaceID)))
        do { _ = try store.perform(command) } catch {
            NSLog("The page to reopen was not saved: %@", String(describing: error))
        }
    }

    func makePage() -> LivingPage { LivingPage(WebKitPage.makeConfiguration(dataStore: dataStore)) }
}
