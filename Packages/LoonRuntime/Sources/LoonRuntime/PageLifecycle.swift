// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore

// The page lifecycle core: machine 1 of docs/state-machines.md. `reduce` implements the target
// transition table (rows T1 to T56, cited at each branch); WebKit's callback order behind it is pinned
// by `WebKitNavigationOrderTests` in the macOS package. Any event the table does not list for a state
// leaves the state unchanged and emits nothing.

public struct NavigationToken: Hashable, Sendable {
    public let raw: UInt64
    public init(_ raw: UInt64) { self.raw = raw }
}

public enum Initiator: Hashable, Sendable {
    /// The shell called load, reload, goBack, goForward, or restored saved session state.
    case shell
    /// WebKit started it: page script, link, form, client redirect, popup, swipe gesture.
    case other
}

public struct PageFailure: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case cancelled          // NSURLErrorCancelled
        case interrupted        // WebKitErrorDomain 102: became a download, or a policy stopped it
        case processTerminated  // WKError.webContentProcessTerminated
        case blocked            // refused by the shell before WebKit (bad port)
        case other
    }
    public var kind: Kind
    public var url: URL?
    public var code: Int
    public var domain: String
    public var description: String

    public init(kind: Kind, url: URL?, code: Int, domain: String, description: String) {
        self.kind = kind
        self.url = url
        self.code = code
        self.domain = domain
        self.description = description
    }
}

public struct Document: Hashable, Sendable {
    public var url: URL
    public var title: String
    public var hasOnlySecureContent: Bool

    public init(url: URL, title: String, hasOnlySecureContent: Bool) {
        self.url = url
        self.title = title
        self.hasOnlySecureContent = hasOnlySecureContent
    }
}

public struct Navigation: Hashable, Sendable {
    public enum Phase: Hashable, Sendable {
        case requested    // asked; no start reported yet
        case provisional  // didStartProvisional seen
        case committed    // didCommit seen; still loading until didFinish or didFail
    }
    public var token: NavigationToken?   // nil until known (restore, or before .issued)
    public var target: URL?
    public var initiator: Initiator
    public var phase: Phase

    public init(token: NavigationToken?, target: URL?, initiator: Initiator, phase: Phase) {
        self.token = token
        self.target = target
        self.initiator = initiator
        self.phase = phase
    }
}

public enum Overlay: Hashable, Sendable {
    case none
    case failed(url: URL?, failure: PageFailure)
    case crashed(retry: URL?)   // the committed URL, or the target lost to the crash
    case noPage                 // web app whose first navigation became a download
}

public enum Lifecycle: Hashable, Sendable {
    case noView(pending: URL?, restoresSession: Bool)
    case live
    case closed
}

public struct PageState: Hashable, Sendable {
    public var lifecycle: Lifecycle
    public var committed: Document?
    public var commitCount: Int
    public var current: Navigation?
    /// Navigations replaced while WebKit may still report on them. Newest last, at most 8.
    public var superseded: [NavigationToken]
    public var overlay: Overlay
    public var zoom: Double                   // the person's own; 1 leaves the page to `fit`
    public var fit: Double                    // what keeps the document whole in its room (`PageFit`); never remembered
    public var zoomChosenBeforeCommit: Double?
    public var progress: Double
    /// The target of a cross-document navigation the main-frame action policy just allowed, until WebKit
    /// starts it or stops loading (W17): its KVO `url` change is not a same-document change.
    public var announced: URL?
    /// The content process died and nothing has committed since: the view holds no document, so with
    /// nothing loading and no other overlay the crash view shows (T53).
    public var documentLost: Bool
    /// What the crash lost (the committed URL, or the target loading), kept with `documentLost` so the
    /// crash view it brings back can still retry it.
    public var lostTarget: URL?

