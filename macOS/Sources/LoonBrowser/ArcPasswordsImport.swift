// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The password half of File > Import from Arc, and Settings > Passwords' Bring from Arc…: each Arc profile's saved
/// passwords added to the Loon profile its sidebar went to, with the one Keychain request the sign-ins use. See
/// docs/import.md.
@MainActor
extension ArcImportController {
    /// What the import did with Arc's passwords.
    enum PasswordOutcome: Equatable, Sendable {
        /// No Arc profile has a saved password or a never-save site.
        case noLogins
        case denied
        case noKey
        /// The key came but no password file could be read.
        case unreadable
        /// `added` counts the logins added by registrable domain; `leftOut` Arc's passwords Loon does not take (not
        /// https or localhost, not decrypted, HTTP authentication); `never` the sites added to Never Saved. `noProfile`
        /// counts Arc profiles with passwords whose sidebar is not in Loon, `unopened` Loon profiles whose own
        /// passwords Loon could not open, so it added none there, and `unreadableFiles` Arc password files it could not
        /// read.
        case imported(added: [String: Int], alreadyInLoon: Int, leftOut: Int, never: Int, noProfile: Int, unopened: Int,
                      unreadableFiles: Int = 0)
    }

    /// Passwords read from Arc, before they are added.
    enum PasswordRead: Sendable {
        case skipped(PasswordOutcome)
        case read(ArcPasswords.Read)
    }

    /// Everything read with Arc's key.
    struct ArcRead: Sendable {
        var cookies: SignInRead
        /// Arc profiles with a cookie file going into a Chromium profile, whose sign-ins stay in Arc.
        var cookiesInChromium: Int
        var passwords: PasswordRead
    }

    /// The last outcome of either way in, for tests.
    static var lastPasswordOutcome: PasswordOutcome?

    /// Asks macOS once for Arc's key and reads, with it, each of `profiles`' cookie files (unless `signIns` is false)
    /// and password files, off the main thread, for an import into `profile`. Asks nothing when there is nothing to
    /// read. A Chromium profile gets passwords but not sign-ins (see `addSignIns`). The password is dropped once the
    /// key is made, and the key is wiped when reading ends; nothing of either is logged or kept.
    static func readArc(_ profiles: Set<ArcSidebarImport.ArcProfile>, into profile: ProfileID, folder: URL,
                        signIns: Bool = true, application: BrowserApplication) async -> ArcRead {
        func exists(_ path: String) -> Bool {
            FileManager.default.fileExists(atPath: folder.appending(path: path).path(percentEncoded: false))
        }
        let withCookies = signIns ? profiles.filter { exists(ArcSignIns.cookiesFile($0)) } : Set()
        // The import sets sign-ins into WebKit's store only, so a Chromium profile could not receive them.
        let inChromium = withCookies.filter { arc in
            application.state.profiles[ArcSidebarImport.loonProfileID(for: arc, into: profile)]?.engine == .chromium
        }
        let wantedCookies = Array(withCookies.subtracting(inChromium))
        let wantedLogins = Array(profiles.filter { exists(ArcPasswords.loginDataFile($0)) })
        var result = ArcRead(cookies: .skipped(.noCookies), cookiesInChromium: inChromium.count, passwords: .skipped(.noLogins))
        guard !wantedCookies.isEmpty || !wantedLogins.isEmpty else { return result }
        guard let source = application.arcSafeStorage else {
            application.refusedKeychainReads += 1
            if !wantedCookies.isEmpty { result.cookies = .skipped(.noKey) }
            if !wantedLogins.isEmpty { result.passwords = .skipped(.noKey) }
            return result
        }
        let scratch = FileManager.default.temporaryDirectory
        let read = await Task.detached(priority: .userInitiated) { () -> (SignInRead, PasswordRead) in
            let failed: (SignInOutcome, PasswordOutcome)
            switch source.read() {
            case .password(let password):
                guard let key = ArcSignIns.Key(password: password) else { failed = (.unreadable, .unreadable); break }
                var cookies = SignInRead.skipped(.noCookies)
                if !wantedCookies.isEmpty {
                    let read = ArcSignIns.read(folder: folder, profiles: wantedCookies, key: key, scratch: scratch)
                    cookies = read.profiles.isEmpty ? .skipped(.unreadable) : .read(read)
                }
                var passwords = PasswordRead.skipped(.noLogins)
                if !wantedLogins.isEmpty {
                    let read = ArcPasswords.read(folder: folder, profiles: wantedLogins, key: key, scratch: scratch)
                    if !read.profiles.isEmpty {
                        passwords = .read(read)
                    } else if !read.unreadableFiles.isEmpty {
                        passwords = .skipped(.unreadable)
                    }
                }
                return (cookies, passwords)
            case .denied: failed = (.denied, .denied)
            case .notFound: failed = (.noKey, .noKey)
            case .failed: failed = (.unreadable, .unreadable)
            }
            return (wantedCookies.isEmpty ? .skipped(.noCookies) : .skipped(failed.0),
                    wantedLogins.isEmpty ? .skipped(.noLogins) : .skipped(failed.1))
        }.value
        (result.cookies, result.passwords) = read
        return result
    }

