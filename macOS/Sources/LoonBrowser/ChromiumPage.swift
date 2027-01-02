// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonChromium
import LoonCore
import LoonRuntime
import LoonWebKit
import WebKit

/// The one Chromium engine of the process (`LCEngine`): where its files and data are, started when a Chromium
/// profile first shows a page, never before, so a session with only WebKit profiles starts no Chromium process.
@MainActor
enum ChromiumEngine {
    /// The folder holding `Chromium Embedded Framework.framework` and `Loon Helper.app`: the app's own Frameworks
    /// folder. Only tests point it elsewhere, in code: a folder taken from the environment would let whoever
    /// launches Loon load any code into it, with library validation off.
    static var runtimeFolder: URL? = Bundle.main.privateFrameworksURL
    /// Tests start Chromium with its stand-in camera and microphone (`LCEngineConfiguration.usesFakeMediaDevices`).
    static var usesFakeMediaDevices = false
    /// Where Chromium records every request its processes make (`LCEngineConfiguration.netLogPath`): the file
    /// `LOON_CHROMIUM_NET_LOG` names, for checking what Chromium profiles connect to, or a test's own.
    static var netLogPath = ProcessInfo.processInfo.environment["LOON_CHROMIUM_NET_LOG"]
        .flatMap { $0.isEmpty ? nil : $0 }
    /// Tests send named sites to the local fixture server (`LCEngineConfiguration.hostResolverRules`).
    static var hostResolverRules: String?
    /// The parent of every Chromium profile's storage: `Chromium` in the library's folder. Chromium fixes it for
    /// the process when it starts, so the first library sets it; tests set it once for every library they open.
    static var rootFolder: URL?
    /// Why the engine did not start. It is tried once per process.
    private(set) static var startError: String?

    static func useDataDirectory(_ directory: URL) {
        if rootFolder == nil { rootFolder = rootFolder(in: directory) }
    }

    /// The root folder for the library in `directory`. Chromium refuses a profile folder it does not find inside its
    /// root folder once both are resolved, so the root is kept resolved (a temporary folder's /var is /private/var).
    static func rootFolder(in directory: URL) -> URL {
        directory.resolvingSymlinksInPath().appending(path: "Chromium", directoryHint: .isDirectory)
    }

    /// Starts the engine if it is not running; false when it could not start (`startError`).
    static func start() -> Bool {
        if LCEngine.isRunning { return true }
        if startError != nil { return false }
        guard let runtime = runtimeFolder, let root = rootFolder else {
            startError = "Chromium is not part of this copy of Loon."
            return false
        }
        let configuration = LCEngineConfiguration()
        configuration.frameworkPath = runtime.appending(path: "Chromium Embedded Framework.framework").path
        configuration.helperPath = runtime.appending(path: "Loon Helper.app/Contents/MacOS/Loon Helper").path
        // The app the runtime sits in: Loon.app, or the stand-in app tests assemble (scripts/test.sh).
        let app = runtime.deletingLastPathComponent().deletingLastPathComponent()
        configuration.mainBundlePath = app.pathExtension == "app" ? app.path : nil
        configuration.sandboxed = app.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
        configuration.rootCachePath = root.path
        configuration.usesFakeMediaDevices = usesFakeMediaDevices
        configuration.hostResolverRules = hostResolverRules
        if let log = ProcessInfo.processInfo.environment["LOON_CHROMIUM_LOG"], !log.isEmpty { configuration.logPath = log }
        configuration.netLogPath = netLogPath
        let started = FlowTrace.begin("ChromiumStart")
        defer { FlowTrace.end(started) }
        do {
            try LCEngine.start(with: configuration)
            return true
        } catch {
            startError = error.localizedDescription
            return false
        }
    }

    /// Closes every Chromium page and stops the engine; at quit.
    static func shutDown() {
        if LCEngine.isRunning { LCEngine.shutdown() }
    }

    /// Where a Chromium profile keeps its cookies, caches and site data.
    static func cacheFolder(of id: ProfileID) -> URL {
        let root = rootFolder ?? FileManager.default.temporaryDirectory.appending(path: "Loon Chromium")
        // Chromium makes a profile only directly inside its root folder.
        return root.appending(path: id.rawValue.uuidString, directoryHint: .isDirectory)
    }

    /// Deletes a deleted profile's Chromium storage, if it had any.
    static func removeCacheFolder(of id: ProfileID) throws {
        let folder = cacheFolder(of: id)
        // Removed only through real folders, as a profile's own folder is: never through a linked Chromium
        // folder or a profile folder that is a link.
        guard EaselStorage.isRealDirectory(folder.deletingLastPathComponent()), EaselStorage.isRealDirectory(folder)
        else { return }
        try FileManager.default.removeItem(at: folder)
    }

