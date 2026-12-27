// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The approved plan for smoother motion: a panel, notice or bar that closes is gone for clicks and keys at once, and
/// only a picture of it fades out. "Opening gets motion as well as closing."
@MainActor
final class PanelMotionTests: ShellTestCase {
    override func setUp() async throws {
        try await super.setUp()
        try showFarOffScreen(window)
        Motion.reducedOverride = false
    }

    override func tearDown() async throws {
        Motion.reducedOverride = nil
        window?.window?.orderOut(nil)
        try await super.tearDown()
    }

    private func isFadingIn(_ view: NSView) -> Bool {
        (view.layer?.animationKeys() ?? []).contains { key in
            guard let fade = view.layer?.animation(forKey: key) as? CABasicAnimation else { return false }
            return fade.keyPath == "opacity" && fade.toValue as? Double == 1
        }
    }

    private func leaving(in parent: NSView) -> Int {
        (parent.layer?.sublayers ?? []).filter { $0.name == Motion.leavingName }.count
    }

    /// Opens and closes a view in `parent`: it fades in, and closing leaves one picture there that goes by itself.
    private func checkFades(_ name: String, in parent: NSView, open: () throws -> NSView, close: () throws -> Void,
                            file: StaticString = #filePath, line: UInt = #line) async throws {
        // Another part of `parent` may still be on its way out, as a page's loading line is.
        try await wait("earlier motion to end", file: file, line: line) { leaving(in: parent) == 0 }
        let view = try open()
        XCTAssertTrue(isFadingIn(view), "\(name) fades in", file: file, line: line)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        CATransaction.flush()
        let middle = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let content = try XCTUnwrap(window.window?.contentView)
        try close()
        XCTAssertTrue(view.superview == nil || view.isHidden, "\(name) is gone at once", file: file, line: line)
        XCTAssertEqual(leaving(in: parent), 1, "a picture of \(name) fades out", file: file, line: line)
        let hit = content.hitTest(content.superview?.convert(middle, from: nil) ?? middle)
        XCTAssertFalse(hit?.isDescendant(of: view) == true, "\(name) takes no click while it fades", file: file, line: line)
        try await wait("the picture of \(name) to go", file: file, line: line) { leaving(in: parent) == 0 }
    }

    func testANoticeFadesInAndOut() async throws {
        let notice = window.sidebar.noticeView
        try await checkFades("the notice", in: try XCTUnwrap(notice.superview)) {
            window.sidebar.showNotice("Saved to Downloads.", style: .info)
            return notice
        } close: { notice.hide() }
    }

    func testThePlusPanelFadesInAndOut() async throws {
        let bar = window.sidebar.spaceBar
        bar.createButton.performClick(nil)
        let parent = try XCTUnwrap(bar.creationPanel?.superview)
        try await checkFades("the + panel", in: parent) { try XCTUnwrap(bar.creationPanel) } close: { bar.creationPanel?.close() }
    }

