// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit
import XCTest

/// Characterization tests for the WebKit callback facts the page lifecycle model relies on
/// (docs/state-machines.md, section 0). Each drives a bare `WKWebView`, never `BrowserTab`, records
/// every navigation-delegate and UI-delegate callback and every KVO change in arrival order, runs its
/// scenario once (five times before a release) and asserts the order it saw, so a WebKit change to that
/// order fails loudly.
///
/// Each log line is one entry: the callback or KVO key, `#n` naming the `WKNavigation` (numbered by
/// first sight, `#0` for nil), the web view's URL at that moment, `!domain code` for a failure, and
/// `@call` when a shell call (`load`, `reload`, `goBack`, `interactionState`) was on the stack.
/// `load -> #n` is what a shell call returned. `--` lines mark the scenario's own steps.
/// `estimatedProgress` changes are logged but never asserted: how many there are is timing.
@MainActor
final class WebKitNavigationOrderTests: XCTestCase {
    private var server: FixtureServer!
    private var recorders: [NavigationRecorder] = []

    override func setUp() async throws {
        try await super.setUp()
        NSApplication.shared.setActivationPolicy(.prohibited)
        server = try FixtureServer()
    }

    override func tearDown() async throws {
        let visible = recorders.contains { $0.window.isVisible }
        for recorder in recorders { recorder.close() }
        recorders = []
        server.stop()
        XCTAssertFalse(visible, "a test window became visible")
        XCTAssertFalse(NSApp.isActive, "the test process became the active app")
        try await super.tearDown()
    }

    // MARK: W6 A replaced provisional navigation

    func testAReplacedProvisionalNavigationEndsCancelled() async throws {
        let logs = try await repeatScenario { log in
            log.mark("replaced after its response policy answered")
            let web = self.recorder(log)
            web.load(self.server.url("/slow-page?w6"))
            try await self.wait("A is held") { self.server.isHolding("slow-w6") && log.has("decideResponse") }
            web.load(self.server.url("/page/b"))
            try await self.wait("B finishes") { log.count("didFinish") == 1 }
            self.server.release("slow-w6")
            try await self.settle(log)

            log.mark("replaced while its response policy is still unanswered")
            let held = self.recorder(log)
            held.holdsResponse = { $0?.path() == "/slow-page" }
            held.load(self.server.url("/slow-page?w6b"))
            try await self.wait("A's response policy is asked") { held.heldResponse != nil }
            held.load(self.server.url("/page/c"))
            try await self.wait("C finishes") { log.count("didFinish") == 2 }
            try await self.settle(log)
            log.mark("answer A's response policy")
            held.answerHeldResponse(.allow)
            self.server.release("slow-w6b")
            try await self.settle(log)
        }
        // A replaced navigation ends with didFailProvisional once the next load() has returned (not inside
        // it), before the new navigation's policy and start; `isLoading` stays true across the switch. The
        // code depends on the replaced one's state: -999 once its response policy was answered, WebKitErrorDomain
        // 102 while that policy is still unanswered (a late answer then changes nothing). Five of five runs
        // agree; the parsed titles float against the end of loading.
        assertOrder(logs, [
            "-- replaced after its response policy answered",
            "url =/slow-page?w6 loading @load",
            "isLoading =true @load",
            "load -> #1",
            "decideAction =/slow-page?w6 /slow-page?w6",
            "didStartProvisional #1 /slow-page?w6",
            "decideResponse =allow /slow-page?w6",
            "url =/page/b loading @load",
            "load -> #2",
            "didFailProvisional #1 /page/b !NSURLErrorDomain -999",
            "decideAction =/page/b /page/b",
            "didStartProvisional #2 /page/b",
            "decideResponse =allow /page/b",
            "didCommit #2 /page/b",
            "isLoading =false",
            "didFinish #2 /page/b",
            "-- replaced while its response policy is still unanswered",
            "url =/slow-page?w6b loading @load",
            "isLoading =true @load",
            "load -> #3",
            "decideAction =/slow-page?w6b /slow-page?w6b",
            "didStartProvisional #3 /slow-page?w6b",
            "decideResponse =held /slow-page?w6b",
            "url =/page/c loading @load",
            "load -> #4",
            "didFailProvisional #3 /page/c !WebKitErrorDomain 102",
            "decideAction =/page/c /page/c",
            "didStartProvisional #4 /page/c",
            "decideResponse =allow /page/c",
            "didCommit #4 /page/c",
            "isLoading =false",
            "didFinish #4 /page/c",
            "-- answer A's response policy",
        ], floating: [
            Self.float("title ='Page b'", after: "didCommit #2 /page/b", before: "-- replaced while its response policy is still unanswered"),
            Self.float("title ='Page c'", after: "didCommit #4 /page/c", before: "-- answer A's response policy"),
        ])
    }

    // MARK: W7 A response that becomes a download

    func testAResponseThatBecomesADownloadEndsItsNavigation() async throws {
        let logs = try await repeatScenario { log in
            let web = self.recorder(log)
            web.load(self.server.url("/download"))
            try await self.wait("the navigation ends") { log.hasTerminal && log.has("downloadDecideDestination") }
            try await self.settle(log)
        }
        // The navigation ends with didFailProvisional WebKitErrorDomain 102, after `url` has gone back to nil
        // and `isLoading` false. The download callbacks are independent of those three and land on either side
        // of them from run to run, so they only have to come after the response policy.
        assertOrder(logs, [
            "url =/download loading @load",
            "isLoading =true @load",
            "load -> #1",
            "decideAction =/download /download",
            "didStartProvisional #1 /download",
            "decideResponse =download /download",
            "url =nil",
            "isLoading =false",
            "didFailProvisional #1 nil !WebKitErrorDomain 102",
        ], floating: [
            Self.float("responseDidBecomeDownload", after: "decideResponse =download /download"),
            Self.float("downloadDecideDestination", after: "decideResponse =download /download"),
            Self.float("downloadDidFail !NSURLErrorDomain -999", after: "decideResponse =download /download"),
        ])
    }