    /// Deletes the storage of profiles the library no longer has: Chromium may write to a profile's folder until
    /// the engine stops, so a folder deleted while it ran can come back, and goes at the next launch.
    static func removeLeftoverCacheFolders(keeping profiles: Set<ProfileID>) {
        guard !LCEngine.isRunning, let root = rootFolder, EaselStorage.isRealDirectory(root) else { return }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        let kept = Set(profiles.map(\.rawValue.uuidString))
        for name in names where UUID(uuidString: name) != nil && !kept.contains(name) {
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            guard EaselStorage.isRealDirectory(folder) else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

/// The view a Chromium page draws in: Chromium's own view fills it. It is the page's `LCBrowser` delegate and
/// hands what Chromium reports to its tab, which reduces it into the page lifecycle as it does WebKit's.
@MainActor
final class ChromiumPageView: NSView, PageView, LCBrowserDelegate {
    var dialogKeyHandler: ((NSEvent) -> Bool)?
    var onFocusRequest: (() -> Void)?
    var escapeHandler: (() -> Bool)?
    var onWidthChange: (() -> Void)?
    private(set) var browser: LCBrowser?
    private weak var tab: BrowserTab?
    /// The tab, kept while Chromium starts a download the page asked for: the page may close itself, and `close()`
    /// let go of its tab, before Chromium reports the download.
    private var tabAwaitingDownload: BrowserTab?
    private(set) var isShowingFullScreen = false
    private(set) var isUsingCamera = false
    private(set) var isUsingMicrophone = false
    var isCapturingMedia: Bool { isUsingCamera || isUsingMicrophone }
    /// The camera and microphone as the sidebar shows them; Chromium reports them in use or not, never paused.
    var cameraCaptureState: WKMediaCaptureState { isUsingCamera ? .active : .none }
    var microphoneCaptureState: WKMediaCaptureState { isUsingMicrophone ? .active : .none }
    /// The last query searched, so a repeated search moves to the next match instead of starting over.
    private var lastFindQuery: String?

    /// A new page in `tab`'s profile, with nothing loaded; nil when the engine is not running.
    init?(tab: BrowserTab) {
        guard let context = tab.context.profile.chromiumContext else { return nil }
        self.tab = tab
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        guard let browser = LCBrowser(context: context, parentView: self, url: "", delegate: self) else { return nil }
        self.browser = browser
        registerForDraggedTypes(Self.splitDragTypes)
    }

    /// The view of a page another page opened: Chromium creates it here, in the opener's profile.
    init(popupTab tab: BrowserTab) {
        self.tab = tab
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        browser = LCBrowser(popupInParentView: self, delegate: self)
        registerForDraggedTypes(Self.splitDragTypes)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The view in Chromium's tree that takes the keyboard (its RenderWidgetHostViewCocoa). It sits a few levels
    /// down, under views that pass no keys on, and a navigation can replace it, so it is looked up each time. Pages
    /// kept for Back and Forward keep theirs beside it, hidden.
    var keyView: NSView {
        var level = subviews
        while !level.isEmpty {
            if let taker = level.first(where: { $0.acceptsFirstResponder && !$0.isHidden }) { return taker }
            level = level.flatMap(\.subviews)
        }
        return self
    }

    override func setFrameSize(_ newSize: NSSize) {
        let width = frame.width
        super.setFrameSize(newSize)
        if frame.width != width { onWidthChange?() }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Chromium claims Command keys itself, but AppKit would offer Control-Space to the menu first.
        // Give the renderer first refusal; its unhandled-key callback can still run the menu command.
        if event.isSidebarAlternate, let key = window?.firstResponder as? NSView, key !== self, key.isDescendant(of: self) {
            key.keyDown(with: event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Keeping the keyboard

    /// Chromium puts its view in place a moment after the page is made, so a Peek or tab that gives the page the
    /// keyboard at once gives it to this view, which hands it on once Chromium's view is there.
    override var acceptsFirstResponder: Bool { keyView === self }

    private func passKeyboardOn() {
        guard let window, window.firstResponder === self else { return }
        let key = keyView
        if key !== self { window.makeFirstResponder(key) }
    }

    private var responderObservation: NSKeyValueObservation?
    /// Whether the keyboard was last in this page, rather than in another view of its window.
    private var holdsKeyboard = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        holdsKeyboard = false
        responderObservation = window?.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
            MainActor.assumeIsolated { self?.firstResponderChanged(in: window) }
        }
        LCBrowser.settleZooms()
    }

    override func viewDidHide() {
        super.viewDidHide()
        LCBrowser.settleZooms()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        LCBrowser.settleZooms()
    }

    /// A navigation can swap in a new view that takes the keyboard, and AppKit gives the keyboard to the window when
    /// the old view leaves, so what the person types next would reach nothing. When the keyboard falls from this page
    /// to the window, it goes to the new view once Chromium has put it in place.
    private func firstResponderChanged(in window: NSWindow) {
        if let view = window.firstResponder as? NSView, view !== window.contentView, view.isDescendant(of: self) {
            holdsKeyboard = true
        } else if window.firstResponder !== window {
            holdsKeyboard = false
        } else if holdsKeyboard {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.holdsKeyboard, self.window === window, window.firstResponder === window,
                      !self.isHiddenOrHasHiddenAncestor else { return }
                let key = self.keyView
                if key !== self { window.makeFirstResponder(key) }
            }
        }
    }

    func close() {
        responderObservation = nil
        tab = nil
        // Chromium closes a page in its own time; muted, it is silent from now, Web Audio included.
        browser?.audioMuted = true
        browser?.close()
        removeFromSuperview()
    }

    // MARK: PageView

    func findString(_ query: String, backwards: Bool, fromMatchStart: Bool,
                    completion: @escaping @MainActor (Bool?) -> Void) {
        guard let browser else { return completion(nil) }
        // Chromium starts a search over at the first match for a new query, so typing keeps the match it extends.
        let findNext = !fromMatchStart && lastFindQuery == query
        lastFindQuery = query
        browser.find(query, forward: !backwards, findNext: findNext) { [weak self] matches in
            completion(self == nil || matches < 0 ? nil : matches > 0)
        }
    }

    func endFind() {
        lastFindQuery = nil
        browser?.stopFinding()
    }

    func pagePicture(afterScreenUpdates: Bool) async throws -> NSImage {
        guard let browser else { throw PageViewError() }
        @MainActor final class Once {
            var continuation: CheckedContinuation<Data?, Never>?
            func resume(_ value: Data?) {
                continuation?.resume(returning: value)
                continuation = nil
            }
        }
        let once = Once()
        // Chromium answers only once the page draws a frame; a page that never does gives no picture.
        let png: Data? = await withCheckedContinuation { continuation in
            once.continuation = continuation
            browser.captureSnapshot { once.resume($0) }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(10))
                once.resume(nil)
            }
        }
        guard let png, let image = NSImage(data: png) else { throw PageViewError() }
        // Chromium pictures device pixels; the picture keeps the page's size in points, as WebKit's does.
        image.size = bounds.size
        return image
    }

    func exitFullScreen() { browser?.exitFullscreen() }

    func runScript(_ body: String, arguments: [String: Any]) async throws -> Any? {
        guard let browser else { throw PageViewError() }
        let data = try JSONSerialization.data(withJSONObject: arguments)
        let json: String? = await withCheckedContinuation { continuation in
            browser.evaluateFunctionBody(body, argumentsJSON: String(decoding: data, as: UTF8.self)) {
                continuation.resume(returning: $0)
            }
        }
        guard let json else { throw PageViewError() }
        let value = try JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
        return value is NSNull ? nil : value
    }

    func runWaitingScript(_ body: String, arguments: [String: Any], completion: @escaping @MainActor (Any?) -> Void) {
        guard let browser, let data = try? JSONSerialization.data(withJSONObject: arguments) else { return completion(nil) }
        browser.evaluateFunctionBody(body, argumentsJSON: String(decoding: data, as: UTF8.self)) { json in
            completion(json.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8), options: .fragmentsAllowed) })
        }
    }

    /// Read from the page's main document: Chromium does not say whether a page plays media.
    func isPlayingMedia(timeout: Duration) async -> Bool? {
        let script = """
        return [...document.querySelectorAll('video, audio')]
          .some(m => !m.paused && !m.ended && !m.muted && m.volume > 0 && m.readyState > 2);
        """
        @MainActor final class Once {
            var continuation: CheckedContinuation<Bool?, Never>?
            func resume(_ value: Bool?) {
                continuation?.resume(returning: value)
                continuation = nil
            }
        }
        let once = Once()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            Task { @MainActor in once.resume((try? await self.runScript(script, arguments: [:])) as? Bool) }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                once.resume(nil)
            }
        }
    }

    // MARK: LCBrowserDelegate

    func browserDidCreate(_ browser: LCBrowser) {
        takeDrags()
        passKeyboardOn()
        tab?.chromiumPageDidCreate()
    }

    func browser(_ browser: LCBrowser, willNavigateMainFrameTo url: String, userGesture: Bool,
                 isRedirect: Bool, linkClick: Bool, sendsForm: Bool) -> LCNavigationDecision {
        guard let tab else { return .cancel }
        return tab.chromiumWillNavigate(to: url, userGesture: userGesture, isRedirect: isRedirect, linkClick: linkClick,
                                        sendsForm: sendsForm) ? .allow : .cancel
    }

    /// Chromium's dispositions for a clicked link: a tab for ⌘ or the middle button (in front with ⇧), a window for ⇧.
    func browser(_ browser: LCBrowser, openURL url: String, disposition: LCOpenDisposition, userGesture: Bool) -> Bool {
        guard let tab, let target = URL(string: url) else { return true }
        let isWeb = BrowserTab.webSchemes.contains(target.scheme?.lowercased() ?? "")
        switch disposition {
        case .foregroundTab, .backgroundTab:
            guard isWeb else { return true }
            let modifiers: NSEvent.ModifierFlags = disposition == .foregroundTab ? [.command, .shift] : .command
            return tab.opensLinkElsewhere(target, modifiers: modifiers, button: .left)
        case .window:
            // Returning NO loads the link here, as WebKit loads a ⇧-clicked link that does not peek.
            return isWeb && tab.opensLinkElsewhere(target, modifiers: .shift, button: .left)
        default:
            return false
        }
    }

    func browser(_ browser: LCBrowser, linkClicked url: String, modifiers: NSEvent.ModifierFlags) {
        guard let tab, let target = URL(string: url) else { return }
        _ = tab.opensLinkElsewhere(target, modifiers: modifiers, button: .left)
    }

    func browser(_ browser: LCBrowser, didCommitMainFrameURL url: String) {
        takeDrags()
        passKeyboardOn()
        tab?.chromiumDidCommit(url)
    }

    func browser(_ browser: LCBrowser, didFinishMainFrameWithStatus httpStatusCode: Int32) {
        tab?.chromiumDidFinish()
    }

    func browser(_ browser: LCBrowser, didFailMainFrameURL url: String, code: Int32, text: String, committed: Bool) {
        tab?.chromiumDidFail(url: URL(string: url), code: Int(code), text: text, committed: committed)
    }

    func browser(_ browser: LCBrowser, loadingChanged isLoading: Bool, canGoBack: Bool, canGoForward: Bool) {
        tab?.chromiumLoadingChanged(isLoading, canGoBack: canGoBack, canGoForward: canGoForward)
    }

    func browser(_ browser: LCBrowser, addressChanged url: String) {
        tab?.send(.urlChanged(URL(string: url), loading: browser.isLoading))
    }

    func browser(_ browser: LCBrowser, titleChanged title: String) {
        guard let tab else { return }
        tab.webTitle = title
        tab.send(.titleChanged(title, loading: browser.isLoading))
    }

    func browser(_ browser: LCBrowser, progressChanged progress: Double) {
        tab?.send(.progressChanged(progress))
    }

    func browser(_ browser: LCBrowser, iconURLsChanged urls: [String]) {}

    func browserRenderProcessDidTerminate(_ browser: LCBrowser) {
        tab?.chromiumMediaEnded()
        tab?.endPageLoad(.crashed)
        tab?.send(.processTerminated)
    }

    func browser(_ browser: LCBrowser, popupForURL url: String, userGesture: Bool) -> LCBrowser? {
        // Pages may only open windows in response to a user gesture, as on WebKit.
        guard userGesture, let tab, let popup = tab.host?.tab(tab, openPopup: .chromium, requestedURL: URL(string: url))
        else { return nil }
        return (popup.ensurePage(initialZoomFor: URL(string: url)) as? ChromiumPageView)?.browser
    }

    func browserPageRequestsClose(_ browser: LCBrowser) -> Bool {
        guard let tab, let host = tab.host else { return false }
        host.tabRequestsClose(tab)
        return true
    }

    func browserDidClose(_ browser: LCBrowser) {
        if self.browser === browser { self.browser = nil }
    }

    func browser(_ browser: LCBrowser, runDialog kind: LCDialogKind, message: String, defaultText: String, origin: String,
                 completion: @escaping (Bool, String?) -> Void) {
        guard let tab else { return completion(false, nil) }
        tab.chromiumDialog(kind, message: message, defaultText: defaultText, origin: origin, completion: completion)
    }

    func browser(_ browser: LCBrowser, request access: LCMediaAccess, origin: String,
                 completion: @escaping (Bool) -> Void) {
        guard let tab else { return completion(false) }
        tab.chromiumMediaAccess(access, origin: origin, completion: completion)
    }

    func browser(_ browser: LCBrowser, runOpenPanelAllowingMultiple multiple: Bool, directories: Bool,
                 completion: @escaping ([String]?) -> Void) {
        guard let tab, let host = tab.host, tab.context.promptPolicy == .ask else { return completion(nil) }
        host.tab(tab, runOpenPanel: OpenPanelOptions(allowsMultipleSelection: multiple, allowsDirectories: directories)) {
            completion($0?.map(\.path))
        }
    }

    func browser(_ browser: LCBrowser, awaitsDownloads awaits: Bool) {
        tabAwaitingDownload = awaits ? tab : nil
    }

    func browser(_ browser: LCBrowser, downloadWillBegin identifier: UInt32, url: String, suggestedName: String) -> String? {
        (tab ?? tabAwaitingDownload)?.chromiumDownloadWillBegin(identifier, url: URL(string: url), suggestedName: suggestedName)
    }

    func browser(_ browser: LCBrowser, willSendKeyEvent event: NSEvent) -> Bool {
        if event.type == .keyDown, PageWebView.browserCommand(for: event, in: self, menu: NSApp.mainMenu) != nil {
            // The browser's own commands never reach the page (`PageWebView`); the menu bar performs them.
            return NSApp.mainMenu?.performKeyEquivalent(with: event) ?? false
        }
        if dialogKeyHandler?(event) == true { return true }
        if event.type == .keyDown, event.keyCode == PageWebView.escapeKeyCode,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            // Chromium leaves Escape in full screen to its app.
            if isShowingFullScreen {
                leaveFullScreen()
                return true
            }
            // As `PageWebView.keyDown(with:)`: Escape closes a Peek showing the page before the page sees it.
            if escapeHandler?() == true { return true }
        }
        return false
    }

    func browser(_ browser: LCBrowser, unhandledKeyEvent event: NSEvent) {
        // What the page left goes to the menu bar, as a key equivalent WebKit passes on does.
        if event.type == .keyDown, event.modifierFlags.contains(.command) || event.isSidebarAlternate {
            _ = NSApp.mainMenu?.performKeyEquivalent(with: event)
        }
    }

    func browserDidTakeFocus(_ browser: LCBrowser) {
        onFocusRequest?()
    }

    func browserDidReceiveTextInput(_ browser: LCBrowser) {
        tab?.hasTextInputSinceCommit = true
    }

    func browser(_ browser: LCBrowser, passwordInputInFrameAt address: String) {
        tab?.passkeyOffer.signInStarted(on: URL(string: address)?.host())
    }

    func browser(_ browser: LCBrowser, passwordFields kind: String, json: String, inFrame frame: String, address: String,
                 origin: String, isMain: Bool) {
        guard let tab else { return }
        let reported = SiteOrigin(url: URL(string: origin))
        let place = PagePasswords.Frame(origin: PasswordRule.frameOrigin(reported: reported, address: URL(string: address)),
                                        isMain: isMain) { [weak browser] json in browser?.fillPassword(inFrame: frame, json: json) }
        tab.passwords.heard(kind, json, from: place)
    }

    func browser(_ browser: LCBrowser, passkeyRequest id: Int32, json: String?, gesture: Bool, origin: String) {
        tab?.chromiumPasskeyRequest(Int(id), json: json, gesture: gesture, origin: origin)
    }

    func browser(_ browser: LCBrowser, fullscreenChanged fullscreen: Bool) {
        isShowingFullScreen = fullscreen
        if let tab { tab.host?.tabFullScreenDidChange(tab) }
    }

    func browser(_ browser: LCBrowser, mediaCaptureChangedVideo video: Bool, audio: Bool) {
        isUsingCamera = video
        isUsingMicrophone = audio
        tab?.redrawSoon()
    }

    func browser(_ browser: LCBrowser, mediaInFrame frame: String, audible: Bool, playing: Bool, resumable: Bool) {
        tab?.chromiumMediaReport(PageMedia.Report(audible: audible, playing: playing, resumable: resumable), from: frame)
    }

    func browser(_ browser: LCBrowser, mediaFrameGone frame: String) {
        tab?.chromiumMediaFrameGone(frame)
    }

    func browser(_ browser: LCBrowser, webAudioRunningChanged running: Bool) {
        tab?.chromiumWebAudioChanged()
    }

    func browserWasHeard(_ browser: LCBrowser) {
        tab?.chromiumWasHeard()
    }

    // MARK: Drags

    static let splitDragTypes: [NSPasteboard.PasteboardType] = [.loonNode, .URL]
    /// The views in Chromium's tree that took drags, before this view took the drag types over from them.
    private var chromiumDropViews: [NSView] = []
    private var dragIsSplitDrop = false

    /// AppKit gives a drag to the innermost view under it that takes the drag's type, which would be Chromium's
    /// own: this view takes over the types Chromium's views take, so a page or link over a drop place of the page
    /// area makes a split as on WebKit (`PageWebView`), and hands every other drag on to Chromium. Chromium takes
    /// them when it makes its view, so this runs again once a new view may be in place.
    private func takeDrags() {
        var level = subviews
        var types = Set(registeredDraggedTypes)
        while !level.isEmpty {
            for view in level where !view.registeredDraggedTypes.isEmpty {
                types.formUnion(view.registeredDraggedTypes)
                view.unregisterDraggedTypes()
                if !chromiumDropViews.contains(where: { $0 === view }) { chromiumDropViews.append(view) }
            }
            level = level.flatMap(\.subviews)
        }
        chromiumDropViews.removeAll { !$0.isDescendant(of: self) }
        if types != Set(registeredDraggedTypes) { registerForDraggedTypes(Array(types)) }
    }

    /// Chromium's view under the drag, which takes it as the page's own.
    private var chromiumDropView: (any NSDraggingDestination)? {
        chromiumDropViews.last { !$0.isHiddenOrHasHiddenAncestor }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if let operation = PageAreaController.splitDropTarget(of: self)?.dragUpdated(sender) {
            dragIsSplitDrop = true
            return operation
        }
        dragIsSplitDrop = false
        return chromiumDropView?.draggingEntered?(sender) ?? []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if let operation = PageAreaController.splitDropTarget(of: self)?.dragUpdated(sender) {
            if !dragIsSplitDrop { chromiumDropView?.draggingExited?(sender) }
            dragIsSplitDrop = true
            return operation
        }
        if dragIsSplitDrop {
            dragIsSplitDrop = false
            return chromiumDropView?.draggingEntered?(sender) ?? []
        }
        return chromiumDropView?.draggingUpdated?(sender) ?? []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if dragIsSplitDrop {
            dragIsSplitDrop = false
            PageAreaController.splitDropTarget(of: self)?.endDropFeedback()
        } else {
            chromiumDropView?.draggingExited?(sender)
        }
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dragIsSplitDrop ? true : chromiumDropView?.prepareForDragOperation?(sender) ?? true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard dragIsSplitDrop else { return chromiumDropView?.performDragOperation?(sender) ?? false }
        return PageAreaController.splitDropTarget(of: self)?.performDrop(sender) ?? false
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if dragIsSplitDrop {
            dragIsSplitDrop = false
        } else {
            chromiumDropView?.concludeDragOperation?(sender)
        }
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        chromiumDropView?.draggingEnded?(sender)
    }
}

