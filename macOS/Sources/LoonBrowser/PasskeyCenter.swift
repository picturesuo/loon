// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LocalAuthentication
import LoonCore

/// What a page's script asks Loon for (`LoonPasskeyScript.h`). Binary values are base64url.
struct PasskeyAsk: Decodable {
    var create: Bool
    var challenge: String
    /// The site the page names; its own host when it names none.
    var site: String?
    var timeout: Double?
    /// For a new passkey: the account, and the IDs of the passkeys the site already has for it.
    var userID: String?
    var userName: String?
    var displayName: String?
    var exclude: [String]?
    /// For a sign-in: the IDs of the passkeys the site takes; none names any.
    var allow: [String]?
}

/// What a page is answered.
enum PasskeyAnswer: Equatable {
    /// A credential's parts, for the page's script to build it from.
    case credential([String: String])
    /// A `DOMException` of WebAuthn's own names.
    case refused(String, String)
    /// The engine answers the request as it would without Loon.
    case engine

    static let notAllowed = PasskeyAnswer.refused("NotAllowedError", "The request was not allowed, was cancelled or timed out.")
    static let wrongSite = PasskeyAnswer.refused("SecurityError", "This page can't use passkeys for that site.")

    var json: String {
        let object: [String: Any] = switch self {
        case .credential(let parts): ["credential": parts]
        case .refused(let name, let message): ["error": name, "message": message]
        case .engine: ["engine": true]
        }
        // Strings and booleans always serialize.
        return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }
}

/// Answers pages' passkey requests, one at a time in the whole app, since macOS shows one Touch ID box.
@MainActor
final class PasskeyCenter {
    static let shared = PasskeyCenter()

    /// Tests replace its confirmation, so no hidden run can raise a Touch ID box.
    var key = PasskeyKey()
    /// How long a request may wait for the person. A site's own timeout counts only within these limits: a very short
    /// one would leave no time to answer.
    var timeouts: ClosedRange<Double> = 10...600
    static let defaultTimeout: Double = 300

    /// The request waiting for the person.
    @MainActor
    private final class Request {
        let id: Int
        let tab: BrowserTab
        /// Whether the person clicked in the page for this. If not, they choose in Loon's own prompt before any box.
        let clicked: Bool
        /// The document that asked, by the tab's count of commits.
        let document: Int
        let context = LAContext()
        /// Loon's own notice or list, while the request waits on it; without one, the Touch ID box is up.
        var prompt: PagePrompt?
        private(set) var isCancelled = false

        init(id: Int, tab: BrowserTab, clicked: Bool) {
            self.id = id
            self.clicked = clicked
            self.tab = tab
            document = tab.committedNavigationCount
        }

        /// Closes the box or prompt that is up; what waits on it then ends with an error or a dismissal.
        func cancel() {
            isCancelled = true
            context.invalidate()
            if let prompt { tab.answer(prompt, with: .dismissed) }
        }

        /// Throws unless the document that asked is still the one the tab shows.
        func check() throws {
            guard !isCancelled, !tab.isClosed, tab.committedNavigationCount == document else { throw CancellationError() }
        }
    }

    private var request: Request?

    /// Ends the request a page no longer wants.
    func cancel(_ id: Int, from tab: BrowserTab) {
        if let request, request.tab === tab, request.id == id { request.cancel() }
    }

    /// The page navigated, crashed or closed.
    func cancelAll(from tab: BrowserTab) {
        if let request, request.tab === tab { request.cancel() }
    }

    /// Answers one request of `tab`'s page.
    /// - Parameter origin: the sending document's origin as the engine gives it.
    /// - Parameter gesture: whether the person clicked or pressed a key in the page just before it asked.
    func answer(_ id: Int, _ text: String, gesture: Bool, origin: SiteOrigin?, tab: BrowserTab) async -> PasskeyAnswer {
        guard let page = PasskeyPage(origin: origin, committed: tab.committedURL) else { return .wrongSite }
        guard let ask = try? JSONDecoder().decode(PasskeyAsk.self, from: Data(text.utf8)),
              let challenge = PasskeyData.data(base64URL: ask.challenge) else { return .notAllowed }
        let site = ask.site ?? page.host
        guard page.mayUse(site) else { return .wrongSite }
        guard PasskeyKey.isAvailable else { return .engine }
        guard tab.context.promptPolicy == .ask, !tab.context.profile.isPrivate, tab.isInView else { return .notAllowed }
        // A site's second step often asks as its page loads.
        guard gesture || (!ask.create && tab.passkeyAskedByItselfInDocument != tab.committedNavigationCount) else {
            return .notAllowed
        }
        // A request already ending gives way, and so does a notice or list left open: to a click, or to any page once
        // its own tab is out of view. A Touch ID box does not.
        if let waiting = self.request {
            guard waiting.isCancelled || (waiting.prompt != nil && (gesture || !waiting.tab.isInView)) else { return .notAllowed }
            waiting.cancel()
        }
        if !gesture { tab.passkeyAskedByItselfInDocument = tab.committedNavigationCount }
        if ask.create { tab.passkeyOffer.end() }
        let request = Request(id: id, tab: tab, clicked: gesture)
        self.request = request
        let limit = min(max((ask.timeout ?? Self.defaultTimeout * 1000) / 1000, timeouts.lowerBound), timeouts.upperBound)
        let timer = Task {
            try await Task.sleep(for: .seconds(limit))
            request.cancel()
        }
        defer {
            timer.cancel()
            if self.request === request { self.request = nil }
        }
        do {
            let made = Asked(ask: ask, challenge: challenge, site: site, page: page,
                             store: tab.context.passkeyStore, request: request)
            return ask.create ? try await create(made) : try await get(made)
        } catch {
            return .notAllowed
        }
    }

