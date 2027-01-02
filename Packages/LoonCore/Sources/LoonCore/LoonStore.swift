// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Observation

/// The durable product state of one Loon installation, backed by one SQLite
/// file, or for a private window (`inMemory(clock:)`) by an SQLite database in
/// memory with no file. Each `perform` call validates its commands against the
/// current state, writes the resulting difference in one transaction, and only
/// then publishes the new `state`. A failed write leaves both the database and
/// `state` unchanged.
///
/// One store owns its file: a second store on the same file, in this or another
/// process, fails with `CoreError.storeLocked` until the first is closed.
@MainActor
@Observable
public final class LoonStore {
    /// Not observed: an observed property compares its old and new values at every set to decide whether to tell
    /// its observers, which for `state` compared every node of the library on each commit. A reader that must know
    /// when it changed reads `stateRevision` or `structureRevision`.
    @ObservationIgnored public private(set) var state: BrowserState { didSet { stateRevision += 1 } }
    /// Changes with every commit to `state`, so whatever was prepared from the library is prepared again only then.
    @ObservationIgnored public private(set) var stateRevision = 0
    /// Changes with every commit that gave the library other rows: a node added, removed, moved or of another
    /// kind, a folder opened or closed or kept to one space, the kept items hidden or shown, or a split view changed. A
    /// list drawn at one revision still has the library's rows in order while it reads the same revision.
    @ObservationIgnored public private(set) var structureRevision = 0
    /// Whether the last commit left the library otherwise than it found it, as `!=` on the states would say.
    @ObservationIgnored public private(set) var lastCommitChanged = false
    /// For each of the last commits that moved `structureRevision`, oldest first: the revision it made and the nodes it
    /// placed otherwise, or nil when it changed what places every row (`BrowserState.nodesPlacedOtherwise(than:)`).
    @ObservationIgnored private var placements: [(revision: Int, nodes: Set<NodeID>?)] = []
    /// How many commits `placements` remembers: a window that missed more draws all its rows again.
    private static let placementsKept = 64
    @ObservationIgnored private var spaceRevisions: [SpaceID: Int] = [:]
    /// Selections the file still names that loading cleared, since an earlier build left them on a page another space's
    /// folder holds. The first commit saves them cleared: once that page is deleted, a row still naming it would make
    /// the library unreadable.
    @ObservationIgnored private var clearedSelections: [SpaceID: NodeID] = [:]
    /// Profiles deleted with consent whose website and extension data the shell has not yet
    /// confirmed removed. Each is recorded in the same transaction as the deletion, so quitting
    /// or crashing right afterwards never loses it; `completeProfileRemoval(_:)` retires it.
    public private(set) var pendingProfileRemovals: Set<ProfileID>
    /// The zoom a person chose for a site, per profile. Sites without an entry show at actual size.
    public private(set) var pageZooms: [ProfileID: [String: Double]]
    /// How every space's sidebar is drawn.
    public private(set) var sidebarGlass: SidebarGlass
    /// Whether the built-in ad and tracker blocker is on, for every profile. On unless turned off.
    public private(set) var blocksAdsAndTrackers: Bool
    /// The sites (see `PageZoom.site(of:)`) where a person allowed ads, per profile.
    public private(set) var adsAllowedSites: [ProfileID: Set<String>]
    /// A person's remembered answers for what sites may use, per profile and site (see `PageZoom.site(of:)`). A
    /// capability with no entry asks.
    public private(set) var sitePermissions: [ProfileID: [String: [SiteCapability: SitePermission]]]
    /// The engine each profile chose for its typed searches. A profile without an entry searches with
    /// `SearchEngine.default`; see `searchEngine(for:)`.
    public private(set) var searchEngines: [ProfileID: SearchEngine]
    /// The library's saved tint, whose alpha is the one strength every space shows its own color at under Tinted Glass.
    /// Its color is what earlier builds drew in every space: kept as it was saved, and not drawn. Nil in a library an
    /// earlier build made where no strength was chosen yet.
    private(set) var sidebarTint: RGBAColor?
    /// The strength Tinted Glass draws every space's color at, changed in the sidebar look editor. Nil where none was
    /// chosen yet, and each space then shows its own (`SpaceSettings.shownTint(under:strength:)`).
    public var sidebarStrength: Double? { sidebarTint?.alpha }
    /// The color the launcher fills its chosen row with, for every space; nil uses each space's accent.
    public private(set) var launcherHighlight: RGBAColor?
    /// The sites each profile visited, by site (see `SiteMemory`), at most `SiteMemory.capacity` per profile.
    public private(set) var siteVisits: [ProfileID: [String: SiteVisit]]
    /// The library's preference switches that were set; `isOn(_:)` gives every switch's value.
    public private(set) var preferenceSwitches: [PreferenceSwitch: Bool]
    /// Whether the person answered the offer to make Loon the default browser, which the shell makes once per library.
    public private(set) var defaultBrowserOfferEnded: Bool
    /// False for a library opened read-only before its upgrade to the schema that keeps visited sites: it shows
    /// no site completions and records no visits until a writable open upgrades it.
    public var keepsSiteMemory: Bool { schema.siteVisits }
    /// False for a library opened read-only before its upgrade to the schema that keeps history: it records and
    /// lists no visits until a writable open upgrades it.
    public var keepsHistory: Bool { schema.history }
    /// Changes with every write to history (a visit, a title, a deletion, a clear, a profile's deletion), so a
    /// History window knows to search again. History itself stays on disk, never in memory.
    public private(set) var historyRevision = 0
    /// Per profile, changes with every write that removes its History or stops its pages from being suggested (a
    /// deletion, a clear of History or of site suggestions, the profile's deletion), so often pages read before it
    /// (`oftenPages(in:)`) are not suggested again. Kept per profile so one profile's clear leaves another's pages.
    private var historyRemovalCounts: [ProfileID: Int] = [:]