// MARK: - The tab's side

extension BrowserTab {
    /// The address the page's engine shows now, committed or not.
    var engineURL: URL? {
        if let webView { return webView.url }
        return chromiumView?.browser?.url.flatMap { URL(string: $0) }
    }

    var engineTitle: String? {
        if let webView { return webView.title }
        return chromiumView?.browser?.title
    }

    var engineIsLoading: Bool {
        if let webView { return webView.isLoading }
        return chromiumView?.browser?.isLoading ?? false
    }

    var engineBackURL: URL? {
        if let webView { return webView.backForwardList.backItem?.url }
        return chromiumView?.browser?.backURL.flatMap { URL(string: $0) }
    }

    var engineForwardURL: URL? {
        if let webView { return webView.backForwardList.forwardItem?.url }
        return chromiumView?.browser?.forwardURL.flatMap { URL(string: $0) }
    }

    /// The page's zoom as a factor; 1 is actual size.
    var pageZoom: Double? {
        if let webView { return Double(webView.pageZoom) }
        return chromiumView?.browser.map(\.zoomFactor)
    }

    /// Whether a trackpad pinch magnified the page. The pinch is WebKit's magnification, apart from the page zoom and
    /// never remembered for the site; a Chromium page does not report one.
    var isPinched: Bool { (webView?.magnification ?? 1) != 1 }

