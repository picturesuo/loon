// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import LoonRuntime
import LoonWebKit
import WebKit

/// What a tab asks of the window that currently shows it.
@MainActor
protocol TabHost: AnyObject {
    func tabDidChange(_ tab: BrowserTab)
    /// Only the tab's load progress changed: its progress line is all there is to redraw.
    func tabProgressDidChange(_ tab: BrowserTab)
    /// The page is entering, in, leaving or out of full screen.
    func tabFullScreenDidChange(_ tab: BrowserTab)
    /// The tab just created its page view; register a WebKit page with the profile's extensions.
    func tabDidCreateWebView(_ tab: BrowserTab)
    /// A page called `window.open` (or a link targeted a new window) during a user gesture. Returns the popup's
    /// tab, made with `source`, or nil to refuse it.
    func tab(_ tab: BrowserTab, openPopup source: BrowserTab.PopupSource, requestedURL: URL?) -> BrowserTab?
    /// Command-click or middle-click on a link, or Open Link in New Tab in its menu.
    func tab(_ tab: BrowserTab, openInNewTab url: URL, activate: Bool)
    /// Option-Command-click on a link.
    func tab(_ tab: BrowserTab, openInLittleWindow url: URL)
    /// Option-click on a link: a browser window opens it in a split beside the page.
    func tab(_ tab: BrowserTab, openInSplit url: URL)
    /// A script-opened page called `window.close()`.
    func tabRequestsClose(_ tab: BrowserTab)
    func tab(_ tab: BrowserTab, runOpenPanel options: OpenPanelOptions,
             completion: @escaping @MainActor ([URL]?) -> Void)
    /// The tab's own first navigation became a download, so it never showed a page.
    func tabDidBecomeDownloadOnly(_ tab: BrowserTab)
    /// A link was clicked in the page (`shift` held): true when the host showed it in a Peek instead.
    func tab(_ tab: BrowserTab, peeks url: URL, shift: Bool) -> Bool
    /// The places a right-click on a link in the page offers, in menu order (`PageContextMenu`).
    func linkMenuPlaces(for tab: BrowserTab) -> [PageContextMenu.Place]
    /// Open Link in Peek, chosen from the page's right-click menu.
    func tab(_ tab: BrowserTab, openInPeek url: URL)
}

extension TabHost {
    func tabFullScreenDidChange(_ tab: BrowserTab) {}
    func tabDidBecomeDownloadOnly(_ tab: BrowserTab) {}
    func tab(_ tab: BrowserTab, peeks url: URL, shift: Bool) -> Bool { false }
    /// A window without split views opens the link as a new tab.
    func tab(_ tab: BrowserTab, openInSplit url: URL) { self.tab(tab, openInNewTab: url, activate: true) }
    /// A window without split views or Peek offers only a new tab.
    func linkMenuPlaces(for tab: BrowserTab) -> [PageContextMenu.Place] { [.newTab] }
    func tab(_ tab: BrowserTab, openInPeek url: URL) { self.tab(tab, openInNewTab: url, activate: true) }
}

/// The live page of one core node (a tab or web app). Its page view, a `WKWebView` or a Chromium page as its
/// profile's engine says, is created on first use and kept alive while the node is loaded (switching tabs or
/// moving the node within its profile never reloads), then torn down when the node closes, unloads or changes
/// profile. Both engines' callbacks reach the same page lifecycle as events.
@MainActor
public final class BrowserTab: NSObject {
    public enum PageError: Equatable {
        case navigationFailed(url: URL?, code: Int, domain: String, description: String)
    }

    /// Runtime identity of this live page. Not persisted; a node that reloads gets a new one.
    public let id = UUID()
    /// The persisted node this page shows. It changes only when the page moves to a new node with its web view
    /// (BrowserApplication.moveLiveTab).
    public internal(set) var nodeID: NodeID
    public let context: BrowserContext
    weak var host: TabHost?
    /// The identity extensions see for this page, created with the web view and kept across
    /// same-profile moves between spaces, folders and windows.
    public private(set) var extensionTab: ExtensionTab?
    /// For a web app: the host its window stays on. Clicked links elsewhere open as browser tabs.
    var navigationScope: String?
    /// For a web app: its name, shown while no page has given a title, so a web app whose page is
    /// blank (its address became a download) reads as itself rather than as a new tab.
    var appName: String?

    /// The page's view when its profile runs on WebKit.
    public private(set) var webView: WKWebView?
    /// The page's view when its profile runs on Chromium.
    private(set) var chromiumView: ChromiumPageView?
    /// The page's view, whichever engine draws it.
    var pageView: (any PageView)? { (webView as? PageWebView) ?? chromiumView }
    /// The page's back and forward history, oldest first, the current page included; empty without a page.
    var historyItems: [(url: URL, title: String?)] {
        if let list = webView?.backForwardList {
            return (list.backList + [list.currentItem].compactMap { $0 } + list.forwardList).map { ($0.url, $0.title) }
        }
        return chromiumView?.browser?.historyEntries.compactMap { entry in URL(string: entry.url).map { ($0, entry.title) } } ?? []
    }

    /// Whether the page view exists.
    var hasPageView: Bool { webView != nil || chromiumView != nil }
    var engine: BrowserEngine { context.profile.engine }
    /// The page's lifecycle, the one owner of what the page shows (docs/state-machines.md, machine 1).
    /// Every field below that describes the page is read from it; WebKit's callbacks reach it as events.
    private(set) var page: PageState = PageLifecycle.initial

    /// The committed page's title; before the first commit, the node's title (no view yet) or the title
    /// WebKit reports for the page loading.
    public var title: String { page.committed?.title ?? (hasPageView ? webTitle : initialTitle) }
    /// The committed page's URL; before the first commit, the target being loaded.
    public var url: URL? { page.committed?.url ?? page.current?.target }
    public var isLoading: Bool { PageLifecycle.isLoading(page) }
    public var estimatedProgress: Double { page.progress }
    public var hasOnlySecureContent: Bool { page.committed?.hasOnlySecureContent ?? false }
    public internal(set) var webCanGoBack = false
    public internal(set) var webCanGoForward = false
    /// A failed main-frame load shown by the shell over the last committed page.
    public var pageError: PageError? {
        guard case .failed(let url, let failure) = page.overlay else { return nil }
        return .navigationFailed(url: url, code: failure.code, domain: failure.domain, description: failure.description)
    }
    /// The tab's web content process exited; the page needs a reload.
    public var isCrashed: Bool { if case .crashed = page.overlay { true } else { false } }
    /// Questions from this page waiting for an answer, oldest first.
    public private(set) var prompts: [PagePrompt] = []
    /// Pending URL for a tab whose web view has not been created yet.
    public var pendingURL: URL? { if case .noView(let pending, _) = page.lifecycle { pending } else { nil } }
    public var isClosed: Bool { page.lifecycle == .closed }
    /// Count of committed main-frame navigations, useful for "did this reload?" checks.
    public var committedNavigationCount: Int { page.commitCount }
    /// The URL of the document on screen, as of its last commit (or a same-document change of it).
    var committedURL: URL? { page.committed?.url }
    /// The site a row's icon stands for: where the page is going while a navigation is under way, so a
    /// saved icon shows from the start of the load, else the committed page.
    var iconURL: URL? { page.current?.target ?? url }

