// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What a profile's extension settings, its extension bar and the Arc import need from the profile's extensions,
/// whichever engine runs them.
@MainActor
public protocol ProfileExtensions: AnyObject, Sendable {
    var installedExtensions: [InstalledExtension] { get }
    func installedExtension(_ id: ExtensionID) -> InstalledExtension?
    @discardableResult
    func install(from source: URL, origin: ExtensionOrigin?, replacing: ExtensionID?) async throws -> InstalledExtension
    func capabilityReport(for id: ExtensionID) async throws -> ExtensionCapabilityReport
    func setPermission(_ permission: String, _ decision: ExtensionPermissionDecision, for id: ExtensionID) async throws
    func setHostAccess(_ pattern: String, _ decision: ExtensionPermissionDecision, for id: ExtensionID) async throws
    func enable(_ id: ExtensionID) async throws
    func disable(_ id: ExtensionID) async throws
    func uninstall(_ id: ExtensionID) async throws
    func setPrivateBrowsingAccess(_ allowed: Bool, for id: ExtensionID) async throws
    /// The extension's own options page while it runs; nil when it declares none or is off.
    func optionsPageURL(for id: ExtensionID) -> URL?
    /// The package's own files, as installed, for reading its manifest and icons.
    func packageFolder(_ id: ExtensionID) -> URL?
    /// Whether this engine can run an extension in a private window at all.
    var offersPrivateBrowsingAccess: Bool { get }
    /// Whether an enabled extension may be filtering the profile's page requests. Requests Loon makes itself, such
    /// as icon reads, never pass through those filters, so Loon makes none while this is true.
    var mayBlockRequests: Bool { get }
    /// Called when `mayBlockRequests` turns true.
    var onRequestBlockingStart: (@MainActor () -> Void)? { get set }
}

extension ExtensionHost: ProfileExtensions {
    public var offersPrivateBrowsingAccess: Bool { true }
}

/// The engine side of a Chromium profile's extensions: Chromium keeps its own list of loaded extensions in the
/// profile's storage, and this is how ``ChromiumExtensionHost`` changes it.
@MainActor
public protocol ChromiumExtensionEngine: AnyObject {
    /// Copies the package at `package` to `folder`, adding what the engine needs beside the extension's own files,
    /// and loads that copy (`ChromiumBridgePackage.prepare`), with the optional API permissions the person allowed
    /// as required ones. Chromium turns a loaded extension on with every API permission its manifest requires.
    /// Returns Chromium's id for it.
    func load(package: URL, into folder: URL, grantedOptionalPermissions: Set<String>) async throws -> String
    func setEnabled(_ enabled: Bool, chromiumID: String) async throws
    /// Lets the extension reach exactly these host match patterns; none means it reaches no site until the person
    /// grants one.
    func setSiteAccess(_ patterns: [String], chromiumID: String) async throws
    func uninstall(chromiumID: String) async throws
    /// Every extension Chromium has in this profile.
    func loadedExtensions() async throws -> [ChromiumLoadedExtension]
}

/// One extension as Chromium lists it.
public struct ChromiumLoadedExtension: Sendable, Equatable {
    public var id: String
    public var isEnabled: Bool

    public init(id: String, isEnabled: Bool) {
        self.id = id
        self.isEnabled = isEnabled
    }
}

/// A Chromium profile's extensions. It keeps the same install list, folders and decisions as a WebKit profile's
/// ``ExtensionHost``, and Chromium itself runs each extension through a ``ChromiumExtensionEngine``.
///
/// Security posture, as in ``ExtensionHost``:
/// - Installs copy a validated package into host-owned storage; nothing reaches Chromium until it is turned on.
/// - Nothing is granted on install. Chromium grants an extension the API permissions its manifest requires as one
///   set, so turning one on needs every required permission granted, and denying one turns it off.
/// - An optional API permission is the person's to allow, in Settings or when the extension asks; Chromium then runs
///   the extension with it as a required one, and without the person's yes it never has it.
/// - Site access is the host patterns the person granted. Chromium loads an unpacked extension with the manifest's
///   whole site access, so a first load, and a load again of one Chromium lost, has it until `setSiteAccess` narrows
///   it a moment later.
/// - Manifest V2 packages are refused, as Chromium no longer runs them.
@MainActor
public final class ChromiumExtensionHost: ProfileExtensions {
    public struct Configuration {
        /// Host-owned folder for packages, the engine's loaded copies and `extensions.json`.
        public var storageDirectory: URL
        public var importLimits: ExtensionImportLimits

