// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Finds the extensions installed in Arc's profiles and copies one out of Arc's folder for Loon's extension
/// importer. Arc keeps each as Chromium does, unpacked under `User Data/<profile>/Extensions/<id>/<version>_0/`,
/// often with older versions beside the current one. Every read goes through `ArcSidebarImport.FileAccess`,
/// which never follows a link; nothing here installs, runs or downloads anything. See docs/import.md.
public enum ArcExtensionsImport {
    /// A copy holding more than any of these is refused, the same limits Loon's extension importer applies.
    public static let maximumFiles = 20_000
    public static let maximumFileBytes = 64 << 20
    public static let maximumTotalBytes = 256 << 20
    public static let maximumManifestBytes = 1 << 20

    /// What Chrome gives an extension that Loon leaves behind. Each is named in the review.
    public enum ChromeOnlyPart: String, Hashable, Sendable, CaseIterable {
        /// The `nativeMessaging` permission: talking to an app installed on the Mac.
        case nativeMessaging
        /// The `_metadata` folder: the Chrome Web Store's signature over the package's files.
        case signingData
        /// `update_url`: updates fetched from the Chrome Web Store.
        case storeUpdates
    }

    /// The newest readable version of one extension in one Arc profile.
    public struct Found: Hashable, Sendable {
        public var profile: ArcSidebarImport.ArcProfile
        /// Chrome's id for it: the name of its folder.
        public var id: String
        /// The manifest's `version`.
        public var version: String
        /// The manifest's name, or the message a `__MSG_key__` name stands for.
        public var name: String
        /// Its version folder, relative to Arc's folder.
        public var path: String
        /// Other version folders beside it, which are not copied.
        public var olderVersions: Int
        public var chromeOnly: [ChromeOnlyPart]
    }

    /// An extension folder none of whose versions holds a manifest Loon could use.
    public struct Unreadable: Hashable, Sendable {
        public var profile: ArcSidebarImport.ArcProfile
        public var id: String
    }

    public struct Scan: Hashable, Sendable {
        /// By profile in the order asked, then by name.
        public var found: [Found] = []
        public var unreadable: [Unreadable] = []
    }

    /// Why a version folder could not be copied. Nothing is left in the destination for any of these.
    public enum CopyError: Error, Hashable, Sendable, LocalizedError {
        case link(String)
        case tooLarge
        case tooManyFiles
        case notReadable(String)

        public var errorDescription: String? {
            switch self {
            case .link(let path): "\(path) is a link or special file, which Loon doesn’t copy."
            case .tooLarge: "It is larger than Loon accepts for an extension."
            case .tooManyFiles: "It holds more files than Loon accepts for an extension."
            case .notReadable(let path): "Loon couldn’t read \(path) in Arc’s folder."
            }
        }
    }

    // MARK: Finding

