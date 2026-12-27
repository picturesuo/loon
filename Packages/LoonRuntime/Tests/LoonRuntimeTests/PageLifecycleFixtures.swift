// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonRuntime

/// Synthetic addresses, documents and failures shared by the page lifecycle tests.
enum Fixture {
    static let a = URL(string: "http://a.test/one")!
    static let b = URL(string: "http://b.test/two")!
    static let c = URL(string: "http://c.test:8080/three")!
    static let blocked = URL(string: "http://a.test:6000/")!

    static func token(_ raw: UInt64) -> NavigationToken { NavigationToken(raw) }

    static func document(_ url: URL, _ title: String = "", secure: Bool = false) -> Document {
        Document(url: url, title: title, hasOnlySecureContent: secure)
    }

    static func failure(_ kind: PageFailure.Kind, url: URL? = nil) -> PageFailure {
        let code = switch kind {
        case .cancelled: -999
        case .interrupted: 102
        case .processTerminated: 2
        case .blocked: 103
        case .other: -1005
        }
        return PageFailure(kind: kind, url: url, code: code,
                           domain: kind == .cancelled || kind == .other ? "NSURLErrorDomain" : "WebKitErrorDomain",
                           description: "synthetic \(kind)")
    }

    static func shell(_ url: URL?, _ token: UInt64? = nil, _ phase: Navigation.Phase = .requested) -> Navigation {
        Navigation(token: token.map(NavigationToken.init), target: url, initiator: .shell, phase: phase)
    }

    static func other(_ url: URL?, _ token: UInt64? = nil, _ phase: Navigation.Phase = .provisional) -> Navigation {
        Navigation(token: token.map(NavigationToken.init), target: url, initiator: .other, phase: phase)
    }

    /// A state built from `PageLifecycle.initial`; the commit count defaults to 1 with a document.
    static func state(_ lifecycle: Lifecycle = .live, committed: Document? = nil, commitCount: Int? = nil,
                      current: Navigation? = nil, superseded: [UInt64] = [], overlay: Overlay = .none,
                      zoom: Double = 1, fit: Double = 1, chosenZoom: Double? = nil, progress: Double = 0,
                      announced: URL? = nil, documentLost: Bool = false,
                      lostTarget: URL? = nil) -> PageState {
        var state = PageLifecycle.initial
        state.lifecycle = lifecycle
        state.committed = committed
        state.commitCount = commitCount ?? (committed == nil ? 0 : 1)
        state.current = current
        state.superseded = superseded.map(NavigationToken.init)
        state.overlay = overlay
        state.zoom = zoom
        state.fit = fit
        state.zoomChosenBeforeCommit = chosenZoom
        state.progress = progress
        state.announced = announced
        state.documentLost = documentLost
        state.lostTarget = lostTarget
        return state
    }
}
