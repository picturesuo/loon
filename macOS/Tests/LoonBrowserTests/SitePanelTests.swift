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
    var rulesFolder: URL!
    var rulesFile: URL!

    /// The blocker's test list in the form the app ships its list, so Allow Ads can be changed (it is unavailable
    /// without one).
    override var contentRules: URL? { rulesFile }

    override func setUp() async throws {
        rulesFolder = FileManager.default.temporaryDirectory.appending(path: "loon-rules-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: rulesFolder, withIntermediateDirectories: true)
        rulesFile = try ContentBlockingTests.writeRules(ContentBlockingTests.rule, in: rulesFolder)
        try await super.setUp()
    }

    override func tearDown() async throws {
        try await super.tearDown()
        try? FileManager.default.removeItem(at: rulesFolder)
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

    /// A page just shown holds what it loaded in its own process, which is not data the site keeps: the row says
    /// None and offers no Clear, and once Clear has removed the site's cookies and storage it says None again,
    /// with the page still open.
    func testAPageJustShownKeepsNoDataAndClearLeavesNone() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        let panel = try openPanel()
        try await wait("the site's data") { panel.dataRecords != nil }
        XCTAssertEqual(panel.dataRow.stateText, "None")
        XCTAssertFalse(offers("Clear Cookies and Site Data", in: panel.dataRow))

        try await js("document.cookie = 'kept=1; max-age=3600; path=/'; localStorage.setItem('kept', '1')", in: tab)
        func readState() async throws -> String {
            panel.readData()
            try await wait("read") { panel.dataRecords != nil }
            return panel.dataRow.stateText
        }
        try await waitAsync("the cookie and storage are read") { (try? await readState()) == "Cookies and local storage" }
        XCTAssertEqual(panel.dataRow.toolTip, "Cookies and local storage")
        try savePanelPictures(panel, name: "after-site-data-kept")

        choose("Clear Cookies and Site Data", in: panel.dataRow)
        try await wait("cleared") { panel.dataRecords != nil }
        XCTAssertEqual(panel.dataRow.stateText, "None", "the open page's own cache is not counted")
        XCTAssertFalse(offers("Clear Cookies and Site Data", in: panel.dataRow))
        try savePanelPictures(panel, name: "after-site-data-cleared")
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
        let rows: [NSView] = [panel.zoomRow, panel.adsRow, panel.boostRow, panel.cameraRow, panel.microphoneRow, panel.dataRow]
        let expected = tiles + [try XCTUnwrap(panel.extensionBar?.addButton)] + rows
        XCTAssertEqual(panel.keyViewLoop, expected, "every tile, then the settings rows")
        XCTAssertTrue(panel.dataRow.nextKeyView === panel.shareTile, "and comes back round")
        let host = "http://127.0.0.1:\(server.port)"
        XCTAssertEqual(panel.keyViewLoop.map { $0.accessibilityLabel() ?? "" }, [
            "Share", "Capture Page", "Copy Link as Markdown", "Print", "Extension settings",
            "Zoom for \(host)", "Allow ads on \(host)", "Boosts for \(host)", "Camera for \(host)", "Microphone for \(host)",
            "Site data for 127.0.0.1",
        ])
        XCTAssertEqual(rows.map { $0.accessibilityRole() }, Array(repeating: .button, count: rows.count))
        XCTAssertEqual(rows.map { $0.accessibilityValue() as? String }, ["100%", "Off", "New Boost", "Ask", "Ask", panel.dataRow.stateText])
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
        XCTAssertTrue(panelWindow.firstResponder === panel.dataRow, "Shift-Tab goes back")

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
        browser.captureFolderOverride = dataDirectory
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

extension SitePanelTests {
    /// The Boost plan calls for live no-code looks and reversible click-to-hide from all three entry points. The
    /// editor is a compact panel floating over the page, as asked for Boosts made "with better aesthetics" like Arc's:
    /// a tint picker, a grid of font samples, Size and Case, Zap, and "an obvious reset button" that puts the page
    /// back to normal.
    func testBoostZapAndLooks() async throws {
        let tab = try await openTab("/field-notes", title: "Atlas field notes")
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let pageWidth = window.focusedPane.webContainer.frame.width
        let panel = try openPanel()
        choose("Zap", in: panel.boostRow)
        let editor = try XCTUnwrap(window.focusedPane.boostEditor)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        XCTAssertEqual(window.focusedPane.webContainer.frame.width, pageWidth, "the panel floats over the page")
        XCTAssertTrue(editor.view.frame.intersects(window.focusedPane.webContainer.frame))
        let zap = try XCTUnwrap(editor.zap)
        window.window?.contentView?.layoutSubtreeIfNeeded()
        func pointer(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: zap.convert(NSPoint(x: 50, y: 50), to: nil),
                                            modifierFlags: [], timestamp: 0, windowNumber: zap.window!.windowNumber,
                                            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        zap.mouseMoved(with: try pointer(.mouseMoved))
        try await wait("highlight logo") { zap.highlight == NSRect(x: 16, y: 16, width: 96, height: 96) }
        try await saveScreenshot("zap-highlight", appearance: .aqua)
        zap.mouseDown(with: try pointer(.leftMouseDown))
        try await wait("save a named selector") { editor.boost?.selectors == ["#logo"] }
        zap.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                        windowNumber: zap.window!.windowNumber, context: nil, characters: "\u{1b}",
                                                        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)))
        XCTAssertNil(editor.zap)
        func expect(_ expression: String) async throws {
            try await waitAsync(expression, timeout: 3) {
                (try? await self.js("return " + expression, in: tab)) as? Bool == true
            }
        }
        _ = try await js("document.querySelector('header').prepend(document.createElement('div'))", in: tab)
        try await expect("getComputedStyle(document.querySelector('#logo')).display === 'none'")
        try XCTUnwrap(editor.fontTiles.first { $0.family == "Georgia" }).performClick(nil)
        try await expect("getComputedStyle(document.querySelector('p')).fontFamily.includes('Georgia')")
        XCTAssertTrue(editor.sizeTile.choose("20 px"))
        try await expect("getComputedStyle(document.querySelector('p')).fontSize === '20px'")
        XCTAssertTrue(editor.caseTile.choose("Uppercase"))
        try await expect("getComputedStyle(document.querySelector('p')).textTransform === 'uppercase'")
        XCTAssertEqual([editor.sizeTile.value, editor.caseTile.value], ["20 px", "AA"])
        let tint = "getComputedStyle(document.documentElement, '::after').backgroundColor"
        try XCTUnwrap(editor.swatches.first { $0.toolTip == "Amber" }).performClick(nil)
        try await expect(tint + ".startsWith('rgba(255, 173, 51,')")
        // The pad's bottom-left corner is red at full strength.
        editor.colorPad.pick(at: NSPoint(x: 0, y: editor.colorPad.bounds.maxY))
        XCTAssertEqual(editor.boost?.look.tint, "#ff0000")
        try await expect(tint + ".startsWith('rgba(255, 0, 0,')")
        try await saveScreenshot("zap-hidden", appearance: .aqua)
        try await saveScreenshot("boost-panel-dark", appearance: .darkAqua)

        // Reset takes every change off the page at once and turns into Undo, which brings them back.
        editor.resetButton.performClick(nil)
        try await expect("getComputedStyle(document.querySelector('#logo')).display === 'flex'")
        try await expect("!getComputedStyle(document.querySelector('p')).fontFamily.includes('Georgia')")
        try await expect("getComputedStyle(document.querySelector('p')).fontSize === '15px'")
        try await expect("getComputedStyle(document.querySelector('p')).textTransform === 'none'")
        try await expect(tint + " === 'rgba(0, 0, 0, 0)'")
        XCTAssertEqual(editor.resetButton.label, "Undo")
        try await saveScreenshot("boost-reset", appearance: .aqua)
        editor.resetButton.performClick(nil)
        try await expect("getComputedStyle(document.querySelector('#logo')).display === 'none'")
        try await expect(tint + ".startsWith('rgba(255, 0, 0,')")
        XCTAssertEqual(editor.boost?.look.font, "Georgia")
        XCTAssertEqual(editor.resetButton.label, "Reset")
        let row = try XCTUnwrap(editor.hiddenParts.arrangedSubviews.first as? NSStackView)
        try XCTUnwrap(row.arrangedSubviews.last as? NSButton).performClick(nil)
        try await expect("getComputedStyle(document.querySelector('#logo')).display === 'flex'")
        editor.zapButton.performClick(nil)
        XCTAssertNotNil(editor.zap)
        editor.close()
        XCTAssertNil(editor.zap)
        window.showCommandBar(nil)
        let bar = try XCTUnwrap(window.commandBar)
        bar.setQuery("zap")
        try await saveScreenshot("zap-launcher", appearance: .aqua)
        bar.activateSelection()
        XCTAssertNotNil(window.focusedPane.boostEditor?.zap)
        XCTAssertEqual(window.focusedPane.boostEditor?.id, editor.id)
    }

    /// Per-site CSS changes the live document and follows the library into private windows.
    func testBoostsEditTheSameDocumentAndSwitchOffTogether() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        _ = try await js("window.originalDocument = true", in: tab)
        _ = try await js("""
            const frame = document.createElement('iframe');
            frame.src = '/page/related';
            frame.hidden = true;
            await new Promise(resolve => { frame.onload = resolve; document.body.append(frame); });
            """, in: tab)
        let panel = try openPanel()
        choose("New Boost", in: panel.boostRow)
        let editor = try XCTUnwrap(window.focusedPane.boostEditor)
        editor.name.stringValue = "Large text"
        editor.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
        XCTAssertFalse(editor.codeShown, "the CSS waits behind Code")
        editor.codeButton.performClick(nil)
        XCTAssertTrue(editor.codeShown)
        let rule = "body { font-size: 29px !important; }"
        editor.css.insertText(rule, replacementRange: NSRange(location: 0, length: 0))
        func expectSize(_ size: Int, in page: BrowserTab) async throws {
            try await waitAsync("Boost size \(size)", timeout: 3) {
                (try? await self.js("return getComputedStyle(document.body).fontSize", in: page)) as? String == "\(size)px"
            }
        }
        try await expectSize(29, in: tab)
        _ = try await js("document.adoptedStyleSheets = []", in: tab)
        editor.css.insertText("body { font-size: 30px !important; }", replacementRange: NSRange(location: 0, length: rule.utf16.count))
        try await expectSize(30, in: tab)
        let childSize = try await js("return frames[0].getComputedStyle(frames[0].document.body).fontSize", in: tab)
        XCTAssertEqual(childSize as? String, "30px")
        let same = try await js("return window.originalDocument", in: tab)
        XCTAssertEqual(same as? Bool, true)
        try await saveScreenshot("boost-editor", appearance: .aqua)
        editor.close()
        XCTAssertTrue(window.launcherCommands.contains(.newBoost))
        window.showCommandBar(nil)
        let bar = try XCTUnwrap(window.commandBar)
        bar.setQuery("new boost")
        XCTAssertEqual(bar.selectedEntry?.title, "New Boost")
        bar.activateSelection()
        let second = try XCTUnwrap(window.focusedPane.boostEditor)
        second.codeButton.performClick(nil)
        second.css.insertText("body { font-size: 33px !important; }", replacementRange: NSRange(location: 0, length: 0))
        try await expectSize(33, in: tab)
        second.close()
        try performMenu("File", "New Private Window")
        let other = try XCTUnwrap(browser.privateBrowsers.last?.windows.first)
        let page = try await openTab("/page/two", title: "Page two", in: other)
        try await expectSize(33, in: page)
        let settings = SettingsWindowController.show(for: browser, pane: .boosts)
        let pane = try XCTUnwrap(settings.boostsIfShown)
        try saveViewScreenshot("boost-list", view: try XCTUnwrap(settings.window?.contentView))
        let row = try XCTUnwrap(pane.yourRows.last)
        row.enabled.performClick(nil)
        try await expectSize(30, in: page)
        let controls = try openPanel()
        choose("Turn All Off", in: controls.boostRow)
        XCTAssertFalse(browser.state.boosts.contains(where: \.enabled))
        try await waitAsync("the sheets leave both documents") {
            let a = try? await self.js("return document.adoptedStyleSheets.length", in: tab)
            let b = try? await self.js("return document.adoptedStyleSheets.length", in: page)
            return a as? Int == 0 && b as? Int == 0
        }
        XCTAssertTrue(row.more.choose("Delete"))
        XCTAssertEqual(browser.state.boosts.map(\.name), ["Large text"])
    }

    /// A strict page sees its style at document start, not just after commit. Safe mode holds it back.
    func testBoostAtDocumentStartAndAfterSafeMode() async throws {
        let strict = try FixtureServer(routes: { _ in
            FixtureServer.Route(headers: [("Content-Type", "text/html"), ("Content-Security-Policy", "style-src 'self'")],
                                body: FixtureServer.page("Article", script: "window.initialSize = getComputedStyle(document.body).fontSize"))
        })
        defer { strict.stop() }
        let url = strict.url("/article")
        var boost = try XCTUnwrap(Boost(name: "Readable", url: url))
        boost.css = "body { font-size: 26px }"
        boost.scriptText = "document.title = 'Changed'"
        try browser.tryPerform([.addBoost(boost)])
        let tab = try await openTab("/page/one", title: "Page one")
        tab.load(url)
        try await waitForLoad(tab, title: "Article")
        let initial = try await js("return window.initialSize", in: tab)
        XCTAssertEqual(initial as? String, "26px")
        let other = try XCTUnwrap(URL(string: "http://localhost:\(strict.port)/article"))
        tab.load(other)
        try await waitForLoad(tab, title: "Article")
        let unrelated = try await js("return document.adoptedStyleSheets.length", in: tab)
        XCTAssertEqual(unrelated as? Int, 0)
        browser.launchRecovery = LaunchRecovery(directory: dataDirectory, shiftHeld: true)
        tab.load(url)
        try await waitForLoad(tab, title: "Article")
        let held = try await js("return document.adoptedStyleSheets.length", in: tab)
        XCTAssertEqual(held as? Int, 0)
        browser.continueNormally()
        try await waitAsync("Continue Normally restores CSS") {
            (try? await self.js("return getComputedStyle(document.body).fontSize", in: tab)) as? String == "26px"
        }
    }

    /// The library's choice follows WebKit pages outside the main window and in another profile.
    func testBoostInPeekWebAppLittleWindowAndAnotherProfile() async throws {
        let url = server.url("/page/article")
        var boost = try XCTUnwrap(Boost(name: "Large type", url: url))
        boost.css = "body { font-size: 31px !important }"
        let appID = NodeID()
        try browser.tryPerform([.addBoost(boost), .addWebApp(id: appID, url: url, title: "Article", at: Location(.kept(window.profileID)))])
        func check(_ tab: BrowserTab) async throws {
            try await waitForLoad(tab, title: "Page article")
            let size = try await js("return getComputedStyle(document.body).fontSize", in: tab)
            XCTAssertEqual(size as? String, "31px")
        }
        let source = try await openTab("/page/one", title: "Page one")
        window.openPeek(url, from: source)
        try await check(XCTUnwrap(window.linkPeek?.tab))
        window.linkPeek?.close(remembering: false)
        try await check(XCTUnwrap(browser.openAppWindow(appID)?.tab))
        let little = try XCTUnwrap(browser.openLittleWindow(url: url))
        try await check(XCTUnwrap(little.tab))
        XCTAssertTrue(little.addressField.boostButton.isHidden, "a little window has no Boosts button")
        let profile = try XCTUnwrap(window.createProfile())
        profileIDs.insert(profile.rawValue)
        try await check(openTab("/page/article", title: "Page article"))
    }

    /// Clicks the address field's Boosts button where it is drawn, as the pointer does.
    func clickBoostButton(file: StaticString = #filePath, line: UInt = #line) throws {
        window.window?.layoutIfNeeded()
        let button = field.boostButton
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let hit = field.hitTest(try XCTUnwrap(field.superview).convert(center, from: nil))
        XCTAssertTrue(hit === button, "the click lands on the Boosts button, not \(String(describing: hit))", file: file, line: line)
        button.performClick(nil)
    }

    /// Boosts must be easier to reach than through the launcher: one click beside the address opens the
    /// site's own Boost. The approved plan adds that a new one is saved only once it changes something.
    func testTheBoostsButtonOpensTheSitesBoostInOneClick() async throws {
        let tab = try await openTab("/field-notes", title: "Atlas field notes")
        let button = field.boostButton
        func editor() -> BoostEditor? { window.focusedPane.boostEditor }
        XCTAssertFalse(button.isHidden, "it shows without the pointer over the field")
        XCTAssertEqual(button.accessibilityLabel(), "Boost This Site")
        XCTAssertEqual(button.contentTintColor, field.glyphColor)

        // Opened and closed untouched, a new Boost leaves nothing, whichever way it was opened.
        for (way, open) in [("the button", { try self.clickBoostButton() }),
                            ("New Boost", { self.window.perform(.newBoost) }),
                            ("Zap", { self.window.perform(.zap) })] as [(String, () throws -> Void)] {
            try open()
            let draft = try XCTUnwrap(editor(), way)
            XCTAssertEqual(draft.name.stringValue, "New Boost")
            XCTAssertTrue(window.window?.makeFirstResponder(draft.name) == true)
            XCTAssertTrue(draft.sizeTile.choose("Site default"))
            if way == "the button" { try await saveScreenshot("boost-button-draft", appearance: .aqua) }
            try clickBoostButton()
            XCTAssertNil(editor(), "a second click closes the panel")
            XCTAssertEqual(browser.state.boosts, [], "\(way) saved nothing")
        }

        try clickBoostButton()
        XCTAssertTrue(try XCTUnwrap(editor()).sizeTile.choose("20 px"))
        let own = try XCTUnwrap(browser.state.boosts.first)
        XCTAssertEqual(browser.state.boosts.map(\.look.textSize), [20], "the first change saves the Boost, once")
        try await waitAsync("the Boost on the page") {
            (try? await self.js("return getComputedStyle(document.querySelector('p')).fontSize", in: tab)) as? String == "20px"
        }
        XCTAssertEqual(button.contentTintColor, field.litGlyphColor, "lit while a Boost is on")
        XCTAssertEqual(button.accessibilityLabel(), "Edit Boost New Boost")
        try await saveScreenshot("boost-button-lit", appearance: .aqua)
        try await saveScreenshot("boost-button-lit-dark", appearance: .darkAqua)
        try clickBoostButton()

        // Another site has a Boost of its own to make; back on the first one, the button opens the one made there.
        let other = try XCTUnwrap(URL(string: "http://localhost:\(server.port)/page/two"))
        tab.load(other)
        try await waitForLoad(tab, title: "Page two")
        XCTAssertEqual(button.contentTintColor, field.glyphColor)
        try clickBoostButton()
        XCTAssertNotEqual(try XCTUnwrap(editor()).id, own.id)
        try clickBoostButton()
        tab.load(server.url("/field-notes"))
        try await waitForLoad(tab, title: "Atlas field notes")
        try clickBoostButton()
        XCTAssertEqual(editor()?.id, own.id, "a second visit opens the same Boost")
        try clickBoostButton()

        // A ready-made Boost turned on later gives way to the person's own, until theirs is off.
        let preset = SharedBoost(name: "Readable", site: own.site, css: "p { color: teal }").boost(source: .preset)
        try browser.tryPerform([.addBoost(preset)])
        XCTAssertEqual(button.accessibilityLabel(), "Edit Boost New Boost")
        try browser.tryPerform([.switchBoost(own.id, enabled: false)])
        XCTAssertEqual(button.accessibilityLabel(), "Edit Boost Readable")
        try browser.tryPerform([.switchBoost(preset.id, enabled: false)])
        XCTAssertEqual(button.contentTintColor, field.glyphColor, "no Boost is on")
        try clickBoostButton()
        XCTAssertEqual(editor()?.id, own.id, "their own opens, off, rather than a new one")
    }

    /// The person asked three times for a Boost icon that is not a wand, and a single stick still read as one. The
    /// icon is a paint palette, Lucide's on its 24-unit grid: a round outline as wide as it is high with four wells
    /// of paint in it, and no handle. The address field, at 17 points, the site panel, the launcher and Settings' list
    /// all draw it.
    func testTheBoostIconIsAPaintPalette() async throws {
        _ = try await openTab("/field-notes", title: "Atlas field notes")
        let panel = try openPanel()
        try saveViewScreenshot("boost-icon-site-panel", view: panel.view)
        panel.close()
        try await saveScreenshot("boost-icon-address", appearance: .aqua)
        try await saveScreenshot("boost-icon-address-dark", appearance: .darkAqua)
        window.showCommandBar(nil)
        let bar = try XCTUnwrap(window.commandBar)
        bar.setQuery("new boost")
        XCTAssertEqual(bar.selectedEntry?.title, "New Boost")
        try await saveScreenshot("boost-icon-launcher", appearance: .aqua)
        XCTAssertEqual(field.boostButton.image?.size, NSSize(width: 17, height: 17))
        for (place, image) in [("the address field", field.boostButton.image), ("the site panel", panel.boostRow.iconView.image),
                               ("the launcher", Theme.symbol(LauncherCommand.newBoost.symbol, "New Boost")),
                               ("Settings", Theme.symbol(SettingsPane.boosts.symbol, SettingsPane.boosts.title))] {
            let pieces = try pieces(of: XCTUnwrap(image, place))
            XCTAssertEqual(pieces.count, 5, "the outline and its four wells: \(place)")
            guard let outline = pieces.first else { continue }
            XCTAssertEqual(outline.frame.width, 22, accuracy: 0.5, place)
            XCTAssertEqual(outline.frame.height, 22, accuracy: 0.5, place)
            let wells = pieces.dropFirst().map(\.frame).sorted { $0.midX < $1.midX }
            for (well, middle) in zip(wells, [(6.5, 12.5), (8.5, 7.5), (13.5, 6.5), (17.5, 10.5)]) {
                XCTAssertEqual(well.midX, middle.0, accuracy: 0.25, place)
                XCTAssertEqual(well.midY, middle.1, accuracy: 0.25, place)
                XCTAssertEqual(well.width, 3, accuracy: 0.5, place)
            }
        }
    }

    /// The separate pieces a glyph draws, most ink first: groups of touching inked pixels at 8 pixels a point, each with
    /// how many there are and the box around them on the glyph's 24-unit grid, y down.
    private func pieces(of image: NSImage) throws -> [(ink: Int, frame: CGRect)] {
        let wide = Int(image.size.width * 8), high = Int(image.size.height * 8)
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: wide, height: high))
        NSGraphicsContext.restoreGraphicsState()
        var inked = Set<Int>()
        for y in 0..<high {
            for x in 0..<wide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 { inked.insert(y * wide + x) }
        }
        let unit = Double(wide) / 24
        var pieces: [(ink: Int, frame: CGRect)] = []
        while let first = inked.popFirst() {
            var edge = [first], pixels = [first]
            while let pixel = edge.popLast() {
                for next in [pixel - 1, pixel + 1, pixel - wide, pixel + wide] where inked.remove(next) != nil {
                    edge.append(next)
                    pixels.append(next)
                }
            }
            let frame = pixels.reduce(CGRect.null) { $0.union(CGRect(x: $1 % wide, y: $1 / wide, width: 1, height: 1)) }
            pieces.append((pixels.count, frame.applying(CGAffineTransform(scaleX: 1 / unit, y: 1 / unit))))
        }
        return pieces.sorted { $0.ink > $1.ink }
    }

    /// The approved plan shows the Boosts button only where a Boost can apply; elsewhere the other buttons keep the
    /// field's end.
    func testNoBoostsButtonOnABlankPageOrInSafeMode() async throws {
        func siteControlsInset() -> CGFloat {
            window.window?.layoutIfNeeded()
            return field.bounds.maxX - field.siteControlsButton.frame.midX
        }
        field.abandonEditing()
        XCTAssertTrue(field.boostButton.isHidden, "a blank page has no site")
        let tab = try await openTab("/page/one", title: "Page one")
        XCTAssertFalse(field.boostButton.isHidden)
        XCTAssertEqual(siteControlsInset(), 46, accuracy: 0.5)
        browser.launchRecovery = LaunchRecovery(directory: dataDirectory, shiftHeld: true)
        tab.load(server.url("/page/two"))
        try await waitForLoad(tab, title: "Page two")
        XCTAssertTrue(field.boostButton.isHidden, "safe mode runs no Boosts")
        XCTAssertEqual(siteControlsInset(), 18, accuracy: 0.5)
        browser.continueNormally()
        XCTAssertFalse(field.boostButton.isHidden, "Continue Normally brings Boosts back")
    }
}
