// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonChromium
import LoonCore
import LoonExtensions
import LoonRuntime
import WebKit

/// The running browser. `LoonStore` is the only record of profiles, spaces, folders, kept and
/// temporary tabs, their order, selection and per-space settings; windows render that state and
/// change it only through core commands. This object keeps what the store cannot: the live pages
/// (`BrowserTab`, keyed by the persisted `NodeID`), one `BrowserProfile` per core profile
/// (website data store and extension host, keyed by `ProfileID`) and the open windows.
@MainActor
public final class BrowserApplication: NSObject {
    public let store: LoonStore
    public let dataDirectory: URL
    /// Which links open in a Peek (Loon > Links), saved in the library's folder as they change.
    var linkSettings: LinkSettings {
        didSet {
            guard linkSettings != oldValue else { return }
            // A private window's settings are its opening library's: kept there, never saved beside the window.
            if let privateParent { return privateParent.linkSettings = linkSettings }
            privateBrowsers.forEach { $0.linkSettings = linkSettings }
            do { try linkSettings.save(to: dataDirectory) } catch { report(error, in: frontWindow) }
        }
    }
    /// Arc's own folder, which File > Import from Arc reads; nil for a library that is not the person's own, so
    /// tests and checks never reach Arc's data (`LaunchOptions.arcDirectory`).
    public let arcDirectory: URL?
    let news: BuildNews
    public let downloads: DownloadCenter
    public var addressInput: AddressInput {
        didSet { contexts.values.forEach { $0.addressInput = addressInput } }
    }
    public let promptPolicy: BrowserContext.PromptPolicy
    /// Background checks and hidden UI tests never show, order or focus windows.
    public let isHidden: Bool
    let persistsExtensionStorage: Bool
    /// True for a private window's browser (`init(privateWindowOf:extensionsOf:extensions:)`).
    public let isPrivate: Bool
    /// The browser that opened this private window's browser and holds it until its window closes.
    private(set) weak var privateParent: BrowserApplication?
    /// The host of the profile a private window was opened from: its extensions opted into private windows run there.
    private let privateExtensions: ExtensionHost?
    /// That profile, in the parent's library.
    let privateExtensionsProfile: ProfileID?
    /// Each open private window's browser, held here from ⇧⌘N until its window closes.
    public private(set) var privateBrowsers: [BrowserApplication] = []
    /// Whether profiles created from now on keep pages out of view running (`BrowserProfile`). A hidden run's do, so
    /// that its pages answer; a test that needs the suspension shown windows get turns it off first.
    var keepsHiddenPagesRunning: Bool

    public private(set) var windows: [BrowserWindowController] = []
    public private(set) var appWindows: [NodeID: WebAppWindowController] = [:]
    /// Little windows, by the temporary tab each shows.
    public private(set) var littleWindows: [NodeID: LittleWindowController] = [:]
    /// Live pages by node. A node without an entry is not loaded; its row still shows.
    public private(set) var liveTabs: [NodeID: BrowserTab] = [:]
    private var contexts: [ProfileID: BrowserContext] = [:]
    private(set) var extensionCoordinators: [ProfileID: ExtensionCoordinator] = [:]
    /// Restores each profile's enabled extensions in the background; launch never waits for it.
    private(set) var extensionRestores: [ProfileID: Task<Void, Never>] = [:]
    /// Typed addresses of nodes about to be created, handed to their live tab (`BrowserTab.typedTarget`).
    private(set) var typedLoads: [NodeID: URL] = [:]
    /// The one History window (History > Show History), once opened.
    var historyWindow: HistoryWindowController?

    /// Answers confirmations without a dialog. Hidden runs refuse anything not answered here.
    public var confirmationHandler: ((Confirmation) -> Bool)?
    /// Answers extension permission prompts without a dialog. Hidden runs deny anything not answered here.
    public var extensionPromptHandler: ((ExtensionPermissionRequest) -> ExtensionPermissionResponse)?
    /// Answers New Profile's engine question without a dialog: the engine, or nil to cancel. Hidden runs not
    /// answered here make a WebKit profile, the choice the dialog starts on.
    public var newProfileEngineHandler: (() -> BrowserEngine?)?
    /// Every confirmation asked, newest last, for tests and receipts.
    public private(set) var confirmationsAsked: [Confirmation] = []
    /// The last error shown to the person, for tests and receipts.
    public private(set) var lastNotice: String?
    /// How many times the About panel was asked for (a hidden run counts it instead of showing it).
    var aboutPanelRequests = 0
    /// Pages saved with Capture Page in this session, oldest first, for the File Library.
    var captures: [PageCapture] = []
    /// Screenshots macOS saved since `watchScreenshots` started, oldest first, which every profile's File Library lists.
    var screenshots: [Screenshot] = []
    private(set) var screenshotWatcher: ScreenshotWatcher?
    /// Looks up macOS's Screenshot setting again each time Loon comes to the front, while the watch follows it.
    private var screenshotSettingObserver: NSObjectProtocol?
    /// Test seam: answers Capture Page's save sheet with a file (nil cancels), so a hidden run can save.
    var captureDestinationOverride: ((String) -> URL?)?
    /// Where Copy Link as Markdown writes; tests give their own so the person's clipboard is never touched.
    var pasteboard = NSPasteboard.general
    /// Test seam: answers Print's panel, which a hidden run never shows, by setting up the operation itself (such
    /// as to save a PDF with no panel); the operation then runs as the panel would run it.
    var printPanelAnswer: ((NSPrintOperation) -> Void)?
    /// Test seam: takes what Share would hand the share picker, which a hidden run never shows.
    var shareRecorder: ((NSPreviewRepresentingActivityItem) -> Void)?

