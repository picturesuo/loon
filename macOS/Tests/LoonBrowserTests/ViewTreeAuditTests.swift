// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Every standard window and panel, laid out hidden on a dense library, audited view by view for the kinds of fault
/// that kept coming back: a fixed-size control drawn at another size (File Library row buttons drawn 26.5 by 30.5 pt as
/// ovals, customize icon wells of unequal height), wrapped text cut off (page prompts, sidebar notices and hints),
/// sidebar titles squeezed to nothing at the narrowest width, a list with no whole row in view (tabs pushed out by
/// favorites), a control a click cannot reach (recent files' rows under a surface that took every hit), and controls
/// the keyboard never reaches or reaches with no focus ring (the current space's button, the File Library's search).
/// As a subclass of `ShellTestCase` it also fails for any constraint AppKit had to break.
@MainActor
final class ViewTreeAuditTests: ShellTestCase {
    /// The Tabs section stays empty, so it shows its New Tab row.
    override var startsWithBlankTab: Bool { false }

    var recent: RecentFilesController { window.recentFilesList }

    override func tearDown() async throws {
        await closeAuxiliaryWindows()
        try await super.tearDown()
    }

    private var auxiliaryWindows: [NSWindow] = []

    private func closeAuxiliaryWindows() async {
        for host in auxiliaryWindows { host.contentViewController = nil; host.close() }
        auxiliaryWindows = []
    }