    /// The title before a web view exists: the node's, or the host of a blocked address.
    private var initialTitle = ""
    /// The title WebKit reports, shown only before the first commit.
    var webTitle = ""
    /// One token per `WKNavigation`, compared by identity; WebKit owns the objects, so keys are weak.
    private let tokens = NSMapTable<WKNavigation, TokenBox>(keyOptions: [.weakMemory, .objectPointerPersonality],
                                                            valueOptions: .strongMemory)
    var lastToken: UInt64 = 0
    /// The address a person typed (or completed) that this tab is about to load: its load's navigation
    /// counts as typed in the profile's site memory (`TokenBox.typed`).
    var typedTarget: URL?
    /// Chromium only: the shell's navigation waiting for Chromium to start it, and whether it is a typed address.
    var chromiumIssued: (typed: Bool, target: URL?)?
    /// Chromium only: the main-frame navigation under way, whether its commit counts as typed, and the address
    /// first asked for once a redirect has replaced it.
    var chromiumNavigation: (token: NavigationToken, typed: Bool, redirectedFrom: URL?)?
    /// The address that redirected to the committed document; nil when it opened with no redirect.
    var redirectedFrom: URL?
    /// Events raised while another is being reduced or its effects run (W8), delivered in order after it.
    private var pending: [PageEvent] = []
    private var isDraining = false
    /// What the host is told once the events in hand are reduced: everything, or the progress line alone.
    private enum Redraw: Comparable { case progress, all }
    private var pendingRedraw: Redraw?
    /// How long a committed page may go on loading without any progress before Loon stops its load. WebKit and
    /// Chromium give a request no time limit while its connection never connects, so a page whose blocking script
    /// waits on one would stay blank and loading for good; stopped, its progress line goes and Reload asks anew.
    static var stallLimit: Duration = .seconds(20)
    /// The navigation and progress the running stall watch started from, and the watch.
    private var stallWatch: (token: NavigationToken?, progress: Double, task: Task<Void, Never>)?
    /// The load the stall watch stopped, until the engine reports it ended: the stop is only asked for, and the
    /// page is looked at once it has ended.
    private var stallStopped: (token: NavigationToken?, commit: Int)?
    /// The commit whose document the stall watch stopped with nothing drawn.
    private var stalledBlankCommit: Int?
    /// The shown document's load was stopped for making no progress while it had drawn nothing, as a page whose
    /// head waits on a script does: the shell says so and offers Reload instead of a blank page. A new load or
    /// commit ends it.
    public var isStalledBlank: Bool {
        stalledBlankCommit == page.commitCount && page.current == nil && page.overlay == .none && !isClosed
    }
    /// How long a main-frame load may go with no answer from its site (no response, nothing committed) before its page
    /// area says so, and before Loon ends it. Neither engine ends a link click, a sent form or, on Chromium, almost any
    /// load to a site that takes the connection and never answers; WebKit ends only its own 60-second requests.
    static var noAnswerNotice: Duration = .seconds(10)
    static var noAnswerLimit: Duration = .seconds(60)
    /// What WebKit's own loads give up after: past `noAnswerLimit`, so Loon's clock ends both engines' waits at the
    /// same moment and with the same words.
    static var webKitRequestTimeout: TimeInterval {
        TimeInterval((noAnswerLimit + .seconds(30)).components.seconds)
    }
    /// Whether this page's load has waited on its site for `noAnswerNotice`, and what to end at `noAnswerLimit`.
    private var noAnswer = NoAnswerWatch()
    /// The timer for the watch's clock.
    private var noAnswerTimer: Task<Void, Never>?
    /// When the navigation being waited on began, redirects included, to say how long an engine waited when it gives up.
    private var noAnswerBegan: (token: NavigationToken?, at: SuspendingClock.Instant)?
    /// The site this page has waited on for `noAnswerNotice` with no answer: its page area says so, with Stop.
    var unansweredHost: String? { noAnswer.unansweredHost }
    /// WebKit only: the navigation whose main-frame response arrived, which answers it before it commits.
    private var answeredToken: NavigationToken?
    /// The newest main-frame request this page allowed sends a form (POST). Loon never ends such a load by itself,
    /// since a payment or a message may still be going through; its bar stays until the site answers or Stop.
    var mainFrameRequestSendsForm = false
    /// The committed document that last finished loading, for a background check to tell a settled page.
    var finishedDocument: Int?
    var iconAttemptedForDocument: Int?
    /// The committed document that last asked for a passkey without a click, which each may once.
    var passkeyAskedByItselfInDocument: Int?
    /// The page's own navigation became a download (T39): settle the tab once WebKit hands it over.
    var settlesWhenDownloadArrives = false
    private(set) lazy var passkeyOffer = PasskeyOffer(self)
    private(set) lazy var passwords = PagePasswords(self)
    /// A document of the page received text input since the main document committed, by key or not
    /// (`PageSleep.textInputScript`). The text is in no saved state, so the page must not sleep.
    var hasTextInputSinceCommit = false
    /// What each frame of the page running `PageMedia.script` (or the Chromium helper's media script) last
    /// reported, by the frame's identifier.
    fileprivate var mediaFrames: [String: MediaFrame] = [:]
    /// The first document this page loads waits for the person before it plays anything: its tab was closed with its
    /// video in the small window, and undo brings it back paused.
    var opensPaused = false
    /// The document shown is that one.
    fileprivate var waitsToPlay = false
    /// The site the page is muted on (its host), while it is muted; in memory only.
    private(set) var mutedSite: String?
    /// WebKit's last answer to `MediaWatch`: media of some kind plays.
    fileprivate(set) var webKitPlaying = false
    /// This document made sound no media element explains, which the script's mute cannot reach (Web Audio).
    fileprivate(set) var makesUnmutableSound = false
    /// Chromium heard this document while none of its elements sounded, so its Web Audio makes sound. A context that runs
    /// may play nothing, and Chromium does not say when a page falls silent.
    fileprivate var webAudioHeard = false
    /// When the page last started making sound: the strip shows the page that started most recently.
    fileprivate(set) var soundStarted: Date?
    fileprivate var wasPlayingSound = false
    fileprivate struct MediaShown: Equatable { var sound = false, muted = false, resumable = false, unmutable = false }
    fileprivate var lastMediaShown = MediaShown()
    /// Test seam: the camera and microphone states, since WebKit holds capture requests in hidden windows.
    var captureStateOverride: (camera: WKMediaCaptureState, microphone: WKMediaCaptureState)? {
        didSet { notify() }
    }
    /// Downloads this page started that may still be running.
    var startedDownloads: [DownloadCenter.Item] = []
    private final class TokenBox {
        let token: NavigationToken
        /// Issued for a typed address: only this navigation's own commit counts as typed, whatever other
        /// navigations start or commit meanwhile (W19). Redirects keep the navigation, and so the mark.
        var typed = false
        /// The address first asked for, once a redirect has replaced it as the navigation's target.
        var redirectedFrom: URL?
        init(_ token: NavigationToken) { self.token = token }
    }

    private var observations: [NSKeyValueObservation] = []
    /// Where a page-opened window's view comes from: the opener's engine made it, and the tab only takes it.
    enum PopupSource {
        /// WebKit requires the returned view to use exactly this configuration, which keeps the popup in the
        /// opener's profile and process group.
        case webkit(WKWebViewConfiguration)
        /// Chromium creates the page in the view the tab hands back, in the opener's profile.
        case chromium
    }
    private let popup: PopupSource?
    private var boostPage: BoostPage?
    /// Shrinks a page that cannot get as narrow as its room.
    private lazy var fitter = PageFitter(self)
    /// The fit each history entry's page was last shown at, for the entries that were shrunk (`PageFitter`).
    private let entryFits = NSMapTable<WKBackForwardListItem, FitBox>.weakToStrongObjects()
    /// This page's share of the ad and tracker blocker, created with a WebKit page's view. Chromium pages have
    /// no blocker yet.
    private(set) var contentRules: ContentBlocking.Page?
    /// Saved navigation state to restore when the web view is created.
    private var pendingSessionState: Data?
    /// Set for a tab with saved history. When that ends on another page than the pending address, as for a kept tab
    /// closed or deleted away from its home page, the address loads over it, so that page is one Back away.
    var loadsPendingOverRestoredHistory = false
    /// The back or forward entry `go(to:)` asked for, read by the `.goBack` or `.goForward` effect of that same send.
    private var historyTarget: WKBackForwardListItem?
    /// The "PageLoad" interval of the main-frame navigation under way, for measurement only.
    private var pageLoadInterval: FlowTrace.Interval?
    /// The navigation that interval measures: a superseded one's late callback must not end it.
    private var pageLoadNavigation: WKNavigation?

    /// - Parameter sessionState: WebKit interaction state saved for this node, restored
    ///   (with its back/forward list) instead of a fresh load of `url`.
    init(nodeID: NodeID, context: BrowserContext, url: URL? = nil, title: String = "", sessionState: Data? = nil) {
        self.nodeID = nodeID
        self.context = context
        self.popup = nil
        super.init()
        guard let url, !Self.isBlankURL(url) else { return }
        if let message = AddressInput.blockedPortMessage(for: url) {
            initialTitle = url.host() ?? ""
            send(.navigateBlocked(url, WebKitPage.blockedFailure(url, message)))
        } else {
            page = PageLifecycle.unloaded(pending: url, restoresSession: sessionState != nil)
            initialTitle = title.isEmpty ? (url.host() ?? url.absoluteString) : title
            pendingSessionState = sessionState
        }
    }

    /// A tab for a page-opened window, whose view the opener's engine fills.
    init(nodeID: NodeID, context: BrowserContext, popup: PopupSource) {
        self.nodeID = nodeID
        self.context = context
        self.popup = popup
        super.init()
    }

    static func isBlankURL(_ url: URL?) -> Bool { url == nil || url?.absoluteString == "about:blank" }
    static let blank = URL(string: "about:blank")!

    /// WebKit's saved navigation state for this page without what was typed or sent in its forms
    /// (`SavedPageHistory`), if it has one to save. It embeds every history URL, so a history that includes userinfo is
    /// not saved at all, and a page that never committed (a navigation that became a download) has none to save.
    var sessionStateData: Data? {
        // Chromium's saved navigation state cannot be handed back to it, so a Chromium page keeps none: it comes
        // back at its node's address, without its history.
        guard engine == .webkit, !historyHoldsUserInfo, webView?.backForwardList.currentItem != nil else { return nil }
        let list = webView?.backForwardList
        let entries = (list?.backList ?? []) + [list?.currentItem].compactMap { $0 } + (list?.forwardList ?? [])
        var fits: [Int: SavedPageHistory.Fit] = [:]
        for (index, item) in entries.enumerated() { fits[index] = entryFits.object(forKey: item)?.fit }
        return (webView?.interactionState as? Data).flatMap { SavedPageHistory.withoutFormText($0, fits: fits) }
    }

    private final class FitBox {
        let fit: SavedPageHistory.Fit
        init(_ fit: SavedPageHistory.Fit) { self.fit = fit }
    }

    /// Keeps the current entry's fit as its page shows it, for Back, Forward and a page that sleeps.
    private func noteFit() {
        guard let item = webView?.backForwardList.currentItem else { return }
        if page.fit < 1, let needed = fitter.needed {
            entryFits.setObject(FitBox(.init(zoom: page.fit, needed: needed)), forKey: item)
        } else {
            entryFits.removeObject(forKey: item)
        }
    }