    public func historyRemovals(in profile: ProfileID) -> Int { historyRemovalCounts[profile, default: 0] }
    /// Whether this library has brought over Arc's sidebar or turned down the offer to, so the offer is not
    /// shown again. One `meta` row records it.
    public private(set) var answeredArcOffer: Bool
    /// Whether this library's first launch showed the welcome (import, looks, icon, tour and default browser), so it
    /// is shown once. One `meta` row records it.
    public private(set) var seenWelcome: Bool
    /// Whether this library was made by this build and its welcome's first step has not ended yet, so the starter
    /// set may still be added (`endStarterSetOffer(workSettings:)`). One `meta` row records it.
    public private(set) var starterSetDue: Bool
    /// The starter set as it was added, for an import to take away what is still untouched; nil when none was added.
    public private(set) var starterSet: StarterSet.Record?
    /// When to ask once whether the person still uses Loon after moving from Arc, if they asked for that reminder in
    /// the import summary's "How Did It Go?" window; nil otherwise. One `meta` row holds it, and nothing else
    /// about the move is kept.
    public private(set) var arcMoveReminder: Date?
    /// The feedback account Help > Send Feedback… and Report a Bug… send as: the address proven with an emailed code and
    /// the key Loon's service gave for it. nil until the first proof, and again after Delete My Account. One `meta` row
    /// holds it.
    public private(set) var feedbackAccount: FeedbackAccount?
    /// The browser windows that were open when the shell last recorded them (`setOpenWindows`), front to back, so the
    /// next launch reopens them. Empty when none were recorded or open, or the record is in a form this build cannot
    /// read. A window's space may have been deleted since.
    public private(set) var openWindows: [WindowPlacement]
    /// The library file; nil for a store made with `inMemory(clock:)`.
    @ObservationIgnored public let url: URL?
    @ObservationIgnored private let database: Database
    /// The tables and columns the library's schema has, read once when it opened.
    @ObservationIgnored private let schema: StoredSchema
    /// Nil for an in-memory store, which no other store can open.
    @ObservationIgnored private let lock: FileLock?
    @ObservationIgnored private let clock: () -> Date
    /// When this open created the library, or nil when it opened one that existed.
    @ObservationIgnored private let createdAt: Date?
    @ObservationIgnored private var isClosed = false
    /// Test hook: called after each row written; a returned error aborts the transaction.
    @ObservationIgnored var afterEachWrite: (() -> CoreError?)?

    /// Opens or creates the store at `url`. A new store starts with one
    /// profile holding one space. Refuses, without changing the library's contents, a
    /// database from a newer Loon, a SQLite file Loon did not create, or one whose
    /// contents break the model's invariants. SQLite may still switch the journal mode
    /// or checkpoint a leftover write-ahead log into the file, so its bytes can change;
    /// no row is edited, repaired or erased. An existing library at an earlier schema is copied to the `Backups`
    /// folder beside it (`LibraryBackup`) before it is upgraded, and refused unchanged with `backupFailed` when that
    /// copy cannot be made. A library that opens has any `user:password@`
    /// an older build stored in its page addresses removed from the file, one from before schema 8 the form text in its
    /// saved page histories (`SavedPageHistory`), and one saved before
    /// `sidebarGlass` existed gets Neutral Glass with its old default tints retired. With `createsLibrary` false, a
    /// file that is missing or holds no library throws `libraryMissing`, leaving it and the files beside it alone.
    public convenience init(url: URL, createsLibrary: Bool = true, clock: @escaping () -> Date = Date.init) throws(CoreError) {
        try self.init(url: url, createsLibrary: createsLibrary, clock: clock, migrations: Schema.migrations, busyTimeoutMilliseconds: 2000)
    }

    /// A new library that lives only in this process's memory: SQLite's `:memory:` database, with no file,
    /// lock file, journal or write-ahead log on disk. It starts like a new library, with one profile holding
    /// one space, and everything in it is gone once the store is released or closed. Private windows use it.
    public static func inMemory(clock: @escaping () -> Date = Date.init) throws(CoreError) -> LoonStore {
        try LoonStore(url: nil, clock: clock, migrations: Schema.migrations, busyTimeoutMilliseconds: 0)
    }

