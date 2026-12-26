// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonRuntime
import Testing

/// The event sequences the host sends for the WebKit callback orders `WebKitNavigationOrderTests`
/// measured (section 0 of docs/state-machines.md): the shell event, `issued`, then the KVO changes
/// WebKit raised inside the call, then the callbacks and KVO changes in the measured order. After
/// every event each replay checks the address, the surface and every `record` effect so far.
@Suite struct PageLifecycleReplayTests {
    struct Record: Equatable, CustomStringConvertible {
        var url: URL
        var title: String
        var description: String { "(\(url.path()), \(title))" }
    }

    /// Runs events one at a time, keeping the records emitted so far and the last effects.
    struct Replay {
        var state: PageState
        var records: [Record] = []
        var lastEffects: [PageEffect] = []

        init(_ state: PageState = PageLifecycle.initial) { self.state = state }

        mutating func send(_ event: PageEvent, address: URL?, surface: Surface = .page, records expected: [Record],
                           sourceLocation: SourceLocation = #_sourceLocation) {
            let (next, effects) = PageLifecycle.reduce(state, event)
            state = next
            lastEffects = effects
            for case .record(let url, let title) in effects { records.append(Record(url: url, title: title)) }
            #expect(PageLifecycle.addressURL(state) == address, "address after \(event)", sourceLocation: sourceLocation)
            #expect(PageLifecycle.surface(state) == surface, "surface after \(event)", sourceLocation: sourceLocation)
            #expect(records == expected, "records after \(event)", sourceLocation: sourceLocation)
        }
    }

    static let host = "http://fixture.test"
    static func url(_ path: String) -> URL { URL(string: host + path)! }
    let pageA = url("/page/a"), pageB = url("/page/b"), pageC = url("/page/c")
    func t(_ raw: UInt64) -> NavigationToken { NavigationToken(raw) }
    func doc(_ url: URL, _ title: String = "") -> Document { Fixture.document(url, title) }
    func rec(_ url: URL, _ title: String) -> Record { Record(url: url, title: title) }

    /// A shell load from the measured W8 order, `title` arriving after didFinish.
    func load(_ replay: inout Replay, _ url: URL, token: UInt64, title: String, records before: [Record],
              commitTitle: String = "") -> [Record] {
        let committedBefore = replay.state.committed?.url
        replay.send(.navigate(url, rememberedZoom: nil), address: url, records: before)
        replay.send(.issued(t(token)), address: url, records: before)
        replay.send(.urlChanged(url, loading: true), address: url, records: before)
        if committedBefore == nil { replay.send(.loadingChanged(true), address: url, records: before) }
        replay.send(.didStartProvisional(t(token), url: url), address: url, records: before)
        if committedBefore != nil { replay.send(.titleChanged("", loading: true), address: url, records: before) }
        let committed = before + [rec(url, commitTitle)]
        replay.send(.didCommit(t(token), document: doc(url, commitTitle), rememberedZoom: nil), address: url, records: committed)
        replay.send(.loadingChanged(false), address: url, records: committed)
        replay.send(.didFinish(t(token)), address: url, records: committed)
        let titled = committed + [rec(url, title)]
        replay.send(.titleChanged(title, loading: false), address: url, records: titled)
        #expect(replay.state.current == nil)
        return titled
    }

    // MARK: W6

    @Test("W6: a replaced navigation's late failure, -999 or 102, changes nothing", arguments: [
        PageFailure.Kind.cancelled, .interrupted,
    ])
    func replacedNavigation(code: PageFailure.Kind) {
        let slow = Self.url("/slow-page?w6")
        var replay = Replay()
        replay.send(.navigate(slow, rememberedZoom: nil), address: slow, records: [])
        replay.send(.issued(t(1)), address: slow, records: [])
        replay.send(.urlChanged(slow, loading: true), address: slow, records: [])
        replay.send(.loadingChanged(true), address: slow, records: [])
        replay.send(.didStartProvisional(t(1), url: slow), address: slow, records: [])
        replay.send(.navigate(pageB, rememberedZoom: nil), address: pageB, records: [])
        replay.send(.issued(t(2)), address: pageB, records: [])
        replay.send(.urlChanged(pageB, loading: true), address: pageB, records: [])
        #expect(replay.state.superseded == [t(1)])
        replay.send(.didFailProvisional(t(1), Fixture.failure(code)), address: pageB, records: [])
        #expect(replay.state.superseded.isEmpty)
        #expect(replay.state.overlay == .none)
        replay.send(.didStartProvisional(t(2), url: pageB), address: pageB, records: [])
        replay.send(.didCommit(t(2), document: doc(pageB), rememberedZoom: nil), address: pageB, records: [rec(pageB, "")])
        replay.send(.loadingChanged(false), address: pageB, records: [rec(pageB, "")])
        replay.send(.didFinish(t(2)), address: pageB, records: [rec(pageB, "")])
        replay.send(.titleChanged("Page b", loading: false), address: pageB, records: [rec(pageB, ""), rec(pageB, "Page b")])
    }