    public init(lifecycle: Lifecycle, committed: Document?, commitCount: Int, current: Navigation?,
                superseded: [NavigationToken], overlay: Overlay, zoom: Double, zoomChosenBeforeCommit: Double?,
                progress: Double, announced: URL? = nil, documentLost: Bool = false,
                lostTarget: URL? = nil, fit: Double = 1) {
        self.lifecycle = lifecycle
        self.committed = committed
        self.commitCount = commitCount
        self.current = current
        self.superseded = superseded
        self.overlay = overlay
        self.zoom = zoom
        self.fit = fit
        self.zoomChosenBeforeCommit = zoomChosenBeforeCommit
        self.progress = progress
        self.announced = announced
        self.documentLost = documentLost
        self.lostTarget = lostTarget
    }

    /// What the view shows: a zoom the person chose wins over the fit.
    public var shownZoom: Double { zoom == 1 ? fit : zoom }
}

public enum PageEvent: Hashable, Sendable {
    // The person and the shell
    case show(rememberedZoom: Double?)
    /// A page WebKit already created (a popup) or a blank page an extension opened goes live with no navigation.
    case attachView(rememberedZoom: Double?)
    case navigate(URL, rememberedZoom: Double?)
    case navigateBlocked(URL, PageFailure)
    case reload
    case goBack(to: URL)        // the back item, or a page further back chosen from the Back list
    case goForward(to: URL)
    case stop
    case zoom(Double)
    /// Another page of the committed site chose a zoom (nil: actual size); this one follows it.
    case siteZoomChanged(Double?)
    /// The document on screen was measured, or its room changed: it stays whole at this zoom.
    case fit(Double)
    case close
    // The host, after it ran a navigation effect
    case issued(NavigationToken?)
    // WKNavigationDelegate; token nil when WebKit passes nil
    case didStartProvisional(NavigationToken?, url: URL?)
    case didRedirect(NavigationToken?, url: URL?)
    case didCommit(NavigationToken?, document: Document, rememberedZoom: Double?)
    case didFinish(NavigationToken?)
    case didFailProvisional(NavigationToken?, PageFailure)
    case didFail(NavigationToken?, PageFailure)
    case processTerminated
    /// The token is the current navigation's when the response policy began (the host captures it). It is not
    /// optional: a conversion that cannot name its navigation could end whichever one is current when it lands.
    case becameDownload(NavigationToken, isWebApp: Bool)
    /// The main-frame action policy allowed a navigation that is not a same-document change (W17).
    case willStartNavigation(URL)
    // KVO; never a token
    case titleChanged(String, loading: Bool)   // loading: webView.isLoading read at the change
    case urlChanged(URL?, loading: Bool)   // loading: webView.isLoading read at the change
    case secureContentChanged(Bool)
    case loadingChanged(Bool)
    case progressChanged(Double)
}

public enum PromptDismissal: Hashable, Sendable { case navigation, crash, close }

public enum PageEffect: Hashable, Sendable {
    case createWebView(initialZoom: Double?)
    case load(URL)              // then the host sends .issued
    case restoreSession         // set interactionState, then .issued(nil)
    case reload                 // then .issued
    case goBack, goForward      // then .issued
    case stopLoading
    case setZoom(Double)
    case rememberZoom(site: String, zoom: Double?)   // nil forgets (actual size)
    case record(url: URL, title: String)             // Command.updatePage
    case scheduleSessionSave
    case dismissPrompts(PromptDismissal)
    case settleDownloadOnly
    case releaseWebView
    case redraw
    case redrawProgress         // only the load progress changed: less than a redraw, which shows it too
}

public enum Surface: Hashable, Sendable { case start, page, failed, crashed, noPage, closed }

public enum PageLifecycle {
    public static let initial = PageState(lifecycle: .noView(pending: nil, restoresSession: false),
                                          committed: nil, commitCount: 0, current: nil, superseded: [],
                                          overlay: .none, zoom: 1, zoomChosenBeforeCommit: nil, progress: 0)

    /// A page with no view yet that will load `pending`, or restore its saved session, when shown.
    public static func unloaded(pending: URL, restoresSession: Bool) -> PageState {
        var state = initial
        state.lifecycle = .noView(pending: pending, restoresSession: restoresSession)
        return state
    }

    /// How many replaced navigations the state remembers; the oldest is dropped first.
    public static let supersededLimit = 8