    /// `afterEachLegacyUserInfoWrite` is a test hook for the open-time userinfo removal: called
    /// after each value it rewrites, a returned error aborts and rolls back that removal.
    init(url: URL?, createsLibrary: Bool = true, clock: @escaping () -> Date, migrations: [Migration], busyTimeoutMilliseconds: Int32,
         afterEachLegacyUserInfoWrite: (() -> CoreError?)? = nil) throws(CoreError) {
        let lock = try url.map { url throws(CoreError) in try FileLock(path: url.path + ".lock") }
        // Before SQLite opens it, which deletes the write-ahead log beside an empty file.
        if !createsLibrary, let url, LibraryBackup.isMissing(url) { throw .libraryMissing }
        let database = try Database(path: url?.path ?? ":memory:", busyTimeoutMilliseconds: busyTimeoutMilliseconds)
        // A database at version 0 that `migrate` accepts is an empty one, which it makes into a new library.
        let isNew = (try? database.scalarInt("PRAGMA user_version")) == 0
        if isNew, !createsLibrary {
            try Persistence.refuseForeign(database)
            throw .libraryMissing
        }
        var opened: (schema: StoredSchema, state: BrowserState, removals: Set<ProfileID>, zooms: [ProfileID: [String: Double]],
                     visits: [ProfileID: [String: SiteVisit]], glass: SidebarGlass?, blocks: Bool,
                     allowed: [ProfileID: Set<String>], permissions: [ProfileID: [String: [SiteCapability: SitePermission]]],
                     engines: [ProfileID: SearchEngine],
                     switches: [PreferenceSwitch: Bool], offerEnded: Bool)?
        try Persistence.migrate(database, migrations: migrations) { db throws(CoreError) in
            let schema = try StoredSchema(reading: db)
            let state = try Persistence.load(db, schema: schema)
            let visits = try schema.siteVisits ? Persistence.loadSiteVisits(db, state: state) : [:]
            opened = (schema, state, try Persistence.loadPendingProfileRemovals(db, state: state),
                      try Persistence.loadPageZooms(db, state: state), visits,
                      try Persistence.loadSidebarGlass(db), try Persistence.loadBlocksAdsAndTrackers(db),
                      try Persistence.loadAdsAllowedSites(db, state: state), try Persistence.loadSitePermissions(db, state: state),
                      try Persistence.loadSearchEngines(db, state: state),
                      try Persistence.loadPreferenceSwitches(db), try Persistence.loadDefaultBrowserOfferEnded(db))
        }
        guard let opened else { throw .invalidState("library not read") }
        var state = opened.state
        self.schema = opened.schema
        self.pendingProfileRemovals = opened.removals
        self.pageZooms = opened.zooms
        self.blocksAdsAndTrackers = opened.blocks
        self.adsAllowedSites = opened.allowed
        self.sitePermissions = opened.permissions
        self.searchEngines = opened.engines
        self.siteVisits = opened.visits
        self.preferenceSwitches = opened.switches
        self.defaultBrowserOfferEnded = opened.offerEnded
        let storedGlass = opened.glass
        // Only once the whole library loaded: a refused library is never written.
        Persistence.removeLegacyUserInfo(database, afterEachWrite: afterEachLegacyUserInfoWrite)
        // Opened as stored before schema 7, `state` holds splits the file does not until its lists are joined there too.
        if opened.schema.sharedKept {
            Persistence.removeIgnoredSplitViews(database, keeping: state)
            Persistence.removeIgnoredFolderSpaces(database, keeping: state)
            clearedSelections = try Persistence.clearedSelections(database, state: state)
        }
        // One opened as stored, below this build's schema, stays as it is and gets its id with the upgrade.
        if url != nil, let newest = migrations.map(\.version).max(), (try? database.scalarInt("PRAGMA user_version")) == newest {
            Persistence.giveLibraryID(database)
        }
        if storedGlass == nil, let adopted = Persistence.adoptSidebarGlass(database, state: state, schema: opened.schema) {
            state = adopted
        }
        // Visits older than the retention go at every launch. A library that cannot take the write keeps them until
        // one that can; they are past the limit, not wrong.
        if opened.schema.history {
            _ = try? Persistence.pruneHistory(database, before: clock().addingTimeInterval(-History.retention),
                                              profiles: state.profiles.keys)
        }
        Persistence.eraseFreedPages(database)
        self.sidebarTint = try Persistence.loadSidebarTint(database)
        self.launcherHighlight = try Persistence.loadLauncherHighlight(database)
        self.answeredArcOffer = try Persistence.metaValue(Self.arcOfferKey, in: database) != nil
        self.seenWelcome = try Persistence.metaValue(Self.welcomeKey, in: database) != nil
        let starter = try Persistence.metaValue(Persistence.starterSetKey, in: database)
        self.starterSetDue = starter == Persistence.starterSetDue
        self.starterSet = starter.flatMap { try? JSONDecoder().decode(StarterSet.Record.self, from: Data($0.utf8)) }
        self.arcMoveReminder = try Persistence.metaValue(Self.arcMoveReminderKey, in: database)
            .flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
        self.feedbackAccount = try Persistence.metaValue(Self.feedbackAccountKey, in: database)
            .flatMap { try? JSONDecoder().decode(FeedbackAccount.self, from: Data($0.utf8)) }
        self.openWindows = try Persistence.loadOpenWindows(database)
        self.state = state
        self.sidebarGlass = storedGlass ?? .neutral
        self.url = url
        self.database = database
        self.lock = lock
        self.clock = clock
        self.createdAt = isNew ? clock() : nil
    }

    /// Changes with every commit after which a window showing `space` draws something else: its tabs, its profile's kept
    /// items and favorites, its split view, or what every window shows. A window drawn at one revision still shows the
    /// library while it reads the same one.
    public func revision(ofSpace space: SpaceID) -> Int { spaceRevisions[space] ?? 0 }

    /// Every node placed otherwise by the commits since `structureRevision` was `revision` (added, removed, or of another
    /// container, parent, position, kind or openness), so a list drawn then can redraw only those rows; a node moved and
    /// moved back may be among them. Nil when one of those commits changed what places every row, or is too long ago to
    /// be remembered: the list is then drawn anew.
    public func nodesPlacedOtherwise(sinceStructure revision: Int) -> Set<NodeID>? {
        guard revision != structureRevision else { return [] }
        guard revision < structureRevision, let first = placements.firstIndex(where: { $0.revision == revision + 1 }) else { return nil }
        var nodes = Set<NodeID>()
        for placement in placements[first...] {
            guard let placed = placement.nodes else { return nil }
            nodes.formUnion(placed)
        }
        return nodes
    }

    /// Applies one command atomically and returns what the shell must do with
    /// live web views.
    @discardableResult
    public func perform(_ command: Command) throws(CoreError) -> CommandEffects {
        try perform([command])
    }

    /// Applies commands in order as one transaction: all or none.
    @discardableResult
    public func perform(_ commands: [Command]) throws(CoreError) -> CommandEffects {
        try perform(commands, alsoWriting: nil)
    }

    private func perform(_ commands: [Command],
                         alsoWriting extra: ((BrowserState) throws(CoreError) -> Void)?) throws(CoreError) -> CommandEffects {
        guard !isClosed else { throw .closed }
        let now = clock()
        // `state` holds every invariant: the library was checked in full when it loaded, and each commit since
        // was checked where it wrote.
        let (next, effects) = try state.applyingToValidState(commands, now: now)
        // A deleted profile's id stays reserved until its data is gone.
        let reserved = pendingProfileRemovals.union(effects.deletedProfiles)
        if let reused = next.profiles.keys.first(where: reserved.contains) {
            throw .duplicateID("profile \(reused)")
        }
        var saved = state
        for (space, node) in clearedSelections { saved.spaces[space]!.selectedNodeID = node }
        try Persistence.transaction(database) { () throws(CoreError) in
            try Persistence.write(from: saved, to: next, in: database, schema: schema, afterEachWrite: afterEachWrite)
            for id in effects.profileChanged {
                try database.run("DELETE FROM tab_sessions WHERE node_id = ?", [.text(id.description)])
            }
            for id in effects.deletedProfiles {
                try Persistence.recordPendingProfileRemoval(id, at: now, in: database)
                try Persistence.deletePageZooms(of: id, in: database)
                try Persistence.deleteAdsAllowedSites(of: id, in: database)
                try Persistence.deleteSitePermissions(of: id, in: database)
                try Persistence.deleteSearchEngine(of: id, in: database)
                try Persistence.deleteSiteSuggestionsCleared(of: id, in: database)
            }
            try extra?(next)
        }
        if next.hasOtherRows(than: state) {
            structureRevision += 1
            placements.append((structureRevision, next.nodesPlacedOtherwise(than: state)))
            if placements.count > Self.placementsKept { placements.removeFirst() }
        }
        lastCommitChanged = next.differs(fromBeforeChange: state)
        clearedSelections = [:]
        let redrawn = next.spacesDrawnOtherwise(than: state, unloaded: effects.unloadedTabs)
        state = next
        for space in redrawn { spaceRevisions[space] = stateRevision }
        pendingProfileRemovals.formUnion(effects.deletedProfiles)
        for id in effects.deletedProfiles {
            pageZooms[id] = nil
            adsAllowedSites[id] = nil
            sitePermissions[id] = nil
            searchEngines[id] = nil
            siteVisits[id] = nil
        }
        if !effects.deletedProfiles.isEmpty { historyRevision += 1 }
        for id in effects.deletedProfiles { historyRemovalCounts[id, default: 0] += 1 }
        return effects
    }