    // MARK: W7

    @Test("W7: a response that becomes a download; the host names the navigation when the policy answers")
    func becameDownload() {
        let file = Self.url("/download")
        var replay = Replay()
        replay.send(.navigate(file, rememberedZoom: nil), address: file, records: [])
        replay.send(.issued(t(1)), address: file, records: [])
        replay.send(.urlChanged(file, loading: true), address: file, records: [])
        replay.send(.loadingChanged(true), address: file, records: [])
        replay.send(.didStartProvisional(t(1), url: file), address: file, records: [])
        replay.send(.becameDownload(t(1), isWebApp: false), address: nil, records: [])
        #expect(replay.lastEffects == [.settleDownloadOnly])
        replay.send(.urlChanged(nil, loading: false), address: nil, records: [])
        replay.send(.loadingChanged(false), address: nil, records: [])
        replay.send(.didFailProvisional(t(1), Fixture.failure(.interrupted)), address: nil, records: [])
        #expect(replay.state.current == nil && replay.state.overlay == .none)
    }

    @Test("W7: a conversion that arrives after a newer navigation started changes nothing")
    func lateDownloadConversion() {
        let file = Self.url("/download")
        var replay = Replay()
        replay.send(.navigate(file, rememberedZoom: nil), address: file, records: [])
        replay.send(.issued(t(1)), address: file, records: [])
        replay.send(.didStartProvisional(t(1), url: file), address: file, records: [])
        replay.send(.didFailProvisional(t(1), Fixture.failure(.interrupted)), address: nil, records: [])
        replay.send(.navigate(pageB, rememberedZoom: nil), address: pageB, records: [])
        replay.send(.issued(t(2)), address: pageB, records: [])
        replay.send(.didStartProvisional(t(2), url: pageB), address: pageB, records: [])
        let before = replay.state
        replay.send(.becameDownload(t(1), isWebApp: true), address: pageB, records: [])
        #expect(replay.state == before && replay.lastEffects.isEmpty)
    }

    @Test("W7: a web app's first navigation that becomes a download shows no page")
    func webAppDownload() {
        let file = Self.url("/download")
        var replay = Replay()
        replay.send(.navigate(file, rememberedZoom: nil), address: file, records: [])
        replay.send(.issued(t(1)), address: file, records: [])
        replay.send(.didStartProvisional(t(1), url: file), address: file, records: [])
        replay.send(.becameDownload(t(1), isWebApp: true), address: nil, surface: .noPage, records: [])
        replay.send(.didFailProvisional(t(1), Fixture.failure(.interrupted)), address: nil, surface: .noPage, records: [])
    }

    // MARK: W8 and W13

    @Test("W8, W13: two loads; the title resets before the second commit and is recorded only for its own page")
    func twoLoads() {
        var replay = Replay()
        let first = load(&replay, pageA, token: 1, title: "Page a", records: [])
        let second = load(&replay, pageB, token: 2, title: "Page b", records: first)
        #expect(second == [rec(pageA, ""), rec(pageA, "Page a"), rec(pageB, ""), rec(pageB, "Page b")])
        #expect(replay.state.committed == doc(pageB, "Page b"))
    }

    // MARK: W9

    @Test("W9: pushState, replaceState and a fragment move the committed URL")
    func sameDocument() {
        var replay = Replay()
        var records = load(&replay, pageA, token: 1, title: "Page a", records: [])
        for path in ["/page/pushed", "/page/replaced", "/page/replaced#frag"] {
            let url = Self.url(path)
            records.append(rec(url, "Page a"))
            replay.send(.urlChanged(url, loading: false), address: url, records: records)
        }
        #expect(replay.state.commitCount == 1)
    }