    func testTheBoostEditorFadesInAndOut() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        tab.load(server.url("/page/one"))
        try await waitForLoad(tab)
        let pane = window.focusedPane
        try await checkFades("the Boost editor", in: pane.view) {
            window.editBoost()
            return try XCTUnwrap(pane.boostEditor).view
        } close: { pane.showEditor(nil) }
    }

    func testTheRecentFilesFadeOut() async throws {
        let recent = window.recentFilesList
        recent.show()
        try await checkFades("the recent files", in: try XCTUnwrap(recent.view.superview)) { recent.view } close: { recent.hide() }
        XCTAssertFalse(recent.isOpen)
    }

    func testThePagesQuestionBarFadesInAndOut() async throws {
        let tab = try XCTUnwrap(window.selectedTab), bar = window.content.promptBar
        tab.load(server.url("/page/one"))
        try await waitForLoad(tab)
        var answer: PagePrompt.Response?
        try await checkFades("the question bar", in: try XCTUnwrap(bar.superview)) {
            tab.enqueue(PagePrompt(kind: .confirm, origin: nil, embeddingOrigin: nil, message: "Delete this recipe?") { answer = $0 })
            return bar
        } close: { bar.primaryButton.performClick(nil) }
        XCTAssertEqual(answer, .ok)
    }

    /// The site panel is a window of its own. Closed, it gives the keyboard back and lets clicks through at once, shows
    /// only a picture of itself, and is gone once that has faded.
    func testTheSitePanelIsOutOfTheWayAtOnceAndFadesOut() async throws {
        try XCTSkipIf(CGDisplayIsAsleep(CGMainDisplayID()) != 0, "AppKit fades a window only while the display is awake")
        let tab = try XCTUnwrap(window.selectedTab), parent = try XCTUnwrap(window.window)
        tab.load(server.url("/page/one"))
        try await waitForLoad(tab)
        // AppKit gives no window the keyboard while the test app is in the background, so it is told the panel has it.
        var keyboardTo: [NSWindow] = [], replaced: [(Method, IMP)] = []
        func replace(_ name: String, _ block: Any) throws {
            let method = try XCTUnwrap(class_getInstanceMethod(NSWindow.self, NSSelectorFromString(name)))
            replaced.append((method, method_setImplementation(method, imp_implementationWithBlock(block))))
        }
        defer { for (method, old) in replaced { method_setImplementation(method, old) } }
        try replace("isKeyWindow", { $0 is SiteControlsWindow } as @convention(block) (NSWindow) -> Bool)
        try replace("makeKeyWindow", { keyboardTo.append($0) } as @convention(block) (NSWindow) -> Void)
        // With no display of its own the panel stays by its far-off window; macOS 27 names the nearest one.
        try replace("screen", { _ in nil } as @convention(block) (NSWindow) -> NSScreen?)

        window.presentSitePanel()
        let controls = try XCTUnwrap(window.sitePanel), panel = try XCTUnwrap(controls.panel)
        // A small display may take the see-through browser window in; the panel, which is seen, stays off every display.
        panel.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        panel.hidesOnDeactivate = false
        parent.addChildWindow(panel, ordered: .above)
        panel.fadeIn()
        XCTAssertLessThan(panel.alphaValue, 1, "it fades in")
        try await wait("the panel to be there") { panel.alphaValue == 1 }
        CATransaction.flush()

        let closed = CACurrentMediaTime()
        controls.close()
        XCTAssertNil(window.sitePanel)
        XCTAssertEqual(keyboardTo, [parent], "the browser window has the keyboard again")
        XCTAssertTrue(panel.ignoresMouseEvents, "a click goes to what is under the panel")
        XCTAssertNil(controls.view.window, "no control is left in it")
        XCTAssertTrue(panel.isVisible)
        XCTAssertNotNil(panel.contentView?.layer?.sublayers?.first?.contents, "a picture of it is, to fade")
        try await wait("the panel to go") { !panel.isVisible }
        XCTAssertGreaterThanOrEqual(CACurrentMediaTime() - closed, Motion.fadeDuration, "not before it has faded")
        XCTAssertLessThan(panel.alphaValue, 0.5)
        XCTAssertNil(panel.parent)
    }

    /// "File Library closes the way it opens", and opening it again mid-way keeps it open.
    func testTheFileLibraryClosesAtOnceAndThePageSlidesBack() async throws {
        SidebarPeek.reduceMotionOverride = false
        defer { SidebarPeek.reduceMotionOverride = nil }
        let width = window.sidebarWidth, saved = browser.state.sidebar.width
        window.showDownloads(nil)
        let shelf = try XCTUnwrap(window.shelf), tabs = try XCTUnwrap(window.sidebar.contentView)
        try await wait("the opening to end") { !self.window.sidebarSlide.isOpening }
        XCTAssertEqual(window.sidebarWidth, LibraryView.width, accuracy: 0.5)
        shelf.choose(.archived)
        XCTAssertTrue((shelf.view.layer?.animationKeys() ?? []).contains { shelf.view.layer?.animation(forKey: $0) is CATransition },
                      "one section fades into the next")

        shelf.close(restoringFocus: true)
        XCTAssertFalse(shelf.isOpen)
        XCTAssertNil(shelf.view.superview, "the Library takes no click or key any more")
        XCTAssertFalse(tabs.isHidden, "the tabs are back at once")
        XCTAssertEqual(tabs.frame.width, width, accuracy: 0.5, "as wide as they stay")
        let page = window.splitController.splitView.arrangedSubviews[1]
        let slide = try XCTUnwrap(page.layer?.animation(forKey: "sidebar.slide") as? CABasicAnimation)
        XCTAssertEqual(slide.toValue as? CGFloat ?? 0, width - LibraryView.width, accuracy: 0.5, "the page slides over the Library's room")
        let column = try XCTUnwrap(page.layer), strip = try XCTUnwrap(column.superlayer)
        // Where the page is halfway: the wide sidebar must not cover the part of it that has come over the room.
        column.setValue((width - LibraryView.width) / 2, forKeyPath: "transform.translation.x")
        let covered = strip.convert(CGPoint(x: LibraryView.width - 20, y: strip.bounds.midY), to: strip.superlayer)
        let top = sequence(first: strip.hitTest(covered)) { $0?.superlayer }.first { $0 == nil || $0 === column }
        XCTAssertTrue(top.flatMap { $0 } === column, "the page is drawn over the room it slides across")
        column.setValue(0, forKeyPath: "transform.translation.x")

        window.showDownloads(nil)
        try await wait("the second opening to end") { !self.window.sidebarSlide.isOpening }
        XCTAssertTrue(shelf.isOpen)
        XCTAssertEqual(window.sidebarWidth, LibraryView.width, accuracy: 0.5, "the first closing does not end the opening after it")
        shelf.close(restoringFocus: true)
        try await wait("the page to be back") { !self.window.sidebarSlide.isOpening }
        XCTAssertEqual(column.zPosition, 0, "the page is back in its place beside the sidebar")
        XCTAssertEqual(window.sidebarWidth, width, accuracy: 0.5)
        XCTAssertEqual(browser.state.sidebar.width, saved, "the Library's width is never saved as the sidebar's")
    }

    /// "The loading line glides between values and fades out when done", and another tab's line is simply there.
    func testTheLoadingLineGlidesAndFadesOut() async throws {
        let tab = try XCTUnwrap(window.selectedTab), parent = try XCTUnwrap(window.window?.contentView)
        let line = ProgressLine(frame: NSRect(x: 0, y: 0, width: 200, height: 2))
        parent.addSubview(line)
        line.set(progress: 0.25, visible: true, of: tab)
        let fill = try XCTUnwrap(line.subviews.first)
        CATransaction.flush()
        line.set(progress: 0.75, visible: true, of: tab)
        XCTAssertEqual(fill.frame.width, 150)
        let glide = try XCTUnwrap(fill.layer?.animation(forKey: "glide") as? CASpringAnimation)
        XCTAssertEqual(glide.fromValue as? Double, 50, "from where it was")
        XCTAssertEqual(glide.toValue as? Double, 150)
        CATransaction.flush()
        line.set(progress: 1, visible: false, of: tab)
        XCTAssertTrue(line.isHidden)
        XCTAssertEqual(leaving(in: parent), 1)
        let other = try XCTUnwrap(window.newTab())
        line.set(progress: 0.5, visible: true, of: other)
        XCTAssertEqual(fill.layer?.animationKeys() ?? [], [], "another tab's line does not glide from this one's")
    }

    /// Nothing moves in a window no one sees: at launch, on restore and in hidden windows.
    func testNothingMovesInAHiddenWindow() throws {
        window.window?.orderOut(nil)
        let notice = window.sidebar.noticeView, parent = try XCTUnwrap(notice.superview)
        window.sidebar.showNotice("Saved to Downloads.", style: .info)
        XCTAssertFalse(isFadingIn(notice))
        notice.hide()
        XCTAssertEqual(leaving(in: parent), 0)
    }
}