    // MARK: W8 KVO url inside load()

    func testURLChangesInsideLoad() async throws {
        let logs = try await repeatScenario { log in
            let web = self.recorder(log)
            log.mark("first load, nothing committed")
            web.load(self.server.url("/page/a"))
            try await self.wait("A finishes") { log.count("didFinish") == 1 }
            try await self.settle(log)
            log.mark("second load over a committed page")
            web.load(self.server.url("/page/b"))
            try await self.wait("B finishes") { log.count("didFinish") == 2 }
            try await self.settle(log)
        }
        // KVO `url` (already loading) and `isLoading` fire inside load(), before it returns its navigation;
        // no delegate callback does. Same with nothing committed and over a committed page.
        assertOrder(logs, [
            "-- first load, nothing committed",
            "url =/page/a loading @load",
            "isLoading =true @load",
            "load -> #1",
            "decideAction =/page/a /page/a",
            "didStartProvisional #1 /page/a",
            "decideResponse =allow /page/a",
            "didCommit #1 /page/a",
            "isLoading =false",
            "didFinish #1 /page/a",
            "-- second load over a committed page",
            "url =/page/b loading @load",
            "isLoading =true @load",
            "load -> #2",
            "decideAction =/page/b /page/b",
            "didStartProvisional #2 /page/b",
            "decideResponse =allow /page/b",
            "title =''",
            "didCommit #2 /page/b",
            "isLoading =false",
            "didFinish #2 /page/b",
        ], floating: [
            Self.float("title ='Page a'", after: "didCommit #1 /page/a", before: "-- second load over a committed page"),
            Self.float("title ='Page b'", after: "didCommit #2 /page/b"),
        ])
    }

    // MARK: W9 Same-document navigations

    func testSameDocumentNavigationsReportOnlyByKVO() async throws {
        let logs = try await repeatScenario { log in
            let web = self.recorder(log)
            web.load(self.server.url("/page/a"))
            try await self.wait("A finishes") { log.has("didFinish") }
            try await self.settle(log)
            for (step, script) in [("pushState", "history.pushState({}, '', '/page/pushed')"),
                                   ("replaceState", "history.replaceState({}, '', '/page/replaced')"),
                                   ("fragment", "location.hash = 'frag'")] {
                log.mark(step)
                _ = try await web.webView.evaluateJavaScript(script + "; 0")
                try await self.settle(log)
            }
        }
        // pushState and replaceState report only KVO `url`, with the view not loading. A fragment change also
        // asks the action policy first. No delegate callback, no `isLoading` change, no navigation.
        assertOrder(logs, [
            "url =/page/a loading @load",
            "isLoading =true @load",
            "load -> #1",
            "decideAction =/page/a /page/a",
            "didStartProvisional #1 /page/a",
            "decideResponse =allow /page/a",
            "didCommit #1 /page/a",
            "isLoading =false",
            "didFinish #1 /page/a",
            "-- pushState",
            "url =/page/pushed",
            "-- replaceState",
            "url =/page/replaced",
            "-- fragment",
            "decideAction =/page/replaced#frag /page/replaced",
            "url =/page/replaced#frag",
        ], floating: [
            Self.float("title ='Page a'", after: "didCommit #1 /page/a", before: "-- pushState"),
        ])
    }

    // MARK: W10 Which callbacks carry a navigation

    func testWhichCallbacksCarryANavigation() async throws {
        let logs = try await repeatScenario { log in
            let web = self.recorder(log)
            // The parsed title can arrive after didFinish. Observe both for *this* navigation
            // before starting another, especially on reload where the two titles are identical.
            @MainActor func navigate(expecting title: String, _ start: () -> Void) async throws {
                let first = log.entries.endIndex
                start()
                try await self.wait("didFinish and title '\(title)'") {
                    let events = log.entries[first...]
                    return events.contains { $0.name == "didFinish" }
                        && events.contains { $0.name == "title" && $0.value == "'\(title)'" }
                }
                try await self.settle(log)
            }
            log.mark("load")
            try await navigate(expecting: "Page a") { web.load(self.server.url("/page/a")) }
            try await navigate(expecting: "Page b") { web.load(self.server.url("/page/b")) }
            log.mark("goBack")
            try await navigate(expecting: "Page a") { web.goBack() }
            log.mark("reload")
            try await navigate(expecting: "Page a") { web.reload() }
            log.mark("restore into a fresh web view")
            let state = web.webView.interactionState
            let restored = self.recorder(log)
            try await navigate(expecting: "Page a") { restored.setInteractionState(state) }
        }
        // No callback had a nil navigation: load, goBack and reload callbacks carry the object the call returned
        // (#1, #2, #3, #4); a restore carries one no call returned (#5), first seen at didStartProvisional.
        // goBack from the back-forward cache asks no response policy.
        assertOrder(logs, [
            "-- load",
            "url =/page/a loading @load",
            "isLoading =true @load",
            "load -> #1",
            "decideAction =/page/a /page/a",
            "didStartProvisional #1 /page/a",
            "decideResponse =allow /page/a",
            "didCommit #1 /page/a",
            "isLoading =false",
            "didFinish #1 /page/a",
            "url =/page/b loading @load",
            "isLoading =true @load",
            "load -> #2",
            "decideAction =/page/b /page/b",
            "didStartProvisional #2 /page/b",
            "decideResponse =allow /page/b",
            "title =''",
            "didCommit #2 /page/b",
            "isLoading =false",
            "didFinish #2 /page/b",
            "-- goBack",
            "url =/page/a loading @goBack",
            "isLoading =true @goBack",
            "goBack -> #3",
            "decideAction =/page/a /page/a",
            "didStartProvisional #3 /page/a",
            "title =''",
            "didCommit #3 /page/a",
            "isLoading =false",
            "didFinish #3 /page/a",
            "-- reload",
            "isLoading =true @reload",
            "reload -> #4",
            "decideAction =/page/a /page/a",
            "didStartProvisional #4 /page/a",
            "decideResponse =allow /page/a",
            "title =''",
            "didCommit #4 /page/a",
            "isLoading =false",
            "didFinish #4 /page/a",
            "-- restore into a fresh web view",
            "url =/page/a loading @interactionState",
            "isLoading =true @interactionState",
            "interactionState set",
            "decideAction =/page/a /page/a",
            "didStartProvisional #5 /page/a",
            "decideResponse =allow /page/a",
            "didCommit #5 /page/a",
            "isLoading =false",
            "didFinish #5 /page/a",
        ], floating: [
            Self.float("title ='Page a'", after: "didCommit #1 /page/a", before: "load -> #2"),
            Self.float("title ='Page b'", after: "didCommit #2 /page/b", before: "-- goBack"),
            Self.float("title ='Page a'", after: "didCommit #3 /page/a", before: "-- reload"),
            Self.float("title ='Page a'", after: "didCommit #4 /page/a", before: "-- restore into a fresh web view"),
            Self.float("title ='Page a'", after: "didCommit #5 /page/a"),
        ])
    }

