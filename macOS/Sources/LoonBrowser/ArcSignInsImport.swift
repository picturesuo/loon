// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore
import Security
import WebKit

/// What the Keychain answered when asked for Arc's cookie password.
enum ArcSafeStorageAnswer: Sendable {
    case password(Data)
    /// The person chose Deny in macOS's prompt, or macOS would not ask.
    case denied
    /// There is no "Arc Safe Storage" item.
    case notFound
    case failed
}

/// How the import asks for Arc's cookie password. Only `keychain` touches the real Keychain; tests set a stand-in on
/// the browser (`BrowserApplication.arcSafeStorage`).
struct ArcSafeStorage: Sendable {
    var read: @Sendable () -> ArcSafeStorageAnswer

    /// The login Keychain's "Arc Safe Storage" item. Its access list names Arc, so macOS shows its own prompt naming
    /// Loon and the item, and answers only after the person's Allow or Deny. Blocks while the prompt shows.
    static let keychain = ArcSafeStorage {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: ArcSignIns.keychainService,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecReturnData: true,
        ]
        var item: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &item) {
        case errSecSuccess:
            guard let data = item as? Data, !data.isEmpty else { return .failed }
            return .password(data)
        case errSecItemNotFound: return .notFound
        case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed: return .denied
        default: return .failed
        }
    }
}

/// The sign-in half of File > Import from Arc: once Arc's sidebar is read, one Keychain request for Arc's cookie
/// password, then each Arc profile's unexpired cookies set into the Loon profile its sidebar went to. See
/// docs/import.md.
@MainActor
extension ArcImportController {
    /// What the import did with Arc's sign-ins.
    enum SignInOutcome: Equatable, Sendable {
        /// No Arc profile has a cookie file, so nothing was asked.
        case noCookies
        /// The person chose Deny in macOS's prompt.
        case denied
        /// There is no "Arc Safe Storage" item, or the run is hidden with no stand-in.
        case noKey
        /// The key came but no cookie file could be read.
        case unreadable
        /// Cookies were read; `added` were set into Loon, by registrable domain. `leftInArc` counts Google's sign-ins,
        /// which stay in Arc (`ArcSignIns.staysInArc`).
        case imported(added: [String: Int], alreadyInLoon: Int, leftOut: Int, leftInArc: Int)
    }

    /// The cookies one import set, by Loon profile, so Undo removes exactly those.
    struct SignInUndo {
        var cookies: [ProfileID: [HTTPCookie]] = [:]
        var isEmpty: Bool { cookies.values.allSatisfy(\.isEmpty) }
    }

    /// Cookies read from Arc, before they are set: what `readSignIns` hands to `addSignIns`.
    enum SignInRead: Sendable {
        case skipped(SignInOutcome)
        case read(ArcSignIns.Read)
    }

    /// Asks macOS once for Arc's cookie password and reads each of `profiles`' cookie files with it, off the main
    /// thread, for an import into `profile`. An Arc profile whose Loon profile browses with Chromium is not read:
    /// `inChromium` counts those with a cookie file. Asks nothing when no other profile has one. The password is
    /// dropped once the key is made, and the key is wiped when reading ends; nothing of either is logged or kept.
    static func readSignIns(_ profiles: Set<ArcSidebarImport.ArcProfile>, into profile: ProfileID, folder: URL,
                            application: BrowserApplication) async -> (cookies: SignInRead, inChromium: Int) {
        let withCookies = profiles.filter { arc in
            FileManager.default.fileExists(atPath: folder.appending(path: ArcSignIns.cookiesFile(arc)).path(percentEncoded: false))
        }
        // The import sets sign-ins into WebKit's store only, so a Chromium profile could not receive them.
        let inChromium = withCookies.filter { arc in
            application.state.profiles[ArcSidebarImport.loonProfileID(for: arc, into: profile)]?.engine == .chromium
        }
        let wanted = Array(withCookies.subtracting(inChromium))
        guard !wanted.isEmpty else { return (.skipped(.noCookies), inChromium.count) }
        guard let source = application.arcSafeStorage else {
            application.refusedKeychainReads += 1
            return (.skipped(.noKey), inChromium.count)
        }
        let scratch = FileManager.default.temporaryDirectory
        let read = await Task.detached(priority: .userInitiated) { () -> SignInRead in
            switch source.read() {
            case .password(let password):
                guard let key = ArcSignIns.Key(password: password) else { return .skipped(.unreadable) }
                let read = ArcSignIns.read(folder: folder, profiles: wanted, key: key, scratch: scratch)
                if read.profiles.isEmpty { return .skipped(.unreadable) }
                return .read(read)
            case .denied: return .skipped(.denied)
            case .notFound: return .skipped(.noKey)
            case .failed: return .skipped(.unreadable)
            }
        }.value
        return (read, inChromium.count)
    }

