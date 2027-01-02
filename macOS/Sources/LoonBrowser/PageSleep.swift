// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import LoonCore
import WebKit

/// Decides when a background page sleeps: its history is saved and its page released, as closing a kept tab
/// does, and its row stays. Selecting the row loads it again with that history and scroll position.
///
/// Two triggers. While macOS reports memory pressure (warning or critical), the background page seen longest
/// ago sleeps at once and one more every `pressurePace`, favorites after every other page. And once a minute,
/// pages unseen for `unseenInterval` sleep, favorites never. A page that is protected stays loaded under both.
@MainActor
final class PageSleep {
    /// Why a page must stay loaded.
    enum Protection: Equatable {
        case onScreen, recentlySeen, favorite, mediaPlaying, fullScreen, smallVideo, capturing, typedInto, loading, prompting
        case downloading, noSavedHistory, nothingToRelease
    }

    enum Trigger { case pressure, unseen }

    /// Tells the page's tab when one of its documents first receives text input by any means (typing, paste, drop,
    /// dictation), from every frame, cross-site ones included, in a script world of its own that pages cannot see
    /// or reach. The tab hears it as it happens, so deciding needs no answer from a page WebKit may have suspended.
    /// `input` alone misses text a page takes itself: web editors cancel a paste, Lexical also text that arrives
    /// without a key (`beforeinput` only), and a web terminal every key press, so a character typed in a field counts
    /// too. Keys that scroll, copy or leave the page give it no text. The Chromium helper runs the same script
    /// (`kTextInputScript`).
    /// It also says once when that was in a password field, and nothing of what was typed, for `PasskeyOffer`.
    /// A document restored from the back-forward cache tells again, after its restore has finished, since its
    /// commit cleared the tab's mark.
    static let textInputWorld = WKContentWorld.world(name: "LoonTextInput")
    static let textInputMessage = "loonTextInput"
    static let textInputScript = WKUserScript(source: """
        (function () {
          var entered = false, password = false;
          function tell(inPassword) { window.webkit.messageHandlers.\(textInputMessage).postMessage(inPassword); }
          function typesText(event) {
            var field = event.composedPath()[0];
            return (event.key || '').length === 1 && !event.metaKey && !event.ctrlKey &&
              (field.isContentEditable || /^(input|textarea)$/i.test(field.tagName));
          }
          ['input', 'beforeinput', 'paste', 'drop', 'keydown'].forEach(function (type) {
            addEventListener(type, function (event) {
              if (type === 'keydown' && !typesText(event)) return;
              if (!entered) { entered = true; tell(false); }
              if (!password && event.composedPath()[0].type === 'password') { password = true; tell(true); }
            }, true);
          });
          window.addEventListener('pageshow', function (event) { if (event.persisted && entered) setTimeout(tell, 0, false); }, true);
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: textInputWorld)

    /// Routes `textInputScript`'s messages to the page's own view.
    final class TextInputMessages: NSObject, WKScriptMessageHandler {
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                guard let page = message.webView as? PageWebView else { return }
                if message.body as? Bool == true {
                    page.onPasswordInput?(message.frameInfo.securityOrigin.host)
                } else {
                    page.onTextInput?()
                }
            }
        }
    }

    /// How long a page's web process has to answer whether media plays. A page that does not answer counts as
    /// silent: WebKit suspends background pages but never one playing sound, and a busy or hung page must not
    /// hold up every later check.
    static let answerTimeout: Duration = .seconds(1)

    /// A page seen this recently stays loaded under pressure, so switching back and forth never reloads.
    static let recentInterval: TimeInterval = 2 * 60
    static let unseenInterval: TimeInterval = 30 * 60

    /// Test seams: the clock that says when pages were seen, and the pause between pages under pressure.
    var now: () -> Date = Date.init
    var pressurePace: TimeInterval = 5

    private unowned let application: BrowserApplication // lint-allow: no-unowned owner reference, to become weak
    /// When each live page was last on screen, or was created if it never was. In memory only: a page loaded
    /// after a launch counts from then.
    private var lastSeen: [NodeID: Date] = [:]
    private var shown: Set<NodeID> = []
    private(set) var isUnderPressure = false
    private var pressureTimer: Timer?
    private var unseenTimer: Timer?
    private var pressureSource: DispatchSourceMemoryPressure?
    /// A check is waiting on WebKit's answer about media; another must not choose the same page meanwhile.
    private var isChoosing = false

    init(application: BrowserApplication) {
        self.application = application
    }

    /// Listens to macOS memory pressure and starts the minute check. Hidden runs never call it: their tests
    /// post pressure and move the clock themselves, and never react to the Mac's real pressure.
    func start() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let event = source?.data else { return }
            MainActor.assumeIsolated { self?.pressureChanged(underPressure: !event.contains(.normal)) }
        }
        source.activate()
        pressureSource = source
        // The source reports changes only, so a launch while pressure already lasts reads the level once.
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0, level >= 2 {
            pressureChanged(underPressure: true)
        }
        unseenTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleepUnseenPages() }
        }
    }

    func stop() {
        pressureSource?.cancel()
        pressureSource = nil
        pressureTimer?.invalidate()
        pressureTimer = nil
        unseenTimer?.invalidate()
        unseenTimer = nil
    }

    // MARK: What is seen

    /// Records what windows show now. A page that leaves the screen counts as seen until this moment.
    func screenDidChange(_ onScreen: Set<NodeID>) {
        let time = now()
        for id in shown.symmetricDifference(onScreen) { lastSeen[id] = time }
        shown = onScreen
    }

    func pageCreated(_ id: NodeID) { lastSeen[id] = now() }

    func pageReleased(_ id: NodeID) { lastSeen[id] = nil }

    // MARK: Triggers

    func pressureChanged(underPressure: Bool) {
        isUnderPressure = underPressure
        pressureTimer?.invalidate()
        pressureTimer = nil
        guard underPressure else { return }
        sleepOnePageUnderPressure()
        pressureTimer = Timer.scheduledTimer(withTimeInterval: pressurePace, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleepOnePageUnderPressure() }
        }
    }

    /// The background page seen longest ago that may sleep, favorites last.
    func sleepOnePageUnderPressure() {
        guard isUnderPressure, !isChoosing else { return }
        screenDidChange(application.nodesOnScreen)
        let favorites = application.liveTabs.keys.filter(isFavorite)
        let order = oldestFirst(application.liveTabs.keys.filter { !isFavorite($0) }) + oldestFirst(favorites)
        isChoosing = true
        Task { @MainActor in
            defer { self.isChoosing = false }
            for id in order {
                guard self.isUnderPressure else { return }
                if await self.protection(of: id, trigger: .pressure) == nil {
                    self.application.sleep(id)
                    return
                }
            }
        }
    }

    /// Every page out of view for `unseenInterval` that may sleep, except favorites.
    func sleepUnseenPages() {
        guard !isChoosing else { return }
        screenDidChange(application.nodesOnScreen)
        let order = oldestFirst(Array(application.liveTabs.keys))
        isChoosing = true
        Task { @MainActor in
            defer { self.isChoosing = false }
            for id in order {
                if await self.protection(of: id, trigger: .unseen) == nil { self.application.sleep(id) }
            }
        }
    }

    private func oldestFirst(_ ids: [NodeID]) -> [NodeID] {
        ids.sorted { (lastSeen[$0] ?? .distantPast) < (lastSeen[$1] ?? .distantPast) }
    }

    private func isFavorite(_ id: NodeID) -> Bool {
        if case .favorites = application.state.nodes[id]?.container { true } else { false }
    }

    // MARK: Protection

    /// Why `id` must stay loaded now, or nil when it may sleep. Asks the page's web process last whether media
    /// plays, and checks the rest again after that answer, since the page may have changed meanwhile.
    func protection(of id: NodeID, trigger: Trigger) async -> Protection? {
        if let reason = immediateProtection(of: id, trigger: trigger) { return reason }
        guard let tab = application.liveTabs[id], let page = tab.pageView else { return .nothingToRelease }
        if await page.isPlayingMedia(timeout: Self.answerTimeout) == true { return .mediaPlaying }
        guard application.liveTabs[id] === tab, tab.pageView === page else { return .nothingToRelease }
        return immediateProtection(of: id, trigger: trigger)
    }

    /// The page's media state, or nil when no answer comes within `timeout`. WebKit's request cannot be
    /// cancelled, so a late answer is dropped. Only the completion handler waits on it, and it holds no view: a page
    /// that sleeps meanwhile frees its web view and process at once.
    static func mediaPlaybackState(of webView: WKWebView, timeout: Duration = answerTimeout) async -> WKMediaPlaybackState? {
        @MainActor final class Once {
            var continuation: CheckedContinuation<WKMediaPlaybackState?, Never>?
            func resume(_ value: WKMediaPlaybackState?) {
                continuation?.resume(returning: value)
                continuation = nil
            }
        }
        let once = Once()
        return await withCheckedContinuation { continuation in
            once.continuation = continuation
            webView.requestMediaPlaybackState { state in MainActor.assumeIsolated { once.resume(state) } }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                once.resume(nil)
            }
        }
    }

    /// Every protection that needs no answer from WebKit.
    func immediateProtection(of id: NodeID, trigger: Trigger) -> Protection? {
        guard let tab = application.liveTabs[id], let page = tab.pageView, !tab.isClosed, !tab.isCrashed,
              application.state.nodes[id] != nil else { return .nothingToRelease }
        if application.nodesOnScreen.contains(id) { return .onScreen }
        let unseen = now().timeIntervalSince(lastSeen[id] ?? .distantPast)
        switch trigger {
        case .pressure where unseen < Self.recentInterval: return .recentlySeen
        case .unseen where unseen < Self.unseenInterval: return .recentlySeen
        case .unseen where isFavorite(id): return .favorite
        default: break
        }
        if page.isShowingFullScreen { return .fullScreen }
        if application.smallVideo.holds(id) { return .smallVideo }
        if page.isCapturingMedia { return .capturing }
        if tab.hasTextInputSinceCommit { return .typedInto }
        if tab.isLoading { return .loading }
        if !tab.prompts.isEmpty { return .prompting }
        if tab.hasDownloadInProgress { return .downloading }
        // A Chromium page keeps no saved history (`BrowserTab.sessionStateData`): it wakes at its address.
        if tab.sessionStateData == nil, tab.engine == .webkit { return .noSavedHistory }
        return tab.playsSound ? .mediaPlaying : nil
    }
}