    /// Retires a deleted profile's pending removal once its website and extension data are gone.
    /// Only that profile's record is removed.
    public func completeProfileRemoval(_ id: ProfileID) throws(CoreError) {
        guard !isClosed else { throw .closed }
        guard pendingProfileRemovals.contains(id) else { throw .notFound("pending removal of profile \(id)") }
        try Persistence.deleteMeta(Persistence.pendingRemovalKey(id), in: database)
        pendingProfileRemovals.remove(id)
    }

    // MARK: Page zoom

    /// The zoom remembered for `site` (see `PageZoom.site(of:)`) in a profile; nil means actual size.
    public func pageZoom(forSite site: String, in profile: ProfileID) -> Double? {
        pageZooms[profile]?[site]
    }

    /// Remembers the zoom a person chose for a site in a profile. Actual size (1) or nil forgets
    /// it, so only sites shown at another zoom are recorded.
    public func setPageZoom(_ zoom: Double?, forSite site: String, in profile: ProfileID) throws(CoreError) {
        guard !isClosed else { throw .closed }
        guard state.profiles[profile] != nil else { throw .notFound("profile \(profile)") }
        guard PageZoom.site(of: URL(string: site)) == site else { throw .invalidOperation("not a site: \(site)") }
        if let zoom, !PageZoom.range.contains(zoom) { throw .invalidSettings("page zoom \(zoom)") }
        let key = Persistence.pageZoomKey(site, in: profile)
        if let zoom, zoom != 1 {
            try Persistence.setMeta(key, to: String(zoom), in: database)
            pageZooms[profile, default: [:]][site] = zoom
        } else {
            try Persistence.deleteMeta(key, in: database)
            pageZooms[profile]?[site] = nil
            if pageZooms[profile]?.isEmpty == true { pageZooms[profile] = nil }
        }
    }

    // MARK: Ad and tracker blocking

    /// Turns the built-in ad and tracker blocker on or off for every profile.
    public func setBlocksAdsAndTrackers(_ blocks: Bool) throws(CoreError) {
        guard !isClosed else { throw .closed }
        if blocks {
            try Persistence.deleteMeta(Persistence.contentBlockingKey, in: database)
        } else {
            try Persistence.setMeta(Persistence.contentBlockingKey, to: "off", in: database)
        }
        blocksAdsAndTrackers = blocks
    }

    /// Whether a person allowed ads on `site` (see `PageZoom.site(of:)`) in a profile.
    public func adsAllowed(onSite site: String, in profile: ProfileID) -> Bool {
        adsAllowedSites[profile]?.contains(site) == true
    }

    /// Remembers that a person allowed ads on a site in a profile, or forgets it so the site is blocked again.
    public func setAdsAllowed(_ allowed: Bool, onSite site: String, in profile: ProfileID) throws(CoreError) {
        guard !isClosed else { throw .closed }
        guard state.profiles[profile] != nil else { throw .notFound("profile \(profile)") }
        guard PageZoom.site(of: URL(string: site)) == site else { throw .invalidOperation("not a site: \(site)") }
        let key = Persistence.adsAllowedKey(site, in: profile)
        if allowed {
            try Persistence.setMeta(key, to: "1", in: database)
            adsAllowedSites[profile, default: []].insert(site)
        } else {
            try Persistence.deleteMeta(key, in: database)
            adsAllowedSites[profile]?.remove(site)
            if adsAllowedSites[profile]?.isEmpty == true { adsAllowedSites[profile] = nil }
        }
    }

    // MARK: Site permissions

    /// What a profile does when `site` (see `PageZoom.site(of:)`) asks for `capability`: Ask unless a person chose.
    public func sitePermission(_ capability: SiteCapability, onSite site: String, in profile: ProfileID) -> SitePermission {
        sitePermissions[profile]?[site]?[capability] ?? .ask
    }

    /// Remembers what a profile does when a site asks for a capability. Ask forgets the answer.
    public func setSitePermission(_ permission: SitePermission, for capability: SiteCapability, onSite site: String,
                                  in profile: ProfileID) throws(CoreError) {
        guard !isClosed else { throw .closed }
        guard state.profiles[profile] != nil else { throw .notFound("profile \(profile)") }
        guard PageZoom.site(of: URL(string: site)) == site else { throw .invalidOperation("not a site: \(site)") }
        let key = Persistence.sitePermissionKey(capability, site, in: profile)
        if permission == .ask {
            try Persistence.deleteMeta(key, in: database)
            sitePermissions[profile]?[site]?[capability] = nil
            if sitePermissions[profile]?[site]?.isEmpty == true { sitePermissions[profile]?[site] = nil }
            if sitePermissions[profile]?.isEmpty == true { sitePermissions[profile] = nil }
        } else {
            try Persistence.setMeta(key, to: permission.rawValue, in: database)
            sitePermissions[profile, default: [:]][site, default: [:]][capability] = permission
        }
    }

    // MARK: Search engine

    /// Where a profile's typed searches go: the engine it chose, or `SearchEngine.default` until it chooses one.
    public func searchEngine(for profile: ProfileID) -> SearchEngine {
        searchEngines[profile] ?? .default
    }

    /// Sends a profile's typed searches to `engine` from now on. Choosing the default engine is kept as a choice
    /// too, so a later change of default leaves the profile where its person put it.
    public func setSearchEngine(_ engine: SearchEngine, for profile: ProfileID) throws(CoreError) {
        guard !isClosed else { throw .closed }
        guard state.profiles[profile] != nil else { throw .notFound("profile \(profile)") }
        try Persistence.writeSearchEngine(engine, of: profile, in: database)
        searchEngines[profile] = engine
    }

