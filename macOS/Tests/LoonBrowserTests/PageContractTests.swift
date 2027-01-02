// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonChromium
import LoonCore
import SQLite3
import Synchronization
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
        try await wait("the reload") {
            self.server.count("/page/two") > requests && !tab.isLoading && tab.title == "Page two"
        }
    }

    /// Back works from the moment a page takes the tab, on either engine: a person can leave a page that never finishes
    /// loading (bug fix: Back stayed grey on a Chromium page until its load ended).
    func testBackLeavesAPageThatIsStillLoading() async throws {
        let tab = try await open("/page/one", title: "Page one")
        let stalled = server.url("/stalled-page?back")
        try typeAddress(stalled.absoluteString)
        try await wait("the stalled page to take the tab") {
            self.server.isHolding("held-back") && tab.committedNavigationCount == 2 && tab.url == stalled
        }
        XCTAssertTrue(tab.isLoading)
        XCTAssertTrue(window.sidebar.backButton.isEnabled)
        XCTAssertFalse(window.sidebar.forwardButton.isEnabled)

        window.sidebar.backButton.performClick(nil)
        try await wait("back to page one") { !tab.isLoading && tab.title == "Page one" && tab.url == self.server.url("/page/one") }
        XCTAssertTrue(window.sidebar.forwardButton.isEnabled)
        server.release("held-back")
    }

    /// A ⌘-click on Back opens the page before in a new tab behind and leaves this one where it is, on either engine
    /// (Arc's Back gesture).
    func testCommandClickOnBackOpensThePageBeforeInANewTab() async throws {
        let tab = try await open("/page/one", title: "Page one")
        try typeAddress(server.url("/page/two").absoluteString)
        try await waitForLoad(tab, title: "Page two")
        let before = Set(temporaryNodes.map(\.id))
        try click(window.sidebar.backButton, modifiers: .command)
        try await wait("a new tab for page one") { self.temporaryNodes.contains { !before.contains($0.id) } }
        XCTAssertEqual(temporaryNodes.filter { !before.contains($0.id) }.map(\.url), [server.url("/page/one")])
        XCTAssertTrue(window.selectedTab === tab, "the new tab opens behind")
        XCTAssertEqual(tab.url, server.url("/page/two"), "this page stays where it was")
        XCTAssertFalse(tab.isLoading)
    }

    /// The launcher suggests a site whose address opens another one (gmail.com) with that page's icon, so the shell
    /// has to know which address was asked for first, whatever hops lie between, on either engine.
    func testARedirectedPageNamesTheAddressFirstAskedFor() async throws {
        let landed = server.url("/page/landed")
        let hop = server.url("/redirect?\(landed.absoluteString)")
        let encoded = try XCTUnwrap(hop.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let asked = server.url("/redirect?\(encoded)")
        let tab = try await open("/page/one", title: "Page one")
        XCTAssertNil(tab.redirectedFrom)
        try typeAddress(asked.absoluteString)
        try await waitForLoad(tab, title: "Page landed")
        XCTAssertEqual(server.count("/redirect"), 2)
        XCTAssertEqual(tab.redirectedFrom, asked)
        try typeAddress(server.url("/page/two").absoluteString)
        try await waitForLoad(tab, title: "Page two")
        XCTAssertNil(tab.redirectedFrom, "the next page came with no redirect")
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

    /// A page whose blocking script never answers stays blank and loading for good, as a Google sign-in page did on
    /// a person's Mac when one of its connections never connected ("first its frozen"). Loon stops such a load once
    /// it has made no progress for `BrowserTab.stallLimit`; a page that had drawn nothing then says it did not finish
    /// loading and offers Reload, which asks for the page anew, rather than staying blank.
    func testALoadThatMakesNoProgressIsStoppedAndSaysSoWithReload() async throws {
        let limit = BrowserTab.stallLimit
        BrowserTab.stallLimit = .seconds(2)
        defer { BrowserTab.stallLimit = limit }
        let tab = try await open("/page/before", title: "Page before")
        let stalled = server.url("/stalled-page?draw")
        try typeAddress(stalled.absoluteString)
        try await wait("the page's script to be held") {
            self.server.isHolding("held-draw") && tab.isLoading && tab.url == stalled
        }
        let content = window.content, problem = content.problemView
        XCTAssertTrue(problem.isHidden, "nothing is said while the load may still move")
        try await wait("the stalled load to stop and say so") { !tab.isLoading && !problem.isHidden }
        XCTAssertTrue(content.progressBar.isHidden, "the progress line goes")
        XCTAssertNil(tab.pageError, "a stalled load is stopped, not failed")
        XCTAssertEqual(tab.url, stalled, "the address stays")
        XCTAssertEqual(problem.titleLabel.stringValue, "This page didn’t finish loading")
        XCTAssertEqual(problem.detailLabel.stringValue,
                       stalled.absoluteString + "\nIt waited 2 seconds for part of the page that never arrived.")
        XCTAssertEqual(problem.actionButton.title, "Reload")
        XCTAssertEqual(window.sidebar.reloadButton.accessibilityLabel(), "Reload")
        try await saveScreenshot("stalled-page-\(type(of: self))")

        // Reload asks for the page and its script again; the screen goes while it loads.
        server.release("held-draw")
        finishRunLoopTurn()
        problem.actionButton.performClick(nil)
        try await wait("Reload to ask for the page's script again") { self.server.isHolding("held-draw") && tab.isLoading }
        XCTAssertTrue(problem.isHidden, "the page is loading again")
        // This time the script answers, and the page draws.
        server.release("held-draw")
        try await wait("the page to finish") { !tab.isLoading }
        let text = try await pageScript("return document.body ? document.body.innerText : ''", in: tab) as? String
        XCTAssertEqual(text?.trimmingCharacters(in: .whitespacesAndNewlines), "Stalled page draw.")
        XCTAssertTrue(problem.isHidden)
    }

    /// A site that takes the connection and never answers left a clicked link loading for good on both engines, with
    /// nothing said (still loading at 155 s when measured). The page area says the site hasn't answered once
    /// `BrowserTab.noAnswerNotice` has passed, the page before staying usable, and Loon ends the load at
    /// `BrowserTab.noAnswerLimit` with words a person can act on and Try Again.
    func testALinkToASiteThatNeverAnswersSaysSoThenEndsWithTryAgain() async throws {
        let limits = (BrowserTab.noAnswerNotice, BrowserTab.noAnswerLimit)
        (BrowserTab.noAnswerNotice, BrowserTab.noAnswerLimit) = (.seconds(1), .seconds(3))
        defer { (BrowserTab.noAnswerNotice, BrowserTab.noAnswerLimit) = limits }
        let tab = try await open("/to-silent?link", title: "To silent link")
        try await clickElement("go", in: tab)
        try await wait("the silent site to hold the request") { self.server.isHolding("silent-link") && tab.isLoading }
        let content = window.content, bar = content.noAnswerBar, problem = content.problemView
        XCTAssertTrue(bar.isHidden, "nothing is said before the notice")

        try await wait("the page area to say the site hasn't answered") { !bar.isHidden }
        XCTAssertEqual(bar.messageLabel.stringValue, "127.0.0.1 hasn’t answered yet.")
        XCTAssertEqual(bar.stopButton.title, "Stop")
        XCTAssertTrue(tab.isLoading)
        XCTAssertTrue(problem.isHidden)
        XCTAssertEqual(tab.title, "To silent link", "the page before stays")
        let typed = try await pageScript("return document.querySelector('input').value", in: tab) as? String
        XCTAssertEqual(typed, "1", "the page before still answers")
        try await saveScreenshot("no-answer-bar-\(type(of: self))")

        try await wait("Loon to end the wait and say so") { !tab.isLoading && !problem.isHidden }
        XCTAssertTrue(bar.isHidden, "the bar goes with the wait")
        XCTAssertTrue(content.progressBar.isHidden)
        XCTAssertEqual(problem.titleLabel.stringValue, "127.0.0.1 didn’t answer")
        XCTAssertEqual(problem.detailLabel.stringValue, "Loon waited 3 seconds. The site may be down or busy.")
        XCTAssertEqual(problem.actionButton.title, "Try Again")
        XCTAssertEqual(tab.addressDisplay.text, server.url("/silent-page?link").absoluteString)
        try await saveScreenshot("no-answer-ended-\(type(of: self))")

        // Try Again asks the site anew; this time it answers.
        problem.actionButton.performClick(nil)
        try await wait("Try Again to ask the site again") { self.server.count("/silent-page") >= 2 && self.server.isHolding("silent-link") }
        server.release("silent-link")
        try await waitForLoad(tab, title: "Silent link")
        XCTAssertTrue(problem.isHidden)
        XCTAssertTrue(bar.isHidden)
    }

    /// A sent form whose site never answers is never ended by Loon, since a payment or a message may still be going
    /// through, as Loon's other stops leave a save or a send alone: its bar stays past
    /// `BrowserTab.noAnswerLimit`, and its Stop ends the load and leaves the page before.
    func testASentFormThatGetsNoAnswerIsNeverEndedByLoon() async throws {
        let limits = (BrowserTab.noAnswerNotice, BrowserTab.noAnswerLimit)
        (BrowserTab.noAnswerNotice, BrowserTab.noAnswerLimit) = (.seconds(1), .seconds(2))
        defer { (BrowserTab.noAnswerNotice, BrowserTab.noAnswerLimit) = limits }
        let tab = try await open("/to-silent?form", title: "To silent form")
        try await clickElement("send", in: tab)
        try await wait("the silent site to hold the form") { self.server.isHolding("silent-form") && tab.isLoading }
        XCTAssertEqual(server.requests.last { $0.path == "/silent-page" }?.method, "POST")
        let bar = window.content.noAnswerBar, problem = window.content.problemView
        try await wait("the page area to say the site hasn't answered") { !bar.isHidden }

        // Past the limit, measured on the clock Loon's own wait uses, by a full second.
        try await Task.sleep(for: BrowserTab.noAnswerLimit + .seconds(1), clock: .suspending)
        XCTAssertTrue(tab.isLoading, "Loon does not end a sent form")
        XCTAssertFalse(bar.isHidden, "its bar stays")
        XCTAssertTrue(problem.isHidden)

        bar.stopButton.performClick(nil)
        try await wait("Stop to end the load") { !tab.isLoading }
        XCTAssertTrue(bar.isHidden)
        XCTAssertNil(tab.pageError, "a stop is not an error")
        XCTAssertEqual(tab.title, "To silent form")
        server.release("silent-form")
    }

    /// A site that answers after the notice: the bar goes and its page shows. A new tab with nothing before it waited
    /// with a blank page and nothing said on Chromium; it gets the same bar.
    func testALateAnswerInANewTabClearsTheBarAndShowsItsPage() async throws {
        let limits = (BrowserTab.noAnswerNotice, BrowserTab.noAnswerLimit)
        (BrowserTab.noAnswerNotice, BrowserTab.noAnswerLimit) = (.seconds(1), .seconds(30))
        defer { (BrowserTab.noAnswerNotice, BrowserTab.noAnswerLimit) = limits }
        window.newTab()
        let tab = try XCTUnwrap(window.selectedTab)
        XCTAssertTrue(tab.isBlank)
        try typeAddress(server.url("/silent-page?late").absoluteString)
        let bar = window.content.noAnswerBar
        try await wait("the page area to say the site hasn't answered") { !bar.isHidden && self.server.isHolding("silent-late") }
        XCTAssertEqual(bar.messageLabel.stringValue, "127.0.0.1 hasn’t answered yet.")
        server.release("silent-late")
        try await waitForLoad(tab, title: "Silent late")
        XCTAssertTrue(bar.isHidden, "the answer clears the bar")
        XCTAssertTrue(window.content.problemView.isHidden)
        XCTAssertNil(tab.pageError)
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
        try await wait("the popup to say it kept its opener") { popup.title.hasSuffix(" with opener") }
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
        // WebKit hears a page close itself before it asks about a download the page started just before, so it
        // loses one the page closes on at once; Chromium keeps it.
        let closeAfter = Self.engine == .webkit ? "?closeAfter=500" : ""
        let tab = try await open("/self-closing-download-link" + closeAfter, title: "Self Closing Download Link")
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

    /// Real editors take text themselves, so no input event follows (measured on Lexical, Draft.js, ProseMirror and a
    /// web terminal), and the shell must still hear it: page sleep, Clear and the idle archive spare a page by this
    /// signal alone. Keys no field takes, such as Space to scroll or a site's own shortcut, give the page no text.
    func testTextAPageTakesItselfIsHeardAndKeysOutsideAFieldAreNot() async throws {
        let nsWindow = try XCTUnwrap(window.window)
        let tab = try await open("/page/shortcuts", title: "Page shortcuts")
        try await expectTyping(" k", reaches: tab, in: nsWindow)
        XCTAssertFalse(tab.hasTextInputSinceCommit, "no field took these keys")

        // As a web terminal does, the page cancels each key and keeps the text itself.
        _ = try await open("/long/terminal", title: "Long terminal")
        XCTAssertFalse(tab.hasTextInputSinceCommit, "the new page was given nothing")
        try await pageScript("""
            document.addEventListener('keydown', event => event.preventDefault());
            document.getElementById('field').focus();
            return 1
            """, in: tab)
        try await expectTyping("x", reaches: tab, in: nsWindow)
        try await wait("the shell to hear the typed letter") { tab.hasTextInputSinceCommit }
        let field = try await pageScript("return document.getElementById('field').value", in: tab) as? String
        XCTAssertEqual(field, "", "the page took the key, so its field gave no input event")

        // The paste is made by script because a real one would read the person's clipboard.
        _ = try await open("/page/pasted", title: "Page pasted")
        XCTAssertFalse(tab.hasTextInputSinceCommit, "the new page was given nothing")
        try await pageScript("""
            document.addEventListener('paste', event => event.preventDefault());
            const clipboardData = new DataTransfer();
            clipboardData.setData('text/plain', 'draft');
            document.body.dispatchEvent(new ClipboardEvent('paste', { clipboardData, bubbles: true, cancelable: true }));
            return 1
            """, in: tab)
        try await wait("the shell to hear the paste") { tab.hasTextInputSinceCommit }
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

    // MARK: Links, Peek and drops

    /// A Boost link clicked on a page asks to add its Boost, on each engine, and the page stays where it is: opening
    /// a link always shows its confirmation first. In Chromium, whose bridge marks redirects, a clicked link whose
    /// server redirects to a Boost address is not a Boost link and asks nothing; WebKit asks a page's policy for the
    /// redirected request with nothing public to tell it from a click, so there it asks too, and still adds nothing
    /// without Add. Chromium pages still show no Boosts.
    func testABoostLinkClickedOnAPageAsksToAddItsBoost() async throws {
        let tab = try await open("/page/one", title: "Page one")
        let link = try SharedBoost(name: "Big type", site: "127.0.0.1", look: .init(textSize: 28)).link()
        let redirected = try SharedBoost(name: "Redirected", site: "127.0.0.1", look: .init(textSize: 12)).link()
        let encoded = try XCTUnwrap(redirected.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        try await pageScript("""
            const r = document.createElement('a');
            r.id = 'redirect';
            r.href = '/redirect?\(encoded)';
            r.textContent = 'Elsewhere';
            const a = document.createElement('a');
            a.id = 'boost';
            a.href = '\(link.absoluteString)';
            a.textContent = 'Open in Loon';
            document.body.append(r, a);
            return 1
            """, in: tab)
        // The redirect's own outcome first: its request reached the server and the navigation it started is over,
        // with the page still here.
        try await clickElement("redirect", in: tab)
        try await wait("the redirecting request") { self.server.count("/redirect") > 0 }
        if Self.engine == .chromium {
            try await wait("the redirect's navigation to end") { !tab.isLoading }
            XCTAssertTrue(browser.boostPrompts.isEmpty, "a redirect to a Boost address asks nothing")
        } else {
            try await wait("the redirect asks") { !self.browser.boostPrompts.isEmpty }
            XCTAssertEqual(browser.boostPrompts.map(\.alert.messageText), ["Add the Boost “Redirected” for 127.0.0.1?"])
            try XCTUnwrap(browser.boostPrompts.last).answer(.alertSecondButtonReturn)
            XCTAssertTrue(browser.state.boosts.isEmpty, "Cancel adds nothing")
            XCTAssertTrue(browser.boostPrompts.isEmpty)
            try await wait("the redirect's navigation to end") { !tab.isLoading }
        }
        XCTAssertEqual(tab.url, server.url("/page/one"))
        try await clickElement("boost", in: tab)
        try await wait("the link asks") { !self.browser.boostPrompts.isEmpty }
        XCTAssertEqual(browser.boostPrompts.map(\.alert.messageText), ["Add the Boost “Big type” for 127.0.0.1?"])
        let prompt = try XCTUnwrap(browser.boostPrompts.last)
        XCTAssertEqual(tab.url, server.url("/page/one"))
        prompt.answer(.alertSecondButtonReturn)
        XCTAssertTrue(browser.state.boosts.isEmpty)
    }

    /// ⌥-click on a link opens it in a split beside its page, and ⌥⌘-click in a little window, on each engine
    /// (requested: these clicks work in Chromium profiles as in WebKit ones). Chromium on its own would download the
    /// first and open the second in a background tab.
    func testOptionClickOpensALinkInASplitAndOptionCommandClickInALittleWindow() async throws {
        let docs = try await open("/split-docs", title: "Project Notes")
        try await clickElement("link", in: docs, modifiers: .option)
        try await wait("the link's split") { self.browser.state.splitViews[self.window.spaceID]?.members.count == 2 }
        let split = try XCTUnwrap(browser.state.splitViews[window.spaceID])
        XCTAssertEqual(split.members[0], docs.nodeID)
        let linked = try XCTUnwrap(browser.liveTabs[split.members[1]])
        try await waitForLoad(linked, title: "Page linked")
        XCTAssertEqual(linked.engine, Self.engine)
        XCTAssertEqual(docs.url, server.url("/split-docs"), "the clicked page stayed where it was")
        XCTAssertTrue(docs.startedDownloads.isEmpty, "nothing was downloaded")

        try await clickElement("link", in: docs, modifiers: [.command, .option])
        try await wait("the little window") { self.browser.littleWindows.count == 1 }
        let little = try XCTUnwrap(browser.littleWindows.values.first)
        defer { little.close() }
        let littleTab = try XCTUnwrap(little.tab)
        try await waitForLoad(littleTab, title: "Page linked")
        XCTAssertEqual(littleTab.engine, Self.engine)
        XCTAssertEqual(docs.url, server.url("/split-docs"))
        XCTAssertEqual(browser.state.splitViews[window.spaceID]?.members.count, 2, "no tab opened behind")
    }

    /// Requested: a page opened behind the one on screen is ready when picked, and its video waits for that. A clip opened
    /// in front afterwards plays while the one behind has not started.
    func testAVideoOnAPageOpenedBehindWaitsUntilItsTabIsPicked() async throws {
        browser.keepsHiddenPagesRunning = false
        let behind = try XCTUnwrap(window.newTab(url: server.url("/autoplay/behind"), activate: false))
        try await waitForLoad(behind, title: "Autoplay behind")
        let front = try XCTUnwrap(window.newTab(url: server.url("/autoplay/front")))
        try await waitForLoad(front, title: "Autoplay front")
        let time = "return document.getElementById('clip').currentTime"
        func plays(_ tab: BrowserTab) async -> Bool { ((try? await self.pageScript(time, in: tab)) as? Double ?? 0) > 0.5 }
        try await waitAsync("the clip in front to play") { await plays(front) }
        let played = try await pageScript(time, in: behind) as? Double
        XCTAssertEqual(played, 0, "nothing plays behind")

        window.select(behind)
        try await waitAsync("the picked page's clip to play") { await plays(behind) }
        XCTAssertEqual(behind.committedNavigationCount, 1, "picking it loads nothing again")
    }

    /// A link to another site clicked in a kept tab opens in a Peek with a page of the same engine, which Escape
    /// typed into the window closes; a ⇧-clicked link peeks too (requested: Peek works in Chromium profiles).
    func testALinkToAnotherSiteFromAKeptTabPeeksAndEscapeClosesThePeek() async throws {
        let id = NodeID()
        try browser.tryPerform([.openTab(id: id, url: server.url("/app?\(server.port)"), title: "Fixture App",
                                         at: Location(.kept(window.profileID)))])
        window.select(node: id)
        let kept = try XCTUnwrap(browser.liveTabs[id])
        try await waitForLoad(kept, title: "Fixture App")
        XCTAssertEqual(kept.engine, Self.engine)

        try await clickElement("out", in: kept)
        let peek = try await waitForPeek(title: "Page outside", from: kept)
        XCTAssertEqual(peek.engine, Self.engine)
        XCTAssertEqual(peek.url?.host(), "localhost")
        let overlay = try XCTUnwrap(window.linkPeek?.view)
        XCTAssertTrue(try XCTUnwrap(peek.pageView).isDescendant(of: overlay.pageContainer), "the Peek shows the page")
        XCTAssertEqual(kept.url, server.url("/app?\(server.port)"), "the kept tab stayed where it was")
        try await saveScreenshot("link-peek-\(Self.engine)")
        try await pressEscape(closing: peek)

        try await clickElement("inside", in: kept, modifiers: .shift)
        let shiftPeek = try await waitForPeek(title: "Page inside", from: kept)
        XCTAssertEqual(shiftPeek.engine, Self.engine)
        XCTAssertEqual(kept.url, server.url("/app?\(server.port)"))
        try await pressEscape(closing: shiftPeek)
    }

    /// A window picture draws the Peek's page over the dimmed page area, whichever engine shows it, as it does a
    /// pane's page (requested: test screenshots and the hidden background check see a Chromium Peek's page).
    func testAWindowPictureDrawsThePeeksPage() async throws {
        // Chromium draws a page only when the display asks for frames, which a sleeping display does not.
        if Self.engine == .chromium, CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            throw XCTSkip("the display is asleep, so Chromium draws no frame to picture")
        }
        let id = NodeID()
        try browser.tryPerform([.openTab(id: id, url: server.url("/app?\(server.port)"), title: "Fixture App",
                                         at: Location(.kept(window.profileID)))])
        window.select(node: id)
        let kept = try XCTUnwrap(browser.liveTabs[id])
        try await waitForLoad(kept, title: "Fixture App")
        _ = try await pageScript("""
            document.getElementById('out').href = 'http://localhost:\(server.port)/swatch?d03020'
            """, in: kept)
        try await clickElement("out", in: kept)
        let peek = try await waitForPeek(title: "Swatch d03020", from: kept)
        let overlay = try XCTUnwrap(window.linkPeek?.view)
        let root = try XCTUnwrap(window.window?.contentView?.superview)
        // The middle of the Peek's page area, in the picture's top-left-origin pixels.
        let area = overlay.pageContainer.convert(overlay.pageContainer.bounds, to: root)
        try await waitAsync("the window picture to show the Peek's red page") {
            guard let png = try? await WindowSnapshot.png(of: self.window),
                  let rep = NSBitmapImageRep(data: png) else { return false }
            let scale = CGFloat(rep.pixelsWide) / root.bounds.width
            // The picture may be in the display's color space rather than sRGB, so its red is checked loosely.
            guard let color = rep.colorAt(x: Int(area.midX * scale), y: Int((root.bounds.height - area.midY) * scale))?
                .usingColorSpace(.sRGB) else { return false }
            return color.redComponent > 0.7 && color.greenComponent < 0.4 && color.blueComponent < 0.35
        }
        try await pressEscape(closing: peek)
    }

    /// A link dragged onto a side third of a page opens there in a split, through the view AppKit hands the drag
    /// to, which on Chromium would be Chromium's own; over the middle the page itself takes the drop (requested:
    /// dropping onto the page area splits in Chromium profiles too).
    func testALinkDroppedOnASideOfThePageOpensInASplitAndOverTheMiddleReachesThePage() async throws {
        let tab = try await open("/page/one", title: "Page one")
        let page = try XCTUnwrap(tab.pageView)
        let nsWindow = try XCTUnwrap(window.window)
        nsWindow.contentView?.layoutSubtreeIfNeeded()

        try await pageScript("""
            window.heard = '';
            document.addEventListener('dragover', event => event.preventDefault());
            document.addEventListener('drop', event => {
              event.preventDefault();
              window.heard += event.dataTransfer.getData('text/uri-list');
            });
            return 1
            """, in: tab)
        let middle = linkDrag(server.url("/page/held"), at: page.convert(NSPoint(x: page.bounds.midX, y: page.bounds.midY), to: nil))
        let middleTarget: any NSDraggingDestination = try XCTUnwrap(dragDestination(of: middle, in: nsWindow))
        // Each engine answers a drag over a page from the page's own answer, which comes later; the drop it hears
        // is the check.
        _ = middleTarget.draggingEntered?(middle)
        _ = middleTarget.draggingUpdated?(middle)
        _ = middleTarget.prepareForDragOperation?(middle)
        _ = middleTarget.performDragOperation?(middle)
        middleTarget.concludeDragOperation?(middle)
        try await waitAsync("the page to hear the drop") {
            (try? await self.pageScript("return window.heard", in: tab)) as? String == self.server.url("/page/held").absoluteString
        }
        try await wait("the shell to hear the drop, which the page took itself") { tab.hasTextInputSinceCommit }
        XCTAssertNil(browser.state.splitViews[window.spaceID], "a drop over the middle makes no split")

        let side = linkDrag(server.url("/page/dragged"),
                            at: page.convert(NSPoint(x: page.bounds.width * 0.9, y: page.bounds.midY), to: nil))
        let target = try XCTUnwrap(dragDestination(of: side, in: nsWindow))
        XCTAssertTrue(target === page, "the page's view takes the drag, not a view inside it: \(target)")
        let destination = target as any NSDraggingDestination
        XCTAssertNotEqual(destination.draggingEntered?(side), [])
        XCTAssertTrue(destination.performDragOperation?(side) ?? false)
        destination.concludeDragOperation?(side)
        let split = try XCTUnwrap(browser.state.splitViews[window.spaceID])
        XCTAssertEqual(split.members.first, tab.nodeID, "the page on screen stays left")
        let dropped = try XCTUnwrap(browser.liveTabs[split.members[1]])
        try await waitForLoad(dropped, title: "Page dragged")
        XCTAssertEqual(dropped.engine, Self.engine)
        XCTAssertEqual(tab.url, server.url("/page/one"))
    }

    /// A screenshot dragged from the sidebar's recent files and let go over a page reaches the page as a file, which a
    /// site can take as an upload, and makes no split (requested: "drag and drop those screenshots and downloads from
    /// the sidebar into somewhere else inside and outside of the app").
    func testARecentFileDroppedOnAPageReachesThePageAsAFile() async throws {
        let tab = try await open("/page/one", title: "Page one")
        let page = try XCTUnwrap(tab.pageView)
        let nsWindow = try XCTUnwrap(window.window)
        nsWindow.contentView?.layoutSubtreeIfNeeded()
        try await pageScript("""
            window.heard = '';
            document.addEventListener('dragover', event => event.preventDefault());
            document.addEventListener('drop', event => {
              event.preventDefault();
              const file = event.dataTransfer.files[0];
              window.heard = file ? file.name + ' ' + file.size : 'no file';
            });
            return 1
            """, in: tab)
        let image = NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        let png = try XCTUnwrap(BrowserWindowController.png(of: image))
        let shot = dataDirectory.appending(path: "Screenshot 2026-12-18 at 2.11.15 PM.png")
        try png.write(to: shot)
        let writer = try XCTUnwrap(ShelfController.pasteboardWriter(for: .screenshot(Screenshot(file: shot, takenAt: Date()))))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        XCTAssertTrue(pasteboard.writeObjects([writer]))
        let drop = FakeDrag(pasteboard: pasteboard, source: window.recentFilesList.view.table,
                            location: page.convert(NSPoint(x: page.bounds.midX, y: page.bounds.midY), to: nil), operations: .copy)
        let target: any NSDraggingDestination = try XCTUnwrap(dragDestination(of: drop, in: nsWindow))
        _ = target.draggingEntered?(drop)
        _ = target.draggingUpdated?(drop)
        _ = target.prepareForDragOperation?(drop)
        _ = target.performDragOperation?(drop)
        target.concludeDragOperation?(drop)
        let expected = "Screenshot 2026-12-18 at 2.11.15 PM.png \(png.count)"
        try await waitAsync("the page to take the file") {
            (try? await self.pageScript("return window.heard", in: tab)) as? String == expected
        }
        XCTAssertNil(browser.state.splitViews[window.spaceID], "a file makes no split")
        XCTAssertEqual(tab.url, server.url("/page/one"), "the page stays where it was")
    }

    // MARK: Closing a page that plays

    /// The person's report: "the delay when canceling on a tab and the sound still playing". A close saves the library,
    /// which waits for the disk; here the library is held for 1.5 seconds, and the clip stops well before it is free.
    /// Reopen Closed Tab then brings back a page that plays. The clip is silent, so the run makes no noise.
    func testAClosedTabsClipStopsWithoutWaitingForTheLibrary() async throws {
        if Self.engine == .webkit { try skipWhileTheSpeakerIsOff() }
        var tab = try await open("/reported-clip/one", title: "Clip one")
        let closes: [(name: String, run: (BrowserTab) throws -> Void)] = [
            ("its x", { tab in
                let row = try XCTUnwrap(self.cell(of: tab))
                row.setHover(true)
                try self.click(row.closeButton)
            }),
            ("Close Tab (⌘W)", { _ in try self.performMenu("File", "Close Tab") }),
        ]
        for close in closes {
            let reports = server.count("/playing/one")
            try await clickElement("play", in: tab)
            try await wait("the clip to play") { tab.playsSound && self.server.count("/playing/one") > reports }

            let free = try holdLibrary(for: 1.5)
            try close.run(tab)
            XCTAssertTrue(tab.isClosed, "\(close.name) closed the tab")
            XCTAssertGreaterThan(Date(), free, "\(close.name) waited for the library")
            let heard = server.requests.filter { $0.path == "/playing/one" }.compactMap { $0.query.flatMap(Double.init) }.max()
            let stopped = Date(timeIntervalSince1970: try XCTUnwrap(heard) / 1000)
            XCTAssertGreaterThan(free.timeIntervalSince(stopped), 0.5, "\(close.name) stopped the clip while the library was held")

            try performMenu("File", "Reopen Closed Tab")
            tab = try XCTUnwrap(window.selectedTab)
            try await waitForLoad(tab, title: "Clip one")
        }
        try await clickElement("play", in: tab)
        try await wait("the reopened page's clip to play") { tab.playsSound }
    }

    /// Holds the library's write lock for `seconds`, so whatever saves waits for it, and returns the earliest it is free.
    private func holdLibrary(for seconds: Double) throws -> Date {
        var library: OpaquePointer?
        let file = dataDirectory.appending(path: StorageNames.database).path(percentEncoded: false)
        XCTAssertEqual(sqlite3_open_v2(file, &library, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(library, "BEGIN IMMEDIATE", nil, nil, nil), SQLITE_OK, "nothing else is saving")
        nonisolated(unsafe) let held = library
        let free = Date(timeIntervalSinceNow: seconds)
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            sqlite3_exec(held, "ROLLBACK", nil, nil, nil)
            sqlite3_close(held)
        }
        return free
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
        try await waitForPaint(tab, file: file, line: line)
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
    func clickElement(_ id: String, in tab: BrowserTab, modifiers: NSEvent.ModifierFlags = []) async throws {
        if Self.engine == .webkit { return try await click(elementID: id, in: tab, modifiers: modifiers) }
        try await waitForPaint(tab)
        let rect = try await pageScript("""
            const r = document.getElementById('\(id)').getBoundingClientRect();
            return [r.left + r.width / 2, r.top + r.height / 2];
            """, in: tab)
        let center = try XCTUnwrap(rect as? [Double])
        let zoom = tab.pageZoom ?? 1
        try XCTUnwrap(tab.chromiumView?.browser).click(at: CGPoint(x: center[0] * zoom, y: center[1] * zoom),
                                                       modifiers: modifiers)
    }

    /// Waits for the Peek to show a page titled `title`; on a timeout it records where the link went from
    /// `source`, so a failure tells a link that stayed in its tab from a Peek that never loaded.
    func waitForPeek(title: String, from source: BrowserTab, file: StaticString = #filePath,
                     line: UInt = #line) async throws -> BrowserTab {
        do {
            try await wait("a Peek showing \(title)", file: file, line: line) {
                self.window.linkPeek?.tab.map { !$0.isLoading && $0.title == title } ?? false
            }
        } catch {
            let peek = window.linkPeek
            XCTFail("""
                the link's page: \(source.url?.absoluteString ?? "none")\(source.isLoading ? ", loading" : ""); \
                Peek: \(peek == nil ? "never opened" : peek?.isOpen == true ? "open" : "closed"), \
                showing \(peek?.tab?.url?.absoluteString ?? "nothing") titled "\(peek?.tab?.title ?? "")"\
                \(peek?.tab?.isLoading == true ? ", loading" : "")
                """, file: file, line: line)
            throw error
        }
        window.window?.layoutIfNeeded()
        return try XCTUnwrap(window.linkPeek?.tab, file: file, line: line)
    }

    /// Types Escape into the window, as the person would with the Peek in front, and waits for the Peek to close
    /// and let its page go.
    func pressEscape(closing peek: BrowserTab, file: StaticString = #filePath, line: UInt = #line) async throws {
        let nsWindow = try XCTUnwrap(window.window, file: file, line: line)
        try await wait("the Peek's page to hold the keyboard", file: file, line: line) {
            guard let responder = nsWindow.firstResponder as? NSView, let page = peek.pageView else { return false }
            return responder.isDescendant(of: page)
        }
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: nsWindow.windowNumber, context: nil,
                                                    characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                    isARepeat: false, keyCode: PageWebView.escapeKeyCode),
                                   file: file, line: line)
        nsWindow.sendEvent(escape)
        try await wait("the Peek to close", file: file, line: line) { self.window.linkPeek?.isOpen == false }
        try await wait("the Peek's page to go", file: file, line: line) { peek.isClosed }
    }

    /// A drag of a link out of another page or app, at `location` in window points: a web address and nothing else.
    func linkDrag(_ url: URL, at location: NSPoint) -> FakeDrag {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString(url.absoluteString, forType: .URL)
        return FakeDrag(pasteboard: pasteboard, source: nil, location: location)
    }

    /// The view AppKit hands `drag` to: the innermost view under it that takes one of its types.
    func dragDestination(of drag: FakeDrag, in nsWindow: NSWindow) -> NSView? {
        let types = Set(drag.draggingPasteboard.types ?? [])
        guard let content = nsWindow.contentView, let frame = content.superview else { return nil }
        var view = content.hitTest(frame.convert(drag.draggingLocation, from: nil))
        while let current = view {
            if !types.isDisjoint(with: current.registeredDraggedTypes) { return current }
            view = current.superview
        }
        return nil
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

    /// A Chromium profile reaches only the pages it shows: Chromium's own services, such as component updates,
    /// network time and Safe Browsing's download check, do not contact Google on their own (intent: a Chromium
    /// profile makes no connection the person did not cause). Every page of this test process is served on this Mac,
    /// so any other host in Chromium's network log is a connection nobody asked for.
    func testChromiumConnectsOnlyToThePagesItShows() async throws {
        let tab = try await open("/download-link", title: "Download Link")
        // The page's own script follows the link, rather than a synthetic mouse click: this test is about where
        // Chromium connects, and a script click leaves input delivery out of it. The timer lets the script return
        // before the download starts.
        _ = try await pageScript("setTimeout(() => document.getElementById('dl').click(), 0); return 'ok'", in: tab)
        try await wait("the page to ask for the file") { self.server.requests.contains { $0.path == "/download" } }
        let downloads = window.context.downloads
        try await wait("the download to finish") { downloads.items.first?.state == .finished }
        // Measured on CEF 158: component updates, network time, search preconnect and search's AI Mode check ask
        // Google within two seconds of the engine starting. The pause lets those requests reach the log, which
        // Chromium writes in batches.
        try await Task.sleep(for: .seconds(3))
        let hosts = try ChromiumNetLog.hosts()
        XCTAssertTrue(hosts.contains("127.0.0.1"), "the log holds the page's own requests")
        XCTAssertEqual(hosts.subtracting(["127.0.0.1", "localhost"]), [], "hosts Chromium contacted on its own")
    }

    /// Chromium asks macOS's Spotlight service to record where a finished file came from, and reports the download
    /// complete only once that call returns; Spotlight can stop answering, and the call then never returns (intent: a
    /// download in a Chromium profile still finishes). Loon sends Chromium's call through `LCSpotlight`.
    func testADownloadFinishesWhileSpotlightGivesNoAnswer() async throws {
        LCSpotlight.shared.givesNoAnswer = true
        addTeardownBlock { LCSpotlight.shared.givesNoAnswer = false }
        let asked = LCSpotlight.shared.asked
        let tab = try await open("/download-link", title: "Download Link")
        try await clickElement("dl", in: tab)
        let downloads = window.context.downloads
        try await wait("the download to finish") { downloads.items.first?.state == .finished }
        XCTAssertGreaterThan(LCSpotlight.shared.asked, asked, "Chromium's own call to Spotlight went through Loon's limit")
        let destination = try XCTUnwrap(downloads.items.first?.destination)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "Loon fixture download\n")
        XCTAssertNotNil(quarantineCalls.first { $0.file == destination }, "the finished file is quarantined")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: downloadsDirectory.path(percentEncoded: false))
            .filter { $0.hasSuffix(".loondownload") }
        XCTAssertEqual(leftovers, [], "no partial file remains")
    }

    /// The ad and tracker blocker does not reach Chromium pages, so the site panel, which the address field's site
    /// controls open there too, leaves Allow Ads out.
    func testTheSitePanelLeavesAllowAdsOutOnAChromiumPage() async throws {
        let tab = try await open("/page/ads", title: "Page ads")
        XCTAssertNil(browser.adSite(of: tab))
        let controls = window.sidebar.addressField.siteControlsButton
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(controls.action), to: controls.target, from: controls))
        let panel = try XCTUnwrap(window.sitePanel, "the site controls opened the site panel")
        XCTAssertTrue(panel.adsRow.isHidden)
        XCTAssertFalse(panel.cameraRow.isHidden, "the site's other settings stay")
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

    // MARK: Sound and camera

    /// A Chromium page playing a clip shows the sidebar's speaker, which mutes the page through Chromium; out of
    /// view, the strip pauses the clip and plays it again (requested: the sidebar's sound controls work in
    /// Chromium profiles; `MediaControlsTests` owns them on WebKit). The clip is silent, so the run makes no noise.
    func testTheSpeakerMutesAChromiumPageAndTheStripPausesAndPlaysIt() async throws {
        let tab = try await open("/media-loop/one", title: "Media one")
        try await clickElement("play", in: tab)
        try await wait("the speaker") { self.media(of: tab) == ["Mute Tab"] }
        let speaker = try XCTUnwrap(cell(of: tab)).speakerButton
        XCTAssertEqual(speaker.toolTip, NodeCellView.speakerHelp(muted: false, unmutable: false))
        try await saveScreenshot("chromium-media-speaker")
        speaker.performClick(nil)
        try await wait("the muted speaker") { self.media(of: tab) == ["Unmute Tab"] }
        XCTAssertTrue(try XCTUnwrap(tab.chromiumView?.browser).audioMuted, "Chromium silences the page")
        try performContextMenu("Unmute Tab", for: tab.nodeID)
        XCTAssertFalse(try XCTUnwrap(tab.chromiumView?.browser).audioMuted)
        try await wait("the speaker unmuted") { self.media(of: tab) == ["Mute Tab"] }

        let strip = window.sidebar.nowPlaying
        let reading = try XCTUnwrap(window.newTab(url: server.url("/page/reading")))
        try await waitForLoad(reading, title: "Page reading")
        try await wait("the strip") { !strip.isHidden && strip.nodeID == tab.nodeID }
        XCTAssertEqual(strip.playPauseButton.toolTip, "Pause")
        strip.playPauseButton.performClick(nil)
        try await waitAsync("the clip paused") { await self.clipIsPaused(in: tab) == true }
        try await wait("Play") { strip.playPauseButton.toolTip == "Play" }
        strip.playPauseButton.performClick(nil)
        try await waitAsync("the clip playing again") { await self.clipIsPaused(in: tab) == false }
        try await wait("Pause") { strip.playPauseButton.toolTip == "Pause" }

        try await pageScript("document.getElementById('clip').pause(); return 1", in: tab)
        try await wait("the strip to go") { strip.isHidden }
        XCTAssertEqual(media(of: tab), [])
    }

    /// Sound a Chromium page makes through Web Audio shows the speaker, and muting silences it. The mute outlasts the
    /// speaker.
    func testAChromiumPagesWebAudioShowsTheSpeakerAndMutingSilencesIt() async throws {
        let tab = try await open("/web-audio", title: "Web Audio")
        try await clickElement("play", in: tab)
        try await wait("the speaker") { self.media(of: tab) == ["Mute Tab"] }
        let speaker = try XCTUnwrap(cell(of: tab)).speakerButton
        XCTAssertEqual(speaker.toolTip, NodeCellView.speakerHelp(muted: false, unmutable: false))
        speaker.performClick(nil)
        try await wait("the muted speaker") { self.media(of: tab) == ["Unmute Tab"] }
        XCTAssertTrue(try XCTUnwrap(tab.chromiumView?.browser).audioMuted)
        try await pageScript("await window.audioContext.close(); return 1", in: tab)
        try await wait("no running audio") { tab.chromiumView?.browser?.webAudioRunning == false }
        XCTAssertEqual(media(of: tab), [])
        XCTAssertTrue(tab.isMuted)
    }

    /// The person's report: "I see there are a lot of speakers on things that aren't actually playing. Maybe only show
    /// the speaker if it ever plays sound." Chromium's own answers here; `MediaControlsTests` has WebKit's.
    func testAChromiumTabShowsTheSpeakerOnlyWhileItSounds() async throws {
        let tab = try await open("/quiet-player", title: "Quiet player")
        try await clickElement("play", in: tab)
        try await wait("the audio context to run") { tab.chromiumView?.browser?.webAudioRunning == true }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(media(of: tab), [], "a silent clip and an idle audio context make no sound")
        try await saveScreenshot("chromium-speaker-1-silent")

        // A clip with its volume up and no audio track: one the page just drew, then the same as a recording.
        try await pageScript("""
            const canvas = document.createElement('canvas');
            document.body.append(canvas);
            const draw = canvas.getContext('2d');
            setInterval(() => { draw.fillStyle = `hsl(${Date.now() % 360} 80% 50%)`; draw.fillRect(0, 0, 300, 150); }, 50);
            const stream = canvas.captureStream(20);
            // A fresh machine can stop the recorder before it has encoded a frame, which leaves only the file's
            // header, and that cannot play; so the page records again until a video loads a frame from it.
            let recording;
            for (let tries = 1; ; tries++) {
              const recorder = new MediaRecorder(stream), parts = [];
              recorder.ondataavailable = event => parts.push(event.data);
              const ended = new Promise(done => { recorder.onstop = done; });
              recorder.start();
              await new Promise(done => setTimeout(done, 700));
              recorder.stop();
              await ended;
              recording = new Blob(parts, {type: recorder.mimeType});
              const probe = document.createElement('video');
              probe.preload = 'auto';
              probe.src = URL.createObjectURL(recording);
              const framed = await new Promise(done => {
                probe.onloadeddata = () => done(true);
                probe.onerror = () => done(false);
                setTimeout(() => done(false), 10000);
              });
              if (framed) break;
              if (tries == 5) throw new Error(`no recording held a frame: the last was ${recording.size} bytes`);
            }
            for (const source of [stream, recording]) {
              const clip = document.createElement('video');
              clip.loop = true;
              if (source instanceof Blob) clip.src = URL.createObjectURL(source); else clip.srcObject = source;
              document.body.append(clip);
              await clip.play();
            }
            return 1;
            """, in: tab)
        try await wait("the clips to play") { tab.mediaElementsPlaying }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(media(of: tab), [], "a clip without an audio track makes no sound")

        // Muted before it sounds, so Chromium says so of a muted page too.
        try performContextMenu("Mute Tab", for: tab.nodeID)
        XCTAssertEqual(media(of: tab), [])
        try await pageScript("window.sound(); return 1", in: tab)
        try await wait("the crossed-out speaker") { self.media(of: tab) == ["Unmute Tab"] }
        try await saveScreenshot("chromium-speaker-2-muted-sounds")
        try performContextMenu("Unmute Tab", for: tab.nodeID)
        try await wait("the plain speaker") { self.media(of: tab) == ["Mute Tab"] }

        let reading = try XCTUnwrap(window.newTab(url: server.url("/page/reading")))
        try await waitForLoad(reading, title: "Page reading")
        browser.pageSleep.now = { Date().addingTimeInterval(3_600) }
        XCTAssertEqual(browser.pageSleep.immediateProtection(of: tab.nodeID, trigger: .pressure), .mediaPlaying)
        browser.pageSleep.now = Date.init
        try await pageScript("await window.audioContext.suspend(); return 1", in: tab)
        try await wait("the speaker to go") { self.media(of: tab) == [] }
    }

    /// The person's report: "the delay when canceling on a tab and the sound still playing". No pause reaches a Chromium
    /// page's Web Audio, so Chromium silences the page as its tab closes rather than when Chromium is done closing it.
    func testAClosingChromiumPagesWebAudioIsSilentAtOnce() async throws {
        let tab = try await open("/web-audio", title: "Web Audio")
        try await clickElement("play", in: tab)
        try await wait("the page to sound") { tab.playsSound }
        let page = try XCTUnwrap(tab.chromiumView?.browser)
        XCTAssertFalse(page.audioMuted)
        window.closeNode(tab.nodeID)
        XCTAssertTrue(page.audioMuted)
    }

    /// The row of a Chromium page using the camera and microphone shows both, from Chromium's report, and drops them
    /// when the page stops (requested: the sidebar's camera controls work in Chromium profiles). Chromium's
    /// stand-in devices take the place of the Mac's.
    func testARowShowsTheCameraAndMicrophoneAChromiumPageUses() async throws {
        let tab = try await open("/page/camera", title: "Page camera")
        XCTAssertEqual(media(of: tab), [])
        startScript("""
            navigator.mediaDevices.getUserMedia({video: true, audio: true})
              .then(stream => { window.stream = stream; document.title = 'granted' },
                    error => { document.title = 'refused ' + error.name + ': ' + error.message });
            """, in: tab)
        try await wait("the camera prompt") { !tab.prompts.isEmpty }
        window.content.promptBar.primaryButton.performClick(nil)
        do {
            try await wait("the page to hear back after Allow") { tab.title == "granted" || tab.title.hasPrefix("refused") }
        } catch {
            await recordCaptureState(of: tab)
            throw error
        }
        XCTAssertEqual(tab.title, "granted")
        try await wait("both glyphs") { self.media(of: tab) == ["Using camera", "Using microphone"] }
        XCTAssertTrue(cell(of: tab)?.accessibilityLabel()?.hasSuffix("using camera, using microphone") == true)
        try await saveScreenshot("chromium-media-capture")
        try await pageScript("window.stream.getTracks().forEach(track => track.stop()); return 1", in: tab)
        try await wait("no glyphs") { self.media(of: tab) == [] }
    }

    /// A page closed while a download it asked for has no answer yet lets go of the camera and microphone at once,
    /// in every order of the download, the capture and the close, and the download still finishes.
    func testAClosedChromiumPageWaitingForADownloadEndsItsCameraAndMicrophone() async throws {
        let asked = Mutex<[String: Int]>([:])
        let server = try FixtureServer(answer: { request in
            guard request.path == "/file", let name = request.query else {
                return FixtureServer.Route(body: Data("<!doctype html><title>Call</title>".utf8))
            }
            var file = FixtureServer.attachment(name: "\(name).txt", body: Data("Loon".utf8))
            // The page's own request never gets an answer; one after it does.
            if asked.withLock({ $0[name, default: 0] += 1; return $0[name] == 1 }) {
                file.holdKey = name
                file.holdsHead = true
            }
            return file
        })
        defer { server.stop() }
        let downloads = window.context.downloads
        let orders = [["download", "allow", "close"], ["download", "capture", "close"], ["capture", "download", "close"]]
        for (index, order) in orders.enumerated() {
            let name = order.joined(separator: "-")
            window.newTab()
            let tab = try XCTUnwrap(window.selectedTab)
            try typeAddress(server.url("/").absoluteString)
            try await waitForLoad(tab, title: "Call")
            let view = try XCTUnwrap(tab.chromiumView), page = try XCTUnwrap(view.browser)
            for step in order {
                switch step {
                case "download":
                    startScript("""
                        const link = document.createElement('a');
                        link.href = '/file?\(name)';
                        link.download = '';
                        link.click();
                        """, in: tab)
                    try await wait("\(name): the server to hold the download") { server.isHolding(name) }
                case "allow", "capture":
                    startScript("window.stream = await navigator.mediaDevices.getUserMedia({video: true, audio: true})", in: tab)
                    try await wait("\(name): the camera prompt") { !tab.prompts.isEmpty || view.isCapturingMedia }
                    if !tab.prompts.isEmpty { window.content.promptBar.primaryButton.performClick(nil) }
                    // "allow" closes the page before Chromium has started the devices.
                    if step == "allow" {
                        XCTAssertFalse(view.isCapturingMedia)
                    } else {
                        try await wait("\(name): both devices") { view.isUsingCamera && view.isUsingMicrophone }
                    }
                default:
                    window.closeNode(tab.nodeID)
                }
            }
            do {
                try await wait("\(name): the camera and microphone to end") {
                    page.url == "about:blank" && !view.isCapturingMedia
                }
            } catch {
                XCTFail("the page shows \(page.url), camera \(view.isUsingCamera), microphone \(view.isUsingMicrophone)")
                throw error
            }
            try await wait("\(name): the download to finish") {
                downloads.items.count == index + 1 && downloads.items.allSatisfy { $0.state == .finished }
            }
        }
    }

    private func media(of tab: BrowserTab) -> [String]? {
        window.sidebar.rowStates().first { $0.id == tab.nodeID }?.media
    }

    /// Says how far a camera request got that the page never heard back from: whether Chromium opened the devices, and
    /// whether the page got the stream without its new title reaching the tab.
    private func recordCaptureState(of tab: BrowserTab) async {
        var page: String?
        Task {
            let said = try? await pageScript("return `title ${document.title}, stream ${Boolean(window.stream)}`", in: tab)
            page = said as? String ?? "an error"
        }
        try? await wait("the page to say what it heard") { page != nil }
        XCTFail("the page has \(page ?? "no answer"); the tab has title \(tab.title); Chromium uses "
            + "camera \(tab.chromiumView?.isUsingCamera == true), microphone \(tab.chromiumView?.isUsingMicrophone == true)")
    }

    private func clipIsPaused(in tab: BrowserTab) async -> Bool? {
        (try? await pageScript("return document.getElementById('clip').paused", in: tab)) as? Bool
    }
}