    /// Shows a page Back or Forward just brought back at `fit` instead of the zoom it shows, `shown`, at the same place.
    /// WebKit scrolls such a page to its entry's place, recorded in `fit`'s points, in whatever zoom it shows then, and
    /// can do so before Loon hears of the commit, as when the page comes back from memory; a zoom change keeps the
    /// page's own scroll position. So where WebKit has already scrolled it, it moves on by the zoom's change. The two
    /// scripts and the zoom reach the page in the order they are sent: the first reads the page as WebKit left it.
    func showRestoredPage(at fit: Double, from shown: Double, setFit: () -> Void) {
        let run = { (script: String) in
            self.webView?.evaluateJavaScript("{ \(script) }", in: nil, in: .defaultClient, completionHandler: nil)
        }
        run("globalThis.__loonRestoredScroll = scrollY;")
        setFit()
        run("""
            const y = globalThis.__loonRestoredScroll;
            delete globalThis.__loonRestoredScroll;
            if (y > 0) scrollTo(scrollX, Math.round(y * \(shown) / \(fit)));
            """)
    }

    /// Whether the current page or any back/forward entry has a `user:password@` URL.
    var historyHoldsUserInfo: Bool {
        if let browser = chromiumView?.browser {
            return browser.url.flatMap(URL.init(string:))?.hasUserInfo == true || browser.historyHoldsUserInfo
        }
        guard let webView else { return false }
        let list = webView.backForwardList
        let entries = list.backList + [list.currentItem].compactMap { $0 } + list.forwardList
        return webView.url?.hasUserInfo == true
            || entries.contains { $0.url.hasUserInfo || $0.initialURL.hasUserInfo }
    }

    /// Whether a download this page started is still running.
    var hasDownloadInProgress: Bool { startedDownloads.contains { $0.state == .inProgress } }

    /// Whether this tab has ever shown a page, in this session or from restored history.
    var hasShownPage: Bool {
        committedNavigationCount > 0 || webView?.backForwardList.currentItem != nil
    }

    public var displayTitle: String {
        if !title.isEmpty { return title }
        if let url = url ?? pendingURL, url.absoluteString != "about:blank" {
            return url.host() ?? url.absoluteString
        }
        if let appName, !appName.isEmpty { return appName }
        return "New Tab"
    }

    public var canGoBack: Bool { pageError != nil || webCanGoBack }
    public var canGoForward: Bool { pageError == nil && webCanGoForward }
    /// A tab with nothing loaded yet shows the start view.
    public var isBlank: Bool { !hasPageView && pendingURL == nil }
    /// This web app's own address gave a download, so it has no page to show; it shows the start
    /// view, saying so, until it loads something again.
    var hasNoPage: Bool { page.overlay == .noPage }

    public var addressDisplay: AddressDisplay {
        let url = PageLifecycle.addressURL(page)
        if case .failed = page.overlay, let url {
            var display = AddressDisplay.make(url: url, hasOnlySecureContent: false)
            if ![.local, .loopback].contains(display.security) { display.security = .notSecure }
            return display
        }
        return AddressDisplay.make(url: url, hasOnlySecureContent: hasOnlySecureContent)
    }

    /// Creates the page view on first use: an unloaded tab starts its pending load or restore, a popup or
    /// an extension's blank page goes live with nothing loading. Nil for a closed tab, and for a Chromium page
    /// whose engine could not start (`chromiumError` says why).
    @discardableResult
    func ensurePage(initialZoomFor popupURL: URL? = nil) -> (any PageView)? {
        if let pageView { return pageView }
        if case .noView(let pending?, _) = page.lifecycle {
            send(.show(rememberedZoom: rememberedZoom(for: pending)))
        } else {
            send(.attachView(rememberedZoom: rememberedZoom(for: popupURL)))
        }
        assert(hasPageView || isClosed || isDraining || chromiumError != nil, "a live tab has a page view")
        return pageView
    }

    /// The WebKit view, created on first use as `ensurePage` does; nil for a Chromium page.
    @discardableResult
    func ensureWebView(initialZoomFor popupURL: URL? = nil) -> WKWebView? {
        ensurePage(initialZoomFor: popupURL) as? WKWebView
    }

    /// Why this Chromium page has no view: its engine did not start.
    private(set) var chromiumError: String?

    private func makePageView() {
        guard engine == .chromium else { return makeWebView() }
        let view: ChromiumPageView?
        if case .chromium = popup {
            view = ChromiumPageView(popupTab: self)
        } else {
            view = ChromiumPageView(tab: self)
        }
        guard let view else {
            chromiumError = ChromiumEngine.startError ?? "Chromium did not start."
            return
        }
        chromiumView = view
        view.onWidthChange = { [weak self] in self?.fitter.roomChanged() }
        host?.tabDidCreateWebView(self)
    }

    private func makeWebView() {
        let configuration: WKWebViewConfiguration
        if case .webkit(let popupConfiguration) = popup {
            configuration = popupConfiguration
            // WebKit hands a popup its opener's configuration, controller included; the popup's site is its own.
            configuration.userContentController = context.profile.makeUserContentController()
        } else {
            configuration = context.profile.makeConfiguration()
        }
        contentRules = context.contentBlocking?.page(configuration.userContentController, in: context.profile.id,
                                                     allows: context.adsAllowed)
        contentRules?.show(page.current?.target)
        let webViewCreate = FlowTrace.begin("WebViewCreate")
        defer { FlowTrace.end(webViewCreate) }
        let webView = PageWebView(frame: .zero, configuration: configuration)
        if let library = context.boostLibrary {
            boostPage = BoostPage(webView, library: library, profile: context.profile)
            boostPage?.show(page.current?.target)
        }
        webView.onWidthChange = { [weak self] in self?.fitter.roomChanged() }
        webView.onTextInput = { [weak self] in self?.hasTextInputSinceCommit = true }
        webView.onPasswordInput = { [weak self] host in self?.passkeyOffer.signInStarted(on: host) }
        webView.onMediaMessage = { [weak self, weak webView] frame, body, info in
            guard let self, let webView, webView === self.webView else { return nil }
            return self.mediaMessage(from: frame, body, info)
        }
        webView.linkMenuPlaces = { [weak self] in
            guard let self, let host = self.host else { return [] }
            return host.linkMenuPlaces(for: self)
        }
        webView.onOpenLink = { [weak self] link, place in self?.open(link, in: place) }
        webView.onSearch = { [weak self] url in
            guard let self else { return }
            host?.tab(self, openInNewTab: url, activate: true)
        }
        webView.searchInput = { [weak self] in self?.context.addressInput }
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.isInspectable = true
        self.webView = webView
        observe(webView)
        if configuration.webExtensionController != nil {
            extensionTab = ExtensionTab(webView: webView)
        }
        host?.tabDidCreateWebView(self)
    }

    private func observe(_ webView: WKWebView) {
        func watch<Value>(_ keyPath: KeyPath<WKWebView, Value>,
                          _ event: @escaping @MainActor (BrowserTab, WKWebView) -> Void) -> NSKeyValueObservation {
            webView.observe(keyPath, options: []) { [weak self] observed, _ in
                MainActor.assumeIsolated {
                    guard let self, observed === self.webView else { return }
                    event(self, observed)
                }
            }
        }
        (webView as? PageWebView)?.onFullScreenReturn = { [weak self] in
            guard let self else { return }
            host?.tabFullScreenDidChange(self)
            context.smallVideo?.viewDidChange()
        }
        observations = [
            watch(\.title) { tab, webView in
                tab.webTitle = webView.title ?? ""
                tab.send(.titleChanged(webView.title ?? "", loading: webView.isLoading))
            },
            watch(\.url) { tab, webView in tab.send(.urlChanged(webView.url, loading: webView.isLoading)) },
            watch(\.isLoading) { tab, webView in tab.send(.loadingChanged(webView.isLoading)) },
            watch(\.estimatedProgress) { tab, webView in tab.send(.progressChanged(webView.estimatedProgress)) },
            watch(\.hasOnlySecureContent) { tab, webView in tab.send(.secureContentChanged(webView.hasOnlySecureContent)) },
            watch(\.canGoBack) { tab, webView in tab.webCanGoBack = webView.canGoBack; tab.redrawSoon() },
            watch(\.canGoForward) { tab, webView in tab.webCanGoForward = webView.canGoForward; tab.redrawSoon() },
            watch(\.cameraCaptureState) { tab, _ in tab.redrawSoon() },
            watch(\.microphoneCaptureState) { tab, _ in tab.redrawSoon() },
            watch(\.isSounding) { tab, webView in
                if webView.isSounding, tab.smallVideoFrame == nil { tab.sendMedia("look") }
                tab.mediaChanged()
            },
            watch(\.fullscreenState) { tab, webView in
                if webView.fullscreenState == .enteringFullscreen { (webView as? PageWebView)?.fillFullScreenWindow() }
                tab.host?.tabFullScreenDidChange(tab)
                tab.context.smallVideo?.viewDidChange()
            },
        ]
    }

    /// Whether `host` is `scope` or one of its subdomains, ignoring a leading "www.".
    static func host(_ host: String?, isWithin scope: String) -> Bool {
        func bare(_ text: String) -> String {
            let lower = text.lowercased()
            return lower.hasPrefix("www.") ? String(lower.dropFirst(4)) : lower
        }
        guard let host else { return false }
        let h = bare(host), s = bare(scope)
        return h == s || h.hasSuffix("." + s)
    }

