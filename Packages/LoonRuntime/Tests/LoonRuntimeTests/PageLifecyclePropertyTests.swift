// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore
import LoonRuntime
import Testing

/// Seeded random runs of the page lifecycle core, checking properties P1 to P13 after every event.
/// Two generators are mixed: fully arbitrary events (tokens from a pool of 6, URLs from a pool of 5
/// over 3 sites), and plausible WebKit runs built from the orders the replays pin. A failure names
/// the seed and the step; rerun one seed with `PageLifecyclePropertyTests.run(seed:)`.
@Suite struct PageLifecyclePropertyTests {
    static let seeds: [UInt64] = Array(1...100)
    static let steps = 200

    @Test("P1 to P13 hold for 100 seeds of 200 events", arguments: seeds)
    func properties(seed: UInt64) {
        Self.run(seed: seed)
    }

    static func run(seed: UInt64) {
        var generator = EventGenerator(seed: seed)
        var state = PageLifecycle.initial
        var history: [String] = []
        var pendingZoom: Double?
        for step in 0..<steps {
            let event = generator.next(after: state)
            let (next, effects) = PageLifecycle.reduce(state, event)
            history.append("\(step): \(event)")
            let failures = check(state, event, next, effects, pendingZoom: pendingZoom)
            if !failures.isEmpty {
                Issue.record("""
                    seed \(seed), step \(step): \(failures.joined(separator: "; "))
                    before: \(state)
                    after: \(next)
                    effects: \(effects)
                    last events:
                    \(history.suffix(12).joined(separator: "\n"))
                    """)
                return
            }
            // P9's bookkeeping: the last zoom chosen while nothing is committed waits for a commit.
            if case .zoom(let zoom) = event {
                pendingZoom = state.committed == nil && state.lifecycle != .closed ? zoom : nil
            }
            if case .didCommit = event, state.lifecycle == .live { pendingZoom = nil }
            state = next
        }
    }

    /// Every property for one step; each failure as a sentence.
    static func check(_ before: PageState, _ event: PageEvent, _ after: PageState, _ effects: [PageEffect],
                      pendingZoom: Double?) -> [String] {
        var failures: [String] = []
        let address = PageLifecycle.addressURL(after)
        // P1
        if case .failed(let url, _) = after.overlay, address != url {
            failures.append("P1: the failed URL \(String(describing: url)) is not the address \(String(describing: address))")
        }
        // P2
        for case .record(let url, _) in effects {
            switch event {
            case .didCommit, .titleChanged, .urlChanged: break
            default: failures.append("P2: \(event) emitted a record")
            }
            if url != after.committed?.url { failures.append("P2: record \(url) is not the committed URL") }
        }
        // P3
        if let current = after.current, current.initiator == .other,
           current.phase == .requested || current.phase == .provisional,
           let target = current.target, address == target {
            var failedURL: URL?
            if case .failed(let url, _) = after.overlay { failedURL = url }
            if target != after.committed?.url && target != failedURL {
                failures.append("P3: the address shows the uncommitted target \(target) of a navigation the shell did not issue")
            }
        }
        // P4
        if case .didCommit = event, before.lifecycle == .live {
            if after.overlay != .none { failures.append("P4: an overlay covers the committed page") }
            if after.commitCount != before.commitCount + 1 { failures.append("P4: the commit count did not grow by 1") }
        }
        // P5
        if before.lifecycle == .closed, after != before || !effects.isEmpty {
            failures.append("P5: a closed page changed or emitted effects")
        }
        // P6
        if after.superseded.count > PageLifecycle.supersededLimit { failures.append("P6: superseded holds \(after.superseded.count)") }
        if Set(after.superseded).count != after.superseded.count { failures.append("P6: superseded has duplicates") }
        if let token = after.current?.token, after.superseded.contains(token) {
            failures.append("P6: superseded holds the current token")
        }
        // P7
        let navigates = effects.contains {
            switch $0 {
            case .load, .reload, .goBack, .goForward, .restoreSession, .createWebView: true
            default: false
            }
        }
        if navigates {
            switch event {
            case .show, .attachView, .navigate, .reload, .goBack, .goForward: break
            default: failures.append("P7: \(event) started a navigation")
            }
        }
        // P8
        if before.lifecycle == .live {
            if case .didCommit = event, !effects.contains(.dismissPrompts(.navigation)) {
                failures.append("P8: a commit did not dismiss the page's prompts")
            }
            if case .processTerminated = event, !effects.contains(.dismissPrompts(.crash)) {
                failures.append("P8: a crash did not dismiss the page's prompts")
            }
        }
        if case .close = event, before.lifecycle != .closed, !effects.contains(.dismissPrompts(.close)) {
            failures.append("P8: the first close did not dismiss the page's prompts")
        }
        // P9
        if case .didCommit(_, let document, _) = event, before.lifecycle == .live, let zoom = pendingZoom {
            if after.zoom != zoom { failures.append("P9: the zoom chosen before the commit, \(zoom), became \(after.zoom)") }
            if let site = PageZoom.site(of: document.url),
               !effects.contains(.rememberZoom(site: site, zoom: zoom == 1 ? nil : zoom)) {
                failures.append("P9: the zoom chosen before the commit was not remembered for \(site)")
            }
        }
        // The approved plan for fitted pages: a fit is never saved as the site's zoom.
        for case .rememberZoom(_, let zoom) in effects where (zoom ?? 1) != after.zoom {
            failures.append("\(event) remembered \(zoom ?? 1), not the person's zoom \(after.zoom)")
        }
        // P11
        if case .titleChanged(_, loading: true) = event, before.current == nil,
           effects.contains(where: { if case .record = $0 { true } else { false } }) {
            failures.append("P11: a title that arrived while loading with nothing current was recorded")
        }
        // P12
        for case .record(let url, _) in effects where url == before.announced {
            if case .didCommit = event { continue }
            failures.append("P12: \(event) recorded the announced target \(url)")
        }
        // P13
        if after.lifecycle == .live, after.documentLost, after.current == nil, after.overlay == .none {
            failures.append("P13: a lost document shows as a page")
        }
        // P10
        if PageLifecycle.isLoading(after) != (after.current != nil) { failures.append("P10: isLoading disagrees with current") }
        if PageLifecycle.surface(after) != expectedSurface(after) { failures.append("P10: the surface disagrees with its definition") }
        return failures
    }