    // MARK: W11 A navigation cancelled by policy

    func testANavigationCancelledByPolicyReportsNothingElse() async throws {
        let logs = try await repeatScenario { log in
            let web = self.recorder(log)
            web.actionPolicy = { $0?.path() == "/page/cancelled" ? .cancel : .allow }
            log.mark("cancelled with nothing committed")
            web.load(self.server.url("/page/cancelled"))
            try await self.wait("the policy is asked") { log.count("decideAction") == 1 }
            try await self.settle(log)
            log.mark("commit A")
            web.load(self.server.url("/page/a"))
            try await self.wait("A finishes") { log.has("didFinish") }
            try await self.settle(log)
            log.mark("cancelled over a committed page")
            web.load(self.server.url("/page/cancelled"))
            try await self.wait("the policy is asked") { log.count("decideAction") == 3 }
            try await self.settle(log)
        }
        // A policy cancel gets no didStartProvisional and no terminal callback, though load() returned a
        // navigation. KVO `url` goes back (nil, or the committed page) and `isLoading` turns false.
        assertOrder(logs, [
            "-- cancelled with nothing committed",
            "url =/page/cancelled loading @load",
            "isLoading =true @load",
            "load -> #1",
            "decideAction =/page/cancelled cancel /page/cancelled",
            "url =nil",
            "isLoading =false",
            "-- commit A",
            "url =/page/a loading @load",
            "isLoading =true @load",
            "load -> #2",
            "decideAction =/page/a /page/a",
            "didStartProvisional #2 /page/a",
            "decideResponse =allow /page/a",
            "didCommit #2 /page/a",
            "isLoading =false",
            "didFinish #2 /page/a",
            "-- cancelled over a committed page",
            "url =/page/cancelled loading @load",
            "isLoading =true @load",
            "load -> #3",
            "decideAction =/page/cancelled cancel /page/cancelled",
            "url =/page/a",
            "isLoading =false",
        ], floating: [
            Self.float("title ='Page a'", after: "didCommit #2 /page/a", before: "-- cancelled over a committed page"),
        ])
    }

    // MARK: W12 The content process dies during a load

    func testAProcessDeathDuringALoad() async throws {
        let logs = try await repeatScenario { log in
            log.mark("nothing committed")
            let first = self.recorder(log)
            first.load(self.server.url("/slow-page?w12a"))
            try await self.wait("the first load is held") {
                self.server.isHolding("slow-w12a") && log.has("decideResponse") && first.processID > 0
            }
            log.mark("kill")
            XCTAssertEqual(kill(first.processID, SIGKILL), 0)
            try await self.wait("the crash is reported") { log.has("webContentProcessDidTerminate") && !first.webView.isLoading }
            try await self.settle(log)
            self.server.release("slow-w12a")

            log.mark("a page committed before")
            let second = self.recorder(log)
            second.load(self.server.url("/page/a"))
            try await self.wait("A finishes") { log.has("didFinish") }
            try await self.settle(log)
            second.load(self.server.url("/slow-page?w12b"))
            try await self.wait("the second load is held") {
                self.server.isHolding("slow-w12b") && log.count("decideResponse") == 3 && second.processID > 0
            }
            log.mark("kill")
            XCTAssertEqual(kill(second.processID, SIGKILL), 0)
            try await self.wait("the crash is reported") {
                log.count("webContentProcessDidTerminate") == 2 && !second.webView.isLoading
            }
            try await self.settle(log)
            self.server.release("slow-w12b")
        }
        // Killing the content process with a provisional load sends only webContentProcessDidTerminate, then
        // KVO `url` nil and `isLoading` false (and `title` '' once a page had committed). The in-flight
        // navigation gets no didFailProvisional or didFail, in either case.
        assertOrder(logs, [
            "-- nothing committed",
            "url =/slow-page?w12a loading @load",
            "isLoading =true @load",
            "load -> #1",
            "decideAction =/slow-page?w12a /slow-page?w12a",
            "didStartProvisional #1 /slow-page?w12a",
            "decideResponse =allow /slow-page?w12a",
            "-- kill",
            "webContentProcessDidTerminate /slow-page?w12a",
            "url =nil",
            "isLoading =false",
            "-- a page committed before",
            "url =/page/a loading @load",
            "isLoading =true @load",
            "load -> #2",
            "decideAction =/page/a /page/a",
            "didStartProvisional #2 /page/a",
            "decideResponse =allow /page/a",
            "didCommit #2 /page/a",
            "isLoading =false",
            "didFinish #2 /page/a",
            "url =/slow-page?w12b loading @load",
            "isLoading =true @load",
            "load -> #3",
            "decideAction =/slow-page?w12b /slow-page?w12b",
            "didStartProvisional #3 /slow-page?w12b",
            "decideResponse =allow /slow-page?w12b",
            "-- kill",
            "webContentProcessDidTerminate /slow-page?w12b",
            "url =nil",
            "isLoading =false",
            "title =''",
        ], floating: [
            Self.float("title ='Page a'", after: "didCommit #2 /page/a", before: "load -> #3"),
        ])
    }

