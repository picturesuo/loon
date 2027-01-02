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
/// elements in the document, any it heard an event from, and once the page sounds those in open shadow roots; Web Audio
/// and a player outside the document are out of its reach.
///
/// Without WebKit's names the script's reports stand in, the script mutes the elements, and WebKit's public playback
/// state (`MediaWatch`) tells of sound the script cannot see or mute. That state also counts silent clips and idle Web
/// Audio as playing.
@MainActor
enum PageMedia {
    static let world = WKContentWorld.world(name: "LoonMedia")
    static let message = "loonMedia"

    /// Each frame names itself with a random identifier and greets the tab at document start; the reply says whether
    /// the tab is muted and whether its media wait for the person (`BrowserTab.waitsToPlay`): an element that plays by
    /// itself is then paused, once, so a site that insists and a media key still work, until the person clicks or types in
    /// its frame. It reports `{frame, audible, playing, resumable, video}` whenever that changes, and `{frame, gone}` when
    /// its document goes away. `audible` counts an element Loon muted as audible, so a muted row still knows its page has
    /// sound. `video` is the video that may go to the small window (`SmallVideoController`): its area, its place as shares
    /// of the frame, and which frame that is. The one there tells its `progress` and its place, or that the page `lost` it.
    /// When the page stops that video and plays another, as an ad player does at each advert, the other goes there instead,
    /// unless the person paused it in the small window.
    /// The tab's commands reach it through `window.__loonMedia`, a name only this world sees.
    static let script = WKUserScript(source: """
        (function () {
          if (window.__loonMedia) return;
          var frame = Math.random().toString(36).slice(2) + Date.now().toString(36);
          var handler = window.webkit.messageHandlers.\(message);
          var muted = false, waits = false;
          var heldBack = new WeakSet();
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
          // Whether the video's player says it plays an advert, by the marks common players put around it, such as
          // `ad-showing` and `jw-flag-ads`.
          function inAdvert(el) {
            for (var at = el; at; at = at.parentElement || at.getRootNode().host) {
              for (var i = 0; i < at.classList.length; i++) {
                if (/(^|[-_])(ads?[-_](showing|playing|interrupting|loading)|flag[-_]ads)($|[-_])/.test(at.classList[i])) return true;
              }
            }
            return false;
          }
          function holdBack(el) { if (waits && !el.paused && !heldBack.has(el)) { heldBack.add(el); el.pause(); } }
          ['mousedown', 'keydown'].forEach(function (type) {
            window.addEventListener(type, function (event) { if (event.isTrusted) waits = false; }, true);
          });
          function hush(el) { if (muted && !el.muted) { loonMuted.add(el); el.muted = true; } }
          function largestVideo() {
            var largest = null, area = 0;
            elements().forEach(function (el) {
              if (!(el instanceof HTMLVideoElement) || el.paused || el.ended || !el.videoWidth) return;
              if (el.disablePictureInPicture || quiet(el) || !hasAudio(el)) return;
              var box = el.getBoundingClientRect(), size = box.width * box.height;
              if (!largest || size > area) { largest = el; area = size; }
            });
            return largest && { element: largest, area: area };
          }
          // A box of this size at this point, shrunk and moved until all of it is in view: left, top, width and height as
          // shares of the window, which stay true when the page gets another size before anyone reads them.
          function within(left, top, w, h) {
            var wide = window.innerWidth, high = window.innerHeight, fit = Math.min(1, wide / w, high / h);
            w *= fit; h *= fit;
            return [Math.max(0, Math.min(left, wide - w)) / wide, Math.max(0, Math.min(top, high - h)) / high, w / wide, h / high]
              .map(function (value) { return Math.round(value * 1e5) / 1e5; });
          }
          function placed(el, shape) {
            var outer = el.getBoundingClientRect();
            var left = outer.left + el.clientLeft, top = outer.top + el.clientTop, w = el.clientWidth, h = el.clientHeight;
            if (w < 40 || h < 40) { left = 0; top = 0; w = window.innerWidth; h = window.innerHeight; }
            if (shape) {
              var width = Math.min(w, h * shape), height = width / shape;
              left += (w - width) / 2; top += (h - height) / 2; w = width; h = height;
            }
            return within(left, top, w, h);
          }
          // The frame's index in each window above it, from the page down.
          function path() {
            var steps = [];
            for (var at = window; at !== at.parent; at = at.parent) {
              var index = 0;
              while (index < at.parent.length && at.parent[index] !== at) index++;
              steps.unshift(index);
            }
            return steps;
          }
          // Draws `el` over all of its page, exactly at `box`, without moving it in the document, which would stop it.
          function bringForward(el, box) {
            var root = el.getRootNode(), sheet = new CSSStyleSheet(), popover = el.getAttribute('popover');
            function move(box) {
              sheet.replaceSync('[data-small-video]{position:fixed!important;inset:auto!important;margin:0!important;padding:0!important;'
                + 'border:0!important;left:' + box[0] * 100 + 'vw!important;top:' + box[1] * 100 + 'vh!important;width:' + box[2] * 100
                + 'vw!important;height:' + box[3] * 100 + 'vh!important;min-width:0!important;min-height:0!important;'
                + 'max-width:none!important;max-height:none!important;'
                + 'object-fit:contain!important;object-position:center!important;transform:none!important;translate:none!important;'
                + 'scale:none!important;rotate:none!important;opacity:1!important;filter:none!important;clip-path:none!important;'
                + 'border-radius:0!important;visibility:visible!important;background:#000!important;transition:none!important;'
                + 'animation:none!important}');
            }
            move(box);
            root.adoptedStyleSheets = Array.from(root.adoptedStyleSheets).concat(sheet);
            el.setAttribute('data-small-video', '');
            // A page that moves the element in its document, as video sites do for a new layout, takes it off the top.
            function raise() {
              if (popover !== null || el.matches(':popover-open')) return;
              try { el.setAttribute('popover', 'manual'); el.showPopover(); } catch (error) {}
            }
            raise();
            return { move: move, raise: raise, putBack: function () {
              if (popover === null) { try { el.hidePopover(); } catch (error) {} el.removeAttribute('popover'); }
              el.removeAttribute('data-small-video');
              root.adoptedStyleSheets = Array.from(root.adoptedStyleSheets).filter(function (other) { return other !== sheet; });
            } };
          }
          // The video in the small window; `box` is where Loon was last told the video is. `held` is the person's pause there;
          // `waiting` is the video the page paused for this one, as for an advert, until it comes back.
          var out = null, box = null, outerBoxes = [], outerOut = null;
          function takeOut() {
            var video = largestVideo();
            if (out || !video || !box) return;
            out = { element: video.element, area: box[2] * box[3], drawn: bringForward(video.element, box), held: false };
          }
          // The page stopped the video in the small window and plays another, such as an advert in a player of its own.
          function follow() {
            if (out.held || !(out.element.paused || out.element.ended)) return;
            var video = largestVideo();
            if (!video || video.element === out.element) return;
            var waiting = video.element === out.waiting ? null : out.waiting || out.element;
            out.drawn.putBack();
            out = { element: video.element, area: out.area, drawn: bringForward(video.element, box), held: false, waiting: waiting };
          }
          // Whether the video in the small window may be an advert: its player marks one, or the page holds its first video
          // paused for it. Skipping stays off there, so no advert is cut short.
          function advert() {
            return inAdvert(out.element) || !!(out.waiting && out.waiting.isConnected);
          }
          // The video or its page can change shape while it is out, and just before. Its box then takes the video's shape
          // again, as large as before.
          function reshape() {
            var el = out.element, wide = window.innerWidth, high = window.innerHeight, shape = el.videoWidth / el.videoHeight;
            if (!(shape > 0) || Math.abs(box[2] * wide / (box[3] * high) / shape - 1) < 0.005) return;
            var w = Math.sqrt(out.area * wide * high * shape), h = w / shape;
            box = within((box[0] + box[2] / 2) * wide - w / 2, (box[1] + box[3] / 2) * high - h / 2, w, h);
            out.drawn.move(box);
          }
          function progress() {
            if (!out) return null;
            var el = out.element;
            return { time: el.currentTime, duration: isFinite(el.duration) ? el.duration : 0, playing: !el.paused && !el.ended,
              place: box, advert: advert() };
          }
          // Media events stay inside a shadow root, so those are looked through once the page is heard.
          function look() {
            (function through(root) {
              root.querySelectorAll('*').forEach(function (el) {
                if (el.shadowRoot) through(el.shadowRoot);
                else if (root !== document && el instanceof HTMLMediaElement && !heard.has(el)) {
                  heard.add(el);
                  types.forEach(function (type) { el.addEventListener(type, heardFrom, true); });
                }
              });
            })(document);
            soon();
          }
          function report() {
            queued = false;
            var audible = false, playing = false;
            elements().forEach(function (el) {
              if (el.paused || el.ended) return;
              playing = true;
              if (!quiet(el) && hasAudio(el)) audible = true;
            });
            paused = paused.filter(function (el) { return el.isConnected && el.paused; });
            if (out && !out.element.isConnected) {
              out.drawn.putBack();
              out = null;
              takeOut();
              if (!out) handler.postMessage({ frame: frame, lost: true });
            }
            if (out) { follow(); out.drawn.raise(); reshape(); }
            var video = largestVideo();
            if (video && !out) box = placed(video.element, video.element.videoWidth / video.element.videoHeight);
            var state = { frame: frame, audible: audible, playing: playing, resumable: paused.length > 0, progress: progress(),
              video: video && { area: video.area, place: box, path: path() } };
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
            // Only the video itself moves about in its page, and only it has a line to draw.
            if (event.type === 'timeupdate' && !(el instanceof HTMLVideoElement)) return;
            if (event.type === 'play' || event.type === 'volumechange' || event.type === 'loadstart') hush(el);
            if (event.type === 'play') holdBack(el);
            if (event.type === 'play') paused = paused.filter(function (other) { return other !== el; });
            soon();
          }
          var types = ['play', 'playing', 'pause', 'ended', 'volumechange', 'emptied', 'loadstart', 'loadedmetadata', 'timeupdate', 'seeked', 'resize'];
          types.forEach(function (type) {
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
            handler.postMessage({ frame: frame, hello: true, path: path() }).then(function (answer) {
              muted = !!(answer && answer.muted);
              waits = !!(answer && answer.waits);
              elements().forEach(holdBack);
              apply();
            }, function () {});
          }
          window.__loonMedia = function (command, index) {
            if (command === 'mute' || command === 'unmute') { muted = command === 'mute'; apply(); }
            else if (command === 'pause') {
              elements().forEach(function (el) { if (!el.paused && !el.ended) { el.pause(); paused.push(el); } });
              soon();
            } else if (command === 'play') {
              waits = false;
              var resuming = paused;
              paused = [];
              resuming.forEach(function (el) { if (el.isConnected) el.play().catch(function () {}); });
              soon();
            } else if (command === 'look') { look();
            } else if (command === 'takeOutSmallVideo') {
              takeOut();
              if (!out) return false;
              soon();
            } else if (command === 'placeOfFrame' || command === 'takeOutFrame') {
              var inner = window[index];
              var holder = Array.from(document.querySelectorAll('iframe, frame, object, embed')).find(function (el) {
                return inner && el.contentWindow === inner;
              });
              if (!holder) return null;
              if (command === 'placeOfFrame') return outerBoxes[index] = placed(holder);
              if (!outerOut && outerBoxes[index]) outerOut = bringForward(holder, outerBoxes[index]);
            } else if (command === 'putSmallVideoBack') {
              if (out) out.drawn.putBack();
              if (outerOut) outerOut.putBack();
              out = outerOut = null;
              soon();
            } else if (command === 'playOrPauseSmallVideo') {
              if (!out) return false;
              out.held = !out.element.paused;
              if (out.held) out.element.pause(); else out.element.play().catch(function () {});
            } else if (command === 'skipSmallVideo') {
              // `index` is in seconds, back or forward, within what the video can reach.
              var ranges = out && out.element.seekable;
              if (!ranges || !ranges.length || advert()) return false;
              out.element.currentTime = Math.min(Math.max(out.element.currentTime + index, ranges.start(0)), ranges.end(ranges.length - 1));
              soon();
            }
            return true;
          };
          window.addEventListener('resize', function () { if (out) soon(); });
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
        var video: Video?
        /// Of the video in the small window.
        var progress: Progress?
    }

    /// The largest video of a frame that plays with sound and that the page lets leave it.
    struct Video: Equatable {
        var area = 0.0
        /// Where it is, as shares of its frame from the top left corner.
        var place = CGRect.zero
        /// Its frame's index in each window above it, from the page down.
        var path: [Int] = []

        init?(_ body: Any?) {
            guard let body = body as? [String: Any], let area = body["area"] as? Double, let path = body["path"] as? [Int],
                  let place = PageMedia.place(body["place"]) else { return nil }
            (self.area, self.path, self.place) = (area, path, place)
        }
    }

    nonisolated static func place(_ body: Any?) -> CGRect? {
        guard let values = body as? [Double], values.count == 4, values[2] > 0, values[3] > 0 else { return nil }
        return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
    }

    struct Progress: Equatable {
        var time = 0.0
        /// 0 for a live stream, which has no end.
        var duration = 0.0
        var playing = false
        /// Where the page draws the video now, as `Video.place`.
        var place: CGRect?
        /// Its player says it plays an advert, which is not skipped.
        var advert = false

        var fraction: Double? { duration > 0 ? min(max(time / duration, 0), 1) : nil }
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
    private unowned let application: BrowserApplication // lint-allow: no-unowned owner reference, to become weak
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
