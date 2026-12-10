// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// What every page engine gives Loon's shell, checked on the same fixture pages for each engine: WebKit here, and
/// Chromium in `ChromiumPageContractTests`. Intent: one interface over different engines ("same frontend
/// different backend"), with the page features the Chromium profiles plan lists.
class PageContractTests: ShellTestCase {
    class var engine: BrowserEngine { .webkit }

    override func setUp() async throws {
        try await super.setUp()
        guard Self.engine != .webkit else { return }
        ChromiumShutdown.registerOnce()
        // scripts/test.sh assembles the runtime the test process loads Chromium from.
        let runtime = try XCTUnwrap(ProcessInfo.processInfo.environment["LOON_CHROMIUM_RUNTIME"], "run through scripts/test.sh")
        ChromiumEngine.runtimeFolder = URL(filePath: runtime, directoryHint: .isDirectory)
        ChromiumEngine.usesFakeMediaDevices = true
        let id = try XCTUnwrap(window.createProfile(engine: Self.engine))
        profileIDs.insert(id.rawValue)
        XCTAssertEqual(browser.state.profiles[id]?.engine, Self.engine)
        window.newTab()
    }

    // MARK: Loading and history

    func testLoadingShowsTitleAndAddressAndMovesThroughHistory() async throws {
        let tab = try await open("/page/one", title: "Page one")
        XCTAssertEqual(tab.engine, Self.engine)
        XCTAssertEqual(tab.url, server.url("/page/one"))
        XCTAssertEqual(temporaryTitles.last, "Page one", "the sidebar row shows the page's title")
        XCTAssertFalse(tab.canGoBack)

        try typeAddress(server.url("/page/two").absoluteString)
        try await waitForLoad(tab, title: "Page two")
        XCTAssertTrue(tab.canGoBack)
        XCTAssertFalse(tab.canGoForward)
        // A kept tab sent home takes its home page's title from this list.
        XCTAssertEqual(tab.historyItems.map(\.url), [server.url("/page/one"), server.url("/page/two")])
        XCTAssertEqual(tab.historyItems.map(\.title), ["Page one", "Page two"])
        // History (⌘Y) lists both pages with their titles, newest first, in the tab's own profile.
        let profile = tab.context.profile.id
        try await wait("history records both pages") {
            (try? self.browser.store.historyVisits(in: profile).map(\.title)) == ["Page two", "Page one"]
        }

        tab.goBack()
        try await wait("back to page one") { !tab.isLoading && tab.title == "Page one" && tab.url == self.server.url("/page/one") }
        XCTAssertTrue(tab.canGoForward)
        tab.goForward()
        try await wait("forward to page two") { !tab.isLoading && tab.title == "Page two" && tab.url == self.server.url("/page/two") }

        let requests = server.count("/page/two")
        tab.reload()
        try await wait("the reload") { self.server.count("/page/two") > requests && !tab.isLoading }
        XCTAssertEqual(tab.title, "Page two")
    }

    func testStopEndsTheLoadWithoutAnError() async throws {
        let tab = try await open("/page/kept", title: "Page kept")
        let line = window.content.progressBar
        try typeAddress(server.url("/slow-page?stop").absoluteString)
        try await wait("the slow page to be held") { self.server.isHolding("slow-stop") && tab.isLoading }
        // Chromium commits once its network process hands the headers on, which can come after the server holds.
        if Self.engine == .chromium {
            try await wait("Chromium to commit the held page") { tab.url == self.server.url("/slow-page?stop") }
        }
        XCTAssertFalse(line.isHidden, "the progress line shows while the page loads")
        tab.stopLoading()
        try await wait("loading to stop") { !tab.isLoading }
        XCTAssertTrue(line.isHidden, "Stop hides the progress line")
        server.release("slow-stop")
        XCTAssertNil(tab.pageError, "a stop is not an error")
        // WebKit has not committed the held page, so the page before stays. Chromium commits a page when its
        // headers arrive, so the held page is already the one showing, stopped part way.
        if Self.engine == .webkit {
            XCTAssertEqual(tab.url, server.url("/page/kept"))
            XCTAssertEqual(tab.title, "Page kept")
        } else {
            XCTAssertEqual(tab.url, server.url("/slow-page?stop"))
        }
    }

