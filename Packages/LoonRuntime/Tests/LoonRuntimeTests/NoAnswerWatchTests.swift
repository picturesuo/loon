// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonRuntime
import XCTest

/// Two rules for a page whose site never answers (docs/macos.md, "A site that never answers"), checked over every
/// order of the steps below up to `depth`, on the real page lifecycle and the real watch:
///
/// 1. A load with no answer shows the bar from the notice time until it answers, fails, is stopped or is replaced.
/// 2. Loon never ends a load that sends a form by itself.
///
/// The expected bar comes from the rule, kept apart from the watch: a wait starts when a load starts or is redirected,
/// and ends when the site answers or the load commits, fails, is stopped or ended.
final class NoAnswerWatchTests: XCTestCase {
    enum Step: CaseIterable {
        case typedA, typedB, engineStarts, link, sendForm, redirectSame, redirectC, answer, commit, fail, stop
        case notice, limit, staleNotice, staleLimit
    }

    struct Harness {
        var page = Fixture.state(committed: Fixture.document(Fixture.a))
        var watch = NoAnswerWatch()
        var answered: NavigationToken?
        var nextToken: UInt64 = 1
        var clocks: [UInt64] = []
        var sendsForm = false
        // The rule's own account of the wait.
        var waiting = false
        var noticed = false
        /// A shell load waits for the engine to name it.
        var unnamed = false

        mutating func reduce(_ event: PageEvent) {
            page = PageLifecycle.reduce(page, event).0
        }

        mutating func take(_ effect: NoAnswerWatch.Effect?) {
            if case .startClock(let clock) = effect { clocks.append(clock) }
        }

        mutating func follow() { take(watch.follow(page, answered: answered)) }

        mutating func newToken() -> NavigationToken {
            defer { nextToken += 1 }
            return NavigationToken(nextToken)
        }

        /// Runs `step` as the shell does; false when it cannot happen now.
        mutating func run(_ step: Step) -> Bool {
            let token = page.current?.token
            switch step {
            case .typedA, .typedB:
                reduce(.navigate(step == .typedA ? Fixture.a : Fixture.b, rememberedZoom: nil))
                (waiting, noticed, unnamed, sendsForm) = (true, false, true, false)
                follow()
            case .engineStarts:
                guard unnamed else { return false }
                let named = newToken()
                reduce(.issued(named))
                reduce(.didStartProvisional(named, url: page.current?.target))
                unnamed = false
                follow()
            case .link, .sendForm:
                // While the shell's load is unnamed the core takes the engine's next start as that load (T25).
                guard !unnamed else { return false }
                reduce(.didStartProvisional(newToken(), url: step == .link ? Fixture.b : Fixture.c))
                (waiting, noticed, unnamed, sendsForm) = (true, false, false, step == .sendForm)
                follow()
            case .redirectSame, .redirectC:
                guard waiting, !unnamed else { return false }
                reduce(.didRedirect(token, url: step == .redirectSame ? page.current?.target : Fixture.c))
                noticed = false
                follow()
                take(watch.redirected(page, answered: answered))
            case .answer:
                guard waiting, !unnamed else { return false }
                answered = token
                waiting = false
                follow()
            case .commit, .fail, .stop:
                guard let current = page.current, current.phase != .committed, !unnamed else { return false }
                switch step {
                case .commit: reduce(.didCommit(token, document: Fixture.document(current.target ?? Fixture.a),
                                                rememberedZoom: nil))
                case .fail: reduce(.didFailProvisional(token, Fixture.failure(.other, url: current.target)))
                default:
                    reduce(.stop)
                    reduce(.didFailProvisional(token, Fixture.failure(.cancelled)))
                }
                waiting = false
                follow()
            case .notice:
                // An engine names a load within moments of being asked, long before the notice.
                guard let clock = clocks.last, !unnamed else { return false }
                watch.noticeDue(clock: clock)
                if waiting { noticed = true }
            case .limit:
                // The limit comes after the notice on the same clock.
                guard let clock = clocks.last, waiting, noticed else { return false }
                let before = page
                if case .endLoad(let target) = watch.limitDue(clock: clock, sendsForm: sendsForm) {
                    XCTAssertFalse(sendsForm, "rule 2: a load that sends a form is never ended")
                    reduce(.navigateBlocked(target ?? Fixture.a, Fixture.failure(.other, url: target)))
                    waiting = false
                } else {
                    XCTAssertTrue(sendsForm, "the limit ends a load that sends no form")
                }
                if sendsForm { XCTAssertEqual(page, before, "rule 2: the form's load goes on") }
                follow()
            case .staleNotice, .staleLimit:
                guard clocks.count > 1 else { return false }
                let stale = clocks[clocks.count - 2], before = watch
                if step == .staleNotice {
                    watch.noticeDue(clock: stale)
                } else {
                    XCTAssertNil(watch.limitDue(clock: stale, sendsForm: false), "an earlier wait's clock ends nothing")
                }
                XCTAssertEqual(watch, before, "an earlier wait's clock changes nothing")
            }
            return true
        }
    }

    /// Every order of `Step`s up to this many steps from a committed page.
    static let depth = Int(ProcessInfo.processInfo.environment["LOON_NO_ANSWER_DEPTH"] ?? "") ?? 6

    func testTheBarShowsFromTheNoticeUntilTheWaitEndsAndAFormIsNeverEnded() {
        var orders = 0, barShown = 0, ended = 0
        func explore(_ harness: Harness, _ path: [Step]) {
            orders += 1
            guard path.count < Self.depth else { return }
            for step in Step.allCases {
                var next = harness
                guard next.run(step) else { continue }
                let expected = next.waiting && next.noticed
                if (next.watch.unansweredHost != nil) != expected {
                    XCTFail("rule 1: bar \(next.watch.unansweredHost != nil ? "shown" : "hidden") after \(path + [step])")
                    return
                }
                if expected {
                    barShown += 1
                    XCTAssertEqual(next.watch.unansweredHost, next.page.current?.target?.host(), "the host waited on")
                }
                if step == .limit, !next.sendsForm { ended += 1 }
                explore(next, path + [step])
            }
        }
        explore(Harness(), [])
        XCTAssertGreaterThan(barShown, 0)
        XCTAssertGreaterThan(ended, 0)
        print("NoAnswerWatch: \(orders) orders up to \(Self.depth) steps, bar shown after \(barShown), ended \(ended)")
    }

    /// The case the rule was written for: a site that never answers a clicked link.
    func testALinkThatNeverAnswersShowsItsSiteAtTheNoticeAndEndsAtTheLimit() {
        var harness = Harness()
        XCTAssertTrue(harness.run(.link))
        XCTAssertNil(harness.watch.unansweredHost)
        XCTAssertTrue(harness.run(.notice))
        XCTAssertEqual(harness.watch.unansweredHost, "b.test")
        XCTAssertTrue(harness.run(.limit))
        XCTAssertEqual(harness.page.overlay, .failed(url: Fixture.b, failure: Fixture.failure(.other, url: Fixture.b)))
        XCTAssertNil(harness.page.current)
        XCTAssertNil(harness.watch.unansweredHost)
    }
}
