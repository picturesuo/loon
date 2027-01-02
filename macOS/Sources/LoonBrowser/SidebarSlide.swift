// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Shows and hides the docked sidebar, and widens and narrows it for the Library, in one short slide. AppKit's own lays the page
/// out again at every step, which a long page cannot keep up with. Here the sidebar and the page move as one strip on Core Animation, and the page is
/// laid out once: it stays as wide as the window for the whole slide, so hiding lays it out as the slide starts and
/// showing lays it out as the slide ends. The window clips the part that reaches past its right edge.
///
/// A peek that is out stays in its place while the page moves from under it, and becomes the docked sidebar at the end.
@MainActor
final class SidebarSlide {
    private static let animationKey = "sidebar.slide"

    private unowned let browser: BrowserWindowController // lint-allow: no-unowned owner reference, to become weak
    /// Whether the sidebar is docked once the slide under way ends; nil at rest.
    private var target: Bool?
    private var timer: Timer?
    /// What the slide under way moves.
    private var moving: [NSView] = []
    /// What AppKit had the page's column do before a slide, given back at its end.
    private var pageColumnClips: Bool?

    init(browser: BrowserWindowController) { self.browser = browser }

    /// Whether the sidebar is docked, or will be when the slide under way ends.
    var isDocked: Bool { target ?? !item.isCollapsed }
    /// Whether a slide is on its way to dock the sidebar.
    var isOpening: Bool { target == true }

    private var item: NSSplitViewItem { browser.sidebarItem }
    private var split: NSSplitView { browser.splitController.splitView }
    /// The split view's two columns: the sidebar's, then the page area's.
    private var columns: [NSView] { split.arrangedSubviews }
    /// The columns, what AppKit puts between and over them, and the window buttons on the sidebar's top row, which would
    /// else stay behind. Full screen keeps those in its own title bar.
    private var strip: [NSView] {
        let buttons: [NSWindow.ButtonType] = browser.pageArea.isFullScreen ? [] : [.closeButton, .miniaturizeButton, .zoomButton]
        return split.subviews + buttons.compactMap { browser.window?.standardWindowButton($0) }
    }
    /// How far the docked sidebar moves the page area from the window's left edge.
    private var distance: CGFloat {
        item.isCollapsed ? browser.peek.panelWidth + split.dividerThickness : columns[1].frame.minX
    }

    func toggle() { isDocked ? close() : open() }

    /// Docks the sidebar. Its column is open as this returns, except over a peek, whose slide opens it at the end.
    func open() {
        guard !isDocked else { return }
        if item.isCollapsed, browser.peek.phase != .hidden {
            browser.peek.show()
            slide(toDocked: true, [columns[1]], from: 0, to: distance)
            return
        }
        if item.isCollapsed {
            holdPageWide(by: distance)
            item.isCollapsed = false
            browser.window?.contentView?.layoutSubtreeIfNeeded()
            // The column comes back as wide as it was when it hid, which another window may have changed since.
            browser.applySidebarWidth()
        }
        slide(toDocked: true, strip, from: -distance, to: 0)
    }

    func close() {
        guard isDocked else { return }
        guard !item.isCollapsed else {
            // The page goes back under the peek it was making room for.
            return slide(toDocked: false, [columns[1]], from: distance, to: 0)
        }
        holdPageWide(by: distance)
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        slide(toDocked: false, strip, from: 0, to: -distance)
    }

    /// Gives the Library that has just taken the tabs' place its width. A docked sidebar gets wider and pushes the page
    /// along, laid out once as in any other slide, and the floating one comes out, or gets wider where it is.
    func widenForLibrary() {
        guard !item.isCollapsed else { return browser.peek.isShown ? browser.peek.widen() : browser.peek.reveal() }
        browser.updateWindowMinimumSize()
        let extra = LibraryView.width + split.dividerThickness - columns[1].frame.minX
        if extra > 0 { holdPageWide(by: extra, fillingWindow: false) }
        browser.applySidebarWidth()
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        // The window buttons keep their place: the sidebar's leading edge does not move.
        if extra > 0 { slide(toDocked: true, split.subviews, from: -extra, to: 0) }
    }

    /// Closes the Library's room as it opened. The tabs are back at once, where they stay, and the page slides over the
    /// rest of the column, which narrows once the page has covered it.
    func narrowFromLibrary() {
        let extra = LibraryView.width - CGFloat(browser.shownSidebarWidth(browser.state.sidebar.width))
        guard !item.isCollapsed, extra > 0 else {
            browser.shelf?.finishLeaving()
            return
        }
        browser.sidebar.hideLibrary()
        holdPageWide(by: extra, fillingWindow: false)
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        // AppKit draws the sidebar's column, still as wide as the Library, over the page's.
        columns[1].layer?.zPosition = 1
        slide(toDocked: true, [columns[1]], from: 0, to: -extra)
    }

    /// Ends the slide under way at once, where it was going.
    func finish() {
        guard let docked = target else { return }
        target = nil
        timer?.invalidate()
        timer = nil
        // A row clicked in the peek left the keyboard on the list; the page it chose takes it.
        let keyboardInPeek = docked && item.isCollapsed && browser.peek.hasKeyboard
        holdPageWide(by: 0)
        columns[1].layer?.zPosition = 0
        // Before the layout below, so the page is not laid out beside the wide column once more.
        browser.shelf?.finishLeaving()
        if item.isCollapsed == docked { item.isCollapsed = !docked }
        for view in moving { view.layer?.removeAnimation(forKey: Self.animationKey) }
        moving = []
        browser.window?.contentView?.layoutSubtreeIfNeeded()
        if docked { browser.applySidebarWidth() }
        if keyboardInPeek { browser.focusShownPage() }
    }

    private func holdPageWide(by overhang: CGFloat, fillingWindow: Bool = true) {
        // The column would cut off what reaches past the window's right edge, which the slide brings into view.
        if overhang > 0, pageColumnClips == nil {
            pageColumnClips = columns[1].clipsToBounds
            columns[1].clipsToBounds = false
        } else if overhang == 0, let clips = pageColumnClips {
            columns[1].clipsToBounds = clips
            pageColumnClips = nil
        }
        browser.pageArea.reach(past: overhang, fillingWindow: fillingWindow)
    }

    /// Moves `views` from where a slide under way has them, or else from `start`.
    private func slide(toDocked docked: Bool, _ views: [NSView], from start: CGFloat, to end: CGFloat) {
        target = docked
        moving = views
        timer?.invalidate()
        guard browser.window?.isVisible == true, !browser.peek.reduceMotion else { return finish() }
        let now = CACurrentMediaTime()
        for view in views {
            guard let layer = view.layer else { continue }
            let animation = CABasicAnimation(keyPath: "transform.translation.x")
            let isMoving = layer.animation(forKey: Self.animationKey) != nil
            animation.fromValue = isMoving ? layer.presentation()?.value(forKeyPath: "transform.translation.x") ?? start : start
            animation.toValue = end
            animation.duration = SidebarPeek.slideDuration
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            // On one clock with the timer, so the slide has just ended when the page is laid out.
            animation.beginTime = layer.convertTime(now, from: nil)
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: Self.animationKey)
        }
        // A timer, as Core Animation tells of no end while the display sleeps. In the common modes, so a held mouse
        // button does not put it off.
        let timer = Timer(timeInterval: SidebarPeek.slideDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}
