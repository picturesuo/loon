// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit

/// What Loon's page area, find bar, pictures, sleep and site icons need from the view a page draws in, whichever
/// engine draws it: `PageWebView` for WebKit, `ChromiumPageView` for Chromium. Navigation and page state go
/// through the tab (`BrowserTab`), never through the view.
@MainActor
protocol PageView: NSView {
    /// Set by the page area showing this view (`PageWebView.dialogKeyHandler`).
    var dialogKeyHandler: ((NSEvent) -> Bool)? { get set }
    /// Set by the page area showing this view: a click into the page, or the page taking the keyboard.
    var onFocusRequest: (() -> Void)? { get set }
    /// Set by a Peek showing this view (`PageWebView.escapeHandler`).
    var escapeHandler: (() -> Bool)? { get set }
    /// Set by the page's tab: the view got another width.
    var onWidthChange: (() -> Void)? { get set }
    /// The view to give the keyboard to.
    var keyView: NSView { get }
    /// Searches the page for `query` from its selection, wrapping around, case-insensitively, and selects the
    /// match. `completion` gets whether one was found, or nil when the page went away first.
    func findString(_ query: String, backwards: Bool, fromMatchStart: Bool,
                    completion: @escaping @MainActor (Bool?) -> Void)
    /// Ends a search when the find bar closes: the current match stays selected, the other matches lose
    /// their highlights.
    func endFind()
    /// A picture of the visible page. `afterScreenUpdates` waits for the next frame first.
    func pagePicture(afterScreenUpdates: Bool) async throws -> NSImage
    /// Runs `body` as the body of an async function with `arguments` bound to its parameter names, and returns
    /// what it returned, as JSON values: WebKit runs it in Loon's own script world, which pages cannot see;
    /// Chromium runs it in the page's world (docs/architecture.md).
    func runScript(_ body: String, arguments: [String: Any]) async throws -> Any?
    /// `runScript` for a script that waits in the page for as long as the document lives: nothing holds the view
    /// meanwhile, so a page still waiting can close, and WebKit can suspend one out of view. Each call
    /// takes the place of the one before it, whose answer may not come. `completion` gets nil when the script failed,
    /// and may never be called once the document has gone.
    func runWaitingScript(_ body: String, arguments: [String: Any], completion: @escaping @MainActor (Any?) -> Void)
    /// Whether the page plays sound or video now, or nil when it does not answer within `timeout`.
    func isPlayingMedia(timeout: Duration) async -> Bool?
    var isShowingFullScreen: Bool { get }
    var isCapturingMedia: Bool { get }
}

extension PageView {
    /// Whether the page is full screen in a window of WebKit's own rather than in `window`, the browser window it
    /// belongs to. WebKit puts it back when full screen ends; Chromium never takes it out.
    func isFullScreen(outside window: NSWindow?) -> Bool {
        isShowingFullScreen && self.window != nil && self.window !== window
    }

    func leaveFullScreen() {
        Task { _ = try? await runScript("await document.exitFullscreen()", arguments: [:]) }
    }
}

/// The error a page's script or picture returns when its page is gone or refused.
struct PageViewError: Error {}

/// What an `<input type=file>` asks for.
struct OpenPanelOptions: Equatable {
    var allowsMultipleSelection = false
    var allowsDirectories = false
}

extension PageWebView: PageView {
    var keyView: NSView { self }

    func findString(_ query: String, backwards: Bool, fromMatchStart: Bool,
                    completion: @escaping @MainActor (Bool?) -> Void) {
        if fromMatchStart {
            // Only the page's selection moves; form values, scroll and focus are untouched. It runs in
            // Loon's own content world, so a page that wraps `getSelection` or `collapseToStart`
            // never sees or intercepts the call. It does not hide the match WebKit selects next.
            evaluateJavaScript("getSelection().rangeCount && getSelection().collapseToStart()",
                               in: nil, in: .defaultClient, completionHandler: nil)
        }
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.caseSensitive = false
        configuration.wraps = true
        find(query, configuration: configuration) { [weak self] result in
            MainActor.assumeIsolated { completion(self == nil ? nil : result.matchFound) }
        }
    }

    /// WebKit's find selects the match and highlights nothing else, so there is nothing to end.
    func endFind() {}

    func pagePicture(afterScreenUpdates: Bool) async throws -> NSImage {
        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = afterScreenUpdates
        return try await takeSnapshot(configuration: configuration)
    }

    func runScript(_ body: String, arguments: [String: Any]) async throws -> Any? {
        try await callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: .defaultClient)
    }

    func runWaitingScript(_ body: String, arguments: [String: Any], completion: @escaping @MainActor (Any?) -> Void) {
        waitingScript += 1
        let script = waitingScript
        onWaitingScriptAnswer = completion
        // The call ends at once and the answer comes as a message: WebKit never suspends a page out of view while a
        // call into it waits.
        callAsyncJavaScript("""
            const answer = value => webkit.messageHandlers.\(WaitingScriptMessages.name).postMessage([loonScript, value ?? null]);
            (async () => {
            \(body)
            })().then(answer, () => answer(null));
            """, arguments: arguments.merging(["loonScript": script]) { $1 }, in: nil, in: .defaultClient) { [weak self] result in
            if case .failure = result { self?.waitingScriptAnswered(script, with: nil) }
        }
    }

    func isPlayingMedia(timeout: Duration) async -> Bool? {
        await PageSleep.mediaPlaybackState(of: self, timeout: timeout).map { $0 == .playing }
    }

    var isShowingFullScreen: Bool { fullscreenState != .notInFullscreen }
    var isCapturingMedia: Bool { cameraCaptureState != .none || microphoneCaptureState != .none }
}
