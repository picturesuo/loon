// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import WebKit

/// What a page's sound and video are doing, and Loon's mute, pause and play for them.
///
/// WebKit itself says whether a page sounds and mutes all of it, by undocumented names (`WKWebView.answersSound`). A
/// script in a world of its own, which pages cannot see or reach, watches every frame's `<audio>` and `<video>` elements,
/// tells the page's tab when one starts, stops or changes volume, and pauses or plays them when the tab asks. It sees
/// elements in the document and any it heard an event from; Web Audio, a player outside the document or inside a shadow
/// root is out of its reach.
///
/// Without WebKit's names the script's reports stand in, the script mutes the elements, and WebKit's public playback
/// state (`MediaWatch`) tells of sound the script cannot see or mute. That state also counts silent clips and idle Web
/// Audio as playing.
@MainActor
enum PageMedia {
    static let world = WKContentWorld.world(name: "LoonMedia")
    static let message = "loonMedia"

    /// Each frame names itself with a random identifier and greets the tab at document start; the reply says whether
    /// the tab is muted. It reports `{frame, audible, playing, resumable}` whenever that changes, and `{frame, gone}`
    /// when its document goes away. `audible` counts an element Loon muted as audible, so a muted row still knows its
    /// page has sound. The tab's commands reach it through `window.__loonMedia`, a name only this world sees.
    static let script = WKUserScript(source: """
        (function () {
          if (window.__loonMedia) return;
          var frame = Math.random().toString(36).slice(2) + Date.now().toString(36);
          var handler = window.webkit.messageHandlers.\(message);
          var muted = false;
          var loonMuted = new WeakSet();
          var heard = new Set();
          var paused = [];
          var last = '';
          var queued = false;
          function elements() {
            var found = new Set(document.querySelectorAll('audio, video'));
            heard.forEach(function (el) { if (el.isConnected) found.add(el); else heard.delete(el); });
            return Array.from(found);
          }
          function hasAudio(el) {
            if (el.audioTracks && el.readyState >= 1) return el.audioTracks.length > 0;
            return true;
          }
          function quiet(el) { return el.volume === 0 || (el.muted && !loonMuted.has(el)); }
          function hush(el) { if (muted && !el.muted) { loonMuted.add(el); el.muted = true; } }
          function report() {
            queued = false;
            var audible = false, playing = false;
            elements().forEach(function (el) {
              if (el.paused || el.ended) return;
              playing = true;
              if (!quiet(el) && hasAudio(el)) audible = true;
            });
            paused = paused.filter(function (el) { return el.isConnected && el.paused; });
            var state = { frame: frame, audible: audible, playing: playing, resumable: paused.length > 0 };
            var text = JSON.stringify(state);
            if (text === last) return;
            last = text;
            handler.postMessage(state);
          }
          function soon() { if (!queued) { queued = true; setTimeout(report, 0); } }
          function heardFrom(event) {
            var el = event.target;
            if (!(el instanceof HTMLMediaElement)) return;
            heard.add(el);
            if (event.type === 'play' || event.type === 'volumechange' || event.type === 'loadstart') hush(el);
            if (event.type === 'play') paused = paused.filter(function (other) { return other !== el; });
            soon();
          }
          ['play', 'playing', 'pause', 'ended', 'volumechange', 'emptied', 'loadstart', 'loadedmetadata'].forEach(function (type) {
            document.addEventListener(type, heardFrom, true);
          });
          function apply() {
            elements().forEach(function (el) {
              if (muted) hush(el);
              else if (loonMuted.has(el)) { loonMuted.delete(el); el.muted = false; }
            });
            soon();
          }
          function greet() {
            last = '';
            handler.postMessage({ frame: frame, hello: true }).then(function (answer) {
              muted = !!(answer && answer.muted);
              apply();
            }, function () {});
          }
          window.__loonMedia = function (command) {
            if (command === 'mute' || command === 'unmute') { muted = command === 'mute'; apply(); }
            else if (command === 'pause') {
              elements().forEach(function (el) { if (!el.paused && !el.ended) { el.pause(); paused.push(el); } });
              soon();
            } else if (command === 'play') {
              var resuming = paused;
              paused = [];
              resuming.forEach(function (el) { if (el.isConnected) el.play().catch(function () {}); });
              soon();
            }
            return true;
          };
          window.addEventListener('pagehide', function (event) {
            if (!event.persisted) handler.postMessage({ frame: frame, gone: true });
          }, true);
          window.addEventListener('pageshow', function (event) { if (event.persisted) greet(); }, true);
          greet();
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)

    /// One frame's report.
    struct Report: Equatable {
        var audible = false
        var playing = false
        var resumable = false
    }

    /// Routes the script's messages to the page's tab, and answers each frame's greeting with the tab's mute.
    final class Messages: NSObject, WKScriptMessageHandlerWithReply {
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor (Any?, String?) -> Void) {
            MainActor.assumeIsolated {
                guard let body = message.body as? [String: Any], let frame = body["frame"] as? String,
                      let webView = message.webView as? PageWebView else { return replyHandler(nil, nil) }
                replyHandler(webView.onMediaMessage?(frame, body, message.frameInfo), nil)
            }
        }
    }
}

extension WKWebView {
    /// Whether this WebKit has the undocumented names used here. Tests turn it off to run what stands in for them.
    static var answersSound = ["_isPlayingAudio", "_mediaMutedState", "_setPageMuted:"].allSatisfy {
        instancesRespond(to: NSSelectorFromString($0))
    }

    /// The page makes sound, or would if it were not muted, Web Audio included. An element with its volume up counts even
    /// when its audio track holds only silence. False without `answersSound`.
    @objc dynamic var isSounding: Bool { Self.answersSound && value(forKey: "_isPlayingAudio") as? Bool == true }

    @objc class func keyPathsForValuesAffectingIsSounding() -> Set<String> {
        instancesRespond(to: NSSelectorFromString("_isPlayingAudio")) ? ["_isPlayingAudio"] : []
    }

    /// Silences every sound of the page, the pages it goes on to included.
    var isSoundMuted: Bool {
        get { mutedMedia & 1 != 0 }
        // The other bits mute the camera, microphone and screen capture. Key-value coding finds `_setPageMuted:`.
        set { setValue(newValue ? mutedMedia | 1 : mutedMedia & ~1, forKey: "pageMuted") }
    }

    private var mutedMedia: UInt { value(forKey: "_mediaMutedState") as? UInt ?? 0 }
}

/// Without `WKWebView.answersSound`, asks WebKit every `interval` whether pages play media, since a page's script cannot
/// see sound made through Web Audio. `BrowserTab` sets the answer beside what its frames report.
///
/// Only pages on screen are asked, and pages whose last answer was that they play. Asking a page wakes it, and WebKit
/// suspends pages out of view to save power and memory unless they play; a page cannot start sound without a person's
/// click or key on it, so its sound starts while it is on screen, and is followed from then until it stops.
@MainActor
final class MediaWatch {
    var interval: TimeInterval = 2 {
        didSet { if timer != nil { start() } }
    }
    private unowned let application: BrowserApplication
    private var timer: Timer?
    /// Pages whose answer is still awaited, so a slow page is not asked again meanwhile.
    private var asking: Set<ObjectIdentifier> = []

    init(application: BrowserApplication) {
        self.application = application
    }

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Asks each live page once; a page that does not answer within `PageSleep.answerTimeout` keeps what it had.
    func check() {
        guard !WKWebView.answersSound else { return }
        let onScreen = application.nodesOnScreen
        for tab in application.liveTabs.values where !tab.isClosed && (tab.webKitPlaying || onScreen.contains(tab.nodeID)) {
            let key = ObjectIdentifier(tab)
            guard let webView = tab.webView, !asking.contains(key) else { continue }
            asking.insert(key)
            Task { @MainActor [weak self, weak tab] in
                let state = await PageSleep.mediaPlaybackState(of: webView)
                self?.asking.remove(key)
                if let state, let tab, tab.webView === webView { tab.webKitPlaybackChanged(state == .playing) }
            }
        }
    }
}
