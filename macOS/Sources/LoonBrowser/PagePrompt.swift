// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore
import WebKit

/// A web origin as the shell presents it in prompts: scheme, host and port.
public struct SiteOrigin: Hashable, Sendable {
    public var scheme: String
    public var host: String
    public var port: Int?

    public init(scheme: String, host: String, port: Int?) {
        self.scheme = scheme.lowercased()
        self.host = host.lowercased()
        self.port = port == Self.defaultPort(for: scheme) ? nil : port
    }

    public init?(url: URL?) {
        guard let url, let scheme = url.scheme, let host = url.host(), !host.isEmpty else { return nil }
        self.init(scheme: scheme, host: host, port: url.port)
    }

    @MainActor init?(_ origin: WKSecurityOrigin) {
        guard !origin.host.isEmpty, !origin.protocol.isEmpty else { return nil }
        self.init(scheme: origin.protocol, host: origin.host, port: origin.port == 0 ? nil : origin.port)
    }

    static func defaultPort(for scheme: String) -> Int? {
        switch scheme.lowercased() {
        case "http": 80
        case "https": 443
        default: nil
        }
    }

    /// What a person reads in a prompt: the host (and a non-default port), with the scheme
    /// spelled out only when it is not HTTPS.
    public var displayName: String {
        let hostPart = host.contains(":") ? "[\(host)]" : host
        let authority = port.map { "\(hostPart):\($0)" } ?? hostPart
        return scheme == "https" ? authority : "\(scheme)://\(authority)"
    }

    public var isWeb: Bool { scheme == "http" || scheme == "https" }

    /// The origin as an address with no path, as the saved site icons are looked up by.
    public var url: URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.port = port
        return components.url
    }
}

public enum MediaPermission: Hashable, Sendable {
    case camera, microphone, cameraAndMicrophone

    init(_ type: WKMediaCaptureType) {
        switch type {
        case .camera: self = .camera
        case .microphone: self = .microphone
        case .cameraAndMicrophone: self = .cameraAndMicrophone
        @unknown default: self = .cameraAndMicrophone
        }
    }

    var phrase: String {
        switch self {
        case .camera: "use your camera"
        case .microphone: "use your microphone"
        case .cameraAndMicrophone: "use your camera and microphone"
        }
    }

    /// What the request asks to use, as the site panel and the profile's remembered answers name them.
    var capabilities: [SiteCapability] {
        switch self {
        case .camera: [.camera]
        case .microphone: [.microphone]
        case .cameraAndMicrophone: [.camera, .microphone]
        }
    }

    /// The SF Symbol drawn beside the request in the prompt.
    var symbolName: String {
        switch self {
        case .camera: "camera"
        case .microphone: "mic"
        case .cameraAndMicrophone: "video.and.waveform"
        }
    }
}

/// A question a page caused the shell to ask. Shown non-modally inside the tab it
/// belongs to, always attributed to the requesting origin, and answered exactly once.
@MainActor
public final class PagePrompt: Identifiable {
    public enum Kind: Equatable, Sendable {
        case permission(MediaPermission)
        case alert
        case confirm
        case textInput(defaultText: String?)
        case externalApp(scheme: String)
        /// Which of these accounts' passkeys to sign in with.
        case passkeyAccount([String])
        case passkeyNotice(PasskeyNotice)
        /// Loon's own: the site the person signed in to has a page for making a passkey.
        case passkeyOffer
        /// Loon's own: save the password just sent for `account`, or with `update` put it in place of the saved one.
        case passwordSave(account: String, update: Bool)
    }

    /// Why a passkey request ends with nothing made or used.
    public enum PasskeyNotice: Equatable, Sendable {
        /// None for the site here; `takesKeys` offers the engine's own window for a USB key.
        case none(takesKeys: Bool)
        case alreadyMade(account: String)
    }

    public enum Response: Equatable, Sendable {
        case allow, deny
        case ok, cancel
        case text(String?)
        /// The account chosen, by its place in the list.
        case account(Int)
        /// Never for This Site.
        case never
        /// Resolved without the person's answer: the page navigated, crashed or closed.
        case dismissed
    }