    /// Sets the cookies read into the Loon profile each Arc profile went to on an import into `profile`. A profile
    /// that is not in the library (the import left it out) gets none.
    static func addSignIns(_ signIns: SignInRead, into profile: ProfileID,
                           application: BrowserApplication) async -> (SignInOutcome, SignInUndo) {
        let read: ArcSignIns.Read
        switch signIns {
        case .skipped(let outcome): return (outcome, SignInUndo())
        case .read(let cookies): read = cookies
        }
        var undo = SignInUndo()
        var sites: [String: Int] = [:]
        var already = 0
        var leftOut = 0
        var leftInArc = 0
        for (arcProfile, cookies) in read.profiles.sorted(by: { $0.key.directory < $1.key.directory }) {
            leftOut += cookies.expired + cookies.unreadable + cookies.partitioned + cookies.overLimit
            leftInArc += cookies.leftInArc
            let loon = ArcSidebarImport.loonProfileID(for: arcProfile, into: profile)
            guard application.state.profiles[loon] != nil, let context = application.context(for: loon) else {
                leftOut += cookies.cookies.count
                continue
            }
            var made: [HTTPCookie] = []
            for cookie in cookies.cookies {
                if let webCookie = httpCookie(cookie) { made.append(webCookie) } else { leftOut += 1 }
            }
            let added = await context.profile.addCookies(made)
            already += made.count - added.count
            undo.cookies[loon, default: []] += added
            for cookie in added {
                let host = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
                sites[RegistrableDomain.of(host), default: 0] += 1
            }
        }
        return (.imported(added: sites, alreadyInLoon: already, leftOut: leftOut, leftInArc: leftInArc), undo)
    }

    /// The WebKit cookie for one of Arc's, with its domain, path, expiry, Secure, HttpOnly and SameSite. A cookie
    /// with no SameSite is Lax, because Chromium treats it as Lax and WebKit would treat it as None, sending it on
    /// requests from other sites that Arc never sent it on. SameSite=None goes without the attribute, which WebKit
    /// reads as None. Nil when Foundation will not make a cookie of it.
    static func httpCookie(_ cookie: ArcSignIns.Cookie) -> HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .name: cookie.name, .value: cookie.value, .domain: cookie.domain, .path: cookie.path,
        ]
        if let expires = cookie.expires { properties[.expires] = expires }
        if cookie.isSecure { properties[.secure] = "TRUE" }
        if cookie.isHTTPOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        switch cookie.sameSite {
        case .lax, .unspecified: properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax.rawValue
        case .strict: properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict.rawValue
        case .none: break
        }
        return HTTPCookie(properties: properties)
    }

    /// " N Arc profiles' sign-ins stay in Arc: …", or nothing when no Arc profile with sign-ins goes into a Chromium
    /// profile.
    static func chromiumSignInsSentence(_ inChromium: Int) -> String {
        guard inChromium > 0 else { return "" }
        let profiles = inChromium == 1 ? "1 Arc profile’s sign-ins stay" : "\(inChromium.formatted()) Arc profiles’ sign-ins stay"
        return " \(profiles) in Arc: Loon can’t bring sign-ins into Chromium profiles yet."
    }

    /// Removes the cookies one import set, wherever their profiles still are.
    static func removeSignIns(_ undo: SignInUndo, application: BrowserApplication) async {
        for (profile, cookies) in undo.cookies where !cookies.isEmpty {
            guard application.state.profiles[profile] != nil, let context = application.context(for: profile) else { continue }
            await context.profile.removeCookies(cookies)
        }
    }

    /// The summary's sentence on sign-ins, or nil when Arc had none.
    static func signInSummary(_ outcome: SignInOutcome) -> String? {
        switch outcome {
        case .noCookies: return nil
        case .denied: return "Sign-ins stayed in Arc, because macOS didn’t give Loon Arc’s key."
        case .noKey: return "Sign-ins stayed in Arc, because macOS has no key for them."
        case .unreadable: return "Sign-ins stayed in Arc, because Loon couldn’t read them."
        case .imported(let added, let already, _, let leftInArc):
            let google = leftInArc > 0 ? " Google sign-ins stayed in Arc, so Google won’t sign you out there; sign in to Google once in Loon." : ""
            let total = added.values.reduce(0, +)
            guard total > 0 else {
                if !google.isEmpty { return String(google.dropFirst()) }
                return already > 0 ? "Arc’s sign-ins were already in Loon." : "Arc had no sign-ins Loon could bring over."
            }
            let busiest = added.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3).map(\.key)
            let sites = added.count == 1 ? "1 site" : "\(added.count.formatted()) sites"
            let examples = added.count > busiest.count ? ", including \(ListFormatter.localizedString(byJoining: busiest))"
                : " (\(ListFormatter.localizedString(byJoining: busiest)))"
            return "Brought over sign-ins for \(sites)\(examples). Some sites may ask you to sign in again.\(google)"
        }
    }
}