    func notify() {
        guard !isClosed else { return }
        host?.tabDidChange(self)
    }

    func redrawSoon() { if isDraining { pendingRedraw = .all } else { notify() } }

    // MARK: The page lifecycle

    /// The page shows the document it last committed, finished or still loading its subresources, with no
    /// other navigation under way and no error or crash: the only state in which it may look for its icon,
    /// and the one whose return starts a look again. The look itself waits for the document's head.
    var showsCommittedDocument: Bool {
        !isClosed && !isCrashed && pageError == nil && committedNavigationCount > 0
            && (page.current == nil || page.current?.phase == .committed)
    }

    /// Reduces one event, runs its effects in order, then every event they raised, then tells the host
    /// once. An event raised meanwhile (a KVO change inside `load()`, a callback inside `stopLoading()`)
    /// waits its turn, except a shell call's own navigation, which the core learns first (`issue`).
    func send(_ event: PageEvent) {
        pending.append(event)
        guard !isDraining else { return }
        isDraining = true
        let couldShowIcon = showsCommittedDocument
        // Each URL is read again at most once per drain: if the core and `urlToReread` ever disagree on
        // what a same-document change is, the drain still ends.
        var reread: URL?
        var rereadTitle: String?
        while !pending.isEmpty {
            let event = pending.removeFirst()
            let (next, effects) = PageLifecycle.reduce(page, event)
            page = next
            for effect in effects { run(effect) }
            switch event {
            case .fit, .didCommit: noteFit()
            default: break
            }
            if pending.isEmpty, let url = urlToReread(), url != reread {
                reread = url
                pending.append(.urlChanged(url, loading: false))
            } else if pending.isEmpty, let title = titleToReread(), title != rereadTitle {
                rereadTitle = title
                pending.append(.titleChanged(title, loading: false))
            }
        }
        isDraining = false
        watchForStall()
        watchForNoAnswer()
        fitter.follow()
        passwords.pageChanged()
        passkeyOffer.pageChanged()
        // An icon read belongs to the document that named it; a page change can end that document.
        context.favoriteIcons.stopStaleShellReads()
        // A commit starts the document's icon look, which reads once the head is parsed rather than waiting
        // for slow images to finish the page. A navigation stopped before it committed, or Back past one
        // that failed, shows the earlier document again and starts a look for it the same way.
        if !couldShowIcon, showsCommittedDocument { context.documentMayShowIcon(self) }
        let redraw = pendingRedraw
        pendingRedraw = nil
        switch redraw {
        case .all: notify()
        case .progress: if !isClosed { host?.tabProgressDidChange(self) }
        case nil: break
        }
    }

    /// Starts the stall watch again whenever a committed page's load moves on, and ends it once the load ends; a load
    /// it stopped is then looked at for having drawn nothing.
    private func watchForStall() {
        guard !isClosed, let current = page.current, current.phase == .committed else {
            stallWatch?.task.cancel()
            stallWatch = nil
            if let stopped = stallStopped, page.current == nil {
                stallStopped = nil
                guard stopped.commit == page.commitCount else { return }
                Task { @MainActor [weak self] in await self?.noteIfStalledBlank(stopped.commit) }
            }
            return
        }
        if let stopped = stallStopped, stopped.token != current.token { stallStopped = nil }
        let progress = page.progress
        if let stallWatch, stallWatch.token == current.token, stallWatch.progress == progress { return }
        stallWatch?.task.cancel()
        stallWatch = (current.token, progress, Task { @MainActor [weak self] in
            // Time the Mac sleeps does not count, so a load caught by sleep is not stopped the moment the Mac wakes,
            // before the network is back.
            guard (try? await Task.sleep(for: Self.stallLimit, clock: .suspending)) != nil, let self, !self.isClosed,
                  let now = self.page.current, now.phase == .committed, now.token == current.token,
                  self.page.progress == progress else { return }
            FlowTrace.event("PageLoadStalled")
            self.stallStopped = (current.token, self.page.commitCount)
            self.stopLoading()
        })
    }

    /// Follows the page with the no-answer watch after every change, and times each new wait: the page area says the
    /// site hasn't answered at `noAnswerNotice`, and Loon ends the load at `noAnswerLimit`.
    private func watchForNoAnswer() {
        let host = noAnswer.unansweredHost
        timeNoAnswer(noAnswer.follow(page, answered: answeredToken))
        unansweredHostChanged(from: host)
    }

    /// A server redirect of the main-frame navigation `token`, which the core has just been told of: the count starts
    /// again.
    func mainFrameRedirected(_ token: NavigationToken?) {
        guard token == page.current?.token else { return }
        let host = noAnswer.unansweredHost
        timeNoAnswer(noAnswer.redirected(page, answered: answeredToken))
        unansweredHostChanged(from: host)
    }

    private func timeNoAnswer(_ effect: NoAnswerWatch.Effect?) {
        guard let wait = noAnswer.wait else {
            noAnswerTimer?.cancel()
            noAnswerTimer = nil
            noAnswerBegan = nil
            return
        }
        // The shell's own load learns its token after the drain that started it; it began when it was asked for.
        if noAnswerBegan?.token == nil, wait.token != nil, effect == nil { noAnswerBegan?.token = wait.token }
        guard case .startClock(let clock) = effect else { return }
        // A redirect keeps its navigation's start; a new navigation, or the shell's own still unnamed, starts now.
        if wait.token == nil || noAnswerBegan?.token != wait.token {
            noAnswerBegan = (wait.token, SuspendingClock.now)
        }
        noAnswerTimer?.cancel()
        noAnswerTimer = Task { @MainActor [weak self] in
            // Time the Mac sleeps does not count, as for the stall watch: a wait caught by sleep is not ended the moment
            // the Mac wakes, before the network is back.
            guard (try? await Task.sleep(for: Self.noAnswerNotice, clock: .suspending)) != nil, let self else { return }
            self.noAnswer.noticeDue(clock: clock)
            self.unansweredHostChanged(from: nil)
            guard (try? await Task.sleep(for: Self.noAnswerLimit - Self.noAnswerNotice, clock: .suspending)) != nil,
                  case .endLoad(let target) = self.noAnswer.limitDue(clock: clock, sendsForm: self.mainFrameRequestSendsForm)
            else { return }
            FlowTrace.event("PageLoadUnanswered")
            let url = target ?? self.committedURL ?? Self.blank
            self.send(.navigateBlocked(url, Self.noAnswerFailure(url, waited: Self.noAnswerLimit)))
        }
    }

    private func unansweredHostChanged(from host: String?) {
        guard noAnswer.unansweredHost != host else { return }
        if isDraining { pendingRedraw = .all } else { notify() }
    }

    /// A main-frame response arrived for the navigation `token`: the site answered.
    func mainFrameAnswered(_ token: NavigationToken?) {
        guard let token, token == page.current?.token else { return }
        answeredToken = token
        watchForNoAnswer()
    }

    /// The failure a load that never answered ends with, whether Loon or its engine ended it, saying how long it waited
    /// when that is known.
    static func noAnswerFailure(_ url: URL?, waited: Duration?) -> PageFailure {
        let seconds = waited.map { max(1, Int($0.components.seconds)) }
        let waitedText = seconds.map { "Loon waited \($0) second\($0 == 1 ? "" : "s"). " } ?? ""
        return PageFailure(kind: .other, url: url, code: NSURLErrorTimedOut, domain: NSURLErrorDomain,
                           description: waitedText + "The site may be down or busy.")
    }

    /// Whether an engine's error says it gave up waiting for the site: WebKit's NSURLErrorTimedOut, Chromium's
    /// ERR_TIMED_OUT and ERR_CONNECTION_TIMED_OUT.
    static func isTimeOut(code: Int, domain: String) -> Bool {
        domain == NSURLErrorDomain ? code == NSURLErrorTimedOut : domain == "Chromium" && [-7, -118].contains(code)
    }

    /// An engine's time-out of the load being waited on, in Loon's words.
    func inLoonWords(_ failure: PageFailure, of token: NavigationToken?) -> PageFailure {
        guard Self.isTimeOut(code: failure.code, domain: failure.domain) else { return failure }
        let waited = noAnswerBegan.flatMap { $0.token == token ? SuspendingClock.now - $0.at : nil }
        var said = Self.noAnswerFailure(failure.url ?? page.current?.target, waited: waited)
        said.code = failure.code
        said.domain = failure.domain
        return said
    }

    /// After a stalled load is stopped: whether its document drew nothing a person can use, no text and no
    /// picture, field or frame. A parser stopped in the head leaves no body at all.
    private func noteIfStalledBlank(_ commit: Int) async {
        guard page.current == nil, page.commitCount == commit, let view = pageView else { return }
        let script = """
            const body = document.body;
            return !body || (body.innerText.trim() === '' && !body.querySelector('img, svg, canvas, video, iframe, input, button, textarea, select'));
            """
        guard (try? await view.runScript(script, arguments: [:])) as? Bool == true,
              !isClosed, page.commitCount == commit, page.current == nil else { return }
        stalledBlankCommit = commit
        notify()
    }

