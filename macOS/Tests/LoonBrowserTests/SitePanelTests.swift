// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The site panel, from the plan's site-panel part, laid out as Arc's site controls (the Arc sidebar plan's site
/// controls part): clicking the address field's site icon or its sliders glyph shows one panel for the shown page's
/// site in the window's profile, with Share, Capture Page, Copy Link as Markdown and Print tiles, the zoom with Reset,
/// Allow Ads in step with the address field's menu item, Camera and Microphone as Ask, Allow or Block remembered per
/// site (Block never prompts, Allow skips Loon's prompt, and the prompt offers Remember for This Site), and the site's
/// cookies and data with Clear, which removes only that site's data in that profile. Each setting is a row whose
/// click opens its choices in place. Every tile and row is reachable by keyboard and labelled for VoiceOver.
/// Pages come from the loopback fixture server, whose `127.0.0.1` and `localhost` hosts are two sites.
@MainActor
final class SitePanelTests: ShellTestCase {
    var rulesFile: URL!

    /// The blocker's test list, so Allow Ads can be changed (it is unavailable without one).
    override var contentRules: URL? { rulesFile }

    override func setUp() async throws {
        rulesFile = FileManager.default.temporaryDirectory.appending(path: "loon-rules-\(UUID().uuidString).json")
        try Data(ContentBlockingTests.rule.utf8).write(to: rulesFile)
        try await super.setUp()
    }

    override func tearDown() async throws {
        try await super.tearDown()
        try? FileManager.default.removeItem(at: rulesFile)
    }

    var field: AddressField { window.sidebar.addressField }

    /// The view a click at the middle of the site icon reaches.
    func viewUnderSiteIcon() throws -> NSView? {
        let icon = field.securityIcon
        let center = icon.convert(NSPoint(x: icon.bounds.midX, y: icon.bounds.midY), to: nil)
        // hitTest takes a point in the receiver's superview.
        return field.hitTest(try XCTUnwrap(field.superview).convert(center, from: nil))
    }

    /// Clicks the address field's site icon where it is drawn, as the pointer does.
    func clickSiteButton(file: StaticString = #filePath, line: UInt = #line) throws {
        let hit = try viewUnderSiteIcon()
        XCTAssertTrue(hit === field.securityIcon, "the click lands on the site icon, not \(String(describing: hit))",
                      file: file, line: line)
        field.securityIcon.performClick(nil)
    }

    func openPanel(file: StaticString = #filePath, line: UInt = #line) throws -> SitePanelController {
        try clickSiteButton(file: file, line: line)
        return try XCTUnwrap(window.sitePanel, "the site panel opened", file: file, line: line)
    }

    /// Chooses `title` among a setting row's choices, as a click on that item of the menu the row opens does.
    func choose(_ title: String, in row: SiteSettingRow, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(row.choose(title), "\(row.nameLabel.stringValue) offers \(title)", file: file, line: line)
    }

    /// Whether a row's choice can be picked now.
    func offers(_ title: String, in row: SiteSettingRow) -> Bool {
        row.choicesMenu().item(withTitle: title)?.isEnabled == true
    }

    /// The tab, its web view and its main frame, for driving camera and microphone requests directly: WebKit holds
    /// them for pages that are not in a visible window (`PageRequestTests.testHiddenPagesNeverGetCameraOrLocation`).
    func pageWithFrame(_ path: String, title: String) async throws -> (BrowserTab, WKWebView, WKFrameInfo) {
        let tab = try await openTab(path, title: title)
        let webView = try XCTUnwrap(tab.webView)
        let catcher = FrameCatcher()
        webView.configuration.userContentController.add(catcher, name: "frame")
        defer { webView.configuration.userContentController.removeScriptMessageHandler(forName: "frame") }
        try await js("window.webkit.messageHandlers.frame.postMessage('main')", in: tab)
        try await wait("frame info") { !catcher.frames.isEmpty }
        return (tab, webView, try XCTUnwrap(catcher.frames.first))
    }

    func request(_ type: WKMediaCaptureType, _ tab: BrowserTab, _ webView: WKWebView,
                 _ frame: WKFrameInfo) -> Task<WKPermissionDecision, Never> {
        Task { await tab.webView(webView, decideMediaCapturePermissionsFor: frame.securityOrigin, initiatedBy: frame, type: type) }
    }

