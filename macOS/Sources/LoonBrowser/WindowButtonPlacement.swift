// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Keeps a window's close, minimize and zoom buttons on the line of the controls beside them. Unless told otherwise
/// that is where Arc draws its own: centered on the sidebar's top row (`SidebarViewController.topRowCenter` below the
/// window's top), 20, 43 and 66 pt from its left edge. AppKit centers them 14 pt down and 20 pt apart, and puts them
/// back there whenever it lays the title bar out again (a resize, a title change), so their moves are followed and
/// undone.
@MainActor
final class WindowButtonPlacement: NSObject {
    /// The buttons' centers from the window's left edge: close, minimize, zoom. Nil leaves them where AppKit has them.
    private let centers: [CGFloat]?
    private weak var window: NSWindow?
    private var titleObservation: NSKeyValueObservation?
    /// How far in from the window's top-left corner the buttons sit: nothing on the docked sidebar, the peek's inset
    /// on the peek. Nil leaves them to AppKit, which lays out full screen's own title bar.
    private(set) var inset: CGFloat?
    /// How far below the window's top, `inset` aside, the buttons are centered.
    private var line = SidebarViewController.topRowCenter
    /// The title bar's container and the buttons whose moves are followed. They are looked up at each placing, since
    /// AppKit can replace them (a style change).
    private var followed: [NSView] = []
    private var isPlacing = false
    /// Asks its owner to call `place()` before the window is next drawn.
    var placeBeforeDrawing: () -> Void = {}

    init(centers: [CGFloat]? = [20, 43, 66]) {
        self.centers = centers
    }

    func place(in window: NSWindow, inset: CGFloat?, line: CGFloat = SidebarViewController.topRowCenter) {
        self.line = line
        if self.window !== window {
            // Setting the title has AppKit move the buttons back, and a button ignores a move made from inside
            // AppKit's own move of it. The title's change is announced once that is over, so the buttons are back on
            // their line before anything else can read or click them.
            titleObservation = window.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.place() } }
        }
        self.window = window
        self.inset = inset
        place()
    }

    func place() {
        guard let window, !isPlacing else { return }
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
        // The buttons share the title bar's view, which fills its container in the window's frame view.
        guard let inset, buttons.count == 3, let titleBar = buttons[0].superview,
              let container = titleBar.superview, let frameView = container.superview else { return follow([]) }
        follow([container] + buttons)
        isPlacing = true
        defer { isPlacing = false }
        // A button takes clicks only inside the title bar, which AppKit makes too short to hold this line. It grows
        // downward to twice the line's distance from the top, so the docked buttons are centered in it.
        var bar = container.frame
        if !frameView.isFlipped { bar.origin.y = bar.maxY - 2 * line }
        bar.size.height = 2 * line
        if container.frame != bar { container.frame = bar }
        for (index, button) in buttons.enumerated() {
            let size = button.frame.size
            let top = line + inset - size.height / 2
            let place = NSRect(x: centers.map { $0[index] + inset - size.width / 2 } ?? button.frame.minX,
                               y: frameView.isFlipped ? top : frameView.bounds.maxY - top - size.height,
                               width: size.width, height: size.height)
            let origin = titleBar.convert(place, from: frameView).origin
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
        }
    }

    private func follow(_ views: [NSView]) {
        guard views != followed else { return }
        for view in followed {
            NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: view)
        }
        followed = views
        for view in views {
            view.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSView.frameDidChangeNotification, object: view)
        }
    }

    @objc private func moved(_ notification: Notification) {
        guard !isPlacing else { return }
        // At once, since a window being resized is drawn in the same turn.
        place()
        // A button ignores a move made from inside AppKit's own move of it, so the button AppKit moved last is still
        // where AppKit put it. A title change is followed at once (`place(in:inset:)`); this covers AppKit's other
        // layouts of the title bar.
        placeBeforeDrawing()
    }
}