    /// Once nothing is in flight and the view is idle, the URL it shows if that is not the committed one.
    /// A navigation WebKit ended without a callback that names it leaves the view on its own document's
    /// URL: a same-document history step (W18), or a same-document change made while another navigation
    /// was provisional (T45 ignored it then). Read again now, it is taken as the same-document change it is.
    private func urlToReread() -> URL? {
        guard page.lifecycle == .live, page.current == nil, page.overlay == .none, let committed = page.committed,
              hasPageView, !engineIsLoading, let url = engineURL, url != committed.url, url != page.announced
        else { return nil }
        return url
    }

    /// As `urlToReread`, for the title: a change the committed document made while another navigation
    /// was provisional (T42 ignored it then) is taken once that navigation ends without committing.
    private func titleToReread() -> String? {
        guard page.lifecycle == .live, page.current == nil, page.overlay == .none, let committed = page.committed,
              hasPageView, !engineIsLoading, engineURL == committed.url, let title = engineTitle,
              !title.isEmpty, title != committed.title
        else { return nil }
        return title
    }

    private func run(_ effect: PageEffect) {
        switch effect {
        case .createWebView(let initialZoom):
            makePageView()
            if let initialZoom { setEngineZoom(initialZoom) }
        case .load(let url):
            if let message = AddressInput.blockedPortMessage(for: url) {
                pending.insert(.navigateBlocked(url, WebKitPage.blockedFailure(url, message)), at: 0)
            } else {
                issue(.load(url), typedURL: url)
            }
        case .restoreSession:
            var restoredHistory = false, fit: SavedPageHistory.Fit?
            if let data = pendingSessionState, let webView {
                pendingSessionState = nil
                // Set before the history, so WebKit scrolls the page in the zoom its saved scroll was recorded in.
                fit = page.zoom == 1 ? SavedPageHistory.fit(of: data) : nil
                if let fit { setEngineZoom(fit.zoom) }
                webView.interactionState = data
                let list = webView.backForwardList
                let entries = list.backList + [list.currentItem].compactMap { $0 } + list.forwardList
                for (index, fit) in SavedPageHistory.fits(of: data) where entries.indices.contains(index) {
                    entryFits.setObject(FitBox(fit), forKey: entries[index])
                }
                restoredHistory = true
            }
            // The restored history's current entry is already loading; a load issued now replaces it before it
            // commits, so only the home page is added to the history.
            let restoredElsewhere = loadsPendingOverRestoredHistory && engineURL != page.current?.target
            loadsPendingOverRestoredHistory = false
            if engineURL == nil || restoredElsewhere, let target = page.current?.target {
                if fit != nil { setEngineZoom(page.shownZoom) }
                issue(.load(target), typedURL: target)
            } else {
                pending.insert(.issued(nil), at: 0)
                if restoredHistory { fitter.historyRestored(fit) }
            }
        case .reload: issue(.reload)
        case .goBack: issue(.goBack)
        case .goForward: issue(.goForward)
        case .stopLoading:
            webView?.stopLoading()
            chromiumView?.browser?.stopLoading()
        case .setZoom(let zoom): setEngineZoom(zoom)
        case .rememberZoom(let site, let zoom): context.rememberZoom(site, zoom, self)
        case .record(let url, let title):
            context.record(self, url, title)
            context.retitleHistory(url, title)
        case .scheduleSessionSave:
            break  // the .redraw that follows tells the host, which saves a settled page soon
        case .dismissPrompts: dismissPrompts()
        case .settleDownloadOnly:
            // WebKit hands the download over only after the policy answer; the tab may close once it has.
            settlesWhenDownloadArrives = true
        case .releaseWebView:
            context.smallVideo?.gone(self)
            observations.removeAll()
            // WebKit lets go of the view later, after a full screen slide for one; until then it plays nothing.
            webView?.setAllMediaPlaybackSuspended(true, completionHandler: nil)
            webView?.navigationDelegate = nil
            webView?.uiDelegate = nil
            (webView as? PageWebView)?.removeOnceOutOfFullScreen()
            webView = nil
            boostPage = nil
            contentRules = nil
            chromiumView?.close()
            chromiumView = nil
            chromiumIssued = nil
            chromiumNavigation = nil
            extensionTab = nil
            host = nil
            mediaFrames = [:]
            webKitPlaying = false
            makesUnmutableSound = false
        case .redraw: pendingRedraw = .all
        case .redrawProgress: pendingRedraw = max(pendingRedraw ?? .progress, .progress)
        }
    }

    /// A navigation the shell starts.
    enum ShellNavigation { case load(URL), reload, goBack, goForward }

    /// Runs a shell navigation and tells the core its navigation before any event raised inside the
    /// call. If WebKit is not loading once it returns, nothing started (a same-document step).
    private func issue(_ call: ShellNavigation, typedURL: URL? = nil) {
        if let chromiumView {
            pending.insert(contentsOf: issueOnChromium(chromiumView, call, typedURL: typedURL), at: 0)
            return
        }
        guard let webView else { return }
        // A page that is loaded again is scrolled to its entry's place in the zoom it shows then, so it starts at the fit
        // it was left at.
        let entry: WKBackForwardListItem? = switch call {
        case .goBack: historyTarget ?? webView.backForwardList.backItem
        case .goForward: historyTarget ?? webView.backForwardList.forwardItem
        default: nil
        }
        if let entry, let fit = entryFits.object(forKey: entry)?.fit { fitter.returning(to: entry.url, at: fit) }
        let navigation: WKNavigation? = switch call {
        case .load(let url): webView.load(URLRequest(url: url, timeoutInterval: Self.webKitRequestTimeout))
        case .reload: webView.reload()
        // A history list choice goes to its item in one step; the core already saw it as a Back or Forward.
        case .goBack: historyTarget.map(webView.go(to:)) ?? webView.goBack()
        case .goForward: historyTarget.map(webView.go(to:)) ?? webView.goForward()
        }
        let issued = token(for: navigation)
        if let typedURL, typedURL == typedTarget, let navigation {
            tokens.object(forKey: navigation)?.typed = true
            typedTarget = nil
        }
        var front: [PageEvent] = [.issued(issued)]
        if !webView.isLoading { front.append(.loadingChanged(false)) }
        pending.insert(contentsOf: front, at: 0)
    }

    func token(for navigation: WKNavigation?) -> NavigationToken? {
        guard let navigation else { return nil }
        if let box = tokens.object(forKey: navigation) { return box.token }
        lastToken += 1
        let token = NavigationToken(lastToken)
        tokens.setObject(TokenBox(token), forKey: navigation)
        return token
    }

    func rememberedZoom(for url: URL?) -> Double? {
        PageZoom.site(of: url).flatMap { context.rememberedZoom($0) }
    }

    // MARK: Commands

    /// Loads `url`; `typed` when a person typed or completed it, so its commit counts as typed.
    public func load(_ url: URL, typed: Bool = false) {
        guard !isClosed else { return }
        typedTarget = typed ? url : nil
        if let message = AddressInput.blockedPortMessage(for: url) {
            if !hasPageView { initialTitle = url.host() ?? "" }
            send(.navigateBlocked(url, WebKitPage.blockedFailure(url, message)))
        } else {
            send(.navigate(url, rememberedZoom: rememberedZoom(for: url)))
        }
    }

    public func goBack() {
        if case .failed = page.overlay {
            // Dismissing the error reveals the page that is still committed underneath. Chromium keeps its
            // own error page in the history instead, so it steps back past it.
            if let browser = chromiumView?.browser, browser.canGoBack, let committed = page.committed?.url,
               engineURL != committed {
                browser.goBack()
            }
            send(.goBack(to: page.committed?.url ?? Self.blank))
            return
        }
        if let url = engineBackURL { send(.goBack(to: url)) }
    }

    public func goForward() {
        if let url = engineForwardURL { send(.goForward(to: url)) }
    }

    /// The pages Back reaches, nearest first.
    var backHistory: [WKBackForwardListItem] { webView?.backForwardList.backList.reversed() ?? [] }
    /// The pages Forward reaches, nearest first.
    var forwardHistory: [WKBackForwardListItem] { webView?.backForwardList.forwardList ?? [] }

    /// Goes straight to `item` of this page's back or forward list, as Back or Forward pressed that many times
    /// would, in one navigation.
    func go(to item: WKBackForwardListItem) {
        guard let list = webView?.backForwardList else { return }
        let isBack = list.backList.contains(item)
        guard isBack || list.forwardList.contains(item) else { return }
        // The core sees an ordinary Back or Forward to the item's address; only the call WebKit gets differs.
        historyTarget = item
        send(isBack ? .goBack(to: item.url) : .goForward(to: item.url))
        historyTarget = nil
    }

    public func reload() {
        // Try Again on a blocked address explains it again, without creating a view to load nothing in.
        if case .failed(let url?, _) = page.overlay, let message = AddressInput.blockedPortMessage(for: url) {
            send(.navigateBlocked(url, WebKitPage.blockedFailure(url, message)))
            return
        }
        send(.reload)
    }

    public func stopLoading() { send(.stop) }

    /// Shows the page at `zoom`; for a committed web page it is remembered for its site.
    func setZoom(_ zoom: Double) { send(.zoom(zoom)) }

    /// Shows the zoom another page of this site chose (nil: actual size), without remembering it again.
    func followSiteZoom(_ zoom: Double?) { send(.siteZoomChanged(zoom)) }

    /// Releases the web view and dismisses every pending page question.
    func close() {
        guard !isClosed else { return }
        endPageLoad(.closed)
        send(.close)
    }

    // MARK: Prompts