    /// URLs a new node was asked to open, for the node's first load. The library records them
    /// without userinfo; the first navigation still carries it, as typing the address would.
    private var requestedURLs: [NodeID: URL] = [:]
    private var pendingSessionSaves: Set<NodeID> = []
    private var sessionSaveTimer: Timer?
    private var archiveTimer: Timer?
    /// Whether this launch keeps daily copies of the library (`startDailyBackups()`).
    private var keepsDailyBackups = false
    /// The last daily copy started and the background task writing it.
    private(set) var dailyBackup: (daily: LibraryBackup.Daily, task: Task<URL?, Error>)?
    /// The built-in ad and tracker blocker every profile's pages share.
    let contentBlocking: ContentBlocking
    /// When background pages sleep to free memory.
    private(set) lazy var pageSleep = PageSleep(application: self)
    /// Asks WebKit which pages play media, for sound their script world cannot see.
    private(set) lazy var mediaWatch = MediaWatch(application: self)
    /// Each profile's runtime phase (machine 3): whether a runtime may exist and when removal attempts run.
    private(set) var profileRuntime = ProfileRuntime()
    /// Running removals of deleted profiles' data, by profile: the attempt under way or waiting.
    private(set) var profileRemovals: [ProfileID: Task<Void, Never>] = [:]
    /// Why the last attempt to remove a deleted profile's data failed; cleared once it succeeds.
    public private(set) var profileRemovalFailures: [ProfileID: String] = [:]
    /// Pauses before each attempt while Loon runs. When they are used up the library keeps the
    /// profile's record and the next launch starts over. Tests shorten them.
    var profileRemovalDelays: [Duration] = [.milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2), .seconds(4),
                                           .seconds(8), .seconds(15), .seconds(30), .seconds(60)]
    /// Test seam: replaces the removal of a deleted profile's stored data.
    var removeProfileDataOverride: ((ProfileID) async throws -> Void)?
    /// Whether Loon is the Mac's default browser and the request to make it so. Tests replace it with stand-in handlers.
    var defaultBrowser: DefaultBrowser
    /// Whether the sidebar offers to make Loon the default browser (`startDefaultBrowserOffer`).
    var offersDefaultBrowser = false
    /// The request to macOS under way, whose answer the window that asked shows.
    var defaultBrowserRequest: Task<Bool, Error>?

    public var state: BrowserState { store.state }

    /// Opens (or creates) the library in `dataDirectory`. Fails, leaving the library's contents as they are,
    /// when the database cannot be opened; the caller shows that error and never deletes data.
    /// A library saved under an earlier name, in one of `earlierLibraries`' folders (the default
    /// folder's earlier names) or as an earlier file name in `dataDirectory` (all that nil looks
    /// for), is first moved to the current names; libraries found under more than one name are
    /// refused, not merged.
    public init(dataDirectory: URL, earlierLibraries: [LibraryRename.Era]? = nil, downloadsDirectory: URL,
                addressInput: AddressInput = AddressInput(), promptPolicy: BrowserContext.PromptPolicy = .ask,
                hidden: Bool, persistsExtensionStorage: Bool = true,
                releaseNotes: URL? = Bundle.main.url(forResource: "ReleaseNotes", withExtension: "json"),
                contentRules: URL? = Bundle.main.url(forResource: "ContentRules", withExtension: "json"),
                arcDirectory: URL? = nil) throws {
        let (openedStore, isNewLibrary) = try FlowTrace.interval("LibraryOpen") { () throws -> (LoonStore, Bool) in
            try LibraryRename.run(directory: dataDirectory, database: StorageNames.database,
                                  earlier: earlierLibraries ?? StorageNames.Legacy.libraries(home: nil))
            try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
            let databaseURL = dataDirectory.appending(path: StorageNames.database)
            let isNewLibrary = !FileManager.default.fileExists(atPath: databaseURL.path(percentEncoded: false))
            return (try LoonStore(url: databaseURL), isNewLibrary)
        }
        news = BuildNews(resource: releaseNotes, directory: dataDirectory)
        store = openedStore
        contentBlocking = ContentBlocking(rules: contentRules, storeDirectory: dataDirectory.appending(path: "ContentRuleLists"),
                                          isEnabled: openedStore.blocksAdsAndTrackers,
                                          isAllowed: { [weak openedStore] profile, site in
            openedStore?.adsAllowed(onSite: site, in: profile) ?? false
        })
        self.dataDirectory = dataDirectory
        linkSettings = LinkSettings.load(from: dataDirectory)
        self.arcDirectory = arcDirectory
        ChromiumEngine.useDataDirectory(dataDirectory)
        ChromiumEngine.removeLeftoverCacheFolders(keeping: Set(openedStore.state.profiles.keys)
                                                    .union(openedStore.pendingProfileRemovals))
        downloads = DownloadCenter(directory: downloadsDirectory)
        self.addressInput = addressInput
        self.promptPolicy = promptPolicy
        isHidden = hidden
        keepsHiddenPagesRunning = hidden
        self.persistsExtensionStorage = persistsExtensionStorage
        defaultBrowser = DefaultBrowser(bundle: .main, handlers: hidden ? NoWebLinkHandlers() : SystemWebLinkHandlers())
        isPrivate = false
        privateExtensions = nil
        privateExtensionsProfile = nil
        super.init()
        if isNewLibrary { adoptLegacyProfile() }
        contentBlocking.prepare()
        // The library's profiles, and those deleted before a quit or crash whose data is not gone yet.
        noteKnownProfiles()
        downloads.onChange = { [weak self] item in
            // Only windows showing the downloading tab's profile list it; a private window's profile is its own.
            let windows = (self?.windows ?? []) + (self?.privateBrowsers.flatMap(\.windows) ?? [])
            windows.filter { $0.profileID == item.profileID }.forEach { $0.downloadDidChange(item) }
        }
        // At launch no window shows anything yet.
        _ = try? store.perform(.archiveIdleTabs(keeping: []))
        // Pictures whose deletion a quit or crash cut short, or whose item was never saved, go now.
        easelStorage.sweep(keeping: state)
        archiveTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.archiveIdleTabs()
                self?.backUpDailyIfDue()
            }
        }
        if !hidden { pageSleep.start() }
        mediaWatch.start()
    }

    /// The browser behind one private window. Its library is an in-memory LoonCore store (`LoonStore.inMemory`)
    /// holding one profile with one space, whose tabs are the window's; its profile's WebKit store is
    /// non-persistent (`BrowserProfile(privateWindowWith:)`). Its browsing reaches neither `parent`'s library nor its
    /// data folder. It shares only the app-wide downloads (a download still saves to the download folder), the address
    /// settings, the default browser check, and two settings it reads and sets in `parent`'s library: the ad blocker's
    /// switch, View > Block Ads and Trackers, and Loon > Links, saved in `parent`'s data folder. The sites it allows ads
    /// on stay in its own library. `extensions` is the opening profile's host, whose extensions run here only when
    /// opted into private windows. Its `dataDirectory` is a folder in the temporary folder that nothing creates.
    init(privateWindowOf parent: BrowserApplication, extensionsOf profile: ProfileID?, extensions: ExtensionHost?) throws(CoreError) {
        store = try LoonStore.inMemory()
        dataDirectory = FileManager.default.temporaryDirectory
            .appending(path: "Loon Private Window \(UUID().uuidString)", directoryHint: .isDirectory)
        // No notes, so nothing is read or marked seen.
        news = BuildNews(resource: nil, directory: dataDirectory)
        linkSettings = parent.linkSettings
        defaultBrowser = parent.defaultBrowser
        // Bringing Arc over fills a library that keeps things, so a private window neither offers nor reads Arc.
        arcDirectory = nil
        downloads = parent.downloads
        // Ads stay blocked as in the profile's windows; the list is the app's one compiled copy.
        contentBlocking = parent.contentBlocking
        addressInput = parent.addressInput
        promptPolicy = parent.promptPolicy
        isHidden = parent.isHidden
        keepsHiddenPagesRunning = parent.keepsHiddenPagesRunning
        persistsExtensionStorage = false
        isPrivate = true
        privateParent = parent
        privateExtensions = extensions
        privateExtensionsProfile = profile
        super.init()
        confirmationHandler = parent.confirmationHandler
        extensionPromptHandler = parent.extensionPromptHandler
        noteKnownProfiles()
        // The window's one space is its "Private" heading. Straight through the store: no person's command renames it.
        let space = store.state.selectedSpaceID
        _ = try store.perform([.renameSpace(space, name: "Private"), .setSpaceIcon(space, icon: "eye.slash")])
        // No archive timer: a private window's tabs are never archived, only closed.
        if !isHidden { pageSleep.start() }
        mediaWatch.start()
    }

    /// File › New Private Window (⇧⌘N): a window whose browsing leaves nothing behind, with the extensions of
    /// `profile` (the window it was asked from) that are opted into private windows. Asked of a private window's
    /// browser, it opens another private window beside it.
    @discardableResult
    public func openPrivateWindow(extensionsOf profile: ProfileID? = nil) -> BrowserWindowController? {
        if let privateParent {
            return privateParent.openPrivateBrowser(extensionsOf: privateExtensionsProfile, extensions: privateExtensions)
        }
        let id = profile.flatMap { state.profiles[$0] == nil ? nil : $0 } ?? frontWindow?.profileID ?? state.selectedProfile.id
        return openPrivateBrowser(extensionsOf: id, extensions: context(for: id)?.profile.extensions)
    }

    private func openPrivateBrowser(extensionsOf profile: ProfileID?, extensions: ExtensionHost?) -> BrowserWindowController? {
        do {
            let browser = try BrowserApplication(privateWindowOf: self, extensionsOf: profile, extensions: extensions)
            privateBrowsers.append(browser)
            return browser.openWindow()
        } catch {
            report(error, in: frontWindow)
            return nil
        }
    }

    /// A private window closed: its browser lets go of its pages, its store and its library, and this browser
    /// lets go of it, so WebKit drops the window's website data with its last web view.
    func privateBrowserDidClose(_ browser: BrowserApplication) {
        guard let index = privateBrowsers.firstIndex(where: { $0 === browser }) else { return }
        privateBrowsers.remove(at: index)
        browser.shutDown()
    }

    /// Commands a private window's library takes: tabs opened, shown, moved, renamed, split and closed within its one
    /// space. Everything that would keep a page (keep, favorites, folders, web apps, easels, spaces, profiles,
    /// archiving) is refused, so no surface can offer it by mistake.
    static func isAllowedInPrivateWindow(_ command: Command) -> Bool {
        func temporary(_ location: Location?) -> Bool {
            guard let location else { return true }
            if case .temporary = location.container { return true }
            return false
        }
        switch command {
        case .openTab(_, _, _, let at): return temporary(at)
        case .move(_, let to, _): return temporary(to)
        case .restoreArchived(_, let at): return temporary(at)
        // The space's settings change with the sidebar's width and the split's shares, in memory only.
        case .activate, .closeTab, .updatePage, .setCustomTitle, .setSplitView, .selectSpace, .deleteArchived,
             .updateSpaceSettings, .setFolderExpanded: return true
        case .deleteNode(_, let discard): return !discard
        default: return false
        }
    }

    /// Starts keeping daily copies of the library (`LibraryBackup.Daily`): today's now, and each later day's when the
    /// ten-minute timer finds the UTC day has changed. Each is written by a background task, so nothing waits for it.
    /// An interactive launch starts this once its first window shows.
    func startDailyBackups() {
        keepsDailyBackups = true
        backUpDailyIfDue()
    }

    private func backUpDailyIfDue() {
        guard keepsDailyBackups, let daily = store.dailyBackup(), daily.target != dailyBackup?.daily.target else { return }
        // One try a day: a copy that fails leaves no file, and the next launch tries again.
        dailyBackup = (daily, Task.detached(priority: .utility) { try daily.make() })
    }

    /// What the ten-minute timer does: archives temporary tabs idle past their space's interval, except
    /// what a window shows (D10a).
    func archiveIdleTabs() {
        perform([.archiveIdleTabs(keeping: nodesOnScreen)], in: nil)
    }

    /// Every node a window shows: each browser window's selected node and the pages of the split it
    /// shows, and each web app window's and little window's node.
    var nodesOnScreen: Set<NodeID> {
        var shown = Set(appWindows.keys).union(littleWindows.keys)
        for window in windows {
            if let id = window.selectedNodeID { shown.insert(id) }
            if let split = window.shownSplit { shown.formUnion(split.members) }
        }
        return shown
    }

    /// A window started or stopped showing a page.
    func screenDidChange() {
        pageSleep.screenDidChange(nodesOnScreen)
        for window in windows { window.sidebar.refreshNowPlaying() }
    }

    /// The previous shell kept one website data store named in `profile.json`. A new library
    /// takes that identifier for its first profile so existing sign-ins keep working.
    private func adoptLegacyProfile() {
        struct Record: Decodable { var identifier: UUID }
        let url = dataDirectory.appending(path: "profile.json")
        guard let data = try? Data(contentsOf: url), let record = try? JSONDecoder().decode(Record.self, from: data),
              state.profiles[ProfileID(record.identifier)] == nil else { return }
        let fresh = state.selectedProfile
        let legacy = ProfileID(record.identifier)
        _ = try? store.perform([.createProfile(id: legacy, name: fresh.name, firstSpaceName: state.selectedSpace.name),
                            .selectProfile(legacy), .deleteProfile(fresh.id)])
    }

    // MARK: Profiles

    /// The live services for a profile, created on first use; nil for a profile that is gone or being
    /// removed, which never gets a runtime again (D06).
    public func context(for id: ProfileID) -> BrowserContext? {
        if let context = contexts[id] { return context }
        sendProfile(.requested(id))
        return contexts[id]
    }

    /// The live services for a profile that exists by construction: a window's, or a node's.
    public func requireContext(for id: ProfileID) -> BrowserContext {
        guard let context = context(for: id) else { preconditionFailure("no runtime for profile \(id), which is gone") }
        return context
    }

    /// Creates a profile's runtime. Extensions are attached before any of its web views exist, and their
    /// restore runs without holding up launch.
    private func createContext(_ id: ProfileID) {
        // A private window's profile has a non-persistent store and borrows its opening profile's extension host.
        let extensionsDirectory = self.extensionsDirectory(id)
        let profile = isPrivate
            ? BrowserProfile(privateWindowWith: id, extensions: privateExtensions, extensionsDirectory: extensionsDirectory,
                             keepsHiddenPagesRunning: keepsHiddenPagesRunning)
            : BrowserProfile(id: id, engine: state.profiles[id]?.engine ?? .webkit, extensionsDirectory: extensionsDirectory,
                             persistsExtensionStorage: persistsExtensionStorage,
                             keepsHiddenPagesRunning: keepsHiddenPagesRunning)
        let context = BrowserContext(profile: profile, downloads: downloads, addressInput: addressInput,
                                     promptPolicy: promptPolicy)
        if !isPrivate { context.rememberedZoom = { [weak self] site in self?.store.pageZoom(forSite: site, in: id) } }
        context.contentBlocking = contentBlocking
        // The shared blocker reads the opening library; a private window's allowed sites are in its own store.
        if isPrivate {
            context.adsAllowed = { [weak self] site in self?.store.adsAllowed(onSite: site, in: id) ?? false }
        }
        context.documentMayShowIcon = { [weak self] tab in self?.discoverFavoriteIcon(of: tab) }
        context.documentDidFinish = { [weak self] tab in self?.readSiteName(of: tab) }
        context.displayNames.onArrival = { [weak self] pages, files in
            var more = false
            for window in self?.windows ?? [] where window.profileID == id {
                // Every flush asks the sidebar, so a pass that ran out of time continues whatever else arrived.
                if window.sidebar.displayNamesArrived() { more = true }
                guard !pages.isEmpty || !files.isEmpty else { continue }
                if !pages.isEmpty { window.commandBar?.displayNamesArrived() }
                // A capture's row is named after its page, so page names reach the File Library and recent files too.
                window.shelf?.displayNamesArrived()
                window.recentFiles?.displayNamesArrived()
            }
            return more
        }
        context.record = { [weak self] tab, url, title in self?.record(tab, url: url, title: title) }
        contexts[id] = context
        // A private window remembers no zoom, visited site or history, has no icon files, and its borrowed host's
        // coordinator is the opening profile's.
        guard !isPrivate else { return }
        context.rememberZoom = { [weak self] site, zoom, tab in self?.rememberZoom(zoom, forSite: site, from: tab) }
        context.rememberVisit = { [weak self] url, typed in self?.rememberVisit(to: url, typed: typed, in: id) }
        context.recordHistory = { [weak self] url, title in self?.recordHistory(url, title: title, in: id) }
        context.retitleHistory = { [weak self] url, title in self?.retitleHistory(url, title: title, in: id) }
        pruneIconFiles(in: context)
        if fetchesMissingIcons { fetchMissingIcons(in: context) }
        if let host = profile.extensions {
            let coordinator = ExtensionCoordinator(application: self, profileID: id, host: host)
            extensionCoordinators[id] = coordinator
            host.delegate = coordinator
            extensionRestores[id] = Task { @MainActor [weak self, weak coordinator] in
                let enabled = host.installedExtensions.filter { $0.isEnabled && !$0.isLoaded }.map(\.id)
                // restore() begins every load, in install order, before its first await; the coordinator then
                // joins each one and rebuilds the toolbars as it is loaded (D09).
                let restoring = Task { @MainActor in await host.restore() }
                await coordinator?.followRestore(of: enabled)
                _ = await restoring.value
                self?.sendProfile(.restoreFinished(id))
                self?.extensionsDidChange(in: id)
            }
        }
    }

    // MARK: The profile runtime core

    func sendProfile(_ event: ProfileEvent) {
        let (next, effects) = ProfileRuntimeCore.reduce(profileRuntime, event)
        profileRuntime = next
        // A live deletion releases its context before starting removal. Carry its actual
        // store across those two effects, not across subsequent retries or launches.
        var retiringStores: [ProfileID: WKWebsiteDataStore] = [:]
        for effect in effects { run(effect, retiringStores: &retiringStores) }
    }

    /// Tells the core which profiles the library has and which await removal.
    private func noteKnownProfiles() {
        sendProfile(.known(Set(state.profiles.keys), pendingRemoval: Set(store.pendingProfileRemovals)))
    }

    private func run(_ effect: ProfileEffect, retiringStores: inout [ProfileID: WKWebsiteDataStore]) {
        switch effect {
        case .createContext(let id): createContext(id)
        case .refuse: break
        case .releaseContext(let id):
            if case .removing = profileRuntime.phases[id] { retiringStores[id] = contexts[id]?.profile.dataStore }
            releaseContext(id)
        case .startRemoval(let id):
            guard hasPendingDeletion(id) else { return }
            let retiring = retiringStores.removeValue(forKey: id)
            let drain = Task { await Self.clearRetiringCookies(id, store: retiring) }
            scheduleRemovalAttempt(id, number: 0, after: drain)
        case .scheduleAttempt(let id, let number): scheduleRemovalAttempt(id, number: number)
        case .retireRecord(let id):
            profileRemovals[id] = nil
            profileRemovalFailures[id] = nil
        case .notice(let reason):
            report(ProfileDataRemovalPending(reason: reason), in: nil)
        case .settingsLeave(let id):
            ExtensionsSettingsController.shared(for: self)?.profileWasDeleted(id)
        }
    }

    func existingContext(for id: ProfileID) -> BrowserContext? { contexts[id] }

    func profileDirectory(_ id: ProfileID) -> URL {
        dataDirectory.appending(path: "Profiles/\(id.rawValue.uuidString)", directoryHint: .isDirectory)
    }

    /// The folder a profile's extension host keeps its packages and install list in.
    func extensionsDirectory(_ id: ProfileID) -> URL {
        profileDirectory(id).appending(path: "Extensions", directoryHint: .isDirectory)
    }

    /// Where easels keep their pictures: inside each profile's folder, so they go when the profile does.
    var easelStorage: EaselStorage {
        EaselStorage(profilesDirectory: dataDirectory.appending(path: "Profiles", directoryHint: .isDirectory))
    }

    func extensionsDidChange(in profile: ProfileID) {
        for window in windows where window.profileID == profile { window.content.reloadExtensionActions() }
        for window in appWindows.values where state.profileID(ofNode: window.nodeID) == profile {
            window.content.reloadExtensionActions()
        }
        for window in littleWindows.values where state.profileID(ofNode: window.nodeID) == profile {
            window.content.reloadExtensionActions()
        }
        let host = existingContext(for: profile)?.profile.extensions
        for browser in privateBrowsers where host != nil && browser.privateExtensions === host {
            browser.windows.forEach { $0.content.reloadExtensionActions() }
        }
        ExtensionsSettingsController.shared(for: self)?.reload()
    }

    // MARK: Commands

    /// Applies commands through the store, then the effects on live pages, then redraws.
    /// - Parameter refresh: false skips the redraw of every window. A caller that passes false must then
    ///   restate the rows it changed itself: a later tab switch restates only the rows of the pages it moves
    ///   between, so a row changed without a redraw can stay stale.
    @discardableResult
    func tryPerform(_ commands: [Command], refresh: Bool = true) throws(CoreError) -> CommandEffects {
        if isPrivate, !commands.allSatisfy(Self.isAllowedInPrivateWindow) {
            throw .invalidOperation("a private window keeps nothing")
        }
        let effects = try FlowTrace.interval("StoreCommit") { () throws(CoreError) -> CommandEffects in
            try store.perform(commands)
        }
        apply(effects)
        if !effects.closedTabs.isEmpty || !effects.profileChanged.isEmpty || commands.contains(where: {
            switch $0 { case .updatePage, .setHomeURL, .deleteSpace, .move, .deleteNode, .archiveIdleTabs: true; default: false }
        }) {
            for context in contexts.values { pruneIconFiles(in: context) }
        }
        if refresh { refreshWindows() }
        return effects
    }

    /// Like `tryPerform`, but shows a refusal or storage error instead of throwing. `refresh` is as there:
    /// a caller that passes false restates the rows it changed itself.
    @discardableResult
    func perform(_ commands: [Command], in window: BrowserWindowController?, refresh: Bool = true) -> CommandEffects? {
        do {
            return try tryPerform(commands, refresh: refresh)
        } catch {
            report(error, in: window)
            return nil
        }
    }

    /// Performs commands that may need consent: deleting kept items, or moving into another
    /// profile. The person is asked, and only a yes retries with that consent.
    @discardableResult
    func performWithConsent(in window: BrowserWindowController?, discarding subject: String = "",
                            _ build: (_ discard: Bool, _ crossProfile: CrossProfileConsent) -> [Command]) -> CommandEffects? {
        var discard = false
        var consent = CrossProfileConsent.reject
        while true {
            do {
                return try tryPerform(build(discard, consent))
            } catch .wouldDiscardKeptItems(let summary) where !discard {
                guard confirm(.discard(summary, subject: subject), in: window) else { return nil }
                discard = true
            } catch .crossProfileMoveNeedsConfirmation(let notice) where consent == .reject {
                guard confirm(.crossProfile(notice, state: state), in: window) else { return nil }
                consent = .confirmed
            } catch {
                report(error, in: window)
                return nil
            }
        }
    }

    func confirm(_ confirmation: Confirmation, in window: BrowserWindowController?) -> Bool {
        confirmationsAsked.append(confirmation)
        if let confirmationHandler { return confirmationHandler(confirmation) }
        guard !isHidden else { return false }
        let alert = NSAlert()
        alert.messageText = confirmation.title
        alert.informativeText = confirmation.message
        alert.alertStyle = confirmation.isDestructive ? .critical : .warning
        alert.addButton(withTitle: confirmation.confirmTitle)
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = confirmation.isDestructive
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// New Profile's question: which engine the new profile's pages run on, fixed for its life. Nil when cancelled.
    func chooseNewProfileEngine() -> BrowserEngine? {
        if let newProfileEngineHandler { return newProfileEngineHandler() }
        guard !isHidden else { return .webkit }
        let alert = NSAlert()
        alert.messageText = "New Profile"
        alert.informativeText = "Choose the engine this profile’s pages run on. It can’t be changed later."
        let webKit = NSButton(radioButtonWithTitle: "WebKit, the engine Safari uses", target: nil, action: nil)
        let chromium = NSButton(radioButtonWithTitle: "Chromium, the engine Chrome uses", target: nil, action: nil)
        // Sharing an action makes the two buttons one radio group.
        for button in [webKit, chromium] {
            button.target = self
            button.action = #selector(engineChoiceChanged(_:))
        }
        webKit.state = .on
        let choices = NSStackView(views: [webKit, chromium])
        choices.orientation = .vertical
        choices.alignment = .leading
        choices.spacing = 6
        choices.frame = NSRect(origin: .zero, size: choices.fittingSize)
        alert.accessoryView = choices
        alert.addButton(withTitle: "Create Profile")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return chromium.state == .on ? .chromium : .webkit
    }

    @objc private func engineChoiceChanged(_ sender: NSButton) {}

    func report(_ error: Error, in window: BrowserWindowController?) {
        let text = Self.describe(error)
        lastNotice = text
        (window ?? frontWindow)?.sidebar.showNotice(text)
    }

    /// Where an error surfaced: a failed edit to an open library, or the library not opening at all.
    enum ErrorContext { case edit, open }

    static func describe(_ error: Error, context: ErrorContext = .edit) -> String {
        guard let error = error as? CoreError else { return error.localizedDescription }
        switch error {
        case .wouldCreateCycle: return "A folder can’t go inside itself."
        case .invalidLocation(let detail):
            if detail.contains("temporary") { return "Only tabs can go in the Tabs list." }
            if detail.contains("favorites") { return "Folders can’t be favorites." }
            if detail.contains("own profile") { return "An archived tab can only be restored in its own profile." }
            return "That item can’t go there."
        case .cannotDeleteLast(let what):
            return what.contains("space") ? "A profile needs at least one space." : "The last profile can’t be deleted."
        case .invalidName: return "Names can’t be empty."
        case .invalidSettings(let detail): return "Those settings aren’t valid: \(detail)."
        case .invalidOperation(let detail): return "That can’t be done: \(detail)."
        case .notFound: return "That item no longer exists."
        case .duplicateID: return "That item already exists."
        case .database(_, let message) where context == .open:
            return "Loon couldn’t read the library file (\(message))."
        case .database(_, let message):
            return "Loon couldn’t save that change (\(message)). Nothing was changed; try again."
        case .closed: return "The library is closed."
        case .storeLocked: return "Another copy of Loon is using this library."
        case .schemaTooNew: return "This library was made by a newer Loon."
        case .notALoonDatabase: return "This file isn’t a Loon library."
        case .backupFailed(let path, let reason):
            // The copy's folder is the library's, which the library error names.
            let copy = URL(filePath: path)
            return "Loon couldn’t save a copy of the library to \(copy.deletingLastPathComponent().lastPathComponent)/\(copy.lastPathComponent) "
                + "in its folder (\(reason)), so it didn’t upgrade the library for this version of Loon."
        case .conflictingLibraries(let paths):
            return "There are libraries under more than one of Loon’s names, at \(ListFormatter.localizedString(byJoining: paths)). "
                + "Loon won’t choose between them or merge them. Move the ones you don’t want out of the way, then try again."
        case .invalidState(let detail): return "The library is damaged: \(detail)"
        case .wouldDiscardKeptItems, .crossProfileMoveNeedsConfirmation: return "That needs your confirmation."
        }
    }

    /// An Arc import's commands and visited sites, saved by the store as one change, then carried out and drawn as
    /// `tryPerform` does.
    @discardableResult
    func tryPerformArcImport(_ plan: ArcSidebarImport.Plan) throws(CoreError) -> CommandEffects {
        let effects = try FlowTrace.interval("StoreCommit") { () throws(CoreError) -> CommandEffects in
            try store.performArcImport(plan.commands, siteVisits: plan.siteVisits)
        }
        apply(effects)
        refreshWindows()
        return effects
    }

    /// Carries out what a command did to live pages. A same-profile move reports nothing, so
    /// its page simply stays where it is and the windows redraw around it.
    private func apply(_ effects: CommandEffects) {
        for id in effects.unloadedTabs {
            saveSessionNow(id)
            unload(id)
        }
        for id in effects.closedTabs.union(effects.profileChanged) { unload(id) }
        for profile in effects.deletedProfiles {
            for (nodeID, tab) in liveTabs where tab.context.profile.id == profile { unload(nodeID) }
            sendProfile(.deleted(profile))
        }
        easelStorage.remove(effects.removedEaselFiles)
        noteKnownProfiles()
        // A renamed web app's page reads as its new name until the page gives a title.
        for (id, tab) in liveTabs where tab.appName != nil { tab.appName = state.nodes[id]?.displayTitle }
    }

    /// Saves a background page's history and releases it, as closing a kept tab does; its row stays and
    /// selecting it loads the page again from that history. `PageSleep` decides when.
    func sleep(_ id: NodeID) {
        saveSessionNow(id)
        unload(id)
        for window in windows { window.sidebar.updateRows([id]) }
    }

    /// Releases a node's live page; its row, if any, stays.
    func unload(_ id: NodeID) {
        appWindows[id]?.releaseTab()
        littleWindows[id]?.releaseTab()
        guard let tab = liveTabs.removeValue(forKey: id) else { return }
        pageSleep.pageReleased(id)
        defer { for window in windows { window.sidebar.refreshNowPlaying() } }
        pendingSessionSaves.remove(id)
        (tab.host as? TabPresenting)?.liveTabWillClose(tab)
        if let extensionTab = tab.extensionTab, let host = tab.context.profile.extensions, extensionTab.window != nil {
            try? host.closeTab(extensionTab)
        }
        tab.close()
    }

    /// Releases a deleted profile's runtime: its restore, its extension coordinator and extensions.
    private func releaseContext(_ id: ProfileID) {
        for (nodeID, tab) in liveTabs where tab.context.profile.id == id { unload(nodeID) }
        for browser in privateBrowsers where browser.privateExtensions != nil
            && browser.privateExtensions === contexts[id]?.profile.extensions {
            // A private window whose extensions came from this profile closes with it: the host goes now.
            browser.windows.forEach { $0.window?.close() }
        }
        guard let context = contexts.removeValue(forKey: id) else { return }
        extensionRestores.removeValue(forKey: id)?.cancel()
        extensionCoordinators[id] = nil
        context.profile.extensions?.unloadAll()
    }

    // MARK: Deleted profiles' data

    /// One attempt to remove a deleted profile's data, after its pause, then retiring its record in the
    /// library. WebKit refuses to remove a store it still uses (a site's service worker can keep one busy
    /// for several seconds after its pages close), so the core schedules failed attempts again after
    /// longer pauses. If every attempt fails, the record stays and the next launch tries again; the
    /// person is told.
    private func scheduleRemovalAttempt(_ id: ProfileID, number: Int, after drain: Task<Void, Never>? = nil) {
        guard number < profileRemovalDelays.count else { return }
        let delay = profileRemovalDelays[number]
        profileRemovals[id] = Task { @MainActor [weak self] in
            do {
                await drain?.value
                try Task.checkCancellation()
                try await Task.sleep(for: delay)
            } catch {
                return  // Loon is quitting; the record stays for the next launch.
            }
            guard let self else { return }
            let attemptsLeft = profileRemovalDelays.count - number - 1
            do {
                if let override = removeProfileDataOverride {
                    try await override(id)
                } else {
                    try await removeStoredData(ofDeletedProfile: id)
                }
                try store.completeProfileRemoval(id)
                sendProfile(.attemptFinished(id, succeeded: true, reason: nil, attemptsLeft: attemptsLeft))
            } catch {
                profileRemovalFailures[id] = Self.describe(error)
                if attemptsLeft == 0 { profileRemovals[id] = nil }
                sendProfile(.attemptFinished(id, succeeded: false, reason: Self.describe(error), attemptsLeft: attemptsLeft))
            }
        }
    }

    private func pruneIconFiles(in context: BrowserContext) {
        guard context.favoriteIcons.hasArtwork else { return }
        let id = context.profile.id
        let origins = state.nodes.values.lazy.filter { self.state.profileID(of: $0.container) == id && $0.kind != .folder }
            .flatMap { [$0.url, $0.homeURL].compactMap { FavoriteIcons.origin($0) } }
        context.favoriteIcons.retainArtwork(for: Set(origins))
    }

    /// Icon looks started and not yet ended, so a check can wait for them before reading the sidebar.
    private(set) var iconLooksUnderWay = 0
    /// Every icon look ever started, so a check can tell whether one began while it was capturing.
    private(set) var iconLooksStarted = 0

    /// Only a committed main document can ask for artwork, and its read waits until its head is parsed.
    /// Painting a sidebar never starts a request; unopened rows are only fetched once at launch
    /// (`fetchMissingIcons(in:)`).
    func discoverFavoriteIcon(of tab: BrowserTab) {
        let profile = tab.context.profile.id, document = tab.committedNavigationCount
        guard let url = tab.committedURL, let origin = FavoriteIcons.origin(url), let view = tab.pageView else { return }
        func current() -> Bool {
            guard liveTabs[tab.nodeID] === tab, let node = state.nodes[tab.nodeID], state.profileID(ofNode: tab.nodeID) == profile,
                  tab.showsCommittedDocument, tab.committedNavigationCount == document,
                  FavoriteIcons.origin(tab.committedURL) == origin else { return false }
            return node.kind != .webApp || FavoriteIcons.origin(node.homeURL ?? node.url) == origin
        }
        guard current(), tab.iconAttemptedForDocument != document else { return }
        let icons = tab.context.favoriteIcons, extensions = tab.context.profile.extensions
        // A shell read would skip the profile's request blockers, so while one may apply only the page's own
        // WebKit fetches look for the icon. Asked at each request, since a blocker can arrive mid-look.
        let shellAllowed: @Sendable @MainActor () -> Bool = { extensions?.mayBlockRequests != true }
        guard icons.image(for: url) == nil, let attempt = icons.beginDiscovery(origin: origin, limited: !shellAllowed()) else { return }
        tab.iconAttemptedForDocument = document
        iconLooksUnderWay += 1
        iconLooksStarted += 1
        Task { @MainActor in
            defer { iconLooksUnderWay -= 1 }
            switch await icons.read(in: view, origin: origin, shellAllowed: shellAllowed, stillCurrent: current) {
            case .found(let image) where current():
                // Do not leave a history of transient navigations. Persist only if this origin is
                // already present in the profile's stored open/kept row; prune when that reference goes.
                let node = state.nodes[tab.nodeID]
                let referenced = [node?.url, node?.homeURL].contains { FavoriteIcons.origin($0) == origin }
                icons.store(image, origin: origin, persistent: referenced)
                for window in windows where window.profileID == profile { window.sidebar.favoriteIconArrived(origin: origin) }
            case .missing(let limited):
                // A read a blocker refused or stopped taught nothing about that icon, so a look without
                // the blocker may try it within the miss window.
                if limited { icons.limitMiss(origin: origin, attempt: attempt) }
            case .found, .superseded:
                // A page that replaces itself right after it finishes (a search results page does) would
                // otherwise hold its own final document off for the ten-minute miss window.
                icons.abandonDiscovery(origin: origin, attempt: attempt)
                // A navigation that starts stops the look, but one stopped before it commits leaves this
                // document in place; it may look again once it is current.
                if tab.committedNavigationCount == document, tab.iconAttemptedForDocument == document { tab.iconAttemptedForDocument = nil }
                for other in liveTabs.values where other.context.profile.id == profile && FavoriteIcons.origin(other.committedURL) == origin {
                    discoverFavoriteIcon(of: other)
                }
            }
        }
    }

    /// Reads the name a finished page gives its site, so its rows can leave that name out of the page's title.
    func readSiteName(of tab: BrowserTab) {
        let document = tab.committedNavigationCount
        guard let url = tab.committedURL, url.scheme == "https" || url.scheme == "http", let view = tab.pageView else { return }
        Task { @MainActor in
            let name = await DisplayNames.readSiteName(in: view)
            guard liveTabs[tab.nodeID] === tab, !tab.isClosed, tab.committedNavigationCount == document,
                  tab.context.displayNames.noteSiteName(name, for: url) else { return }
            let profile = tab.context.profile.id
            for window in windows where window.profileID == profile { window.sidebar.refresh(tab) }
        }
    }

    /// The sites each profile's passes have asked this launch: a later pass asks only sites added since.
    private var iconFetchSites: [ProfileID: Set<String>] = [:]
    /// Each profile's latest pass; the next one waits for it, so a profile never asks more than
    /// `launchIconFetches` sites at once.
    private(set) var iconFetchPasses: [ProfileID: Task<Void, Never>] = [:]
    /// Set by an ordinary launch, so a profile whose runtime starts later in it gets its pass too. Tests
    /// and background checks leave it off.
    private var fetchesMissingIcons = false
    static let launchIconFetches = 4

    /// Starts the launch pass for every profile with a runtime now and each one started later.
    func startFetchingMissingIcons() {
        fetchesMissingIcons = true
        for context in contexts.values { fetchMissingIcons(in: context) }
    }

    /// Rows an Arc import just added fetch their sites' icons now rather than at the next launch.
    func fetchIconsOfAddedRows(in context: BrowserContext) {
        if fetchesMissingIcons { fetchMissingIcons(in: context) }
    }

    /// Once per launch for each site, fetches an icon for each kept tab, web app and favorite whose site has none
    /// saved, so its row shows one before it is opened: the icons its home page's head declares, else the site's
    /// `/favicon.ico`, through the profile-free cookie-free `fetcher`, at most `launchIconFetches` sites at
    /// a time. Skipped while the profile's extensions may block requests, since these requests pass by them.
    @discardableResult
    func fetchMissingIcons(in context: BrowserContext) -> Task<Void, Never>? {
        let id = context.profile.id
        let icons = context.favoriteIcons
        // Also asked before each request, so a profile removed during the pass contacts no more of its sites.
        // It reaches the profile only through the weakly held context: WebKit cannot remove a deleted profile's
        // store while the pass keeps the context or its extension host, which holds the same store.
        let allowed: @Sendable @MainActor () -> Bool = { [weak self, weak context] in
            guard let context else { return false }
            return context.profile.extensions?.mayBlockRequests != true && self?.contexts[id] === context
        }
        guard allowed() else { return nil }
        var sites: [(origin: String, home: URL)] = []
        var asked = iconFetchSites[id, default: []]
        let nodes = state.nodes.values.filter { $0.kind.isPage && $0.isKept && self.state.profileID(ofNode: $0.id) == id }
        for node in nodes.sorted(by: { $0.lastActiveAt > $1.lastActiveAt }) {
            let shown = node.kind == .webApp ? node.homeURL ?? node.url : node.url
            guard let origin = FavoriteIcons.origin(shown), !asked.contains(origin),
                  icons.image(for: shown) == nil, let root = URL(string: origin + "/") else { continue }
            let home = [node.homeURL, shown].compactMap { $0 }.first { FavoriteIcons.origin($0) == origin } ?? root
            sites.append((origin, home))
            asked.insert(origin)
        }
        guard !sites.isEmpty else { return nil }
        iconFetchSites[id] = asked
        let fetcher = icons.fetcher, previous = iconFetchPasses[id]
        let pass = Task { @MainActor [weak self] in
            await previous?.value
            await withTaskGroup(of: (String, CGImage?).self) { group in
                var next = sites.makeIterator()
                func add() -> Bool {
                    guard let site = next.next() else { return false }
                    group.addTask { (site.origin, await Self.launchIcon(origin: site.origin, home: site.home, fetcher: fetcher, allowed: allowed)) }
                    return true
                }
                for _ in 0..<Self.launchIconFetches where !add() { break }
                while let done = await group.next() {
                    let (origin, image) = done
                    if let image, let self, allowed(), icons.image(for: URL(string: origin)) == nil {
                        icons.store(image, origin: origin, persistent: true)
                        for window in self.windows where window.profileID == id { window.sidebar.favoriteIconArrived(origin: origin) }
                    }
                    _ = add()
                }
            }
        }
        iconFetchPasses[id] = pass
        return pass
    }

    private nonisolated static func launchIcon(origin: String, home: URL, fetcher: SiteIconFetcher,
                                               allowed: @escaping @Sendable @MainActor () -> Bool) async -> CGImage? {
        var candidates: [URL] = []
        // A cookie-free request for a signed-in page often ends on a sign-in host; that page's icons are
        // not the row's, so only a page that stayed on the row's origin names them.
        if let page = await fetcher.fetchPrefix(home, limit: FavoriteIcons.headByteLimit, mayRequest: allowed),
           FavoriteIcons.origin(page.url) == origin {
            candidates = FavoriteIcons.declaredIcons(inHTML: String(decoding: page.data, as: UTF8.self), base: page.url)
        }
        if let fallback = URL(string: origin + "/favicon.ico"), !candidates.contains(fallback) { candidates.append(fallback) }
        for url in candidates {
            if let data = await fetcher.fetch(url, limit: FavoriteIcons.byteLimit, mayRequest: allowed),
               let image = FavoriteIcons.thumbnail(data) { return image }
        }
        return nil
    }

    private func hasPendingDeletion(_ id: ProfileID) -> Bool {
        state.profiles[id] == nil && store.pendingProfileRemovals.contains(id)
    }

    /// A delayed write from the outgoing session can recreate its cookie jar after store
    /// deletion. Clear that session, not a newly opened one. At launch only the persisted
    /// session is available; don't create a store if the earlier removal already removed it.
    private static func clearRetiringCookies(_ id: ProfileID, store: WKWebsiteDataStore?) async {
        let retiring: WKWebsiteDataStore
        if let store {
            retiring = store
        } else {
            guard await WKWebsiteDataStore.allDataStoreIdentifiers.contains(id.rawValue) else { return }
            retiring = WKWebsiteDataStore(forIdentifier: id.rawValue)
        }
        await retiring.removeData(ofTypes: [WKWebsiteDataTypeCookies], modifiedSince: .distantPast)
    }

    /// The extension storage, website data store and folder Loon kept for a deleted profile.
    func removeStoredData(ofDeletedProfile id: ProfileID) async throws {
        guard hasPendingDeletion(id) else { throw CoreError.invalidOperation("This profile has no pending deletion.") }
        try await ExtensionHost.removePersistentStorage(profileID: id.rawValue)
        try await BrowserProfile.removeStorage(identifier: id.rawValue)
        try ChromiumEngine.removeCacheFolder(of: id)
        // Removed only through real folders, as easel pictures are: never through a linked Profiles folder or a
        // linked profile folder, whose target is not Loon's.
        let directory = profileDirectory(id)
        if EaselStorage.isRealDirectory(directory.deletingLastPathComponent()), EaselStorage.isRealDirectory(directory) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    /// Waits for the removals running now, for receipts and tests.
    func waitForProfileRemovals() async {
        // Each attempt may schedule the next under the same profile; wait until none is left.
        while let (id, task) = profileRemovals.first {
            await task.value
            if profileRemovals[id] == task { profileRemovals[id] = nil }
        }
    }

    // MARK: Live pages

    /// The live page for a node, created (unloaded, without a web view yet) on first use with
    /// the node's URL and any saved session state. `host` shows it.
    func liveTab(for id: NodeID, host: TabHost) -> BrowserTab? {
        if let tab = liveTabs[id] { return tab }
        guard let node = state.nodes[id], node.kind.isPage, let profileID = state.profileID(ofNode: id) else {
            return nil
        }
        let saved = (try? store.sessionState(for: id)) ?? nil
        let requested = requestedURLs.removeValue(forKey: id)
        let tab = BrowserTab(nodeID: id, context: requireContext(for: profileID), url: requested ?? node.url,
                             title: node.title, sessionState: saved)
        // A kept tab reset to its home page (`resetToHomePage`) keeps the history of the page it was left on.
        tab.loadsPendingOverRestoredHistory = requested == nil && saved != nil && node.kind == .tab && node.isKept
            && node.homeURL != nil && node.url == node.homeURL
        if node.kind == .webApp { tab.appName = node.displayTitle }
        tab.typedTarget = typedLoads.removeValue(forKey: id)
        tab.host = host
        liveTabs[id] = tab
        pageSleep.pageCreated(id)
        return tab
    }

    /// Moves `old`'s live page, web view and all, to the new node `new`, without a reload; `old` keeps its row
    /// with no live page.
    func moveLiveTab(from old: NodeID, to new: NodeID) {
        guard let tab = liveTabs.removeValue(forKey: old), liveTabs[new] == nil else { return }
        pageSleep.pageReleased(old)
        pendingSessionSaves.remove(old)
        tab.nodeID = new
        liveTabs[new] = tab
        pageSleep.pageCreated(new)
        scheduleSessionSaveIfIdle(of: tab)
    }

    /// Gives `old`'s saved history to `new` and leaves `old` with none.
    func moveSessionState(from old: NodeID, to new: NodeID) {
        let saved = (try? store.sessionState(for: old)) ?? nil
        try? store.setSessionState(saved, for: new)
        try? store.setSessionState(nil, for: old)
    }

    /// Adds a page the opener's engine creates (a popup) for a new node. The engine loads the popup
    /// itself, so `requestedURL`, the address it was asked to open, only starts the view at that
    /// site's remembered zoom before its first layout; the commit still has the last word.
    func adoptPopup(nodeID: NodeID, source: BrowserTab.PopupSource, requestedURL: URL?,
                    host: TabHost) -> BrowserTab? {
        guard let profileID = state.profileID(ofNode: nodeID) else { return nil }
        let tab = BrowserTab(nodeID: nodeID, context: requireContext(for: profileID), popup: source)
        tab.host = host
        liveTabs[nodeID] = tab
        pageSleep.pageCreated(nodeID)
        tab.ensurePage(initialZoomFor: requestedURL)
        return tab
    }

    /// Makes a Peek's live page the page of a new temporary tab at `location`, keeping its web view, so nothing
    /// reloads. False, with nothing changed, when the library refuses the tab.
    func adoptPeekPage(_ tab: BrowserTab, at location: Location, in window: BrowserWindowController) -> Bool {
        guard liveTabs[tab.nodeID] == nil, state.nodes[tab.nodeID] == nil, !tab.isClosed else { return false }
        // Live before the node exists, so no redraw the command causes makes a second page for it.
        liveTabs[tab.nodeID] = tab
        let url = tab.url ?? URL(string: "about:blank")!
        guard perform([.openTab(id: tab.nodeID, url: url, title: tab.title, at: location)], in: window) != nil else {
            liveTabs[tab.nodeID] = nil
            return false
        }
        pageSleep.pageCreated(tab.nodeID)
        scheduleSessionSaveIfIdle(of: tab)
        return true
    }

    /// Remembers the exact URL a node about to be created was asked to open.
    func noteRequestedURL(_ url: URL, for id: NodeID) {
        if url.hasUserInfo { requestedURLs[id] = url }
    }

    /// A tab or web app whose first navigation became a download never showed a page. A kept row
    /// stays where it is but forgets the address and any saved page state (a web app keeps its
    /// name, profile and home too); a temporary tab closes without an archive entry. Either way
    /// the download is not replayed by the next launch or reopen. `window` is the browser window
    /// showing the page, nil for a web app in its own window, which stays open.
    func settleDownloadOnlyTab(_ tab: BrowserTab, in window: BrowserWindowController?) {
        guard liveTabs[tab.nodeID] === tab, let node = state.nodes[tab.nodeID], node.kind != .folder else { return }
        let blank = URL(string: "about:blank")!
        if !BrowserTab.isBlankURL(node.url) {
            perform([.updatePage(node.id, url: blank, title: node.title)], in: window, refresh: false)
        }
        pendingSessionSaves.remove(node.id)
        try? store.setSessionState(nil, for: node.id)
        if node.kind == .tab, !node.isKept, let window { window.closeNode(node.id) }
        else { refreshWindows() }
    }

    /// The `.record` effect: a committed page's URL and title, written on its node, so the sidebar and
    /// the next launch show where it really is.
    func record(_ tab: BrowserTab, url: URL, title: String) {
        guard let node = state.nodes[tab.nodeID], liveTabs[tab.nodeID] === tab, !BrowserTab.isBlankURL(url) else { return }
        // A commit reports "" before the page's title arrives (W13); keep the node's title for its own URL.
        let title = title.isEmpty && node.url == url ? node.title : title
        guard node.url != url || node.title != title else { return }
        perform([.updatePage(tab.nodeID, url: url, title: title)], in: nil, refresh: false)
    }

    /// On any change of a settled, committed page, saves its history soon.
    func scheduleSessionSaveIfIdle(of tab: BrowserTab) {
        guard state.nodes[tab.nodeID] != nil, liveTabs[tab.nodeID] === tab, !BrowserTab.isBlankURL(tab.url),
              !tab.isCrashed, tab.committedNavigationCount > 0, !tab.isLoading else { return }
        scheduleSessionSave(tab.nodeID)
    }

    func scheduleSessionSave(_ id: NodeID) {
        pendingSessionSaves.insert(id)
        guard sessionSaveTimer == nil else { return }
        sessionSaveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.sessionSaveTimer = nil
                self.flushSessionSaves()
            }
        }
    }

    func flushSessionSaves() {
        let ids = pendingSessionSaves
        pendingSessionSaves.removeAll()
        for id in ids { saveSessionNow(id) }
    }

    /// Saves a live page's back/forward state on its node. Best effort: a failure only means
    /// the next launch reloads the current URL without history.
    func saveSessionNow(_ id: NodeID) {
        guard let tab = liveTabs[id], state.nodes[id] != nil else { return }
        // History with userinfo is never saved, and so is not left over from before it appeared.
        FlowTrace.interval("SessionSave") { try? store.setSessionState(tab.sessionStateData, for: id) }
    }

    // MARK: Page zoom

    /// The zoom `tab` would have after `steps` zoom steps, or at actual size when `steps` is 0;
    /// nil when it shows no page or is already there.
    func zoom(of tab: BrowserTab?, steps: Int) -> Double? {
        guard let current = tab?.pageZoom else { return nil }
        let target = steps == 0 ? 1 : PageZoom.zoom(current, steps: steps)
        return target == current ? nil : target
    }

    /// Zooms a page in or out by `steps`, or back to actual size when `steps` is 0. For a web page
    /// the zoom is remembered for its site in the page's profile and applied at once to every
    /// other open page of that site in the profile, in browser and web app windows alike; actual
    /// size forgets it. Changing the zoom never reloads a page.
    func zoom(_ tab: BrowserTab?, steps: Int) {
        guard let tab, let zoom = zoom(of: tab, steps: steps) else { return }
        // A committed page remembers it for its site at once (T20); one still loading its first page keeps
        // it for its first commit, which remembers it then (T21, D15).
        tab.setZoom(zoom)
    }

    /// The `.rememberZoom` effect: stores a site's zoom in the page's profile and applies it to that
    /// site's other pages there, in browser and web app windows alike.
    func rememberZoom(_ zoom: Double?, forSite site: String, from tab: BrowserTab) {
        let profile = tab.context.profile.id
        do {
            try store.setPageZoom(zoom, forSite: site, in: profile)
        } catch {
            report(error, in: nil)
        }
        for other in liveTabs.values where other !== tab && other.context.profile.id == profile
            && PageZoom.site(of: other.committedURL) == site {
            other.followSiteZoom(zoom)
        }
    }

    // MARK: Ad and tracker blocking

    /// View > Block Ads and Trackers: turns the blocker on or off for every profile, from each page's next load on.
    func setBlocksAdsAndTrackers(_ blocks: Bool) {
        // The switch is app-wide, and a private window's own library forgets it.
        if let privateParent { return privateParent.setBlocksAdsAndTrackers(blocks) }
        do {
            try store.setBlocksAdsAndTrackers(blocks)
        } catch {
            report(error, in: nil)
            return
        }
        contentBlocking.setEnabled(blocks)
    }

    /// Whether View > Block Ads and Trackers is on; a private window reads its opening library's switch.
    var blocksAdsAndTrackers: Bool { (privateParent?.store ?? store).blocksAdsAndTrackers }

    /// The site whose ads `tab` could allow: its committed web page's; nil for anything else, and for a Chromium
    /// page, which the blocker does not reach.
    func adSite(of tab: BrowserTab?) -> String? {
        guard tab?.engine == .webkit else { return nil }
        return PageZoom.site(of: tab?.committedURL)
    }

    /// Allow Ads on This Site: remembers the choice for the page's site in its profile, applies it to that site's
    /// pages there, and reloads this page so it shows the change. A private window remembers it in its in-memory
    /// library, so it lasts until the window closes.
    func setAdsAllowed(_ allowed: Bool, on tab: BrowserTab) {
        guard let site = adSite(of: tab) else { return }
        let profile = tab.context.profile.id
        do {
            try store.setAdsAllowed(allowed, onSite: site, in: profile)
        } catch {
            report(error, in: nil)
            return
        }
        contentBlocking.siteChanged(site, in: profile)
        tab.reload()
    }

    /// The View menu item's state and title, shared by browser and web app windows.
    func validateBlockingItem(_ item: NSMenuItem) -> Bool {
        item.state = blocksAdsAndTrackers ? .on : .off
        switch contentBlocking.status {
        case .ready:
            item.title = "Block Ads and Trackers"
            return true
        case .preparing:
            // Pages opened now load without it.
            item.title = "Block Ads and Trackers (Preparing List…)"
            return true
        case .failed:
            item.title = "Block Ads and Trackers (List Could Not Load)"
            return false
        case .unavailable:
            item.title = "Block Ads and Trackers (Not in This Build)"
            return false
        }
    }

    /// The address field's Allow Ads on This Site item for `tab`.
    func validateAllowAdsItem(_ item: NSMenuItem, for tab: BrowserTab?) -> Bool {
        guard let site = adSite(of: tab), let tab else {
            item.state = .off
            return false
        }
        item.state = store.adsAllowed(onSite: site, in: tab.context.profile.id) ? .on : .off
        return blocksAdsAndTrackers && contentBlocking.status != .unavailable
    }

    // MARK: Sidebar glass

    /// Neutral or Tinted Glass, for every space in every window.
    var sidebarGlass: SidebarGlass { store.sidebarGlass }

    /// Draws every space's sidebar with `glass` from now on, in every window. Choosing Tinted Glass in a library
    /// with no shared tint saves the look the editor shows with it, so every space draws one look from then on.
    func setSidebarGlass(_ glass: SidebarGlass, in window: BrowserWindowController?) {
        do {
            try store.setSidebarGlass(glass, tint: glass == .tinted && store.sidebarTint == nil ? sidebarTint : nil)
        } catch {
            report(error, in: window)
            return
        }
        refreshWindows()
    }

    /// The look the sidebar look editor shows for Tinted Glass: the library's shared tint, or, in a library where
    /// none was chosen yet, the selected space's own (`SpaceSettings.shownTint(under:shared:)`).
    var sidebarTint: RGBAColor {
        store.sidebarTint ?? (state.spaces[state.selectedSpaceID]?.settings ?? SpaceSettings()).shownTint(under: .tinted)
    }

    /// The tint a space's chrome is drawn with under the current glass and shared tint.
    func shownTint(for settings: SpaceSettings) -> RGBAColor {
        settings.shownTint(under: sidebarGlass, shared: store.sidebarTint)
    }

    /// Saves one tint for every space, `hue` (degrees) and `strength` replacing the current look's, leaving out
    /// whichever is nil, and recolors every window in place. Returns false, the look unchanged, when it could not
    /// be saved.
    @discardableResult
    func setSidebarTint(hue: Double? = nil, strength: Double? = nil, in window: BrowserWindowController?) -> Bool {
        let shared = sidebarTint
        let strength = strength.map { min(max($0, SpaceSettings.tintStrengthRange.lowerBound),
                                          SpaceSettings.tintStrengthRange.upperBound) }
        let color = hue.map { RGBAColor(sidebarHue: $0) } ?? shared
        return setSidebarTint(RGBAColor(red: color.red, green: color.green, blue: color.blue, alpha: strength ?? shared.alpha),
                              in: window)
    }

    /// Saves `tint` as the one tint for every space and recolors every window in place. Returns false, the look
    /// unchanged, when it could not be saved.
    @discardableResult
    func setSidebarTint(_ tint: RGBAColor, in window: BrowserWindowController?) -> Bool {
        guard tint != store.sidebarTint else { return true }
        do {
            try store.setSidebarTint(tint)
        } catch {
            report(error, in: window)
            return false
        }
        for window in windows { window.applyTheme() }
        for window in appWindows.values { window.applyTint() }
        for window in littleWindows.values { window.applyTint() }
        return true
    }

    // MARK: Site memory

    /// Remembers that a page of `url`'s site committed in `profile`, for site completion; `typed` when its
    /// navigation was issued for an address a person typed or completed.
    func rememberVisit(to url: URL, typed: Bool, in profile: ProfileID) {
        // The memory only makes typing quicker; a library that cannot take the write (read-only, full) must
        // not interrupt browsing, and the next visit tries again.
        try? store.recordSiteVisit(to: url, typed: typed, in: profile)
    }

    /// Notes that the node about to be created at `url` opens an address a person typed or completed.
    func noteTypedLoad(_ url: URL, for id: NodeID) {
        typedLoads[id] = url
    }

    /// Drops what `noteTypedLoad` staged for a node whose creation was refused.
    func discardTypedLoad(for id: NodeID) {
        typedLoads[id] = nil
    }

    /// History › Clear Site Suggestions: forgets the sites `profile` visited. False when the library refused
    /// the change, which `window` then shows.
    @discardableResult
    func clearSiteSuggestions(in profile: ProfileID, from window: BrowserWindowController?) -> Bool {
        do {
            try store.clearSiteVisits(in: profile)
            // A completion already on screen in any window of the profile goes too, back to what was typed.
            for other in windows where other.profileID == profile { other.revalidateSiteCompletions() }
            return true
        } catch {
            report(error, in: window)
            return false
        }
    }

    // MARK: Windows

    /// Gives a browser window the frame name every browser window saves under, as the first window to claim it.
    func nameFrame(of window: NSWindow, as name: String = StorageNames.browserWindowFrame,
                   replacing legacy: [String] = StorageNames.Legacy.all.map(\.browserWindowFrame)) {
        if windows.contains(where: { $0.heldFrameAutosaveName == name }) {
            // A window whose empty split pane waits set the name aside and gets it back when the pane goes; this one
            // opens where a second window would while the name is in use, without taking it.
            _ = window.setFrameUsingName(name)
        } else {
            window.setFrameAutosaveName(name, replacing: legacy)
        }
    }

    @discardableResult
    /// - Parameter stagedRestore: for launches: the window shows its restored panes first and their pages are
    ///   created on the following turns of the main queue (`createStagedPages()`). Others create them at once.
    public func openWindow(space: SpaceID? = nil, urls: [URL] = [], stagedRestore: Bool = false) -> BrowserWindowController {
        let windowOpen = FlowTrace.begin("WindowOpen")
        defer { FlowTrace.end(windowOpen) }
        let spaceID = space.flatMap { state.spaces[$0] == nil ? nil : $0 } ?? state.selectedSpaceID
        let controller = BrowserWindowController(application: self, spaceID: spaceID)
        windows.append(controller)
        for (index, url) in urls.enumerated() {
            controller.newTab(url: url, activate: index == 0, index: index)
        }
        let staged = stagedRestore && urls.isEmpty
        if urls.isEmpty { controller.restoreSelection(staged: staged) }
        ArcImportController.offerIfNeeded(in: controller)
        if !isHidden {
            // A private window remembers no frame; it opens offset from the window in front.
            if isPrivate {
                controller.window?.isRestorable = false
                if let front = NSApp.mainWindow { controller.window?.setFrameTopLeftPoint(
                    front.cascadeTopLeft(from: NSPoint(x: front.frame.minX, y: front.frame.maxY))) }
            } else {
                controller.window.map { nameFrame(of: $0) }
            }
            controller.showWindow(nil)
        }
        if staged {
            FlowTrace.event("WindowShown")
            controller.createStagedPages()
        }
        return controller
    }

    func windowDidClose(_ controller: BrowserWindowController) {
        windows.removeAll { $0 === controller }
        screenDidChange()
        if isPrivate, windows.isEmpty { privateParent?.privateBrowserDidClose(self) }
    }

    /// A drag of sidebar rows or tiles ended: no window keeps a hint about where it could go (D13).
    func sidebarDragDidEnd() {
        for window in windows { window.sidebar.dragEnded() }
    }

    /// Redraws every window from the store, after a command.
    func refreshWindows() {
        for window in windows { window.syncWithState() }
        for window in appWindows.values { window.syncWithState() }
        for window in littleWindows.values { window.syncWithState() }
        // Extensions see kept tabs and favorites as pinned.
        for (id, tab) in liveTabs {
            guard let node = state.nodes[id] else { continue }
            tab.extensionTab?.shellDidChange(pinned: node.isKept)
        }
    }

    var frontWindow: BrowserWindowController? {
        windows.first { $0.window?.isKeyWindow == true } ?? windows.last
    }

    /// A window showing `profile`, preferring the front one; nil when none does.
    func window(showing profile: ProfileID) -> BrowserWindowController? {
        if let front = frontWindow, front.profileID == profile { return front }
        return windows.last { $0.profileID == profile }
    }

    // MARK: Web apps

    /// Opens a web app in its own window, or brings its window forward.
    @discardableResult
    func openAppWindow(_ id: NodeID) -> WebAppWindowController? {
        guard let node = state.nodes[id], node.kind == .webApp else { return nil }
        if let existing = appWindows[id] {
            existing.showTab()
            if !isHidden { existing.showWindow(nil) }
            return existing
        }
        let controller = WebAppWindowController(application: self, nodeID: id)
        appWindows[id] = controller
        screenDidChange()
        controller.showTab()
        perform([.activate(id)], in: nil, refresh: false)
        if !isHidden { controller.showWindow(nil) }
        return controller
    }

    func appWindowDidClose(_ controller: WebAppWindowController) {
        guard appWindows[controller.nodeID] === controller else { return }
        appWindows[controller.nodeID] = nil
        screenDidChange()
    }

    // MARK: Little windows

    /// Loon > Links > Open Links from Other Apps in a Little Window. On unless the person turned it off.
    public var opensLinksInLittleWindow: Bool { store.isOn(.linksFromOtherAppsInLittleWindow) }

    func setOpensLinksInLittleWindow(_ on: Bool) {
        do {
            try store.set(.linksFromOtherAppsInLittleWindow, on: on)
        } catch {
            report(error, in: nil)
        }
    }

    /// Links another app handed over: each in a little window when the Links setting says so, else as new tabs in
    /// the front browser window's space, or in a new window when there is none.
    public func openFromOtherApp(_ urls: [URL]) {
        let web = urls.filter(AddressInput.isWebAddress)
        guard !web.isEmpty else { return }
        if opensLinksInLittleWindow {
            for url in web { openLittleWindow(url: url) }
        } else if let window = frontWindow {
            for url in web { window.newTab(url: url) }
        } else {
            openWindow(urls: web)
        }
    }

    /// Opens `url` in a little window, as a new temporary tab at the top of the Tabs of the most recently used
    /// space; nil opens a blank one with the address field focused (⌥⌘N). A link whose little window is still open
    /// brings that window forward instead. No browser window's selection changes.
    @discardableResult
    public func openLittleWindow(url: URL?) -> LittleWindowController? {
        if let url, let existing = littleWindows.values.first(where: { $0.openedURL == url }) {
            if !isHidden { existing.showWindow(nil) }
            return existing
        }
        let id = NodeID()
        let target = url ?? URL(string: "about:blank")!
        noteRequestedURL(target, for: id)
        guard perform([.openTab(id: id, url: target, title: "", at: Location(.temporary(state.selectedSpaceID), index: 0))],
                      in: nil) != nil else { return nil }
        let controller = LittleWindowController(application: self, nodeID: id, openedURL: url)
        littleWindows[id] = controller
        controller.showTab()
        screenDidChange()
        if !isHidden { controller.showWindow(nil) }
        if url == nil { controller.focusAddressField() }
        return controller
    }

    /// Shows a temporary tab that already exists in a new little window (Reopen Closed Tab there).
    @discardableResult
    func openLittleWindow(showing id: NodeID) -> LittleWindowController? {
        guard state.nodes[id]?.kind == .tab else { return nil }
        if let existing = littleWindows[id] {
            if !isHidden { existing.showWindow(nil) }
            return existing
        }
        let controller = LittleWindowController(application: self, nodeID: id, openedURL: nil)
        littleWindows[id] = controller
        controller.showTab()
        screenDidChange()
        if !isHidden { controller.showWindow(nil) }
        return controller
    }

    /// ⇧⌘T in a little window: the profile's newest archived tab, back where it was, in a little window.
    func reopenClosedTabInLittleWindow(profile: ProfileID) {
        guard let entry = state.archiveEntries(in: profile).first,
              perform([.restoreArchived(entry.id)], in: nil) != nil else { return }
        openLittleWindow(showing: entry.id)
    }

    func littleWindowDidClose(_ controller: LittleWindowController) {
        guard littleWindows[controller.nodeID] === controller else { return }
        littleWindows[controller.nodeID] = nil
        screenDidChange()
    }

    // MARK: Lifecycle

    /// Saves every live page's session state and releases windows and views.
    public func shutDown() {
        // Quitting discards every private window first, while the hosts their pages borrow are still loaded.
        // Removed first: each one's closing window reports back through privateBrowserDidClose, which then has nothing
        // left to shut down twice.
        let browsers = privateBrowsers
        privateBrowsers.removeAll()
        browsers.forEach { $0.shutDown() }
        ExtensionsSettingsController.forget(self)
        historyWindow?.shutDown()
        historyWindow = nil
        if !isPrivate { for id in liveTabs.keys { saveSessionNow(id) } }
        closeAll()
        // A private window's host is its opening profile's, which only that profile unloads.
        for context in contexts.values where !context.profile.isPrivate { context.profile.extensions?.unloadAll() }
        for task in extensionRestores.values { task.cancel() }
        // Unfinished removals keep their records in the library for the next launch.
        for task in profileRemovals.values { task.cancel() }
        profileRemovals.removeAll()
        sendProfile(.shutdown)
        // Release each profile's data store and extension controller.
        extensionRestores.removeAll()
        extensionCoordinators.removeAll()
        contexts.removeAll()
        archiveTimer?.invalidate()
        sessionSaveTimer?.invalidate()
        pageSleep.stop()
        mediaWatch.stop()
        stopWatchingScreenshots()
        store.close()
    }

    /// Lists the screenshots macOS saves from now on in the File Library: those saved in `folder`, or with nil, in the
    /// folder macOS's Screenshot setting names (the Desktop unless changed), looked up again whenever Loon comes to
    /// the front so that a change of the setting is followed. A normal launch follows the setting; a hidden run
    /// watches only a folder it is given, so it never reads the person's own folders.
    func watchScreenshots(in folder: URL?) {
        stopWatchingScreenshots()
        let watcher = ScreenshotWatcher { [weak self] event in self?.screenshotFound(event) }
        screenshotWatcher = watcher
        watcher.watch(folder ?? ScreenshotLocation.folder())
        guard folder == nil else { return }
        screenshotSettingObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak watcher] _ in
            watcher?.watch(ScreenshotLocation.folder())
        }
    }

    func stopWatchingScreenshots() {
        screenshotWatcher?.stop()
        screenshotWatcher = nil
        if let observer = screenshotSettingObserver { NotificationCenter.default.removeObserver(observer) }
        screenshotSettingObserver = nil
    }

    private func screenshotFound(_ event: ScreenshotWatcher.Event) {
        switch event {
        case .taken(let file, let date):
            let screenshot = Screenshot(file: file, takenAt: date)
            screenshots.append(screenshot)
            for window in windows { window.fileJoinedLibrary(screenshot.id, choosing: false) }
        case .moved(let old, let new):
            guard let index = screenshots.firstIndex(where: { $0.file == old }) else { return }
            screenshots[index].file = new
            for window in windows {
                window.recentFiles?.reload()
                window.shelf?.reload()
            }
        }
    }

    /// Closes every window and releases every web view. Rows stay in the library.
    public func closeAll() {
        for window in appWindows.values { window.window?.close() }
        appWindows.removeAll()
        for window in littleWindows.values { window.window?.close() }
        littleWindows.removeAll()
        for window in windows { window.window?.close() }
        windows.removeAll()
        for id in Array(liveTabs.keys) { unload(id) }
    }
}

