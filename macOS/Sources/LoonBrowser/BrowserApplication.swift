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
    /// Which links open in a Peek (Settings > General), saved in the library's folder as they change.
    var linkSettings: LinkSettings {
        didSet {
            guard linkSettings != oldValue else { return }
            // A private window's settings are its opening library's: kept there, never saved beside the window.
            if let privateParent { return privateParent.linkSettings = linkSettings }
            privateBrowsers.forEach { $0.linkSettings = linkSettings }
            do { try linkSettings.save(to: dataDirectory) } catch { report(error, in: frontWindow) }
            settingsDidChange()
        }
    }
    /// Arc's own folder, which File > Import from Arc reads; nil for a library that is not the person's own, so
    /// tests and checks never reach Arc's data (`LaunchOptions.arcDirectory`).
    public let arcDirectory: URL?
    /// Where File > Import from Arc asks for Arc's cookie password: the login Keychain, which shows macOS's own
    /// prompt. Nil for a hidden run (tests, background checks), so none ever reaches the person's Keychain; a test
    /// sets its own stand-in.
    var arcSafeStorage: ArcSafeStorage?
    /// Where each profile's password file key is kept: the login Keychain, one item for each profile; for a hidden run
    /// (tests, background checks) keys held in memory only, so none ever reaches the person's Keychain. A private
    /// window's browser uses its opener's.
    var passwordKeys: PasswordKeys
    /// Imports in a hidden run that wanted Arc's cookie password with no stand-in set; the base test fails on any.
    var refusedKeychainReads = 0
    let news: BuildNews
    public let downloads: DownloadCenter
    /// The search address `--search-template` gave, which every profile's typed searches go to instead of the
    /// engine it chose (`addressInput(for:)`); nil without the flag. A private window's browser keeps its opener's.
    public let searchTemplateOverride: String?
    public let promptPolicy: BrowserContext.PromptPolicy
    /// Background checks and hidden UI tests never show, order or focus windows.
    public let isHidden: Bool
    /// Only the offscreen compatibility suite opens the old canvas, to exercise legacy saves and recovery.
    var testsLegacyCanvas = false
    var showsEasels: Bool { isHidden && testsLegacyCanvas }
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
    /// What was closed since Loon was opened, oldest first, for Reopen Closed Tab.
    var sessionCloses: [SessionClose] = []
    private(set) var contexts: [ProfileID: BrowserContext] = [:]
    let iconUpkeep = IconUpkeep()
    private(set) var extensionCoordinators: [ProfileID: ExtensionCoordinator] = [:]
    /// Each Chromium profile's, for the profiles whose runtime exists.
    private(set) var chromiumExtensionCoordinators: [ProfileID: ChromiumExtensionCoordinator] = [:]
    /// Restores each profile's enabled extensions in the background; launch never waits for it.
    private(set) var extensionRestores: [ProfileID: Task<Void, Never>] = [:]
    /// The launch's count of unsettled launches and whether it is in safe mode; nil for runs that open no launch window.
    var launchRecovery: LaunchRecovery?
    /// Typed addresses of nodes about to be created, handed to their live tab (`BrowserTab.typedTarget`).
    private(set) var typedLoads: [NodeID: URL] = [:]
    /// The often visited pages typing suggests, per profile.
    private(set) lazy var oftenPages = OftenPageSuggestions(application: self)
    /// Tabs closed with their video in the small window: undo brings each back paused (`BrowserTab.opensPaused`).
    private var reopensPaused: Set<NodeID> = []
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
    /// Test seam: the folder Capture Page saves in, so a hidden run can save.
    var captureFolderOverride: URL?
    /// Where Copy Link as Markdown and a Boost's Copy Link write; tests give their own so the person's clipboard is
    /// never touched.
    var pasteboard = NSPasteboard.general
    /// Test seam: the folder a Boost's Save as File writes in without asking, since a hidden run shows no save panel.
    var boostSaveFolderOverride: URL?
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
    /// Records the browser windows once a burst of changes to them (a drag, a resize) is over (`windowsDidChange`).
    private var windowsSaveTimer: Timer?
    /// Set once `shutDown` recorded the windows: closing them for the quit is not the person closing them.
    private var isShuttingDown = false
    private var archiveTimer: Timer?
    /// Whether this launch keeps daily copies of the library (`startDailyBackups()`).
    private var keepsDailyBackups = false
    /// The launch's file upkeep, which no window needs in order to show, until it runs (`runLaunchUpkeep`): the
    /// easel picture sweep and each started profile's icon files, whose listing the first prune reads.
    private var launchUpkeep: (() -> Void)?
    var launchUpkeepIsPending: Bool { launchUpkeep != nil }
    /// The last daily copy started and the background task writing it.
    private(set) var dailyBackup: (daily: LibraryBackup.Daily, task: Task<URL?, Error>)?
    let boostPages = NSHashTable<BoostPage>.weakObjects()
    let boostEditors = NSHashTable<BoostEditor>.weakObjects()
    /// The ready-made Boosts shipped in the app's `Boosts` folder (`BoostPreset`); a private window's browser reads
    /// its opener's.
    var boostPresets: [BoostPreset] = []
    /// Shared Boosts waiting for their Add or Cancel.
    var boostPrompts: [BoostAddPrompt] = []
    /// Why the last Share refused its Boost, which a shown run also says in a sheet.
    var shareRefusal: SharedBoost.Problem?
    /// The built-in ad and tracker blocker every profile's pages share.
    let contentBlocking: ContentBlocking
    /// When background pages sleep to free memory.
    private(set) lazy var pageSleep = PageSleep(application: self)
    /// Asks WebKit which pages play media, for sound their script world cannot see.
    private(set) lazy var mediaWatch = MediaWatch(application: self)
    /// The one small window a playing video follows the person in; a private window shares its opener's.
    private(set) lazy var smallVideo: SmallVideoController = privateParent?.smallVideo ?? SmallVideoController(application: self)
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
    /// The app's updater, which a private window's browser shares.
    let updates: AppUpdates
    /// Whether Loon is the Mac's default browser and the request to make it so. Tests replace it with stand-in handlers.
    var defaultBrowser: DefaultBrowser
    /// Whether the sidebar offers to make Loon the default browser (`startDefaultBrowserOffer`).
    var offersDefaultBrowser = false
    /// The request to macOS under way, whose answer the window that asked shows.
    var defaultBrowserRequest: Task<Bool, Error>?
    /// The first-run welcome while it shows (`showWelcome`).
    var welcome: WelcomeWindowController?
    /// Whether the welcome is due or showing: the sidebar's Arc and default browser offers wait for it, since its own
    /// steps make both (`WelcomeWindowController.finish`).
    var welcomeDue = false

    public var state: BrowserState { store.state }

    /// Opens the library in `dataDirectory`, or creates one. Fails, leaving the library's contents as they are,
    /// when the database cannot be opened; the caller shows that error and never deletes data. A missing or empty
    /// library with copies to go back to is such a failure too, unless `startsNewLibrary`.
    /// A library saved under an earlier name, in one of `earlierLibraries`' folders (the default
    /// folder's earlier names) or as an earlier file name in `dataDirectory` (all that nil looks
    /// for), is first moved to the current names; libraries found under more than one name are
    /// refused, not merged. `identifierMove` first moves what the app's earlier bundle identifier names (website
    /// data, preferences), under the library's locks, before this launch makes any WebKit object.
    init(dataDirectory: URL, earlierLibraries: [LibraryRename.Era]? = nil, identifierMove: IdentifierMove? = nil, downloadsDirectory: URL,
         searchTemplateOverride: String? = nil, promptPolicy: BrowserContext.PromptPolicy = .ask,
         hidden: Bool, persistsExtensionStorage: Bool = true,
         releaseNotes: URL? = Bundle.main.url(forResource: "ReleaseNotes", withExtension: "json"),
         contentRules: URL? = Bundle.main.urls(forResourcesWithExtension: "xz", subdirectory: "ContentRules")?.first,
         boostPresets: URL? = Bundle.main.url(forResource: "Boosts", withExtension: nil),
         arcDirectory: URL? = nil, startsNewLibrary: Bool = false) throws {
        Self.registerPageTypingDefaults()
        let (openedStore, isNewLibrary) = try FlowTrace.interval("LibraryOpen") { () throws -> (LoonStore, Bool) in
            if let identifierMove, !identifierMove.waitForEarlierApp() { throw CoreError.earlierAppRunning(identifierMove.earlier) }
            try LibraryRename.run(directory: dataDirectory, database: StorageNames.database,
                                  earlier: earlierLibraries ?? StorageNames.Legacy.libraries(home: nil),
                                  whileLocked: identifierMove.map { move in { () throws(CoreError) in try move.run() } })
            try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
            let databaseURL = dataDirectory.appending(path: StorageNames.database)
            do {
                return (try LoonStore(url: databaseURL, createsLibrary: false), false)
            } catch CoreError.libraryMissing where startsNewLibrary || LibraryBackup.copies(of: databaseURL).isEmpty {
                // Files left by a library that is gone, its log and its profiles' own, are kept, not cleaned up.
                try LibraryRecovery.setAside(databaseURL, as: .damaged, on: Date())
                return (try LoonStore(url: databaseURL), true)
            }
        }
        news = BuildNews(resource: releaseNotes, directory: dataDirectory)
        store = openedStore
        contentBlocking = ContentBlocking(rules: contentRules, storeDirectory: dataDirectory.appending(path: "ContentRuleLists"),
                                          isEnabled: openedStore.blocksAdsAndTrackers,
                                          isAllowed: { [weak openedStore] profile, site in
            openedStore?.adsAllowed(onSite: site, in: profile) ?? false
        })
        self.dataDirectory = dataDirectory
        self.boostPresets = BoostPreset.load(from: boostPresets)
        linkSettings = LinkSettings.load(from: dataDirectory)
        self.arcDirectory = arcDirectory
        ChromiumEngine.useDataDirectory(dataDirectory)
        let known = Set(openedStore.state.profiles.keys).union(openedStore.pendingProfileRemovals)
        let setAside = LibraryRecovery.setAsideProfiles(in: dataDirectory, besides: known)
        ChromiumEngine.removeLeftoverCacheFolders(keeping: known.union(setAside))
        downloads = DownloadCenter(directory: downloadsDirectory)
        updates = AppUpdates()
        self.searchTemplateOverride = searchTemplateOverride
        self.promptPolicy = promptPolicy
        isHidden = hidden
        arcSafeStorage = hidden ? nil : .keychain
        passwordKeys = hidden ? .memory() : .cached(.keychain())
        keepsHiddenPagesRunning = hidden
        self.persistsExtensionStorage = persistsExtensionStorage
        defaultBrowser = DefaultBrowser(bundle: .main, handlers: hidden ? NoWebLinkHandlers() : SystemWebLinkHandlers())
        isPrivate = false
        privateExtensions = nil
        privateExtensionsProfile = nil
        super.init()
        if isNewLibrary { adoptLegacyProfile() }
        try? store.giveHomeSpacesTheirIcon()
        contentBlocking.prepare()
        // The library's profiles, and those deleted before a quit or crash whose data is not gone yet.
        noteKnownProfiles()
        downloads.onChange = { [weak self] item in
            // Only windows showing the downloading tab's profile list it; a private window's profile is its own.
            let windows = (self?.windows ?? []) + (self?.privateBrowsers.flatMap(\.windows) ?? [])
            windows.filter { $0.profileID == item.profileID }.forEach { $0.downloadDidChange(item) }
        }
        updates.waitingChanged = { [weak self] in
            guard let self else { return }
            (windows + privateBrowsers.flatMap(\.windows)).forEach { $0.sidebar.updateFooter() }
        }
        // At launch no window shows anything yet.
        _ = try? store.perform(.archiveIdleTabs(keeping: []))
        launchUpkeep = { [weak self] in
            guard let self else { return }
            // Pictures whose deletion a quit or crash cut short, or whose item was never saved, go now.
            easelStorage.sweep(keeping: state, setAside: setAside,
                               setAsidePictures: LibraryRecovery.setAsidePictures(in: dataDirectory,
                                                                                  profilesDirectory: easelStorage.profilesDirectory))
            for context in contexts.values { pruneIconFiles(in: context) }
        }
        // The launch opens its windows in this turn of the main queue; the upkeep waits for the next.
        DispatchQueue.main.async { [weak self] in self?.runLaunchUpkeep() }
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
    /// switch, View > Block Ads and Trackers, and the link choices in Settings > General, saved in `parent`'s data folder. The sites it allows ads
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
        updates = parent.updates
        // Ads stay blocked as in the profile's windows; the list is the app's one compiled copy.
        contentBlocking = parent.contentBlocking
        searchTemplateOverride = parent.searchTemplateOverride
        promptPolicy = parent.promptPolicy
        passwordKeys = parent.passwordKeys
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

    /// Text typed in a web page stays as typed: no automatic spelling correction (which also capitalizes a field's first
    /// word), smart quotes or smart dashes. Without Loon's own value WebKit follows the Mac's settings; its correction
    /// follows the Mac's Text Replacement, which is on by default. These are registered defaults, never saved, so a
    /// choice in WebKit's right-click Spelling and Grammar or Substitutions menu is saved over them and kept. Text
    /// Replacement itself and spell checking stay as the Mac has them. WebKit reads these once, as its first page starts.
    static func registerPageTypingDefaults() {
        UserDefaults.standard.register(defaults: [
            "WebAutomaticSpellingCorrectionEnabled": false,
            "WebAutomaticQuoteSubstitutionEnabled": false,
            "WebAutomaticDashSubstitutionEnabled": false,
        ])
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
        // The sidebar's width and the split's shares change in memory only.
        case .activate, .closeTab, .updatePage, .setCustomTitle, .setSplitView, .selectSpace, .deleteArchived,
             .updateSpaceSettings, .setSidebarWidth, .setCompactSidebar, .setFolderExpanded: return true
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
    /// `nodesInUse` (D10a), whose idle time starts again from now.
    func archiveIdleTabs() {
        perform([.archiveIdleTabs(keeping: nodesInUse)], in: nil)
    }

    /// What Clear and the idle sweep leave open: `nodesOnScreen`; every page playing sound or using the camera
    /// or microphone, as Arc never clears or archives a tab playing media; one whose video is in the small window; and
    /// every page that took text since it loaded, typed, pasted or dropped, which is in no saved state, so archiving the
    /// tab would lose it as a reload would (`PageSleep` leaves such a page awake for the same reason).
    var nodesInUse: Set<NodeID> {
        nodesOnScreen.union(liveTabs.values.filter {
            !$0.isClosed && ($0.isUsingMedia || $0.hasTextInputSinceCommit || smallVideo.holds($0.nodeID))
        }.map(\.nodeID))
    }

    /// Every node a window shows: each browser window's selected node and the pages of the split it
    /// shows, and each web app window's and little window's node.
    var nodesOnScreen: Set<NodeID> {
        Set(shownPages.flatMap(\.nodes))
    }

    /// Each window with the nodes it shows.
    var shownPages: [(window: NSWindow?, nodes: Set<NodeID>)] {
        windows.map { window in
            var nodes = Set(window.shownSplit?.members ?? [])
            if let id = window.selectedNodeID { nodes.insert(id) }
            return (window.window, nodes)
        } + appWindows.map { ($1.window, [$0]) } + littleWindows.map { ($1.window, [$0]) }
    }

    /// The window of `shown`, and the one WebKit shows a full screen page of it in.
    func windows(showing shown: (window: NSWindow?, nodes: Set<NodeID>)) -> [NSWindow] {
        let pages = shown.nodes.compactMap { liveTabs[$0]?.pageView }.filter { $0.isFullScreen(outside: shown.window) }
        return ([shown.window] + pages.map { $0.window }).compactMap { $0 }
    }

    /// Whether the window of `shown`, or a page of it, is on its way in or out of full screen, which changes the desktop
    /// with nobody swiping.
    func isChangingDesktop(_ shown: (window: NSWindow?, nodes: Set<NodeID>)) -> Bool {
        windows.first { $0.window === shown.window }?.nativeTransition != nil
            || shown.nodes.contains { (liveTabs[$0]?.webView as? PageWebView)?.isSlidingFullScreen == true }
    }

    /// Puts a page back in the window that shows its tab, if one does.
    func takeBack(_ tab: BrowserTab) {
        for window in windows { window.pane(showing: tab)?.show(tab) }
        for window in Array(appWindows.values) as [PageWindowController] + Array(littleWindows.values) where window.content.shownTab === tab {
            window.content.show(tab)
        }
    }

    /// Shows a page in the window it belongs to and brings that window forward.
    func bringUp(_ tab: BrowserTab) {
        let id = tab.nodeID
        var shown: NSWindow? = (appWindows[id] ?? littleWindows[id])?.window
        if shown == nil, let browser = tab.host as? BrowserWindowController ?? window(showing: tab.context.profile.id) {
            browser.showFound(node: id)
            shown = browser.window
        }
        guard !isHidden, let shown else { return }
        if shown.isMiniaturized { shown.deminiaturize(nil) }
        shown.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func runLaunchUpkeep() {
        guard let upkeep = launchUpkeep, !isShuttingDown else { return }
        launchUpkeep = nil
        FlowTrace.interval("LaunchUpkeep", upkeep)
        ArcImportController.fillInSpaceIcons(in: self)
    }

    /// A window started or stopped showing a page.
    func screenDidChange() {
        FlowTrace.interval("ScreenChange") {
            pageSleep.screenDidChange(nodesOnScreen)
            smallVideo.viewDidChange()
            for window in windows { window.sidebar.refreshNowPlaying() }
        }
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
        let context = BrowserContext(profile: profile, downloads: downloads, addressInput: addressInput(for: id),
                                     promptPolicy: promptPolicy)
        if !isPrivate { context.rememberedZoom = { [weak self] site in self?.store.pageZoom(forSite: site, in: id) } }
        context.boostLibrary = boostLibrary
        context.contentBlocking = contentBlocking
        context.smallVideo = smallVideo
        // The shared blocker reads the opening library; a private window's allowed sites are in its own store.
        if isPrivate {
            context.adsAllowed = { [weak self] site in self?.store.adsAllowed(onSite: site, in: id) ?? false }
        }
        // A private window's library is its own, in memory, so what it remembers lasts until the window closes.
        context.sitePermission = { [weak self] capability, site in
            self?.store.sitePermission(capability, onSite: site, in: id) ?? .ask
        }
        context.rememberSitePermission = { [weak self] permission, capability, site in
            self?.setSitePermission(permission, for: capability, onSite: site, in: id)
        }
        context.offersTouchID = { [weak self] in self?.offersTouchID ?? false }
        context.passwords = passwordStore(for: id)
        context.showPasswords = { [weak self] in
            guard let self else { return }
            _ = SettingsWindowController.show(for: self, pane: .passwords, profile: isPrivate ? privateExtensionsProfile : id)
        }
        context.report = { [weak self] error in self?.report(error, in: self?.frontWindow) }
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
        // The launch's upkeep prunes the profiles started before it runs.
        if launchUpkeep == nil { pruneIconFiles(in: context) }
        if iconUpkeep.fetchesMissing { fetchMissingIcons(in: context) }
        if let host = profile.extensions {
            let coordinator = ExtensionCoordinator(application: self, profileID: id, host: host)
            extensionCoordinators[id] = coordinator
            host.delegate = coordinator
            // Safe mode leaves them unloaded, their enabled flags as they are, until Continue Normally.
            if !holdsRestore { restoreExtensions(of: id) }
        }
        if let host = profile.chromiumExtensions, let manager = profile.chromiumExtensionManager {
            let coordinator = ChromiumExtensionCoordinator(application: self, profileID: id, host: host, manager: manager)
            chromiumExtensionCoordinators[id] = coordinator
            profile.chromiumExtensionCoordinator = coordinator
            if !holdsRestore {
                restoreChromiumExtensions(of: id)
            } else {
                // Chromium starts the extensions on its own list with the engine; safe mode turns them off there,
                // leaving Loon's list as it is, until Continue Normally.
                // The profile's pages wait for that, so none loads with an extension running.
                profile.onChromiumContextMade = { [weak coordinator, weak profile] in
                    guard let holding = coordinator?.holdBack() else { return }
                    profile?.chromiumLoadsWait = holding
                    Task { @MainActor in
                        await holding.value
                        profile?.chromiumLoadsWait = nil
                    }
                }
            }
        }
    }

    /// Loads the profile's enabled extensions in the background, once per runtime.
    func restoreExtensions(of id: ProfileID) {
        guard extensionRestores[id] == nil, let host = contexts[id]?.profile.extensions,
              let coordinator = extensionCoordinators[id] else { return }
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

    /// Brings a Chromium profile's extensions in line with Loon's list and opens its bridge page, once per runtime.
    /// Chromium runs an extension turned on here from its own list as soon as the engine starts; this only corrects
    /// that list, so it starts Chromium only for a profile with one turned on.
    func restoreChromiumExtensions(of id: ProfileID) {
        guard extensionRestores[id] == nil, let coordinator = chromiumExtensionCoordinators[id] else { return }
        contexts[id]?.profile.onChromiumContextMade = nil
        extensionRestores[id] = Task { @MainActor [weak self, weak coordinator] in
            await coordinator?.restore()
            self?.sendProfile(.restoreFinished(id))
            self?.extensionsDidChange(in: id)
        }
    }

    // MARK: The profile runtime core

    func sendProfile(_ event: ProfileEvent) {
        let (next, effects) = ProfileRuntimeCore.reduce(profileRuntime, event)
        profileRuntime = next
        // A live deletion releases its context before starting removal. Carry its actual
        // profile across those two effects, not across subsequent retries or launches.
        var retiring: [ProfileID: BrowserProfile] = [:]
        for effect in effects { run(effect, retiring: &retiring) }
    }

    /// Tells the core which profiles the library has and which await removal.
    private func noteKnownProfiles() {
        sendProfile(.known(Set(state.profiles.keys), pendingRemoval: Set(store.pendingProfileRemovals)))
    }

    private func run(_ effect: ProfileEffect, retiring: inout [ProfileID: BrowserProfile]) {
        switch effect {
        case .createContext(let id): createContext(id)
        case .refuse: break
        case .releaseContext(let id):
            if case .removing = profileRuntime.phases[id] { retiring[id] = contexts[id]?.profile }
            releaseContext(id)
        case .startRemoval(let id):
            guard hasPendingDeletion(id) else { return }
            let profile = retiring.removeValue(forKey: id)
            let drain = Task {
                await profile?.extensions?.waitForUnloads()
                await Self.clearRetiringCookies(id, store: profile?.dataStore)
            }
            scheduleRemovalAttempt(id, number: 0, after: drain)
        case .scheduleAttempt(let id, let number): scheduleRemovalAttempt(id, number: number)
        case .retireRecord(let id):
            profileRemovals[id] = nil
            profileRemovalFailures[id] = nil
        case .notice(let reason):
            report(ProfileDataRemovalPending(reason: reason), in: nil)
        case .settingsLeave(let id):
            SettingsWindowController.shared(for: self)?.profileWasDeleted(id)
        }
    }

    func existingContext(for id: ProfileID) -> BrowserContext? { contexts[id] }

    /// A profile's saved passwords, in its folder. A private window's browser has no profile folders: it reads those of
    /// the profile it was opened from, and none when that profile is gone.
    func passwordStore(for id: ProfileID) -> PasswordStore? {
        if isPrivate {
            guard let privateParent, let opener = privateExtensionsProfile, privateParent.state.profiles[opener] != nil else { return nil }
            return privateParent.passwordStore(for: opener)
        }
        return PasswordStore(folder: profileDirectory(id), profile: id.rawValue, keys: passwordKeys)
    }

    func profileDirectory(_ id: ProfileID) -> URL {
        dataDirectory.appending(path: "\(StorageNames.profiles)/\(id.rawValue.uuidString)", directoryHint: .isDirectory)
    }

    /// The folder a profile's extension host keeps its packages and install list in.
    func extensionsDirectory(_ id: ProfileID) -> URL {
        profileDirectory(id).appending(path: "Extensions", directoryHint: .isDirectory)
    }

    /// Where easels keep their pictures: inside each profile's folder, so they go when the profile does.
    var easelStorage: EaselStorage {
        EaselStorage(profilesDirectory: dataDirectory.appending(path: StorageNames.profiles, directoryHint: .isDirectory))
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
        ExtensionOptionsWindowController.closeStale(in: self)
    }

    // MARK: Commands

    /// Applies commands through the store, then the effects on live pages, then redraws `window`, where the person
    /// gave them, and every window showing something the library changed since it was drawn.
    /// - Parameter refresh: false skips the redraw of every window. A caller that passes false must then
    ///   restate the rows it changed itself: a later tab switch restates only the rows of the pages it moves
    ///   between, so a row changed without a redraw can stay stale.
    /// - Parameter deletion: the kept item `commands` delete, which Reopen Closed Tab then brings back whole.
    @discardableResult
    func tryPerform(_ commands: [Command], in window: BrowserWindowController? = nil,
                    refresh: Bool = true, deleting deletion: KeptDeletion? = nil) throws(CoreError) -> CommandEffects {
        if isPrivate, !commands.allSatisfy(Self.isAllowedInPrivateWindow) {
            throw .invalidOperation("a private window keeps nothing")
        }
        let previousBoosts = state.boosts
        let mayOrphanIcons = commands.contains(where: mayOrphanIconFiles)
        let closes = deletion.map(closes(byDeleting:)) ?? self.closes(by: commands)
        let effects = try FlowTrace.interval("StoreCommit") { () throws(CoreError) -> CommandEffects in
            try store.perform(commands)
        }
        if previousBoosts != state.boosts { refreshBoosts() }
        apply(effects)
        remember(closes)
        if !closes.isEmpty {
            window?.changedSinceClose = false
        } else if commands.contains(where: \.hasNoUndo), !commands.contains(where: \.bringsBack), store.lastCommitChanged {
            // Only a change takes ⌘Z away: a row dropped back where it was leaves the tab closed before it to bring back.
            window?.noteChangeWithoutUndo()
        }
        if mayOrphanIcons || !effects.closedTabs.isEmpty || !effects.profileChanged.isEmpty {
            FlowTrace.interval("IconPrune") { for context in contexts.values { pruneIconFiles(in: context) } }
        }
        // `window` even when the commands changed nothing: a name typed or a row dropped there goes back to the library's.
        if refresh { refreshWindows { $0 === window || $0.isOutOfDate } }
        return effects
    }

    /// Like `tryPerform`, but shows a refusal or storage error instead of throwing. `refresh` is as there:
    /// a caller that passes false restates the rows it changed itself.
    @discardableResult
    func perform(_ commands: [Command], in window: BrowserWindowController?, refresh: Bool = true) -> CommandEffects? {
        do {
            return try tryPerform(commands, in: window, refresh: refresh)
        } catch {
            report(error, in: window)
            return nil
        }
    }

    /// Performs commands that may need consent: deleting kept items, or moving into another
    /// profile. The person is asked, and only a yes retries with that consent.
    @discardableResult
    func performWithConsent(in window: BrowserWindowController?, discarding subject: String = "", deleting deletion: KeptDeletion? = nil,
                            _ build: (_ discard: Bool, _ crossProfile: CrossProfileConsent) -> [Command]) -> CommandEffects? {
        var discard = false
        var consent = CrossProfileConsent.reject
        while true {
            do {
                return try tryPerform(build(discard, consent), in: window, deleting: deletion)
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
        return confirmation.alert().runModal() == .alertFirstButtonReturn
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
        if context == .open { return LibraryOpenProblem(error).summary }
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
        case .libraryNotUpgraded:
            return "Loon can’t change this library until it can write to the library’s folder, where it saves a copy before "
                + "upgrading the library for this version of Loon."
        case .conflictingLibraries(let paths):
            return "There are libraries under more than one of Loon’s names, at \(ListFormatter.localizedString(byJoining: paths)). "
                + "Loon won’t choose between them or merge them. Move the ones you don’t want out of the way, then try again."
        case .conflictingAppData(let paths):
            return "Loon found website data under both its earlier and its current name, at \(ListFormatter.localizedString(byJoining: paths)). "
                + "Loon won’t choose between them or merge them. Move the one you don’t want out of the way, then try again."
        case .earlierAppRunning:
            return "An earlier Loon is still open. Quit it, then try again, so Loon can bring its sign-ins and settings over."
        case .invalidState(let detail): return "The library is damaged: \(detail)"
        case .upgradeFailed, .libraryMissing: return LibraryOpenProblem(error).summary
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

    /// First when tabs close: stops their sound and video, the small window included, then saves their history. Saving
    /// waits for the disk, which a busy Mac can keep waiting, and a page is released only once the close is saved too: it
    /// would play on until then. A tab whose close the library refuses stays open, paused.
    func prepareToClose(_ ids: [NodeID]) {
        // A Peek goes with the page under it, and before it, so Reopen Closed Tab brings the page back first.
        for window in windows where window.selectedNodeID.map(ids.contains) == true { window.linkPeek?.close() }
        for tab in ids.compactMap({ liveTabs[$0] }) {
            tab.pauseMedia()
            if smallVideo.holds(tab.nodeID) { reopensPaused.insert(tab.nodeID) }
            smallVideo.gone(tab)
        }
        for id in ids { saveSessionNow(id) }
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
        tab.context.profile.chromiumExtensionCoordinator?.tabClosed(tab, in: tab.host as? BrowserWindowController)
        tab.close()
    }

    /// Releases a deleted profile's runtime: its pages, its restore, its extension coordinator and extensions.
    private func releaseContext(_ id: ProfileID) {
        for (nodeID, tab) in liveTabs where tab.context.profile.id == id { unload(nodeID) }
        for browser in privateBrowsers where browser.privateExtensions != nil
            && browser.privateExtensions === contexts[id]?.profile.extensions {
            // A private window whose extensions came from this profile closes with it: the host goes now.
            browser.windows.forEach { $0.window?.close() }
        }
        for options in ExtensionOptionsWindowController.shown(in: self) where options.profileID == id { options.close() }
        guard let context = contexts.removeValue(forKey: id) else { return }
        extensionRestores.removeValue(forKey: id)?.cancel()
        // Before its extensions unload: WebKit can end the app when a popup that has only just opened is still up.
        extensionCoordinators.removeValue(forKey: id)?.dismissPopup()
        chromiumExtensionCoordinators.removeValue(forKey: id)?.close()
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
        // Its saved passwords' key, which is kept outside the folder.
        try passwordKeys.delete(id.rawValue)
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
        // A kept tab put back on its home page (`homeReset`), also one deleted since and restored from the archive,
        // keeps the history of the page it was left on.
        tab.loadsPendingOverRestoredHistory = requested == nil && saved != nil && node.kind == .tab
        if node.kind == .webApp { tab.appName = node.displayTitle }
        tab.typedTarget = typedLoads.removeValue(forKey: id)
        tab.opensPaused = reopensPaused.remove(id) != nil
        tab.host = host
        liveTabs[id] = tab
        // Opened again, by hand or not: a page asleep later is not a close to take back.
        sessionCloses.removeAll { if case .kept(let node) = $0.what { node.id == id } else { false } }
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
        smallVideo.moved(tab, from: old)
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
    /// nil when it shows no page or is already there. Steps start from the person's own zoom, so a
    /// page Loon shrank to fit steps from actual size.
    func zoom(of tab: BrowserTab?, steps: Int) -> Double? {
        guard let tab, tab.hasPageView else { return nil }
        let current = tab.page.zoom
        let target = steps == 0 ? 1 : PageZoom.zoom(current, steps: steps)
        return target == current ? nil : target
    }

    /// Whether zooming `tab` by `steps` changes it. Actual size also undoes a trackpad pinch, which WebKit keeps apart
    /// from the page zoom, so ⌘0 brings a pinched page back even at 100%, as Arc's does.
    func canZoom(_ tab: BrowserTab?, steps: Int) -> Bool {
        zoom(of: tab, steps: steps) != nil || (steps == 0 && tab?.isPinched == true)
    }

    /// Zooms a page in or out by `steps`, or back to actual size when `steps` is 0. For a web page
    /// the zoom is remembered for its site in the page's profile and applied at once to every
    /// other open page of that site in the profile, in browser and web app windows alike; actual
    /// size forgets it, undoes a pinch and leaves the page to fit its room again (`PageFitter`).
    /// Changing the zoom never reloads a page.
    func zoom(_ tab: BrowserTab?, steps: Int) {
        if steps == 0, let webView = tab?.webView, tab?.isPinched == true { webView.magnification = 1 }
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

    // MARK: Search engine

    /// Where a profile's typed searches go: the address `--search-template` gave, or else the profile's engine.
    func addressInput(for profile: ProfileID) -> AddressInput {
        searchTemplateOverride.map { AddressInput(searchTemplate: $0) } ?? AddressInput(engine: searchEngine(of: profile))
    }

    /// The engine a profile chose, as Settings › General shows it. A private window's profile has none of its own:
    /// it searches with the engine of the profile the window was opened from.
    func searchEngine(of profile: ProfileID) -> SearchEngine {
        if let privateParent { return privateExtensionsProfile.map { privateParent.searchEngine(of: $0) } ?? .default }
        return store.searchEngine(for: profile)
    }

    /// Settings › General › Search engine: sends a profile's typed searches to `engine` from its windows' next search
    /// on, and from the private windows opened from them. Settings belongs to a library's own browser, never to a
    /// private window's.
    func setSearchEngine(_ engine: SearchEngine, for profile: ProfileID) {
        defer { settingsDidChange() }
        do {
            try store.setSearchEngine(engine, for: profile)
        } catch {
            report(error, in: nil)
            return
        }
        contexts[profile]?.addressInput = addressInput(for: profile)
        for browser in privateBrowsers where browser.privateExtensionsProfile == profile {
            for (id, context) in browser.contexts { context.addressInput = browser.addressInput(for: id) }
        }
    }

    // MARK: Search suggestions

    /// Settings > Privacy > Search suggestions: whether the launcher asks the profile's search engine for searches to
    /// suggest while words are typed. On unless turned off; a private window reads its opening library's switch.
    var showsSearchSuggestions: Bool { (privateParent?.store ?? store).isOn(.searchSuggestions) }

    func setShowsSearchSuggestions(_ on: Bool) {
        // The switch is app-wide, and a private window's own library forgets it.
        if let privateParent { return privateParent.setShowsSearchSuggestions(on) }
        defer { settingsDidChange() }
        do {
            try store.set(.searchSuggestions, on: on)
        } catch {
            report(error, in: nil)
        }
    }

    // MARK: Touch ID offers

    /// Settings > Privacy > Passkeys > Offer Touch ID after sign-in, for every profile. Private windows offer none.
    var offersTouchID: Bool { (privateParent?.store ?? store).isOn(.touchIDOffers) }

    func setOffersTouchID(_ on: Bool) {
        if let privateParent { return privateParent.setOffersTouchID(on) }
        defer { settingsDidChange() }
        do {
            try store.set(.touchIDOffers, on: on)
        } catch {
            report(error, in: nil)
        }
    }

    // MARK: The small video window

    /// Settings > General > Keep playing videos in view: whether a playing video goes to the small window as its page
    /// leaves view. On unless turned off; a private window reads its opening library's switch.
    var keepsPlayingVideosInView: Bool { (privateParent?.store ?? store).isOn(.playingVideosStayInView) }

    func setKeepsPlayingVideosInView(_ on: Bool) {
        if let privateParent { return privateParent.setKeepsPlayingVideosInView(on) }
        defer { settingsDidChange() }
        do {
            try store.set(.playingVideosStayInView, on: on)
        } catch {
            report(error, in: nil)
        }
    }

    // MARK: Launcher highlight

    /// Settings > Appearance > Launcher highlight: the color the launcher and the address field's suggestions fill a
    /// chosen row with, for every space; nil uses each space's accent. A private window reads its opening library's.
    var launcherHighlight: RGBAColor? { (privateParent?.store ?? store).launcherHighlight }

    func setLauncherHighlight(_ color: RGBAColor?) {
        if let privateParent { return privateParent.setLauncherHighlight(color) }
        defer { settingsDidChange() }
        do {
            try store.setLauncherHighlight(color)
        } catch {
            report(error, in: nil)
        }
    }

    /// Where the launcher gets the engine's suggestions for typed words. Tests give one that asks no engine.
    var searchSuggestions: @MainActor (_ query: String, _ input: AddressInput) async -> [String] = { query, input in
        await SearchSuggestions.shared.suggestions(for: query, input: input)
    }

    // MARK: Ad and tracker blocking

    /// View > Block Ads and Trackers: turns the blocker on or off for every profile, from each page's next load on.
    func setBlocksAdsAndTrackers(_ blocks: Bool) {
        // The switch is app-wide, and a private window's own library forgets it.
        if let privateParent { return privateParent.setBlocksAdsAndTrackers(blocks) }
        defer { settingsDidChange() }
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

    /// The site panel's Allow Ads: remembers the choice for the page's site in its profile, applies it to that site's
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

    /// Whether the site panel's Allow Ads can be changed now.
    var canAllowAds: Bool { blocksAdsAndTrackers && contentBlocking.status != .unavailable }

    // MARK: Site permissions

    /// Remembers what a profile does when a site asks for a capability, from the site panel or a prompt's Remember
    /// for This Site. The choice also replaces any refusal kept for the site this session, so it is what answers.
    func setSitePermission(_ permission: SitePermission, for capability: SiteCapability, onSite site: String,
                           in profile: ProfileID) {
        do {
            try store.setSitePermission(permission, for: capability, onSite: site, in: profile)
        } catch {
            report(error, in: nil)
            return
        }
        existingContext(for: profile)?.forgetDenials(onSite: site)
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

    // MARK: Sidebar glass

    /// Neutral or Tinted Glass, for every space in every window.
    var sidebarGlass: SidebarGlass { store.sidebarGlass }

    /// Draws every space's sidebar with `glass` from now on, in every window. Choosing Tinted Glass in a library
    /// with no strength of its own saves the one the editor shows for `space`, so every space draws at one strength
    /// from then on.
    func setSidebarGlass(_ glass: SidebarGlass, showing space: SpaceID? = nil, in window: BrowserWindowController?) {
        let shown = tintedLook(of: space ?? window?.spaceID ?? state.selectedSpaceID).alpha
        do {
            try store.setSidebarGlass(glass, strength: glass == .tinted && store.sidebarStrength == nil ? shown : nil)
        } catch {
            report(error, in: window)
            return
        }
        refreshWindows()
        settingsDidChange()
    }

    /// How Tinted Glass draws `space`, whichever glass is chosen: what the sidebar look editor shows for it.
    func tintedLook(of space: SpaceID) -> RGBAColor {
        (state.spaces[space]?.settings ?? SpaceSettings()).shownTint(under: .tinted, strength: store.sidebarStrength)
    }

    /// The tint a space's chrome is drawn with: its own color under the current glass and strength.
    func shownTint(for settings: SpaceSettings) -> RGBAColor {
        settings.shownTint(under: sidebarGlass, strength: store.sidebarStrength)
    }

    /// Makes `color` the accent of `space`, its one color: its controls' and, under Tinted Glass, its sidebar's.
    func setAccent(_ color: RGBAColor, of space: SpaceID, in window: BrowserWindowController?) {
        guard var settings = state.spaces[space]?.settings else { return }
        settings.accent = RGBAColor(red: color.red, green: color.green, blue: color.blue, alpha: 1)
        guard settings != state.spaces[space]?.settings else { return }
        perform([.updateSpaceSettings(space, settings)], in: window)
    }

    /// Saves the one strength every space's color is drawn at, held to what the editor offers, and recolors every
    /// window in place. Returns false, the strength unchanged, when it could not be saved.
    @discardableResult
    func setSidebarStrength(_ strength: Double, in window: BrowserWindowController?) -> Bool {
        let range = SpaceSettings.tintStrengthRange
        let strength = min(max(strength, range.lowerBound), range.upperBound)
        guard strength != store.sidebarStrength else { return true }
        do {
            try store.setSidebarStrength(strength)
        } catch {
            report(error, in: window)
            return false
        }
        for window in windows { window.applyTheme() }
        for window in appWindows.values { window.applyTint() }
        for window in littleWindows.values { window.applyTint() }
        settingsDidChange()
        return true
    }

    // MARK: Site memory

    /// `profile`'s site suggestions were cleared, all or some: completions showing one go, and so do the icons of
    /// sites no row names.
    func siteSuggestionsCleared(in profile: ProfileID) {
        historyRemoved(in: profile)
        if let context = contexts[profile] { pruneIconFiles(in: context) }
    }

    /// Visits of `profile` were removed from History, or its site suggestions cleared: a completion or a listed page
    /// it no longer suggests goes (`OftenPageSuggestions.pages(in:)`).
    func historyRemoved(in profile: ProfileID) {
        for window in windows where window.profileID == profile {
            window.revalidateSiteCompletions()
            window.oftenPagesChanged()
        }
        for window in littleWindows.values where window.profileID == profile { window.addressField.revalidateSiteCompletion() }
    }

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
        showSafeModeNotice(in: controller)
        ArcMoveCheckIn.remindIfDue(in: controller)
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
            // In safe mode the restored pages wait for a click, or Continue Normally.
            if !holdsRestore { controller.createStagedPages() }
        }
        windowsDidChange()
        return controller
    }

    /// Reopens the browser windows the library recorded (`LoonStore.openWindows`), for a launch: each on its space,
    /// at its frame (moved onto the main screen when no screen shows any of it now) and with the tab it showed,
    /// leaving out one whose space is gone. With none recorded or left, one window opens as `openWindow` would.
    /// `urls` open as tabs of the front window. Every window restores staged: once they show, the front one's
    /// selected page is created on the next turn of the main queue, then its other panes' and each window's behind
    /// it, front to back, one per turn. In safe mode (`holdsRestore`) every window shows the notice and creates no
    /// page until a click or Continue Normally. Returns the front window, which ends in front and key.
    @discardableResult
    public func restoreWindows(urls: [URL] = []) -> BrowserWindowController {
        let placements = isPrivate ? [] : store.openWindows.filter { state.spaces[$0.spaceID] != nil }
        guard !placements.isEmpty else { return openWindow(urls: urls, stagedRestore: true) }
        let screens = NSScreen.screens.map(\.visibleFrame)
        let mainScreen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
        var restored: [BrowserWindowController] = []
        // Front to back: a window behind one on the same space falls back to its space's remembered tab, which the
        // window in front may show and must claim first.
        for (index, placement) in placements.enumerated() {
            let windowOpen = FlowTrace.begin("WindowOpen")
            defer { FlowTrace.end(windowOpen) }
            let controller = BrowserWindowController(application: self, spaceID: placement.spaceID)
            windows.append(controller)
            if let window = controller.window {
                if !isHidden { nameFrame(of: window) }
                // Before the panes show: a split fits the window at the size it reopens at.
                let frame = NSRect(x: placement.x, y: placement.y, width: placement.width, height: placement.height)
                window.setFrame(Self.reachableFrame(frame, screens: screens, main: mainScreen), display: false)
            }
            let opening = index == 0 ? urls : []
            for (index, url) in opening.enumerated() {
                controller.newTab(url: url, activate: index == 0, index: index)
            }
            if opening.isEmpty { controller.restoreSelection(staged: true, preferring: placement.selectedNodeID) }
            restored.append(controller)
        }
        // `windows` runs back to front, as windows opened one after another do (`frontWindow`).
        windows.removeAll { window in restored.contains { $0 === window } }
        windows.append(contentsOf: restored.reversed())
        ArcImportController.offerIfNeeded(in: restored[0])
        for controller in restored { showSafeModeNotice(in: controller) }
        ArcMoveCheckIn.remindIfDue(in: restored[0])
        if !isHidden {
            for controller in restored.dropFirst().reversed() { controller.window?.orderFront(nil) }
            restored[0].showWindow(nil)
        }
        FlowTrace.event("WindowShown")
        if !holdsRestore { createStagedPages(of: restored) }
        windowsDidChange()
        return restored[0]
    }

    /// Creates the staged pages of `restored`, front to back: each window's once the one before it has created
    /// its own.
    func createStagedPages(of restored: [BrowserWindowController], from index: Int = 0) {
        guard index < restored.count else { return }
        restored[index].createStagedPages { [weak self] in self?.createStagedPages(of: restored, from: index + 1) }
    }

    /// `frame` as it is while it overlaps a screen's visible area (`screens`). Otherwise the screen it was on is
    /// gone, such as a display unplugged since: it moves onto `main`, centered and no larger than it. With no
    /// screen at all it stays.
    static func reachableFrame(_ frame: NSRect, screens: [NSRect], main: NSRect?) -> NSRect {
        guard let main, !screens.contains(where: { $0.intersects(frame) }) else { return frame }
        let width = min(frame.width, main.width), height = min(frame.height, main.height)
        return NSRect(x: (main.midX - width / 2).rounded(), y: (main.midY - height / 2).rounded(), width: width, height: height)
    }

    /// The browser windows from front to back: those on screen or in the Dock in their stacking order, then the others
    /// (a hidden run's), newest first, as `frontWindow` counts the newest as in front. AppKit's stacking order also
    /// lists windows never put on screen, in an order that says nothing about which is in front, so it ranks only
    /// windows that are.
    var windowsFrontToBack: [BrowserWindowController] {
        let stacked = NSApp.orderedWindows.filter { $0.isVisible || $0.isMiniaturized }
        func rank(_ controller: BrowserWindowController) -> Int {
            controller.window.flatMap { window in stacked.firstIndex { $0 === window } } ?? stacked.count
        }
        return windows.reversed().enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
    }

    /// The browser windows opened, closed, moved, resized, changed what they show or which is in front: records them
    /// for the next launch a second later, so a drag or a run of changes writes once.
    func windowsDidChange() {
        guard !isPrivate, !isShuttingDown, windowsSaveTimer == nil else { return }
        windowsSaveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveWindowsNow() }
        }
    }

    /// Records the browser windows open now, front to back, for `restoreWindows` at the next launch. Private, little
    /// and web app windows are never among them. A failed write keeps the earlier record, which the next change or
    /// the quit replaces; a crash before then reopens the windows as that record has them.
    func saveWindowsNow() {
        windowsSaveTimer?.invalidate()
        windowsSaveTimer = nil
        guard !isPrivate, !isShuttingDown else { return }
        try? store.setOpenWindows(windowsFrontToBack.map(\.placement))
    }

    func windowDidClose(_ controller: BrowserWindowController) {
        windows.removeAll { $0 === controller }
        screenDidChange()
        windowsDidChange()
        if isPrivate, windows.isEmpty { privateParent?.privateBrowserDidClose(self) }
    }

    /// A drag of sidebar rows or tiles ended: no window keeps a hint about where it could go (D13).
    func sidebarDragDidEnd() {
        for window in windows { window.sidebar.dragEnded() }
    }

    /// Redraws from the store every browser window that `redraws` picks, all of them by default, and every other window.
    func refreshWindows(where redraws: (BrowserWindowController) -> Bool = { _ in true }) {
        for window in windows where redraws(window) { window.syncWithState() }
        for window in appWindows.values { window.syncWithState() }
        for window in littleWindows.values { window.syncWithState() }
        SettingsWindowController.shared(for: self)?.followSelectedSpace()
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

    /// Settings > General > Open links from other apps in a little window. On unless the person turned it off.
    public var opensLinksInLittleWindow: Bool { store.isOn(.linksFromOtherAppsInLittleWindow) }

    func setOpensLinksInLittleWindow(_ on: Bool) {
        do {
            try store.set(.linksFromOtherAppsInLittleWindow, on: on)
        } catch {
            report(error, in: nil)
        }
        settingsDidChange()
    }

    /// A choice Settings shows changed, from a menu or from Settings itself: Settings redraws from the stored choices.
    func settingsDidChange() {
        SettingsWindowController.shared(for: privateParent ?? self)?.reload()
    }

    /// Links another app handed over: each in a little window when the Links setting says so, else as new tabs in
    /// the front browser window's space, or in a new window when there is none. Boost links and `.loonboost` files
    /// ask to add their Boost instead (`openSharedBoosts`).
    public func openFromOtherApp(_ urls: [URL]) {
        let web = openSharedBoosts(urls).filter(AddressInput.isWebAddress)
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

    func littleWindowDidClose(_ controller: LittleWindowController) {
        guard littleWindows[controller.nodeID] === controller else { return }
        littleWindows[controller.nodeID] = nil
        screenDidChange()
    }

    // MARK: Lifecycle

    /// Before a quit, gives sign-ins that sites set without an end date 30 days, in every open WebKit profile, so the
    /// next launch still has them (`BrowserProfile.keepSessionCookies`); a private window's go with it. Calls `done`
    /// once, after this returns and within a second, so a WebKit that never answers cannot keep Loon from quitting.
    /// False, and `done` never runs, when no WebKit profile is open.
    func keepSignIns(then done: @escaping @MainActor () -> Void) -> Bool {
        let end = Date(timeIntervalSinceNow: 30 * 24 * 60 * 60)
        let profiles = contexts.values.map(\.profile).filter { $0.engine == .webkit }
        guard !profiles.isEmpty else { return false }
        var left = profiles.count
        // `.common` includes the mode AppKit runs in while it waits for the quit's answer.
        let limit = Timer(timeInterval: 1, repeats: false) { _ in
            MainActor.assumeIsolated {
                left = 0
                done()
            }
        }
        RunLoop.main.add(limit, forMode: .common)
        for profile in profiles {
            profile.keepSessionCookies(until: end) {
                left -= 1
                guard left == 0 else { return }
                limit.invalidate()
                done()
            }
        }
        return true
    }

    /// Saves every live page's session state and releases windows and views.
    public func shutDown() {
        // While every window is still open: the next launch reopens them.
        saveWindowsNow()
        isShuttingDown = true
        // Quitting discards every private window first, while the hosts their pages borrow are still loaded.
        // Removed first: each one's closing window reports back through privateBrowserDidClose, which then has nothing
        // left to shut down twice.
        let browsers = privateBrowsers
        privateBrowsers.removeAll()
        browsers.forEach { $0.shutDown() }
        // A clean quit: the next launch restores as usual.
        launchRecovery?.settle()
        SettingsWindowController.forget(self)
        ExtensionOptionsWindowController.forget(self)
        historyWindow?.shutDown()
        historyWindow = nil
        oftenPages.close()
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
        chromiumExtensionCoordinators.values.forEach { $0.close() }
        chromiumExtensionCoordinators.removeAll()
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
            for window in windows {
                window.fileJoinedLibrary(screenshot.id, choosing: false)
                window.hover(screenshot)
            }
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
    public enum Kind: Equatable, Sendable {
        case discardKeptItems, crossProfileMove, deleteProfile, uninstallExtension, discardNoteText, quitDuringDownloads,
            deletePasskey, deletePassword
    }
    public var kind: Kind
    public var title: String
    public var message: String
    public var confirmTitle: String
    public var isDestructive: Bool

    /// The question as its alert: the first button confirms, the second is Cancel.
    @MainActor
    func alert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = isDestructive ? .critical : .warning
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = isDestructive
        return alert
    }

    static func discard(_ summary: DiscardSummary, subject: String) -> Confirmation {
        var parts: [String] = []
        func count(_ n: Int, _ one: String, _ many: String) { if n > 0 { parts.append("\(n) \(n == 1 ? one : many)") } }
        count(summary.webApps, "web app", "web apps")
        count(summary.easels, "easel", "easels")
        return Confirmation(
            kind: .discardKeptItems,
            title: "Delete “\(subject)”?",
            message: summary.folders == 0 ? "It can’t be restored."
                : "It holds \(ListFormatter.localizedString(byJoining: parts)), which can’t be restored. Its kept tabs go to the archive.",
            confirmTitle: "Delete", isDestructive: true)
    }

    static let unsavedNoteText = Confirmation(
        kind: .discardNoteText, title: "Close without the note’s new text?",
        message: "Loon couldn’t save the text last typed into a note on this easel. Closing now loses it; keep the window open and Loon tries again when you type or close.",
        confirmTitle: "Close Without Saving", isDestructive: true)

    /// Asked before a quit while the files named are still downloading.
    static func quit(stopping filenames: [String]) -> Confirmation {
        let one = filenames.count == 1
        return Confirmation(
            kind: .quitDuringDownloads,
            title: one ? "Quit and stop the download?" : "Quit and stop \(filenames.count) downloads?",
            message: one ? "“\(filenames[0])” is still downloading. If you quit now, it stops and the file is not saved."
                : "\(filenames.count) files are still downloading. If you quit now, they stop and the files are not saved.",
            confirmTitle: "Quit", isDestructive: false)
    }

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
