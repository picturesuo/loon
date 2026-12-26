// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Real top-level navigation through the shell's own controls.
@MainActor
final class NavigationTests: ShellTestCase {
    /// The real-browser gate: a page that forbids framing renders as a top-level tab and its
    /// cookie lands in the profile. An iframe dashboard cannot pass this.
    func testFramingForbiddenPageLoadsTopLevelWithCookie() async throws {
        try typeAddress(server.url("/xfo").absoluteString)
        let tab = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(tab, title: "Framing Forbidden")
        XCTAssertEqual(tab.url, server.url("/xfo"))
        XCTAssertTrue(tab.webView?.superview === window.content.webContainer, "web view is the tab's top-level view")
        XCTAssertEqual(tab.addressDisplay, AddressDisplay(text: server.url("/xfo").absoluteString, security: .loopback,
                                                          site: "127.0.0.1:\(server.port)", link: server.url("/xfo").absoluteString))
        XCTAssertEqual(window.sidebar.addressField.stringValue, server.url("/xfo").absoluteString)
        let isTopLevel = try await js("return window.top === window.self") as? Bool
        XCTAssertEqual(isTopLevel, true)

        try typeAddress(server.url("/cookie").absoluteString)
        try await waitForLoad(tab, title: "Cookie loon_session=xfo-ok")
        try await saveScreenshot("01-framing-forbidden-cookie")
    }

    func testBackForwardTitleAndAddressFollowTheCommittedPage() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(tab, title: "Page one")
        try typeAddress(server.url("/page/two").absoluteString)
        try await waitForLoad(tab, title: "Page two")
        XCTAssertTrue(window.sidebar.backButton.isEnabled)
        XCTAssertFalse(window.sidebar.forwardButton.isEnabled)
        XCTAssertEqual(window.window?.title, "Page two")

        window.sidebar.backButton.performClick(nil)
        try await wait("back to one") { tab.title == "Page one" && !tab.isLoading }
        XCTAssertEqual(window.sidebar.addressField.stringValue, server.url("/page/one").absoluteString)
        XCTAssertTrue(window.sidebar.forwardButton.isEnabled)

        window.sidebar.forwardButton.performClick(nil)
        try await wait("forward to two") { tab.title == "Page two" && !tab.isLoading }
        XCTAssertEqual(window.sidebar.addressField.stringValue, server.url("/page/two").absoluteString)

        // Script-driven title changes reach the tab row, the title strip and the window title.
        try typeAddress(server.url("/title-change").absoluteString)
        try await wait("title change") { tab.title == "After Change" }
        let cell = window.sidebar.outlineView.view(atColumn: 0, row: window.sidebar.row(of: tab.nodeID),
                                                   makeIfNecessary: false) as? NodeCellView
        XCTAssertEqual(cell?.titleLabel.stringValue, "After Change")
        XCTAssertEqual(window.window?.title, "After Change")