    public let id = UUID()
    public let kind: Kind
    public let origin: SiteOrigin?
    /// The top-level page origin when the request came from an embedded frame of another origin.
    public let embeddingOrigin: SiteOrigin?
    public let message: String
    /// The text typed so far into a prompt that asks for text. It stays with the prompt, so switching
    /// tabs or moving the page to another window keeps it until the prompt is answered.
    var draftText: String?
    /// Whether Remember for This Site is ticked. Like `draftText` it stays with the prompt until it is answered.
    var remembersAnswer = false
    private var completion: ((Response) -> Void)?
    /// Keeps a permission answer for the site; nil where the prompt offers no Remember for This Site.
    private var remember: ((Response) -> Void)?

    /// `remember`, given for a permission request, makes the prompt offer Remember for This Site: it is called with
    /// Allow or Don't Allow, before `completion`, when the person answers with it ticked.
    init(kind: Kind, origin: SiteOrigin?, embeddingOrigin: SiteOrigin?, message: String,
         remember: ((Response) -> Void)? = nil, completion: @escaping (Response) -> Void) {
        self.kind = kind
        self.origin = origin
        self.embeddingOrigin = embeddingOrigin == origin ? nil : embeddingOrigin
        self.message = message
        self.remember = remember
        self.completion = completion
    }

    /// Whether the prompt shows Remember for This Site.
    public var offersRemember: Bool { remember != nil }

    public var isResolved: Bool { completion == nil }

    /// The answer used when the prompt is dismissed without a choice (tab closed,
    /// page navigated away): always the least-privileged one.
    public var safeDefault: Response {
        switch kind {
        case .permission, .passkeyOffer, .passwordSave: .deny
        case .alert, .externalApp: .ok
        case .confirm, .passkeyAccount: .cancel
        // Not OK: the site learns nothing from a notice nobody saw.
        case .passkeyNotice: .cancel
        case .textInput: .text(nil)
        }
    }

    /// Whether the page is stopped until this is answered: its own alert, confirm or prompt dialog.
    public var blocksPage: Bool {
        switch kind {
        case .alert, .confirm, .textInput: true
        case .permission, .externalApp, .passkeyAccount, .passkeyNotice, .passkeyOffer, .passwordSave: false
        }
    }

    /// Answers the prompt. Only the person's Allow or Don't Allow is remembered, never an answer given for them when
    /// the page navigated, crashed or closed.
    public func resolve(_ response: Response) {
        guard let completion else { return }
        self.completion = nil
        let remember = self.remember
        self.remember = nil
        if remembersAnswer, response == .allow || response == .deny { remember?(response) }
        completion(response)
    }

    /// Who asks, as the prompt's header names them: the requesting site, never its full address.
    public var siteName: String { origin?.displayName ?? "This page" }

    /// The header's second line when an embedded frame of another site asks.
    public var embeddingNote: String? { embeddingOrigin.map { "embedded in \($0.displayName)" } }

    /// What the site asks or says, read under the header after its name.
    public var request: String {
        switch kind {
        case .permission(let permission): "wants to \(permission.phrase)"
        case .alert, .confirm, .textInput: "says"
        case .externalApp(let scheme): "tried to open a “\(scheme):” link. Loon does not open other apps."
        case .passkeyAccount: "wants you to sign in. Choose an account:"
        case .passkeyNotice(.none):
            "needs a passkey Loon doesn’t have. Sign in another way this time, then add one here."
        case .passkeyNotice(.alreadyMade(let account)): "already has a passkey for “\(account)” in this profile."
        case .passkeyOffer: "can sign you in with Touch ID."
        // The header above names the address; the sentence only the account.
        case .passwordSave(let account, false): account.isEmpty ? "Save this password?" : "Save the password for \(account)?"
        case .passwordSave(let account, true): account.isEmpty ? "Update the saved password?" : "Update the saved password for \(account)?"
        }
    }

    /// The whole question in one sentence, as VoiceOver reads the prompt: the site, any embedding site and the request.
    public var title: String {
        // Loon's own question, about the site rather than from it.
        if case .passwordSave = kind { return "\(siteName): \(request)" }
        let embedded = embeddingNote.map { " (\($0))" } ?? ""
        let end = if case .permission = kind { "." } else { "" }
        return "\(siteName)\(embedded) \(request)\(end)"
    }
}
