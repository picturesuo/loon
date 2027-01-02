// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore
import LoonRuntime

/// Keeps a tab's page whole where its room is narrower than the page can go, beside a wide sidebar, in a split view
/// or in a small window: it watches the document for what crosses its right edge and tells the core the zoom
/// that brings it back in (`PageFit`). A zoom the person chose turns it off until they go back to actual size.
@MainActor
final class PageFitter {
    private weak var tab: BrowserTab?
    /// The commit whose document is watched; nil while the page takes no fit.
    private var document: Int?
    /// The width a shrunk page needs at actual size, and the room it was last measured in.
    private var shrunk: (needed: Double, room: Double)?
    /// The script waiting in the page; an answer to an earlier one is stale.
    private var watch = 0
    private var isWatching = false
    private var retried = false
    private var settling: Task<Void, Never>?
    /// A page coming back from its saved history keeps its zoom until its load has finished: WebKit scrolls it in
    /// whatever zoom it shows then, during the load or as it ends, from a scroll recorded in the zoom it was saved at.
    private var waitsForLoad = false
    /// The fit a page coming back from its history was left at, for the first document at `url` (any, when nil).
    private var restoredFit: (fit: SavedPageHistory.Fit, url: URL?)?

    init(_ tab: BrowserTab) { self.tab = tab }

    private var room: Double { tab?.pageView.map { Double($0.bounds.width) } ?? 0 }

    /// The width the shrunk page needs at actual size, saved with its history.
    var needed: Double? { shrunk?.needed }

    /// A saved history was handed to the view, which has already been given `fit`.
    func historyRestored(_ fit: SavedPageHistory.Fit?) {
        waitsForLoad = true
        restoredFit = fit.map { ($0, nil) }
    }

    /// Back or Forward goes to the entry at `url`, which was shown at `fit`.
    func returning(to url: URL, at fit: SavedPageHistory.Fit) {
        restoredFit = (fit, url)
    }

    /// Follows the tab's page after each event: every document is measured anew, as is one whose zoom the person reset.
    func follow() {
        guard let tab else { return }
        let page = tab.page
        let takesFit = page.lifecycle == .live && page.committed != nil && !page.documentLost && page.zoom == 1
        let next = takesFit ? page.commitCount : nil
        if next != document {
            document = next
            shrunk = nil
            settling?.cancel()
            retried = false
            isWatching = false
            watch += 1
            let restored = restoredFit
            restoredFit = nil
            guard next != nil else { return }
            // A Back or Forward that ended at another address shows another page, which is measured anew.
            if let (fit, url) = restored, url == nil || url == page.committed?.url {
                waitsForLoad = true
                shrunk = (fit.needed, fit.needed * fit.zoom)
                if let shown = tab.pageZoom, shown != fit.zoom {
                    tab.showRestoredPage(at: fit.zoom, from: shown) { tab.send(.fit(fit.zoom)) }
                } else {
                    tab.send(.fit(fit.zoom))
                }
            }
            if !waitsForLoad || page.current == nil {
                waitsForLoad = false
                startWatch()
            }
        } else if next != nil, waitsForLoad, page.current == nil {
            waitsForLoad = false
            // The room may have changed since the page was saved.
            if shrunk != nil { roomChanged() }
            if !isWatching { startWatch() }
        } else if next != nil, !isWatching, !retried, page.current == nil {
            // Chromium may have no script context yet at the commit; the finished page has one.
            retried = true
            startWatch()
        }
    }

