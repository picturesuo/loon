// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The page a passkey request came from, when passkeys work there: an https site, or this Mac's own `localhost`.
///
/// Built from what the engine reports, never from what the page says. The sending document's origin must also be the
/// origin of the page the tab shows, so a sandboxed page (whose origin is opaque), a blank page that borrowed another
/// page's origin and a page already left are all refused.
struct PasskeyPage: Equatable {
    /// The origin as WebAuthn writes it in the signed client data: `https://example.com`, with a port only when it is
    /// not the scheme's own.
    let origin: String
    let host: String
    /// The host's registrable domain, which every host of the site shares.
    var site: String { RegistrableDomain.of(host) }

    init?(origin: SiteOrigin?, committed: URL?) {
        guard let origin, origin == SiteOrigin(url: committed), Self.isSiteName(origin.host),
              origin.scheme == "https" || (origin.scheme == "http" && origin.host == "localhost") else { return nil }
        host = origin.host
        self.origin = "\(origin.scheme)://\(origin.host)" + (origin.port.map { ":\($0)" } ?? "")
    }

    /// Whether this page may make and use passkeys kept for `site` (WebAuthn's relying party ID): its own host, or a
    /// parent of it that is not a public suffix. Everything a passkey is used for passes here first.
    func mayUse(_ site: String) -> Bool {
        guard Self.isSiteName(site) else { return false }
        if site == host { return true }
        // Whole labels only: `ample.com` is no parent of `example.com`.
        guard host.hasSuffix("." + site) else { return false }
        return site == self.site || site.hasSuffix("." + self.site)
    }

    /// Whether `name` is a host name in the one form engines report it in: lowercase ASCII labels with no dot at the
    /// end. An IP address is not one: its last label is a number, or it holds a colon.
    static func isSiteName(_ name: String) -> Bool {
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard name.utf8.count <= 253, let last = labels.last, !isNumber(last) else { return false }
        return labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.utf8.allSatisfy { byte in
                (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                    || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
            }
        }
    }

    /// A label the URL standard reads as part of an IPv4 address: decimal, or hexadecimal after `0x`.
    private static func isNumber(_ label: Substring) -> Bool {
        if !label.isEmpty, label.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) { return true }
        return label.hasPrefix("0x") && label.dropFirst(2).allSatisfy(\.isHexDigit)
    }
}