    // MARK: W13 The title across a commit

    func testTitleAcrossACommit() async throws {
        let logs = try await repeatScenario { log in
            let web = self.recorder(log)
            web.load(self.server.url("/page/a"))
            try await self.wait("A finishes") { log.count("didFinish") == 1 }
            try await self.settle(log)
            log.mark("navigate to B")
            web.load(self.server.url("/page/b"))
            try await self.wait("B finishes") { log.count("didFinish") == 2 }
            try await self.settle(log)
        }
        // `title` turns '' just before didCommit (the navigation still provisional); the new title arrives after
        // didCommit, on either side of didFinish, so it floats. The first load from nothing has no '' step.
        assertOrder(logs, [
            "url =/page/a loading @load",
            "isLoading =true @load",
            "load -> #1",
            "decideAction =/page/a /page/a",
            "didStartProvisional #1 /page/a",
            "decideResponse =allow /page/a",
            "didCommit #1 /page/a",
            "isLoading =false",
            "didFinish #1 /page/a",
            "-- navigate to B",
            "url =/page/b loading @load",
            "isLoading =true @load",
            "load -> #2",
            "decideAction =/page/b /page/b",
            "didStartProvisional #2 /page/b",
            "decideResponse =allow /page/b",
            "title =''",
            "didCommit #2 /page/b",
            "isLoading =false",
            "didFinish #2 /page/b",
        ], floating: [
            Self.float("title ='Page a'", after: "didCommit #1 /page/a", before: "-- navigate to B"),
            Self.float("title ='Page b'", after: "didCommit #2 /page/b"),
        ])
    }

    // MARK: W14 A prompt from the leaving page

    func testAPromptFromTheLeavingPage() async throws {
        let logs = try await repeatScenario { log in
            let web = self.recorder(log)
            let leaving = "window.addEventListener('pagehide', () => { webkit.messageHandlers.probe.postMessage('pagehide'); alert('leaving'); }); 0"
            log.mark("cross-site: 127.0.0.1 to localhost")
            web.load(self.server.url("/page/a"))
            try await self.wait("A finishes") { log.count("didFinish") == 1 }
            _ = try await web.webView.evaluateJavaScript(leaving)
            try await self.settle(log)
            web.load(URL(string: "http://localhost:\(self.server.port)/page/b")!)
            try await self.wait("B finishes") { log.count("didFinish") == 2 }
            try await self.settle(log)
            log.mark("same-site: 127.0.0.1 to 127.0.0.1")
            web.load(self.server.url("/page/c"))
            try await self.wait("C finishes") { log.count("didFinish") == 3 }
            _ = try await web.webView.evaluateJavaScript(leaving)
            try await self.settle(log)
            web.load(self.server.url("/page/d"))
            try await self.wait("D finishes") { log.count("didFinish") == 4 }
            try await self.settle(log)
        }
        // alert() in pagehide never reaches the UI delegate. A script message posted there arrives before the next
        // page's didCommit on the same site (one process) but after it across sites (the old process): after
        // didCommit in every run, on either side of didFinish, so it floats in that window.
        assertOrder(logs, [
            "-- cross-site: 127.0.0.1 to localhost",
            "url =/page/a loading @load",
            "isLoading =true @load",
            "load -> #1",
            "decideAction =/page/a /page/a",
            "didStartProvisional #1 /page/a",
            "decideResponse =allow /page/a",
            "didCommit #1 /page/a",
            "isLoading =false",
            "didFinish #1 /page/a",
            "url =//localhost/page/b loading @load",
            "isLoading =true @load",
            "load -> #2",
            "decideAction =//localhost/page/b //localhost/page/b",
            "didStartProvisional #2 //localhost/page/b",
            "decideResponse =allow //localhost/page/b",
            "title =''",
            "didCommit #2 //localhost/page/b",
            "isLoading =false",
            "didFinish #2 //localhost/page/b",
            "-- same-site: 127.0.0.1 to 127.0.0.1",
            "url =/page/c loading @load",
            "isLoading =true @load",
            "load -> #3",
            "decideAction =/page/c /page/c",
            "didStartProvisional #3 /page/c",
            "decideResponse =allow /page/c",
            "title =''",
            "didCommit #3 /page/c",
            "isLoading =false",
            "didFinish #3 /page/c",
            "url =/page/d loading @load",
            "isLoading =true @load",
            "load -> #4",
            "decideAction =/page/d /page/d",
            "didStartProvisional #4 /page/d",
            "decideResponse =allow /page/d",
            "scriptMessage =pagehide /page/d",
            "title =''",
            "didCommit #4 /page/d",
            "isLoading =false",
            "didFinish #4 /page/d",
        ], floating: [
            Self.float("title ='Page a'", after: "didCommit #1 /page/a", before: "load -> #2"),
            Self.float("title ='Page b'", after: "didCommit #2 //localhost/page/b", before: "-- same-site: 127.0.0.1 to 127.0.0.1"),
            Self.float("scriptMessage =pagehide //localhost/page/b", after: "didCommit #2 //localhost/page/b", before: "-- same-site: 127.0.0.1 to 127.0.0.1"),
            Self.float("title ='Page c'", after: "didCommit #3 /page/c", before: "load -> #4"),
            Self.float("title ='Page d'", after: "didCommit #4 /page/d"),
        ])
    }

    // MARK: W15 A page-initiated navigation