    func testAFailedLoadShowsItsErrorAndBackLeavesIt() async throws {
        let tab = try await open("/page/before", title: "Page before")
        // Port 9 (discard) has nothing listening on this Mac, so the connection is refused at once.
        try typeAddress("http://127.0.0.1:9/nothing")
        try await wait("the error") { tab.pageError != nil && !tab.isLoading }
        XCTAssertTrue(tab.canGoBack, "back leaves the error")
        tab.goBack()
        try await wait("back to the page before") { tab.pageError == nil && !tab.isLoading && tab.title == "Page before" }
        XCTAssertEqual(tab.url, server.url("/page/before"))
    }

    func testACrashedPageShowsTheCrashViewAndReloadBringsItBack() async throws {
        let tab = try await open("/page/fragile", title: "Page fragile")
        try crash(tab)
        try await wait("the crash view") { tab.isCrashed }
        tab.reload()
        try await wait("the reloaded page") { !tab.isCrashed && !tab.isLoading && tab.title == "Page fragile" }
    }

    // MARK: Popups

    func testAClickedPopupOpensInATabAndWindowCloseClosesIt() async throws {
        let opener = try await open("/popup-opener", title: "Popup Opener")
        let blocked = try await pageScript("return window.__autoPopup", in: opener) as? String
        XCTAssertEqual(blocked, "null", "a popup the page opens by itself is refused")

        try await clickElement("open", in: opener)
        try await wait("the popup's tab") { self.popupTab() != nil }
        let popup = try XCTUnwrap(popupTab())
        try await waitForLoad(popup)
        XCTAssertTrue(popup.title.hasSuffix(" with opener"), "the popup keeps its opener: \(popup.title)")
        XCTAssertEqual(popup.engine, Self.engine)

        startScript("window.close()", in: popup)
        try await wait("window.close to close the popup") { popup.isClosed }
        XCTAssertFalse(opener.isClosed)
    }

    // MARK: Page requests

    func testDialogsAskInThePromptBarAndAnswerThePage() async throws {
        let tab = try await open("/page/dialogs", title: "Page dialogs")
        startScript("document.title = String(confirm('Delete everything?'))", in: tab)
        try await wait("the confirm prompt") { !tab.prompts.isEmpty }
        XCTAssertEqual(tab.prompts.first?.kind, .confirm)
        XCTAssertEqual(window.content.promptBar.siteLabel.stringValue, "http://127.0.0.1:\(server.port)")
        XCTAssertEqual(window.content.promptBar.bodyLabel.stringValue, "Delete everything?")
        window.content.promptBar.secondaryButton.performClick(nil)
        try await wait("the page to hear Cancel") { tab.prompts.isEmpty && tab.title == "false" }

        startScript("document.title = prompt('Name?', 'loon')", in: tab)
        try await wait("the text prompt") { !tab.prompts.isEmpty }
        XCTAssertEqual(window.content.promptBar.inputField.stringValue, "loon")
        window.content.promptBar.inputField.stringValue = "moon"
        window.content.promptBar.primaryButton.performClick(nil)
        try await wait("the page to hear the answer") { tab.prompts.isEmpty && tab.title == "moon" }
    }

    func testACameraRequestAsksInThePromptBarAndDontAllowRefusesIt() async throws {
        try XCTSkipIf(Self.engine == .webkit, "WebKit holds camera requests from hidden windows; PageRequestTests drives its prompt directly")
        let tab = try await open("/page/camera", title: "Page camera")
        startScript("""
            navigator.mediaDevices.getUserMedia({video: true})
              .then(() => { document.title = 'granted' }, error => { document.title = 'refused ' + error.name });
            """, in: tab)
        try await wait("the camera prompt") { !tab.prompts.isEmpty || tab.title.hasPrefix("refused") }
        XCTAssertEqual(tab.prompts.first?.kind, .permission(.camera), "the page heard: \(tab.title)")
        XCTAssertEqual(window.content.promptBar.messageLabel.stringValue, "wants to use your camera")
        window.content.promptBar.secondaryButton.performClick(nil)
        try await wait("the page to be refused") { tab.title == "refused NotAllowedError" }
    }