    // MARK: Sidebar glass

    /// Sets how every space's sidebar is drawn and, when given, the library's one `strength` with it, in one
    /// transaction: neither changes unless both are saved. No space is rewritten, whichever is chosen.
    public func setSidebarGlass(_ glass: SidebarGlass, strength: Double? = nil) throws(CoreError) {
        guard !isClosed else { throw .closed }
        let tint = try strength.map { value throws(CoreError) in try tint(atStrength: value) }
        var next = state
        try Persistence.transaction(database) { () throws(CoreError) in
            next = try Persistence.writeSidebarGlass(glass, state: state, in: database, schema: schema)
            if let tint { try Persistence.writeSidebarTint(tint, in: database) }
        }
        state = next
        sidebarGlass = glass
        if let tint { sidebarTint = tint }
    }

    /// Sets the one strength every space's color is drawn at under Tinted Glass. No space is rewritten.
    public func setSidebarStrength(_ strength: Double) throws(CoreError) {
        guard !isClosed else { throw .closed }
        let tint = try tint(atStrength: strength)
        try Persistence.transaction(database) { () throws(CoreError) in
            try Persistence.writeSidebarTint(tint, in: database)
        }
        sidebarTint = tint
    }

    /// The saved tint at another strength, its color kept.
    private func tint(atStrength strength: Double) throws(CoreError) -> RGBAColor {
        var tint = sidebarTint ?? SpaceSettings.defaultSidebarTint
        tint.alpha = strength
        guard tint.isValid else { throw .invalidState("invalid sidebar strength") }
        return tint
    }

    /// Sets the color the launcher fills its chosen row with, for every space; nil goes back to each space's accent.
    public func setLauncherHighlight(_ color: RGBAColor?) throws(CoreError) {
        guard !isClosed else { throw .closed }
        if let color, !color.isValid || color.alpha < 1 { throw .invalidState("invalid launcher highlight") }
        try Persistence.transaction(database) { () throws(CoreError) in
            try Persistence.writeLauncherHighlight(color, in: database)
        }
        launcherHighlight = color
    }

    // MARK: Preference switches

    /// The switch's saved value, or its default when the library never saved one.
    public func isOn(_ name: PreferenceSwitch) -> Bool {
        preferenceSwitches[name] ?? name.defaultValue
    }

    /// Saves the switch's value; it then holds across launches.
    public func set(_ name: PreferenceSwitch, on: Bool) throws(CoreError) {
        guard !isClosed else { throw .closed }
        try Persistence.transaction(database) { () throws(CoreError) in
            try Persistence.writePreferenceSwitch(name, on: on, in: database)
        }
        preferenceSwitches[name] = on
    }

    // MARK: Default browser offer

    /// Records that the person answered the offer to make Loon the default browser, so it is not made again.
    public func endDefaultBrowserOffer() throws(CoreError) {
        guard !isClosed else { throw .closed }
        try Persistence.writeDefaultBrowserOfferEnded(in: database)
        defaultBrowserOfferEnded = true
    }

    // MARK: Welcome

    static let welcomeKey = "welcome"

    /// Records that the welcome was shown, however far the person went through it, so it is not shown again.
    public func finishWelcome() throws(CoreError) {
        guard !isClosed else { throw .closed }
        try Persistence.setMeta(Self.welcomeKey, to: "seen", in: database)
        seenWelcome = true
    }

    // MARK: Starter set

    /// The welcome's first step ended: adds the starter set if this library is still due it and still `StarterSet.fits`,
    /// with `workSettings` for the Work space, and records it; otherwise, or when `workSettings` is nil, records that it
    /// was skipped. Either way it is offered only once. Nil when nothing was added.
    @discardableResult
    public func endStarterSetOffer(workSettings: SpaceSettings?) throws(CoreError) -> CommandEffects? {
        guard !isClosed else { throw .closed }
        guard starterSetDue else { return nil }
        guard let workSettings, StarterSet.fits(state) else {
            try Persistence.setMeta(Persistence.starterSetKey, to: Persistence.starterSetSkipped, in: database)
            starterSetDue = false
            return nil
        }
        let work = SpaceID(), folders = (home: NodeID(), work: NodeID()), favorites = StarterSet.favorites.map { _ in NodeID() }
        var record: StarterSet.Record?
        let commands = StarterSet.commands(for: state, workSettings: workSettings, work: work, folders: folders, favorites: favorites)
        let effects = try perform(commands) { next throws(CoreError) in
            guard let made = StarterSet.Record.of(work: work, items: [folders.home, folders.work] + favorites, in: next),
                  let json = try? JSONEncoder().encode(made) else { throw .invalidState("starter set not recorded") }
            try Persistence.setMeta(Persistence.starterSetKey, to: String(decoding: json, as: UTF8.self), in: self.database)
            record = made
        }
        starterSetDue = false
        starterSet = record
        return effects
    }

    // MARK: Home space icon

    /// Gives the loon icon (`Space.homeIcon`) to each profile's first space that is still named Home and has no icon,
    /// once per library: a library from a build before the icon existed drew that space's initial instead. The
    /// `meta` row `home_space_icon` then records it, so a person who later removes the icon keeps their choice.
    public func giveHomeSpacesTheirIcon() throws(CoreError) {
        guard !isClosed else { throw .closed }
        guard try Persistence.metaValue(Persistence.homeSpaceIconKey, in: database) == nil else { return }
        let homes = state.spaces.values.filter { $0.position == 0 && $0.icon == nil && $0.name == Space.homeName }
            .sorted { $0.id.description < $1.id.description }
        _ = try perform(homes.map { .setSpaceIcon($0.id, icon: Space.homeIcon) }) { _ throws(CoreError) in
            try Persistence.setMeta(Persistence.homeSpaceIconKey, to: "given", in: self.database)
        }
    }

    // MARK: Open windows

    /// Records the browser windows open now, front to back, replacing the earlier record; none forgets it. Refuses a
    /// window on a space the library does not have, or with a frame that is not `WindowPlacement.isValid`, and then
    /// keeps the earlier record. The same windows as recorded write nothing.
    public func setOpenWindows(_ windows: [WindowPlacement]) throws(CoreError) {
        guard !isClosed else { throw .closed }
        for window in windows {
            guard state.spaces[window.spaceID] != nil else { throw .notFound("space \(window.spaceID)") }
            guard window.isValid else { throw .invalidOperation("not a window frame: \(window)") }
        }
        guard windows != openWindows else { return }
        try Persistence.writeOpenWindows(windows, in: database)
        openWindows = windows
    }