        public init(storageDirectory: URL, importLimits: ExtensionImportLimits = .default) {
            self.storageDirectory = storageDirectory
            self.importLimits = importLimits
        }
    }

    public let configuration: Configuration
    public weak var engine: (any ChromiumExtensionEngine)?
    /// Told after any change to which extensions run, so the extension bar can redraw.
    public var onChange: (@MainActor () -> Void)?
    /// Asks the person about what an extension's `permissions.request` adds; nil answers no to everything.
    public var permissionPrompt: (@MainActor (ExtensionPermissionRequest) async -> ExtensionPermissionResponse)?

    private var records: [ExtensionRecord] {
        didSet {
            let now = mayBlockRequests
            defer { wasBlockingRequests = now }
            if now, !wasBlockingRequests { onRequestBlockingStart?() }
        }
    }
    private var wasBlockingRequests = false
    public var onRequestBlockingStart: (@MainActor () -> Void)?

    /// Any enabled extension granted a permission that lets it add request rules. A required permission is
    /// granted before the extension can be turned on, so this is the stored grant.
    public var mayBlockRequests: Bool {
        records.contains { record in
            record.isEnabled && ["declarativeNetRequest", "declarativeNetRequestWithHostAccess"].contains { name in
                guard let stored = record.permissions[name], stored.expires.map({ $0 > Date() }) ?? true else { return false }
                return stored.granted
            }
        }
    }
    private let stateFile: ExtensionStateFile
    /// Extensions turned on in Chromium as of the last change this host made or read.
    private var running: Set<ExtensionID> = []
    private var loadErrors: [ExtensionID: String] = [:]
    /// One engine change at a time, in call order: each waits for the one before it.
    private var queue: Task<Void, Never>?

    public init(configuration: Configuration, engine: (any ChromiumExtensionEngine)?) throws {
        self.configuration = configuration
        self.engine = engine
        for directory in [configuration.storageDirectory] + ["packages", "staging", "loaded"].map({ configuration.storageDirectory.appending(path: $0) }) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        stateFile = ExtensionStateFile(url: configuration.storageDirectory.appending(path: "extensions.json"))
        records = try stateFile.load()
    }

    public var offersPrivateBrowsingAccess: Bool { false }

    // MARK: - Install lifecycle

    public var installedExtensions: [InstalledExtension] { records.map(snapshot) }

    public func installedExtension(_ id: ExtensionID) -> InstalledExtension? {
        records.first { $0.id == id }.map(snapshot)
    }

    /// The folder Chromium runs an enabled extension from, or nil before its first load.
    public func loadedFolder(_ id: ExtensionID) -> URL? {
        guard let record = records.first(where: { $0.id == id }), record.chromiumID != nil else { return nil }
        return loadedURL(directoryName: record.directoryName)
    }

    /// Chromium's id for an extension, once it was loaded there.
    public func chromiumID(_ id: ExtensionID) -> String? {
        records.first { $0.id == id }?.chromiumID
    }

    /// The manifest's `options_ui.page`, else its `options_page`, in Chromium's copy of the extension. Chromium has
    /// no page of its own to show it from, so Loon opens it.
    public func optionsPageURL(for id: ExtensionID) -> URL? {
        guard running.contains(id), let record = records.first(where: { $0.id == id }), let chromiumID = record.chromiumID,
              let manifest = try? Self.manifest(in: packageURL(directoryName: record.directoryName)) else { return nil }
        let page = (manifest["options_ui"] as? [String: Any])?["page"] as? String ?? manifest["options_page"] as? String
        guard let path = page?.trimmingPrefix("/"), !path.isEmpty else { return nil }
        // Kept as declared, with any query and fragment; URL escapes a space itself.
        return URL(string: "chrome-extension://\(chromiumID)/\(path)")
    }