    func testTheFileChooserAsksTheShellAndGivesThePageItsChoice() async throws {
        let file = dataDirectory.appending(path: "notes.txt")
        try Data("field notes\n".utf8).write(to: file)
        var asked: [OpenPanelOptions] = []
        var answer: [URL]? = [file]
        window.openPanelOverride = { options in
            asked.append(options)
            return answer
        }
        let tab = try await open("/file-chooser", title: "File Chooser")
        try await clickElement("pick", in: tab)
        try await wait("the page to get the file") { tab.title == "Picked notes.txt" }
        XCTAssertEqual(asked, [OpenPanelOptions()])

        answer = nil
        try await clickElement("pick", in: tab)
        try await wait("the page to hear the cancel") { tab.title == "Pick cancelled" }
        XCTAssertEqual(asked.count, 2)
    }

    func testADownloadIsSavedAndQuarantined() async throws {
        let tab = try await open("/download-link", title: "Download Link")
        try await clickElement("dl", in: tab)
        let downloads = window.context.downloads
        try await wait("the download to finish") { downloads.items.first?.state == .finished }
        let destination = try XCTUnwrap(downloads.items.first?.destination)
        XCTAssertEqual(destination.lastPathComponent, "_.._.hidden report.txt", "the suggested name is made safe")
        XCTAssertEqual(destination.deletingLastPathComponent().standardizedFileURL.path(),
                       downloadsDirectory.standardizedFileURL.path())
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "Loon fixture download\n")
        let call = try XCTUnwrap(quarantineCalls.first { $0.file == destination }, "the finished file is quarantined")
        XCTAssertEqual(call.text(kLSQuarantineDataURLKey), server.url("/download").absoluteString)
        XCTAssertEqual(tab.url, server.url("/download-link"), "the page stays put")
        XCTAssertNil(tab.pageError)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: downloadsDirectory.path(percentEncoded: false))
            .filter { $0.hasSuffix(".loondownload") }
        XCTAssertEqual(leftovers, [], "no partial file remains")
    }

    /// A page a script opened starts a download and closes itself: its scripts stop, and the download still
    /// finishes and is quarantined after it.
    func testADownloadWhosePageClosedItselfStillFinishes() async throws {
        let tab = try await open("/self-closing-download-link", title: "Self Closing Download Link")
        try await clickElement("open", in: tab)
        try await wait("the page to open") { self.server.requests.contains { $0.path == "/self-closing-download" } }
        try await wait("the file to start") { self.server.sentFirstBytes("self-held.txt") }
        let downloads = window.context.downloads
        try await wait("the download to be listed") { !downloads.items.isEmpty }
        try await wait("the page to close itself") {
            !self.browser.liveTabs.values.contains { !$0.isClosed && $0.url?.path() == "/self-closing-download" }
        }
        XCTAssertEqual(downloads.items.first?.state, .inProgress)
        let asked = { self.server.requests.filter { $0.path == "/still-running" }.count }
        let askedAtClose = asked()
        // Long enough for a hidden page, whose timers Chromium slows to one a second, to ask again.
        try await Task.sleep(for: .seconds(3))
        XCTAssertLessThanOrEqual(asked(), askedAtClose + 1, "the closed page's scripts stopped")
        XCTAssertTrue(server.release("self-held.txt"), "the download is still connected")
        try await wait("the download to finish") { downloads.items.first?.state == .finished }
        let destination = try XCTUnwrap(downloads.items.first?.destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data(repeating: 0x41, count: 4_096), "the whole file arrived")
        XCTAssertNotNil(quarantineCalls.first { $0.file == destination }, "the finished file is quarantined")
    }

    /// A link that opens its download in a new tab: the tab closes once the file starts, and the download still
    /// finishes and is quarantined after it.
    func testADownloadWhoseTabClosedStillFinishes() async throws {
        let tab = try await open("/held-download-link", title: "Held Download Link")
        try await clickElement("dl", in: tab)
        try await wait("the file to start") { self.server.sentFirstBytes("held.txt") }
        let downloads = window.context.downloads
        try await wait("the download to be listed") { !downloads.items.isEmpty }
        XCTAssertEqual(downloads.items.first?.state, .inProgress)
        try await wait("the download's own tab to close") {
            !self.browser.liveTabs.values.contains { $0 !== tab && !$0.isClosed && $0.url?.path() == "/file" }
        }
        XCTAssertTrue(server.release("held.txt"))
        try await wait("the download to finish") { downloads.items.first?.state == .finished }
        let destination = try XCTUnwrap(downloads.items.first?.destination)
        XCTAssertEqual(try Data(contentsOf: destination), Data(repeating: 0x41, count: 4_096), "the whole file arrived")
        XCTAssertNotNil(quarantineCalls.first { $0.file == destination }, "the finished file is quarantined")
    }

    // MARK: Find, zoom, pictures and scripts

    func testFindFindsWhatThePageHoldsAndNothingElse() async throws {
        let tab = try await open("/find", title: "Find a")
        let page = try XCTUnwrap(tab.pageView)
        let found = await find("needle", in: page)
        XCTAssertEqual(found, true)
        let again = await find("needle", in: page)
        XCTAssertEqual(again, true, "a repeated search moves on and still finds")
        let missing = await find("zeppelin", in: page)
        XCTAssertEqual(missing, false)
    }

    func testZoomScalesThePageAndActualSizeRestoresIt() async throws {
        let tab = try await open("/page/zoom", title: "Page zoom")
        let measured = try await pageScript("return innerWidth", in: tab)
        let width = try XCTUnwrap(measured as? Double)
        window.zoomInPage(nil)
        XCTAssertEqual(tab.pageZoom ?? 0, 1.1, accuracy: 0.001)
        try await waitAsync("the page to lay out narrower") {
            ((try? await self.pageScript("return innerWidth", in: tab)) as? Double).map { $0 < width * 0.95 } ?? false
        }
        window.actualSizePage(nil)
        XCTAssertEqual(tab.pageZoom ?? 0, 1, accuracy: 0.001)
        try await waitAsync("the page to lay out at its width again") {
            ((try? await self.pageScript("return innerWidth", in: tab)) as? Double) == width
        }
    }

    func testAPictureShowsThePage() async throws {
        // Chromium draws a page only when the display asks for frames, which a sleeping display does not.
        if Self.engine == .chromium, CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            throw XCTSkip("the display is asleep, so Chromium draws no frame to picture")
        }
        let tab = try await open("/swatch?d03020", title: "Swatch d03020")
        let picture = try await XCTUnwrap(tab.pageView).pagePicture(afterScreenUpdates: true)
        XCTAssertGreaterThan(picture.size.width, 100)
        let image = try XCTUnwrap(picture.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let bitmap = NSBitmapImageRep(cgImage: image)
        // The picture may be in the display's color space rather than sRGB, so its red is checked loosely.
        let color = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(color.redComponent, 0.7, "\(color)")
        XCTAssertLessThan(color.greenComponent, 0.4, "\(color)")
        XCTAssertLessThan(color.blueComponent, 0.35, "\(color)")
    }

    func testScriptsGetTheirArgumentsAndReturnJSONValues() async throws {
        let tab = try await open("/journal-article", title: "Tide tables for March - Atlas Journal")
        let page = try XCTUnwrap(tab.pageView)
        let answer = try await page.runScript("""
            await new Promise(done => setTimeout(done, 10));
            return {sum: first + second, words: words.join(' '), nothing: null};
            """, arguments: ["first": 2, "second": 3, "words": ["ice", "shelf"]]) as? [String: Any]
        XCTAssertEqual(answer?["sum"] as? Int, 5)
        XCTAssertEqual(answer?["words"] as? String, "ice shelf")
        XCTAssertTrue(answer?["nothing"] is NSNull)
        let nothing = try await page.runScript("return undefined", arguments: [:])
        XCTAssertNil(nothing)
        do {
            _ = try await page.runScript("throw new Error('no')", arguments: [:])
            XCTFail("a script that throws throws")
        } catch {}
        let siteName = await DisplayNames.readSiteName(in: page)
        XCTAssertEqual(siteName, "Atlas Journal", "the site name reader runs through the same seam")
    }

    /// A script still waiting when its page navigates away ends, so a caller such as the site icon reader is
    /// never left waiting for a document that is gone.
    func testAScriptWaitingWhenItsPageNavigatesAwayEnds() async throws {
        let tab = try await open("/page/waiting", title: "Page waiting")
        let page = try XCTUnwrap(tab.pageView)
        @MainActor final class Ended { var value = false }
        let ended = Ended()
        Task { @MainActor in
            _ = try? await page.runScript("document.title = 'Script waiting'; await new Promise(() => {});", arguments: [:])
            ended.value = true
        }
        try await wait("the script to start") { tab.title == "Script waiting" }
        XCTAssertFalse(ended.value)
        try typeAddress(server.url("/page/after").absoluteString)
        try await waitForLoad(tab, title: "Page after")
        try await wait("the waiting script to end", timeout: 10) { ended.value }
    }

    // MARK: Sleep

    func testASleptPageReleasesItsViewAndComesBackWhenSelected() async throws {
        let tab = try await open("/page/sleepy", title: "Page sleepy")
        let id = tab.nodeID
        _ = try await openTab("/page/front", title: "Page front")
        weak let view = tab.pageView
        browser.sleep(id)
        XCTAssertNil(browser.liveTabs[id])
        try await wait("the slept page's view to be freed", timeout: 10) { view == nil }

        window.select(node: id)
        let woken = try XCTUnwrap(browser.liveTabs[id])
        try await waitForLoad(woken, title: "Page sleepy")
        XCTAssertEqual(woken.url, server.url("/page/sleepy"))
        XCTAssertEqual(woken.engine, Self.engine)
    }

    func testTextGivenToThePageIsHeardByTheShell() async throws {
        let tab = try await open("/form", title: "Form")
        XCTAssertFalse(tab.hasTextInputSinceCommit)
        startScript("""
            const field = document.getElementById('field');
            field.focus();
            document.execCommand('insertText', false, 'draft');
            """, in: tab)
        // PageSleep keeps a page whose tab heard text (PageSleepTests owns that rule).
        try await wait("the shell to hear the text") { tab.hasTextInputSinceCommit }
    }

    // MARK: Keyboard

    /// Leaving the address field hands the keyboard back to the page, in the browser window and in a little
    /// window, so what the person types next reaches the page (review of the Chromium profiles change: a Chromium
    /// page never got it). Escape is used because a load lets Chromium take the keyboard by itself.
    func testLeavingTheAddressFieldGivesThePageTheKeyboard() async throws {
        let tab = try await open("/page/one", title: "Page one")
        try await expectTyping("abc", reaches: tab, afterLeaving: window.sidebar.addressField)

        let little = try XCTUnwrap(browser.openLittleWindow(url: server.url("/page/two")))
        defer { little.close() }
        let littleTab = try XCTUnwrap(little.tab)
        XCTAssertEqual(littleTab.engine, Self.engine)
        try await waitForLoad(littleTab, title: "Page two")
        try await expectTyping("xyz", reaches: littleTab, afterLeaving: little.addressField)
    }

    /// What the person types after entering an address reaches the new page, though Chromium swaps in a new view for
    /// it (review of the Chromium profiles change).
    func testTypingAfterEnteringAnAddressReachesTheNewPage() async throws {
        let tab = try await open("/page/one", title: "Page one")
        try typeAddress(server.url("/page/two").absoluteString)
        try await waitForLoad(tab, title: "Page two")
        try await expectTyping("abc", reaches: tab, in: try XCTUnwrap(window.window))
    }

    // MARK: Helpers

    /// Leaves `field` with Escape, types `text` into its window as key events, and waits for the page to hear every
    /// key.
    func expectTyping(_ text: String, reaches tab: BrowserTab, afterLeaving field: AddressField,
                      file: StaticString = #filePath, line: UInt = #line) async throws {
        let nsWindow = try XCTUnwrap(field.window, file: file, line: line)
        XCTAssertTrue(nsWindow.makeFirstResponder(field.textField), file: file, line: line)
        let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView, file: file, line: line)
        editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await expectTyping(text, reaches: tab, in: nsWindow, file: file, line: line)
    }

    /// Types `text` into `nsWindow` as key events and waits for the page to hear every key.
    func expectTyping(_ text: String, reaches tab: BrowserTab, in nsWindow: NSWindow,
                      file: StaticString = #filePath, line: UInt = #line) async throws {
        try await pageScript("window.typed = ''; document.addEventListener('keydown', e => { window.typed += e.key }); return 1",
                             in: tab)
        for character in text {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = try XCTUnwrap(NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: nsWindow.windowNumber, context: nil, characters: String(character),
                    charactersIgnoringModifiers: String(character), isARepeat: false, keyCode: 0))
                nsWindow.sendEvent(event)
            }
        }
        try await waitAsync("the page to hear the typed keys", file: file, line: line) {
            (try? await self.pageScript("return window.typed", in: tab)) as? String == text
        }
    }

    /// Types `path`'s address into the selected tab and waits for `title`.
    func open(_ path: String, title: String) async throws -> BrowserTab {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url(path).absoluteString)
        try await waitForLoad(tab, title: title)
        return tab
    }

    func popupTab() -> BrowserTab? {
        browser.liveTabs.values.first { $0.url?.path() == "/popup-target" && !$0.isClosed }
    }

    /// Runs a script in the page's own world, where the page's globals are.
    @discardableResult
    func pageScript(_ body: String, in tab: BrowserTab) async throws -> Any? {
        if Self.engine == .webkit { return try await js(body, in: tab) }
        return try await XCTUnwrap(tab.pageView).runScript(body, arguments: [:])
    }

    /// Starts a script that waits on the person, such as a dialog, without waiting for its answer.
    func startScript(_ body: String, in tab: BrowserTab) {
        Task { _ = try? await self.pageScript(body, in: tab) }
    }

    /// A real click at the centre of the element with `id`, which pages treat as a user gesture.
    func clickElement(_ id: String, in tab: BrowserTab) async throws {
        if Self.engine == .webkit { return try await click(elementID: id, in: tab) }
        let rect = try await pageScript("""
            const r = document.getElementById('\(id)').getBoundingClientRect();
            return [r.left + r.width / 2, r.top + r.height / 2];
            """, in: tab)
        let center = try XCTUnwrap(rect as? [Double])
        let zoom = tab.pageZoom ?? 1
        try XCTUnwrap(tab.chromiumView?.browser).click(at: CGPoint(x: center[0] * zoom, y: center[1] * zoom))
    }

    /// Ends the page's content process, as a crash does.
    func crash(_ tab: BrowserTab) throws {
        if Self.engine == .webkit {
            let pid = try XCTUnwrap(tab.webView?.value(forKey: "_webProcessIdentifier") as? pid_t)
            XCTAssertEqual(kill(pid, SIGKILL), 0)
        } else {
            try XCTUnwrap(tab.chromiumView?.browser).loadURL("chrome://crash")
        }
    }

    func find(_ query: String, in page: any PageView) async -> Bool? {
        await withCheckedContinuation { continuation in
            page.findString(query, backwards: false, fromMatchStart: false) { continuation.resume(returning: $0) }
        }
    }

    func waitForLoad(_ tab: BrowserTab) async throws {
        try await wait("the popup to load") { !tab.isLoading && tab.committedNavigationCount > 0 }
    }
}