    func testPageInitiatedNavigationStartsWithAnUnknownNavigation() async throws {
        let logs = try await repeatScenario { log in
            let web = self.recorder(log)
            web.load(self.server.url("/page/a"))
            try await self.wait("A finishes") { log.count("didFinish") == 1 }
            try await self.settle(log)
            log.mark("page sets location.href")
            _ = try await web.webView.evaluateJavaScript("setTimeout(() => { location.href = '/slow-page?w15' }, 0); 0")
            try await self.wait("the page's navigation is held") {
                self.server.isHolding("slow-w15") && log.count("didStartProvisional") == 2
            }
            try await self.settle(log)
            log.mark("release")
            self.server.release("slow-w15")
            try await self.wait("the slow page finishes") { log.count("didFinish") == 2 }
            try await self.settle(log)
        }
        // The page's navigation asks the action policy, moves KVO `url` (already loading) and `isLoading`,
        // and only then starts with a navigation no shell call returned (#2).
        assertOrder(logs, [
            "url =/page/a loading @load",
            "isLoading =true @load",
            "load -> #1",
            "decideAction =/page/a /page/a",
            "didStartProvisional #1 /page/a",
            "decideResponse =allow /page/a",
            "didCommit #1 /page/a",
            "isLoading =false",
            "didFinish #1 /page/a",
            "-- page sets location.href",
            "decideAction =/slow-page?w15 /page/a",
            "url =/slow-page?w15 loading",
            "isLoading =true",
            "didStartProvisional #2 /slow-page?w15",
            "decideResponse =allow /slow-page?w15",
            "-- release",
            "title =''",
            "didCommit #2 /slow-page?w15",
            "isLoading =false",
            "didFinish #2 /slow-page?w15",
        ], floating: [
            Self.float("title ='Page a'", after: "didCommit #1 /page/a", before: "-- page sets location.href"),
            Self.float("title ='Slow w15'", after: "didCommit #2 /slow-page?w15"),
        ])
    }

    // MARK: W16 A failure after commit

    func testAFailureAfterCommit() async throws {
        let logs = try await repeatScenario { log in
            let web = self.recorder(log)
            web.load(self.server.url("/broken-page?w16"))
            try await self.wait("the page commits") { self.server.isHolding("broken-w16") && log.has("didCommit") }
            try await self.settle(log)
            log.mark("connection closes short")
            self.server.release("broken-w16")
            try await self.wait("the navigation ends") { log.has("didFail") || log.has("didFinish") }
            try await self.settle(log)
        }
        // A body cut short after commit ends with didFail NSURLErrorDomain -1005 (connection lost), after
        // `isLoading` turned false, and no didFinish.
        assertOrder(logs, [
            "url =/broken-page?w16 loading @load",
            "isLoading =true @load",
            "load -> #1",
            "decideAction =/broken-page?w16 /broken-page?w16",
            "didStartProvisional #1 /broken-page?w16",
            "decideResponse =allow /broken-page?w16",
            "didCommit #1 /broken-page?w16",
            "-- connection closes short",
            "isLoading =false",
            "didFail #1 /broken-page?w16 !NSURLErrorDomain -1005",
        ], floating: [
            Self.float("title ='Broken w16'", after: "didCommit #1 /broken-page?w16", before: "-- connection closes short"),
        ])
    }

    // MARK: W17 Navigations that start while the page still loads

    func testAPageNavigatesWhileItIsStillLoading() async throws {
        let logs = try await repeatScenario { log in
            let web = self.recorder(log)
            web.logsDetails = true
            log.mark("location.href while loading")
            web.load(self.server.url("/loading-page?mode=nav&key=w17"))
            try await self.wait("the target is held") {
                self.server.isHolding("slow-w17") && log.count("didStartProvisional") == 2
            }
            try await self.settle(log)
            log.mark("release")
            self.server.release("slow-w17")
            self.server.release("slow-w17-img")
            try await self.wait("the target finishes") { log.has("didFinish") }
            try await self.settle(log)

            log.mark("pushState while loading")
            web.load(self.server.url("/loading-page?mode=push&key=w17p"))
            try await self.wait("the pushed URL shows") { web.webView.url?.path() == "/page/pushed-while-loading" }
            try await self.settle(log)
            log.mark("release the image")
            self.server.release("slow-w17p-img")
            try await self.wait("the page finishes") { log.count("didFinish") == 2 }
            try await self.settle(log)
        }
        // A navigation the page starts while it still loads asks the main-frame action policy (type other) first,
        // then moves KVO `url` (loading), then starts with an unknown navigation: W15's order, during a load. A
        // pushState while loading moves only KVO `url`, also with the view loading, and asks no policy.
        assertOrder(logs, [
            "-- location.href while loading",
            "url =/loading-page?mode=nav&key=w17 loading @load",
            "isLoading =true @load",
            "load -> #1",
            "decideAction =/loading-page?mode=nav&key=w17 type=other /loading-page?mode=nav&key=w17",
            "didStartProvisional #1 /loading-page?mode=nav&key=w17",
            "decideResponse =allow /loading-page?mode=nav&key=w17",
            "didCommit #1 =url=/loading-page?mode=nav&key=w17 item=/loading-page?mode=nav&key=w17 /loading-page?mode=nav&key=w17",
            "decideAction =/slow-page?w17 type=other /loading-page?mode=nav&key=w17",
            "url =/slow-page?w17 loading",
            "didStartProvisional #2 /slow-page?w17",
            "decideResponse =allow /slow-page?w17",
            "-- release",
            "title =''",
            "didCommit #2 =url=/slow-page?w17 item=/slow-page?w17 /slow-page?w17",
            "isLoading =false",
            "didFinish #2 /slow-page?w17",
            "-- pushState while loading",
            "url =/loading-page?mode=push&key=w17p loading @load",
            "isLoading =true @load",
            "load -> #3",
            "decideAction =/loading-page?mode=push&key=w17p type=other /loading-page?mode=push&key=w17p",
            "didStartProvisional #3 /loading-page?mode=push&key=w17p",
            "decideResponse =allow /loading-page?mode=push&key=w17p",
            "title =''",
            "didCommit #3 =url=/loading-page?mode=push&key=w17p item=/loading-page?mode=push&key=w17p /loading-page?mode=push&key=w17p",
            "url =/page/pushed-while-loading loading",
            "-- release the image",
            "isLoading =false",
            "didFinish #3 /page/pushed-while-loading",
        ], floating: [
            Self.float("title ='Loading w17'", after: "didCommit #1 =url=/loading-page?mode=nav&key=w17 item=/loading-page?mode=nav&key=w17 /loading-page?mode=nav&key=w17", before: "-- release"),
            Self.float("title ='Slow w17'", after: "didCommit #2 =url=/slow-page?w17 item=/slow-page?w17 /slow-page?w17", before: "-- pushState while loading"),
            Self.float("title ='Loading w17p'", after: "didCommit #3 =url=/loading-page?mode=push&key=w17p item=/loading-page?mode=push&key=w17p /loading-page?mode=push&key=w17p", before: "-- release the image"),
        ])
    }