    /// The surface as the doc defines it, written out independently.
    static func expectedSurface(_ state: PageState) -> Surface {
        if case .closed = state.lifecycle { return .closed }
        if case .crashed = state.overlay { return .crashed }
        if case .failed = state.overlay { return .failed }
        if state.overlay == .noPage { return .noPage }
        if case .noView(nil, _) = state.lifecycle { return .start }
        return .page
    }
}

/// SplitMix64: a small deterministic generator, so a seed always replays the same run.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Events for the property runs: arbitrary ones and plausible WebKit runs, mixed.
struct EventGenerator {
    static let urls = [URL(string: "http://one.test/a")!, URL(string: "http://one.test/b")!,
                       URL(string: "http://two.test/c")!, URL(string: "https://three.test/d")!,
                       URL(string: "https://three.test/e")!]
    static let zooms: [Double] = [1, 0.9, 1.25, 1.5, 2]
    static let kinds: [PageFailure.Kind] = [.cancelled, .interrupted, .processTerminated, .blocked, .other]

    var random: SeededRandom
    var queued: [PageEvent] = []
    /// Plausible runs take fresh tokens, so they never collide with the arbitrary pool (1 to 6).
    var nextToken: UInt64 = 100

    init(seed: UInt64) { random = SeededRandom(seed: seed) }

    mutating func next(after state: PageState) -> PageEvent {
        if !queued.isEmpty { return queued.removeFirst() }
        if Int.random(in: 0..<2, using: &random) == 0 { return arbitrary() }
        queued = fragment(after: state)
        return queued.isEmpty ? arbitrary() : queued.removeFirst()
    }

    mutating func pick<T>(_ values: [T]) -> T { values[Int.random(in: 0..<values.count, using: &random)] }
    mutating func url() -> URL { pick(Self.urls) }
    mutating func optionalURL() -> URL? { Int.random(in: 0..<6, using: &random) == 0 ? nil : url() }
    mutating func token() -> NavigationToken? {
        let raw = UInt64.random(in: 0...6, using: &random)
        return raw == 0 ? nil : NavigationToken(raw)
    }
    mutating func zoom() -> Double? { Int.random(in: 0..<3, using: &random) == 0 ? nil : pick(Self.zooms) }
    mutating func bool() -> Bool { Bool.random(using: &random) }
    mutating func failure(_ kind: PageFailure.Kind? = nil) -> PageFailure {
        let kind = kind ?? pick(Self.kinds)
        return PageFailure(kind: kind, url: optionalURL(), code: -1, domain: "Synthetic", description: "\(kind)")
    }
    mutating func document(_ url: URL? = nil) -> Document {
        Document(url: url ?? self.url(), title: pick(["", "One", "Two"]), hasOnlySecureContent: bool())
    }
    mutating func fresh() -> NavigationToken {
        nextToken += 1
        return NavigationToken(nextToken)
    }