    /// The extensions of each of `profiles` in Arc's folder `root`. A profile with no `Extensions` folder has none.
    public static func scan(folder root: URL, profiles: [ArcSidebarImport.ArcProfile],
                            access: ArcSidebarImport.FileAccess = .disk) -> Scan {
        var scan = Scan()
        for profile in profiles where ArcSidebarImport.isPlainFolderName(profile.directory) {
            let base = "User Data/\(profile.directory)/Extensions"
            // A linked Extensions folder would be listed through the link, so only a plain one is read.
            guard let profileEntries = try? access.list(root.appending(path: "User Data/\(profile.directory)", directoryHint: .isDirectory)),
                  profileEntries.contains(where: { $0.name == "Extensions" && $0.kind == .directory }),
                  let ids = try? access.list(root.appending(path: base, directoryHint: .isDirectory)) else { continue }
            var found: [Found] = []
            // Chromium unpacks into `Temp` while installing; it holds no installed extension.
            for idEntry in ids where idEntry.kind == .directory && idEntry.name != "Temp"
                && ArcSidebarImport.isPlainFolderName(idEntry.name) && !idEntry.name.hasPrefix(".") {
                let idPath = "\(base)/\(idEntry.name)"
                let versions = (try? access.list(root.appending(path: idPath, directoryHint: .isDirectory))) ?? []
                var candidates: [(folder: String, manifest: [String: Any], entries: [ArcSidebarImport.FileAccess.Entry])] = []
                for entry in versions where entry.kind == .directory && ArcSidebarImport.isPlainFolderName(entry.name) {
                    let folder = "\(idPath)/\(entry.name)"
                    let entries = (try? access.list(root.appending(path: folder, directoryHint: .isDirectory))) ?? []
                    if let manifest = manifest(in: root.appending(path: folder, directoryHint: .isDirectory), entries: entries, access: access) {
                        candidates.append((folder, manifest, entries))
                    }
                }
                guard let newest = candidates.max(by: { a, b in
                    let order = compareVersions(a.manifest["version"] as! String, b.manifest["version"] as! String)
                    return order == .orderedSame ? a.folder < b.folder : order == .orderedAscending
                }) else {
                    if versions.contains(where: { $0.kind == .directory }) { scan.unreadable.append(Unreadable(profile: profile, id: idEntry.name)) }
                    continue
                }
                let folderURL = root.appending(path: newest.folder, directoryHint: .isDirectory)
                let contents = newest.entries
                var chromeOnly: [ChromeOnlyPart] = []
                let permissions = strings(newest.manifest["permissions"]) + strings(newest.manifest["optional_permissions"])
                if permissions.contains("nativeMessaging") { chromeOnly.append(.nativeMessaging) }
                if contents.contains(where: { $0.name == "_metadata" }) { chromeOnly.append(.signingData) }
                if newest.manifest["update_url"] != nil { chromeOnly.append(.storeUpdates) }
                found.append(Found(profile: profile, id: idEntry.name, version: newest.manifest["version"] as! String,
                                   name: name(of: newest.manifest, folder: folderURL, entries: contents, access: access) ?? idEntry.name,
                                   path: newest.folder, olderVersions: versions.filter { $0.kind == .directory }.count - 1,
                                   chromeOnly: chromeOnly))
            }
            scan.found += found.sorted { ($0.name.localizedLowercase, $0.id) < ($1.name.localizedLowercase, $1.id) }
        }
        return scan
    }

    /// The file `name` in `folder`, read whole, when the folder's listing through the seam shows it as a plain file
    /// no larger than a manifest may be. A link is never read, since reading would follow it out of Arc's folder.
    static func plainFile(_ name: String, in folder: URL, entries: [ArcSidebarImport.FileAccess.Entry],
                          access: ArcSidebarImport.FileAccess) -> Data? {
        guard let entry = entries.first(where: { $0.name == name }), entry.kind == .file, entry.size <= maximumManifestBytes,
              let data = try? access.contents(folder.appending(path: name)), data.count <= maximumManifestBytes else { return nil }
        return data
    }

