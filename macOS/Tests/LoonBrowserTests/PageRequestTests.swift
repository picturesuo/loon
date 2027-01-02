// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit
import XCTest
@testable import LoonBrowser

/// Downloads, permission requests and JavaScript dialogs: everything a page can ask of the shell.
@MainActor
final class PageRequestTests: ShellTestCase {
    func testDownloadLandsSafelyNamedAndQuarantinedInChosenDirectory() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/download-link").absoluteString)
        try await waitForLoad(tab, title: "Download Link")
        try await click(elementID: "dl", in: tab)

        let downloads = window.context.downloads
        try await wait("download finished") { downloads.items.first?.state == .finished }
        let item = try XCTUnwrap(downloads.items.first)
        let destination = try XCTUnwrap(item.destination)
        // Server suggested "../../.hidden report.txt": no traversal, not hidden, inside the chosen dir.
        XCTAssertEqual(destination.lastPathComponent, "_.._.hidden report.txt")
        XCTAssertEqual(destination.deletingLastPathComponent().standardizedFileURL.path(),
                       downloadsDirectory.standardizedFileURL.path())
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "Loon fixture download\n")
        XCTAssertEqual(tab.url, server.url("/download-link"), "the page stays put")
        XCTAssertNil(tab.pageError, "a download is not a navigation error")

        // The file was handed to the quarantine writer under its final name with a Loon web-download
        // record naming its source (the recorder stands in for LaunchServices).
        let call = try XCTUnwrap(quarantineCalls.first { $0.file == destination }, "the finished file is quarantined")
        XCTAssertTrue(call.fileExisted, "quarantined under its final name")
        XCTAssertEqual(call.text(kLSQuarantineTypeKey), kLSQuarantineTypeWebDownload as String)
        XCTAssertEqual(call.text(kLSQuarantineAgentNameKey), "Loon")
        XCTAssertEqual(call.text(kLSQuarantineDataURLKey), server.url("/download").absoluteString)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: downloadsDirectory.path(percentEncoded: false))
            .filter { $0.hasSuffix(".loondownload") }
        XCTAssertEqual(leftovers, [], "no partial files remain")

        // The file's picture pops out over the tray button, and the downloads panel lists it.
        XCTAssertFalse(window.hoveringFiles.isEmpty, "the download's picture is out over the button")
        XCTAssertEqual(shelfRows(), ["_.._.hidden report.txt|Just now"])
        XCTAssertEqual(window.hoveringFiles, [], "opening the panel puts the picture away")
        XCTAssertFalse(window.sidebar.spaceBar.trayButton.hasUnseen, "opening the panel shows it")

        // A second download never overwrites the first.
        try await click(elementID: "dl", in: tab)
        try await wait("second download") { downloads.items.count == 2 && downloads.items[1].state == .finished }
        XCTAssertEqual(downloads.items[1].destination?.lastPathComponent, "_.._.hidden report (2).txt")
        XCTAssertEqual(quarantineCalls.map(\.file), downloads.items.compactMap(\.destination), "each file quarantined once")
        try await saveScreenshot("04-download")
    }

    /// WebKit holds camera and location requests from pages that are not in a visible window,
    /// so a hidden page can never obtain them. (It also means the WebKit-to-prompt hop cannot be
    /// driven hidden; the shell's decision logic is exercised directly below with live frames.)
    func testHiddenPagesNeverGetCameraOrLocation() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/media").absoluteString)
        try await waitForLoad(tab)
        try typeAddress(server.url("/geo").absoluteString)
        try await waitForLoad(tab)
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(["geo:pending", "geo:denied:1"].contains(tab.title), tab.title)

        let probe = server.url("/media")
        try typeAddress(probe.absoluteString)
        try await waitForLoad(tab)
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(tab.title == "media:pending" || tab.title.hasPrefix("media:denied"), tab.title)

        try typeAddress(server.url("/notify").absoluteString)
        try await wait("notification answer") { tab.title.hasPrefix("notify:") }
        XCTAssertNotEqual(tab.title, "notify:granted")
    }

    func testCameraRequestNamesOriginDenialIsDefaultAndRemembered() async throws {
        let (tab, webView, frame) = try await pageWithFrame("/page/camera", title: "Page camera")
        let first = Task { await tab.webView(webView, decideMediaCapturePermissionsFor: frame.securityOrigin,
                                             initiatedBy: frame, type: .camera) }
        try await wait("prompt") { !tab.prompts.isEmpty }
        XCTAssertEqual(tab.prompts.first?.kind, .permission(.camera))
        XCTAssertFalse(window.content.promptBar.isHidden)
        // The header names the site as SiteOrigin.displayName shows it; the request reads after it.
        let bar = window.content.promptBar
        XCTAssertEqual(bar.siteLabel.stringValue, "http://127.0.0.1:\(server.port)")
        XCTAssertTrue(bar.embeddedLabel.isHidden, "the page's own frame asked")
        XCTAssertEqual(bar.messageLabel.stringValue, "wants to use your camera")
        XCTAssertFalse(bar.requestGlyph.isHidden)
        XCTAssertNotNil(bar.iconView.image, "the site's letter stands in for an icon it has none saved for")
        // VoiceOver reads the site and the request together on the prompt itself.
        XCTAssertEqual(bar.accessibilityLabel(), "http://127.0.0.1:\(server.port) wants to use your camera.")
        XCTAssertEqual(window.content.promptBar.primaryButton.title, "Allow")
        XCTAssertEqual(window.content.promptBar.secondaryButton.title, "Don’t Allow")
        XCTAssertEqual(window.content.promptBar.secondaryButton.keyEquivalent, "\r", "Return refuses")
        try await saveScreenshot("03-permission-prompt")

        window.content.promptBar.secondaryButton.performClick(nil)
        let decision = await first.value
        XCTAssertEqual(decision, .deny)
        XCTAssertTrue(window.content.promptBar.isHidden)

        // Asking again from the same site is refused without bothering the person.
        let again = await tab.webView(webView, decideMediaCapturePermissionsFor: frame.securityOrigin,
                                      initiatedBy: frame, type: .camera)
        XCTAssertEqual(again, .deny)
        XCTAssertTrue(tab.prompts.isEmpty)

        // A different capability is a different question; Allow grants only that request.
        let mic = Task { await tab.webView(webView, decideMediaCapturePermissionsFor: frame.securityOrigin,
                                           initiatedBy: frame, type: .microphone) }
        try await wait("mic prompt") { !tab.prompts.isEmpty }
        XCTAssertEqual(window.content.promptBar.messageLabel.stringValue, "wants to use your microphone")
        window.content.promptBar.primaryButton.performClick(nil)
        let micDecision = await mic.value
        XCTAssertEqual(micDecision, .grant)
    }

    func testEmbeddedFrameRequestNamesBothOrigins() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        let catcher = FrameCatcher()
        try typeAddress(server.url("/page/blank").absoluteString)
        try await waitForLoad(tab, title: "Page blank")
        let webView = try XCTUnwrap(tab.webView)
        webView.configuration.userContentController.add(catcher, name: "frame")
        try typeAddress(server.url("/embed?\(server.port)").absoluteString)
        try await wait("inner frame") { !catcher.frames.isEmpty }
        let inner = try XCTUnwrap(catcher.frames.first)
        XCTAssertFalse(inner.isMainFrame)

        let request = Task { await tab.webView(webView, decideMediaCapturePermissionsFor: inner.securityOrigin,
                                               initiatedBy: inner, type: .cameraAndMicrophone) }
        try await wait("prompt") { !tab.prompts.isEmpty }
        // The header names the frame's site, and the site of the page it is embedded in under it.
        let bar = window.content.promptBar
        XCTAssertEqual(bar.siteLabel.stringValue, "http://localhost:\(server.port)")
        XCTAssertFalse(bar.embeddedLabel.isHidden)
        XCTAssertEqual(bar.embeddedLabel.stringValue, "embedded in http://127.0.0.1:\(server.port)")
        XCTAssertEqual(bar.messageLabel.stringValue, "wants to use your camera and microphone")
        XCTAssertEqual(bar.accessibilityLabel(),
                       "http://localhost:\(server.port) (embedded in http://127.0.0.1:\(server.port)) wants to use your camera and microphone.")
        window.content.promptBar.secondaryButton.performClick(nil)
        let decision = await request.value
        XCTAssertEqual(decision, .deny)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "frame")
    }

    /// Refusing is the default for every kind of capture request: Return, pressed
    /// with the keyboard in the prompt, answers Don't Allow, which shows the return glyph; Allow has no key.
    func testReturnRefusesEveryKindOfPermissionRequest() async throws {
        let (tab, webView, frame) = try await pageWithFrame("/page/camera", title: "Page camera")
        let bar = window.content.promptBar
        let nsWindow = try XCTUnwrap(window.window)
        for type in [WKMediaCaptureType.camera, .microphone, .cameraAndMicrophone] {
            let request = Task { await tab.webView(webView, decideMediaCapturePermissionsFor: frame.securityOrigin,
                                                   initiatedBy: frame, type: type) }
            try await wait("prompt \(type.rawValue)") { !tab.prompts.isEmpty }
            XCTAssertEqual(bar.secondaryButton.title, "Don’t Allow")
            XCTAssertNotNil(bar.secondaryButton.image, "Don't Allow shows the key that chooses it")
            XCTAssertEqual(bar.secondaryButton.accessibilityTitle(), "Don’t Allow", "VoiceOver reads the answer, not the glyph")
            XCTAssertNil(bar.primaryButton.image)
            XCTAssertEqual(bar.primaryButton.keyEquivalent, "", "Allow has no key")

            bar.takeKeyboard()
            XCTAssertTrue(bar.hasKeyboard)
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                       timestamp: ProcessInfo.processInfo.systemUptime,
                                                       windowNumber: nsWindow.windowNumber, context: nil, characters: "\r",
                                                       charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            nsWindow.sendEvent(event)
            let decision = await request.value
            XCTAssertEqual(decision, .deny, "Return refused \(MediaPermission(type))")
            XCTAssertTrue(tab.prompts.isEmpty)
            XCTAssertTrue(bar.isHidden)
        }
    }

    func testRequestsFromAnotherTabsFrameAreRefusedWithoutPrompt() async throws {
        let (other, _, foreignFrame) = try await pageWithFrame("/page/other", title: "Page other")
        let tab = try await newTabWith("/page/target", title: "Page target")
        let webView = try XCTUnwrap(tab.webView)
        let decision = await tab.webView(webView, decideMediaCapturePermissionsFor: foreignFrame.securityOrigin,
                                         initiatedBy: foreignFrame, type: .camera)
        XCTAssertEqual(decision, .deny)
        XCTAssertTrue(tab.prompts.isEmpty)
        XCTAssertTrue(other.prompts.isEmpty)
    }

    func testPendingPermissionIsDeniedWhenThePageGoesAway() async throws {
        let (tab, webView, frame) = try await pageWithFrame("/page/camera", title: "Page camera")
        let request = Task { await tab.webView(webView, decideMediaCapturePermissionsFor: frame.securityOrigin,
                                               initiatedBy: frame, type: .camera) }
        try await wait("prompt") { !tab.prompts.isEmpty }
        let prompt = try XCTUnwrap(tab.prompts.first)
        try typeAddress(server.url("/page/elsewhere").absoluteString)
        try await waitForLoad(tab, title: "Page elsewhere")
        let decision = await request.value
        XCTAssertEqual(decision, .deny)
        XCTAssertTrue(prompt.isResolved)
        XCTAssertTrue(tab.prompts.isEmpty)
        XCTAssertTrue(window.content.promptBar.isHidden)
    }

    func testClosingTabWithPendingPermissionDenies() async throws {
        let (tab, webView, frame) = try await pageWithFrame("/page/camera", title: "Page camera")
        _ = try await newTabWith("/page/keep", title: "Page keep")
        window.select(tab)
        let request = Task { await tab.webView(webView, decideMediaCapturePermissionsFor: frame.securityOrigin,
                                               initiatedBy: frame, type: .camera) }
        try await wait("prompt") { !tab.prompts.isEmpty }
        window.close(tab)
        let decision = await request.value
        XCTAssertEqual(decision, .deny)
    }

    func testJavaScriptDialogsAreAttributedAndAnsweredInTab() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/dialogs").absoluteString)
        try await waitForLoad(tab, title: "Page dialogs")
        let webView = try XCTUnwrap(tab.webView)
        _ = try await newTabWith("/page/keep", title: "Page keep")
        window.select(tab)

        runWithoutWaiting("window.__c = confirm('Delete everything?')", in: webView)
        try await wait("confirm prompt") { !tab.prompts.isEmpty }
        XCTAssertEqual(tab.prompts.first?.kind, .confirm)
        XCTAssertEqual(window.content.promptBar.siteLabel.stringValue, "http://127.0.0.1:\(server.port)")
        XCTAssertEqual(window.content.promptBar.messageLabel.stringValue, "says")
        XCTAssertEqual(window.content.promptBar.bodyLabel.stringValue, "Delete everything?")
        window.content.promptBar.secondaryButton.performClick(nil)
        try await wait("confirm answered") { tab.prompts.isEmpty }
        let confirmed = try await js("return window.__c") as? Bool
        XCTAssertEqual(confirmed, false)

        runWithoutWaiting("window.__p = prompt('Name?', 'loon')", in: webView)
        try await wait("text prompt") { !tab.prompts.isEmpty }
        XCTAssertFalse(window.content.promptBar.inputField.isHidden)
        XCTAssertEqual(window.content.promptBar.inputField.stringValue, "loon")
        window.content.promptBar.inputField.stringValue = "moon"
        window.content.promptBar.primaryButton.performClick(nil)
        try await wait("prompt answered") { tab.prompts.isEmpty }
        let answer = try await js("return window.__p") as? String
        XCTAssertEqual(answer, "moon")

        // Closing a tab with a pending alert answers it and releases the page.
        runWithoutWaiting("alert('bye')", in: webView)
        try await wait("alert") { !tab.prompts.isEmpty }
        let alert = try XCTUnwrap(tab.prompts.first)
        window.close(tab)
        XCTAssertTrue(alert.isResolved)
    }

    // MARK: Helpers

    func newTabWith(_ path: String, title: String) async throws -> BrowserTab {
        window.newTab()
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url(path).absoluteString)
        try await waitForLoad(tab, title: title)
        return tab
    }

    /// Loads a page and captures its main frame's live `WKFrameInfo` through a test-only
    /// message handler (the shell itself registers none).
    func pageWithFrame(_ path: String, title: String) async throws -> (BrowserTab, WKWebView, WKFrameInfo) {
        let tab = try await newTabWith(path, title: title)
        let webView = try XCTUnwrap(tab.webView)
        let catcher = FrameCatcher()
        webView.configuration.userContentController.add(catcher, name: "frame")
        defer { webView.configuration.userContentController.removeScriptMessageHandler(forName: "frame") }
        try await js("window.webkit.messageHandlers.frame.postMessage('main')", in: tab)
        try await wait("frame info") { !catcher.frames.isEmpty }
        let frame = try XCTUnwrap(catcher.frames.first)
        XCTAssertTrue(frame.isMainFrame)
        return (tab, webView, frame)
    }

    /// Starts a script that blocks on a dialog; the test answers the dialog while it waits.
    func runWithoutWaiting(_ script: String, in webView: WKWebView) {
        Task { _ = try? await webView.callAsyncJavaScript(script, contentWorld: .page) }
    }
}

@MainActor
final class FrameCatcher: NSObject, @MainActor WKScriptMessageHandler {
    var frames: [WKFrameInfo] = []
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        frames.append(message.frameInfo)
    }
}