    func setEngineZoom(_ zoom: Double) {
        webView?.pageZoom = CGFloat(zoom)
        chromiumView?.browser?.zoomFactor = zoom
    }

    /// Starts a shell navigation on Chromium and returns the events the core learns first. Chromium starts a
    /// navigation later, on its own turn, so the core gets no token now: the next main-frame start takes the
    /// shell's place, as WebKit's does when it passes no navigation (T25).
    func issueOnChromium(_ view: ChromiumPageView, _ call: ShellNavigation, typedURL: URL?) -> [PageEvent] {
        guard let browser = view.browser else { return [] }
        let target: URL?
        switch call {
        case .load(let url):
            target = url
            if let wait = context.profile.chromiumLoadsWait {
                Task { @MainActor [weak browser] in
                    await wait.value
                    browser?.loadURL(url.absoluteString)
                }
            } else {
                browser.loadURL(url.absoluteString)
            }
        case .reload:
            target = nil
            browser.reload()
        case .goBack:
            target = engineBackURL
            browser.goBack()
        case .goForward:
            target = engineForwardURL
            browser.goForward()
        }
        let typed = typedURL != nil && typedURL == typedTarget
        if typed { typedTarget = nil }
        chromiumIssued = (typed, target)
        var front: [PageEvent] = [.issued(nil)]
        // A step to another place in the same document starts no navigation Chromium reports; nothing started.
        if let target, target.fragment != nil, WebKitPage.isSameDocument(target, as: page.committed?.url) {
            chromiumIssued = nil
            front.append(.loadingChanged(false))
        }
        return front
    }

