// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit

/// Hosts the web extensions of one browser profile on system WebKit.
///
/// One host owns one `WKWebExtensionController`, attached to the profile's persistent website
/// data store and, by default, persistent extension storage keyed by the profile id. Profiles never
/// share a host, so extension sets, storage and grants stay separate.
///
/// Security posture:
/// - Installs copy a validated package into host-owned storage; nothing runs during import.
/// - Nothing is granted on install. Every permission and host pattern needs an explicit decision,
///   and runtime prompts go to the delegate, which denies by default.
/// - Private windows are invisible to an extension until the user opts that extension in.
/// - Native messaging is refused.
@MainActor
public final class ExtensionHost: Sendable {
    public struct Configuration {
        /// The profile this host serves. Also the identifier of its persistent extension storage.
        public var profileID: UUID
        /// A host-owned directory for unpacked packages and the install list.
        public var storageDirectory: URL
        /// The profile's persistent website data store.
        public var websiteDataStore: WKWebsiteDataStore
        /// Keep `storage.local` and similar data across launches. Turn off for throwaway profiles.
        public var persistsExtensionStorage: Bool
        public var importLimits: ExtensionImportLimits
        /// Allow Web Inspector on extension pages and workers.
        public var allowsInspection: Bool
        /// How long enabling waits for an extension's background content to start. WebKit never
        /// reports back for a service worker that fails while starting, so enabling stops waiting
        /// after this and records a ``InstalledExtension/loadError``; the extension stays loaded.
        public var backgroundStartupTimeout: Duration
        /// How many extensions may read their package and register with the engine at once. A slot is
        /// released as soon as registration returns, before the background readiness wait, so slow or
        /// failing workers never hold one. Values below 1 count as 1.
        public var registrationConcurrency: Int
        /// The browser name the extension's own pages and workers give in their user agent, after WebKit's
        /// "AppleWebKit/… (KHTML, like Gecko)", as tabs give theirs. Extensions tell browsers apart by it, and
        /// some stop when it names none: Bitwarden's background reads a null device and ends at start.
        public var applicationNameForUserAgent: String?

        public init(
            profileID: UUID,
            storageDirectory: URL,
            websiteDataStore: WKWebsiteDataStore,
            persistsExtensionStorage: Bool = true,
            importLimits: ExtensionImportLimits = .default,
            allowsInspection: Bool = false,
            backgroundStartupTimeout: Duration = .seconds(10),
            registrationConcurrency: Int = 4,
            applicationNameForUserAgent: String? = nil
        ) {
            self.profileID = profileID
            self.storageDirectory = storageDirectory
            self.websiteDataStore = websiteDataStore
            self.persistsExtensionStorage = persistsExtensionStorage
            self.importLimits = importLimits
            self.allowsInspection = allowsInspection
            self.backgroundStartupTimeout = backgroundStartupTimeout
            self.registrationConcurrency = registrationConcurrency
            self.applicationNameForUserAgent = applicationNameForUserAgent
        }
    }

    public let configuration: Configuration
    public weak var delegate: (any ExtensionHostDelegate)?
    /// The engine controller. Prefer ``configure(_:privateDataStore:)`` over attaching it by hand.
    public let controller: WKWebExtensionController

    public private(set) var windows: [ExtensionWindow] = []
    public private(set) var focusedWindow: ExtensionWindow?

    private var records: [ExtensionRecord] = [] { didSet { noteRequestBlocking() } }
    private var contexts: [ExtensionID: WKWebExtensionContext] = [:] { didSet { noteRequestBlocking() } }
    /// The current reload of each extension, by token, which still counts it as enabled for blocking. A newer
    /// reload replaces an older one's token, so only the reload that can still load the extension keeps it
    /// counted; each removes its own token only, and an explicit disable removes it whoever holds it.
    private var reloading: [ExtensionID: Int] = [:] { didSet { noteRequestBlocking() } }
    private var nextReload = 0
    /// Contexts the host has let go of that WebKit still holds until it has read their saved rules. WebKit takes
    /// one context per identifier, so an extension's next load waits for its entry here.
    private var departures: [ExtensionID: Task<Void, Never>] = [:]
    /// The load of the empty extension that keeps WebKit from ever holding none; see ``loadPlaceholder()``.
    private var placeholder: Task<Void, Never>?
    private var loadErrors: [ExtensionID: String] = [:]
    private var pendingLoads: [ExtensionID: Task<Void, Error>] = [:]
    /// Extensions whose uninstall has begun: their record stays until the data is gone, but nothing may
    /// load them again, or the load would outlive the record and its files.
    private var uninstalling: Set<ExtensionID> = []
    /// The ticket of each entry in `pendingLoads`, so a load can drop its own entry when it ends.
    private var pendingTickets: [ExtensionID: Int] = [:]
    /// Test seam: runs after a load has read the package and before it checks for supersession.
    var afterPackageRead: (@MainActor (ExtensionID) async -> Void)?
    /// Test seam: runs synchronously after a load registered its context with the engine.
    var afterRegistration: (@MainActor (ExtensionID) -> Void)?
    /// Test seam: runs after a load stopped waiting for its background content.
    var afterBackgroundContent: (@MainActor (ExtensionID) async -> Void)?
    /// Test seam: starts a context's background content in place of the engine.
    var startBackgroundContent: (@MainActor (WKWebExtensionContext, @escaping @MainActor (Error?) -> Void) -> Void)?
    /// Bumped by every unload so a load that started earlier does not resurrect the extension.
    private var generations: [ExtensionID: Int] = [:]
    private let registrationQueue: RegistrationQueue
    private let stateFile: ExtensionStateFile
    private let controllerDelegate = ControllerDelegate()
    private let permissionObservers = NotificationObservers()