    // MARK: Site memory

    /// The visited site of `profile` that `typed` is the start of (`SiteMemory.completion`), if any.
    public func siteCompletion(for typed: String, in profile: ProfileID) -> SiteCompletion? {
        guard let visits = siteVisits[profile] else { return nil }
        return SiteMemory.completion(for: typed, among: visits.values)
    }

    /// Remembers that a top-level page of `url`'s site committed in `profile`, `typed` when it was opened
    /// from typed text. Only the site is kept, never the path. A page that is not HTTP(S) is not remembered.
    /// The profile's 501st site makes it forget the least recently visited one, in the same transaction.
    public func recordSiteVisit(to url: URL, typed: Bool, in profile: ProfileID) throws(CoreError) {
        guard !isClosed else { throw .closed }
        guard state.profiles[profile] != nil else { throw .notFound("profile \(profile)") }
        guard keepsSiteMemory, let site = SiteMemory.site(of: url) else { return }
        var visits = siteVisits[profile] ?? [:]
        var visit = visits[site] ?? SiteVisit(site: site, visitCount: 0, typedCount: 0, lastVisit: clock())
        // Counts read from the library may already be `Int.max`; they stop there.
        if visit.visitCount < .max { visit.visitCount += 1 }
        if typed, visit.typedCount < visit.visitCount { visit.typedCount += 1 }
        visit.lastVisit = clock()
        visits[site] = visit
        let forgotten = SiteMemory.overflow(of: visits.values)
        try Persistence.transaction(database) { () throws(CoreError) in
            try Persistence.writeSiteVisit(visit, in: profile, db: database)
            for old in forgotten { try Persistence.deleteSiteVisit(old.site, in: profile, db: database) }
        }
        for old in forgotten { visits[old.site] = nil }
        siteVisits[profile] = visits
    }

    /// Forgets every site `profile` visited (History › Clear Site Suggestions) and stops suggesting the pages it
    /// visited until now, which History keeps (`oftenPages(in:)`). Other profiles keep theirs.
    public func clearSiteVisits(in profile: ProfileID) throws(CoreError) {
        guard !isClosed else { throw .closed }
        guard keepsSiteMemory else { return }
        let now = clock()
        try Persistence.transaction(database) { () throws(CoreError) in
            try Persistence.deleteSiteVisits(of: profile, in: database)
            try Persistence.writeSiteSuggestionsCleared(now, of: profile, in: database)
        }
        siteVisits[profile] = nil
        historyRevision += 1
        historyRemovalCounts[profile, default: 0] += 1
    }

    // MARK: History

    /// Records that a page committed in a tab or web app window of `profile`: its address without user name or
    /// password, its title and the time. A load of the same address within `History.repeatWindow` of the
    /// profile's latest visit to it is the same visit, moved to now (keeping its title when `title` is empty).
    /// A page that is not HTTP(S) is not recorded. Returns the visit as stored, or nil when nothing was recorded.
    @discardableResult
    public func recordHistoryVisit(to url: URL, title: String, in profile: ProfileID) throws(CoreError) -> HistoryVisit? {
        guard !isClosed else { throw .closed }
        guard state.profiles[profile] != nil else { throw .notFound("profile \(profile)") }
        guard keepsHistory, let address = History.address(of: url) else { return nil }
        let now = clock()
        let text = address.absoluteString
        var visit: HistoryVisit?
        try Persistence.transaction(database) { () throws(CoreError) in
            let since = now.addingTimeInterval(-History.repeatWindow).timeIntervalSinceReferenceDate
            let recent = try database.query("""
                SELECT id, title FROM history_visits WHERE profile_id = ? AND visited_at >= ? AND url = ?
                ORDER BY visited_at DESC LIMIT 1
                """, [.text(profile.description), .double(since), .text(text)]) { s throws(CoreError) in
                (id: Int64(s.int(0)), title: s.text(1))
            }.first
            let kept = title.isEmpty ? recent?.title ?? "" : title
            let values: [SQLValue] = [.text(kept), .double(now.timeIntervalSinceReferenceDate),
                                      .text(History.searchText(title: kept, url: address))]
            if let recent {
                try database.run("UPDATE history_visits SET title = ?, visited_at = ?, search_text = ? WHERE id = ?",
                                 values + [.int(recent.id)])
                visit = HistoryVisit(id: recent.id, profileID: profile, url: address, title: kept, visitedAt: now)
            } else {
                try database.run("""
                    INSERT INTO history_visits (title, visited_at, search_text, profile_id, url) VALUES (?, ?, ?, ?, ?)
                    """, values + [.text(profile.description), .text(text)])
                visit = HistoryVisit(id: database.lastInsertRowID, profileID: profile, url: address, title: kept, visitedAt: now)
            }
        }
        historyRevision += 1
        return visit
    }

    /// Gives the profile's latest visit to `url` the page's new title. Nothing changes when the profile has no
    /// visit to that address, the title is empty or it is already the visit's.
    public func updateHistoryTitle(_ title: String, for url: URL, in profile: ProfileID) throws(CoreError) {
        guard !isClosed else { throw .closed }
        guard keepsHistory, !title.isEmpty, let address = History.address(of: url) else { return }
        let latest = try database.query("""
            SELECT id, title FROM history_visits WHERE profile_id = ? AND url = ? ORDER BY visited_at DESC LIMIT 1
            """, [.text(profile.description), .text(address.absoluteString)]) { s throws(CoreError) in
            (id: Int64(s.int(0)), title: s.text(1))
        }.first
        guard let latest, latest.title != title else { return }
        try database.run("UPDATE history_visits SET title = ?, search_text = ? WHERE id = ?",
                         [.text(title), .text(History.searchText(title: title, url: address)), .int(latest.id)])
        historyRevision += 1
    }

    /// The profile's visits holding every word of `query` in their title or address, ignoring case and accents,
    /// newest first, at most `limit`. Reads on the calling thread; `makeHistoryReader()` searches off it.
    public func historyVisits(in profile: ProfileID, matching query: String = "", limit: Int = .max) throws(CoreError) -> [HistoryVisit] {
        guard !isClosed else { throw .closed }
        guard keepsHistory else { return [] }
        return try Persistence.historyVisits(database, in: profile, matching: query, limit: limit)
    }

