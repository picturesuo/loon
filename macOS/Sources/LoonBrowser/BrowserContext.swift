// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore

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
    /// How typed text in this profile's windows becomes a page or a search: each profile has its own, which sends
    /// searches to the engine it chose (`BrowserApplication.addressInput(for:)`).
    public var addressInput: AddressInput
    public var promptPolicy: PromptPolicy
    weak var boostLibrary: BrowserApplication?
    /// The app's ad and tracker blocker; nil in a context made outside an application.
    var contentBlocking: ContentBlocking?
    /// The app's one small video window; nil in a context made outside an application.
    weak var smallVideo: SmallVideoController?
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
    /// What this profile does when a site (see `PageZoom.site(of:)`) asks for a capability: Ask unless a person chose.
    var sitePermission: (SiteCapability, String) -> SitePermission = { _, _ in .ask }
    /// Remembers a person's answer for a capability on a site in this profile, from the site panel or a prompt's
    /// Remember for This Site.
    var rememberSitePermission: (SitePermission, SiteCapability, String) -> Void = { _, _, _ in }
    /// The profile's saved passwords; a private window's are those of the profile it was opened from, which it fills
    /// but never saves to. Nil in a context made outside an application.
    var passwords: PasswordStore?
    /// Opens Settings > Passwords on the profile whose passwords these are, from Passwords… under a field.
    var showPasswords: () -> Void = {}
    /// Tells the person of an error their pages' work met, such as a password Loon could not save.
    var report: (any Error) -> Void = { _ in }
    /// Whether Settings > Privacy > Passkeys lets Loon offer Touch ID after a sign-in (`PasskeyOffer`).
    var offersTouchID: () -> Bool = { false }
    /// Media requests a person refused without remembering the answer, per (top-level origin, requesting origin,
    /// kind), so a page cannot ask again and again. Kept for the life of the process and never shared between
    /// profiles; a remembered answer is the profile's (`sitePermission`).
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
        if !profile.isPrivate { profile.extensionStore?.onRequestBlockingStart = { [weak icons] in icons?.stopShellReads() } }
        self.profile = profile
        self.downloads = downloads
        self.addressInput = addressInput
        self.promptPolicy = promptPolicy
    }

    func isDenied(_ key: PermissionKey) -> Bool { deniedPermissions.contains(key) }
    func rememberDenial(_ key: PermissionKey) { deniedPermissions.insert(key) }
    /// Drops this session's refusals on pages of `site`, so a choice made in the site panel is the one that answers.
    func forgetDenials(onSite site: String) {
        deniedPermissions = deniedPermissions.filter { PageZoom.site(of: $0.top?.url) != site }
    }
}