    /// Any event with any payload. Close is rare, so most runs spend their events on a live page.
    mutating func arbitrary() -> PageEvent {
        switch Int.random(in: 0..<25, using: &random) {
        case 0: bool() ? .show(rememberedZoom: zoom()) : .attachView(rememberedZoom: zoom())
        case 1: .navigate(url(), rememberedZoom: zoom())
        case 2: .navigateBlocked(url(), failure(.blocked))
        case 3: .reload
        case 4: .goBack(to: url())
        case 5: .goForward(to: url())
        case 6: .stop
        case 7: .zoom(pick(Self.zooms))
        case 8: Int.random(in: 0..<8, using: &random) == 0 ? .close : .stop
        case 9: .issued(token())
        case 10: .didStartProvisional(token(), url: optionalURL())
        case 11: .didRedirect(token(), url: optionalURL())
        case 12: .didCommit(token(), document: document(), rememberedZoom: zoom())
        case 13: .didFinish(token())
        case 14: .didFailProvisional(token(), failure())
        case 15: .didFail(token(), failure())
        case 16: .processTerminated
        case 17: .becameDownload(NavigationToken(UInt64.random(in: 1...6, using: &random)), isWebApp: bool())
        case 18: .titleChanged(pick(["", "One", "Two"]), loading: bool())
        case 19: .urlChanged(optionalURL(), loading: bool())
        case 20: .secureContentChanged(bool())
        case 21: .loadingChanged(bool())
        case 22: pick([.progressChanged(pick([0, 0.1, 0.5, 1])), .siteZoomChanged(zoom()), .fit(pick([1, 0.93, 0.8]))])
        case 23: Bool.random(using: &random) ? .willStartNavigation(url()) : .didStartProvisional(token(), url: optionalURL())
        default: .didCommit(token(), document: document(), rememberedZoom: zoom())
        }
    }

    /// A plausible run from the measured orders: the host's shell event, `issued`, then WebKit.
    mutating func fragment(after state: PageState) -> [PageEvent] {
        let target = url()
        let token = fresh()
        let committed = state.committed != nil
        let start: [PageEvent] = [.navigate(target, rememberedZoom: zoom()), .issued(token),
                                  .urlChanged(target, loading: true), .loadingChanged(true),
                                  .didStartProvisional(token, url: target)]
        let commit: [PageEvent] = (committed ? [.titleChanged("", loading: true)] : [])
            + [.didCommit(token, document: Document(url: target, title: "", hasOnlySecureContent: false), rememberedZoom: zoom())]
        let title = PageEvent.titleChanged(pick(["One", "Two"]), loading: false)
        switch Int.random(in: 0..<11, using: &random) {
        case 0:  // W8 a load that finishes
            return start + commit + [.loadingChanged(false), .didFinish(token), title]
        case 1:  // W6 a load replaced while provisional
            let second = fresh()
            let other = url()
            return start + [.navigate(other, rememberedZoom: nil), .issued(second), .urlChanged(other, loading: true),
                            .didFailProvisional(token, failure(pick([.cancelled, .interrupted]))),
                            .didStartProvisional(second, url: other),
                            .didCommit(second, document: Document(url: other, title: "", hasOnlySecureContent: false),
                                       rememberedZoom: nil),
                            .loadingChanged(false), .didFinish(second), title]
        case 2:  // W7 a download
            return start + [.becameDownload(token, isWebApp: bool()), .urlChanged(state.committed?.url, loading: false),
                            .loadingChanged(false), .didFailProvisional(token, failure(.interrupted))]
        case 3:  // W9 same-document changes
            return committed ? [.urlChanged(url(), loading: false), .urlChanged(url(), loading: false)] : []
        case 4:  // W11 a load the policy cancels
            return [.navigate(target, rememberedZoom: nil), .issued(token), .urlChanged(target, loading: true),
                    .loadingChanged(true), .urlChanged(state.committed?.url, loading: false), .loadingChanged(false)]
        case 5:  // W12 a crash mid-load, then the crash view's reload
            return start + [.processTerminated, .urlChanged(nil, loading: false), .loadingChanged(false)]
                + (committed ? [.titleChanged("", loading: false)] : []) + [.reload]
        case 6:  // W15, W17 a page-initiated navigation, announced by the action policy
            return [.willStartNavigation(target), .urlChanged(target, loading: true), .loadingChanged(true),
                    .didStartProvisional(token, url: target)]
                + commit + [.loadingChanged(false), .didFinish(token), title]
        case 7:  // W16 a failure after commit
            return start + commit + [.titleChanged(pick(["One", "Two"]), loading: true), .loadingChanged(false),
                                     .didFail(token, failure(.other))]
        case 8:  // D15 a zoom during the first load
            return start + [.zoom(pick(Self.zooms))] + commit + [.loadingChanged(false), .didFinish(token)]
        case 9:  // D04 a blocked address during a load whose commit races through
            return start + [.navigateBlocked(url(), failure(.blocked))] + commit + [.didFinish(token)]
        default:  // W10 back and reload
            let back = fresh()
            return [.goBack(to: target), .issued(back), .urlChanged(target, loading: true), .loadingChanged(true),
                    .didStartProvisional(back, url: target),
                    .didCommit(back, document: Document(url: target, title: "", hasOnlySecureContent: false),
                               rememberedZoom: nil),
                    .loadingChanged(false), .didFinish(back), .reload]
        }
    }
}