    // MARK: W18 Back to a same-document entry

    func testGoBackToASameDocumentEntry() async throws {
        let logs = try await repeatScenario { log in
            let web = self.recorder(log)
            web.logsDetails = true
            web.load(self.server.url("/page/a"))
            try await self.wait("A finishes") { log.has("didFinish") }
            try await self.settle(log)
            log.mark("pushState")
            _ = try await web.webView.evaluateJavaScript("history.pushState({}, '', '/page/pushed'); 0")
            try await self.settle(log)
            log.mark("goBack")
            web.goBack()
            log.mark("isLoading after goBack returned: \(web.webView.isLoading)")
            try await self.settle(log)
            log.mark("url now \(NavigationRecorder.describe(web.webView.url))")
        }
        // goBack to a same-document entry returns a navigation (#2) that no callback ever names and asks no
        // policy; KVO `url` (to the entry, loading) and `isLoading` true fire inside the call, `isLoading` is still
        // true when it returns, and turns false later with no delegate callback. The URL stays on the entry.
        assertOrder(logs, [
            "url =/page/a loading @load",
            "isLoading =true @load",
            "load -> #1",
            "decideAction =/page/a type=other /page/a",
            "didStartProvisional #1 /page/a",
            "decideResponse =allow /page/a",
            "didCommit #1 =url=/page/a item=/page/a /page/a",
            "isLoading =false",
            "didFinish #1 /page/a",
            "-- pushState",
            "url =/page/pushed",
            "-- goBack",
            "url =/page/a loading @goBack",
            "isLoading =true @goBack",
            "goBack -> #2",
            "-- isLoading after goBack returned: true",
            "isLoading =false",
            "-- url now /page/a",
        ], floating: [
            Self.float("title ='Page a'", after: "didCommit #1 =url=/page/a item=/page/a /page/a", before: "-- pushState"),
        ])
    }

    // MARK: W19 The URL at commit when a shell load was just issued

    func testTheURLAtCommitWhenAShellLoadWasJustIssued() async throws {
        let logs = try await repeatScenario(runs: 1) { log in
            for attempt in 1...10 {
                log.mark("inside A's response policy, attempt \(attempt)")
                let web = self.recorder(log)
                web.logsDetails = true
                let key = "w19a\(attempt)"
                let target = self.server.url("/page/b\(attempt)")
                web.afterResponseAnswered = { [weak web] url in
                    guard url?.query() == key else { return }
                    web?.load(target)
                }
                web.load(self.server.url("/slow-page?\(key)"))
                try await self.wait("B finishes") { log.finished(target) }
                self.server.release("slow-\(key)")
                try await self.settle(log)
                web.close()

                log.mark("same turn as A's release, attempt \(attempt)")
                let second = self.recorder(log)
                second.logsDetails = true
                let key2 = "w19b\(attempt)"
                let held = self.server.url("/slow-page?\(key2)")
                let last = self.server.url("/page/c\(attempt)")
                second.load(held)
                try await self.wait("A is held") {
                    self.server.isHolding("slow-\(key2)")
                        && log.entries.contains { $0.name == "decideResponse" && $0.path == NavigationRecorder.describe(held) }
                }
                self.server.release("slow-\(key2)")
                second.load(last)
                try await self.wait("the last load finishes") { log.finished(last) }
                try await self.settle(log)
                second.close()
            }
        }
        // Inside A's response policy, load(B) always cancels A (-999) and A never commits. Released in the
        // same turn as load(C), A sometimes still commits (1 of 10 in the first measurement) and then
        // `webView.url` already names C while `backForwardList.currentItem` names A. Which one happens is
        // timing, so this asserts what holds in both: every commit's back-forward item is the URL its own
        // navigation started for, and A never commits from inside its response policy.
        for log in logs {
            var started: [Int: String] = [:]
            var section = ""
            for entry in log.entries {
                if entry.name.hasPrefix("-- ") { section = entry.name }
                if entry.name == "didStartProvisional", let number = entry.navigation { started[number] = entry.path }
                guard entry.name == "didCommit", let number = entry.navigation, let value = entry.value,
                      let item = value.components(separatedBy: " item=").last else { continue }
                XCTAssertEqual(item, started[number], "the item at a commit names the page that committed\n\(log.text)")
                if section.contains("response policy") {
                    XCTAssertFalse(item.hasPrefix("/slow-page"), "A committed after load(B) inside its policy\n\(log.text)")
                }
            }
        }
    }

    // MARK: Running and checking

    private func recorder(_ log: NavigationLog) -> NavigationRecorder {
        let recorder = NavigationRecorder(log: log)
        recorders.append(recorder)
        return recorder
    }

    /// Runs the scenario `runs` times, each with fresh web views and a fresh non-persistent store,
    /// and returns each run's log.
    private func repeatScenario(runs: Int = journeySeedCount(of: 5), _ scenario: (NavigationLog) async throws -> Void) async throws -> [NavigationLog] {
        var logs: [NavigationLog] = []
        for _ in 0..<runs {
            let log = NavigationLog()
            do {
                try await scenario(log)
            } catch {
                XCTFail("the scenario stopped (\(error)); its log:\n\(log.text)")
                throw error
            }
            for recorder in recorders { recorder.close() }
            recorders = []
            logs.append(log)
        }
        return logs
    }

