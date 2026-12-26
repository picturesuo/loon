// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime
import LoonWebKit
import WebKit

/// One page: a WebKit view driven by Loon's `PageLifecycle`, which decides what the window shows.
@MainActor
final class LivingPage: NSObject {
    private(set) var state = PageLifecycle.initial
    private(set) var webView: WKWebView?
    /// The page, its address or its buttons changed.
    var onChange: () -> Void = {}
    /// A page committed, or its address or title changed.
    var onRecord: (URL, String) -> Void = { _, _ in }
    /// The page opened a window of its own, such as a sign-in.
    var onPopup: (LivingPage) -> Void = { _ in }
    var onClose: () -> Void = {}
    /// Shows a page's question over the window it is in.
    var ask: (NSAlert) async -> NSApplication.ModalResponse = { _ in .cancel }
    var dismissQuestions: () -> Void = {}
    var chooseFiles: (NSOpenPanel) async -> NSApplication.ModalResponse = { _ in .cancel }

    private let configuration: WKWebViewConfiguration
    private var observations: [NSKeyValueObservation] = []
    private var pending: [PageEvent] = []
    private var isDraining = false
    private var tokens = NSMapTable<WKNavigation, NSNumber>.weakToStrongObjects()
    private var lastToken: UInt64 = 0
    /// A file the page's response turned out to be, told once WebKit reports the load it was refused for.
    private var refusedFile: URL?

    init(_ configuration: WKWebViewConfiguration) {
        self.configuration = configuration
    }

    // MARK: Commands

    func load(_ url: URL) { send(blocked(url) ?? .navigate(url, rememberedZoom: nil)) }

    func reload() {
        if case .failed(let url?, _) = state.overlay, let blocked = blocked(url) { return send(blocked) }
        send(.reload)
    }

    func stop() { send(.stop) }

    /// Back from an error is the page still under it.
    func goBack() {
        if case .failed = state.overlay {
            send(.goBack(to: state.committed?.url ?? URL(string: "about:blank")!))
        } else if let url = webView?.backForwardList.backItem?.url {
            send(.goBack(to: url))
        }
    }

    func goForward() {
        if let url = webView?.backForwardList.forwardItem?.url { send(.goForward(to: url)) }
    }

    func close() { send(.close) }

    private func blocked(_ url: URL) -> PageEvent? {
        AddressInput.blockedPortMessage(for: url).map { .navigateBlocked(url, WebKitPage.blockedFailure(url, $0)) }
    }

    // MARK: What the window shows

    var failure: PageFailure? { if case .failed(_, let failure) = state.overlay { failure } else { nil } }
    var canGoBack: Bool { failure != nil || webView?.canGoBack == true }
    var canGoForward: Bool { failure == nil && webView?.canGoForward == true }
    var isLoading: Bool { PageLifecycle.isLoading(state) }

    var address: AddressDisplay {
        let url = PageLifecycle.addressURL(state)
        // The lock speaks for the document on screen only, never for one still on its way or one that failed.
        let secure = failure == nil && url == state.committed?.url && state.committed?.hasOnlySecureContent == true
        return AddressDisplay.make(url: url, hasOnlySecureContent: secure)
    }

    // MARK: The lifecycle

    /// Reduces one event and runs its effects before any event they raise, as `PageLifecycle` requires.
    private func send(_ event: PageEvent) {
        pending.append(event)
        guard !isDraining else { return }
        isDraining = true
        while !pending.isEmpty {
            let (next, effects) = PageLifecycle.reduce(state, pending.removeFirst())
            state = next
            effects.forEach(run)
        }
        isDraining = false
        onChange()
    }

    private func run(_ effect: PageEffect) {
        switch effect {
        case .createWebView: makeWebView()
        case .load(let url):
            if let blocked = blocked(url) { pending.insert(blocked, at: 0) } else { issue { $0.load(URLRequest(url: url)) } }
        case .reload: issue { $0.reload() }
        case .goBack: issue { $0.goBack() }
        case .goForward: issue { $0.goForward() }
        case .stopLoading: webView?.stopLoading()
        case .setZoom(let zoom): webView?.pageZoom = zoom
        case .record(let url, let title): onRecord(url, title)
        case .dismissPrompts: dismissQuestions()
        case .releaseWebView:
            observations = []
            webView?.navigationDelegate = nil
            webView?.uiDelegate = nil
            webView?.removeFromSuperview()
            webView = nil
        case .restoreSession, .rememberZoom, .scheduleSessionSave, .settleDownloadOnly, .redraw, .redrawProgress: break
        }
    }

    /// The lifecycle must learn a navigation's token before any event raised while starting it.
    private func issue(_ start: (WKWebView) -> WKNavigation?) {
        guard let webView else { return }
        var front: [PageEvent] = [.issued(token(start(webView)))]
        // A step within one document starts nothing WebKit will report.
        if !webView.isLoading { front.append(.loadingChanged(false)) }
        pending.insert(contentsOf: front, at: 0)
    }