/// The same contract on Chromium, in a Chromium profile.
final class ChromiumPageContractTests: PageContractTests {
    override class var engine: BrowserEngine { .chromium }

    /// A Chromium profile's cookies and site data sit in its own folder, which goes when the profile is deleted
    /// (the Chromium profiles plan); a folder that is a link is never deleted through.
    func testDeletingAChromiumProfileRemovesItsOwnFolderOnly() async throws {
        _ = try await open("/page/stored", title: "Page stored")
        let id = window.profileID
        let folder = ChromiumEngine.cacheFolder(of: id)
        XCTAssertTrue(EaselStorage.isRealDirectory(folder), "the profile has its own folder")

        // A Chromium folder that is a link to somewhere else: deleting a profile deletes nothing there.
        let elsewhere = FileManager.default.temporaryDirectory.appending(path: "loon-linked-\(UUID().uuidString)")
        let linked = ProfileID()
        let kept = elsewhere.appending(path: linked.rawValue.uuidString).appending(path: "kept.txt")
        try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        try Data("kept".utf8).write(to: kept)
        let link = FileManager.default.temporaryDirectory.appending(path: "loon-link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        defer { try? FileManager.default.removeItem(at: link) }
        let root = ChromiumEngine.rootFolder
        ChromiumEngine.rootFolder = link
        defer { ChromiumEngine.rootFolder = root }
        try ChromiumEngine.removeCacheFolder(of: linked)
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path), "nothing is deleted through a linked folder")
        ChromiumEngine.rootFolder = root