    /// An entry whose place against its neighbours is timing (the parsed title against the end of
    /// loading, say): it must come once after `after` and before `before` (or the end), and is then
    /// left out of the exact comparison.
    struct Floating {
        var entry: String
        var after: String
        var before: String?
    }

    static func float(_ entry: String, after: String, before: String? = nil) -> Floating {
        Floating(entry: entry, after: after, before: before)
    }

    /// The run's entries with each floating entry taken out, or why one is not where it may be.
    private func fixedEntries(_ log: NavigationLog, _ floating: [Floating]) -> (entries: [String], problems: [String]) {
        var entries = log.signatures
        var problems: [String] = []
        for spec in floating {
            guard let anchor = entries.firstIndex(of: spec.after) else {
                problems.append("no '\(spec.after)' for floating '\(spec.entry)'")
                continue
            }
            let end = spec.before.flatMap { before in entries[(anchor + 1)...].firstIndex(of: before) } ?? entries.endIndex
            if let before = spec.before, end == entries.endIndex {
                problems.append("no '\(before)' after '\(spec.after)'")
            }
            guard let found = entries[(anchor + 1)..<end].firstIndex(of: spec.entry) else {
                problems.append("'\(spec.entry)' is not between '\(spec.after)' and '\(spec.before ?? "the end")'")
                continue
            }
            entries.remove(at: found)
        }
        return (entries, problems)
    }

    /// Asserts that every run saw `expected`, entry for entry (progress left out), with each floating
    /// entry anywhere in its window. On a failure the message carries the run's whole log.
    private func assertOrder(_ logs: [NavigationLog], _ expected: [String], floating: [Floating] = [],
                             file: StaticString = #filePath, line: UInt = #line) {
        for (index, log) in logs.enumerated() {
            let (entries, problems) = fixedEntries(log, floating)
            guard entries != expected || !problems.isEmpty else { continue }
            XCTFail("""
                run \(index + 1) of \(logs.count) saw a different order. \(problems.joined(separator: "; "))
                Expected (floating entries left out):
                \(expected.joined(separator: "\n"))
                Observed (as a literal, floating entries left out):
                \(entries.map { "            \"\($0)\"," }.joined(separator: "\n"))
                Full log:
                \(log.text)
                """, file: file, line: line)
        }
    }

    /// Waits until the log has had no new entry (progress aside) for 300 ms.
    private func settle(_ log: NavigationLog) async throws {
        var last = log.signatures.count
        var quiet = 0
        try await wait("callbacks to stop") {
            let now = log.signatures.count
            if now == last { quiet += 1 } else { quiet = 0; last = now }
            return quiet >= 15
        }
    }