/// Chromium's network log for this test process: every request, lookup and connection of all of Chromium's processes.
/// The engine opens it once, when it first starts (`ShellTestCase.configureChromiumStart`).
enum ChromiumNetLog {
    static let file = FileManager.default.temporaryDirectory.appending(path: "chromium-net-log-\(UUID().uuidString).json")

    /// The hosts the log names so far, from its requests' addresses and its host lookups and sessions. Chromium
    /// closes the log only when the engine shuts down, so this reads it event by event, one per line, and skips
    /// the constants before them.
    static func hosts() throws -> Set<String> {
        var hosts: Set<String> = []
        for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
            let event = line.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: ","))
            guard event.hasPrefix("{"),
                  let object = try? JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any],
                  let params = object["params"] as? [String: Any] else { continue }
            if let url = (params["url"] as? String).flatMap(URL.init(string:)),
               ["http", "https", "ws", "wss"].contains(url.scheme ?? ""), let host = url.host() {
                hosts.insert(host)
            }
            // Lookups and sessions name a host as `https://host`, `host:port` or `host` alone.
            if let named = params["host"] as? String, !named.isEmpty {
                let host = URL(string: named.contains("://") ? named : "http://\(named)")?.host() ?? named
                hosts.insert(host)
            }
        }
        return hosts
    }
}

/// Stops Chromium when the test bundle finishes. Its helper processes otherwise outlive the test process, holding
/// its output open, so `swift test` never sees the run end.
final class ChromiumShutdown: NSObject, XCTestObservation {
    @MainActor private static var registered = false

    @MainActor static func registerOnce() {
        guard !registered else { return }
        registered = true
        XCTestObservationCenter.shared.addTestObserver(ChromiumShutdown())
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        MainActor.assumeIsolated { ChromiumEngine.shutDown() }
        try? FileManager.default.removeItem(at: ChromiumNetLog.file)
    }
}