    public static func reduce(_ state: PageState, _ event: PageEvent) -> (PageState, [PageEffect]) {
        switch state.lifecycle {
        case .closed:
            return (state, [])  // T4
        case .noView(let pending, let restoresSession):
            return reduceWithoutView(state, event, pending: pending, restoresSession: restoresSession)
        case .live:
            return reduceLive(state, event)
        }
    }

    public static func addressURL(_ state: PageState) -> URL? {
        if case .failed(let url, _) = state.overlay { return url }
        if let current = state.current, current.initiator == .shell,
           current.phase == .requested || current.phase == .provisional, let target = current.target {
            return target
        }
        if let committed = state.committed { return committed.url }
        if case .noView(let pending?, _) = state.lifecycle { return pending }
        return nil
    }

    public static func surface(_ state: PageState) -> Surface {
        if state.lifecycle == .closed { return .closed }
        switch state.overlay {
        case .crashed: return .crashed
        case .failed: return .failed
        case .noPage: return .noPage
        case .none: break
        }
        if case .noView(pending: nil, _) = state.lifecycle { return .start }
        return .page
    }

    public static func isLoading(_ state: PageState) -> Bool { state.current != nil }

    // MARK: No web view yet

    private static func reduceWithoutView(_ state: PageState, _ event: PageEvent, pending: URL?,
                                          restoresSession: Bool) -> (PageState, [PageEffect]) {
        var next = state
        switch event {
        case .show(let rememberedZoom):
            guard let pending else { return (state, []) }  // T1
            // T2
            let initialZoom = state.zoomChosenBeforeCommit ?? rememberedZoom
            next.lifecycle = .live
            replaceCurrent(&next, with: Navigation(token: nil, target: pending, initiator: .shell, phase: .requested))
            next.zoom = initialZoom ?? 1
            // A page going live changes its row in every window that lists it, not only the pane that shows it.
            return (next, [.createWebView(initialZoom: initialZoom), restoresSession ? .restoreSession : .load(pending), .redraw])
        case .attachView(let rememberedZoom):
            guard pending == nil else { return reduceWithoutView(state, .show(rememberedZoom: rememberedZoom),
                                                                 pending: pending, restoresSession: restoresSession) }
            // T52
            let initialZoom = state.zoomChosenBeforeCommit ?? rememberedZoom
            next.lifecycle = .live
            next.zoom = initialZoom ?? 1
            return (next, [.createWebView(initialZoom: initialZoom)])
        case .navigate(let url, let rememberedZoom):
            // T5
            let initialZoom = state.zoomChosenBeforeCommit ?? rememberedZoom
            next.lifecycle = .live
            replaceCurrent(&next, with: Navigation(token: nil, target: url, initiator: .shell, phase: .requested))
            next.overlay = .none
            next.zoom = initialZoom ?? 1
            return (next, [.createWebView(initialZoom: initialZoom), .load(url), .redraw])
        case .navigateBlocked(let url, let failure):
            next.overlay = .failed(url: url, failure: failure)  // T7
            return (next, [.redraw])
        case .reload:
            // T16: the error view retries exactly the failed URL, as T10 does with a view.
            guard case .failed(let url?, _) = state.overlay else { return (state, []) }
            let initialZoom = state.zoomChosenBeforeCommit
            next.lifecycle = .live
            replaceCurrent(&next, with: shellNavigation(to: url))
            next.overlay = .none
            next.zoom = initialZoom ?? 1
            return (next, [.createWebView(initialZoom: initialZoom), .load(url), .redraw])
        case .goBack:
            guard case .failed = state.overlay else { return (state, []) }
            next.overlay = .none  // T17
            return (next, [.redraw])
        case .zoom(let zoom):
            // T22: kept for the first commit, which applies and remembers it (invariant 7).
            next.zoom = zoom
            next.zoomChosenBeforeCommit = zoom
            return (next, [])
        case .close:
            return close(state)  // T49
        default:
            return (state, [])  // T3 and every unlisted event
        }
    }