    /// The page's view got another width. A shrunk page follows at once from the width it is known to need; any other
    /// page's own watch sees the change.
    func roomChanged() {
        guard let tab, let shrunk, !waitsForLoad else { return }
        let room = room
        let fit = PageFit.zoom(room: room, needed: shrunk.needed)
        tab.send(.fit(fit))
        if fit == 1 {
            self.shrunk = nil
            startWatch()
        }
        settling?.cancel()
        settling = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil, let self else { return }
            // In less room the page may take a narrower layout of its own, which only actual size shows.
            if let shrunk = self.shrunk, room < shrunk.room - 1 { self.measureAgain() } else { self.tab?.notify() }
        }
    }

    /// Back to actual size, to measure the page there; not at the width `refused` page points, where shrinking did not help.
    private func measureAgain(refused: Double = 0) {
        shrunk = nil
        settling?.cancel()
        tab?.send(.fit(1))
        startWatch(refused: refused)
        tab?.notify()
    }

    private func startWatch(refused: Double = 0) {
        watch += 1
        guard let page = tab?.pageView else { return }
        let asked = watch
        isWatching = true
        page.runWaitingScript(Self.script, arguments: ["needed": shrunk?.needed ?? 0, "refused": refused,
                                                       "least": PageFit.least]) { [weak self] answer in
            guard let self, asked == self.watch else { return }
            guard let answer = answer as? [String: Any] else {
                self.isWatching = false
                return self.follow()
            }
            self.answered(answer)
        }
    }

    private func answered(_ answer: [String: Any]) {
        if shrunk != nil { return measureAgain(refused: answer["refused"] as? Bool == true ? room : 0) }
        guard let needed = answer["needed"] as? Double, let width = answer["width"] as? Double else { return }
        let fit = PageFit.zoom(room: room, needed: needed)
        // The view may have grown since the page was measured, and the page not laid out in it yet.
        guard fit < 1 else { return startWatch(refused: width) }
        shrunk = (needed, room)
        tab?.send(.fit(fit))
        startWatch()
        tab?.notify()
    }

    /// Runs in the page until there is something to answer. At actual size (`needed` 0) that is
    /// `{needed, width}`: the page needs more than its width, and at least `least` of that is there. Once shrunk to
    /// show `needed` page points, it is `{refused: true}` when the page is still too wide, or `{}` when it has changed
    /// since: it needs more, or what made it wide has gone.
    static let script = #"""
    const slack = 3, limit = 5000, root = document.documentElement;
    const previous = globalThis.__loonFit;
    previous?.stop?.();

    const clips = box => /hidden|clip/.test(getComputedStyle(box).overflowX);
    const scrolls = box => /auto|scroll/.test(getComputedStyle(box).overflowX);
    const boxes = () => [document.body, ...Array.prototype.slice.call(document.body.getElementsByTagName('*'), 0, limit)];

    // Whether a box that crosses the edge holds something to read or use, rather than a color or picture that bleeds off it.
    const holdsContent = box => !!box.innerText?.trim() || !!box.querySelector('button, input, select, textarea');

    // The page's own side margin, up to 24: the first inset among what holds a pinned box.
    const margin = pinned => {
      const holders = [];
      for (let box = pinned.parentElement; box; box = box.parentElement) holders.unshift(box);
      for (const box of holders) {
        const inset = box.getBoundingClientRect().left + parseFloat(getComputedStyle(box).paddingLeft);
        if (inset > 0) return Math.min(24, inset);
      }
      return 0;
    };

    // How wide the page must be to show what crosses its right edge. A page that hides its overflow or pins a panel
    // has no scroll width to tell, so this looks at what sits on the edge, skipping strips that scroll or slide in place.
    const measure = () => {
      const body = document.body, edge = root.clientWidth;
      let width = clips(root) || clips(body) ? 0 : (document.scrollingElement ?? root).scrollWidth;
      const seen = new Set();
      for (let row = 0; row < 24; row++) {
        let right = 0, scope = null, pinned = null;
        for (let box = document.elementFromPoint(edge - 2, (row + .5) * innerHeight / 24);
             box && box !== body && box !== root; box = box.parentElement) {
          const rect = box.getBoundingClientRect();
          const tall = rect.height >= innerHeight * .9, wide = rect.width >= edge * .9;
          if (clips(box) && !tall || scrolls(box) && !(tall && wide)) { right = 0; scope = null; }
          // The page's own scroller, whose scroll bar can hide what crosses its edge.
          else if (scrolls(box) && box.scrollWidth > box.clientWidth + 1 && rect.left + box.scrollWidth > right) {
            right = rect.left + box.scrollWidth;
            scope = box;
          }
          // A box that bleeds off both sides is meant to.
          if (rect.left >= -1 && rect.left < edge - 1 && rect.right > edge + 1 && rect.right > right) {
            right = rect.right;
            scope = box;
          }
          if (getComputedStyle(box).position === 'fixed') pinned = box;
        }
        if (!scope || seen.has(scope)) continue;
        seen.add(scope);
        if (right + scrollX <= width || !holdsContent(scope)) continue;
        width = right + scrollX + (pinned ? margin(pinned) : 0);
      }
      return Math.ceil(width);
    };

    // What makes the page this wide: the outermost box that reaches as far.
    const widest = width => boxes().find(box => {
      const right = box.getBoundingClientRect().right + scrollX;
      return right > innerWidth + 1 && right >= width - 25;
    });

    return new Promise(resolve => {
      let drawn = document.readyState !== 'loading', lastWidth = 0, timer = 0, held = previous?.held, heldWidth = 0;
      let fits = false;
      const finish = answer => { resolve(answer); state.stop(); };
      const check = () => {
        timer = 0;
        if (!drawn || !document.body || Math.abs((visualViewport?.scale ?? 1) - 1) > .01) return;
        if (!needed) {
          if (Math.abs(innerWidth - refused) < 2) return;
          const width = measure();
          if (width <= innerWidth + 1 || innerWidth / width < least) return;
          state.held = widest(width);
          return finish({needed: width, width: innerWidth});
        }
        // The new zoom or the view's new width has not reached the page yet.
        if (Math.abs(innerWidth - needed) > 1.5) return;
        const tooWide = measure() > innerWidth + slack;
        if (!fits) {
          if (tooWide) return finish({refused: true});
          fits = true;
          heldWidth = held?.getBoundingClientRect().width ?? 0;
          return;
        }
        if (heldWidth && !held.isConnected) {
          // A page that redraws a box puts an equal one in its place.
          held = boxes().find(box => box.localName === held.localName && box.className === held.className
            && Math.abs(box.getBoundingClientRect().width - heldWidth) < 16) ?? held;
        }
        if (tooWide || heldWidth && held.getBoundingClientRect().width < heldWidth - 16) finish({});
      };
      const checkIn = delay => { timer ||= setTimeout(check, delay); };
      const sizes = new ResizeObserver(() => {
        drawn = true;
        if (innerWidth === lastWidth) return checkIn(500);
        lastWidth = innerWidth;
        clearTimeout(timer);
        timer = 0;
        // Where shrinking did not help, the page is tried again only once its width rests.
        if (refused) checkIn(400); else check();
      });
      const changes = new MutationObserver(() => checkIn(500));
      const loaded = () => checkIn(100);
      const state = {
        held: null,
        stop() {
          clearTimeout(timer);
          sizes.disconnect();
          changes.disconnect();
          removeEventListener('load', loaded, true);
          resolve(null);
        },
      };
      Object.defineProperty(globalThis, '__loonFit', {value: state, configurable: true});
      sizes.observe(root);
      if (document.body) sizes.observe(document.body);
      changes.observe(root, {childList: true, subtree: true});
      addEventListener('load', loaded, true);
      check();
    });
    """#
}