/// What a window that shows live pages does when one of them goes away.
@MainActor
protocol TabPresenting: AnyObject {
    func liveTabWillClose(_ tab: BrowserTab)
}

/// A question the person must answer before Loon discards kept work or moves pages into
/// another profile.
public struct Confirmation: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case discardKeptItems, crossProfileMove, deleteProfile, uninstallExtension, discardNoteText }
    public var kind: Kind
    public var title: String
    public var message: String
    public var confirmTitle: String
    public var isDestructive: Bool

    static func discard(_ summary: DiscardSummary, subject: String) -> Confirmation {
        var parts: [String] = []
        func count(_ n: Int, _ one: String, _ many: String) { if n > 0 { parts.append("\(n) \(n == 1 ? one : many)") } }
        count(summary.keptTabs, "kept tab", "kept tabs")
        count(summary.webApps, "web app", "web apps")
        count(summary.folders, "folder", "folders")
        count(summary.easels, "easel", "easels")
        let what = subject.isEmpty ? "This" : "“\(subject)”"
        return Confirmation(
            kind: .discardKeptItems,
            title: subject.isEmpty ? "Delete kept items?" : "Delete “\(subject)”?",
            message: "\(what) holds \(ListFormatter.localizedString(byJoining: parts)). They will be deleted and can’t be restored. Open temporary tabs go to the archive.",
            confirmTitle: "Delete", isDestructive: true)
    }

    static let unsavedNoteText = Confirmation(
        kind: .discardNoteText, title: "Close without the note’s new text?",
        message: "Loon couldn’t save the text last typed into a note on this easel. Closing now loses it; keep the window open and Loon tries again when you type or close.",
        confirmTitle: "Close Without Saving", isDestructive: true)

    static func crossProfile(_ notice: CrossProfileNotice, state: BrowserState) -> Confirmation {
        let target = state.profiles[notice.targetProfileID]?.name ?? "the other profile"
        let sources = notice.sourceProfileIDs.compactMap { state.profiles[$0]?.name }
        let source = sources.isEmpty ? "this profile" : ListFormatter.localizedString(byJoining: sources.map { "“\($0)”" })
        let count = notice.affectedNodeIDs.count
        let pages = count == 1 ? "1 page" : "\(count) pages"
        return Confirmation(
            kind: .crossProfileMove,
            title: "Move to the “\(target)” profile?",
            message: "\(pages) will reload using “\(target)” sign-ins and site data. Sign-ins, history and form data from \(source) are not carried over.",
            confirmTitle: "Move and Reload", isDestructive: false)
    }
}