    private struct Asked {
        let ask: PasskeyAsk
        let challenge: Data
        let site: String
        let page: PasskeyPage
        let store: PasskeyStore
        let request: Request
    }

    private func create(_ asked: Asked) async throws -> PasskeyAnswer {
        guard let userID = asked.ask.userID.flatMap(PasskeyData.data(base64URL:)), (1...64).contains(userID.count) else {
            return .notAllowed
        }
        let excluded = Set((asked.ask.exclude ?? []).compactMap(PasskeyData.data(base64URL:)))
        if let existing = try asked.store.passkeys().first(where: { $0.site == asked.site && excluded.contains($0.id) }) {
            // Told to the site only once the person has seen it, as WebAuthn asks.
            guard await show(.passkeyNotice(.alreadyMade(account: existing.account)), asked) == .ok else { return .notAllowed }
            return .refused("InvalidStateError", "This profile already has a passkey for the account.")
        }
        let key = try await key.make(context: asked.request.context, reason: "make a passkey for \(asked.page.host)")
        try asked.request.check()
        let account = [asked.ask.userName, asked.ask.displayName].lazy.compactMap { $0.map(PasskeyStore.shownName) }
            .first { !$0.isEmpty }
        let passkey = Passkey(id: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }), site: asked.site,
                              userID: userID, account: account ?? "Unnamed account", created: Date(), key: key.sealed)
        try asked.store.add(passkey)
        let data = PasskeyData.authenticatorData(site: asked.site, credential: (passkey.id, key.publicKey))
        return .credential([
            "id": PasskeyData.base64URL(passkey.id),
            "clientData": PasskeyData.base64URL(PasskeyData.clientData(.create, challenge: asked.challenge, page: asked.page)),
            "authenticatorData": PasskeyData.base64URL(data),
            "attestation": PasskeyData.base64URL(PasskeyData.attestationObject(authenticatorData: data)),
            "publicKey": PasskeyData.base64URL(key.publicKey.derRepresentation),
        ])
    }

    private func get(_ asked: Asked) async throws -> PasskeyAnswer {
        let allowed = asked.ask.allow ?? []
        let ids = Set(allowed.compactMap(PasskeyData.data(base64URL:)))
        // Newest first.
        let usable = try asked.store.passkeys().reversed().filter { $0.site == asked.site && (allowed.isEmpty || ids.contains($0.id)) }
        guard var passkey = usable.first else {
            asked.request.tab.passkeyOffer.signInStarted(on: asked.page.host)
            // Chromium has a window for a USB key; WebKit has none that Loon may show.
            let answer = await show(.passkeyNotice(.none(takesKeys: asked.request.tab.engine == .chromium)), asked)
            return answer == .allow ? .engine : .notAllowed
        }
        if usable.count > 1 || !asked.request.clicked {
            guard case .account(let index) = await show(.passkeyAccount(usable.map(\.account)), asked),
                  usable.indices.contains(index) else { return .notAllowed }
            passkey = usable[index]
            try asked.request.check()
        }
        let clientData = PasskeyData.clientData(.get, challenge: asked.challenge, page: asked.page)
        let data = PasskeyData.authenticatorData(site: asked.site)
        let signature = try await key.sign(data + PasskeyData.hash(clientData), with: passkey.key, context: asked.request.context,
                                           reason: "sign in to \(asked.page.host) with a passkey")
        try asked.request.check()
        return .credential([
            "id": PasskeyData.base64URL(passkey.id),
            "clientData": PasskeyData.base64URL(clientData),
            "authenticatorData": PasskeyData.base64URL(data),
            "signature": PasskeyData.base64URL(signature),
            "userHandle": PasskeyData.base64URL(passkey.userID),
        ])
    }

    /// Asks or tells the person something in the page's own prompt; dismissed when the request ends first.
    private func show(_ kind: PagePrompt.Kind, _ asked: Asked) async -> PagePrompt.Response {
        guard !asked.request.isCancelled else { return .dismissed }
        let origin = asked.request.tab.topOrigin
        let response = await withCheckedContinuation { continuation in
            let prompt = PagePrompt(kind: kind, origin: origin, embeddingOrigin: nil, message: "",
                                    completion: { continuation.resume(returning: $0) })
            asked.request.prompt = prompt
            asked.request.tab.enqueue(prompt)
        }
        asked.request.prompt = nil
        return response
    }
}

extension BrowserContext {
    /// The passkeys, in the profile's folder.
    var passkeyStore: PasskeyStore { PasskeyStore(folder: profile.extensionsDirectory.deletingLastPathComponent()) }
}

extension BrowserTab {
    /// Whether a window shows this page now, rather than keeping it behind another.
    var isInView: Bool {
        guard let pageView else { return false }
        return pageView.window != nil && !pageView.isHiddenOrHasHiddenAncestor
    }
}
