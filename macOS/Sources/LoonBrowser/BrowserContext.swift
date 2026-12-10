// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Services one profile's tabs share: the profile itself, the app-wide downloads and address
/// resolution, and the profile's own site-permission memory.
@MainActor
public final class BrowserContext {
    public enum PromptPolicy: Sendable {
        /// Ask the person through in-tab prompts (normal use and hidden UI tests).
        case ask
        /// Answer every page question with its least-privileged response (background checks).
        case denyAll
    }

    public let profile: BrowserProfile
    let favoriteIcons: FavoriteIcons
    /// Short names for this profile's rows, kept in memory for the session.
    let displayNames = DisplayNames()
    var documentMayShowIcon: (BrowserTab) -> Void = { _ in }
    var documentDidFinish: (BrowserTab) -> Void = { _ in }
    public let downloads: DownloadCenter
    public var addressInput: AddressInput
    public var promptPolicy: PromptPolicy
    /// The app's ad and tracker blocker; nil in a context made outside an application.
    var contentBlocking: ContentBlocking?
    /// Whether ads are allowed on a site for this context's pages, when its profile's allowed sites are not in the
    /// library the blocker reads (a private window's); nil asks the blocker.
    var adsAllowed: ((String) -> Bool)?
    /// The zoom remembered for a site (see `PageZoom.site(of:)`) in this profile; nil is actual size.
    var rememberedZoom: (String) -> Double? = { _ in nil }
    /// Writes a page's committed URL and title on its node (the page lifecycle's `.record` effect).
    var record: (BrowserTab, URL, String) -> Void = { _, _, _ in }
    /// Remembers that a top-level page committed, for site completion; true when it was opened from typed text.
    var rememberVisit: (URL, Bool) -> Void = { _, _ in }
    /// Adds a committed top-level page, with its title so far, to the profile's history.
    var recordHistory: (URL, String) -> Void = { _, _ in }
    /// Gives the profile's latest history visit to an address its page's new title.
    var retitleHistory: (URL, String) -> Void = { _, _ in }
    /// Remembers a site's zoom (nil forgets it) and applies it to that site's other pages.
    var rememberZoom: (String, Double?, BrowserTab) -> Void = { _, _, _ in }
    /// Media requests a person refused, per (top-level origin, requesting origin, kind).
    /// Kept for the life of the process and never shared between profiles.
    private(set) var deniedPermissions: Set<PermissionKey> = []

    struct PermissionKey: Hashable {
        var top: SiteOrigin?
        var requester: SiteOrigin
        var permission: MediaPermission
    }

    public init(profile: BrowserProfile, downloads: DownloadCenter,
                addressInput: AddressInput = AddressInput(), promptPolicy: PromptPolicy = .ask) {
        let icons = FavoriteIcons(directory: profile.extensionsDirectory.deletingLastPathComponent().appending(path: "FavoriteIcons"),
                                  writes: !profile.isPrivate)
        favoriteIcons = icons
        // The shell's icon reads bypass request blockers, so one under way stops when blocking starts. A private
        // window borrows its opening profile's host, whose hook stays that profile's.
        if !profile.isPrivate { profile.extensions?.onRequestBlockingStart = { [weak icons] in icons?.stopShellReads() } }
        self.profile = profile
        self.downloads = downloads
        self.addressInput = addressInput
        self.promptPolicy = promptPolicy
    }

    func isDenied(_ key: PermissionKey) -> Bool { deniedPermissions.contains(key) }
    func rememberDenial(_ key: PermissionKey) { deniedPermissions.insert(key) }
}
