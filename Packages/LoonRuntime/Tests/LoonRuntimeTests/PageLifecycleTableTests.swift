// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonRuntime
import Testing

/// One test per row of machine 1's target transition table (docs/state-machines.md), named by its
/// row id: the row's "From" state, its event, and the exact next state and effects.
@Suite struct PageLifecycleTableTests {
    typealias F = Fixture
    let a = Fixture.a, b = Fixture.b, c = Fixture.c
    let pageA = Fixture.document(Fixture.a, "A")

    private func check(_ from: PageState, _ event: PageEvent, _ expected: PageState, _ effects: [PageEffect],
                       sourceLocation: SourceLocation = #_sourceLocation) {
        let (next, emitted) = PageLifecycle.reduce(from, event)
        #expect(next == expected, sourceLocation: sourceLocation)
        #expect(emitted == effects, sourceLocation: sourceLocation)
    }

    @Test("T1") func t1() {
        let from = F.state(.noView(pending: nil, restoresSession: false))
        check(from, .show(rememberedZoom: 1.5), from, [])
    }

    @Test("unloaded") func unloaded() {
        #expect(PageLifecycle.unloaded(pending: a, restoresSession: true)
            == F.state(.noView(pending: a, restoresSession: true)))
    }

    @Test("T2") func t2() {
        check(F.state(.noView(pending: a, restoresSession: false)), .show(rememberedZoom: 1.5),
              F.state(current: F.shell(a), zoom: 1.5), [.createWebView(initialZoom: 1.5), .load(a), .redraw])
        check(F.state(.noView(pending: a, restoresSession: true)), .show(rememberedZoom: nil),
              F.state(current: F.shell(a)), [.createWebView(initialZoom: nil), .restoreSession, .redraw])
    }

    @Test("T3") func t3() {
        let from = F.state(committed: pageA)
        check(from, .show(rememberedZoom: 2), from, [])
    }

    @Test("T4") func t4() {
        let from = F.state(.closed, committed: pageA)
        check(from, .navigate(b, rememberedZoom: nil), from, [])
        check(from, .didCommit(F.token(1), document: F.document(b, "B"), rememberedZoom: nil), from, [])
    }

    @Test("T5") func t5() {
        check(F.state(.noView(pending: nil, restoresSession: false), overlay: .failed(url: b, failure: F.failure(.blocked))),
              .navigate(a, rememberedZoom: 2),
              F.state(current: F.shell(a), zoom: 2), [.createWebView(initialZoom: 2), .load(a), .redraw])
    }

    @Test("T6") func t6() {
        check(F.state(committed: pageA, current: F.shell(b, 1, .provisional), overlay: .crashed(retry: a)),
              .navigate(c, rememberedZoom: nil),
              F.state(committed: pageA, current: F.shell(c), superseded: [1]), [.load(c), .redraw])
    }

    @Test("T7") func t7() {
        let failure = F.failure(.blocked, url: F.blocked)
        check(F.state(.noView(pending: nil, restoresSession: false)), .navigateBlocked(F.blocked, failure),
              F.state(.noView(pending: nil, restoresSession: false), overlay: .failed(url: F.blocked, failure: failure)),
              [.redraw])
    }

    @Test("T8") func t8() {
        let failure = F.failure(.blocked, url: F.blocked)
        check(F.state(committed: pageA, current: F.shell(b, 2, .provisional)), .navigateBlocked(F.blocked, failure),
              F.state(committed: pageA, superseded: [2], overlay: .failed(url: F.blocked, failure: failure)),
              [.stopLoading, .redraw])
    }

    @Test("T9") func t9() {
        let failure = F.failure(.blocked, url: F.blocked)
        check(F.state(committed: pageA), .navigateBlocked(F.blocked, failure),
              F.state(committed: pageA, overlay: .failed(url: F.blocked, failure: failure)), [.stopLoading, .redraw])
    }

    @Test("T10") func t10() {
        check(F.state(committed: pageA, overlay: .failed(url: b, failure: F.failure(.other))), .reload,
              F.state(committed: pageA, current: F.shell(b)), [.load(b), .redraw])
    }

    @Test("T11") func t11() {
        check(F.state(committed: pageA, overlay: .crashed(retry: a)), .reload,
              F.state(committed: pageA, current: F.shell(a)), [.reload, .redraw])
    }

    @Test("T12") func t12() {
        check(F.state(overlay: .crashed(retry: b)), .reload, F.state(current: F.shell(b)), [.load(b), .redraw])
    }

    @Test("T13") func t13() {
        let from = F.state(overlay: .crashed(retry: nil))
        check(from, .reload, from, [])
    }

    @Test("T14") func t14() {
        check(F.state(committed: pageA), .reload, F.state(committed: pageA, current: F.shell(a)), [.reload, .redraw])
        check(F.state(committed: pageA, current: F.other(b, 3), overlay: .noPage), .reload,
              F.state(committed: pageA, current: F.shell(a), superseded: [3], overlay: .noPage), [.reload, .redraw])
    }

    @Test("T15") func t15() {
        check(F.state(current: F.other(b, 1)), .reload, F.state(current: F.shell(b), superseded: [1]), [.load(b), .redraw])
    }

    @Test("T16") func t16() {
        let from = F.state(.noView(pending: a, restoresSession: false))
        check(from, .reload, from, [])
        // The error view of a blank tab retries exactly the failed URL (invariant 6), keeping a chosen zoom.
        let failure = F.failure(.blocked, url: F.blocked)
        check(F.state(.noView(pending: nil, restoresSession: false), overlay: .failed(url: b, failure: failure),
                      zoom: 1.5, chosenZoom: 1.5),
              .reload, F.state(current: F.shell(b), zoom: 1.5, chosenZoom: 1.5),
              [.createWebView(initialZoom: 1.5), .load(b), .redraw])
    }

    @Test("T17") func t17() {
        check(F.state(committed: pageA, overlay: .failed(url: b, failure: F.failure(.other))), .goBack(to: a),
              F.state(committed: pageA), [.redraw])
        let blank = Lifecycle.noView(pending: nil, restoresSession: false)
        check(F.state(blank, overlay: .failed(url: b, failure: F.failure(.blocked))), .goBack(to: a),
              F.state(blank), [.redraw])
    }

    @Test("T18") func t18() {
        check(F.state(committed: pageA, overlay: .crashed(retry: a)), .goBack(to: b),
              F.state(committed: pageA, current: F.shell(b)), [.goBack, .redraw])
        check(F.state(committed: pageA, current: F.shell(c, 4, .provisional)), .goForward(to: b),
              F.state(committed: pageA, current: F.shell(b), superseded: [4]), [.goForward, .redraw])
    }

    @Test("T19") func t19() {
        let from = F.state(committed: pageA, current: F.shell(b, 1, .provisional))
        check(from, .stop, from, [.stopLoading])
        // A page-initiated navigation may be loading before its start callback names it (W15).
        let idle = F.state(committed: pageA)
        check(idle, .stop, idle, [.stopLoading])
    }

    @Test("T20") func t20() {
        check(F.state(committed: pageA), .zoom(1.25), F.state(committed: pageA, zoom: 1.25),
              [.setZoom(1.25), .rememberZoom(site: "http://a.test", zoom: 1.25)])
        check(F.state(committed: pageA, zoom: 2), .zoom(1), F.state(committed: pageA),
              [.setZoom(1), .rememberZoom(site: "http://a.test", zoom: nil)])
    }

    @Test("T21") func t21() {
        check(F.state(current: F.shell(a, 1)), .zoom(1.5), F.state(current: F.shell(a, 1), zoom: 1.5, chosenZoom: 1.5),
              [.setZoom(1.5)])
    }

    @Test("T22") func t22() {
        check(F.state(.noView(pending: a, restoresSession: false)), .zoom(1.5),
              F.state(.noView(pending: a, restoresSession: false), zoom: 1.5, chosenZoom: 1.5), [])
    }

    @Test("T23") func t23() {
        check(F.state(current: F.shell(a)), .issued(F.token(3)), F.state(current: F.shell(a, 3)), [])
        check(F.state(current: F.shell(a)), .issued(nil), F.state(current: F.shell(a)), [])
    }

    @Test("T24") func t24() {
        check(F.state(current: F.shell(a, 1)), .didStartProvisional(F.token(1), url: a),
              F.state(current: F.shell(a, 1, .provisional)), [.redraw])
    }

    @Test("T25") func t25() {
        check(F.state(current: F.shell(a)), .didStartProvisional(F.token(5), url: a),
              F.state(current: F.shell(a, 5, .provisional)), [.redraw])
    }

    @Test("T26") func t26() {
        let from = F.state(current: F.shell(b, 2), superseded: [1])
        check(from, .didStartProvisional(F.token(1), url: a), from, [])
    }

    @Test("T27") func t27() {
        check(F.state(committed: pageA, overlay: .crashed(retry: a)), .didStartProvisional(F.token(4), url: b),
              F.state(committed: pageA, current: F.other(b, 4)), [.redraw])
        let failed = Overlay.failed(url: c, failure: F.failure(.other))
        check(F.state(committed: pageA, current: F.shell(c, 2, .provisional), overlay: failed),
              .didStartProvisional(F.token(4), url: b),
              F.state(committed: pageA, current: F.other(b, 4), superseded: [2], overlay: failed), [.redraw])
    }

    @Test("T28") func t28() {
        check(F.state(current: F.shell(a, 1, .provisional)), .didRedirect(F.token(1), url: c),
              F.state(current: F.shell(c, 1, .provisional)), [.redraw])
        // A redirect with no URL keeps the known target.
        check(F.state(committed: pageA, current: F.shell(b, 1, .provisional)), .didRedirect(F.token(1), url: nil),
              F.state(committed: pageA, current: F.shell(b, 1, .provisional)), [.redraw])
        // A shell navigation with no target leaves the committed page as the address.
        #expect(PageLifecycle.addressURL(F.state(committed: pageA, current: F.shell(nil, 1, .provisional))) == a)
    }

    @Test("T29") func t29() {
        let from = F.state(current: F.shell(a, 1, .provisional), superseded: [9])
        check(from, .didRedirect(F.token(9), url: c), from, [])
    }

    @Test("T30") func t30() {
        // The current navigation commits, with a remembered zoom.
        check(F.state(current: F.shell(a, 1, .provisional)),
              .didCommit(F.token(1), document: pageA, rememberedZoom: 1.5),
              F.state(committed: pageA, current: F.shell(a, 1, .committed), zoom: 1.5),
              [.setZoom(1.5), .dismissPrompts(.navigation), .record(url: a, title: "A"), .redraw])
        // A superseded navigation commits with nothing current: it becomes current and clears the overlay.
        let pageB = F.document(b, "B")
        check(F.state(committed: pageA, superseded: [2], overlay: .failed(url: F.blocked, failure: F.failure(.blocked))),
              .didCommit(F.token(2), document: pageB, rememberedZoom: nil),
              F.state(committed: pageB, commitCount: 2, current: F.other(b, 2, .committed)),
              [.dismissPrompts(.navigation), .record(url: b, title: "B"), .redraw])
        // A zoom chosen before the first commit wins and is remembered for the committing site.
        check(F.state(current: F.shell(a, 1, .provisional), zoom: 2, chosenZoom: 2),
              .didCommit(F.token(1), document: pageA, rememberedZoom: 1.5),
              F.state(committed: pageA, current: F.shell(a, 1, .committed), zoom: 2),
              [.rememberZoom(site: "http://a.test", zoom: 2), .dismissPrompts(.navigation),
               .record(url: a, title: "A"), .redraw])
        // Another navigation is current: it is kept.
        check(F.state(committed: pageA, current: F.shell(c, 3), zoom: 2),
              .didCommit(F.token(2), document: pageB, rememberedZoom: nil),
              F.state(committed: pageB, commitCount: 2, current: F.shell(c, 3)),
              [.setZoom(1), .dismissPrompts(.navigation), .record(url: b, title: "B"), .redraw])
        // The count saturates instead of trapping: reduce is total.
        check(F.state(committed: pageA, commitCount: .max), .didCommit(F.token(2), document: pageB, rememberedZoom: nil),
              F.state(committed: pageB, commitCount: .max, current: F.other(b, 2, .committed)),
              [.dismissPrompts(.navigation), .record(url: b, title: "B"), .redraw])
    }

    @Test("T31") func t31() {
        check(F.state(committed: pageA, current: F.shell(a, 1, .committed)), .didFinish(F.token(1)),
              F.state(committed: pageA), [.scheduleSessionSave, .redraw])
    }

    @Test("T32") func t32() {
        check(F.state(committed: pageA, current: F.shell(b, 3), superseded: [1, 2]), .didFinish(F.token(1)),
              F.state(committed: pageA, current: F.shell(b, 3), superseded: [2]), [])
    }

    @Test("T33") func t33() {
        for kind in [PageFailure.Kind.cancelled, .interrupted] {
            check(F.state(committed: pageA, current: F.shell(b, 1, .provisional)),
                  .didFailProvisional(F.token(1), F.failure(kind)), F.state(committed: pageA), [.redraw])
        }
    }

    @Test("T34") func t34() {
        let other = F.failure(.other)
        check(F.state(committed: pageA, current: F.shell(b, 1, .provisional)), .didFailProvisional(F.token(1), other),
              F.state(committed: pageA, overlay: .failed(url: b, failure: other)), [.redraw])
        let blocked = F.failure(.blocked, url: c)
        check(F.state(current: F.other(b, 1)), .didFailProvisional(F.token(1), blocked),
              F.state(overlay: .failed(url: c, failure: blocked)), [.redraw])
    }

    @Test("T35") func t35() {
        check(F.state(committed: pageA, current: F.shell(b, 1, .provisional)),
              .didFailProvisional(F.token(1), F.failure(.processTerminated)), F.state(committed: pageA), [])
    }

    @Test("T36") func t36() {
        let failed = Overlay.failed(url: c, failure: F.failure(.blocked))
        check(F.state(committed: pageA, current: F.shell(b, 2), superseded: [1], overlay: failed),
              .didFailProvisional(F.token(1), F.failure(.other)),
              F.state(committed: pageA, current: F.shell(b, 2), overlay: failed), [])
    }

    @Test("T37") func t37() {
        check(F.state(committed: pageA, current: F.shell(a, 1, .committed)), .didFail(F.token(1), F.failure(.other)),
              F.state(committed: pageA), [.redraw])
    }

    @Test("T38") func t38() {
        check(F.state(committed: pageA, current: F.shell(b, 2, .provisional)), .processTerminated,
              F.state(committed: pageA, superseded: [2], overlay: .crashed(retry: a), documentLost: true, lostTarget: a),
              [.dismissPrompts(.crash), .redraw])
        check(F.state(current: F.shell(b, 1, .provisional)), .processTerminated,
              F.state(superseded: [1], overlay: .crashed(retry: b), documentLost: true, lostTarget: b), [.dismissPrompts(.crash), .redraw])
    }

    @Test("T39") func t39() {
        check(F.state(current: F.shell(a, 1, .provisional)), .becameDownload(F.token(1), isWebApp: true),
              F.state(overlay: .noPage), [.settleDownloadOnly])
        check(F.state(current: F.shell(a, 1, .provisional)), .becameDownload(F.token(1), isWebApp: false),
              F.state(), [.settleDownloadOnly])
        // A conversion that names another navigation than the current one changes nothing.
        let newer = F.state(current: F.shell(b, 2, .provisional), superseded: [1])
        check(newer, .becameDownload(F.token(1), isWebApp: true), newer, [])
        let idle = F.state()
        check(idle, .becameDownload(F.token(1), isWebApp: true), idle, [])
    }

    @Test("T40") func t40() {
        let from = F.state(committed: pageA, current: F.shell(b, 1, .provisional))
        check(from, .becameDownload(F.token(1), isWebApp: true), from, [])
    }

    @Test("T41") func t41() {
        check(F.state(committed: pageA), .titleChanged("New", loading: false),
              F.state(committed: F.document(a, "New")), [.record(url: a, title: "New"), .redraw])
        check(F.state(committed: pageA, current: F.shell(a, 1, .committed)), .titleChanged("A", loading: true),
              F.state(committed: pageA, current: F.shell(a, 1, .committed)), [.redraw])
        check(F.state(committed: pageA, current: F.shell(a, 1, .committed)), .titleChanged("New", loading: true),
              F.state(committed: F.document(a, "New"), current: F.shell(a, 1, .committed)),
              [.record(url: a, title: "New"), .redraw])
    }

    @Test("T42") func t42() {
        for from in [F.state(), F.state(committed: pageA, current: F.shell(b, 1, .provisional)),
                     F.state(committed: pageA, current: F.shell(b)), F.state(committed: pageA, overlay: .crashed(retry: a))] {
            check(from, .titleChanged("", loading: true), from, [.redraw])
        }
        // Nothing current while the view loads: the title belongs to a navigation not reported yet.
        let idle = F.state(committed: pageA)
        check(idle, .titleChanged("", loading: true), idle, [.redraw])
        let failed = F.state(committed: pageA, superseded: [2], overlay: .failed(url: b, failure: F.failure(.blocked)))
        check(failed, .titleChanged("", loading: true), failed, [.redraw])
    }

    @Test("T43") func t43() {
        check(F.state(committed: pageA), .secureContentChanged(true),
              F.state(committed: F.document(a, "A", secure: true)), [.redraw])
    }

    @Test("T44") func t44() {
        check(F.state(committed: pageA), .urlChanged(b, loading: false),
              F.state(committed: F.document(b, "A")), [.record(url: b, title: "A"), .redraw])
        check(F.state(committed: pageA, current: F.shell(a, 1, .committed)), .urlChanged(b, loading: true),
              F.state(committed: F.document(b, "A"), current: F.shell(a, 1, .committed)),
              [.record(url: b, title: "A"), .redraw])
    }

    @Test("T44, while the committed document loads") func t44WhileLoading() {
        // pushState during the load: nothing announced, so it is the committed document's change (W17).
        let loading = F.state(committed: pageA, current: F.shell(a, 1, .committed))
        check(loading, .urlChanged(b, loading: true),
              F.state(committed: F.document(b, "A"), current: F.shell(a, 1, .committed)),
              [.record(url: b, title: "A"), .redraw])
        // The target the action policy just allowed is the page's new navigation, not a same-document change.
        let announced = F.state(committed: pageA, current: F.shell(a, 1, .committed), announced: b)
        check(announced, .urlChanged(b, loading: true), announced, [])
        // With nothing current and the view idle, the announced target is still not a same-document change.
        let idle = F.state(committed: pageA, announced: b)
        check(idle, .urlChanged(b, loading: false), idle, [])
        // Another URL while one is announced is still the document's own.
        check(announced, .urlChanged(c, loading: true),
              F.state(committed: F.document(c, "A"), current: F.shell(a, 1, .committed), announced: b),
              [.record(url: c, title: "A"), .redraw])
    }

    @Test("T45") func t45() {
        for from in [F.state(committed: pageA, current: F.shell(b, 1)), F.state(committed: pageA, current: F.other(b, 1))] {
            check(from, .urlChanged(b, loading: true), from, [])
        }
        let idle = F.state(committed: pageA)
        check(idle, .urlChanged(b, loading: true), idle, [])
    }

    @Test("T46") func t46() {
        let from = F.state(committed: pageA, overlay: .crashed(retry: a))
        check(from, .urlChanged(nil, loading: false), from, [])
    }

    @Test("T47") func t47() {
        check(F.state(committed: pageA, current: F.shell(b, 3)), .loadingChanged(false), F.state(committed: pageA), [.redraw])
        let provisional = F.state(committed: pageA, current: F.shell(b, 3, .provisional))
        check(provisional, .loadingChanged(false), provisional, [])
    }

    @Test("T48") func t48() {
        check(F.state(committed: pageA), .progressChanged(0.5), F.state(committed: pageA, progress: 0.5), [.redrawProgress])
    }

    @Test("T50") func t50() {
        check(F.state(committed: pageA, current: F.shell(a, 1, .committed)), .willStartNavigation(b),
              F.state(committed: pageA, current: F.shell(a, 1, .committed), announced: b), [])
        let blank = F.state(.noView(pending: nil, restoresSession: false))
        check(blank, .willStartNavigation(b), blank, [])
    }

    @Test("T51") func t51() {
        let from = F.state(committed: pageA, current: F.shell(a, 1, .committed), announced: b)
        check(from, .didStartProvisional(F.token(2), url: b),
              F.state(committed: pageA, current: F.other(b, 2), superseded: [1]), [.redraw])
        check(from, .loadingChanged(false), F.state(committed: pageA, current: F.shell(a, 1, .committed)), [])
        check(from, .processTerminated,
              F.state(committed: pageA, superseded: [1], overlay: .crashed(retry: a), documentLost: true, lostTarget: a),
              [.dismissPrompts(.crash), .redraw])
        check(from, .close, F.state(.closed, committed: pageA), [.dismissPrompts(.close), .stopLoading, .releaseWebView])
        // Superseded starts clear it too.
        let superseded = F.state(committed: pageA, current: F.shell(c, 3), superseded: [2], announced: b)
        check(superseded, .didStartProvisional(F.token(2), url: b),
              F.state(committed: pageA, current: F.shell(c, 3), superseded: [2]), [])
    }

    @Test("T52") func t52() {
        // A popup or an extension's blank tab goes live with no navigation.
        check(F.state(.noView(pending: nil, restoresSession: false)), .attachView(rememberedZoom: 1.5),
              F.state(zoom: 1.5), [.createWebView(initialZoom: 1.5)])
        check(F.state(.noView(pending: nil, restoresSession: false), zoom: 2, chosenZoom: 2), .attachView(rememberedZoom: 1.5),
              F.state(zoom: 2, chosenZoom: 2), [.createWebView(initialZoom: 2)])
        // With a pending address it is .show (T2).
        check(F.state(.noView(pending: a, restoresSession: false)), .attachView(rememberedZoom: nil),
              F.state(current: F.shell(a)), [.createWebView(initialZoom: nil), .load(a), .redraw])
        let live = F.state(committed: pageA)
        check(live, .attachView(rememberedZoom: 2), live, [])
    }

    @Test("T53") func t53() {
        // A crash, a typed address, and its start cancelled: the view is empty, so the crash view returns.
        var state = F.state(committed: pageA, current: F.shell(a, 1, .committed))
        for event: PageEvent in [.processTerminated, .navigate(b, rememberedZoom: nil), .issued(F.token(2)),
                                 .didStartProvisional(F.token(2), url: b)] {
            state = PageLifecycle.reduce(state, event).0
        }
        let (cancelled, effects) = PageLifecycle.reduce(state, .didFailProvisional(F.token(2), F.failure(.cancelled)))
        #expect(cancelled.overlay == .crashed(retry: a))
        #expect(effects.contains(.redraw))
        // Reload from the crash view, then Stop's cancelled start.
        let reloading = F.state(committed: pageA, current: F.shell(a, 3, .provisional), documentLost: true)
        check(reloading, .didFailProvisional(F.token(3), F.failure(.cancelled)),
              F.state(committed: pageA, overlay: .crashed(retry: a), documentLost: true), [.redraw])
        // Back or Forward from the crash view that ends with nothing committed (T47).
        let back = F.state(committed: pageA, current: F.shell(b, 4), documentLost: true)
        check(back, .loadingChanged(false), F.state(committed: pageA, overlay: .crashed(retry: a), documentLost: true), [.redraw])
        // Back dismissing an error over a lost document shows the crash view, not an empty page.
        let failedOverLost = F.state(committed: pageA, overlay: .failed(url: b, failure: F.failure(.other)), documentLost: true)
        check(failedOverLost, .goBack(to: a), F.state(committed: pageA, overlay: .crashed(retry: a), documentLost: true), [.redraw])
        // Nothing committed: the retry is the target that was lost.
        let first = F.state(current: F.shell(c, 5, .provisional), documentLost: true)
        check(first, .didFailProvisional(F.token(5), F.failure(.cancelled)),
              F.state(overlay: .crashed(retry: c), documentLost: true), [.redraw])
        // A first load crashes, a blocked address shows its error, Back dismisses it: Reload still has the
        // target the crash lost.
        var lost = F.state(current: F.shell(c, 6, .provisional))
        for event: PageEvent in [.processTerminated, .navigateBlocked(F.blocked, F.failure(.blocked, url: F.blocked)),
                                 .goBack(to: a)] {
            lost = PageLifecycle.reduce(lost, event).0
        }
        #expect(lost.overlay == .crashed(retry: c))
        #expect(PageLifecycle.reduce(lost, .reload).1.contains(.load(c)))
        // A commit clears it, and so does close.
        check(reloading, .didCommit(F.token(3), document: pageA, rememberedZoom: nil),
              F.state(committed: pageA, commitCount: 2, current: F.shell(a, 3, .committed)),
              [.dismissPrompts(.navigation), .record(url: a, title: "A"), .redraw])
        check(reloading, .close, F.state(.closed, committed: pageA), [.dismissPrompts(.close), .stopLoading, .releaseWebView])
    }

    @Test("T54") func t54() {
        // Another page of the site chose a zoom: this one follows without remembering it again.
        check(F.state(committed: pageA), .siteZoomChanged(1.5), F.state(committed: pageA, zoom: 1.5), [.setZoom(1.5)])
        check(F.state(committed: pageA, zoom: 2), .siteZoomChanged(nil), F.state(committed: pageA), [.setZoom(1)])
        // Before a commit or with no view it is ignored.
        let loading = F.state(current: F.shell(a, 1, .provisional))
        check(loading, .siteZoomChanged(1.5), loading, [])
        let unloaded = F.state(.noView(pending: a, restoresSession: false))
        check(unloaded, .siteZoomChanged(1.5), unloaded, [])
    }

    /// Intent: a page Loon shrinks to fit keeps the person's zoom apart from the fit, and only theirs is remembered.
    @Test("T56") func t56() {
        check(F.state(committed: pageA), .fit(0.93), F.state(committed: pageA, fit: 0.93), [.setZoom(0.93)])
        let fitted = F.state(committed: pageA, fit: 0.93)
        check(fitted, .fit(0.93), fitted, [])
        check(fitted, .fit(1), F.state(committed: pageA), [.setZoom(1)])
        // A zoom the person chose wins, here or on another page of the site, and drops the fit.
        check(fitted, .zoom(1.1), F.state(committed: pageA, zoom: 1.1),
              [.setZoom(1.1), .rememberZoom(site: "http://a.test", zoom: 1.1)])
        check(fitted, .siteZoomChanged(1.5), F.state(committed: pageA, zoom: 1.5), [.setZoom(1.5)])
        let chosen = F.state(committed: pageA, zoom: 1.1)
        check(chosen, .fit(0.93), chosen, [])
        // The next document starts at actual size, or at its site's zoom.
        check(F.state(committed: pageA, current: F.shell(b, 1, .provisional), fit: 0.93),
              .didCommit(F.token(1), document: F.document(b, "B"), rememberedZoom: nil),
              F.state(committed: F.document(b, "B"), commitCount: 2, current: F.shell(b, 1, .committed)),
              [.setZoom(1), .dismissPrompts(.navigation), .record(url: b, title: "B"), .redraw])
        // Before a commit there is nothing to fit.
        let loading = F.state(current: F.shell(a, 1, .provisional))
        check(loading, .fit(0.93), loading, [])
    }

    @Test("T49") func t49() {
        check(F.state(committed: pageA, current: F.shell(b, 1, .provisional), superseded: [2]), .close,
              F.state(.closed, committed: pageA, superseded: [2]), [.dismissPrompts(.close), .stopLoading, .releaseWebView])
        check(F.state(.noView(pending: a, restoresSession: false)), .close,
              F.state(.closed), [.dismissPrompts(.close), .stopLoading, .releaseWebView])
    }
}