/// Said when a deleted profile's data could not all be removed during this session.
struct ProfileDataRemovalPending: LocalizedError {
    var reason: String
    var errorDescription: String? {
        "Some data of a deleted profile couldn’t be removed yet (\(reason)). Loon will try again the next time it opens."
    }
}

/// App delegate for an interactive launch.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let options: LaunchOptions
    var browser: BrowserApplication?
    private(set) var errorWindow: NSWindow?
    /// Tests turn this off to build the error window without ordering it on screen.
    var ordersErrorWindowFront = true

    init(options: LaunchOptions) {
        self.options = options
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        openLibrary()
        NSApp.activate()
    }

    func openLibrary() {
        do {
            let browser = try BrowserApplication(dataDirectory: options.dataDirectory,
                                                 earlierLibraries: options.earlierLibraries,
                                                 downloadsDirectory: options.downloadsDirectory,
                                                 addressInput: AddressInput(searchTemplate: options.searchTemplate),
                                                 hidden: false, arcDirectory: options.arcDirectory)
            self.browser = browser
            browser.openWindow(urls: options.startURLs, stagedRestore: true)
            browser.startDefaultBrowserOffer()
            browser.startFetchingMissingIcons()
            browser.watchScreenshots(in: nil)
            browser.startDailyBackups()
            errorWindow?.close()
            errorWindow = nil
        } catch {
            showLibraryError(error)
        }
    }

    /// The library could not be opened. Say why and offer a retry; never delete or replace it.
    private func showLibraryError(_ error: Error) {
        let view = LibraryErrorView(message: BrowserApplication.describe(error, context: .open),
                                    location: options.dataDirectory.path(percentEncoded: false))
        view.onRetry = { [weak self] in self?.openLibrary() }
        view.onShowInFinder = { [options] in
            NSWorkspace.shared.activateFileViewerSelecting([options.dataDirectory.appending(path: StorageNames.database)])
        }
        let window = errorWindow ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 300),
                                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Loon"
        window.isReleasedWhenClosed = false
        window.contentView = view
        if ordersErrorWindowFront {
            window.center()
            window.makeKeyAndOrderFront(nil)
        }
        errorWindow = window
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Typed note text that could not be saved is lost only when the person says so for every window; a
        // Cancel in any window keeps every window's text, so nothing is dropped until the quit is certain.
        let easels = browser?.windows.compactMap(\.easel) ?? []
        guard easels.allSatisfy({ $0.saveTextOrAskToDiscard() }) else { return .terminateCancel }
        easels.forEach { $0.discardUnsavedText() }
        return .terminateNow
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { browser?.openWindow() }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let browser else { return }
        browser.openFromOtherApp(urls)
        // Loon claims HTML documents so macOS lists it as a browser, and macOS can then hand it a file it cannot show.
        if let refused = urls.first(where: { !AddressInput.isWebAddress($0) }) {
            let name = refused.isFileURL ? refused.lastPathComponent : refused.absoluteString
            browser.frontWindow?.sidebar.showNotice("Loon opens web addresses only, so it didn’t open “\(name)”.", style: .refusal)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        browser?.shutDown()
        ChromiumEngine.shutDown()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func newWindow(_ sender: Any?) { browser?.openWindow(space: browser?.frontWindow?.spaceID) }
    /// ⌥⌘N, from any Loon window: an empty little window, its address field ready for typing.
    @objc func newLittleWindow(_ sender: Any?) { browser?.openLittleWindow(url: nil) }

    @objc func toggleLittleWindowLinks(_ sender: Any?) {
        guard let browser else { return }
        browser.setOpensLinksInLittleWindow(!browser.opensLinksInLittleWindow)
    }
    /// ⇧⌘N from no window, or from a window that is not a browser's; a browser window answers it itself.
    @objc func newPrivateWindow(_ sender: Any?) { browser?.openPrivateWindow() }
    @objc func showReleaseNotes(_ sender: Any?) { browser?.presentNews(in: browser?.frontWindow?.window) }

    @objc func showExtensionsSettings(_ sender: Any?) {
        guard let browser else { return }
        ExtensionsSettingsController.show(for: browser, profile: browser.frontWindow?.profileID)
    }

    /// Loon > Make Loon the Default Browser…: macOS asks the person to confirm.
    @objc func makeDefaultBrowser(_ sender: Any?) { browser?.makeDefaultBrowser(from: browser?.frontWindow) }
}