    public init(configuration: Configuration) throws {
        guard configuration.websiteDataStore.isPersistent else { throw ExtensionHostError.profileStoreMustBePersistent }
        self.configuration = configuration
        registrationQueue = RegistrationQueue(readLimit: configuration.registrationConcurrency)

        let fileManager = FileManager.default
        for directory in [configuration.storageDirectory, Self.packagesDirectory(configuration), Self.stagingDirectory(configuration)] {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        stateFile = ExtensionStateFile(url: configuration.storageDirectory.appending(path: "extensions.json"))
        records = try stateFile.load()

        let controllerConfiguration: WKWebExtensionController.Configuration = configuration.persistsExtensionStorage
            ? .init(identifier: configuration.profileID)
            : .nonPersistent()
        controllerConfiguration.defaultWebsiteDataStore = configuration.websiteDataStore
        if let name = configuration.applicationNameForUserAgent {
            // The property hands out a copy, so the change is set back.
            let pages = controllerConfiguration.webViewConfiguration ?? WKWebViewConfiguration()
            pages.applicationNameForUserAgent = name
            controllerConfiguration.webViewConfiguration = pages
        }
        controller = WKWebExtensionController(configuration: controllerConfiguration)
        controllerDelegate.host = self
        controller.delegate = controllerDelegate
        observePermissionChanges()
    }

    // MARK: - Web view attachment

    /// Attaches a web view configuration to this profile's extensions and data store.
    ///
    /// Pass a non-persistent store for private windows; extensions act there only after
    /// ``setPrivateBrowsingAccess(_:for:)``.
    public func configure(_ webViewConfiguration: WKWebViewConfiguration, privateDataStore: WKWebsiteDataStore? = nil) throws {
        if let privateDataStore, privateDataStore.isPersistent { throw ExtensionHostError.privateStoreMustBeNonPersistent }
        webViewConfiguration.websiteDataStore = privateDataStore ?? configuration.websiteDataStore
        webViewConfiguration.webExtensionController = controller
    }

    // MARK: - Install lifecycle

    /// Every installed extension in install order.
    public var installedExtensions: [InstalledExtension] {
        records.map(snapshot)
    }

    /// Where each extension recorded in a profile's extension folder came from, read from its install list without
    /// starting a host, so a profile with no window open gets no engine, data store or restore. Empty when there is
    /// no list yet or it cannot be read.
    public nonisolated static func origins(storageDirectory: URL) -> [ExtensionID: ExtensionOrigin] {
        let records = (try? ExtensionStateFile(url: storageDirectory.appending(path: "extensions.json")).load()) ?? []
        var origins: [ExtensionID: ExtensionOrigin] = [:]
        for record in records { origins[record.id] = record.origin }
        return origins
    }

    public func installedExtension(_ id: ExtensionID) -> InstalledExtension? {
        records.first { $0.id == id }.map(snapshot)
    }

    /// Validates and copies an unpacked folder or `.zip` into host storage.
    ///
    /// The result is disabled, has no granted permissions and no private-window access. Show the
    /// ``capabilityReport(for:)`` to the user, apply their decisions, then ``enable(_:)``.
    ///
    /// With `replacing`, the new package takes that extension's place under the same id, so its extension
    /// storage stays; it too ends disabled with every decision and its private-window access cleared, as a fresh
    /// install would. The old package is removed only once the new one has been accepted.
    @discardableResult
    public func install(from source: URL, origin: ExtensionOrigin? = nil, replacing: ExtensionID? = nil) async throws -> InstalledExtension {
        if let replacing {
            guard records.contains(where: { $0.id == replacing }), !uninstalling.contains(replacing) else {
                throw ExtensionHostError.unknownExtension(replacing)
            }
        }
        let id = replacing ?? ExtensionID.generate()
        // A replacement's package gets a folder of its own, so the old one stays whole until the new one is in.
        let directoryName = replacing == nil ? id.rawValue : ExtensionID.generate().rawValue
        let staging = Self.stagingDirectory(configuration).appending(path: directoryName, directoryHint: .isDirectory)
        let limits = configuration.importLimits
        // Validation and copying read every byte of the package, so they run off the main actor.
        let imported = try await Task.detached(priority: .userInitiated) {
            try ExtensionPackageImporter.importPackage(from: source, into: staging, limits: limits)
        }.value

        let webExtension: WKWebExtension
        do {
            webExtension = try await WKWebExtension(resourceBaseURL: staging)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw ExtensionHostError.engineRejected(error.localizedDescription)
        }

        if let replacing {
            guard records.contains(where: { $0.id == replacing }), !uninstalling.contains(replacing) else {
                try? FileManager.default.removeItem(at: staging)
                throw ExtensionHostError.unknownExtension(replacing)
            }
        }
        let destination = packageURL(directoryName: directoryName)
        do {
            try FileManager.default.moveItem(at: staging, to: destination)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }

        let record = ExtensionRecord(
            id: id,
            directoryName: directoryName,
            sourceKind: imported.kind,
            displayName: webExtension.displayName ?? imported.name,
            version: webExtension.displayVersion ?? webExtension.version ?? "",
            installedAt: Date(),
            isEnabled: false,
            allowsPrivateBrowsing: false,
            permissions: [:],
            hostPatterns: [:],
            origin: origin
        )
        if let replacing, let index = records.firstIndex(where: { $0.id == replacing }) {
            do {
                try disable(replacing)
            } catch {
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
            let old = records[index]
            loadErrors[replacing] = nil
            records[index] = record
            do {
                try save()
            } catch {
                records[index] = old
                try? FileManager.default.removeItem(at: destination)
                throw error
            }
            await departures[replacing]?.value
            if old.directoryName != directoryName { try? FileManager.default.removeItem(at: packageURL(directoryName: old.directoryName)) }
            return snapshot(record)
        }
        records.append(record)
        try save()
        return snapshot(record)
    }

    /// Loads an installed extension into the engine with its recorded decisions.
    ///
    /// Concurrent calls for the same extension share one load.
    public func enable(_ id: ExtensionID) async throws {
        if uninstalling.contains(id) { throw ExtensionHostError.unknownExtension(id) }
        if contexts[id] != nil { return }
        let load = pendingLoads[id] ?? beginLoad(id)
        defer {
            // A disable during this load may already have let a newer load take the slot.
            if pendingLoads[id] == load { pendingLoads[id] = nil }
        }
        try await load.value
    }

    /// Starts a load synchronously: the call itself draws the load's registration ticket, so tickets
    /// follow the order of these calls and not the order in which the new tasks happen to start.
    private func beginLoad(_ id: ExtensionID) -> Task<Void, Error> {
        // Capture the generation now: the task may not start until after a disable has run.
        let generation = generations[id, default: 0]
        let ticket = registrationQueue.draw()
        let load = Task { try await self.load(id, generation: generation, ticket: ticket) }
        pendingLoads[id] = load
        pendingTickets[id] = ticket
        return load
    }

    private func load(_ id: ExtensionID, generation: Int, ticket: Int) async throws {
        defer {
            // A finished load must not stay joinable while restore awaits other extensions.
            if pendingTickets[id] == ticket {
                pendingLoads[id] = nil
                pendingTickets[id] = nil
            }
        }
        let context = try await register(id, generation: generation, ticket: ticket)
        // Like a browser starting an extension at install or launch: run the background once so
        // its event listeners are registered before the first tab or message event arrives. This
        // wait holds no ticket or slot, so a slow or failing worker delays only itself.
        if context.webExtension.hasBackgroundContent {
            await startBackground(of: context, id: id, generation: generation)
            await afterBackgroundContent?(id)
        }
    }

    /// Reads the package and registers it with the engine. Reads overlap up to the configured limit;
    /// registrations (`controller.load`) happen in ticket order, which is the order loads began, as
    /// reads complete. The ticket is finished before this returns, so the caller's readiness wait
    /// never holds up another extension.
    private func register(_ id: ExtensionID, generation: Int, ticket: Int) async throws -> WKWebExtensionContext {
        defer { registrationQueue.finish(ticket) }
        await registrationQueue.waitToRead(ticket)
        guard generations[id, default: 0] == generation else { throw ExtensionHostError.superseded(id) }
        let directoryName = try record(id).directoryName
        let webExtension: WKWebExtension
        do {
            webExtension = try await WKWebExtension(resourceBaseURL: packageURL(directoryName: directoryName))
        } catch {
            loadErrors[id] = error.localizedDescription
            throw ExtensionHostError.engineRejected(error.localizedDescription)
        }
        await afterPackageRead?(id)
        await departures[id]?.value
        await loadPlaceholder()
        await registrationQueue.waitToRegister(ticket)
        // Settings may have changed while the package was read; use the current ones.
        let record = try self.record(id)
        guard generations[id, default: 0] == generation else { throw ExtensionHostError.superseded(id) }

        let context = WKWebExtensionContext(for: webExtension)
        context.uniqueIdentifier = id.rawValue
        context.baseURL = URL(string: "webkit-extension://\(id.rawValue)/")!
        context.isInspectable = configuration.allowsInspection
        context.inspectionName = record.displayName
        context.hasAccessToPrivateData = record.allowsPrivateBrowsing
        apply(record, to: context)
        do {
            try controller.load(context)
        } catch {
            loadErrors[id] = error.localizedDescription
            throw ExtensionHostError.engineRejected(error.localizedDescription)
        }
        contexts[id] = context
        loadErrors[id] = nil
        try update(id) { $0.isEnabled = true }
        afterRegistration?(id)
        return context
    }

    /// Loads an empty extension beside the person's first one, and never unloads it.
    ///
    /// Pages report their loads to WebKit's extension controller while an extension is loaded. A report still on
    /// its way when the last one is unloaded makes WebKit end that page's process, so the page being opened is lost
    /// (https://bugs.webkit.org/show_bug.cgi?id=328608, in macOS 26.6.2). With this one loaded, none is the last.
    /// It asks for nothing, and without an identifier of its own WebKit stores nothing for it.
    private func loadPlaceholder() async {
        let load = placeholder ?? Task { [weak self, controller, configuration] in
            let folder = Self.stagingDirectory(configuration).appending(path: ExtensionID.generate().rawValue, directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: folder) }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(#"{"manifest_version": 3, "name": "Loon placeholder", "version": "1"}"#.utf8)
                    .write(to: folder.appending(path: "manifest.json"))
                try controller.load(WKWebExtensionContext(for: try await WKWebExtension(resourceBaseURL: folder)))
            } catch {
                // The person's extension still loads without it; the next load tries again.
                self?.placeholder = nil
            }
        }
        placeholder = load
        await load.value
    }

    /// Waits until the background content started, failed, or the startup timeout passed, whichever
    /// comes first. A result that arrives after the timeout still updates the load error, unless the
    /// extension was unloaded since.
    private func startBackground(of context: WKWebExtensionContext, id: ExtensionID, generation: Int) async {
        let timeout = configuration.backgroundStartupTimeout
        let start = startBackgroundContent ?? { context, completion in
            context.loadBackgroundContent { completion($0) }
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var waiting = true
            var reported = false
            var timer: Task<Void, Never>?
            func stopWaiting() {
                guard waiting else { return }
                waiting = false
                timer?.cancel()
                continuation.resume()
            }
            timer = Task { @MainActor [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                if !reported, let self, self.generations[id, default: 0] == generation {
                    let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
                    self.loadErrors[id] = "The background content did not start within \(seconds.formatted()) seconds."
                }
                stopWaiting()
            }
            start(context) { [weak self] error in
                reported = true
                if let self, self.generations[id, default: 0] == generation {
                    self.loadErrors[id] = error?.localizedDescription
                }
                stopWaiting()
            }
        }
    }

    /// Unloads the extension. Its files, storage and decisions are kept for a later ``enable(_:)``.
    public func disable(_ id: ExtensionID) throws {
        _ = try record(id)
        reloading[id] = nil
        try unload(id)
    }

    private func unload(_ id: ExtensionID) throws {
        supersedeLoads(of: id)
        try release(id)
        try update(id) { $0.isEnabled = false }
    }

    /// Lets go of an extension's running context. The host counts it as unloaded from here on; WebKit unloads
    /// one that may block requests only after ``SavedRuleReads``, or the unload could end the app.
    private func release(_ id: ExtensionID) throws {
        guard let context = contexts.removeValue(forKey: id) else { return }
        guard Self.mayBlockRequests(context) else { return try controller.unload(context) }
        departures[id] = Task { [weak self, controller] in
            await SavedRuleReads.finish(in: context)
            // Throws only for a context that is no longer loaded.
            try? controller.unload(context)
            self?.departures[id] = nil
        }
    }

    /// Waits until WebKit has unloaded every extension this host let go of, so nothing of theirs still runs
    /// when a profile's data is removed.
    public func waitForUnloads() async {
        for departure in departures.values { await departure.value }
    }

    /// Removes the extension, its package files, its extension storage and its decisions.
    public func uninstall(_ id: ExtensionID) async throws {
        let record = try record(id)
        // One uninstall at a time: a second one would redo this one's work, and its end would release
        // this one's hold.
        if uninstalling.contains(id) { throw ExtensionHostError.unknownExtension(id) }
        // Marked before the first await, so an enable during the awaits below is refused.
        uninstalling.insert(id)
        defer { uninstalling.remove(id) }
        supersedeLoads(of: id)
        try release(id)
        await departures[id]?.value
        let dataRecords = await controller.dataRecords(ofTypes: WKWebExtensionController.allExtensionDataTypes)
        let owned = dataRecords.filter { $0.uniqueIdentifier == id.rawValue }
        if !owned.isEmpty {
            await withCheckedContinuation { continuation in
                controller.removeData(ofTypes: WKWebExtensionController.allExtensionDataTypes, from: owned) { continuation.resume() }
            }
        }
        records.removeAll { $0.id == id }
        loadErrors[id] = nil
        try save()
        try? FileManager.default.removeItem(at: packageURL(directoryName: record.directoryName))
    }

    /// Removes the extension storage (`storage.local`, `storage.session`, `storage.sync`) that WebKit
    /// keeps under a deleted profile's id. It uses a controller of its own, so the profile needs no
    /// running host. Throws unless WebKit afterwards reports no stored data for any extension.
    public static func removePersistentStorage(profileID: UUID) async throws {
        let controller = WKWebExtensionController(configuration: .init(identifier: profileID))
        let types = WKWebExtensionController.allExtensionDataTypes
        let records = await controller.dataRecords(ofTypes: types)
        if !records.isEmpty {
            await withCheckedContinuation { continuation in
                controller.removeData(ofTypes: types, from: records) { continuation.resume() }
            }
        }
        // WebKit keeps a record for an extension it knew, with an "unable to calculate" error once
        // its storage file is gone; only stored bytes count.
        let remaining = await controller.dataRecords(ofTypes: types).filter { $0.totalSizeInBytes > 0 }
        guard remaining.isEmpty else {
            throw ExtensionHostError.storageNotRemoved(remaining.map(\.uniqueIdentifier).sorted())
        }
    }

    /// Unloads every running extension without changing any setting, for example when the
    /// profile closes or the app quits. ``restore()`` brings them back; ``waitForUnloads()`` says when WebKit
    /// is done with them.
    public func unloadAll() {
        for id in Set(contexts.keys).union(pendingLoads.keys) {
            supersedeLoads(of: id)
        }
        for id in contexts.keys { try? release(id) }
    }

    /// Makes any in-flight load of `id` stale, so it cannot resurrect the extension and a later
    /// ``enable(_:)`` starts a fresh load instead of joining the stale one.
    private func supersedeLoads(of id: ExtensionID) {
        generations[id, default: 0] += 1
        pendingLoads[id] = nil
        pendingTickets[id] = nil
    }

    /// Enables every extension recorded as enabled. Returns the ones that failed, which stay installed
    /// and report their ``InstalledExtension/loadError``.
    @discardableResult
    public func restore() async -> [ExtensionID: Error] {
        let ids = records.filter { $0.isEnabled && contexts[$0.id] == nil && !uninstalling.contains($0.id) }.map(\.id)
        // Begin every load now, synchronously and in install order. That order is the registration
        // order, and each extension's registration waits only for the registrations ahead of it,
        // never for another extension's background.
        let loads = ids.map { pendingLoads[$0] ?? beginLoad($0) }
        var failures: [ExtensionID: Error] = [:]
        for (id, load) in zip(ids, loads) {
            do { try await load.value } catch { failures[id] = error }
            if pendingLoads[id] == load { pendingLoads[id] = nil }
        }
        return failures
    }

    // MARK: - Permissions and capabilities

    public func capabilityReport(for id: ExtensionID) async throws -> ExtensionCapabilityReport {
        let record = try record(id)
        let url = packageURL(directoryName: record.directoryName)
        if let context = contexts[id] {
            return CapabilityReportBuilder.build(record: record, extension: context.webExtension, context: context, packageURL: url)
        }
        let webExtension = try await WKWebExtension(resourceBaseURL: url)
        return CapabilityReportBuilder.build(record: record, extension: webExtension, context: nil, packageURL: url)
    }

    /// The report for an unpacked folder that is not installed, as it would read right after ``install(from:origin:replacing:)``:
    /// disabled, nothing decided. It only reads the folder; give it a copy the host does not own.
    public static func capabilityReport(forPackageAt folder: URL) async throws -> ExtensionCapabilityReport {
        let webExtension: WKWebExtension
        do {
            webExtension = try await WKWebExtension(resourceBaseURL: folder)
        } catch {
            throw ExtensionHostError.engineRejected(error.localizedDescription)
        }
        let record = ExtensionRecord(
            id: ExtensionID(rawValue: ""), directoryName: folder.lastPathComponent, sourceKind: .directory,
            displayName: webExtension.displayName ?? "", version: webExtension.displayVersion ?? webExtension.version ?? "",
            installedAt: Date(), isEnabled: false, allowsPrivateBrowsing: false, permissions: [:], hostPatterns: [:])
        return CapabilityReportBuilder.build(record: record, extension: webExtension, context: nil, packageURL: folder)
    }

    /// Records a user decision for an API permission such as `"storage"` or `"declarativeNetRequest"`.
    ///
    /// Takes effect immediately for a running extension. WebKit applies declarative rule lists only
    /// when an extension loads, so a change that affects them reloads the extension.
    public func setPermission(_ permission: String, _ decision: ExtensionPermissionDecision, for id: ExtensionID) async throws {
        try update(id) { $0.permissions[permission] = Self.stored(decision) }
        guard let context = contexts[id] else { return }
        if context.webExtension.hasContentModificationRules, Self.ruleListPermissions.contains(permission) {
            // The outgoing context keeps its old grant: without it, SavedRuleReads could not ask for its rules.
            return try await reload(id)
        }
        Self.apply(decision, permission: WKWebExtension.Permission(rawValue: permission), to: context)
        noteRequestBlocking()
    }

    /// Records a user decision for a host match pattern such as `"https://example.com/*"`.
    ///
    /// Takes effect immediately for a running extension; one with declarative rules is reloaded,
    /// because host access can change which of its rules apply.
    public func setHostAccess(_ pattern: String, _ decision: ExtensionPermissionDecision, for id: ExtensionID) async throws {
        let matchPattern: WKWebExtension.MatchPattern
        do { matchPattern = try WKWebExtension.MatchPattern(string: pattern) } catch { throw ExtensionHostError.invalidMatchPattern(pattern) }
        try update(id) { $0.hostPatterns[pattern] = Self.stored(decision) }
        guard let context = contexts[id] else { return }
        Self.apply(decision, pattern: matchPattern, to: context)
        if context.webExtension.hasContentModificationRules {
            try await reload(id)
        }
    }

    /// Whether an enabled extension may be filtering this profile's page requests with declarative
    /// rules: one granted a permission that lets it add them. Static or dynamic, WebKit compiles them
    /// without saying when they apply, so this is the permission, not confirmed filtering. Requests the
    /// browser makes outside WebKit, such as icon reads, never pass through these rules.
    /// A reload counts as enabled throughout, and a grant counts once either the stored decision or the
    /// running context holds it, so the answer never drops while a change is being applied.
    public var mayBlockRequests: Bool {
        records.contains { record in
            guard record.isEnabled || reloading[record.id] != nil else { return false }
            if let context = contexts[record.id], Self.mayBlockRequests(context) { return true }
            return Self.blockingPermissions.contains { name in
                guard let stored = record.permissions[name], stored.expires.map({ $0 > Date() }) ?? true else { return false }
                return stored.granted
            }
        }
    }

    private static let blockingPermissions = ["declarativeNetRequest", "declarativeNetRequestWithHostAccess"]

    private static func mayBlockRequests(_ context: WKWebExtensionContext) -> Bool {
        blockingPermissions.contains {
            [.grantedExplicitly, .grantedImplicitly].contains(context.permissionStatus(for: WKWebExtension.Permission(rawValue: $0)))
        }
    }

    /// Called when `mayBlockRequests` turns true, so work the browser does outside WebKit can stop. Every
    /// change it reads from (records, loaded contexts, reloads and a running context's grants) notes it.
    public var onRequestBlockingStart: (@MainActor () -> Void)?
    private var wasBlockingRequests = false

    private func noteRequestBlocking() {
        let now = mayBlockRequests
        defer { wasBlockingRequests = now }
        if now, !wasBlockingRequests { onRequestBlockingStart?() }
    }

    private static let ruleListPermissions: Set<String> = [
        "declarativeNetRequest", "declarativeNetRequestWithHostAccess", "declarativeNetRequestFeedback",
    ]

    /// Opts an extension in or out of private windows. Off by default; takes effect on the next load.
    public func setPrivateBrowsingAccess(_ allowed: Bool, for id: ExtensionID) async throws {
        let current = try record(id)
        guard current.allowsPrivateBrowsing != allowed else { return }
        try update(id) { $0.allowsPrivateBrowsing = allowed }
        // The engine only honors this flag at load, so reload a running extension.
        if contexts[id] != nil { try await reload(id) }
    }

    private func reload(_ id: ExtensionID) async throws {
        let token = nextReload
        nextReload += 1
        reloading[id] = token
        defer { if reloading[id] == token { reloading[id] = nil } }
        try unload(id)
        try await enable(id)
    }

    // MARK: - Actions

    public func actionState(for id: ExtensionID, in tab: ExtensionTab? = nil) -> ExtensionActionState? {
        contexts[id]?.action(for: tab).map { state(of: $0, id: id) }
    }

    public func actionIcon(for id: ExtensionID, size: CGSize, in tab: ExtensionTab? = nil) -> NSImage? {
        contexts[id]?.action(for: tab)?.icon(for: size)
    }

    /// The extension's options page (`options_ui` or `options_page`) while it is loaded, which the browser shows when
    /// the person asks for it or the extension calls `runtime.openOptionsPage()`.
    public func optionsPageURL(for id: ExtensionID) -> URL? {
        contexts[id]?.optionsPageURL
    }

    public func packageFolder(_ id: ExtensionID) -> URL? {
        records.first { $0.id == id }.map { packageURL(directoryName: $0.directoryName) }
    }

    /// The configuration of a web view that shows the extension's own pages, such as its options page, while it is
    /// loaded. WebKit refuses those pages to a web view made with any other configuration, a tab's included.
    public func pageConfiguration(for id: ExtensionID) -> WKWebViewConfiguration? {
        contexts[id]?.webViewConfiguration
    }

    /// Runs the extension's toolbar action for a tab, as when the user clicks its button. If the
    /// action has a popup, the delegate receives it through ``ExtensionHostDelegate/extensionHost(_:present:)``.
    public func performAction(for id: ExtensionID, in tab: ExtensionTab?) throws {
        guard let context = contexts[id] else { throw ExtensionHostError.notEnabled(id) }
        if let tab { try requireOpen(tab) }
        context.performAction(for: tab)
    }

    /// The command of a loaded extension whose keyboard shortcut (its manifest's `commands`) `event` is, first in
    /// install order. In a private window only extensions opted into private windows count. Performing it
    /// (`WKWebExtensionContext.performCommand`) acts on the focused window's active tab.
    public func command(for event: NSEvent, inPrivateWindow: Bool) -> WKWebExtension.Command? {
        for record in records where !inPrivateWindow || record.allowsPrivateBrowsing {
            if let command = contexts[record.id]?.command(for: event) { return command }
        }
        return nil
    }

    // MARK: - Menus

    /// The items enabled extensions made for a tab's own menu (`menus.create` or `contextMenus.create` with the `tab`
    /// context), extension by extension in install order. In a private window only extensions opted into private
    /// windows add theirs. Choosing one fires that extension's `onClicked` with the tab.
    ///
    /// These are only the tab's items: WebKit itself adds extensions' page, link, selection and media items to a web
    /// view's right-click menu, and the shell never sees them as an extension's.
    public func menuItems(for tab: ExtensionTab) -> [NSMenuItem] {
        guard tab.host === self, tab.window != nil else { return [] }
        let isPrivate = tab.window?.isPrivate == true
        return records.compactMap { contexts[$0.id] }
            .filter { !isPrivate || $0.hasAccessToPrivateData }
            .flatMap { $0.menuItems(for: tab) }
    }

    // MARK: - Window and tab events

    public func openWindow(_ window: ExtensionWindow, focus: Bool = true) throws {
        guard !windows.contains(window) else { throw ExtensionHostError.windowAlreadyOpen }
        windows.append(window)
        controller.didOpenWindow(window)
        if focus { focusWindow(window) }
    }

    /// Closes the window and every tab still in it.
    public func closeWindow(_ window: ExtensionWindow) throws {
        guard windows.contains(window) else { throw ExtensionHostError.windowNotOpen }
        for tab in window.tabs.reversed() {
            window.tabs.removeAll { $0 === tab }
            tab.window = nil
            tab.host = nil
            controller.didCloseTab(tab, windowIsClosing: true)
        }
        window.activeTab = nil
        windows.removeAll { $0 === window }
        if focusedWindow === window { focusWindow(nil) }
        controller.didCloseWindow(window)
    }

    /// Records which window has focus; nil when none of this profile's windows do.
    public func focusWindow(_ window: ExtensionWindow?) {
        guard window.map({ windows.contains($0) }) ?? true, focusedWindow !== window else { return }
        focusedWindow = window
        controller.didFocusWindow(window)
    }

    /// Adds a tab to an open window. The tab's web view must be configured by this host, on the
    /// profile store for normal windows or a non-persistent store for private ones.
    public func openTab(_ tab: ExtensionTab, in window: ExtensionWindow, at index: Int? = nil, activate: Bool = true) throws {
        guard windows.contains(window) else { throw ExtensionHostError.windowNotOpen }
        guard tab.host == nil, !windows.contains(where: { $0.tabs.contains(tab) }) else { throw ExtensionHostError.tabAlreadyOpen }
        try checkAttachment(of: tab, in: window)
        window.tabs.insert(tab, at: min(max(index ?? window.tabs.count, 0), window.tabs.count))
        tab.window = window
        tab.host = self
        controller.didOpenTab(tab)
        if activate || window.activeTab == nil { try activateTab(tab) }
    }

    public func activateTab(_ tab: ExtensionTab) throws {
        try requireOpen(tab)
        guard let window = tab.window, window.activeTab !== tab else { return }
        let previous = window.activeTab
        window.activeTab = tab
        controller.didActivateTab(tab, previousActiveTab: previous)
    }

    public func closeTab(_ tab: ExtensionTab) throws {
        try requireOpen(tab)
        guard let window = tab.window else { return }
        let index = window.tabs.firstIndex(of: tab) ?? 0
        window.tabs.remove(at: index)
        tab.window = nil
        tab.host = nil
        controller.didCloseTab(tab, windowIsClosing: false)
        if window.activeTab === tab {
            window.activeTab = nil
            if !window.tabs.isEmpty { try activateTab(window.tabs[min(index, window.tabs.count - 1)]) }
        }
    }

    /// Moves a tab within its window or into another open window of this profile, keeping its identity.
    public func moveTab(_ tab: ExtensionTab, to window: ExtensionWindow, at index: Int) throws {
        try requireOpen(tab)
        guard windows.contains(window) else { throw ExtensionHostError.windowNotOpen }
        guard let oldWindow = tab.window, let oldIndex = oldWindow.tabs.firstIndex(of: tab) else { throw ExtensionHostError.tabNotOpen }
        guard oldWindow.isPrivate == window.isPrivate else { throw ExtensionHostError.privacyMismatch }
        oldWindow.tabs.remove(at: oldIndex)
        window.tabs.insert(tab, at: min(max(index, 0), window.tabs.count))
        tab.window = window
        controller.didMoveTab(tab, from: oldIndex, in: oldWindow)
        if oldWindow !== window {
            if oldWindow.activeTab === tab {
                oldWindow.activeTab = nil
                if let next = oldWindow.tabs.first { try activateTab(next) }
            }
            try activateTab(tab)
        }
    }

    /// Reports a tab change the host cannot observe itself, such as size or zoom.
    /// URL, title and loading changes are observed automatically.
    public func tabPropertiesChanged(_ tab: ExtensionTab, _ properties: WKWebExtension.TabChangedProperties) {
        guard tab.host === self, !properties.isEmpty else { return }
        controller.didChangeTabProperties(properties, for: tab)
    }

    // MARK: - Engine callbacks

    fileprivate func extensionID(for context: WKWebExtensionContext) -> ExtensionID? {
        contexts.first { $0.value === context }?.key
    }

    fileprivate func visibleWindows(for context: WKWebExtensionContext) -> [ExtensionWindow] {
        windows.filter { !$0.isPrivate || context.hasAccessToPrivateData }
    }

    fileprivate func prompt(
        _ context: WKWebExtensionContext,
        tab: (any WKWebExtensionTab)?,
        permissions: Set<String> = [],
        patterns: Set<String> = [],
        urls: Set<URL> = []
    ) async -> ExtensionPermissionResponse {
        guard let id = extensionID(for: context), let delegate else { return .denyAll }
        let request = ExtensionPermissionRequest(
            extensionID: id,
            extensionName: context.webExtension.displayName ?? id.rawValue,
            tab: tab as? ExtensionTab,
            permissions: permissions,
            hostPatterns: patterns,
            urls: urls
        )
        var response = await delegate.extensionHost(self, promptFor: request)
        // A prompt can only grant what was asked.
        response.allowedPermissions.formIntersection(permissions)
        response.allowedHostPatterns.formIntersection(patterns)
        response.allowedURLs.formIntersection(urls)
        return response
    }

    fileprivate func actionDidUpdate(_ action: WKWebExtension.Action, context: WKWebExtensionContext) {
        guard let id = extensionID(for: context) else { return }
        delegate?.extensionHost(self, actionDidChange: state(of: action, id: id))
    }

    fileprivate func presentPopup(_ action: WKWebExtension.Action, context: WKWebExtensionContext) async throws {
        guard let id = extensionID(for: context), let webView = action.popupWebView else {
            throw ExtensionHostError.unsupportedByBrowser("action popups")
        }
        guard let delegate else { throw ExtensionHostError.unsupportedByBrowser("action popups") }
        try await delegate.extensionHost(self, present: ExtensionActionPopup(extensionID: id, action: action, webView: webView))
    }

    fileprivate func openTab(_ configuration: WKWebExtension.TabConfiguration, context: WKWebExtensionContext) async throws -> ExtensionTab {
        guard let id = extensionID(for: context), let delegate else { throw ExtensionHostError.unsupportedByBrowser("tabs.create") }
        let request = ExtensionOpenTabRequest(
            extensionID: id,
            url: configuration.url,
            window: configuration.window as? ExtensionWindow,
            index: configuration.window == nil ? nil : configuration.index,
            active: configuration.shouldBeActive,
            pinned: configuration.shouldBePinned,
            muted: configuration.shouldBeMuted,
            parent: configuration.parentTab as? ExtensionTab
        )
        let tab = try await delegate.extensionHost(self, openTab: request)
        guard tab.host === self else { throw ExtensionHostError.tabNotOpen }
        return tab
    }

    fileprivate func openWindow(_ configuration: WKWebExtension.WindowConfiguration, context: WKWebExtensionContext) async throws -> ExtensionWindow {
        guard let id = extensionID(for: context), let delegate else { throw ExtensionHostError.unsupportedByBrowser("windows.create") }
        if configuration.shouldBePrivate, !context.hasAccessToPrivateData { throw ExtensionHostError.privacyMismatch }
        let frame = configuration.frame
        let request = ExtensionOpenWindowRequest(
            extensionID: id,
            urls: configuration.tabURLs,
            isPrivate: configuration.shouldBePrivate,
            focused: configuration.shouldBeFocused,
            type: configuration.windowType,
            frame: frame.origin.x.isNaN || frame.size.width.isNaN ? nil : frame
        )
        let window = try await delegate.extensionHost(self, openWindow: request)
        guard windows.contains(window) else { throw ExtensionHostError.windowNotOpen }
        return window
    }

    fileprivate func openOptionsPage(context: WKWebExtensionContext) async throws {
        guard let id = extensionID(for: context), let url = context.optionsPageURL, let delegate else {
            throw ExtensionHostError.unsupportedByBrowser("options pages")
        }
        try await delegate.extensionHost(self, openOptionsPageFor: id, url: url)
    }

    // MARK: - Private

    private func state(of action: WKWebExtension.Action, id: ExtensionID) -> ExtensionActionState {
        ExtensionActionState(
            extensionID: id,
            tab: action.associatedTab as? ExtensionTab,
            label: action.label,
            badgeText: action.badgeText,
            hasUnreadBadgeText: action.hasUnreadBadgeText,
            isEnabled: action.isEnabled,
            presentsPopup: action.presentsPopup
        )
    }

    private func requireOpen(_ tab: ExtensionTab) throws {
        guard tab.host === self, tab.window != nil else { throw ExtensionHostError.tabNotOpen }
    }

    private func checkAttachment(of tab: ExtensionTab, in window: ExtensionWindow) throws {
        guard let webView = tab.webView else { throw ExtensionHostError.tabClosed }
        let attached = webView.configuration
        guard attached.webExtensionController === controller else { throw ExtensionHostError.wrongProfile }
        if window.isPrivate {
            guard !attached.websiteDataStore.isPersistent else { throw ExtensionHostError.privacyMismatch }
        } else {
            guard attached.websiteDataStore === configuration.websiteDataStore else {
                throw attached.websiteDataStore.isPersistent ? ExtensionHostError.wrongProfile : ExtensionHostError.privacyMismatch
            }
        }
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

    private func save() throws {
        try stateFile.save(records)
    }

    private func snapshot(_ record: ExtensionRecord) -> InstalledExtension {
        InstalledExtension(
            id: record.id,
            displayName: record.displayName,
            version: record.version,
            installedAt: record.installedAt,
            isEnabled: record.isEnabled,
            isLoaded: contexts[record.id] != nil,
            allowsPrivateBrowsing: record.allowsPrivateBrowsing,
            sourceIsArchive: record.sourceKind == .zipArchive,
            loadError: loadErrors[record.id],
            origin: record.origin
        )
    }

    private func packageURL(directoryName: String) -> URL {
        Self.packagesDirectory(configuration).appending(path: directoryName, directoryHint: .isDirectory)
    }

    private static func packagesDirectory(_ configuration: Configuration) -> URL {
        configuration.storageDirectory.appending(path: "packages", directoryHint: .isDirectory)
    }

    private static func stagingDirectory(_ configuration: Configuration) -> URL {
        configuration.storageDirectory.appending(path: "staging", directoryHint: .isDirectory)
    }

    private func apply(_ record: ExtensionRecord, to context: WKWebExtensionContext) {
        for (name, stored) in record.permissions {
            Self.apply(Self.decision(stored), permission: WKWebExtension.Permission(rawValue: name), to: context)
        }
        for (pattern, stored) in record.hostPatterns {
            guard let matchPattern = try? WKWebExtension.MatchPattern(string: pattern) else { continue }
            Self.apply(Self.decision(stored), pattern: matchPattern, to: context)
        }
    }

    private static func apply(_ decision: ExtensionPermissionDecision, permission: WKWebExtension.Permission, to context: WKWebExtensionContext) {
        switch decision {
        case .grant(let expires): context.setPermissionStatus(.grantedExplicitly, for: permission, expirationDate: expires)
        case .deny(let expires): context.setPermissionStatus(.deniedExplicitly, for: permission, expirationDate: expires)
        case .reset: context.setPermissionStatus(.unknown, for: permission)
        }
    }

    private static func apply(_ decision: ExtensionPermissionDecision, pattern: WKWebExtension.MatchPattern, to context: WKWebExtensionContext) {
        switch decision {
        case .grant(let expires): context.setPermissionStatus(.grantedExplicitly, for: pattern, expirationDate: expires)
        case .deny(let expires): context.setPermissionStatus(.deniedExplicitly, for: pattern, expirationDate: expires)
        case .reset: context.setPermissionStatus(.unknown, for: pattern)
        }
    }

    private static func stored(_ decision: ExtensionPermissionDecision) -> StoredDecision? {
        switch decision {
        case .grant(let expires): StoredDecision(granted: true, expires: expires)
        case .deny(let expires): StoredDecision(granted: false, expires: expires)
        case .reset: nil
        }
    }

    private static func decision(_ stored: StoredDecision) -> ExtensionPermissionDecision {
        stored.granted ? .grant(expires: stored.expires) : .deny(expires: stored.expires)
    }

    /// Keeps the install list in step with grants the engine makes itself, for example from prompts.
    private func observePermissionChanges() {
        let names: [Notification.Name] = [
            WKWebExtensionContext.permissionsWereGrantedNotification,
            WKWebExtensionContext.permissionsWereDeniedNotification,
            WKWebExtensionContext.grantedPermissionsWereRemovedNotification,
            WKWebExtensionContext.deniedPermissionsWereRemovedNotification,
            WKWebExtensionContext.permissionMatchPatternsWereGrantedNotification,
            WKWebExtensionContext.permissionMatchPatternsWereDeniedNotification,
            WKWebExtensionContext.grantedPermissionMatchPatternsWereRemovedNotification,
            WKWebExtensionContext.deniedPermissionMatchPatternsWereRemovedNotification,
        ]
        permissionObservers.tokens = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let context = notification.object as? WKWebExtensionContext
                MainActor.assumeIsolated {
                    guard let self, let context, let id = self.extensionID(for: context) else { return }
                    try? self.syncDecisions(from: context, id: id)
                    // The record may already match, so its change notes nothing; the context's grant still moved.
                    self.noteRequestBlocking()
                }
            }
        }
    }

    private func syncDecisions(from context: WKWebExtensionContext, id: ExtensionID) throws {
        func expiry(_ date: Date) -> Date? { date == .distantFuture ? nil : date }
        var permissions: [String: StoredDecision] = [:]
        for (permission, date) in context.deniedPermissions { permissions[permission.rawValue] = StoredDecision(granted: false, expires: expiry(date)) }
        for (permission, date) in context.grantedPermissions { permissions[permission.rawValue] = StoredDecision(granted: true, expires: expiry(date)) }
        var patterns: [String: StoredDecision] = [:]
        for (pattern, date) in context.deniedPermissionMatchPatterns { patterns[pattern.string] = StoredDecision(granted: false, expires: expiry(date)) }
        for (pattern, date) in context.grantedPermissionMatchPatterns { patterns[pattern.string] = StoredDecision(granted: true, expires: expiry(date)) }
        let current = try record(id)
        guard current.permissions != permissions || current.hostPatterns != patterns else { return }
        try update(id) {
            $0.permissions = permissions
            $0.hostPatterns = patterns
        }
    }
}

/// Bridges `WKWebExtensionControllerDelegate` to ``ExtensionHost`` without exposing NSObject on the host.
@MainActor
private final class ControllerDelegate: NSObject, WKWebExtensionControllerDelegate {
    weak var host: ExtensionHost?

    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        host?.visibleWindows(for: extensionContext) ?? []
    }

    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        guard let host, let focused = host.focusedWindow else { return nil }
        return host.visibleWindows(for: extensionContext).contains(focused) ? focused : nil
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissions permissions: Set<WKWebExtension.Permission>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void
    ) {
        let reply = UncheckedSendable(completionHandler)
        Task { @MainActor [weak host] in
            guard let host else { return reply.value([], nil) }
            let response = await host.prompt(extensionContext, tab: tab, permissions: Set(permissions.map(\.rawValue)))
            reply.value(Set(response.allowedPermissions.map(WKWebExtension.Permission.init(rawValue:))), response.expires)
        }
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void
    ) {
        let reply = UncheckedSendable(completionHandler)
        Task { @MainActor [weak host] in
            guard let host else { return reply.value([], nil) }
            let response = await host.prompt(extensionContext, tab: tab, patterns: Set(matchPatterns.map(\.string)))
            reply.value(matchPatterns.filter { response.allowedHostPatterns.contains($0.string) }, response.expires)
        }
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionToAccess urls: Set<URL>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<URL>, Date?) -> Void
    ) {
        let reply = UncheckedSendable(completionHandler)
        Task { @MainActor [weak host] in
            guard let host else { return reply.value([], nil) }
            let response = await host.prompt(extensionContext, tab: tab, urls: urls)
            reply.value(response.allowedURLs, response.expires)
        }
    }

    func webExtensionController(_ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action, forExtensionContext context: WKWebExtensionContext) {
        host?.actionDidUpdate(action, context: context)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        presentActionPopup action: WKWebExtension.Action,
        for context: WKWebExtensionContext,
        completionHandler: @escaping (Error?) -> Void
    ) {
        let reply = UncheckedSendable(completionHandler)
        Task { @MainActor [weak host] in
            guard let host else { return reply.value(ExtensionHostError.unsupportedByBrowser("action popups")) }
            do { try await host.presentPopup(action, context: context); reply.value(nil) } catch { reply.value(error) }
        }
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        openNewTabUsing configuration: WKWebExtension.TabConfiguration,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any WKWebExtensionTab)?, Error?) -> Void
    ) {
        let reply = UncheckedSendable(completionHandler)
        Task { @MainActor [weak host] in
            guard let host else { return reply.value(nil, ExtensionHostError.unsupportedByBrowser("tabs.create")) }
            do { reply.value(try await host.openTab(configuration, context: extensionContext), nil) } catch { reply.value(nil, error) }
        }
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any WKWebExtensionWindow)?, Error?) -> Void
    ) {
        let reply = UncheckedSendable(completionHandler)
        Task { @MainActor [weak host] in
            guard let host else { return reply.value(nil, ExtensionHostError.unsupportedByBrowser("windows.create")) }
            do { reply.value(try await host.openWindow(configuration, context: extensionContext), nil) } catch { reply.value(nil, error) }
        }
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        openOptionsPageFor extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Error?) -> Void
    ) {
        let reply = UncheckedSendable(completionHandler)
        Task { @MainActor [weak host] in
            guard let host else { return reply.value(ExtensionHostError.unsupportedByBrowser("options pages")) }
            do { try await host.openOptionsPage(context: extensionContext); reply.value(nil) } catch { reply.value(error) }
        }
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        sendMessage message: Any,
        toApplicationWithIdentifier applicationIdentifier: String?,
        for extensionContext: WKWebExtensionContext,
        replyHandler: @escaping (Any?, Error?) -> Void
    ) {
        replyHandler(nil, ExtensionHostError.nativeMessagingUnsupported)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        connectUsing port: WKWebExtension.MessagePort,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Error?) -> Void
    ) {
        completionHandler(ExtensionHostError.nativeMessagingUnsupported)
    }
}