    func enqueue(_ prompt: PagePrompt) {
        if context.promptPolicy == .denyAll {
            prompt.resolve(prompt.safeDefault)
            return
        }
        prompts.append(prompt)
        notify()
    }

    /// Answers a prompt shown for this tab.
    public func answer(_ prompt: PagePrompt, with response: PagePrompt.Response) {
        prompt.resolve(response)
        prompts.removeAll { $0 === prompt }
        notify()
    }

    private func dismissPrompts() {
        let pending = prompts
        prompts.removeAll()
        // Not the person's answer, so a permission is refused without remembering a denial (D05).
        for prompt in pending { prompt.resolve(.dismissed) }
        PasskeyCenter.shared.cancelAll(from: self)
    }

    var topOrigin: SiteOrigin? { SiteOrigin(url: engineURL) }

    // MARK: Remembered camera and microphone answers

    /// What the profile's remembered answers for the shown page's site say to a camera or microphone request before
    /// anyone is asked: false when the site blocks anything it asks for, which covers frames of other sites embedded
    /// in it too; true when the page's own site asks and allows everything it asks for; nil to ask.
    func rememberedMediaAnswer(top: SiteOrigin?, requester: SiteOrigin, permission: MediaPermission) -> Bool? {
        guard let site = PageZoom.site(of: top?.url) else { return nil }
        let answers = permission.capabilities.map { context.sitePermission($0, site) }
        if answers.contains(.block) { return false }
        // An Allow is for the site the person sees, never for another site's frame inside it.
        if requester == top, answers.allSatisfy({ $0 == .allow }) { return true }
        return nil
    }

    /// What Remember for This Site keeps, offered when the page's own site asks: the answer, for each capability asked
    /// for that the site still asks about, so an earlier Allow or Block made for one of them stays.
    func mediaAnswerMemory(top: SiteOrigin?, requester: SiteOrigin,
                           permission: MediaPermission) -> ((PagePrompt.Response) -> Void)? {
        guard requester == top, let site = PageZoom.site(of: top?.url) else { return nil }
        return { [weak self] response in
            guard let context = self?.context else { return }
            for capability in permission.capabilities where context.sitePermission(capability, site) == .ask {
                context.rememberSitePermission(response == .allow ? .allow : .block, capability, site)
            }
        }
    }
}

// MARK: - Sound and video

extension BrowserTab {
    /// One frame `PageMedia.script` runs in: where to send commands, and what it last reported. A Chromium frame is
    /// reached by its identifier alone.
    struct MediaFrame {
        var info: WKFrameInfo?
        var report = PageMedia.Report()
        /// Its index in each window above it, from the page down, as it greeted.
        var path: [Int]?
        /// Where each frame around this one is in the next, from the page down; nil until all have answered.
        var outerPlaces: [CGRect]? = []
        var outerPath: [Int] = []
    }

    /// Whether the page is muted: its engine silences every sound of it. Without `WKWebView.answersSound`, Loon mutes the
    /// page's audio and video elements, and Web Audio keeps playing (`makesUnmutableSound`).
    var isMuted: Bool { mutedSite != nil }

    /// A media element of the page is playing, with sound or without.
    var mediaElementsPlaying: Bool { mediaFrames.values.contains { $0.report.playing } }

    /// A media element of the page plays with its sound on, or muted by Loon.
    private var mediaElementsAudible: Bool { mediaFrames.values.contains { $0.report.audible } }

    /// The page makes sound, or would if it were not muted. WebKit says so itself; a Chromium page's elements and Web
    /// Audio do. Without `WKWebView.answersSound`, an element plays with its sound on, or WebKit says media plays while no
    /// element does.
    var playsSound: Bool {
        if let webView, WKWebView.answersSound { return webView.isSounding }
        return mediaElementsAudible || (webKitPlaying && !mediaElementsPlaying)
            || (webAudioHeard && chromiumView?.browser?.webAudioRunning == true)
    }

    /// The page plays sound or uses the camera or microphone, so Clear and the idle sweep leave it open. A clip
    /// waiting for its next part, and any Web Audio that runs on Chromium, count too: either may sound at any moment.
    var isUsingMedia: Bool {
        playsSound || mediaElementsAudible || chromiumView?.browser?.webAudioRunning == true
            || cameraCaptureState != .none || microphoneCaptureState != .none
    }

    /// Loon paused elements of the page that Play can start again.
    var canResumeMedia: Bool { mediaFrames.values.contains { $0.report.resumable } }

    var cameraCaptureState: WKMediaCaptureState {
        captureStateOverride?.camera ?? webView?.cameraCaptureState ?? chromiumView?.cameraCaptureState ?? .none
    }
    var microphoneCaptureState: WKMediaCaptureState {
        captureStateOverride?.microphone ?? webView?.microphoneCaptureState ?? chromiumView?.microphoneCaptureState ?? .none
    }

    /// Mutes or unmutes the page. A mute lasts through the page's navigations within its site, ends on a page of another
    /// site, and is kept in memory only.
    func setMuted(_ muted: Bool) {
        guard muted != isMuted else { return }
        mutedSite = muted ? (committedURL?.host() ?? engineURL?.host() ?? "") : nil
        muteEngine()
        mediaChanged()
    }

    private func muteEngine() {
        if let browser = chromiumView?.browser {
            browser.audioMuted = isMuted
        } else if WKWebView.answersSound {
            webView?.isSoundMuted = isMuted
        } else {
            sendMedia(isMuted ? "mute" : "unmute")
        }
    }

    /// Pauses every element that plays, which Play starts again, and asks WebKit to pause the rest, Web Audio included.
    /// (Chromium has no way to pause a page's Web Audio from outside it.)
    func pauseMedia() {
        sendMedia("pause")
        webView?.pauseAllMediaPlayback(completionHandler: nil)
        webKitPlaying = false
        // Once silent, a page out of view runs its timers late, and its frames report from a timer, so the strip would
        // keep showing Pause for seconds. Until they report, what played counts as paused by Loon.
        for (frame, media) in mediaFrames where media.report.playing {
            mediaFrames[frame]?.report = PageMedia.Report(resumable: true)
        }
        mediaChanged()
    }

    /// Plays again what `pauseMedia` paused.
    func resumeMedia() { sendMedia("play") }

    private func sendMedia(_ command: String) {
        if let browser = chromiumView?.browser {
            for frame in mediaFrames.keys { browser.sendMediaCommand(command, toFrame: frame) }
            return
        }
        guard let webView else { return }
        for frame in mediaFrames.values {
            guard let info = frame.info else { continue }
            webView.callAsyncJavaScript("return window.__loonMedia && window.__loonMedia(command)", arguments: ["command": command],
                                        in: info, in: PageMedia.world, completionHandler: nil)
        }
    }

    // MARK: The small window

    /// The largest video that may go to the small window as the page leaves view, and its place as shares of the page. A
    /// muted page and one using the camera or microphone keep theirs.
    var smallVideo: (area: Double, place: CGRect)? {
        guard !isClosed, !isCrashed, !isMuted, cameraCaptureState == .none, microphoneCaptureState == .none else { return nil }
        guard let frame = smallVideoFrame, let video = frame.report.video, let outer = frame.outerPlaces else { return nil }
        return (video.area, Self.place(video.place, within: outer))
    }

    private static func place(_ place: CGRect, within outer: [CGRect]) -> CGRect {
        outer.reversed().reduce(place) { inner, outer in
            CGRect(x: outer.minX + inner.minX * outer.width, y: outer.minY + inner.minY * outer.height,
                   width: inner.width * outer.width, height: inner.height * outer.height)
        }
    }

    private var smallVideoFrame: MediaFrame? {
        mediaFrames.values.filter { $0.report.video != nil }.max { $0.report.video!.area < $1.report.video!.area }
    }

    /// Of the video in the small window, its place as shares of the page.
    var smallVideoProgress: PageMedia.Progress? {
        guard let frame = mediaFrames.values.first(where: { $0.report.progress != nil }), var progress = frame.report.progress else { return nil }
        progress.place = progress.place.flatMap { place in frame.outerPlaces.map { Self.place(place, within: $0) } }
        return progress
    }

    /// Has the page draw its video over everything else on it, where it is.
    func takeOutSmallVideo() {
        guard let frame = smallVideoFrame else { return }
        tellFrames(around: frame, "takeOutFrame")
        tellMedia("takeOutSmallVideo", in: frame.info) { [weak self] taken in
            if let self, taken as? Bool == false { context.smallVideo?.lost(self) }
        }
    }

    func playOrPauseSmallVideo() { sendMedia("playOrPauseSmallVideo") }

    /// Moves the video in the small window `seconds` back or forward.
    func skipSmallVideo(_ seconds: Int) {
        guard let frame = mediaFrames.values.first(where: { $0.report.progress != nil }) else { return }
        tellMedia("skipSmallVideo", seconds, in: frame.info) { _ in }
    }

    /// The video goes on in its place in the page.
    func putSmallVideoBack() { sendMedia("putSmallVideoBack") }