    func chromiumPageDidCreate() {
        if let zoom = pageZoom, zoom != 1 { setEngineZoom(zoom) }
        // A page that slept muted wakes muted.
        if isMuted { chromiumView?.browser?.audioMuted = true }
    }

    /// Chromium's main-frame navigation policy, which is WebKit's (`policy(for:preferences:)`): web pages load,
    /// a clicked link may open elsewhere (`opensLinkElsewhere`), a top-level `data:` document and every other
    /// app's scheme are refused, and a clicked Boost link asks to add its Boost. Returns whether the navigation goes
    /// ahead, and tells the core it started.
    func chromiumWillNavigate(to address: String, userGesture: Bool, isRedirect: Bool, linkClick: Bool,
                              sendsForm: Bool) -> Bool {
        guard let url = URL(string: address) else { return false }
        let scheme = url.scheme?.lowercased() ?? ""
        if Self.webSchemes.contains(scheme) {
            // Only a link clicked in a page counts: the shell's own loads come without the person's gesture.
            if linkClick, !isRedirect, committedURL != nil, opensLinkElsewhere(url, modifiers: [], button: .left) {
                return false
            }
        } else if Self.internalSchemes.contains(scheme) {
            if scheme == "data" { return false }
        } else {
            // A Boost link the person clicked asks to add its Boost, as in a WebKit page; a form, Back or Forward,
            // or a redirect that reaches one keeps the other-app policy. Chromium counts a script answering the
            // person's click as a link (`linkClick`). Chromium pages still show no Boosts.
            if linkClick, !isRedirect, SharedBoost.isLink(url), let library = context.boostLibrary {
                library.askToAdd(from: url, in: pageView?.window)
            } else if userGesture {
                enqueue(PagePrompt(kind: .externalApp(scheme: scheme), origin: topOrigin, embeddingOrigin: nil,
                                   message: "", completion: { _ in }))
            }
            return false
        }
        mainFrameRequestSendsForm = sendsForm
        if isRedirect, let navigation = chromiumNavigation {
            if navigation.redirectedFrom == nil, let current = page.current, current.token == navigation.token {
                chromiumNavigation?.redirectedFrom = current.target
            }
            send(.didRedirect(navigation.token, url: url))
            mainFrameRedirected(navigation.token)
            return true
        }
        endPageLoad(.superseded)
        settlesWhenDownloadArrives = false
        // Chromium asks only about navigations to a new document.
        send(.willStartNavigation(url))
        lastToken += 1
        let token = NavigationToken(lastToken)
        chromiumNavigation = (token, chromiumIssued?.typed ?? false, nil)
        chromiumIssued = nil
        send(.didStartProvisional(token, url: url))
        return true
    }