    // Wait timeouts count only time the Mac is awake (SuspendingClock), as ShellTestCase's do.
    private func wait(_ description: String, timeout: TimeInterval = 15,
                      file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool) async throws {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        while !condition() {
            if clock.now > deadline {
                XCTFail("timed out waiting for \(description)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

// MARK: - Recorder

/// One ordered log, shared by every web view of a scenario run, with one numbering of navigations.
@MainActor
final class NavigationLog {
    struct Entry {
        var name: String
        var navigation: Int?
        var path: String?
        var error: String?
        var inside: String?
        var value: String?

        var signature: String {
            var text = name
            if let navigation { text += " #\(navigation)" }
            if let value { text += " =\(value)" }
            if let path { text += " \(path)" }
            if let error { text += " !\(error)" }
            if let inside { text += " @\(inside)" }
            return text
        }
    }

    private(set) var entries: [Entry] = []
    private var numbers: [ObjectIdentifier: Int] = [:]
    /// Keeps every navigation seen alive so no identifier is reused for a later one.
    private var seen: [WKNavigation] = []

    func number(_ navigation: WKNavigation?) -> Int {
        guard let navigation else { return 0 }
        if let known = numbers[ObjectIdentifier(navigation)] { return known }
        seen.append(navigation)
        numbers[ObjectIdentifier(navigation)] = seen.count
        return seen.count
    }

    func append(_ entry: Entry) { entries.append(entry) }
    func mark(_ step: String) { entries.append(Entry(name: "-- \(step)")) }

    var signatures: [String] { entries.filter { $0.name != "estimatedProgress" }.map(\.signature) }
    var text: String { entries.map(\.signature).joined(separator: "\n") }
    func count(_ name: String) -> Int { entries.filter { $0.name == name }.count }
    func has(_ name: String) -> Bool { count(name) > 0 }
    func finished(_ url: URL) -> Bool {
        entries.contains { $0.name == "didFinish" && $0.path == NavigationRecorder.describe(url) }
    }
    var hasTerminal: Bool { has("didFinish") || has("didFail") || has("didFailProvisional") }
}

/// The navigation and UI delegate of a bare web view in a window that is never ordered in.
@MainActor
final class NavigationRecorder: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    let log: NavigationLog
    let webView: WKWebView
    let window: NSWindow
    var actionPolicy: (URL?) -> WKNavigationActionPolicy = { _ in .allow }
    /// Adds the action's navigation type to `decideAction` and both URLs to `didCommit`.
    var logsDetails = false
    /// Runs right after a response policy is answered, inside that callback.
    var afterResponseAnswered: ((URL?) -> Void)?
    /// Whether the response policy for a URL waits until the test answers it (`answerHeldResponse`).
    var holdsResponse: (URL?) -> Bool = { _ in false }
    private(set) var heldResponse: (@MainActor @Sendable (WKNavigationResponsePolicy) -> Void)?

    func answerHeldResponse(_ policy: WKNavigationResponsePolicy) {
        let answer = heldResponse
        heldResponse = nil
        answer?(policy)
    }
    private var inside: String?
    private var observations: [NSKeyValueObservation] = []
    private var downloads: [WKDownload] = []
    private let messages = MessageProxy()

    init(log: NavigationLog) {
        self.log = log
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(messages, name: "probe")
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        super.init()
        messages.recorder = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        func watch<Value>(_ name: String, _ keyPath: KeyPath<WKWebView, Value>, _ describe: @escaping @MainActor @Sendable (WKWebView) -> String) {
            observations.append(webView.observe(keyPath, options: []) { [weak self] webView, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.record(name, value: describe(webView), includePath: false)
                }
            })
        }
        // Whether the view already reports loading when `url` changes tells a navigation's start
        // from a same-document change.
        watch("url", \.url) { Self.describe($0.url) + ($0.isLoading ? " loading" : "") }
        watch("title", \.title) { "'\($0.title ?? "nil")'" }
        watch("isLoading", \.isLoading) { "\($0.isLoading)" }
        watch("estimatedProgress", \.estimatedProgress) { String(format: "%.2f", $0.estimatedProgress) }
        watch("hasOnlySecureContent", \.hasOnlySecureContent) { "\($0.hasOnlySecureContent)" }
    }

    var processID: pid_t { (webView.value(forKey: "_webProcessIdentifier") as? pid_t) ?? 0 }

    func close() {
        answerHeldResponse(.cancel)
        observations.forEach { $0.invalidate() }
        observations = []
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "probe")
        downloads.forEach { $0.cancel() }
        downloads = []
        window.contentView = nil
        window.close()
    }

    // MARK: Shell calls

    func load(_ url: URL) { shell("load") { webView.load(URLRequest(url: url)) } }
    func reload() { shell("reload") { webView.reload() } }
    func goBack() { shell("goBack") { webView.goBack() } }

    static func describe(_ type: WKNavigationType) -> String {
        switch type {
        case .linkActivated: "link"
        case .formSubmitted: "form"
        case .backForward: "backForward"
        case .reload: "reload"
        case .formResubmitted: "formResubmitted"
        case .other: "other"
        @unknown default: "unknown"
        }
    }

    func setInteractionState(_ state: Any?) {
        inside = "interactionState"
        webView.interactionState = state
        inside = nil
        log.append(.init(name: "interactionState set"))
    }

    private func shell(_ name: String, _ call: () -> WKNavigation?) {
        inside = name
        let navigation = call()
        inside = nil
        log.append(.init(name: "\(name) ->", navigation: log.number(navigation)))
    }

    // MARK: Recording

    static func describe(_ url: URL?) -> String {
        guard let url else { return "nil" }
        guard url.scheme == "http" else { return url.absoluteString }
        var text = url.host() == "127.0.0.1" ? "" : "//\(url.host() ?? "")"
        text += url.path()
        if let query = url.query() { text += "?" + query }
        if let fragment = url.fragment() { text += "#" + fragment }
        return text
    }

    private func record(_ name: String, navigation: WKNavigation?? = .none, error: Error? = nil,
                        value: String? = nil, includePath: Bool = true) {
        let number: Int? = switch navigation {
        case .none: nil
        case .some(let navigation): log.number(navigation)
        }
        let errorText = error.map { error -> String in
            let nsError = error as NSError
            return "\(nsError.domain) \(nsError.code)"
        }
        log.append(.init(name: name, navigation: number, path: includePath ? Self.describe(webView.url) : nil,
                         error: errorText, inside: inside, value: value))
    }

    fileprivate func recordMessage(_ body: Any) { record("scriptMessage", value: "\(body)") }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let policy = actionPolicy(navigationAction.request.url)
        var value = Self.describe(navigationAction.request.url) + (policy == .cancel ? " cancel" : "")
        if logsDetails {
            value += " type=\(Self.describe(navigationAction.navigationType))"
            value += navigationAction.targetFrame?.isMainFrame == false ? " subframe" : ""
        }
        record("decideAction", value: value)
        decisionHandler(policy)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        // As BrowserTab decides: a main-frame attachment, or a type the view cannot show, downloads.
        var policy = WKNavigationResponsePolicy.allow
        if navigationResponse.isForMainFrame {
            if let http = navigationResponse.response as? HTTPURLResponse,
               let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
               disposition.lowercased().trimmingCharacters(in: .whitespaces).hasPrefix("attachment") {
                policy = .download
            }
            if !navigationResponse.canShowMIMEType { policy = .download }
        }
        if holdsResponse(navigationResponse.response.url) {
            record("decideResponse", value: "held")
            heldResponse = decisionHandler
            return
        }
        record("decideResponse", value: policy == .download ? "download" : "allow")
        decisionHandler(policy)
        afterResponseAnswered?(navigationResponse.response.url)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        record("actionDidBecomeDownload", includePath: false)
        adopt(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        record("responseDidBecomeDownload", includePath: false)
        adopt(download)
    }

    private func adopt(_ download: WKDownload) {
        download.delegate = self
        downloads.append(download)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        record("didStartProvisional", navigation: navigation)
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        record("didReceiveServerRedirect", navigation: navigation)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        let item = logsDetails ? " item=\(Self.describe(webView.backForwardList.currentItem?.url))" : ""
        record("didCommit", navigation: navigation, value: logsDetails ? "url=\(Self.describe(webView.url))\(item)" : nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        record("didFinish", navigation: navigation)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        record("didFailProvisional", navigation: navigation, error: error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        record("didFail", navigation: navigation, error: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        record("webContentProcessDidTerminate")
    }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
        record("alert", value: "'\(message)' from \(Self.describe(frame.request.url))")
        completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) {
        record("confirm", value: "'\(message)'")
        completionHandler(false)
    }

    // MARK: WKDownloadDelegate

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        // No file is written: answering nil cancels the download.
        record("downloadDecideDestination", includePath: false)
        completionHandler(nil)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        record("downloadDidFail", error: error, includePath: false)
    }

    func downloadDidFinish(_ download: WKDownload) {
        record("downloadDidFinish", includePath: false)
    }
}

/// Forwards script messages without the user content controller keeping the recorder alive.
@MainActor
private final class MessageProxy: NSObject, WKScriptMessageHandler {
    weak var recorder: NavigationRecorder?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        recorder?.recordMessage(message.body)
    }
}