    /// Asks the frames around one with a video where it is in each, which only they know.
    private func findOuterPlaces(of id: String) {
        // The frames stay put while the video is out.
        guard context.smallVideo?.holds(nodeID) != true, let frame = mediaFrames[id], let path = frame.report.video?.path, !path.isEmpty else { return }
        if frame.outerPath != path {
            mediaFrames[id]?.outerPath = path
            mediaFrames[id]?.outerPlaces = nil
        }
        var found: [Int: CGRect] = [:]
        tellFrames(around: frame, "placeOfFrame") { [weak self] depth, answer in
            found[depth] = PageMedia.place(answer)
            guard let self, found.count == path.count, mediaFrames[id]?.outerPath == path else { return }
            mediaFrames[id]?.outerPlaces = path.indices.compactMap { found[$0] }
            context.smallVideo?.mediaChanged(self)
        }
    }

    private func tellFrames(around frame: MediaFrame, _ command: String, completion: @escaping @MainActor (Int, Any?) -> Void = { _, _ in }) {
        guard let path = frame.report.video?.path else { return }
        for depth in path.indices {
            guard let outer = mediaFrames.values.first(where: { $0.path == Array(path[..<depth]) }) else { continue }
            tellMedia(command, path[depth], in: outer.info) { completion(depth, $0) }
        }
    }

    private func tellMedia(_ command: String, _ index: Int = 0, in frame: WKFrameInfo?, completion: @escaping @MainActor (Any?) -> Void) {
        guard let webView, let frame else { return completion(nil) }
        webView.callAsyncJavaScript("return window.__loonMedia(command, index)", arguments: ["command": command, "index": index],
                                    in: frame, in: PageMedia.world) { completion(try? $0.get()) }
    }

    /// A new main document: its frames greet again. A mute ends on a page of another site.
    func mediaDocumentCommitted(_ url: URL?) {
        context.smallVideo?.lost(self)
        waitsToPlay = opensPaused
        opensPaused = false
        mediaFrames = [:]
        makesUnmutableSound = false
        webKitPlaying = false
        webAudioHeard = false
        if let site = mutedSite, !site.isEmpty, !Self.host(url?.host(), isWithin: site) { mutedSite = nil }
        muteEngine()
        mediaChanged()
    }

    /// What a frame of a Chromium page reported (`LCBrowserDelegate`).
    func chromiumMediaReport(_ report: PageMedia.Report, from frame: String) {
        mediaFrames[frame, default: MediaFrame()].report = report
        mediaChanged()
    }

    func chromiumMediaFrameGone(_ frame: String) {
        guard mediaFrames.removeValue(forKey: frame) != nil else { return }
        mediaChanged()
    }

    func chromiumWebAudioChanged() { mediaChanged() }

    /// The Chromium page went from silent to heard.
    func chromiumWasHeard() {
        guard !mediaElementsAudible else { return }
        webAudioHeard = true
        mediaChanged()
    }

    /// The Chromium page's renderer ended, and every frame's media with it.
    func chromiumMediaEnded() {
        mediaFrames = [:]
        webAudioHeard = false
        mediaChanged()
    }

    fileprivate func mediaMessage(from frame: String, _ body: [String: Any], _ info: WKFrameInfo) -> Any? {
        if body["gone"] != nil {
            if mediaFrames.removeValue(forKey: frame)?.report.progress != nil { context.smallVideo?.lost(self) }
        } else if body["lost"] != nil {
            context.smallVideo?.lost(self)
        } else if body["hello"] != nil {
            mediaFrames[frame] = MediaFrame(info: info, path: body["path"] as? [Int])
            mediaChanged()
            return ["muted": isMuted && !WKWebView.answersSound, "waits": waitsToPlay]
        } else {
            let report = PageMedia.Report(audible: body["audible"] as? Bool ?? false, playing: body["playing"] as? Bool ?? false,
                                          resumable: body["resumable"] as? Bool ?? false, video: PageMedia.Video(body["video"]),
                                          progress: (body["progress"] as? [String: Any]).map {
                                              PageMedia.Progress(time: $0["time"] as? Double ?? 0, duration: $0["duration"] as? Double ?? 0,
                                                                 playing: $0["playing"] as? Bool ?? false, place: PageMedia.place($0["place"]),
                                                                 advert: $0["advert"] as? Bool ?? false)
                                          })
            let wasPlaying = mediaElementsPlaying
            mediaFrames[frame, default: MediaFrame(info: info)].report = report
            // WebKit's last answer may predate the pause; its next answer says whether anything else still plays.
            if wasPlaying, !mediaElementsPlaying { webKitPlaying = false }
            findOuterPlaces(of: frame)
            context.smallVideo?.mediaChanged(self)
        }
        mediaChanged()
        return nil
    }

    /// WebKit's answer to `MediaWatch`: whether media of any kind plays in the page.
    func webKitPlaybackChanged(_ playing: Bool) {
        let unexplained = playing && !mediaElementsPlaying
        guard playing != webKitPlaying || (unexplained && !makesUnmutableSound) else { return }
        webKitPlaying = playing
        if unexplained { makesUnmutableSound = true }
        mediaChanged()
    }

    /// Redraws the row and the strip when what they show changed.
    private func mediaChanged() {
        if playsSound, !wasPlayingSound { soundStarted = Date() }
        wasPlayingSound = playsSound
        let shown = MediaShown(sound: playsSound, muted: isMuted, resumable: canResumeMedia, unmutable: makesUnmutableSound)
        guard shown != lastMediaShown else { return }
        lastMediaShown = shown
        redrawSoon()
    }
}

// MARK: - WKNavigationDelegate