/// Removes its notification observers when the owning host goes away.
private final class NotificationObservers: @unchecked Sendable {
    var tokens: [NSObjectProtocol] = []

    deinit {
        tokens.forEach(NotificationCenter.default.removeObserver)
    }
}

/// Carries an engine completion handler into a main-actor task. Every call happens on the main actor.
private struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Orders extension loads that run together. Each load draws a ticket when it begins, in call order.
///
/// - A ticket may read its package once fewer than `readLimit` lower tickets are unfinished.
/// - It may register with the engine only when every lower ticket has finished, so registrations
///   happen in ticket order whatever order the reads complete in.
/// - Every ticket finishes exactly once, on every path, which is what advances the others. The lowest
///   unfinished ticket can always read and register, so the queue cannot deadlock.
@MainActor
private final class RegistrationQueue {
    private let readLimit: Int
    private var nextTicket = 0
    private var open: Set<Int> = []
    private var readers: [Int: CheckedContinuation<Void, Never>] = [:]
    private var registrars: [Int: CheckedContinuation<Void, Never>] = [:]

    init(readLimit: Int) { self.readLimit = max(1, readLimit) }

    func draw() -> Int {
        defer { nextTicket += 1 }
        open.insert(nextTicket)
        return nextTicket
    }

    func waitToRead(_ ticket: Int) async {
        if canRead(ticket) { return }
        await withCheckedContinuation { readers[ticket] = $0 }
    }

    func waitToRegister(_ ticket: Int) async {
        if open.min() == ticket { return }
        await withCheckedContinuation { registrars[ticket] = $0 }
    }

    func finish(_ ticket: Int) {
        open.remove(ticket)
        for waiting in readers.keys.sorted() where canRead(waiting) {
            readers.removeValue(forKey: waiting)?.resume()
        }
        if let lowest = open.min(), let registrar = registrars.removeValue(forKey: lowest) {
            registrar.resume()
        }
    }

    private func canRead(_ ticket: Int) -> Bool {
        open.lazy.filter { $0 < ticket }.count < readLimit
    }
}