    // MARK: Live

    private static func reduceLive(_ state: PageState, _ event: PageEvent) -> (PageState, [PageEffect]) {
        let (rows, effects) = reduceLiveRows(state, event)
        var next = rows
        // The announced target lasts until WebKit starts a navigation or stops loading.
        switch event {
        case .didStartProvisional, .processTerminated, .loadingChanged(false), .close: next.announced = nil
        default: break
        }
        // T53: a lost document never shows as a page. Whatever ended the navigation that was to replace it
        // (Stop, a cancelled or failed start, a policy cancel), or dismissed the error over it, the crash
        // view comes back.
        if next.lifecycle == .live, next.documentLost, next.current == nil, next.overlay == .none {
            next.overlay = .crashed(retry: next.committed?.url ?? state.current?.target ?? next.lostTarget)
            return (next, effects.contains(.redraw) ? effects : effects + [.redraw])
        }
        return (next, effects)
    }

    private static func reduceLiveRows(_ state: PageState, _ event: PageEvent) -> (PageState, [PageEffect]) {
        var next = state
        switch event {
        case .show, .attachView:
            return (state, [])  // T3, T52

        case .navigate(let url, _):
            // T6
            replaceCurrent(&next, with: shellNavigation(to: url))
            next.overlay = .none
            return (next, [.load(url), .redraw])

        case .navigateBlocked(let url, let failure):
            // T8, T9: a page-initiated navigation can be loading before any callback names it (W15),
            // so the load in flight is stopped whether or not the model knows it.
            next.overlay = .failed(url: url, failure: failure)
            replaceCurrent(&next, with: nil)
            return (next, [.stopLoading, .redraw])

        case .reload:
            return reload(state)

        case .goBack(let url), .goForward(let url):
            let isBack = if case .goBack = event { true } else { false }
            switch state.overlay {
            case .failed:
                guard isBack else { return (state, []) }
                next.overlay = .none  // T17
                return (next, [.redraw])
            case .none, .crashed:
                // T18
                next.overlay = .none
                replaceCurrent(&next, with: shellNavigation(to: url))
                return (next, [isBack ? .goBack : .goForward, .redraw])
            case .noPage:
                return (state, [])
            }

        case .stop:
            return (state, [.stopLoading])  // T19, also before a page-initiated start is reported (W15)

        case .siteZoomChanged(let zoom):
            // T54: follows another page's choice; the choice is remembered once, by the page that made it.
            guard state.committed != nil else { return (state, []) }
            next.zoom = zoom ?? 1
            next.fit = 1
            return (next, [.setZoom(next.zoom)])

        case .fit(let fit):
            // T56: a late answer about a document the person has zoomed since changes nothing.
            guard state.committed != nil, state.zoom == 1, fit != state.fit else { return (state, []) }
            next.fit = fit
            return (next, [.setZoom(fit)])

        case .zoom(let zoom):
            next.zoom = zoom
            next.fit = 1
            guard let committed = state.committed else {
                next.zoomChosenBeforeCommit = zoom  // T21
                return (next, [.setZoom(zoom)])
            }
            // T20
            var effects: [PageEffect] = [.setZoom(zoom)]
            if let site = PageZoom.site(of: committed.url) {
                effects.append(.rememberZoom(site: site, zoom: zoom == 1 ? nil : zoom))
            }
            return (next, effects)

        case .close:
            return close(state)  // T49

        case .issued(let token):
            // T23
            guard let current = state.current, current.initiator == .shell, current.token == nil,
                  current.phase == .requested else { return (state, []) }
            next.current?.token = token
            if let token { next.superseded.removeAll { $0 == token } }
            return (next, [])

        case .didStartProvisional(let token, let url):
            if isCurrent(token, in: state) {
                next.current?.phase = .provisional  // T24
                return (next, [.redraw])
            }
            if let token, state.superseded.contains(token) { return (state, []) }  // T26
            if let current = state.current, current.initiator == .shell, current.token == nil {
                next.current?.token = token  // T25
                next.current?.phase = .provisional
                return (next, [.redraw])
            }
            // T27
            replaceCurrent(&next, with: Navigation(token: token, target: url, initiator: .other, phase: .provisional))
            switch state.overlay {
            case .crashed, .noPage: next.overlay = .none
            case .none, .failed: break
            }
            return (next, [.redraw])

        case .didRedirect(let token, let url):
            guard isCurrent(token, in: state) else { return (state, []) }  // T29
            if let url { next.current?.target = url }  // T28: a redirect with no URL keeps the target
            return (next, [.redraw])

        case .didCommit(let token, let document, let rememberedZoom):
            return commit(state, token: token, document: document, rememberedZoom: rememberedZoom)  // T30

        case .didFinish(let token):
            guard isCurrent(token, in: state) else {
                dropSuperseded(token, from: &next)  // T32
                return (next, [])
            }
            next.current = nil  // T31
            return (next, [.scheduleSessionSave, .redraw])

        case .didFailProvisional(let token, let failure):
            guard isCurrent(token, in: state) else {
                dropSuperseded(token, from: &next)  // T36
                return (next, [])
            }
            let target = state.current?.target
            next.current = nil
            switch failure.kind {
            case .cancelled, .interrupted:
                return (next, [.redraw])  // T33
            case .other, .blocked:
                next.overlay = .failed(url: failure.url ?? target, failure: failure)  // T34
                return (next, [.redraw])
            case .processTerminated:
                return (next, [])  // T35
            }

        case .didFail(let token, _):
            guard isCurrent(token, in: state), state.current?.phase == .committed else {
                // Unlisted; a terminal callback still takes its token out of `superseded`.
                dropSuperseded(token, from: &next)
                return (next, [])
            }
            next.current = nil  // T37
            return (next, [.redraw])

        case .processTerminated:
            // T38
            next.overlay = .crashed(retry: state.committed?.url ?? state.current?.target)
            next.documentLost = true
            next.lostTarget = state.committed?.url ?? state.current?.target
            replaceCurrent(&next, with: nil)
            return (next, [.dismissPrompts(.crash), .redraw])

        case .becameDownload(let token, let isWebApp):
            // T40, and a conversion of a navigation that is no longer current (a newer one started)
            guard state.committed == nil, token == state.current?.token else { return (state, []) }
            next.current = nil  // T39
            if isWebApp { next.overlay = .noPage }
            return (next, [.settleDownloadOnly])

        case .titleChanged(let title, let loading):
            // T41, else T42. With nothing current, a change while the view loads belongs to a navigation
            // WebKit has not reported (W13's "" before a commit the model no longer tracks, as in D04).
            let ofCommittedDocument = state.current == nil ? !loading : state.current?.phase == .committed
            guard let committed = state.committed, state.overlay.isCrashed == false, ofCommittedDocument
            else { return (state, [.redraw]) }
            next.committed?.title = title
            return (next, title == committed.title ? [.redraw] : [.record(url: committed.url, title: title), .redraw])

        case .secureContentChanged(let secure):
            guard state.committed != nil else { return (state, []) }
            next.committed?.hasOnlySecureContent = secure  // T43
            return (next, [.redraw])

        case .willStartNavigation(let url):
            next.announced = url  // T50
            return (next, [])

        case .urlChanged(let url, let loading):
            // T44; T45, T46 and every other change leave the state alone. A change to the target the action
            // policy just allowed belongs to that navigation, not to the committed document (W17).
            guard let committed = state.committed, let url, url != committed.url, url != state.announced
            else { return (state, []) }
            let sameDocument = state.current == nil ? !loading : state.current?.phase == .committed
            guard sameDocument else { return (state, []) }
            next.committed?.url = url
            return (next, [.record(url: url, title: committed.title), .redraw])

        case .loadingChanged(let loading):
            guard !loading, state.current?.phase == .requested else { return (state, []) }
            next.current = nil  // T47
            return (next, [.redraw])

        case .progressChanged(let progress):
            next.progress = progress  // T48
            return (next, [.redrawProgress])
        }
    }

