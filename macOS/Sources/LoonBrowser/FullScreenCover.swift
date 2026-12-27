// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Fills one of Loon's windows with a page that went full screen, such as a video, and puts the page back after. The
/// page covers everything in the window, which stays as it was underneath, and a window that is not in macOS full
/// screen goes there for as long as the page fills it. A window that already is stays on its own desktop.
@MainActor
final class FullScreenCover: NSView {
    /// The page that fills the window.
    private(set) weak var page: (any PageView)?
    /// Called once the page fills the window, and once it no longer does.
    var onChange: (() -> Void)?

    private weak var covered: NSWindow?
    /// The view the page came from and goes back to.
    private weak var home: NSView?
    /// Whether the window is in macOS full screen, or on its way, only for the page.
    private var enteredForPage = false
    /// Whether macOS is taking the window into or out of full screen; it ignores a request made meanwhile.
    private var isChanging = false

    init(window: NSWindow) {
        covered = window
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        for (name, action) in [(NSWindow.willEnterFullScreenNotification, #selector(willEnter)),
                               (NSWindow.willExitFullScreenNotification, #selector(willExit)),
                               (NSWindow.didEnterFullScreenNotification, #selector(didFinishChange)),
                               (NSWindow.didExitFullScreenNotification, #selector(didFinishChange))] {
            NotificationCenter.default.addObserver(self, selector: action, name: name, object: window)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// AppKit takes the page out of a cover that goes away with its window, and `willRemoveSubview` may not refer to it then.
    deinit { page = nil }

    /// Follows `page` in and out of full screen. It goes under `overlay`, or over everything.
    func follow(_ page: any PageView, isFullScreen: Bool, below overlay: NSView? = nil) {
        if !isFullScreen {
            if page === self.page { end() }
        } else if page !== self.page {
            fill(with: page, below: overlay)
        }
    }

    /// Puts the page back and has it leave full screen.
    func leave() {
        guard let page else { return }
        end()
        page.exitFullScreen()
    }

    private func fill(with page: any PageView, below overlay: NSView?) {
        // A page nobody sees has nothing to fill.
        guard let host = covered?.contentView, page.window === covered, !page.isHiddenOrHasHiddenAncestor else { return page.exitFullScreen() }
        leave()
        home = page.superview
        self.page = page
        frame = host.bounds
        host.addSubview(self, positioned: overlay == nil ? .above : .below, relativeTo: overlay)
        pin(self, to: host)
        move(page, to: self)
        // Escape reaches the page wherever the keyboard was.
        covered?.makeFirstResponder(page.keyView)
        onChange?()
        settle()
    }

    private func end() {
        guard let page else { return }
        let hadKeyboard = (covered?.firstResponder as? NSView)?.isDescendant(of: page) == true
        self.page = nil
        if let home { move(page, to: home) }
        finish()
        if hadKeyboard { covered?.makeFirstResponder(page.keyView) }
    }

    private func finish() {
        removeFromSuperview()
        home = nil
        onChange?()
        settle()
    }

    /// The page went elsewhere, such as to another pane, or closed.
    override func willRemoveSubview(_ subview: NSView) {
        super.willRemoveSubview(subview)
        guard let page, subview === page else { return }
        self.page = nil
        // AppKit is in the middle of moving the page.
        DispatchQueue.main.async { [weak self] in
            page.exitFullScreen()
            guard let self, self.page == nil else { return }
            finish()
        }
    }

    private func move(_ page: any PageView, to view: NSView) {
        view.addSubview(page)
        pin(page, to: view)
        view.layoutSubtreeIfNeeded()
    }

    private func pin(_ view: NSView, to host: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: host.topAnchor),
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
    }

    // MARK: macOS full screen

    /// Takes the window into full screen for the page, or back out, once macOS has finished the last change.
    private func settle() {
        guard !isChanging, let covered, covered.isVisible else { return }
        let isFullScreen = covered.styleMask.contains(.fullScreen)
        if page != nil, !isFullScreen {
            enteredForPage = true
            covered.toggleFullScreen(nil)
        } else if page == nil, enteredForPage {
            enteredForPage = false
            if isFullScreen { covered.toggleFullScreen(nil) }
        }
    }

    @objc private func willEnter() { isChanging = true }

    /// With a page still here this is the person's own exit: the green button, ⌃⌘F or the menu.
    @objc private func willExit() {
        isChanging = true
        enteredForPage = false
        leave()
    }

    @objc private func didFinishChange() {
        isChanging = false
        // The turn after, when macOS takes the next request.
        DispatchQueue.main.async { [weak self] in self?.settle() }
    }

    /// macOS refused the change, which no notification tells: the page does not stay half in full screen.
    func changeFailed() {
        isChanging = false
        leave()
        // The page may have left already: the window's next full screen is the person's own.
        settle()
    }
}

extension PageView {
    /// Whether the page is full screen away from its place in `window`, the browser window it belongs to: covering that
    /// window (`FullScreenCover`), or in a window of WebKit's own.
    func isFullScreen(outside window: NSWindow?) -> Bool {
        superview is FullScreenCover || isShowingFullScreen && self.window != nil && self.window !== window
    }

    /// Ends full screen. A page that covers its window is back in its place as this returns; WebKit takes a moment to
    /// bring one back from its own.
    func leaveFullScreen() {
        if let cover = superview as? FullScreenCover { cover.leave() } else { exitFullScreen() }
    }
}
