// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What a page says and does while its main-frame load waits on a site that has not answered (docs/macos.md, "A site
/// that never answers"). A wait starts when a load starts and starts again at each redirect; it ends when the site
/// answers (a response, or a commit), or the load fails, is stopped or is replaced. Once the notice time has passed in
/// one wait the page area says so, until that wait ends; once the limit has passed the load is ended, unless it sends a
/// form. The host keeps the clock: it runs one timer per `startClock` and reports back with that clock's number, so a
/// timer from an earlier wait changes nothing.
public struct NoAnswerWatch: Hashable, Sendable {
    public struct Wait: Hashable, Sendable {
        /// The navigation; nil until the shell's own load learns its token, which is still the same wait.
        public var token: NavigationToken?
        public var target: URL?
        public var clock: UInt64
        public var noticed = false
    }

    public enum Effect: Hashable, Sendable {
        /// Time the notice, then the limit, for this clock.
        case startClock(UInt64)
        /// End the load waiting on this address, saying the site did not answer.
        case endLoad(URL?)
    }

    public private(set) var wait: Wait?
    private var lastClock: UInt64 = 0

    public init() {}

    /// The site the page area says has not answered, once the notice time has passed in this wait.
    public var unansweredHost: String? {
        guard let wait, wait.noticed else { return nil }
        return wait.target?.host() ?? wait.target?.absoluteString ?? "The site"
    }

    /// The main-frame navigation of `page` still waiting for its site's first answer. `answered` is the navigation
    /// whose main-frame response arrived, which answers it before it commits.
    public static func awaited(_ page: PageState, answered: NavigationToken?) -> Navigation? {
        guard page.lifecycle == .live, let current = page.current, current.phase != .committed,
              answered == nil || current.token != answered else { return nil }
        return current
    }

    /// Follows the page after any change to it or to `answered`.
    public mutating func follow(_ page: PageState, answered: NavigationToken?) -> Effect? {
        guard let current = Self.awaited(page, answered: answered) else {
            wait = nil
            return nil
        }
        if let wait, wait.target == current.target, wait.token == nil || wait.token == current.token {
            self.wait?.token = current.token
            return nil
        }
        lastClock += 1
        wait = Wait(token: current.token, target: current.target, clock: lastClock)
        return .startClock(lastClock)
    }

    /// A server redirect of the navigation being waited on: an answer, so the count starts again, even to the same
    /// address.
    public mutating func redirected(_ page: PageState, answered: NavigationToken?) -> Effect? {
        guard let current = Self.awaited(page, answered: answered), let wait, wait.token == current.token else {
            return follow(page, answered: answered)
        }
        lastClock += 1
        self.wait = Wait(token: current.token, target: current.target, clock: lastClock)
        return .startClock(lastClock)
    }

    /// The notice time has passed on `clock`.
    public mutating func noticeDue(clock: UInt64) {
        guard wait?.clock == clock else { return }
        wait?.noticed = true
    }

    /// The limit has passed on `clock`. A load that sends a form is never ended: a payment or a message may still be
    /// going through.
    public mutating func limitDue(clock: UInt64, sendsForm: Bool) -> Effect? {
        guard let wait, wait.clock == clock, !sendsForm else { return nil }
        return .endLoad(wait.target)
    }
}