    // MARK: Rows with several cases

    private static func reload(_ state: PageState) -> (PageState, [PageEffect]) {
        var next = state
        switch state.overlay {
        case .failed(let url, _):
            guard let url else { return (state, []) }
            next.overlay = .none  // T10
            replaceCurrent(&next, with: shellNavigation(to: url))
            return (next, [.load(url), .redraw])
        case .crashed(let retry):
            if let committed = state.committed {
                next.overlay = .none  // T11
                replaceCurrent(&next, with: shellNavigation(to: committed.url))
                return (next, [.reload, .redraw])
            }
            guard let retry else { return (state, []) }  // T13
            next.overlay = .none  // T12
            replaceCurrent(&next, with: shellNavigation(to: retry))
            return (next, [.load(retry), .redraw])
        case .none, .noPage:
            if let committed = state.committed {
                replaceCurrent(&next, with: shellNavigation(to: committed.url))  // T14
                return (next, [.reload, .redraw])
            }
            guard state.overlay == .none, let target = state.current?.target else { return (state, []) }
            replaceCurrent(&next, with: shellNavigation(to: target))  // T15
            return (next, [.load(target), .redraw])
        }
    }

    private static func commit(_ state: PageState, token: NavigationToken?, document: Document,
                               rememberedZoom: Double?) -> (PageState, [PageEffect]) {
        var next = state
        dropSuperseded(token, from: &next)
        next.committed = document
        next.commitCount = state.commitCount == .max ? .max : state.commitCount + 1  // saturates: reduce is total
        next.documentLost = false
        next.lostTarget = nil
        next.overlay = .none
        if isCurrent(token, in: state) {
            next.current?.phase = .committed
        } else if state.current == nil {
            next.current = Navigation(token: token, target: document.url, initiator: .other, phase: .committed)
        }
        let chosen = state.zoomChosenBeforeCommit
        let zoom = chosen ?? rememberedZoom ?? 1
        next.zoom = zoom
        next.fit = 1  // measured anew for each document
        next.zoomChosenBeforeCommit = nil
        var effects: [PageEffect] = []
        if zoom != state.shownZoom { effects.append(.setZoom(zoom)) }
        if let chosen, let site = PageZoom.site(of: document.url) {
            effects.append(.rememberZoom(site: site, zoom: chosen == 1 ? nil : chosen))
        }
        effects += [.dismissPrompts(.navigation), .record(url: document.url, title: document.title), .redraw]
        return (next, effects)
    }