extension BrowserTab: WKNavigationDelegate {
    static let webSchemes: Set<String> = ["http", "https"]
    static let internalSchemes: Set<String> = ["about", "blob", "data"]

    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                        preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        let current = page.current?.token
        let decision = policy(for: navigationAction, preferences: preferences)
        guard webView === self.webView else { return decision }
        switch decision.0 {
        case .allow:
            if navigationAction.targetFrame?.isMainFrame == true {
                mainFrameRequestSendsForm = navigationAction.request.httpMethod?.uppercased() == "POST"
                contentRules?.show(navigationAction.request.url)
                boostPage?.show(navigationAction.request.url)
            }
            // A cross-document navigation of this page: its KVO url change is not a same-document one (W17).
            if navigationAction.targetFrame?.isMainFrame == true, let url = navigationAction.request.url,
               !WebKitPage.isSameDocument(url, as: webView.url) {
                send(.willStartNavigation(url))
            }
        case .download:
            if !hasShownPage, let current { send(.becameDownload(current, isWebApp: appName != nil)) }
        default:
            break
        }
        return decision
    }

    /// The mouse button a link was clicked with.
    enum LinkButton { case left, middle, other }

    /// Where a link to a web page, clicked in this page's main frame, opens when not here, as Loon decides it for
    /// both engines: with ⌥ in a split (as in Arc, rather than downloading it as Safari does), with ⌥⌘ in a little
    /// window, with ⌘ or the middle button in a new tab (in front with ⇧), from a web app to another site in a tab,
    /// and in a Peek where Settings > General says so. Returns whether it opened the link elsewhere.
    func opensLinkElsewhere(_ url: URL, modifiers: NSEvent.ModifierFlags, button: LinkButton) -> Bool {
        if button == .left, modifiers.intersection([.command, .shift, .option, .control]) == .option {
            host?.tab(self, openInSplit: url)
            return true
        }
        if modifiers.contains([.command, .option]) {
            host?.tab(self, openInLittleWindow: url)
            return true
        }
        if modifiers.contains(.command) || button == .middle {
            host?.tab(self, openInNewTab: url, activate: modifiers.contains(.shift))
            return true
        }
        if let scope = navigationScope, !Self.host(url.host(), isWithin: scope) {
            // A web app window stays on its site; other links open as ordinary tabs.
            host?.tab(self, openInNewTab: url, activate: true)
            return true
        }
        return host?.tab(self, peeks: url, shift: modifiers.contains(.shift)) == true
    }

    private func policy(for navigationAction: WKNavigationAction,
                        preferences: WKWebpagePreferences) -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        if navigationAction.shouldPerformDownload { return (.download, preferences) }

        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""

        if Self.webSchemes.contains(scheme) {
            if isMainFrame, navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url,
               opensLinkElsewhere(url, modifiers: navigationAction.modifierFlags,
                                  button: navigationAction.buttonNumber == 4 ? .middle
                                      : navigationAction.buttonNumber <= 1 ? .left : .other) {
                return (.cancel, preferences)
            }
            return (.allow, preferences)
        }

        if Self.internalSchemes.contains(scheme) {
            // Pages may not put a data: document at the top level (a classic spoofing trick).
            if scheme == "data", isMainFrame { return (.cancel, preferences) }
            return (.allow, preferences)
        }

        // A Boost link the person clicked asks to add its Boost, in this Loon, before anything changes. WebKit keeps
        // a click's navigation type through a server redirect and offers no public sign of one here, so a clicked
        // link that redirects to a Boost address asks too; nothing is added without Add.
        if isMainFrame, navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url,
           SharedBoost.isLink(url), let library = context.boostLibrary {
            library.askToAdd(from: url, in: pageView?.window)
            return (.cancel, preferences)
        }

        // file:, mailto:, custom app schemes: never handed to another app in this milestone.
        // Only a click earns an explanation; scripted attempts are dropped silently.
        if isMainFrame, navigationAction.navigationType == .linkActivated {
            enqueue(PagePrompt(kind: .externalApp(scheme: scheme),
                               origin: SiteOrigin(navigationAction.sourceFrame.securityOrigin),
                               embeddingOrigin: nil, message: "", completion: { _ in }))
        }
        return (.cancel, preferences)
    }

    public func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async
        -> WKNavigationResponsePolicy {
        // The navigation this response belongs to, named before anything else can change it.
        let current = page.current?.token
        let decision = policy(for: navigationResponse)
        // A frame's file leaves the page it came from in place; only the page's own navigation can leave the tab
        // with nothing to show.
        if decision == .download, navigationResponse.isForMainFrame, webView === self.webView, !hasShownPage,
           let current {
            send(.becameDownload(current, isWebApp: appName != nil))
        }
        if navigationResponse.isForMainFrame, webView === self.webView { mainFrameAnswered(current) }
        return decision
    }

    /// In any frame, not only the page's own: a site's Export button hands over its file in a hidden frame, and
    /// allowing that response instead shows nothing and saves nothing.
    private func policy(for navigationResponse: WKNavigationResponse) -> WKNavigationResponsePolicy {
        let http = navigationResponse.response as? HTTPURLResponse
        if let disposition = http?.value(forHTTPHeaderField: "Content-Disposition"),
           disposition.lowercased().trimmingCharacters(in: .whitespaces).hasPrefix("attachment") {
            return .download
        }
        if navigationResponse.canShowMIMEType { return .allow }
        // Pages load frames nobody sees, and some servers label every answer to them as bytes: an error, a 204 or an
        // empty body there is no file, and saving it would fill Downloads with files nobody asked for.
        if !navigationResponse.isForMainFrame, let http,
           !(200..<300).contains(http.statusCode) || http.statusCode == 204 || http.expectedContentLength == 0 {
            return .allow
        }
        return .download
    }

    public func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        adopt(download)
    }

    public func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        adopt(download)
    }

    /// The download belongs to this tab's profile for good. A tab whose own navigation became the
    /// download has no page to keep (the policy answer told the page, T39), and its node must not replay
    /// the download at every launch.
    private func adopt(_ download: WKDownload) {
        startedDownloads.removeAll { $0.state != .inProgress }
        startedDownloads.append(context.downloads.adopt(download, profileID: context.profile.id, pageURL: webView?.url,
                                                        isPrivate: context.profile.isPrivate))
        guard settlesWhenDownloadArrives else { return }
        settlesWhenDownloadArrives = false
        // A page that committed since the answer has a page to keep.
        guard !hasShownPage, page.current == nil else { return }
        Task { @MainActor [weak self] in
            // A navigation started since (the person typed an address) owns the tab now.
            guard let self, !isClosed, !hasShownPage, page.current == nil else { return }
            host?.tabDidBecomeDownloadOnly(self)
        }
    }

    public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        endPageLoad(.superseded)
        pageLoadInterval = FlowTrace.begin("PageLoad")
        pageLoadNavigation = navigation
        guard webView === self.webView else { return }
        // A new navigation: an earlier download answer no longer settles this tab.
        settlesWhenDownloadArrives = false
        send(.didStartProvisional(token(for: navigation), url: webView.url))
    }

    public func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        let token = token(for: navigation)
        if let current = page.current, current.token == token, let box = navigation.flatMap({ tokens.object(forKey: $0) }),
           box.redirectedFrom == nil { box.redirectedFrom = current.target }
        send(.didRedirect(token, url: webView.url))
        mainFrameRedirected(token)
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        // A page committed: a download answered earlier no longer means this tab never showed one.
        settlesWhenDownloadArrives = false
        hasTextInputSinceCommit = false
        mediaDocumentCommitted(webView.backForwardList.currentItem?.url ?? webView.url)
        // The back-forward item names the page that committed; `webView.url` may already name a load
        // issued after WebKit sent the commit (W19).
        let url = webView.backForwardList.currentItem?.url ?? webView.url ?? Self.blank
        let document = Document(url: url, title: webView.title ?? "", hasOnlySecureContent: webView.hasOnlySecureContent)
        let committed = token(for: navigation)
        // Every commit is a new document (T30); same-document changes and title updates never come here.
        let box = navigation.flatMap { tokens.object(forKey: $0) }
        let typed = box?.typed ?? false
        box?.typed = false
        redirectedFrom = box?.redirectedFrom
        // Recorded before the commit is sent: sending it reloads this tab's window's launcher, and that first
        // reload must see the visit too, or a site this visit pushes out still shows while the launcher's
        // rows change under the person's choice.
        context.rememberVisit(url, typed)
        contentRules?.show(url)
        boostPage?.show(url, commit: true)
        context.recordHistory(url, document.title)
        send(.didCommit(committed, document: document, rememberedZoom: rememberedZoom(for: url)))
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        endPageLoad(.finished, of: navigation)
        guard webView === self.webView else { return }
        let token = token(for: navigation)
        let finished = page.current?.phase == .committed && page.current?.token == token
        send(.didFinish(token))
        if finished, page.current == nil {
            finishedDocument = committedNavigationCount
            context.documentDidFinish(self)
        }
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                        withError error: Error) {
        endPageLoad(.failed, of: navigation)
        guard webView === self.webView else { return }
        let failed = token(for: navigation)
        send(.didFailProvisional(failed, inLoonWords(WebKitPage.failure(from: error), of: failed)))
        // The blocker followed the failed navigation's site; with nothing else under way the page on screen is
        // still the committed one, whose later loads follow its own site.
        if page.current == nil {
            contentRules?.show(committedURL)
            boostPage?.show(committedURL)
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        endPageLoad(.failed, of: navigation)
        guard webView === self.webView else { return }
        send(.didFail(token(for: navigation), WebKitPage.failure(from: error)))
    }

    /// How a "PageLoad" interval ended, carried as the end event's value.
    enum PageLoadOutcome: Double { case finished = 1, failed = 0, crashed = 2, closed = 3, superseded = 4 }

    /// Ends the "PageLoad" interval; given the navigation a callback is about, only if the interval measures it.
    func endPageLoad(_ outcome: PageLoadOutcome, of navigation: WKNavigation? = nil) {
        guard let interval = pageLoadInterval else { return }
        if let navigation, let current = pageLoadNavigation, navigation !== current { return }
        pageLoadInterval = nil
        pageLoadNavigation = nil
        FlowTrace.end(interval, value: outcome.rawValue)
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        endPageLoad(.crashed)
        guard webView === self.webView else { return }
        context.smallVideo?.gone(self)
        send(.processTerminated)
    }
}

// MARK: - The link menu

extension BrowserTab {
    /// Opens `link`, chosen from a right-click on it in this page, where the person asked: the window showing the page
    /// puts it in its own space and profile.
    func open(_ link: URL, in place: PageContextMenu.Place) {
        switch place {
        case .newTab: host?.tab(self, openInNewTab: link, activate: false)
        case .splitView: host?.tab(self, openInSplit: link)
        case .peek: host?.tab(self, openInPeek: link)
        }
    }
}

// MARK: - WKUIDelegate

extension BrowserTab: WKUIDelegate {
    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                        for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        host?.tab(self, openPopup: .webkit(configuration), requestedURL: navigationAction.request.url)?.ensureWebView()
    }

    public func webViewDidClose(_ webView: WKWebView) {
        host?.tabRequestsClose(self)
    }

    public func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                        initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        let permission = MediaPermission(type)
        // Only a frame of this tab's current page, from a real web origin, may ask. `origin` is
        // the top-level origin WebKit attributes the request to; it must match what the tab shows.
        let top = topOrigin
        guard frame.webView === webView, self.webView === webView,
              let requester = SiteOrigin(frame.securityOrigin), requester.isWeb,
              let claimedTop = SiteOrigin(origin), claimedTop == top || claimedTop == requester
        else { return .deny }
        if let remembered = rememberedMediaAnswer(top: top, requester: requester, permission: permission) {
            return remembered ? .grant : .deny
        }
        let key = BrowserContext.PermissionKey(top: top, requester: requester, permission: permission)
        if context.isDenied(key) { return .deny }

        let response: PagePrompt.Response = await withCheckedContinuation { continuation in
            enqueue(PagePrompt(kind: .permission(permission), origin: requester, embeddingOrigin: top, message: "",
                               remember: mediaAnswerMemory(top: top, requester: requester, permission: permission),
                               completion: { continuation.resume(returning: $0) }))
        }
        // The page may have navigated while the prompt was up.
        guard response == .allow, !isClosed, self.webView === webView, topOrigin == top else {
            if response == .deny { context.rememberDenial(key) }
            return .deny
        }
        return .grant
    }

    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                        initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask(.alert, message: message, frame: frame)
    }

    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                        initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask(.confirm, message: message, frame: frame) == .ok
    }

    public func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                        defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        if case .text(let value) = await ask(.textInput(defaultText: defaultText), message: prompt, frame: frame) {
            return value
        }
        return nil
    }

    private func ask(_ kind: PagePrompt.Kind, message: String, frame: WKFrameInfo) async -> PagePrompt.Response {
        await withCheckedContinuation { continuation in
            enqueue(PagePrompt(kind: kind, origin: SiteOrigin(frame.securityOrigin), embeddingOrigin: topOrigin,
                               message: message, completion: { continuation.resume(returning: $0) }))
        }
    }

    public func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                        initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        guard let host, context.promptPolicy == .ask else {
            completionHandler(nil)
            return
        }
        host.tab(self, runOpenPanel: OpenPanelOptions(allowsMultipleSelection: parameters.allowsMultipleSelection,
                                                      allowsDirectories: parameters.allowsDirectories),
                 completion: completionHandler)
    }
}