extension AppDelegate: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleLittleWindowLinks(_:)):
            menuItem.state = browser?.opensLinksInLittleWindow == true ? .on : .off
            return browser != nil
        case #selector(newLittleWindow(_:)): return browser != nil
        case #selector(makeDefaultBrowser(_:)):
            guard let browser else { return false }
            let isDefault = browser.defaultBrowser.isDefault
            menuItem.title = isDefault ? "Loon Is the Default Browser" : "Make Loon the Default Browser…"
            return !isDefault && browser.canAskForDefaultBrowser
        default: return true
        }
    }
}

/// Shown instead of a browser window when the library cannot be opened.
@MainActor
final class LibraryErrorView: NSView {
    var onRetry: (() -> Void)?
    var onShowInFinder: (() -> Void)?
    let messageLabel = NSTextField(wrappingLabelWithString: "")

    init(message: String, location: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 520, height: 300))
        let icon = NSImageView(image: Theme.symbol("externaldrive.badge.exclamationmark", "Library problem",
                                                   pointSize: 36, weight: .light) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        let title = NSTextField(labelWithString: "Loon can’t open your library")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        messageLabel.stringValue = "\(message)\n\nYour spaces and tabs are stored in \(location). Loon has not repaired, changed or removed them."
        messageLabel.alignment = .center
        messageLabel.preferredMaxLayoutWidth = 440
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.isSelectable = true
        let retry = NSButton(title: "Try Again", target: self, action: #selector(retry))
        retry.keyEquivalent = "\r"
        let finder = NSButton(title: "Show in Finder", target: self, action: #selector(showInFinder))
        let quit = NSButton(title: "Quit", target: NSApp, action: #selector(NSApplication.terminate(_:)))
        let buttons = NSStackView(views: [quit, finder, retry])
        let stack = NSStackView(views: [icon, title, messageLabel, buttons])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func retry() { onRetry?() }
    @objc private func showInFinder() { onShowInFinder?() }
}

/// Entry point used by the `Loon` executable.
@MainActor
public enum LoonMain {
    public static func run(arguments: [String]) -> Never {
        let options: LaunchOptions
        do {
            options = try LaunchOptions.parse(arguments)
        } catch {
            FileHandle.standardError.write(Data("Loon: \(error)\n\(LaunchOptions.usage)\n".utf8))
            exit(64)
        }
        if let path = ProcessInfo.processInfo.environment["LOON_FLOW_LOG"], !path.isEmpty {
            FlowTrace.installFileSink(at: URL(filePath: path))
            FlowTrace.startWatchdog()
        }
        FlowTrace.event("Launch.main")
        // Chromium needs the application object to be Loon's own; it is made here, before anything else asks.
        LoonApplication.adoptSharedApplication()
        let app = NSApplication.shared
        if options.backgroundCheckReceipt != nil {
            // Set before the app finishes launching: no Dock icon, no menu bar, never active.
            app.setActivationPolicy(.prohibited)
            let check = BackgroundCheck(options: options)
            app.delegate = check
            app.run()
            exit(check.exitCode)
        }
        // The bundle starts as a UI element (no Dock icon) so a background check is never
        // visible, even for the moment before this code runs. A normal launch opts in here.
        app.setActivationPolicy(.regular)
        let delegate = AppDelegate(options: options)
        app.delegate = delegate
        app.run()
        exit(0)
    }
}