    /// Adds the passwords read to the Loon profile each Arc profile went to on an import into `profile`, Chromium
    /// profiles included, and their never-save sites to its Never Saved list. Only https addresses, and http on
    /// `localhost`, come over (`PasswordOrigin`); a password Loon already has for the same site and user name stays as
    /// it is. `undo` gets what was added, by profile.
    static func addPasswords(_ passwords: PasswordRead, into profile: ProfileID, application: BrowserApplication,
                             undo: inout SignInUndo) async -> PasswordOutcome {
        let outcome = await add(passwords, into: profile, application: application, undo: &undo)
        lastPasswordOutcome = outcome
        return outcome
    }

    private static func add(_ passwords: PasswordRead, into profile: ProfileID, application: BrowserApplication,
                            undo: inout SignInUndo) async -> PasswordOutcome {
        let read: ArcPasswords.Read
        switch passwords {
        case .skipped(let outcome): return outcome
        case .read(let logins): read = logins
        }
        var sites: [String: Int] = [:]
        var already = 0, leftOut = 0, never = 0, noProfile = 0, unopened = 0
        for (arcProfile, logins) in read.profiles.sorted(by: { $0.key.directory < $1.key.directory }) {
            let loon = ArcSidebarImport.loonProfileID(for: arcProfile, into: profile)
            guard application.state.profiles[loon] != nil, let store = application.passwordStore(for: loon) else {
                noProfile += 1
                continue
            }
            var incoming: [PasswordStore.Contents.Incoming] = []
            for login in logins.logins {
                if let origin = PasswordOrigin(SiteOrigin(url: URL(string: login.address))) {
                    incoming.append(.init(origin: origin, user: login.user, password: login.password))
                } else {
                    leftOut += 1
                }
            }
            let neverSites = Set(logins.never.compactMap { PasswordOrigin(SiteOrigin(url: URL(string: $0)))?.site })
            if store.needsKey { await store.readKey() }
            let brought: PasswordStore.Contents.Brought
            do {
                brought = try store.bringIn(incoming, never: neverSites)
            } catch {
                unopened += 1
                continue
            }
            leftOut += logins.unreadable + logins.notForms
            already += brought.alreadySaved
            never += brought.never.count
            for site in brought.sites { sites[site, default: 0] += 1 }
            if !brought.logins.isEmpty || !brought.never.isEmpty { undo.passwords[loon, default: []].append(brought) }
        }
        return .imported(added: sites, alreadyInLoon: already, leftOut: leftOut, never: never, noProfile: noProfile,
                         unopened: unopened, unreadableFiles: read.unreadableFiles.count)
    }

    /// Takes back the passwords and Never Saved sites one import added, wherever their profiles still are. False
    /// when a profile's passwords could not be written, so some stay.
    static func removePasswords(_ undo: SignInUndo, application: BrowserApplication) -> Bool {
        var removed = true
        for (profile, brought) in undo.passwords where application.state.profiles[profile] != nil {
            guard let store = application.passwordStore(for: profile) else { continue }
            for one in brought {
                do { try store.takeBack(one) } catch { removed = false }
            }
        }
        return removed
    }