    func chromiumDidCommit(_ address: String) {
        settlesWhenDownloadArrives = false
        hasTextInputSinceCommit = false
        let url = URL(string: address) ?? Self.blank
        mediaDocumentCommitted(url)
        let browser = chromiumView?.browser
        let document = Document(url: url, title: browser?.title ?? "",
                                hasOnlySecureContent: browser?.hasOnlySecureContent ?? false)
        let navigation = chromiumNavigation
        chromiumNavigation = navigation.map { ($0.token, false, nil) }
        redirectedFrom = navigation?.redirectedFrom
        readHistoryButtons()
        context.rememberVisit(url, navigation?.typed ?? false)
        context.recordHistory(url, document.title)
        send(.didCommit(navigation?.token, document: document, rememberedZoom: rememberedZoom(for: url)))
    }

    func chromiumDidFinish() {
        let token = chromiumNavigation?.token
        let finished = page.current?.phase == .committed && page.current?.token == token
        readHistoryButtons()
        send(.secureContentChanged(chromiumView?.browser?.hasOnlySecureContent ?? false))
        send(.didFinish(token))
        if finished, page.current == nil {
            finishedDocument = committedNavigationCount
            context.documentDidFinish(self)
        }
    }

    /// Chromium's network error codes (net/base/net_error_list.h) that mean the load was stopped, not that it
    /// failed: ERR_ABORTED, which Stop, a new navigation and a download all give.
    static let chromiumAborted = -3