    public func packageFolder(_ id: ExtensionID) -> URL? {
        records.first { $0.id == id }.map { packageURL(directoryName: $0.directoryName) }
    }

    /// Validates and copies an unpacked folder or `.zip` into host storage, as ``ExtensionHost`` does. The result is
    /// off with nothing granted. With `replacing`, it takes that extension's place under the same Loon id and the
    /// same folders, so Chromium keeps the extension's id and storage: the old copy is turned off in Chromium, not
    /// removed, and the next turn-on loads the new files in its place.
    @discardableResult
    public func install(from source: URL, origin: ExtensionOrigin? = nil, replacing: ExtensionID? = nil) async throws -> InstalledExtension {
        if let replacing { _ = try record(replacing) }
        let id = replacing ?? ExtensionID.generate()
        let staging = stagingDirectory.appending(path: ExtensionID.generate().rawValue, directoryHint: .isDirectory)
        let limits = configuration.importLimits
        let imported = try await Task.detached(priority: .userInitiated) {
            try ExtensionPackageImporter.importPackage(from: source, into: staging, limits: limits)
        }.value
        let manifest: [String: Any]
        do {
            manifest = try Self.manifest(in: staging)
            guard (manifest["manifest_version"] as? NSNumber)?.intValue == 3 else {
                throw ExtensionHostError.unsupportedByBrowser("Manifest V2 extensions; Chromium runs only Manifest V3")
            }
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        if let replacing {
            return try await replace(replacing, with: staging, manifest: manifest, kind: imported.kind, name: imported.name,
                                     origin: origin)
        }
        let directoryName = id.rawValue
        let destination = packageURL(directoryName: directoryName)
        do {
            try FileManager.default.moveItem(at: staging, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        let record = ExtensionRecord(
            id: id, directoryName: directoryName, sourceKind: imported.kind,
            displayName: Self.displayName(manifest, package: destination) ?? imported.name,
            version: manifest["version_name"] as? String ?? manifest["version"] as? String ?? "",
            installedAt: Date(), isEnabled: false, allowsPrivateBrowsing: false,
            permissions: [:], hostPatterns: [:], origin: origin)
        records.append(record)
        try save()
        return snapshot(record)
    }

    /// Puts the staged package in place of `id`'s, keeping its folders and Chromium id.
    private func replace(_ id: ExtensionID, with staging: URL, manifest: [String: Any],
                         kind: ExtensionPackageImporter.SourceKind, name: String, origin: ExtensionOrigin?) async throws -> InstalledExtension {
        let fileManager = FileManager.default
        do {
            try await serially { [self] in
                let old = try self.record(id)
                if let chromiumID = old.chromiumID, running.contains(id) || old.isEnabled {
                    guard let engine else { throw ChromiumExtensionError.engineUnavailable }
                    try await engine.setEnabled(false, chromiumID: chromiumID)
                }
            }
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
        let old = try record(id)
        let destination = packageURL(directoryName: old.directoryName)
        let previous = stagingDirectory.appending(path: ExtensionID.generate().rawValue, directoryHint: .isDirectory)
        do {
            try fileManager.moveItem(at: destination, to: previous)
            do {
                try fileManager.moveItem(at: staging, to: destination)
            } catch {
                try? fileManager.moveItem(at: previous, to: destination)
                throw error
            }
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
        try? fileManager.removeItem(at: previous)
        let record = ExtensionRecord(
            id: id, directoryName: old.directoryName, sourceKind: kind,
            displayName: Self.displayName(manifest, package: destination) ?? name,
            version: manifest["version_name"] as? String ?? manifest["version"] as? String ?? "",
            installedAt: Date(), isEnabled: false, allowsPrivateBrowsing: false,
            permissions: [:], hostPatterns: [:], origin: origin,
            chromiumID: old.chromiumID, loadsNewFiles: old.chromiumID == nil ? nil : true)
        try update(id) { $0 = record }
        running.remove(id)
        loadErrors[id] = nil
        onChange?()
        return snapshot(record)
    }

    /// Turns the extension on in Chromium with the site access the person granted. Refused while a permission its
    /// manifest requires is not granted, because Chromium would grant it anyway.
    public func enable(_ id: ExtensionID) async throws {
        try await serially { [self] in
            let record = try record(id)
            let report = try capabilityReport(record)
            // A withheld permission is taken out of the copy Chromium loads, so it needs no grant.
            let missing = report.permissions.filter {
                $0.requirement == .required && $0.status != .granted && $0.support == .recognized
            }.map(\.name)
            guard missing.isEmpty else {
                throw ChromiumExtensionError.requiredPermissionsNotGranted(missing)
            }
            guard let engine else { throw ChromiumExtensionError.engineUnavailable }
            do {
                var chromiumID = record.chromiumID
                if chromiumID == nil || record.loadsNewFiles == true {
                    // Loading into the folder Chromium already knows reloads the extension under the same id.
                    let loaded = try await engine.load(package: packageURL(directoryName: record.directoryName),
                                                       into: loadedURL(directoryName: record.directoryName),
                                                       grantedOptionalPermissions: grantedOptionalPermissions(report))
                    // A new package with a different manifest key is a different extension to Chromium.
                    if let old = chromiumID, old != loaded { try await engine.uninstall(chromiumID: old) }
                    chromiumID = loaded
                    try update(id) {
                        $0.chromiumID = loaded
                        $0.loadsNewFiles = nil
                    }
                }
                guard let chromiumID else { return }
                // A first load has the manifest's whole site access until this narrows it.
                try await engine.setSiteAccess(grantedPatterns(try self.record(id)), chromiumID: chromiumID)
                try await engine.setEnabled(true, chromiumID: chromiumID)
                try update(id) { $0.isEnabled = true }
                running.insert(id)
                loadErrors[id] = nil
            } catch {
                loadErrors[id] = error.localizedDescription
                throw error
            }
            onChange?()
        }
    }

    /// Turns the extension off in Chromium; its files, decisions and extension storage stay.
    public func disable(_ id: ExtensionID) async throws {
        try await serially { [self] in
            let record = try record(id)
            if let chromiumID = record.chromiumID {
                guard let engine else { throw ChromiumExtensionError.engineUnavailable }
                try await engine.setEnabled(false, chromiumID: chromiumID)
            }
            running.remove(id)
            try update(id) { $0.isEnabled = false }
            onChange?()
        }
    }

    /// Removes the extension from Chromium, which deletes its extension storage, then its files and decisions.
    public func uninstall(_ id: ExtensionID) async throws {
        try await serially { [self] in
            let record = try record(id)
            try await removeFromEngine(record)
            records.removeAll { $0.id == id }
            running.remove(id)
            loadErrors[id] = nil
            try save()
            try? FileManager.default.removeItem(at: packageURL(directoryName: record.directoryName))
            try? FileManager.default.removeItem(at: loadedURL(directoryName: record.directoryName))
            onChange?()
        }
    }

    public func setPrivateBrowsingAccess(_ allowed: Bool, for id: ExtensionID) async throws {
        _ = try record(id)
        if allowed { throw ExtensionHostError.unsupportedByBrowser("extensions in private windows of a Chromium profile") }
    }

    /// Brings Chromium's list in line with this host's once the engine runs: Chromium loads its unpacked extensions
    /// by itself at start, so one whose state changed here without Chromium hearing it, or that Chromium lost, is
    /// corrected now.
    /// Returns the extensions that failed.
    @discardableResult
    public func restore() async -> [ExtensionID: Error] {
        guard records.contains(where: { $0.chromiumID != nil || $0.isEnabled }) else { return [:] }
        var failures: [ExtensionID: Error] = [:]
        await serially { [self] in
            guard let engine else { return }
            let list: [ChromiumLoadedExtension]
            do { list = try await engine.loadedExtensions() } catch {
                for record in records where record.isEnabled { failures[record.id] = error; loadErrors[record.id] = error.localizedDescription }
                return
            }
            let loaded = Dictionary(list.map { ($0.id, $0.isEnabled) }, uniquingKeysWith: { first, _ in first })
            for record in records {
                do {
                    if record.isEnabled {
                        if let chromiumID = record.chromiumID, loaded[chromiumID] != nil {
                            try await engine.setSiteAccess(grantedPatterns(record), chromiumID: chromiumID)
                            if loaded[chromiumID] != true { try await engine.setEnabled(true, chromiumID: chromiumID) }
                        } else {
                            let chromiumID = try await engine.load(
                                package: packageURL(directoryName: record.directoryName),
                                into: loadedURL(directoryName: record.directoryName),
                                grantedOptionalPermissions: grantedOptionalPermissions(try capabilityReport(record)))
                            try update(record.id) { $0.chromiumID = chromiumID }
                            try await engine.setSiteAccess(grantedPatterns(record), chromiumID: chromiumID)
                        }
                        running.insert(record.id)
                        loadErrors[record.id] = nil
                    } else if let chromiumID = record.chromiumID, loaded[chromiumID] == true {
                        try await engine.setEnabled(false, chromiumID: chromiumID)
                    }
                } catch {
                    failures[record.id] = error
                    loadErrors[record.id] = error.localizedDescription
                }
            }
        }
        onChange?()
        return failures
    }

    // MARK: - Permissions

    public func capabilityReport(for id: ExtensionID) async throws -> ExtensionCapabilityReport {
        try capabilityReportNow(for: id)
    }

    /// ``capabilityReport(for:)`` without waiting: this host reads it from the manifest and its own decisions.
    public func capabilityReportNow(for id: ExtensionID) throws -> ExtensionCapabilityReport {
        try capabilityReport(try record(id))
    }

    /// The report for an unpacked folder that is not installed, as it would read right after install.
    public static func capabilityReport(forPackageAt folder: URL) throws -> ExtensionCapabilityReport {
        let manifest = try manifest(in: folder)
        let record = ExtensionRecord(
            id: ExtensionID(rawValue: ""), directoryName: folder.lastPathComponent, sourceKind: .directory,
            displayName: displayName(manifest, package: folder) ?? folder.lastPathComponent,
            version: manifest["version"] as? String ?? "", installedAt: Date(), isEnabled: false,
            allowsPrivateBrowsing: false, permissions: [:], hostPatterns: [:])
        return build(record: record, manifest: manifest, packageURL: folder, isRunning: false, loadError: nil)
    }

    /// Records the decision. Denying a permission the manifest requires turns a running extension off, since
    /// Chromium cannot withhold it.
    public func setPermission(_ permission: String, _ decision: ExtensionPermissionDecision, for id: ExtensionID) async throws {
        if case .unavailableInHost(let reason)? = try capabilityReport(record(id)).permissions.first(where: { $0.name == permission })?.support,
           Self.stored(decision)?.granted == true {
            throw ExtensionHostError.unsupportedByBrowser(reason)
        }
        let before = grantedOptionalPermissions(try capabilityReport(record(id)))
        try update(id) { $0.permissions[permission] = Self.stored(decision) }
        let record = try record(id)
        let report = try capabilityReport(record)
        if record.isEnabled,
           report.permissions.contains(where: { $0.name == permission && $0.requirement == .required && $0.status != .granted }) {
            try await disable(id)
        } else if grantedOptionalPermissions(report) != before {
            try await loadAgain(id)
        }
    }

    /// Answers an extension's `chrome.permissions.request`, as Chrome would: everything asked for must be in the
    /// manifest, and what is already allowed needs no asking. Anything more goes to the person through
    /// `permissionPrompt`, as one question, and only their yes to all of it grants it; nothing is recorded for a no.
    /// Returns whether all of it is allowed now. Site patterns count as declared when the manifest names them, or
    /// names every site.
    public func requestPermissions(_ permissions: [String], origins: [String], for id: ExtensionID) async throws -> Bool {
        let report = try capabilityReport(record(id))
        var missingPermissions: Set<String> = []
        for name in Set(permissions) {
            guard let declared = report.permissions.first(where: { $0.name == name }), declared.support == .recognized else {
                throw ChromiumExtensionError.callRefused("Only permissions specified in the manifest may be requested.")
            }
            if declared.status != .granted { missingPermissions.insert(name) }
        }
        let everySite = report.hostAccess.contains { ["<all_urls>", "*://*/*"].contains($0.pattern) }
        var missingOrigins: Set<String> = []
        for pattern in Set(origins) {
            let declared = report.hostAccess.first { $0.pattern == pattern }
            guard Self.isMatchPattern(pattern), declared != nil || everySite else {
                throw ChromiumExtensionError.callRefused("Only permissions specified in the manifest may be requested.")
            }
            if declared?.status != .granted { missingOrigins.insert(pattern) }
        }
        if missingPermissions.isEmpty, missingOrigins.isEmpty { return true }
        guard let permissionPrompt else { return false }
        let answer = await permissionPrompt(ExtensionPermissionRequest(
            extensionID: id, extensionName: report.displayName, tab: nil,
            permissions: missingPermissions, hostPatterns: missingOrigins, urls: []))
        guard missingPermissions.isSubset(of: answer.allowedPermissions),
              missingOrigins.isSubset(of: answer.allowedHostPatterns) else { return false }
        let before = grantedOptionalPermissions(report)
        try update(id) { record in
            for name in missingPermissions { record.permissions[name] = StoredDecision(granted: true, expires: answer.expires) }
            for pattern in missingOrigins { record.hostPatterns[pattern] = StoredDecision(granted: true, expires: answer.expires) }
        }
        if grantedOptionalPermissions(try capabilityReport(record(id))) != before {
            try await loadAgain(id)
        } else if !missingOrigins.isEmpty {
            try await serially { [self] in
                let record = try record(id)
                guard let chromiumID = record.chromiumID, let engine else { return }
                try await engine.setSiteAccess(grantedPatterns(record), chromiumID: chromiumID)
            }
        }
        return true
    }

    /// Has Chromium load a turned-on extension's files again, with its allowed optional permissions as they are now;
    /// one that is off loads them when it is next turned on. Chromium restarts the extension, which closes its pages.
    private func loadAgain(_ id: ExtensionID) async throws {
        guard try record(id).chromiumID != nil else { return }
        try update(id) { $0.loadsNewFiles = true }
        if try record(id).isEnabled { try await enable(id) }
    }

    private func grantedOptionalPermissions(_ report: ExtensionCapabilityReport) -> Set<String> {
        Set(report.permissions.filter { $0.requirement == .optional && $0.support == .recognized && $0.status == .granted }.map(\.name))
    }

    /// Records the decision and narrows or widens a loaded extension's site access to match.
    public func setHostAccess(_ pattern: String, _ decision: ExtensionPermissionDecision, for id: ExtensionID) async throws {
        guard Self.isMatchPattern(pattern) else { throw ExtensionHostError.invalidMatchPattern(pattern) }
        try update(id) { $0.hostPatterns[pattern] = Self.stored(decision) }
        try await serially { [self] in
            let record = try record(id)
            guard let chromiumID = record.chromiumID, let engine else { return }
            try await engine.setSiteAccess(grantedPatterns(record), chromiumID: chromiumID)
        }
    }

    // MARK: - Private

    private func serially(_ work: @escaping @MainActor () async throws -> Void) async throws {
        let previous = queue
        let task = Task { @MainActor () -> Error? in
            await previous?.value
            do { try await work(); return nil } catch { return error }
        }
        queue = Task { _ = await task.value }
        if let error = await task.value { throw error }
    }

    private func serially(_ work: @escaping @MainActor () async -> Void) async {
        try? await serially { () async throws -> Void in await work() }
    }

    private func removeFromEngine(_ record: ExtensionRecord) async throws {
        guard let chromiumID = record.chromiumID else { return }
        guard let engine else { throw ChromiumExtensionError.engineUnavailable }
        try await engine.uninstall(chromiumID: chromiumID)
    }

    private func grantedPatterns(_ record: ExtensionRecord) -> [String] {
        record.hostPatterns.filter { Self.map($0.value) == .granted }.map(\.key).sorted()
    }

    private func capabilityReport(_ record: ExtensionRecord) throws -> ExtensionCapabilityReport {
        let url = packageURL(directoryName: record.directoryName)
        return Self.build(record: record, manifest: try Self.manifest(in: url), packageURL: url,
                          isRunning: running.contains(record.id), loadError: loadErrors[record.id])
    }

    private static func build(record: ExtensionRecord, manifest: [String: Any], packageURL: URL, isRunning: Bool,
                              loadError: String?) -> ExtensionCapabilityReport {
        let isPattern: (String) -> Bool = { $0 == "<all_urls>" || $0.contains("://") }
        let strings = CapabilityReportBuilder.strings
        var permissions: [ExtensionCapabilityReport.Permission] = []
        for (names, requirement) in [(strings(manifest["permissions"]), ExtensionCapabilityReport.Requirement.required),
                                     (strings(manifest["optional_permissions"]), .optional)] {
            for name in CapabilityReportBuilder.unique(names.filter { !isPattern($0) }) {
                let support: ExtensionCapabilityReport.Support = withheldPermissions[name].map { .unavailableInHost(reason: $0) }
                    ?? .recognized
                permissions.append(.init(name: name, requirement: requirement, support: support,
                                         status: map(record.permissions[name])))
            }
        }
        var hostAccess: [ExtensionCapabilityReport.HostAccess] = []
        for (patterns, requirement) in [(strings(manifest["host_permissions"]), ExtensionCapabilityReport.Requirement.required),
                                        (strings(manifest["optional_host_permissions"]), .optional)] {
            for pattern in CapabilityReportBuilder.unique(patterns) {
                hostAccess.append(.init(pattern: pattern, requirement: requirement,
                                        support: isMatchPattern(pattern) ? .recognized : .unrecognizedByEngine,
                                        status: map(record.hostPatterns[pattern])))
            }
        }
        let rulesets = CapabilityReportBuilder.rulesets(manifest: manifest, packageURL: packageURL)
        let contentRules: ExtensionCapabilityReport.ContentRules
        if rulesets.isEmpty {
            contentRules = .none
        } else if !record.isEnabled {
            contentRules = .inactive(reason: "The extension is disabled.", rulesets: rulesets)
        } else {
            contentRules = .permittedUnconfirmed(rulesets: rulesets)
        }
        let background = manifest["background"] as? [String: Any]
        return ExtensionCapabilityReport(
            extensionID: record.id, displayName: record.displayName, version: record.version,
            manifestVersion: (manifest["manifest_version"] as? NSNumber)?.doubleValue ?? 0,
            isEnabled: record.isEnabled, allowsPrivateBrowsing: false,
            permissions: permissions, hostAccess: hostAccess, engineWarnings: [],
            runtimeErrors: loadError.map { [$0] } ?? [], contentRules: contentRules,
            hasBackgroundContent: background?["service_worker"] != nil,
            hasInjectedContent: !(manifest["content_scripts"] as? [Any] ?? []).isEmpty,
            hasActionPopup: (manifest["action"] as? [String: Any])?["default_popup"] != nil)
    }

    /// Permissions Chromium honors that Loon deliberately does not give an extension here; `ChromiumBridgePackage`
    /// leaves them out of the copy Chromium loads.
    nonisolated static let withheldPermissions: [String: String] = [
        "nativeMessaging": "Loon has no native messaging bridge.",
    ]

    private static func map(_ stored: StoredDecision?) -> ExtensionCapabilityReport.Status {
        CapabilityReportBuilder.map(stored)
    }

    private static func stored(_ decision: ExtensionPermissionDecision) -> StoredDecision? {
        switch decision {
        case .grant(let expires): StoredDecision(granted: true, expires: expires)
        case .deny(let expires): StoredDecision(granted: false, expires: expires)
        case .reset: nil
        }
    }

    /// Chrome's match pattern shape: `<all_urls>`, or a scheme (or `*`), `://`, a host and a path starting with `/`.
    static func isMatchPattern(_ pattern: String) -> Bool {
        if pattern == "<all_urls>" { return true }
        guard let range = pattern.range(of: "://") else { return false }
        let scheme = pattern[..<range.lowerBound]
        guard ["*", "http", "https", "ws", "wss", "file", "ftp", "urn"].contains(scheme) else { return false }
        let rest = pattern[range.upperBound...]
        return rest.contains("/")
    }

    nonisolated static func manifest(in folder: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appending(path: "manifest.json"))
        guard let manifest = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ExtensionImportError.invalidManifest("the top level is not an object")
        }
        return manifest
    }

    /// The manifest's name, read through `_locales` when it is a `__MSG_name__` placeholder.
    static func displayName(_ manifest: [String: Any], package: URL) -> String? {
        guard let name = manifest["name"] as? String else { return nil }
        guard name.hasPrefix("__MSG_"), name.hasSuffix("__") else { return name }
        let key = String(name.dropFirst(6).dropLast(2)).lowercased()
        var locales = Locale.preferredLanguages.map { $0.replacingOccurrences(of: "-", with: "_") }
        if let fallback = manifest["default_locale"] as? String { locales.append(fallback) }
        for locale in locales + locales.map({ String($0.prefix(2)) }) {
            let file = package.appending(path: "_locales").appending(path: locale).appending(path: "messages.json")
            guard let data = try? Data(contentsOf: file),
                  let messages = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            for (messageKey, value) in messages where messageKey.lowercased() == key {
                if let message = (value as? [String: Any])?["message"] as? String { return message }
            }
        }
        return name
    }

    private func record(_ id: ExtensionID) throws -> ExtensionRecord {
        guard let record = records.first(where: { $0.id == id }) else { throw ExtensionHostError.unknownExtension(id) }
        return record
    }

    private func update(_ id: ExtensionID, _ change: (inout ExtensionRecord) -> Void) throws {
        guard let index = records.firstIndex(where: { $0.id == id }) else { throw ExtensionHostError.unknownExtension(id) }
        change(&records[index])
        try save()
    }

    private func save() throws { try stateFile.save(records) }

    private func snapshot(_ record: ExtensionRecord) -> InstalledExtension {
        InstalledExtension(
            id: record.id, displayName: record.displayName, version: record.version, installedAt: record.installedAt,
            isEnabled: record.isEnabled, isLoaded: running.contains(record.id), allowsPrivateBrowsing: false,
            sourceIsArchive: record.sourceKind == .zipArchive, loadError: loadErrors[record.id], origin: record.origin)
    }

    private var packagesDirectory: URL { configuration.storageDirectory.appending(path: "packages", directoryHint: .isDirectory) }
    private var stagingDirectory: URL { configuration.storageDirectory.appending(path: "staging", directoryHint: .isDirectory) }
    /// The copies Chromium runs, each the package plus the engine's own files. Chromium reads an unpacked extension
    /// from its folder at every start, so these stay as long as the extension is installed.
    private var loadedDirectory: URL { configuration.storageDirectory.appending(path: "loaded", directoryHint: .isDirectory) }

    private func packageURL(directoryName: String) -> URL {
        packagesDirectory.appending(path: directoryName, directoryHint: .isDirectory)
    }

    private func loadedURL(directoryName: String) -> URL {
        loadedDirectory.appending(path: directoryName, directoryHint: .isDirectory)
    }
}

public enum ChromiumExtensionError: Error, Equatable, Sendable, LocalizedError {
    case requiredPermissionsNotGranted([String])
    case engineUnavailable
    case engineRefused(String)
    /// An extension's own call refused, in Chrome's words, which the extension may be reading for.
    case callRefused(String)

    public var errorDescription: String? {
        switch self {
        case .requiredPermissionsNotGranted(let names):
            "Chromium runs an extension only with every permission it requires. Allow \(names.joined(separator: ", ")) first."
        case .engineUnavailable: "Chromium is not running for this profile."
        case .engineRefused(let detail): "Chromium could not load the extension: \(detail)"
        case .callRefused(let message): message
        }
    }
}