        browser.confirmationHandler = { $0.kind == .deleteProfile }
        window.deleteProfile(id)
        XCTAssertNil(browser.state.profiles[id])
        try await wait("the profile's folder to go") { !FileManager.default.fileExists(atPath: folder.path) }
    }

    /// The ad and tracker blocker does not reach Chromium pages, so Allow Ads on This Site is unavailable there.
    func testAllowAdsOnThisSiteIsUnavailableOnAChromiumPage() async throws {
        let tab = try await open("/page/ads", title: "Page ads")
        let item = NSMenuItem(title: "Allow Ads on This Site", action: nil, keyEquivalent: "")
        XCTAssertFalse(browser.validateAllowAdsItem(item, for: tab))
        XCTAssertNil(browser.adSite(of: tab))
    }

    /// A tab dragged from a WebKit profile into a Chromium one reloads there on Chromium, as any move between
    /// profiles reloads in the profile it moves to.
    func testATabMovedFromAWebKitProfileReloadsOnChromium() async throws {
        let chromium = window.profileID
        let webKit = try XCTUnwrap(browser.state.orderedProfiles.first { $0.engine == .webkit })
        let other = browser.openWindow(space: webKit.lastSelectedSpaceID)
        XCTAssertEqual(other.profileID, webKit.id)
        other.newTab()
        let tab = try XCTUnwrap(other.selectedTab)
        try typeAddress(server.url("/page/moved").absoluteString, in: other)
        try await waitForLoad(tab, title: "Page moved")
        XCTAssertEqual(tab.engine, .webkit)

        browser.confirmationHandler = { $0.kind == .crossProfileMove }
        let drag = try dragPasteboard(for: [tab.nodeID], from: other)
        XCTAssertTrue(acceptDrop(drag, item: window.sidebar.item(.section(.temporary)), index: 0, in: window))
        XCTAssertEqual(browser.state.profileID(ofNode: tab.nodeID), chromium)
        XCTAssertTrue(tab.isClosed, "the WebKit page closed")
        let moved = try XCTUnwrap(window.selectedTab)
        XCTAssertEqual(moved.nodeID, tab.nodeID)
        XCTAssertEqual(moved.engine, .chromium)
        try await waitForLoad(moved, title: "Page moved")
        XCTAssertNil(moved.webView, "no WebKit view behind the moved tab")
    }
}

/// Stops Chromium when the test bundle finishes. Its helper processes otherwise outlive the test process, holding
/// its output open, so `swift test` never sees the run end.
private final class ChromiumShutdown: NSObject, XCTestObservation {
    @MainActor private static var registered = false

    @MainActor static func registerOnce() {
        guard !registered else { return }
        registered = true
        XCTestObservationCenter.shared.addTestObserver(ChromiumShutdown())
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        MainActor.assumeIsolated { ChromiumEngine.shutDown() }
    }
}