    func chromiumDidFail(url: URL?, code: Int, text: String, committed: Bool) {
        let kind: PageFailure.Kind = code == Self.chromiumAborted ? .cancelled : .other
        let failure = PageFailure(kind: kind, url: url, code: code, domain: "Chromium",
                                  description: Self.chromiumErrorDescription(code: code, text: text))
        endPageLoad(.failed)
        let token = chromiumNavigation?.token
        send(committed ? .didFail(token, failure) : .didFailProvisional(token, inLoonWords(failure, of: token)))
    }

    /// A sentence for a Chromium network error, in the words WebKit's pages use for the common ones.
    static func chromiumErrorDescription(code: Int, text: String) -> String {
        switch code {
        case -105, -137: "A server with the specified hostname could not be found."
        case -102: "Could not connect to the server."
        case -106: "The Internet connection appears to be offline."
        case -7, -118: "The request timed out."
        case -299 ... -200: "A secure connection to the server could not be made."
        default: text.isEmpty ? "The page could not be loaded." : text
        }
    }

    /// Back and Forward as Chromium has them now, so a page that has finished loading never shows the list before it.
    private func readHistoryButtons() {
        guard let browser = chromiumView?.browser else { return }
        webCanGoBack = browser.canGoBack
        webCanGoForward = browser.canGoForward
    }