    // MARK: W10

    @Test("W10: goBack and reload carry the navigation they returned")
    func backAndReload() {
        var replay = Replay()
        var records = load(&replay, pageA, token: 1, title: "Page a", records: [])
        records = load(&replay, pageB, token: 2, title: "Page b", records: records)

        replay.send(.goBack(to: pageA), address: pageA, records: records)
        #expect(replay.lastEffects == [.goBack, .redraw])
        replay.send(.issued(t(3)), address: pageA, records: records)
        replay.send(.urlChanged(pageA, loading: true), address: pageA, records: records)
        replay.send(.loadingChanged(true), address: pageA, records: records)
        replay.send(.didStartProvisional(t(3), url: pageA), address: pageA, records: records)
        replay.send(.titleChanged("", loading: true), address: pageA, records: records)
        records.append(rec(pageA, ""))
        replay.send(.didCommit(t(3), document: doc(pageA), rememberedZoom: nil), address: pageA, records: records)
        records.append(rec(pageA, "Page a"))
        replay.send(.titleChanged("Page a", loading: true), address: pageA, records: records)
        replay.send(.loadingChanged(false), address: pageA, records: records)
        replay.send(.didFinish(t(3)), address: pageA, records: records)

        replay.send(.reload, address: pageA, records: records)
        #expect(replay.lastEffects == [.reload, .redraw])
        replay.send(.issued(t(4)), address: pageA, records: records)
        replay.send(.loadingChanged(true), address: pageA, records: records)
        replay.send(.didStartProvisional(t(4), url: pageA), address: pageA, records: records)
        replay.send(.titleChanged("", loading: true), address: pageA, records: records)
        records.append(rec(pageA, ""))
        replay.send(.didCommit(t(4), document: doc(pageA), rememberedZoom: nil), address: pageA, records: records)
        replay.send(.loadingChanged(false), address: pageA, records: records)
        replay.send(.didFinish(t(4)), address: pageA, records: records)
        records.append(rec(pageA, "Page a"))
        replay.send(.titleChanged("Page a", loading: false), address: pageA, records: records)
        #expect(replay.state.current == nil && replay.state.commitCount == 4)
    }

    @Test("W10: a restore adopts the navigation WebKit starts")
    func restore() {
        var replay = Replay(Fixture.state(.noView(pending: pageA, restoresSession: true)))
        replay.send(.show(rememberedZoom: nil), address: pageA, records: [])
        #expect(replay.lastEffects == [.createWebView(initialZoom: nil), .restoreSession, .redraw])
        replay.send(.issued(nil), address: pageA, records: [])
        replay.send(.urlChanged(pageA, loading: true), address: pageA, records: [])
        replay.send(.loadingChanged(true), address: pageA, records: [])
        replay.send(.didStartProvisional(t(5), url: pageA), address: pageA, records: [])
        #expect(replay.state.current == Fixture.shell(pageA, 5, .provisional))
        replay.send(.didCommit(t(5), document: doc(pageA), rememberedZoom: nil), address: pageA, records: [rec(pageA, "")])
        replay.send(.loadingChanged(false), address: pageA, records: [rec(pageA, "")])
        replay.send(.didFinish(t(5)), address: pageA, records: [rec(pageA, "")])
        replay.send(.titleChanged("Page a", loading: false), address: pageA, records: [rec(pageA, ""), rec(pageA, "Page a")])
        #expect(replay.state.current == nil)
    }

    // MARK: W11