        window.sidebar.reloadButton.performClick(nil)
        try await wait("reload") { self.server.count("/title-change") == 2 && !tab.isLoading }
    }

    func testTypedSearchAndSchemelessHosts() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress("loon of a wave")
        try await waitForLoad(tab, title: "Page search")
        let query = server.requests.last { $0.path == "/page/search" }?.query
        XCTAssertEqual(query, "q=loon%20of%20a%20wave")

        try typeAddress("127.0.0.1:\(server.port)/page/typed")
        try await waitForLoad(tab, title: "Page typed")
        XCTAssertEqual(tab.url?.scheme, "http")

        // Script URLs typed into the field are searched, never run.
        try typeAddress("javascript:document.title='owned'")
        try await wait("search for javascript text") {
            !tab.isLoading && tab.url?.path() == "/page/search"
        }
        XCTAssertNotEqual(tab.title, "owned")
    }

    func testEscapeRestoresTheTruthfulAddress() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(tab, title: "Page one")
        let field = window.sidebar.addressField
        XCTAssertTrue(window.window!.makeFirstResponder(field.textField))
        let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("not committed", replacementRange: editor.selectedRange())
        // A background update while editing must not clobber the typing.
        window.tabDidChange(tab)
        XCTAssertEqual(field.stringValue, "not committed")
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(field.stringValue, server.url("/page/one").absoluteString)
        XCTAssertEqual(tab.url, server.url("/page/one"))
    }

    func testNavigationErrorShowsShellErrorAndRecovers() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(tab, title: "Page one")

        let closed = URL(string: "http://127.0.0.1:\(try closedPort())/unreachable")!
        try typeAddress(closed.absoluteString)
        try await wait("error") { tab.pageError != nil && !tab.isLoading }
        guard case .navigationFailed(let url, let code, _, _) = tab.pageError else { return XCTFail("no error") }
        XCTAssertEqual(url, closed)
        XCTAssertEqual(code, NSURLErrorCannotConnectToHost)
        XCTAssertFalse(window.content.problemView.isHidden)
        XCTAssertEqual(window.content.problemView.titleLabel.stringValue, "Can’t open this page")
        XCTAssertTrue(window.content.problemView.detailLabel.stringValue.contains(closed.absoluteString))
        // The address shows what failed, not the page underneath, and never claims security.
        XCTAssertEqual(window.sidebar.addressField.stringValue, closed.absoluteString)
        XCTAssertEqual(tab.addressDisplay.security, .loopback, "a failed load on this Mac stays a local address")
        try await saveScreenshot("05-navigation-error")

        // Back dismisses the error and returns to the committed page without a reload.
        let before = server.count("/page/one")
        window.sidebar.backButton.performClick(nil)
        XCTAssertNil(tab.pageError)
        XCTAssertTrue(window.content.problemView.isHidden)
        XCTAssertEqual(window.sidebar.addressField.stringValue, server.url("/page/one").absoluteString)
        XCTAssertEqual(server.count("/page/one"), before)

        // Try Again re-attempts the failed URL.
        try typeAddress(closed.absoluteString)
        try await wait("error again") { tab.pageError != nil && !tab.isLoading }
        window.content.problemView.actionButton.performClick(nil)
        try await wait("retry fails again") { tab.pageError != nil && !tab.isLoading }
    }

    func testFetchBadPortIsExplained() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress("http://127.0.0.1:6000/")
        guard case .navigationFailed(_, _, _, let description) = tab.pageError else { return XCTFail("no error") }
        XCTAssertEqual(description, "Port 6000 is blocked for web pages for security reasons.")
        XCTAssertFalse(window.content.problemView.isHidden)
        XCTAssertEqual(window.sidebar.addressField.stringValue, "http://127.0.0.1:6000/")

        // Try Again in a fresh tab keeps explaining the blocked port instead of doing nothing or loading blank.
        window.content.problemView.actionButton.performClick(nil)
        guard case .navigationFailed = tab.pageError else { return XCTFail("retry cleared the bad-port error") }
        XCTAssertNil(tab.webView)

        // Over a committed page, Try Again and Reload keep explaining the blocked port.
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(tab, title: "Page one")
        try typeAddress("http://127.0.0.1:6000/")
        for retry in [{ self.window.content.problemView.actionButton.performClick(nil) }, { tab.reload() }] {
            retry()
            guard case .navigationFailed(_, _, _, let again) = tab.pageError else { return XCTFail("retry cleared the error") }
            XCTAssertEqual(again, description)
            XCTAssertFalse(window.content.problemView.isHidden)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(tab.url, server.url("/page/one"))
            XCTAssertNotNil(tab.pageError)
        }
    }

    /// Tabs opened with a URL (launch URLs, opened URLs, Command- and middle-click) check the port too.
    func testTabOpenedWithBadPortURLIsExplained() async throws {
        let blocked = URL(string: "http://127.0.0.1:6000/")!
        let tab = try XCTUnwrap(window.newTab(url: blocked))
        guard case .navigationFailed(let url, _, _, let description) = tab.pageError else { return XCTFail("no error") }
        XCTAssertEqual(url, blocked)
        XCTAssertEqual(description, "Port 6000 is blocked for web pages for security reasons.")
        XCTAssertFalse(window.content.problemView.isHidden)
        XCTAssertEqual(window.sidebar.addressField.stringValue, "http://127.0.0.1:6000/")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(tab.committedNavigationCount, 0)
        XCTAssertNotNil(tab.pageError)
    }

    /// A TCP port on 127.0.0.1 with nothing listening.
    func closedPort() throws -> Int {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(socket) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        try withUnsafeMutablePointer(to: &address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                guard Darwin.bind(socket, raw, length) == 0, Darwin.getsockname(socket, raw, &length) == 0 else {
                    throw POSIXError(.EADDRNOTAVAIL)
                }
            }
        }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    func testPageCannotPutDataDocumentAtTopLevel() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/data-top").absoluteString)
        try await waitForLoad(tab, title: "Data Top")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(tab.url, server.url("/data-top"))
        XCTAssertEqual(tab.title, "Data Top")
    }

    func testExternalSchemeLinkIsExplainedNotOpened() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/external").absoluteString)
        try await waitForLoad(tab, title: "External Link")
        try await click(elementID: "mail")
        try await wait("external-app notice") { !tab.prompts.isEmpty }
        let prompt = try XCTUnwrap(tab.prompts.first)
        XCTAssertEqual(prompt.kind, .externalApp(scheme: "mailto"))
        XCTAssertFalse(window.content.promptBar.isHidden)
        XCTAssertEqual(window.content.promptBar.siteLabel.stringValue, "http://127.0.0.1:\(server.port)")
        XCTAssertTrue(window.content.promptBar.messageLabel.stringValue.hasPrefix("tried to open a “mailto:” link"))
        window.content.promptBar.primaryButton.performClick(nil)
        XCTAssertTrue(tab.prompts.isEmpty)
        XCTAssertTrue(window.content.promptBar.isHidden)
        XCTAssertEqual(tab.url, server.url("/external"))
    }

    // MARK: Keyboard focus around the address field

    /// A key press delivered to the window the way AppKit hands it to the first responder.
    private func sendKey(_ characters: String, keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws {
        let nsWindow = try XCTUnwrap(window.window)
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
                                                   charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
        nsWindow.sendEvent(event)
    }

    private func pageHasKeyboardFocus(_ tab: BrowserTab) -> Bool {
        guard let webView = tab.webView, let responder = window.window?.firstResponder as? NSView else { return false }
        return responder === webView || responder.isDescendant(of: webView)
    }

    /// After Return opens a page, and after Escape leaves the field, the keyboard is in the page:
    /// site shortcuts and Page Down work without a click first.
    func testReturnAndEscapeHandKeyboardFocusToThePage() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/form").absoluteString)
        try await waitForLoad(tab, title: "Form")
        XCTAssertTrue(pageHasKeyboardFocus(tab), "Return leaves the keyboard in the page it opened")
        try await js("""
            window.__keys = 0;
            document.addEventListener('keydown', () => { window.__keys += 1 });
            document.body.style.height = '6000px';
            """)
        try sendKey("j", keyCode: 38)
        try sendKey(String(Character(UnicodeScalar(NSPageDownFunctionKey)!)), keyCode: 121, [.function])
        try await waitAsync("keys reach the page") { (try? await self.js("return window.__keys")) as? Int == 2 }
        try await waitAsync("Page Down scrolls the page") {
            ((try? await self.js("return window.scrollY")) as? Double ?? 0) > 0
        }

        try performMenu("File", "Open Location…")
        let field = window.sidebar.addressField
        let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView)
        editor.insertText("not committed", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(field.stringValue, server.url("/form").absoluteString, "Escape restores the truthful address")
        XCTAssertTrue(pageHasKeyboardFocus(tab), "and gives the page its keyboard back")
        XCTAssertEqual(server.count("/form"), 1, "handing focus back does not reload")
        XCTAssertEqual(tab.committedNavigationCount, 1)
    }

    /// Return with nothing to open keeps the blank tab; there is no page to focus.
    func testReturnWithNothingToOpenKeepsTheBlankTab() throws {
        let tab = try XCTUnwrap(window.selectedTab)
        XCTAssertTrue(tab.isBlank)
        try typeAddress("   ")
        XCTAssertTrue(tab.isBlank)
        XCTAssertTrue(window.selectedTab === tab)
        XCTAssertFalse(window.sidebar.addressField.isEditing)
        XCTAssertTrue(window.window?.firstResponder === window.window)
    }

    // MARK: Hidden sidebar

    /// ⌘L, and Return with nothing typed in the launcher ⌘T opens, bring a hidden sidebar out as a peek before
    /// focusing the address field, so nothing is typed into a field nobody can see. The sidebar stays hidden, as the
    /// person chose: the peek stays while the address is edited and slides away once the page opens, as Arc keeps
    /// its sidebar hidden while ⌘L edits the address. The launcher itself leaves it hidden.
    func testOpenLocationAndNewTabPeekAHiddenSidebarAndLeaveItHidden() async throws {
        window.peek.pressedMouseButtons = { 0 }
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(tab, title: "Page one")
        let field = window.sidebar.addressField
        window.sidebarItem.isCollapsed = true
        for (item, page) in [("Open Location…", "two"), ("New Tab", "three")] {
            window.window?.contentView?.layoutSubtreeIfNeeded()
            XCTAssertTrue(field.isHiddenOrHasHiddenAncestor, "the sidebar is hidden before \(item)")
            try performMenu("File", item)
            if item == "New Tab" {
                XCTAssertEqual(window.commandBar?.isOpen, true, "⌘T opens the launcher")
                XCTAssertTrue(window.sidebarItem.isCollapsed, "over the page, with the sidebar still hidden")
                window.commandBar?.activateSelection()
            }
            window.window?.contentView?.layoutSubtreeIfNeeded()
            XCTAssertTrue(window.sidebarItem.isCollapsed, "\(item) leaves the sidebar hidden")
            XCTAssertTrue(window.peek.isShown, "\(item) brings the sidebar out as a peek")
            XCTAssertTrue(field.isDescendant(of: window.peek.hover.panel))
            XCTAssertTrue(field.isEditing, "\(item) focuses the address field")
            XCTAssertFalse(field.isHiddenOrHasHiddenAncestor, "\(item) leaves the field where it can be seen")
            XCTAssertGreaterThan(field.visibleRect.width, 0)
            XCTAssertEqual(window.peek.holds, ["address"])
            try await Task.sleep(for: .seconds(SidebarPeek.leaveDelay * 2))
            XCTAssertTrue(window.peek.isShown, "the peek stays while the address is edited")
            if item == "New Tab" {
                XCTAssertTrue(try XCTUnwrap(window.selectedTab).isBlank, "⌘T opened a new tab")
                try await saveScreenshot("12-new-tab-peeks-hidden-sidebar")
            }
            let shown = try XCTUnwrap(window.selectedTab)
            try typeAddress(server.url("/page/\(page)").absoluteString)
            try await waitForLoad(shown, title: "Page \(page)")
            try await wait("the peek slides away once the page opens") { self.window.peek.phase == .hidden }
            XCTAssertTrue(window.sidebarItem.isCollapsed, "the sidebar is still hidden after \(item)")
        }
    }

    /// Switching to a blank tab while the sidebar is hidden neither brings the sidebar out nor
    /// focuses the hidden field; ⌘L still does both.
    func testSwitchingToABlankTabWithTheSidebarHiddenFocusesNothingOutOfSight() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(tab, title: "Page one")
        let blank = try XCTUnwrap(window.newTab(activate: false))
        window.sidebarItem.isCollapsed = true
        window.window?.makeFirstResponder(nil)
        window.select(blank)
        XCTAssertTrue(window.selectedTab === blank)
        XCTAssertTrue(window.sidebarItem.isCollapsed, "switching tabs keeps the sidebar hidden")
        XCTAssertFalse(window.sidebar.addressField.isEditing, "and focuses no hidden field")
        try performMenu("File", "Open Location…")
        XCTAssertTrue(window.peek.isShown)
        XCTAssertTrue(window.sidebar.addressField.isEditing)
    }

    // MARK: Placeholder readability

    /// The placeholder and search glyph use the sidebar's contrast-checked color for the field,
    /// following the space's tint, instead of vibrant system colors.
    func testAddressPlaceholderAndSearchGlyphUseTheContrastCheckedHintColor() throws {
        let field = window.sidebar.addressField
        func check(_ label: String) {
            let chrome = window.sidebar.chrome
            let placeholder = field.textField.placeholderAttributedString
            XCTAssertEqual(placeholder?.string, AddressField.placeholder, label)
            XCTAssertEqual(placeholder?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, chrome.fieldHint, label)
            XCTAssertEqual(field.securityIcon.contentTintColor, chrome.fieldHint, label)
            XCTAssertGreaterThanOrEqual(chrome.contrast(of: chrome.fieldHint, over: chrome.field), SidebarChrome.minimumContrast, label)
            XCTAssertEqual(field.fill, chrome.fieldFill, "the field draws the fill its hint was checked over: \(label)")
        }
        check("default tint")
        drawSidebar(with: RGBAColor(sidebarHue: 24, alpha: 0.35))
        check("strongest orange tint")
        // The look editor's 175° hue at its strongest, in Dark.
        let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
        window.window?.appearance = dark
        drawSidebar(with: RGBAColor(sidebarHue: 175, alpha: SpaceSettings.tintStrengthRange.upperBound))
        check("dark, strongest 175° tint")
        // The same hue undimmed is brighter than any space draws: white at Arc's 10 % would lift the field too far for
        // even white words to reach 4.5:1 over it, so the fill weakens.
        let pale = SidebarChrome.make(tint: RGBAColor(sidebarHue: 175, alpha: SpaceSettings.tintStrengthRange.upperBound),
                                      appearance: dark)
        XCTAssertLessThan(pale.fieldFill.alphaComponent, Theme.sidebarFillAlpha(dark))
        XCTAssertGreaterThanOrEqual(pale.contrast(of: pale.fieldHint, over: pale.field), SidebarChrome.minimumContrast)
    }
}