    func chromiumLoadingChanged(_ loading: Bool, canGoBack: Bool, canGoForward: Bool) {
        webCanGoBack = canGoBack
        webCanGoForward = canGoForward
        send(.loadingChanged(loading))
        redrawSoon()
    }

    func chromiumDialog(_ kind: LCDialogKind, message: String, defaultText: String, origin: String,
                        completion: @escaping (Bool, String?) -> Void) {
        let promptKind: PagePrompt.Kind = switch kind {
        case .alert: .alert
        case .confirm: .confirm
        default: .textInput(defaultText: defaultText)
        }
        enqueue(PagePrompt(kind: promptKind, origin: SiteOrigin(url: URL(string: origin)), embeddingOrigin: topOrigin,
                           message: message, completion: { response in
                               switch response {
                               case .ok: completion(true, nil)
                               case .text(let value): completion(true, value)
                               default: completion(false, nil)
                               }
                           }))
    }

    /// As `webView(_:decideMediaCapturePermissionsFor:initiatedBy:type:)`: only a real web origin of the page
    /// shown may ask, the site's remembered answer or a refusal this session answers at once, and a page that
    /// navigated meanwhile is refused.
    func chromiumMediaAccess(_ access: LCMediaAccess, origin: String, completion: @escaping (Bool) -> Void) {
        let permission: MediaPermission = access.contains(.camera) && access.contains(.microphone) ? .cameraAndMicrophone
            : access.contains(.camera) ? .camera : .microphone
        let top = topOrigin
        guard let requester = SiteOrigin(url: URL(string: origin)), requester.isWeb else { return completion(false) }
        if let remembered = rememberedMediaAnswer(top: top, requester: requester, permission: permission) {
            return completion(remembered)
        }
        let key = BrowserContext.PermissionKey(top: top, requester: requester, permission: permission)
        if context.isDenied(key) { return completion(false) }
        enqueue(PagePrompt(kind: .permission(permission), origin: requester, embeddingOrigin: top, message: "",
                           remember: mediaAnswerMemory(top: top, requester: requester, permission: permission),
                           completion: { [weak self] response in
                               guard response == .allow, let self, !self.isClosed, self.topOrigin == top else {
                                   if response == .deny { self?.context.rememberDenial(key) }
                                   return completion(false)
                               }
                               completion(true)
                           }))
    }

    /// A download Chromium is about to start: Loon's download center takes it, with quarantine, and gives the
    /// file it writes to. A tab whose own first navigation it was has no page to keep (T39).
    func chromiumDownloadWillBegin(_ identifier: UInt32, url: URL?, suggestedName: String) -> String? {
        let current = page.current?.token
        if !hasShownPage, let current { send(.becameDownload(current, isWebApp: appName != nil)) }
        guard let item = context.downloads.adoptChromium(identifier, sourceURL: url, suggestedFilename: suggestedName,
                                                         profileID: context.profile.id, pageURL: committedURL),
              let partial = item.partial?.url else { return nil }
        startedDownloads.removeAll { $0.state != .inProgress }
        startedDownloads.append(item)
        if settlesWhenDownloadArrives, !hasShownPage {
            settlesWhenDownloadArrives = false
            Task { @MainActor [weak self] in
                guard let self, !isClosed, !hasShownPage, page.current == nil else { return }
                host?.tabDidBecomeDownloadOnly(self)
            }
        }
        return partial.path
    }
}
