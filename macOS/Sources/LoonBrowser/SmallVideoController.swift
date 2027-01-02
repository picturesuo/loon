// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime
import WebKit

/// Keeps a video that plays with sound in view: as its page leaves view, the page goes on in a small window
/// (`SmallVideoPanel`) that follows the person to every tab, space and desktop. One owner for the app, its private windows
/// included, runs `SmallVideo`.
@MainActor
final class SmallVideoController {
    /// How long after its page left view a video may still go out: one still loading as the person left, or the next in a
    /// row on a new page.
    static let grace: TimeInterval = 5

    private weak var application: BrowserApplication?
    private(set) var state = SmallVideoState()
    private(set) lazy var panel = {
        let panel = SmallVideoPanel()
        for (button, action) in [(panel.controls.close, #selector(close)), (panel.controls.back, #selector(goBack)),
                                 (panel.controls.play, #selector(playOrPause)), (panel.controls.skipBack, #selector(skipBack)),
                                 (panel.controls.skipForward, #selector(skipForward))] {
            button.target = self
            button.action = action
        }
        return panel
    }()
    private weak var tab: BrowserTab?
    /// Lies where the page was in a window that still shows its tab, on a desktop swiped away.
    private var stillPicture: NSImageView?
    private var leftAt: [NodeID: Date] = [:]
    /// Windows on a desktop other than the one in use, as of the latest desktop change. macOS says a hidden or minimized
    /// window is on no desktop, so those keep what they had.
    private let away = NSHashTable<NSWindow>.weakObjects()
    private var viewChangePending = false
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(application: BrowserApplication) {
        self.application = application
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append((workspace, workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
                                                           queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.desktopDidChange() }
        }))
        // A window dragged to this desktop in Mission Control changes no desktop, but takes the keyboard. So does one still
        // on the other desktop, as WebKit's full screen ends there.
        observers.append((.default, NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil,
                                                                           queue: .main) { [weak self] note in
            nonisolated(unsafe) let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, let window, self.away.contains(window), window.isOnActiveSpace else { return }
                self.away.remove(window)
                self.viewDidChange()
            }
        }))
    }

    isolated deinit {
        for (center, observer) in observers { center.removeObserver(observer) }
    }

    /// Whether the page is in the small window, so it must stay loaded.
    func holds(_ id: NodeID) -> Bool { state.out == id }

    /// Whether the page is in the small window for a window on another desktop, which must not take it back.
    func keeps(_ tab: BrowserTab, from window: NSWindow?) -> Bool {
        holds(tab.nodeID) && window.map(away.contains) == true
    }

    // MARK: What is in view

    private var browsers: [BrowserApplication] { application.map { [$0] + $0.privateBrowsers } ?? [] }
    private var isOn: Bool { application?.keepsPlayingVideosInView == true }

    /// A window started or stopped showing a page. Read at the end of the turn: a window passes through halfway states
    /// while it changes what it shows, and a page takes its video back only once it is in its window.
    func viewDidChange() {
        guard !viewChangePending else { return }
        viewChangePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.viewChangePending = false
            self.updateView()
        }
    }

    private func updateView() {
        var inView = Set(browsers.flatMap { browser in
            browser.shownPages.filter { !isAway($0, in: browser) }.flatMap(\.nodes)
        })
        for id in state.inView.subtracting(inView) {
            guard let page = liveTab(id)?.webView as? PageWebView, page.isSlidingFullScreen || page.isShowingFullScreen else { continue }
            // WebKit's window lets the page go only once full screen has ended (`onFullScreenReturn`).
            page.leaveFullScreen()
            inView.insert(id)
        }
        let left = state.inView.subtracting(inView)
        leftAt = leftAt.filter { !inView.contains($0.key) && -$0.value.timeIntervalSinceNow < Self.grace }
        for id in left { leftAt[id] = Date() }
        var videos: [NodeID: Double] = [:]
        if isOn {
            for id in left { videos[id] = liveTab(id)?.smallVideo?.area }
        }
        send(.viewChanged(inView, videos: videos))
    }

    private func liveTab(_ id: NodeID) -> BrowserTab? { browsers.lazy.compactMap { $0.liveTabs[id] }.first }

    /// WebKit shows a full screen page in a window and desktop of its own. The window it belongs to counts as in view
    /// from either desktop.
    private func isAway(_ shown: (window: NSWindow?, nodes: Set<NodeID>), in browser: BrowserApplication) -> Bool {
        let windows = browser.windows(showing: shown)
        return !windows.isEmpty && windows.allSatisfy(away.contains)
    }

    private func desktopDidChange() {
        for browser in browsers {
            for shown in browser.shownPages {
                for window in browser.windows(showing: shown) {
                    if window.isOnActiveSpace {
                        away.remove(window)
                    } else if window.isVisible, !window.isMiniaturized, !browser.isChangingDesktop(shown) {
                        away.add(window)
                    }
                }
            }
        }
        viewDidChange()
    }

    // MARK: What the tabs say

    /// A frame of the page reported what its media do.
    func mediaChanged(_ tab: BrowserTab) {
        if tab === self.tab {
            guard let progress = tab.smallVideoProgress else { return }
            panel.controls.show(progress)
            if let place = progress.place { panel.follow(place) }
        } else if state.out == nil, let left = leftAt[tab.nodeID], -left.timeIntervalSinceNow < Self.grace,
                  isOn, tab.smallVideo != nil {
            send(.started(tab.nodeID))
        }
    }

    /// The page went on to another document, or took its video away.
    func lost(_ tab: BrowserTab) {
        guard holds(tab.nodeID) else { return }
        leftAt[tab.nodeID] = Date()
        send(.lost(tab.nodeID))
    }

    /// The page is closing, was released or crashed.
    func gone(_ tab: BrowserTab) {
        leftAt[tab.nodeID] = nil
        send(.gone(tab.nodeID))
    }

    func moved(_ tab: BrowserTab, from old: NodeID) {
        leftAt[tab.nodeID] = leftAt.removeValue(forKey: old)
        send(.moved(from: old, to: tab.nodeID))
    }

    // MARK: The small window's buttons

    @objc private func close() {
        guard let id = state.out else { return }
        leftAt[id] = nil
        send(.closed(id))
    }

    @objc private func goBack() {
        guard let tab else { return }
        browsers.first { $0.liveTabs[tab.nodeID] === tab }?.bringUp(tab)
    }

    @objc private func playOrPause() { tab?.playOrPauseSmallVideo() }
    @objc private func skipBack() { tab?.skipSmallVideo(-SmallVideoControls.skip) }
    @objc private func skipForward() { tab?.skipSmallVideo(SmallVideoControls.skip) }

    // MARK: Running the core

    private func send(_ event: SmallVideoEvent) {
        let (next, effects) = SmallVideo.reduce(state, event)
        state = next
        for effect in effects {
            switch effect {
            case .open(let id): open(id)
            case .putBack: putBack()
            case .end:
                tab?.pauseMedia()
                putBack()
            }
        }
    }

    private func open(_ id: NodeID) {
        guard let tab = liveTab(id), let page = tab.webView, let video = tab.smallVideo else { return send(.lost(id)) }
        self.tab = tab
        let window = page.window
        if browsers.contains(where: { $0.nodesOnScreen.contains(id) }), let area = page.superview {
            let picture = NSImageView(frame: page.frame)
            picture.imageScaling = .scaleAxesIndependently
            area.addSubview(picture, positioned: .above, relativeTo: page)
            stillPicture = picture
            // Asked for before the page is told to bring its video forward, so it shows the page as it was.
            page.takeSnapshot(with: nil) { [weak picture] image, _ in picture?.image = image }
        }
        panel.take(page, place: video.place, on: window?.screen)
        tab.takeOutSmallVideo()
    }

    private func putBack() {
        guard let tab else { return }
        self.tab = nil
        tab.putSmallVideoBack()
        for browser in browsers { browser.takeBack(tab) }
        panel.release()
        stillPicture?.removeFromSuperview()
        stillPicture = nil
    }
}