    /// The manifest of the version folder `folder`, whose listing is `entries`, as Loon's importer requires it: a JSON
    /// object with `manifest_version` 2 or 3 and a non-empty `name` and `version`. Nil for anything else.
    static func manifest(in folder: URL, entries: [ArcSidebarImport.FileAccess.Entry],
                         access: ArcSidebarImport.FileAccess) -> [String: Any]? {
        guard let data = plainFile("manifest.json", in: folder, entries: entries, access: access),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let manifestVersion = object["manifest_version"] as? Int, [2, 3].contains(manifestVersion),
              let name = object["name"] as? String, !name.trimmingCharacters(in: .whitespaces).isEmpty,
              let version = object["version"] as? String, !version.trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }
        return object
    }

    /// The manifest's name; a `__MSG_key__` name is looked up, case-insensitively as Chrome does, in the default
    /// locale's `messages.json`, then English's, each folder on the way a plain folder in its listing. Nil when the
    /// message is in neither.
    static func name(of manifest: [String: Any], folder: URL, entries: [ArcSidebarImport.FileAccess.Entry],
                     access: ArcSidebarImport.FileAccess) -> String? {
        let name = (manifest["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard name.hasPrefix("__MSG_"), name.hasSuffix("__"), name.count > 8 else { return name }
        guard entries.contains(where: { $0.name == "_locales" && $0.kind == .directory }) else { return nil }
        let localesURL = folder.appending(path: "_locales", directoryHint: .isDirectory)
        guard let locales = try? access.list(localesURL) else { return nil }
        let key = String(name.dropFirst(6).dropLast(2)).lowercased()
        var order = ["en", "en_US", "en_GB"]
        if let preferred = manifest["default_locale"] as? String { order.insert(preferred, at: 0) }
        for locale in order where locales.contains(where: { $0.name == locale && $0.kind == .directory }) {
            let localeURL = localesURL.appending(path: locale, directoryHint: .isDirectory)
            guard let files = try? access.list(localeURL),
                  let data = plainFile("messages.json", in: localeURL, entries: files, access: access),
                  let messages = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            for (candidate, value) in messages where candidate.lowercased() == key {
                if let message = (value as? [String: Any])?["message"] as? String,
                   !message.trimmingCharacters(in: .whitespaces).isEmpty {
                    return message.trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return nil
    }

    /// Chrome's version order: up to four dot-separated whole numbers, compared number by number, a missing one
    /// counting as 0.
    public static func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
        let left = a.split(separator: ".").map { Int($0) ?? 0 }
        let right = b.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    // MARK: Offering

    /// What a found extension would be to the Loon profile it goes into.
    public enum Offer: Hashable, Sendable {
        case new
        /// A newer version of one brought over before, at `from`.
        case update(from: String)
    }

    /// Whether `found` is worth offering, given the version of it brought over from Arc before, if any: nil when that
    /// version is the same or newer.
    public static func offer(_ found: Found, broughtOver version: String?) -> Offer? {
        guard let version else { return .new }
        return compareVersions(found.version, version) == .orderedDescending ? .update(from: version) : nil
    }

    // MARK: Copying

    /// Copies `found`'s version folder out of Arc's folder `root` into `destination`, which must not exist yet,
    /// leaving out the `_metadata` folder of Chrome Web Store signing data. Files are written fresh; a link or
    /// special file anywhere refuses the whole copy, and a refused copy leaves nothing behind.
    public static func copy(_ found: Found, from root: URL, into destination: URL,
                            access: ArcSidebarImport.FileAccess = .disk) throws(CopyError) {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: false)
        } catch {
            throw .notReadable(destination.lastPathComponent)
        }
        var files = 0
        var total = 0
        func walk(_ relative: [String]) throws(CopyError) {
            let shown = ([found.path] + relative).joined(separator: "/")
            let source = root.appending(path: ([found.path] + relative).joined(separator: "/"), directoryHint: .isDirectory)
            let entries: [ArcSidebarImport.FileAccess.Entry]
            do {
                guard let listed = try access.list(source) else { throw CopyError.notReadable(shown) }
                entries = listed
            } catch let error as CopyError {
                throw error
            } catch {
                throw .notReadable(shown)
            }
            for entry in entries.sorted(by: { $0.name < $1.name }) {
                if relative.isEmpty, entry.name == "_metadata" { continue }
                let path = relative + [entry.name]
                guard ArcSidebarImport.isPlainFolderName(entry.name) else { throw .link(path.joined(separator: "/")) }
                let target = destination.appending(path: path.joined(separator: "/"))
                switch entry.kind {
                case .other:
                    throw .link(path.joined(separator: "/"))
                case .directory:
                    do { try fileManager.createDirectory(at: target, withIntermediateDirectories: false) } catch {
                        throw .notReadable(path.joined(separator: "/"))
                    }
                    try walk(path)
                case .file:
                    files += 1
                    guard files <= maximumFiles else { throw .tooManyFiles }
                    guard entry.size <= maximumFileBytes else { throw .tooLarge }
                    let data: Data
                    do { data = try access.contents(root.appending(path: ([found.path] + path).joined(separator: "/"))) } catch {
                        throw .notReadable(([found.path] + path).joined(separator: "/"))
                    }
                    total += data.count
                    guard data.count <= maximumFileBytes, total <= maximumTotalBytes else { throw .tooLarge }
                    do { try data.write(to: target, options: .withoutOverwriting) } catch {
                        throw .notReadable(path.joined(separator: "/"))
                    }
                }
            }
        }
        do {
            try walk([])
        } catch {
            try? fileManager.removeItem(at: destination)
            throw error
        }
    }

    private static func strings(_ value: Any?) -> [String] { (value as? [Any])?.compactMap { $0 as? String } ?? [] }
}