    func testStandardWindowsAndPanelsPassTheViewTreeAudit() async throws {
        let host = try XCTUnwrap(window.window)
        let leaf = try await buildDenseLibrary()

        // (1) The narrowest window the hosted runner's display holds, with the sidebar at its narrowest.
        host.setContentSize(NSSize(width: 760, height: 500))
        browser.perform([.setSidebarWidth(Double(SidebarViewController.minimumWidth))], in: window)
        recent.show()
        layOut(host)
        XCTAssertTrue(recent.isOpen, "the recent files list shows")
        audit("760 by 500, narrowest sidebar", host, overlays: [recent.view], keyLoops: [sidebarLoop])
        try await saveScreenshot("audit-1-narrow")

        // (2) A large window. The hosted runner's display holds it to 760 pt wide; on a Mac it is 1400 by 900.
        host.setContentSize(NSSize(width: 1400, height: 900))
        layOut(host)
        audit("1400 by 900", host, overlays: [recent.view], keyLoops: [sidebarLoop])
        try await saveScreenshot("audit-2-wide")
        recent.hide()

        // (3) The File Library.
        host.setContentSize(NSSize(width: 760, height: 500))
        window.sidebar.spaceBar.trayButton.performClick(nil)
        let shelf = try XCTUnwrap(window.shelf)
        XCTAssertTrue(shelf.isOpen, "the File Library opened")
        layOut(host)
        audit("File Library", host, overlays: [shelf.view], keyLoops: [KeyLoop(start: shelf.view.search, scope: [shelf.view])])
        try await saveScreenshot("audit-3-file-library")
        window.sidebar.spaceBar.trayButton.performClick(nil)
        XCTAssertFalse(shelf.isOpen)

        // (4) A page prompt with a long message.
        window.select(node: leaf)
        let tab = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(tab)
        let message = String(repeating: "This page would like to tell you something rather long. ", count: 8).prefix(400)
        let prompt = PagePrompt(kind: .alert, origin: SiteOrigin(url: tab.url), embeddingOrigin: nil, message: String(message)) { _ in }
        tab.enqueue(prompt)
        window.content.refresh(tab)
        layOut(host)
        XCTAssertFalse(window.content.promptBar.isHidden, "the prompt shows")
        audit("page prompt", host, overlays: [window.content.promptBar])
        try await saveScreenshot("audit-4-prompt")
        tab.answer(prompt, with: prompt.safeDefault)

        // (5) The Edit Space popover's content. A popover shows only from a window on screen, so its content is
        // hosted in a window that is never ordered in, as the popover's own window would hold it.
        try performMenu("Spaces", "Edit Space…")
        let panel = try XCTUnwrap(window.customization)
        let popover = NSWindow(contentRect: NSRect(origin: .zero, size: panel.preferredContentSize),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        popover.isReleasedWhenClosed = false
        auxiliaryWindows.append(popover)
        popover.contentViewController = panel
        popover.setContentSize(panel.preferredContentSize)
        layOut(popover)
        audit("customize space popover", popover)
        try saveViewScreenshot("audit-5-customize", view: try XCTUnwrap(popover.contentView))

        // (6) A little window.
        let little = try XCTUnwrap(browser.openLittleWindow(url: server.url("/page/little")))
        let littleWindow = try XCTUnwrap(little.window)
        littleWindow.setContentSize(NSSize(width: 700, height: 480))
        layOut(littleWindow)
        audit("little window", littleWindow)
        try saveViewScreenshot("audit-6-little", view: try XCTUnwrap(littleWindow.contentView))

        // (7) A web app window.
        let app = NodeID()
        try browser.tryPerform([.addWebApp(id: app, url: server.url("/page/app"), title: "App", displayMode: .window,
                                           at: Location(.kept(window.profileID)))])
        let appWindow = try XCTUnwrap(browser.openAppWindow(app)?.window)
        appWindow.setContentSize(NSSize(width: 700, height: 480))
        layOut(appWindow)
        audit("web app window", appWindow)
        try saveViewScreenshot("audit-7-web-app", view: try XCTUnwrap(appWindow.contentView))
    }

    /// The sidebar's own loop: the address field, the favorites, the list and the space bar.
    private var sidebarLoop: KeyLoop {
        let sidebar = window.sidebar
        return KeyLoop(start: sidebar.addressField.textField,
                       scope: [sidebar.addressField, sidebar.favoritesGrid, sidebar.outlineView, sidebar.spaceBar])
    }

    // MARK: The library

    /// 48 favorites, kept folders six deep with 60-character titles and tabs at the bottom, an empty Tabs section,
    /// a notice under the address field, a finished download and a capture for the recent files and the File Library.
    /// Returns the deepest kept tab.
    private func buildDenseLibrary() async throws -> NodeID {
        let profile = window.profileID
        var commands: [Command] = []
        for index in 1...48 {
            commands.append(.openTab(url: server.url("/page/favorite-\(index)"), title: "Favorite \(index)",
                                     at: Location(.favorites(profile))))
        }
        func title(_ words: String) -> String {
            String((words + " " + String(repeating: "with a title long enough to need room ", count: 3)).prefix(60))
        }
        var parent: NodeID?
        for depth in 1...6 {
            let folder = NodeID()
            commands.append(.createFolder(id: folder, title: title("Folder level \(depth)"), at: Location(.kept(profile), parent: parent)))
            parent = folder
        }
        var leaf = NodeID()
        for index in 1...3 {
            leaf = NodeID()
            commands.append(.openTab(id: leaf, url: server.url("/page/deep-\(index)"), title: title("Deep tab \(index)"),
                                     at: Location(.kept(profile), parent: parent)))
        }
        try browser.tryPerform(commands)

        // A settled download, from a page that then closes so the Tabs section is empty again. Finished or failed, it
        // gives the File Library a row; DownloadsPanelTests own whether downloads finish, and GitHub's hosted Macs fail
        // this one with "Cannot create file".
        let page = try XCTUnwrap(window.newTab(url: server.url("/page/downloads-host")))
        try await waitForLoad(page)
        let center = browser.downloads, webView = try XCTUnwrap(page.webView)
        webView.startDownload(using: URLRequest(url: server.url("/file?name=audit-report.bin"))) { download in
            _ = MainActor.assumeIsolated { center.adopt(download, profileID: profile, pageURL: nil) }
        }
        try await wait("the download to settle", timeout: 60) {
            center.items.first.map { $0.state != .inProgress } ?? false
        }
        window.closeNode(page.nodeID)

        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let capture = dataDirectory.appending(path: "Capture of a page with a long title.png")
        try XCTUnwrap(BrowserWindowController.png(of: image)).write(to: capture)
        browser.captures.append(PageCapture(profileID: profile, file: capture, savedAt: Date()))
        window.shelf?.reload()
        window.recentFiles?.reload()

        window.sidebar.showNotice("Imported 48 favorites and 9 kept items from Arc into your kept tabs, which every space shows. "
                                  + "3 links were already in Loon.", duration: nil)
        return leaf
    }

    // MARK: The audit

    private func layOut(_ target: NSWindow) {
        target.contentView?.layoutSubtreeIfNeeded()
        target.layoutIfNeeded()
    }

    /// Runs every rule on `target`'s visible views. `overlays` are the views a state deliberately draws over others,
    /// which may cover controls beneath them.
    private func audit(_ state: String, _ target: NSWindow, overlays: [NSView] = [], keyLoops: [KeyLoop] = [],
                       file: StaticString = #filePath, line: UInt = #line) {
        guard let content = target.contentView else { return XCTFail("[\(state)] no content view", file: file, line: line) }
        var views: [NSView] = []
        collectVisible(content, into: &views)
        var faults: [String] = []
        faults += fixedSizes(views)
        faults += clippedText(views)
        faults += sidebarLabelRoom(views)
        faults += wholeRows(views)
        faults += hitTests(views, in: target, overlays: overlays)
        for loop in keyLoops { faults += keyLoop(loop, views) }
        for fault in faults { XCTFail("[\(state)] \(fault)", file: file, line: line) }
    }

    /// The views that draw: not hidden, not transparent, and not inside a page, whose own contents are the page's.
    private func collectVisible(_ view: NSView, into views: inout [NSView]) {
        guard !view.isHidden, view.alphaValue > 0, !(view is WKWebView), !Self.isPage(view) else { return }
        views.append(view)
        for subview in view.subviews { collectVisible(subview, into: &views) }
    }

    private static func isInsideList(_ view: NSView) -> Bool {
        var holder = view.superview
        while let current = holder {
            if current is NSTableView { return true }
            holder = current.superview
        }
        return false
    }

    private static func isAppKits(_ view: NSView) -> Bool {
        Bundle(for: type(of: view)) === Bundle(for: NSView.self)
    }

    private static func isPage(_ view: NSView) -> Bool {
        String(describing: type(of: view)).contains("Chromium")
    }

    private func describe(_ view: NSView) -> String {
        var parts = [String(describing: type(of: view))]
        if let id = view.identifier?.rawValue, !id.isEmpty { parts.append("id \(id)") }
        let label = (view as? NSTextField)?.stringValue ?? (view as? NSButton)?.title ?? view.accessibilityLabel() ?? ""
        if !label.isEmpty { parts.append("“\(label.prefix(40))”") }
        parts.append("frame \(view.frame.integral)")
        return parts.joined(separator: " ")
    }

    /// (a) A view held to a width or height by a required constant constraint is drawn at that size. The constraint
    /// sizes the alignment rectangle, so a view with alignment insets draws at another size (487c29f, 8d6f2fb).
    /// Loon's own views draw to their bounds, so their frame is read. AppKit's own classes, such as a slider whose frame
    /// leaves room for its knob, draw their bezel in the alignment rectangle, so that is read for them.
    private func fixedSizes(_ views: [NSView]) -> [String] {
        var faults: [String] = []
        for view in views {
            for constraint in view.constraints where type(of: constraint) == NSLayoutConstraint.self && constraint.isActive
                && constraint.priority == .required && constraint.relation == .equal && constraint.secondItem == nil
                && constraint.firstItem === view && [.width, .height].contains(constraint.firstAttribute) {
                let drawnRect = Self.isAppKits(view) ? view.alignmentRect(forFrame: view.frame) : view.frame
                let drawn = constraint.firstAttribute == .width ? drawnRect.width : drawnRect.height
                if abs(drawn - constraint.constant) > 0.5 {
                    let side = constraint.firstAttribute == .width ? "width" : "height"
                    faults.append("(a) \(describe(view)) is held to a \(side) of \(constraint.constant) but drawn at \(drawn)")
                }
            }
        }
        return faults
    }

    /// (b) Text with words in it has height, and wrapped text gets all the lines it needs (f42dea6, 2052bd3, 22eae94).
    private func clippedText(_ views: [NSView]) -> [String] {
        var faults: [String] = []
        for case let field as NSTextField in views where !field.stringValue.isEmpty {
            guard field.frame.height > 0 else {
                faults.append("(b) \(describe(field)) has no height")
                continue
            }
            guard field.maximumNumberOfLines != 1, let cell = field.cell else { continue }
            let needed = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: field.frame.width, height: .greatestFiniteMagnitude)).height
            if needed > field.frame.height + 0.5 {
                faults.append("(b) \(describe(field)) needs \(needed) pt for its lines but has \(field.frame.height)")
            }
        }
        return faults
    }

    /// (c) A title in a sidebar row keeps room for at least three characters (b13c73f).
    private func sidebarLabelRoom(_ views: [NSView]) -> [String] {
        var faults: [String] = []
        for case let list as NSOutlineView in views {
            list.enumerateAvailableRowViews { row, _ in
                var labels: [NSView] = []
                collectVisible(row, into: &labels)
                for case let label as NSTextField in labels where !label.stringValue.isEmpty {
                    let pointSize = label.font?.pointSize ?? NSFont.systemFontSize
                    if label.frame.width < 3 * pointSize {
                        faults.append("(c) \(describe(label)) in a sidebar row is narrower than three \(pointSize) pt characters")
                    }
                }
            }
        }
        return faults
    }

    /// (d) A list with rows shows at least one whole row (20b3310).
    private func wholeRows(_ views: [NSView]) -> [String] {
        var faults: [String] = []
        for case let scroll as NSScrollView in views {
            guard let table = scroll.documentView as? NSTableView, table.numberOfRows > 0 else { continue }
            let shown = scroll.documentVisibleRect
            let range = table.rows(in: shown)
            let whole = (range.location..<range.location + range.length).contains { row in
                let rect = table.rect(ofRow: row)
                return rect.height > 0 && rect.minY >= shown.minY - 0.5 && rect.maxY <= shown.maxY + 0.5
            }
            if !whole {
                faults.append("(d) \(describe(scroll)) shows no whole row of its \(table.numberOfRows) in \(shown.integral)")
            }
        }
        return faults
    }

    /// (e) A click at the middle of a visible enabled control that acts on clicks reaches it, unless a view the state
    /// draws over others on purpose covers it (d63de35). Hit testing starts at the window's frame view, as a real
    /// click's does, so views laid over the content view count. Exceptions:
    /// - A control that answers no hit itself, such as the address field's site icon while it opens no panel, means
    ///   clicks to go through it; the fault this rule finds is a view in front taking a click the control would take.
    /// - Scrollers: an overlay scroller at rest lets clicks through to the list under it.
    /// - Labels and pictures (text fields that cannot be edited, image views with no action) act on no click.
    private func hitTests(_ views: [NSView], in target: NSWindow, overlays: [NSView]) -> [String] {
        guard let frameView = target.contentView?.superview else { return ["(e) the window has no frame view"] }
        var faults: [String] = []
        for case let control as NSControl in views where control.isEnabled && Self.actsOnClicks(control) {
            let middle = NSPoint(x: control.bounds.midX, y: control.bounds.midY)
            // Scrolled out of view, or clipped away by a view that holds it: no click can land there.
            guard control.visibleRect.contains(middle), let holder = control.superview,
                  control.hitTest(control.convert(middle, to: holder)) != nil else { continue }
            let point = control.convert(middle, to: nil)
            let hit = frameView.hitTest(point)
            if let hit, hit === control || hit.isDescendant(of: control) { continue }
            let coveredByOverlay = hit.map { hit in
                overlays.contains { hit.isDescendant(of: $0) && !control.isDescendant(of: $0) }
            } ?? false
            if !coveredByOverlay {
                faults.append("(e) a click at the middle of \(describe(control)) reaches \(hit.map(describe) ?? "nothing")")
            }
        }
        return faults
    }

    private static func actsOnClicks(_ control: NSControl) -> Bool {
        switch control {
        case is NSScroller: return false
        case is NSTableView, is NSButton, is NSSlider, is NSPopUpButton, is NSSegmentedControl, is NSStepper: return true
        case let field as NSTextField: return field.isEditable
        default: return control.action != nil
        }
    }

    /// A key view loop the app links itself, from `start`, and the views whose controls it must reach. A hidden window
    /// never builds the loop AppKit works out for a window when it is ordered in, so only the app's own links can be
    /// followed: the sidebar's, from the address field to the space bar, and the File Library's. The little window, the
    /// web app window, the prompt bar and the customize popover link none and rely on AppKit's loop.
    struct KeyLoop {
        var start: NSView
        var scope: [NSView]
    }

    /// (f) Tab and Shift-Tab, following each view's next key view from the loop's start, reach every visible enabled
    /// button, editable text field, search field and list in its scope, and each draws a focus ring (e8d7adc, 45f8f8a).
    /// `nextKeyView` is followed rather than `nextValidKeyView`, so the Mac's Keyboard Navigation setting does not
    /// change the answer. Exceptions:
    /// - Controls inside a list's rows: the list takes the keyboard and its arrow keys reach its rows.
    /// - The space buttons other than the current space's: Tab stops at the current one and the arrow keys move from it.
    /// - Views that draw their own focus in place of AppKit's ring: the address field's text, which an accent ring goes
    ///   around while it is edited, the space buttons, which draw an edge, and the sidebar's list, which draws an edge
    ///   around its row with the keyboard.
    private func keyLoop(_ loop: KeyLoop, _ views: [NSView]) -> [String] {
        var reached: [NSView] = []
        for step in [\NSView.nextKeyView, \NSView.previousKeyView] {
            var next: NSView? = loop.start
            var seen: [NSView] = []
            while let view = next, !seen.contains(where: { $0 === view }) {
                seen.append(view)
                next = view[keyPath: step]
            }
            reached += seen
        }
        var faults: [String] = []
        for view in views where needsKeyboard(view) && loop.scope.contains(where: { view === $0 || view.isDescendant(of: $0) }) {
            if Self.isInsideList(view) { continue }
            if let chip = view as? SpaceChip, !chip.isSelectedSpace { continue }
            if !reached.contains(where: { $0 === view }) {
                faults.append("(f) Tab from \(describe(loop.start)) never reaches \(describe(view))")
            } else if view.focusRingType == .none, !(view is SpaceChip),
                      !(view === window.sidebar.addressField.textField || view === window.sidebar.outlineView) {
                faults.append("(f) \(describe(view)) takes the keyboard with no focus ring")
            }
        }
        return faults
    }

    private func needsKeyboard(_ view: NSView) -> Bool {
        if view is NSTableView { return true }
        if let control = view as? NSControl, !control.isEnabled { return false }
        switch view {
        case is NSSearchField, is NSTableView, is NSButton: return true
        case let field as NSTextField: return field.isEditable
        default: return false
        }
    }
}