    private static func close(_ state: PageState) -> (PageState, [PageEffect]) {
        var next = state
        next.lifecycle = .closed
        next.current = nil
        next.announced = nil
        next.documentLost = false
        next.lostTarget = nil
        return (next, [.dismissPrompts(.close), .stopLoading, .releaseWebView])
    }

    // MARK: Helpers

    private static func shellNavigation(to url: URL) -> Navigation {
        Navigation(token: nil, target: url, initiator: .shell, phase: .requested)
    }

    /// Whether a callback's token names the navigation in flight (nil matches a nil token).
    private static func isCurrent(_ token: NavigationToken?, in state: PageState) -> Bool {
        guard let current = state.current else { return false }
        return current.token == token
    }

    /// The common rule "replace current": a replaced navigation with a token is remembered as
    /// superseded, newest last, keeping at most `supersededLimit`.
    private static func replaceCurrent(_ state: inout PageState, with navigation: Navigation?) {
        if let token = state.current?.token {
            state.superseded.removeAll { $0 == token }
            state.superseded.append(token)
            if state.superseded.count > supersededLimit {
                state.superseded.removeFirst(state.superseded.count - supersededLimit)
            }
        }
        state.current = navigation
        if let token = navigation?.token { state.superseded.removeAll { $0 == token } }
    }

    private static func dropSuperseded(_ token: NavigationToken?, from state: inout PageState) {
        guard let token else { return }
        state.superseded.removeAll { $0 == token }
    }
}

extension Overlay {
    fileprivate var isCrashed: Bool {
        if case .crashed = self { return true }
        return false
    }
}