    @Test("W11: a load the policy cancels ends at loadingChanged(false), with nothing committed and over a page")
    func cancelledByPolicy() {
        let cancelled = Self.url("/page/cancelled")
        var replay = Replay()
        replay.send(.navigate(cancelled, rememberedZoom: nil), address: cancelled, records: [])
        replay.send(.issued(t(1)), address: cancelled, records: [])
        replay.send(.urlChanged(cancelled, loading: true), address: cancelled, records: [])
        replay.send(.loadingChanged(true), address: cancelled, records: [])
        replay.send(.urlChanged(nil, loading: false), address: cancelled, records: [])
        replay.send(.loadingChanged(false), address: nil, records: [])
        #expect(replay.state.current == nil)

        let records = load(&replay, pageA, token: 2, title: "Page a", records: [])
        replay.send(.navigate(cancelled, rememberedZoom: nil), address: cancelled, records: records)
        replay.send(.issued(t(3)), address: cancelled, records: records)
        replay.send(.urlChanged(cancelled, loading: true), address: cancelled, records: records)
        replay.send(.loadingChanged(true), address: cancelled, records: records)
        replay.send(.urlChanged(pageA, loading: false), address: cancelled, records: records)
        replay.send(.loadingChanged(false), address: pageA, records: records)
        #expect(replay.state.current == nil && replay.state.committed?.url == pageA)
    }

    // MARK: W12

    @Test("W12: a crash during the first load; Reload loads the lost target")
    func crashWithNothingCommitted() {
        let slow = Self.url("/slow-page?w12a")
        var replay = Replay()
        replay.send(.navigate(slow, rememberedZoom: nil), address: slow, records: [])
        replay.send(.issued(t(1)), address: slow, records: [])
        replay.send(.urlChanged(slow, loading: true), address: slow, records: [])
        replay.send(.loadingChanged(true), address: slow, records: [])
        replay.send(.didStartProvisional(t(1), url: slow), address: slow, records: [])
        replay.send(.processTerminated, address: nil, surface: .crashed, records: [])
        #expect(replay.lastEffects == [.dismissPrompts(.crash), .redraw])
        replay.send(.urlChanged(nil, loading: false), address: nil, surface: .crashed, records: [])
        replay.send(.loadingChanged(false), address: nil, surface: .crashed, records: [])
        replay.send(.reload, address: slow, records: [])
        #expect(replay.lastEffects == [.load(slow), .redraw])
    }

    @Test("W12: a crash during a load over a page; Reload reloads the page (D03)")
    func crashOverACommittedPage() {
        let slow = Self.url("/slow-page?w12b")
        var replay = Replay()
        let records = load(&replay, pageA, token: 2, title: "Page a", records: [])
        replay.send(.navigate(slow, rememberedZoom: nil), address: slow, records: records)
        replay.send(.issued(t(3)), address: slow, records: records)
        replay.send(.urlChanged(slow, loading: true), address: slow, records: records)
        replay.send(.didStartProvisional(t(3), url: slow), address: slow, records: records)
        replay.send(.processTerminated, address: pageA, surface: .crashed, records: records)
        replay.send(.urlChanged(nil, loading: false), address: pageA, surface: .crashed, records: records)
        replay.send(.loadingChanged(false), address: pageA, surface: .crashed, records: records)
        replay.send(.titleChanged("", loading: false), address: pageA, surface: .crashed, records: records)
        #expect(replay.state.committed == doc(pageA, "Page a"))
        replay.send(.reload, address: pageA, records: records)
        #expect(replay.lastEffects == [.reload, .redraw])
    }

    // MARK: W15

    @Test("W15: a page-initiated navigation leaves the address and the record on the committed page (D01, D02)")
    func pageInitiated() {
        let slow = Self.url("/slow-page?w15")
        var replay = Replay()
        var records = load(&replay, pageA, token: 1, title: "Page a", records: [])
        replay.send(.urlChanged(slow, loading: true), address: pageA, records: records)
        replay.send(.loadingChanged(true), address: pageA, records: records)
        replay.send(.didStartProvisional(t(2), url: slow), address: pageA, records: records)
        #expect(replay.state.current == Fixture.other(slow, 2, .provisional))
        replay.send(.titleChanged("", loading: true), address: pageA, records: records)
        #expect(replay.state.committed == doc(pageA, "Page a"))
        records.append(rec(slow, ""))
        replay.send(.didCommit(t(2), document: doc(slow), rememberedZoom: nil), address: slow, records: records)
        replay.send(.loadingChanged(false), address: slow, records: records)
        replay.send(.didFinish(t(2)), address: slow, records: records)
        records.append(rec(slow, "Slow w15"))
        replay.send(.titleChanged("Slow w15", loading: false), address: slow, records: records)
    }

    // MARK: W16

