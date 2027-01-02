// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// An origin a password may be saved for or handed to: an https site, or http on this Mac's own `localhost`, on a host
/// name in the one form engines report (`PasskeyPage.isSiteName`), so never an IP address and never a Unicode name
/// that only looks like another: such a name reaches Loon, and is shown, as its `xn--` form.
struct PasswordOrigin: Hashable {
    let scheme: String
    let host: String
    let port: Int?

    init?(_ origin: SiteOrigin?) {
        guard let origin, PasskeyPage.isSiteName(origin.host),
              origin.scheme == "https" || (origin.scheme == "http" && origin.host == "localhost") else { return nil }
        scheme = origin.scheme
        host = origin.host
        port = origin.port
    }

    /// The origin `text` writes, as a saved login keeps it; nil for anything else, a path included.
    init?(text: String) {
        guard let url = URL(string: text), url.path().isEmpty, url.query() == nil, url.fragment() == nil, url.user() == nil,
              let origin = PasswordOrigin(SiteOrigin(url: url)), origin.text == text else { return nil }
        self = origin
    }

    /// `https://example.com`, with a port only when it is not the scheme's own.
    var text: String { "\(scheme)://\(host)" + (port.map { ":\($0)" } ?? "") }
    /// What a person reads: the host, with the scheme and port only when they are not https's own.
    var shown: String { SiteOrigin(scheme: scheme, host: host, port: port).displayName }
    /// The host's registrable domain by Loon's public suffix list, which every host of the site shares.
    var site: String { RegistrableDomain.of(host) }
}

/// Which page a saved password may go to. Everything that hands a password to a page passes here first, and the origins
/// come from the engine, never from the page.
enum PasswordRule {
    /// Whether a login saved for `saved` may be handed to the document in a frame whose origin is `frame`, in a tab whose
    /// top document's origin is `top`: all three https (or `localhost`) host names on one registrable domain. A frame
    /// of another site gets nothing, even inside the saved site's page, and so does the saved site's frame inside
    /// another site's page.
    static func mayFill(_ saved: String, frame: SiteOrigin?, top: SiteOrigin?) -> Bool {
        guard let saved = PasswordOrigin(text: saved), let frame = PasswordOrigin(frame), let top = PasswordOrigin(top) else {
            return false
        }
        return frame.site == saved.site && top.site == saved.site
    }

    /// Whether it may be filled as the page loads, with no click: only on the exact origin it was saved on.
    static func fillsOnLoad(_ saved: String, frame: SiteOrigin?, top: SiteOrigin?) -> Bool {
        mayFill(saved, frame: frame, top: top) && PasswordOrigin(frame)?.text == saved
    }

    /// A frame's origin as its engine reports it, when its document is on the web origin it loaded from; nil for a
    /// document with an origin of another kind or one it borrowed: `data:`, `blob:`, `file:`, `about:blank`, `srcdoc`
    /// and sandboxed documents, whose origin is opaque or not their address's.
    static func frameOrigin(reported: SiteOrigin?, address: URL?) -> SiteOrigin? {
        guard let reported, reported.isWeb, reported == SiteOrigin(url: address) else { return nil }
        return reported
    }

    /// The origin a sign-in sent from `frame` in a tab on `top` is saved for; nil where Loon saves none, by the same
    /// rule, so nothing is saved that could never be filled.
    static func savedOrigin(frame: SiteOrigin?, top: SiteOrigin?) -> PasswordOrigin? {
        guard let origin = PasswordOrigin(frame), mayFill(origin.text, frame: frame, top: top) else { return nil }
        return origin
    }
}
