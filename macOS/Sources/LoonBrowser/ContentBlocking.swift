// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore
import WebKit

/// The built-in ad and tracker blocker: one WebKit content rule list, made at build time from EasyList and
/// EasyPrivacy (`scripts/filter-lists-to-content-rules.py`), compiled once per list version and added to every
/// browser and web app page of every profile. Nothing is fetched at run time.
///
/// The app ships the list's JSON compressed with LZMA (xz) as `ContentRules/<digest>.json.xz`, the digest being the
/// first 24 hex digits of the JSON's SHA-256 (`scripts/build-macos.sh`). The compiled list is stored under that digest,
/// so a launch that finds it compiled never reads the file, and one that does not decompresses it only to compile.
///
/// Each page has its own `WKUserContentController` (`BrowserProfile.makeUserContentController`), so the list can be
/// left off one page whose site a person allowed while it stays on every other: WebKit applies a list to every page
/// sharing a controller, and an exception in one list cannot cancel the rules of another, so a shared controller
/// would need the whole list compiled again for each allowed site.
@MainActor
final class ContentBlocking {
    enum Status: Equatable {
        /// This build carries no list (a source copy built without one, or a test that gives none).
        case unavailable
        /// The list is being looked up, or decompressed and compiled; pages opened meanwhile are not blocked.
        case preparing
        case ready
        case failed(String)
    }

    private(set) var status: Status
    /// Whether blocking is on for every profile (View > Block Ads and Trackers).
    private(set) var isEnabled: Bool
    /// How long the last compile took; nil when the list came compiled from an earlier launch.
    private(set) var compileDuration: Duration?

    private let rules: URL?
    /// The identifier the compiled list is stored under: the prefix and the digest that names `rules`.
    private let identifier: String?
    private let storeDirectory: URL
    private var list: WKContentRuleList?
    private var preparation: Task<Void, Never>?
    private let pages = NSHashTable<Page>.weakObjects()
    /// Test seam: awaited just before a compile starts, so a test can hold the list in preparation.
    var beforeCompile: (@MainActor () async -> Void)?
    /// Whether a person allowed ads on a site in a profile.
    private let isAllowed: (ProfileID, String) -> Bool

    nonisolated static let identifierPrefix = "loon-content-rules-"

    /// - Parameter rules: the content rule list's compressed JSON, named `<digest>.json.xz`; nil when this build has none.
    /// - Parameter storeDirectory: where WebKit keeps the compiled list.
    init(rules: URL?, storeDirectory: URL, isEnabled: Bool, isAllowed: @escaping (ProfileID, String) -> Bool) {
        self.rules = rules
        identifier = rules.map { Self.identifierPrefix + $0.lastPathComponent.prefix { $0 != "." } }
        self.storeDirectory = storeDirectory
        self.isEnabled = isEnabled
        self.isAllowed = isAllowed
        status = rules == nil ? .unavailable : .preparing
    }

    /// Finds the list compiled by an earlier launch, or decompresses and compiles it, off the main thread. Pages that
    /// exist meanwhile get the list as soon as it is ready; their loads before then are not blocked.
    @discardableResult
    func prepare() -> Task<Void, Never> {
        if let preparation { return preparation }
        let task = Task { @MainActor [weak self] in
            guard let self, let rules, let identifier else { return }
            do {
                try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
                guard let store = WKContentRuleListStore(url: storeDirectory) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                if let found = try? await store.contentRuleList(forIdentifier: identifier) {
                    finish(found)
                } else {
                    await beforeCompile?()
                    let json = try await Task.detached(priority: .utility) {
                        let data = try NSData(contentsOf: rules, options: .mappedIfSafe).decompressed(using: .lzma) as Data
                        return String(decoding: data, as: UTF8.self)
                    }.value
                    let started = ContinuousClock.now
                    let compile = FlowTrace.begin("ContentRulesCompile")
                    // WebKit parses the JSON here, on the main thread (about 175 ms for the shipped list), then
                    // compiles on its own queue (several seconds) and answers here.
                    let compiled: WKContentRuleList?
                    do {
                        defer { FlowTrace.end(compile) }
                        compiled = try await store.compileContentRuleList(forIdentifier: identifier,
                                                                              encodedContentRuleList: json)
                    }
                    compileDuration = ContinuousClock.now - started
                    guard let compiled else { throw CocoaError(.fileReadCorruptFile) }
                    finish(compiled)
                }
                // Lists of earlier builds are not used again.
                for stale in await store.availableIdentifiers() ?? []
                where stale.hasPrefix(Self.identifierPrefix) && stale != identifier {
                    try? await store.removeContentRuleList(forIdentifier: stale)
                }
            } catch {
                status = .failed(error.localizedDescription)
            }
        }
        preparation = task
        return task
    }

    private func finish(_ compiled: WKContentRuleList) {
        list = compiled
        status = .ready
        for page in pages.allObjects { apply(page) }
    }

    /// Turns blocking on or off for every page, from each page's next load on.
    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        for page in pages.allObjects { apply(page) }
    }

    /// A person allowed or blocked ads on `site` in `profile`: every page there showing that site follows.
    func siteChanged(_ site: String, in profile: ProfileID) {
        for page in pages.allObjects where page.profile == profile && page.site == site { apply(page) }
    }

    /// Starts following one page's controller. `allows` answers whether its site is allowed in place of the blocker's
    /// own lookup, for a page whose profile's choices are kept elsewhere.
    func page(_ controller: WKUserContentController, in profile: ProfileID, allows: ((String) -> Bool)? = nil) -> Page {
        let page = Page(controller: controller, profile: profile, allows: allows, owner: self)
        pages.add(page)
        return page
    }

    /// Whether `page` is blocked for the site it shows.
    private func blocks(_ page: Page) -> Bool {
        guard isEnabled, list != nil else { return false }
        guard let site = page.site else { return true }
        return !(page.allows?(site) ?? isAllowed(page.profile, site))
    }

    fileprivate func apply(_ page: Page) {
        page.setList(blocks(page) ? list : nil)
    }

    /// One page's share of the blocker: its own controller, which carries the list unless the site it shows is
    /// allowed or blocking is off.
    @MainActor
    final class Page {
        let profile: ProfileID
        fileprivate let allows: ((String) -> Bool)?
        /// The site the page shows or is about to show.
        private(set) var site: String?
        private weak var controller: WKUserContentController?
        private weak var owner: ContentBlocking?
        private var added: WKContentRuleList?

        fileprivate init(controller: WKUserContentController, profile: ProfileID, allows: ((String) -> Bool)?,
                         owner: ContentBlocking) {
            self.controller = controller
            self.profile = profile
            self.allows = allows
            self.owner = owner
            owner.apply(self)
        }

        /// Called as a main-frame navigation is allowed and again at its commit, so the list is right before the
        /// page's own loads start, also after a redirect to another site.
        func show(_ url: URL?) {
            let next = PageZoom.site(of: url)
            guard next != site else { return }
            site = next
            owner?.apply(self)
        }

        fileprivate func setList(_ list: WKContentRuleList?) {
            guard list !== added, let controller else { return }
            if let added { controller.remove(added) }
            if let list { controller.add(list) }
            added = list
        }
    }
}