    /// The summary's sentence on passwords, or nil when Arc had none.
    static func passwordSummary(_ outcome: PasswordOutcome) -> String? {
        switch outcome {
        case .noLogins: return nil
        case .denied: return "Passwords stayed in Arc, because macOS didn’t give Loon Arc’s key."
        case .noKey: return "Passwords stayed in Arc, because macOS has no key for them."
        case .unreadable: return "Passwords stayed in Arc, because Loon couldn’t read them."
        case .imported(let added, let already, let leftOut, let never, let noProfile, let unopened, let unreadableFiles):
            var sentences: [String] = []
            if !added.isEmpty {
                sentences.append("Passwords for \(added.count == 1 ? "1 site" : "\(added.count.formatted()) sites") came over.")
            } else if already > 0 {
                sentences.append("Arc’s passwords were already in Loon.")
            } else if never > 0 {
                sentences.append("Arc’s never-save sites joined Never Saved.")
            }
            if leftOut > 0 {
                let passwords = leftOut == 1 ? "1 password" : "\(leftOut.formatted()) passwords"
                sentences.append("\(passwords) stayed in Arc: Loon brings only the ones it can read and fill in on a secure website.")
            }
            if unreadableFiles > 0 {
                let profiles = unreadableFiles == 1 ? "1 Arc profile’s" : "\(unreadableFiles.formatted()) Arc profiles’"
                sentences.append("Loon couldn’t read \(profiles) passwords, so they stayed in Arc.")
            }
            if noProfile > 0 {
                let profiles = noProfile == 1 ? "1 Arc profile" : "\(noProfile.formatted()) Arc profiles"
                sentences.append("Passwords of \(profiles) stayed in Arc: bring its sidebar over first with File > Import from Arc.")
            }
            if unopened > 0 {
                sentences.append("Some passwords stayed in Arc, because Loon couldn’t open a profile’s own passwords.")
            }
            return sentences.isEmpty ? nil : sentences.joined(separator: " ")
        }
    }

    /// The summary's sentences on sign-ins and passwords, as one when both stayed in Arc for the same reason.
    static func signInAndPasswordSummary(_ signIns: SignInOutcome, _ passwords: PasswordOutcome) -> String? {
        let cookies = signInSummary(signIns), logins = passwordSummary(passwords)
        let cookiesPrefix = "Sign-ins stayed in Arc, because ", loginsPrefix = "Passwords stayed in Arc, because "
        if let cookies, let logins, cookies.hasPrefix(cookiesPrefix),
           cookies.dropFirst(cookiesPrefix.count) == logins.dropFirst(loginsPrefix.count), logins.hasPrefix(loginsPrefix) {
            return "Sign-ins and passwords stayed in Arc, because " + cookies.dropFirst(cookiesPrefix.count)
        }
        let both = [cookies, logins].compactMap(\.self)
        return both.isEmpty ? nil : both.joined(separator: " ")
    }

    // MARK: Settings > Passwords

    /// What Bring from Arc… did: the sentence to show, and what Undo takes back.
    struct PasswordImport {
        var text: String
        var undo: SignInUndo
    }

    /// Settings > Passwords' Bring from Arc…: reads Arc's sidebar to learn which Loon profile each Arc profile went to
    /// (`preferred`, the profile Settings shows, when its sidebar never came over), then brings only the passwords.
    /// `sheetOn` takes macOS's folder choice when macOS refuses Arc's folder.
    static func bringPasswords(preferred: ProfileID, application: BrowserApplication, sheetOn window: NSWindow?) async -> PasswordImport {
        guard !isImporting else {
            return PasswordImport(text: "Loon is already bringing Arc over; try again in a moment.", undo: SignInUndo())
        }
        isImporting = true
        defer { isImporting = false }
        lastPasswordOutcome = nil
        guard var folder = application.arcDirectory else {
            return PasswordImport(text: "Loon can’t find Arc’s folder on this Mac.", undo: SignInUndo())
        }
        var sidebar: ArcSidebarImport.Sidebar
        do {
            sidebar = try await readSidebar(folder)
        } catch .accessDenied {
            guard let chosen = await chooseFolder(folder, application: application, sheetOn: window) else {
                return PasswordImport(text: "macOS didn’t let Loon read Arc’s folder. No passwords came over.", undo: SignInUndo())
            }
            folder = chosen
            do { sidebar = try await readSidebar(folder) } catch { return PasswordImport(text: describe(error), undo: SignInUndo()) }
        } catch {
            return PasswordImport(text: describe(error), undo: SignInUndo())
        }
        let into = ArcSidebarImport.importedInto(sidebar, state: application.state, preferred: preferred) ?? preferred
        let read = await readArc(Set(sidebar.profiles), into: into, folder: folder, signIns: false, application: application)
        var undo = SignInUndo()
        let outcome = await addPasswords(read.passwords, into: into, application: application, undo: &undo)
        return PasswordImport(text: passwordSummary(outcome) ?? "Arc has no saved passwords Loon can bring over.", undo: undo)
    }

    private static func readSidebar(_ folder: URL) async throws(ArcSidebarImport.Rejection) -> ArcSidebarImport.Sidebar {
        let result = await Task.detached(priority: .userInitiated) { () -> Result<ArcSidebarImport.Sidebar, ArcSidebarImport.Rejection> in
            Result { () throws(ArcSidebarImport.Rejection) in try ArcSidebarImport.readSidebar(folder: folder) }
        }.value
        return try result.get()
    }
}