    private func token(_ navigation: WKNavigation?) -> NavigationToken? {
        guard let navigation else { return nil }
        if let known = tokens.object(forKey: navigation) { return NavigationToken(known.uint64Value) }
        lastToken += 1
        tokens.setObject(NSNumber(value: lastToken), forKey: navigation)
        return NavigationToken(lastToken)
    }

    private func makeWebView() {
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.isInspectable = true
        self.webView = webView
        func watch<Value>(_ keyPath: KeyPath<WKWebView, Value>,
                          _ event: @escaping @MainActor (WKWebView) -> PageEvent?) -> NSKeyValueObservation {
            webView.observe(keyPath) { [weak self] webView, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let event = event(webView) { self.send(event) } else { self.onChange() }
                }
            }
        }
        observations = [
            watch(\.title) { .titleChanged($0.title ?? "", loading: $0.isLoading) },
            watch(\.url) { .urlChanged($0.url, loading: $0.isLoading) },
            watch(\.isLoading) { .loadingChanged($0.isLoading) },
            watch(\.hasOnlySecureContent) { .secureContentChanged($0.hasOnlySecureContent) },
            watch(\.canGoBack) { _ in nil },
            watch(\.canGoForward) { _ in nil },
        ]
    }
}

// MARK: - Navigation

extension LivingPage: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        let isMainFrame = action.targetFrame?.isMainFrame ?? true
        if action.shouldPerformDownload {
            refuseFile(url)
            return .cancel
        }
        switch url.scheme?.lowercased() {
        case "http", "https", "about", "blob": break
        // At the top level a data: document can pose as another site's page.
        case "data" where !isMainFrame: break
        case let scheme:
            if isMainFrame, action.navigationType == .linkActivated {
                let alert = question("\(AppIdentity.displayName) does not open \(scheme ?? "these") links yet.", from: action.sourceFrame)
                Task { _ = await ask(alert) }
            }
            return .cancel
        }
        if action.targetFrame?.isMainFrame == true, !WebKitPage.isSameDocument(url, as: webView.url) {
            send(.willStartNavigation(url))
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame else { return .allow }
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        let isAttachment = disposition.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment")
        guard isAttachment || !response.canShowMIMEType else { return .allow }
        refusedFile = response.response.url
        return .cancel
    }

    private func refuseFile(_ url: URL) {
        send(.navigateBlocked(url, WebKitPage.blockedFailure(url, "This link is a file, and \(AppIdentity.displayName) does not save files yet.")))
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        refusedFile = nil
        send(.didStartProvisional(token(navigation), url: webView.url))
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        send(.didRedirect(token(navigation), url: webView.url))
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // `webView.url` may already name a load issued after WebKit sent this commit.
        guard let url = webView.backForwardList.currentItem?.url ?? webView.url else { return }
        send(.didCommit(token(navigation), document: Document(url: url, title: webView.title ?? "",
                                                             hasOnlySecureContent: webView.hasOnlySecureContent),
                        rememberedZoom: nil))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { send(.didFinish(token(navigation))) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        send(.didFailProvisional(token(navigation), WebKitPage.failure(from: error)))
        if let refusedFile {
            self.refusedFile = nil
            refuseFile(refusedFile)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        send(.didFail(token(navigation), WebKitPage.failure(from: error)))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { send(.processTerminated) }
}

// MARK: - What pages ask for

extension LivingPage: WKUIDelegate {
    /// A link meant for a new tab opens here, since there are no tabs. A window a script opens keeps its tie to this
    /// page, which sign-ins need to report back.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.navigationType == .linkActivated {
            if let url = action.request.url, AddressInput.isWebAddress(url) { load(url) }
            return nil
        }
        let popup = LivingPage(configuration)
        popup.send(.attachView(rememberedZoom: nil))
        onPopup(popup)
        return popup.webView
    }

    func webViewDidClose(_ webView: WKWebView) { onClose() }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask(question(message, from: frame))
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let alert = question(message, from: frame)
        alert.addButton(withTitle: "Cancel")
        return await ask(alert) == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        let alert = question(prompt, from: frame)
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: defaultText ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 230, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        return await ask(alert) == .alertFirstButtonReturn ? field.stringValue : nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return await chooseFiles(panel) == .OK ? panel.urls : nil
    }

    /// Names the site that asks, so a page's words never read as the app's.
    private func question(_ message: String, from frame: WKFrameInfo) -> NSAlert {
        let alert = NSAlert()
        let host = frame.securityOrigin.host
        alert.messageText = host.isEmpty ? "This page says" : "\(host) says"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        return alert
    }
}