    @Test("W16: a failure after commit leaves the page showing")
    func failureAfterCommit() {
        let broken = Self.url("/broken-page?w16")
        var replay = Replay()
        replay.send(.navigate(broken, rememberedZoom: nil), address: broken, records: [])
        replay.send(.issued(t(1)), address: broken, records: [])
        replay.send(.urlChanged(broken, loading: true), address: broken, records: [])
        replay.send(.loadingChanged(true), address: broken, records: [])
        replay.send(.didStartProvisional(t(1), url: broken), address: broken, records: [])
        let records = [rec(broken, ""), rec(broken, "Broken w16")]
        replay.send(.didCommit(t(1), document: doc(broken), rememberedZoom: nil), address: broken, records: [records[0]])
        replay.send(.titleChanged("Broken w16", loading: true), address: broken, records: records)
        replay.send(.loadingChanged(false), address: broken, records: records)
        replay.send(.didFail(t(1), Fixture.failure(.other)), address: broken, records: records)
        #expect(replay.state.current == nil && replay.state.overlay == .none)
    }

    // MARK: D04

    @Test("D04: a blocked address stops the held load; a late commit of it still clears the error")
    func blockedDuringALoad() {
        let slow = Self.url("/slow-page?d04")
        let blocked = URL(string: "http://fixture.test:6000/")!
        let failure = Fixture.failure(.blocked, url: blocked)
        var replay = Replay()
        var records = load(&replay, pageA, token: 1, title: "Page a", records: [])
        replay.send(.navigate(slow, rememberedZoom: nil), address: slow, records: records)
        replay.send(.issued(t(2)), address: slow, records: records)
        replay.send(.urlChanged(slow, loading: true), address: slow, records: records)
        replay.send(.didStartProvisional(t(2), url: slow), address: slow, records: records)
        replay.send(.navigateBlocked(blocked, failure), address: blocked, surface: .failed, records: records)
        #expect(replay.lastEffects == [.stopLoading, .redraw])
        #expect(replay.state.superseded == [t(2)])
        // W13: the racing load's "" title arrives before its commit, while the view loads.
        replay.send(.titleChanged("", loading: true), address: blocked, surface: .failed, records: records)
        #expect(!replay.lastEffects.contains { if case .record(_, "") = $0 { true } else { false } })
        records.append(rec(slow, ""))
        replay.send(.didCommit(t(2), document: doc(slow), rememberedZoom: nil), address: slow, records: records)
        #expect(replay.state.overlay == .none)
        replay.send(.didFinish(t(2)), address: slow, records: records)
        #expect(replay.state.current == nil && replay.state.superseded.isEmpty)
    }

    @Test("W15, D04: a blocked address typed before a page-initiated navigation's start still stops it")
    func blockedBeforeAPageInitiatedStart() {
        let slow = Self.url("/slow-page?w15")
        let blocked = URL(string: "http://fixture.test:6000/")!
        var replay = Replay()
        var records = load(&replay, pageA, token: 1, title: "Page a", records: [])
        replay.send(.urlChanged(slow, loading: true), address: pageA, records: records)
        replay.send(.loadingChanged(true), address: pageA, records: records)
        replay.send(.navigateBlocked(blocked, Fixture.failure(.blocked, url: blocked)), address: blocked,
                    surface: .failed, records: records)
        #expect(replay.lastEffects.contains(.stopLoading))
        // If the navigation still races through, its commit wins (T30).
        replay.send(.didStartProvisional(t(2), url: slow), address: blocked, surface: .failed, records: records)
        records.append(rec(slow, ""))
        replay.send(.didCommit(t(2), document: doc(slow), rememberedZoom: nil), address: slow, records: records)
    }

    // MARK: W17