    /// The profile's often visited pages that typing may suggest (`OftenPages`), most visited first. Reads on the
    /// calling thread; `HistoryReader.oftenPages(in:now:searchEngine:)` reads off it.
    public func oftenPages(in profile: ProfileID) throws(CoreError) -> [OftenPage] {
        guard !isClosed else { throw .closed }
        guard keepsHistory else { return [] }
        let pages = try Persistence.oftenPages(database, in: profile, now: clock())
        return OftenPages.suggested(pages, searchEngine: searchEngine(for: profile))
    }

    /// A reader with its own connection to this library, for searching history off the main thread. Nil when the
    /// library keeps no history or lives in memory, where no other connection can reach it. The caller closes it.
    public func makeHistoryReader() throws(CoreError) -> HistoryReader? {
        guard !isClosed else { throw .closed }
        guard keepsHistory, let url else { return nil }
        return try HistoryReader(path: url.path)
    }

    /// Removes one visit of `profile`. Returns false when it is no longer there or belongs to another profile.
    @discardableResult
    public func deleteHistoryVisit(_ id: HistoryVisit.ID, in profile: ProfileID) throws(CoreError) -> Bool {
        guard !isClosed else { throw .closed }
        guard keepsHistory else { return false }
        try database.run("DELETE FROM history_visits WHERE id = ? AND profile_id = ?", [.int(id), .text(profile.description)])
        guard database.changes > 0 else { return false }
        historyRevision += 1
        historyRemovalCounts[profile, default: 0] += 1
        return true
    }

    /// History > Clear History…: removes the profile's visits in `range`, counted back from now in `calendar`.
    /// `.all` also forgets the sites site completion remembers, in the same transaction. Other profiles keep theirs.
    public func clearHistory(_ range: HistoryClearRange, in profile: ProfileID,
                             calendar: Calendar = .autoupdatingCurrent) throws(CoreError) {
        guard !isClosed else { throw .closed }
        guard state.profiles[profile] != nil else { throw .notFound("profile \(profile)") }
        let start = range.start(now: clock(), calendar: calendar)
        try Persistence.transaction(database) { () throws(CoreError) in
            if keepsHistory { try Persistence.deleteHistoryVisits(of: profile, since: start, in: database) }
            if range == .all, keepsSiteMemory { try Persistence.deleteSiteVisits(of: profile, in: database) }
        }
        if range == .all { siteVisits[profile] = nil }
        historyRevision += 1
        historyRemovalCounts[profile, default: 0] += 1
    }

    // MARK: Clearing browsing data

    /// History > Clear Browsing Data…: removes the parts `items` names of `profile`'s library data from `range`'s
    /// start, counted back from now in `calendar`, as one transaction: History visits made since then, remembered
    /// sites last visited since then, and tabs archived since then, through `Command.deleteArchived`, which also
    /// drops their saved back and forward history. Unlike `clearHistory(.all)`, clearing History leaves site
    /// suggestions to their own item. Other profiles keep theirs.
    @discardableResult
    public func clearBrowsingData(_ items: LibraryBrowsingData, from range: HistoryClearRange, in profile: ProfileID,
                                  calendar: Calendar = .autoupdatingCurrent) throws(CoreError) -> CommandEffects {
        guard !isClosed else { throw .closed }
        guard state.profiles[profile] != nil else { throw .notFound("profile \(profile)") }
        let now = clock()
        let start = range.start(now: now, calendar: calendar)
        func inRange(_ date: Date) -> Bool { start.map { date >= $0 } ?? true }
        let archived = items.contains(.archivedTabs)
            ? state.archive.values.filter { $0.profileID == profile && inRange($0.archivedAt) }.map(\.id) : []
        let clearsHistory = items.contains(.history) && keepsHistory
        let clearsSites = items.contains(.siteSuggestions) && keepsSiteMemory
        let effects = try perform(archived.isEmpty ? [] : [.deleteArchived(archived)]) { _ throws(CoreError) in
            if clearsHistory { try Persistence.deleteHistoryVisits(of: profile, since: start, in: self.database) }
            if clearsSites {
                try Persistence.deleteSiteVisits(of: profile, since: start, in: self.database)
                // Whatever the range, every page visited before now stops being suggested.
                try Persistence.writeSiteSuggestionsCleared(now, of: profile, in: self.database)
            }
        }
        if clearsSites {
            let kept = (siteVisits[profile] ?? [:]).filter { !inRange($0.value.lastVisit) }
            siteVisits[profile] = kept.isEmpty ? nil : kept
        }
        if clearsHistory || clearsSites {
            historyRevision += 1
            historyRemovalCounts[profile, default: 0] += 1
        }
        return effects
    }

    // MARK: Arc import

    static let arcOfferKey = "arc_sidebar_offer"

    /// Records that the offer to bring over Arc's sidebar was turned down, so it is not shown again.
    public func declineArcOffer() throws(CoreError) {
        guard !isClosed else { throw .closed }
        try Persistence.setMeta(Self.arcOfferKey, to: "declined", in: database)
        answeredArcOffer = true
    }

    static let arcSpaceIconsKey = "arc_space_icons"

    /// Whether this library brought Arc over and still has a space without an icon, which builds that dropped Arc's
    /// symbol icons may have left so, and `giveArcSpacesTheirIcons` has not run yet.
    public func awaitsArcSpaceIcons() throws(CoreError) -> Bool {
        guard !isClosed else { throw .closed }
        guard state.spaces.values.contains(where: { $0.icon == nil }),
              try Persistence.metaValue(Self.arcOfferKey, in: database) == "imported" else { return false }
        return try Persistence.metaValue(Self.arcSpaceIconsKey, in: database) == nil
    }

    /// Gives the spaces brought over from `sidebar` without an icon Arc's icon for them, once per library: the `meta`
    /// row `arc_space_icons` then records it, so a space that still has none never has Arc's file read at each launch.
    public func giveArcSpacesTheirIcons(from sidebar: ArcSidebarImport.Sidebar) throws(CoreError) {
        guard try awaitsArcSpaceIcons() else { return }
        _ = try perform(ArcSidebarImport.missingIcons(from: sidebar, state: state)) { _ throws(CoreError) in
            try Persistence.setMeta(Self.arcSpaceIconsKey, to: "given", in: self.database)
        }
    }