    /// The decision for a request that should be answered with no prompt. A prompt instead fails the test and is
    /// refused, so the request still ends.
    func unpromptedDecision(_ type: WKMediaCaptureType, _ tab: BrowserTab, _ webView: WKWebView, _ frame: WKFrameInfo,
                            file: StaticString = #filePath, line: UInt = #line) async throws -> WKPermissionDecision? {
        let decision = DecisionBox()
        let asked = Task {
            decision.value = await tab.webView(webView, decideMediaCapturePermissionsFor: frame.securityOrigin,
                                               initiatedBy: frame, type: type)
        }
        try await wait("a decision or a prompt", file: file, line: line) { decision.value != nil || !tab.prompts.isEmpty }
        if decision.value == nil {
            XCTFail("the request was asked", file: file, line: line)
            window.content.promptBar.secondaryButton.performClick(nil)
        }
        await asked.value
        return decision.value
    }

    var site: String { "http://127.0.0.1:\(server.port)" }

    // MARK: Opening

    func testTheSiteIconOpensThePanelForTheShownSiteInTheWindowsProfile() async throws {
        try openBlankTab()
        field.abandonEditing()
        XCTAssertFalse(field.securityIcon.opensSitePanel, "a blank page has no site")
        XCTAssertEqual(field.securityIcon.accessibilityRole(), .image)
        XCTAssertFalse(try viewUnderSiteIcon() === field.securityIcon, "a click there is not the icon's")

        let tab = try await openTab("/page/one", title: "Page one")
        field.abandonEditing()
        XCTAssertTrue(field.securityIcon.opensSitePanel)
        XCTAssertEqual(field.securityIcon.accessibilityRole(), .button)
        XCTAssertEqual(field.securityIcon.accessibilityLabel(), "Local address on this Mac")
        XCTAssertEqual(field.securityIcon.accessibilityHelp(), "Shows this site’s settings")
        let panel = try openPanel()
        XCTAssertTrue(panel.tab === tab)
        XCTAssertEqual(panel.site, site)
        XCTAssertEqual(panel.view.accessibilityLabel(), "Site controls for http://127.0.0.1:\(server.port)")
        XCTAssertEqual(panel.securityPill.label.stringValue, "Local")
        XCTAssertEqual(panel.securityPill.accessibilityLabel(), "Local address on this Mac")
        XCTAssertEqual(panel.dataDomain, "127.0.0.1")

        // The site controls at the field's end, shown with the pointer over it, open the same panel, as Arc's do.
        let controls = field.siteControlsButton
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(controls.action), to: controls.target, from: controls))
        let again = try XCTUnwrap(window.sitePanel, "the site controls opened the site panel")
        XCTAssertFalse(again === panel, "a new panel for the shown page")
        XCTAssertTrue(again.tab === tab)
        XCTAssertEqual(again.site, site)

        // While the address is edited the icon is the search glyph, which opens nothing.
        field.focus()
        XCTAssertFalse(field.securityIcon.opensSitePanel)
        field.abandonEditing()

        // The panel is for that page: once the window shows another site it closes.
        try typeAddress("http://localhost:\(server.port)/page/two")
        try await waitForLoad(tab, title: "Page two")
        XCTAssertNil(window.sitePanel)

        // In another profile the panel reads that profile's settings.
        let first = window.profileID
        let other = try XCTUnwrap(window.createProfile())
        profileIDs.insert(other.rawValue)
        browser.setSitePermission(.block, for: .camera, onSite: site, in: other)
        let otherTab = try await openTab("/page/three", title: "Page three")
        XCTAssertEqual(otherTab.context.profile.id, other)
        let otherPanel = try openPanel()
        XCTAssertTrue(otherPanel.tab === otherTab)
        XCTAssertEqual(otherPanel.cameraRow.stateText, "Block")
        XCTAssertEqual(browser.store.sitePermission(.camera, onSite: site, in: first), .ask, "the first profile still asks")
    }

    // MARK: Zoom

    func testTheZoomShowsTheCurrentValueAndResetForgetsTheSitesZoom() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        browser.zoom(tab, steps: 1)
        try await wait("zoomed") { tab.pageZoom == 1.1 }
        XCTAssertEqual(browser.store.pageZoom(forSite: site, in: window.profileID), 1.1)
        let panel = try openPanel()
        XCTAssertEqual(panel.zoomRow.stateText, "110%")
        XCTAssertEqual(panel.zoomRow.choiceTitles, ["Zoom Out", "Zoom In", "Reset to 100%"])
        XCTAssertTrue(offers("Reset to 100%", in: panel.zoomRow))

        choose("Reset to 100%", in: panel.zoomRow)
        try await wait("actual size") { tab.pageZoom == 1 }
        XCTAssertNil(browser.store.pageZoom(forSite: site, in: window.profileID), "the site's zoom is forgotten")
        XCTAssertEqual(browser.store.pageZooms, [:])
        XCTAssertEqual(panel.zoomRow.stateText, "100%")
        XCTAssertFalse(offers("Reset to 100%", in: panel.zoomRow), "nothing to reset at 100%")

        choose("Zoom In", in: panel.zoomRow)
        try await wait("zoomed in") { tab.pageZoom == 1.1 }
        XCTAssertEqual(panel.zoomRow.stateText, "110%")
        XCTAssertEqual(browser.store.pageZoom(forSite: site, in: window.profileID), 1.1)
    }

    // MARK: Allow Ads

    func testAllowAdsAndTheAddressFieldsMenuItemStayInStep() async throws {
        await browser.contentBlocking.prepare().value
        let tab = try await openTab("/page/one", title: "Page one")
        let menuItem = try XCTUnwrap(field.restingMenu.item(withTitle: "Allow Ads on This Site"))
        func menuState() -> NSControl.StateValue {
            _ = window.validateMenuItem(menuItem)
            return menuItem.state
        }

        var panel = try openPanel()
        XCTAssertEqual(panel.adsRow.stateText, "Off")
        XCTAssertFalse(panel.adsRow.isLit)
        XCTAssertTrue(panel.adsRow.isEnabled)
        var commits = tab.committedNavigationCount
        choose("On", in: panel.adsRow)
        XCTAssertEqual(panel.adsRow.stateText, "On")
        XCTAssertTrue(panel.adsRow.isLit, "an allowed setting is drawn lit, as Arc draws it")
        XCTAssertTrue(browser.store.adsAllowed(onSite: site, in: window.profileID))
        XCTAssertEqual(menuState(), .on, "the menu item follows the switch")
        try await wait("the reload") { !tab.isLoading && tab.committedNavigationCount > commits }

        // The menu item turns it off again, and the panel shows that.
        panel.close()
        commits = tab.committedNavigationCount
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(menuItem.action), to: window, from: menuItem))
        XCTAssertEqual(menuState(), .off)
        try await wait("the reload") { !tab.isLoading && tab.committedNavigationCount > commits }
        panel = try openPanel()
        XCTAssertEqual(panel.adsRow.stateText, "Off", "the row follows the menu item")

        // With blocking off for every profile there is nothing to allow, in either place.
        browser.setBlocksAdsAndTrackers(false)
        panel.refresh()
        XCTAssertFalse(panel.adsRow.isEnabled)
        XCTAssertFalse(window.validateMenuItem(menuItem))
    }

    // MARK: Camera and microphone

    func testARememberedBlockRefusesAndAnAllowGrantsWithoutAPrompt() async throws {
        let (tab, webView, frame) = try await pageWithFrame("/page/camera", title: "Page camera")
        let panel = try openPanel()
        XCTAssertEqual(panel.cameraRow.choiceTitles, ["Ask", "Allow", "Block"])
        XCTAssertEqual(panel.cameraRow.stateText, "Ask", "Ask is the default")
        XCTAssertEqual(panel.cameraRow.choicesMenu().items.filter { $0.state == .on }.map(\.title), ["Ask"],
                       "the menu ticks the current choice")
        XCTAssertEqual(panel.microphoneRow.stateText, "Ask")

        choose("Block", in: panel.cameraRow)
        XCTAssertEqual(browser.store.sitePermission(.camera, onSite: site, in: window.profileID), .block)
        let blocked = try await unpromptedDecision(.camera, tab, webView, frame)
        XCTAssertEqual(blocked, .deny, "Block never prompts")
        let both = try await unpromptedDecision(.cameraAndMicrophone, tab, webView, frame)
        XCTAssertEqual(both, .deny, "a blocked camera refuses a request that also asks for the microphone")

        choose("Allow", in: panel.cameraRow)
        let allowed = try await unpromptedDecision(.camera, tab, webView, frame)
        XCTAssertEqual(allowed, .grant, "Allow skips Loon's prompt")

        // The microphone still asks, and so does a request for both while the microphone asks.
        let microphone = request(.microphone, tab, webView, frame)
        try await wait("microphone prompt") { !tab.prompts.isEmpty }
        window.content.promptBar.secondaryButton.performClick(nil)
        let refused = await microphone.value
        XCTAssertEqual(refused, .deny)
        XCTAssertEqual(browser.store.sitePermission(.microphone, onSite: site, in: window.profileID), .ask,
                       "an answer without Remember for This Site is not kept")
        let again = try await unpromptedDecision(.microphone, tab, webView, frame)
        XCTAssertEqual(again, .deny, "this session's refusal still answers")

        // Choosing Allow in the panel replaces that refusal.
        choose("Allow", in: panel.microphoneRow)
        let afterChoice = try await unpromptedDecision(.cameraAndMicrophone, tab, webView, frame)
        XCTAssertEqual(afterChoice, .grant)

        // Back to Ask, the site asks again.
        choose("Ask", in: panel.cameraRow)
        let asking = request(.camera, tab, webView, frame)
        try await wait("camera prompt") { !tab.prompts.isEmpty }
        XCTAssertFalse(window.content.promptBar.rememberCheckbox.isHidden)
        // Dark whatever this Mac's appearance, so pictures from any run compare; the window keeps it for the bar's.
        try await saveScreenshot("after-camera-prompt", appearance: .darkAqua)
        try saveViewScreenshot("after-camera-prompt-bar", view: window.content.promptBar)
        window.content.promptBar.secondaryButton.performClick(nil)
        _ = await asking.value
        XCTAssertEqual(browser.store.sitePermissions, [window.profileID: [site: [.microphone: .allow]]])
    }

    /// An Allow is for the site the person sees, never for another site's frame inside it; a Block covers those too.
    func testAnEmbeddedFrameOfAnotherSiteIsAskedUnderAllowAndRefusedUnderBlock() async throws {
        let tab = try await openTab("/page/blank", title: "Page blank")
        let webView = try XCTUnwrap(tab.webView)
        let catcher = FrameCatcher()
        webView.configuration.userContentController.add(catcher, name: "frame")
        defer { webView.configuration.userContentController.removeScriptMessageHandler(forName: "frame") }
        try typeAddress(server.url("/embed?\(server.port)").absoluteString)
        try await wait("inner frame") { !catcher.frames.isEmpty }
        let inner = try XCTUnwrap(catcher.frames.first)
        XCTAssertFalse(inner.isMainFrame)

        browser.setSitePermission(.allow, for: .camera, onSite: site, in: window.profileID)
        let asked = request(.camera, tab, webView, inner)
        try await wait("prompt") { !tab.prompts.isEmpty }
        XCTAssertTrue(window.content.promptBar.rememberCheckbox.isHidden,
                      "Remember for This Site is not offered for another site's frame")
        window.content.promptBar.primaryButton.performClick(nil)
        let decision = await asked.value
        XCTAssertEqual(decision, .grant, "the person allowed it this time")
        XCTAssertEqual(browser.store.sitePermissions, [window.profileID: [site: [.camera: .allow]]], "nothing more kept")

        browser.setSitePermission(.block, for: .camera, onSite: site, in: window.profileID)
        let refused = try await unpromptedDecision(.camera, tab, webView, inner)
        XCTAssertEqual(refused, .deny)
    }

    func testThePromptsRememberForThisSiteKeepsTheAnswer() async throws {
        let (tab, webView, frame) = try await pageWithFrame("/page/camera", title: "Page camera")
        let bar = window.content.promptBar

        let first = request(.cameraAndMicrophone, tab, webView, frame)
        try await wait("prompt") { !tab.prompts.isEmpty }
        XCTAssertFalse(bar.rememberCheckbox.isHidden)
        XCTAssertEqual(bar.rememberCheckbox.title, "Remember for This Site")
        XCTAssertEqual(bar.rememberCheckbox.state, .off, "nothing is kept unless the person asks")
        bar.rememberCheckbox.performClick(nil)
        bar.primaryButton.performClick(nil)
        let granted = await first.value
        XCTAssertEqual(granted, .grant)
        XCTAssertEqual(browser.store.sitePermissions, [window.profileID: [site: [.camera: .allow, .microphone: .allow]]])
        let panel = try openPanel()
        XCTAssertEqual(panel.cameraRow.stateText, "Allow")
        XCTAssertEqual(panel.microphoneRow.stateText, "Allow")
        let next = try await unpromptedDecision(.camera, tab, webView, frame)
        XCTAssertEqual(next, .grant, "the kept Allow answers")

        // Don't Allow with it ticked keeps a Block for what still asked; an earlier answer for the other stays.
        choose("Ask", in: panel.microphoneRow)
        let second = request(.cameraAndMicrophone, tab, webView, frame)
        try await wait("prompt") { !tab.prompts.isEmpty }
        XCTAssertEqual(bar.rememberCheckbox.state, .off, "each prompt starts unticked")
        bar.rememberCheckbox.performClick(nil)
        bar.secondaryButton.performClick(nil)
        let refused = await second.value
        XCTAssertEqual(refused, .deny)
        XCTAssertEqual(browser.store.sitePermissions, [window.profileID: [site: [.camera: .allow, .microphone: .block]]])
        panel.refresh()
        XCTAssertEqual(panel.microphoneRow.stateText, "Block")

        // A prompt the page dismisses by navigating keeps nothing, ticked or not.
        choose("Ask", in: panel.microphoneRow)
        let third = request(.microphone, tab, webView, frame)
        try await wait("prompt") { !tab.prompts.isEmpty }
        bar.rememberCheckbox.performClick(nil)
        try typeAddress(server.url("/page/elsewhere").absoluteString)
        let dismissed = await third.value
        XCTAssertEqual(dismissed, .deny)
        XCTAssertEqual(browser.store.sitePermissions, [window.profileID: [site: [.camera: .allow]]])
    }

    // MARK: Site data

    /// Clear removes the site's data in the window's profile: the same site in another profile, and another site in
    /// the same profile, keep theirs.
    func testClearRemovesOnlyTheSitesDataInTheWindowsProfile() async throws {
        func setCookie(_ name: String, on tab: BrowserTab) async throws {
            _ = try await js("document.cookie = '\(name)=1; max-age=3600; path=/'", in: tab)
        }
        func cookies(in profile: ProfileID) async -> [String] {
            let store = browser.requireContext(for: profile).profile.dataStore
            return await store.httpCookieStore.allCookies().map { "\($0.domain) \($0.name)" }.sorted()
        }

        let firstProfile = window.profileID
        let kept = try await openTab("/page/one", title: "Page one")
        try await setCookie("first", on: kept)
        try await waitAsync("first profile's cookie") { await cookies(in: firstProfile) == ["127.0.0.1 first"] }

        let profile = try XCTUnwrap(window.createProfile())
        profileIDs.insert(profile.rawValue)
        let elsewhere = try await openTab("/page/two", title: "Page two")
        XCTAssertEqual(elsewhere.context.profile.id, profile)
        try typeAddress("http://localhost:\(server.port)/page/other")
        try await waitForLoad(elsewhere, title: "Page other")
        try await setCookie("other", on: elsewhere)
        let tab = try await openTab("/page/three", title: "Page three")
        try await setCookie("second", on: tab)
        try await waitAsync("second profile's cookies") {
            await cookies(in: profile) == ["127.0.0.1 second", "localhost other"]
        }

        let panel = try openPanel()
        XCTAssertEqual(panel.dataRow.nameLabel.stringValue, "Site Data")
        try await wait("the site's data") { panel.dataRecords?.isEmpty == false }
        XCTAssertEqual(panel.dataRecords?.map(\.displayName), ["127.0.0.1"])
        XCTAssertTrue(panel.dataRow.stateText.hasPrefix("Cookies"), panel.dataRow.stateText)
        XCTAssertTrue(offers("Clear Cookies and Site Data", in: panel.dataRow))
        try await saveAfterPictures(of: panel)

        choose("Clear Cookies and Site Data", in: panel.dataRow)
        try await wait("cleared") { panel.dataRecords != nil && !self.offers("Clear Cookies and Site Data", in: panel.dataRow) }
        XCTAssertEqual(panel.dataRow.stateText, "None")
        let left = await cookies(in: profile)
        XCTAssertEqual(left, ["localhost other"], "another site keeps its cookies")
        let firstLeft = await cookies(in: firstProfile)
        XCTAssertEqual(firstLeft, ["127.0.0.1 first"], "another profile keeps its own")
    }

    /// The panel's pictures for the change's story, saved when LOON_TEST_ARTIFACTS is set.
    func saveAfterPictures(of panel: SitePanelController) async throws {
        guard artifactsDirectory() != nil else { return }
        browser.zoom(panel.tab, steps: 1)
        browser.setSitePermission(.allow, for: .camera, onSite: panel.site, in: window.profileID)
        panel.refresh()
        try savePanelPictures(panel, name: "after-site-panel")
        try await saveScreenshot("after-window-with-site-button")
        browser.zoom(panel.tab, steps: 0)
        browser.setSitePermission(.ask, for: .camera, onSite: panel.site, in: window.profileID)
        panel.refresh()
    }

    // MARK: Keyboard and VoiceOver

    func testEveryControlIsReachedByTabAndNamedForVoiceOver() async throws {
        await browser.contentBlocking.prepare().value
        _ = try await openTab("/page/one", title: "Page one")
        let nsWindow = try XCTUnwrap(window.window)
        func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) throws {
            nsWindow.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: nsWindow.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)))
        }

        // With Keyboard Navigation on (this Mac's setting, read, never changed), Shift-Tab from the address reaches
        // the site button and Space opens the panel; with it off, buttons take no keyboard, as elsewhere on the Mac.
        field.focus()
        XCTAssertTrue(field.isEditing)
        XCTAssertTrue(field.textField.previousKeyView === field.securityIcon, "the site button comes before the address")
        try press("\u{19}", keyCode: 48, modifiers: .shift)
        if NSApp.isFullKeyboardAccessEnabled {
            XCTAssertTrue(nsWindow.firstResponder === field.securityIcon,
                          "Shift-Tab from the address reaches the site button, not \(String(describing: nsWindow.firstResponder))")
            XCTAssertTrue(field.securityIcon.opensSitePanel)
            try press(" ", keyCode: 49)
            XCTAssertNotNil(window.sitePanel, "Space opens the panel")
            window.sitePanel?.close()
        } else {
            XCTAssertFalse(nsWindow.firstResponder === field.securityIcon)
        }

        field.abandonEditing()
        let panel = try openPanel()
        let tiles: [NSView] = [panel.shareTile, panel.captureTile, panel.markdownTile, panel.printTile]
        let rows: [NSView] = [panel.zoomRow, panel.adsRow, panel.cameraRow, panel.microphoneRow, panel.dataRow]
        let expected = tiles + [try XCTUnwrap(panel.extensionBar?.addButton)] + rows + [panel.moreButton]
        XCTAssertEqual(panel.keyViewLoop, expected, "every tile, then the settings rows, then the ... button")
        XCTAssertTrue(panel.moreButton.nextKeyView === panel.shareTile, "and comes back round")
        let host = "http://127.0.0.1:\(server.port)"
        XCTAssertEqual(panel.keyViewLoop.map { $0.accessibilityLabel() ?? "" }, [
            "Share", "Capture Page", "Copy Link as Markdown", "Print", "Extension settings",
            "Zoom for \(host)", "Allow ads on \(host)", "Camera for \(host)", "Microphone for \(host)",
            "Site data for 127.0.0.1", "More for \(host)",
        ])
        XCTAssertEqual(rows.map { $0.accessibilityRole() }, Array(repeating: .button, count: rows.count))
        XCTAssertEqual(rows.map { $0.accessibilityValue() as? String }, ["100%", "Off", "Ask", "Ask", panel.dataRow.stateText])
        XCTAssertEqual(panel.securityPill.accessibilityLabel(), "Local address on this Mac")

        // Tab walks the loop in the panel's window whatever Keyboard Navigation says, as in the Library.
        let panelWindow = try XCTUnwrap(panel.panel)
        func tab(_ modifiers: NSEvent.ModifierFlags = []) throws {
            let characters = modifiers.contains(.shift) ? "\u{19}" : "\t"
            panelWindow.sendEvent(try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panelWindow.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 48)))
        }
        XCTAssertTrue(panelWindow.makeFirstResponder(panel.shareTile))
        var reached: [NSView] = [panel.shareTile]
        for _ in 1..<expected.count {
            try tab()
            reached.append(try XCTUnwrap(panelWindow.firstResponder as? NSView))
        }
        XCTAssertEqual(reached, expected)
        try tab()
        XCTAssertTrue(panelWindow.firstResponder === panel.shareTile, "Tab comes back round")
        try tab(.shift)
        XCTAssertTrue(panelWindow.firstResponder === panel.moreButton, "Shift-Tab goes back")

        panel.cancelOperation(nil)
        XCTAssertNil(window.sitePanel, "Escape closes the panel")
        XCTAssertNil(panel.panel, "and its window")
    }

    // MARK: Page actions

    /// Arc's four page actions sit at the top of the panel, each with its tooltip and shortcut, and each does what
    /// its menu bar item does, closing the panel first.
    func testThePageActionTilesShareCopyAsMarkdownPrintAndCapture() async throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        browser.pasteboard = pasteboard
        var shared: [NSPreviewRepresentingActivityItem] = []
        browser.shareRecorder = { shared.append($0) }
        var printed: [String] = []
        browser.printPanelAnswer = { operation in
            printed.append(operation.jobTitle ?? "")
            operation.showsPrintPanel = false
            operation.showsProgressPanel = false
            operation.printInfo.jobDisposition = .save
            operation.printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL.rawValue] =
                self.dataDirectory.appending(path: "printed.pdf")
        }
        browser.captureDestinationOverride = { [dataDirectory] name in dataDirectory!.appending(path: name) }
        _ = try await openTab("/page/share", title: "Page share")

        var panel = try openPanel()
        XCTAssertEqual([panel.shareTile, panel.captureTile, panel.markdownTile, panel.printTile].map { $0.toolTip ?? "" },
                       ["Share", "Capture Page  ⇧⌘2", "Copy Link as Markdown  ⌥⇧⌘C", "Print  ⌘P"])
        XCTAssertTrue([panel.shareTile, panel.markdownTile, panel.printTile].allSatisfy(\.isEnabled))
        panel.shareTile.performClick(nil)
        XCTAssertNil(window.sitePanel, "the panel closes for the share picker")
        XCTAssertEqual(shared.first?.title, "Page share")
        XCTAssertEqual(shared.first?.item as? URL, server.url("/page/share"))

        panel = try openPanel()
        panel.markdownTile.performClick(nil)
        XCTAssertEqual(pasteboard.string(forType: .string), "[Page share](\(server.url("/page/share").absoluteString))")

        panel = try openPanel()
        panel.printTile.performClick(nil)
        try await wait("printed") { printed == ["Page share"] }

        panel = try openPanel()
        XCTAssertTrue(panel.captureTile.isEnabled)
        panel.captureTile.performClick(nil)
        try await wait("capture saved") { !self.browser.captures.isEmpty }
        XCTAssertNil(window.sitePanel)
    }

    /// The panel's pictures, light and dark, drawn at the screen's scale over Arc's dark sidebar color so they compare
    /// with Arc's own; saved when LOON_TEST_ARTIFACTS is set.
    func savePanelPictures(_ panel: SitePanelController, name: String) throws {
        guard let directory = artifactsDirectory() else { return }
        let panelWindow = try XCTUnwrap(panel.panel)
        for (look, appearance, backdrop) in [("light", NSAppearance.Name.aqua, NSColor(white: 0.9, alpha: 1)),
                                            ("dark", .darkAqua, NSColor(srgbRed: 0.08, green: 0.07, blue: 0.12, alpha: 1))] {
            panelWindow.appearance = NSAppearance(named: appearance)
            try SitePanelPicture.png(of: panel.view, backdrop: backdrop).write(to: directory.appending(path: "\(name)-\(look).png"))
        }
        panelWindow.appearance = nil
    }
}

/// The site controls drawn at twice their size over a backdrop, as Arc's screenshots are, for pictures.
@MainActor
enum SitePanelPicture {
    static func png(of view: NSView, backdrop: NSColor) throws -> Data {
        view.layoutSubtreeIfNeeded()
        // Drawn at 2x whatever the screen's scale, to compare pixel for pixel with Arc's 2x screenshots.
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * 2), pixelsHigh: Int(view.bounds.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(rep)
        let margin: CGFloat = 16
        let size = NSSize(width: view.bounds.width + 2 * margin, height: view.bounds.height + 2 * margin)
        let output = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        output.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: output)
        backdrop.setFill()
        NSRect(origin: .zero, size: size).fill()
        image.draw(in: NSRect(x: margin, y: margin, width: view.bounds.width, height: view.bounds.height))
        NSGraphicsContext.restoreGraphicsState()
        return try XCTUnwrap(output.representation(using: .png, properties: [:]))
    }
}

@MainActor
final class DecisionBox {
    var value: WKPermissionDecision?
}