    @Test("W17: a navigation the page starts while it still loads keeps the address and the record")
    func pageNavigatesWhileLoading() {
        let page = Self.url("/loading-page?mode=nav")
        let slow = Self.url("/slow-page?w17")
        var replay = Replay()
        replay.send(.navigate(page, rememberedZoom: nil), address: page, records: [])
        replay.send(.issued(t(1)), address: page, records: [])
        replay.send(.urlChanged(page, loading: true), address: page, records: [])
        replay.send(.loadingChanged(true), address: page, records: [])
        replay.send(.didStartProvisional(t(1), url: page), address: page, records: [])
        var records = [rec(page, "")]
        replay.send(.didCommit(t(1), document: doc(page), rememberedZoom: nil), address: page, records: records)
        records.append(rec(page, "Loading w17"))
        replay.send(.titleChanged("Loading w17", loading: true), address: page, records: records)
        replay.send(.willStartNavigation(slow), address: page, records: records)
        replay.send(.urlChanged(slow, loading: true), address: page, records: records)
        replay.send(.didStartProvisional(t(2), url: slow), address: page, records: records)
        replay.send(.titleChanged("", loading: true), address: page, records: records)
        #expect(replay.state.committed == doc(page, "Loading w17"))
        records.append(rec(slow, ""))
        replay.send(.didCommit(t(2), document: doc(slow), rememberedZoom: nil), address: slow, records: records)
        replay.send(.loadingChanged(false), address: slow, records: records)
        replay.send(.didFinish(t(2)), address: slow, records: records)
        records.append(rec(slow, "Slow w17"))
        replay.send(.titleChanged("Slow w17", loading: false), address: slow, records: records)
        #expect(replay.state.current == nil)
    }

    @Test("W17: pushState while the page still loads is recorded")
    func pushStateWhileLoading() {
        let page = Self.url("/loading-page?mode=push")
        let pushed = Self.url("/page/pushed-while-loading")
        var replay = Replay()
        replay.send(.navigate(page, rememberedZoom: nil), address: page, records: [])
        replay.send(.issued(t(3)), address: page, records: [])
        replay.send(.urlChanged(page, loading: true), address: page, records: [])
        replay.send(.didStartProvisional(t(3), url: page), address: page, records: [])
        var records = [rec(page, "")]
        replay.send(.didCommit(t(3), document: doc(page), rememberedZoom: nil), address: page, records: records)
        records.append(rec(pushed, ""))
        replay.send(.urlChanged(pushed, loading: true), address: pushed, records: records)
        records.append(rec(pushed, "Loading w17p"))
        replay.send(.titleChanged("Loading w17p", loading: true), address: pushed, records: records)
        replay.send(.loadingChanged(false), address: pushed, records: records)
        replay.send(.didFinish(t(3)), address: pushed, records: records)
        #expect(replay.state.current == nil && replay.state.committed?.url == pushed)
    }

    // MARK: W18

    @Test("W18: back to a same-document entry ends with the entry committed and nothing in flight")
    func backToASameDocumentEntry() {
        let pushed = Self.url("/page/pushed")
        var replay = Replay()
        var records = load(&replay, pageA, token: 1, title: "Page a", records: [])
        records.append(rec(pushed, "Page a"))
        replay.send(.urlChanged(pushed, loading: false), address: pushed, records: records)
        replay.send(.goBack(to: pageA), address: pageA, records: records)
        replay.send(.issued(t(2)), address: pageA, records: records)
        // Raised inside goBack(), delivered after .issued.
        replay.send(.urlChanged(pageA, loading: true), address: pageA, records: records)
        replay.send(.loadingChanged(true), address: pageA, records: records)
        // No callback names #2. isLoading turns false later; the host then re-reads the URL (Part 3's rule).
        replay.send(.loadingChanged(false), address: pushed, records: records)
        records.append(rec(pageA, "Page a"))
        replay.send(.urlChanged(pageA, loading: false), address: pageA, records: records)
        #expect(replay.state.current == nil && replay.state.committed?.url == pageA)
    }

    // MARK: D15

    @Test("D15: a zoom chosen during the first load survives its commit and is remembered for the site")
    func zoomBeforeTheFirstCommit() {
        var replay = Replay()
        replay.send(.navigate(pageA, rememberedZoom: nil), address: pageA, records: [])
        replay.send(.issued(t(1)), address: pageA, records: [])
        replay.send(.zoom(1.5), address: pageA, records: [])
        #expect(replay.lastEffects == [.setZoom(1.5)])
        replay.send(.didStartProvisional(t(1), url: pageA), address: pageA, records: [])
        replay.send(.didCommit(t(1), document: doc(pageA), rememberedZoom: 1.2), address: pageA, records: [rec(pageA, "")])
        #expect(replay.state.zoom == 1.5)
        #expect(replay.lastEffects.contains(.rememberZoom(site: "http://fixture.test", zoom: 1.5)))
        #expect(!replay.lastEffects.contains { if case .setZoom = $0 { true } else { false } })
    }
}