    static let arcMoveReminderKey = "arc_move_reminder"

    /// Keeps the date of the one reminder asking whether the person still uses Loon, or forgets it with nil.
    public func setArcMoveReminder(_ date: Date?) throws(CoreError) {
        guard !isClosed else { throw .closed }
        if let date {
            try Persistence.setMeta(Self.arcMoveReminderKey, to: String(date.timeIntervalSince1970), in: database)
        } else {
            try Persistence.deleteMeta(Self.arcMoveReminderKey, in: database)
        }
        arcMoveReminder = date
    }

    nonisolated static let feedbackAccountKey = "feedback_account"

    /// Keeps the feedback account, or forgets it with nil.
    public func setFeedbackAccount(_ account: FeedbackAccount?) throws(CoreError) {
        guard !isClosed else { throw .closed }
        if let account {
            let json = String(decoding: (try? JSONEncoder().encode(account)) ?? Data(), as: UTF8.self)
            try Persistence.setMeta(Self.feedbackAccountKey, to: json, in: database)
        } else {
            try Persistence.deleteMeta(Self.feedbackAccountKey, in: database)
        }
        feedbackAccount = account
    }

    /// Applies an Arc import's commands and merges its visited sites into each profile's site completion, as one
    /// transaction, and records that the library brought Arc over. A site already remembered keeps the larger
    /// count and the later visit; a profile past `SiteMemory.capacity` forgets its least recently visited sites.
    @discardableResult
    public func performArcImport(_ commands: [Command], siteVisits: [ProfileID: [SiteVisit]]) throws(CoreError) -> CommandEffects {
        var merged: [ProfileID: [String: SiteVisit]] = [:]
        let effects = try perform(commands) { next throws(CoreError) in
            if self.keepsSiteMemory {
                for (profile, visits) in siteVisits.sorted(by: { $0.key.description < $1.key.description }) {
                    guard next.profiles[profile] != nil else { throw .notFound("profile \(profile)") }
                    var known = self.siteVisits[profile] ?? [:]
                    var written: [SiteVisit] = []
                    for visit in visits {
                        guard SiteMemory.site(of: URL(string: visit.site)) == visit.site else { continue }
                        var kept = known[visit.site] ?? SiteVisit(site: visit.site, visitCount: 0, typedCount: 0, lastVisit: visit.lastVisit)
                        kept.visitCount = max(kept.visitCount, visit.visitCount)
                        kept.typedCount = min(max(kept.typedCount, visit.typedCount), kept.visitCount)
                        kept.lastVisit = max(kept.lastVisit, visit.lastVisit)
                        known[visit.site] = kept
                        written.append(kept)
                    }
                    let forgotten = SiteMemory.overflow(of: known.values)
                    for old in forgotten { known[old.site] = nil }
                    for visit in written where known[visit.site] != nil {
                        try Persistence.writeSiteVisit(visit, in: profile, db: self.database)
                    }
                    for old in forgotten { try Persistence.deleteSiteVisit(old.site, in: profile, db: self.database) }
                    merged[profile] = known
                }
            }
            try Persistence.setMeta(Self.arcOfferKey, to: "imported", in: self.database)
        }
        for (profile, visits) in merged { self.siteVisits[profile] = visits.isEmpty ? nil : visits }
        answeredArcOffer = true
        return effects
    }

    // MARK: Session state

    /// The engine's opaque saved navigation state for a tab, app or archived tab.
    public func sessionState(for id: NodeID) throws(CoreError) -> Data? {
        guard !isClosed else { throw .closed }
        return try database.query("SELECT data FROM tab_sessions WHERE node_id = ?", [.text(id.description)]) { s throws(CoreError) in
            s.blob(0)
        }.first
    }

    /// Saves or clears a tab's or app's opaque navigation state. It is
    /// discarded when the node is deleted or moves to another profile. A caller passes WebKit's state through
    /// `SavedPageHistory` first: nothing here looks for form text in it.
    public func setSessionState(_ data: Data?, for id: NodeID) throws(CoreError) {
        guard !isClosed else { throw .closed }
        guard let node = state.nodes[id], node.kind.isPage else { throw .notFound("tab \(id)") }
        if let data {
            try database.run("INSERT OR REPLACE INTO tab_sessions (node_id, data, updated_at) VALUES (?, ?, ?)",
                             [.text(id.description), .blob(data), .double(clock().timeIntervalSinceReferenceDate)])
        } else {
            try database.run("DELETE FROM tab_sessions WHERE node_id = ?", [.text(id.description)])
        }
    }

    // MARK: Backups

    /// Today's copy of the library, which `LibraryBackup.Daily.make()` writes off the main thread. Nil for a library
    /// this open created, until the UTC day after (it holds nothing to go back to yet), for one opened read-only,
    /// which this open cannot change, and for an in-memory store, which has no file to copy.
    public func dailyBackup() -> LibraryBackup.Daily? {
        guard !isClosed, let url, !database.isReadOnly else { return nil }
        let daily = LibraryBackup.Daily(library: url, date: clock())
        if let createdAt, daily.target == LibraryBackup.Daily(library: url, date: createdAt).target { return nil }
        return daily
    }

    /// Releases the database and its lock. Later calls throw `CoreError.closed`.
    public func close() {
        guard !isClosed else { return }
        isClosed = true
        database.close()
        lock?.release()
    }
}

/// An exclusive advisory lock held for the store's lifetime.
final class FileLock {
    private var descriptor: Int32

    init(path: String) throws(CoreError) {
        descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { throw .database(code: errno, message: "cannot open lock file: \(String(cString: strerror(errno)))") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(descriptor)
            throw .storeLocked
        }
    }

    deinit { release() }

    func release() {
        guard descriptor >= 0 else { return }
        Darwin.close(descriptor)
        descriptor = -1
    }
}

/// An address proven to Loon's feedback service and the key it gave, which sends reports as that address and deletes
/// its account. Nothing else.
public struct FeedbackAccount: Codable, Hashable, Sendable {
    public var email: String
    public var key: String

    public init(email: String, key: String) {
        self.email = email
        self.key = key
    }
}
