// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import XCTest
@testable import LoonBrowser

/// Intent, from the approved plan for Loon's own password manager: "a password goes only to an https (or localhost)
/// page whose top document and target frame are on its registrable domain by Loon's public suffix list; never http,
/// IP, data:, file:, blob:, cross-site frames or look-alikes", and it fills as the page loads only "on the exact saved
/// origin".
final class PasswordSiteRuleTests: XCTestCase {
    /// A host whose registrable domain is known from how it was put together, not from Loon's own rules.
    private struct Host {
        let name: String
        /// Nil for a host no password may reach: an IP address, or a name engines never report in that form.
        let registrable: String?
    }

    /// Public suffixes of every shape the Public Suffix List has, with names people register under them, and names
    /// that only look like them.
    private static let places: [(suffix: String, names: [String])] = [
        ("com", ["example", "ample", "examp1e", "example-com", "a"]),
        ("co.uk", ["example", "bank"]),
        ("github.io", ["alice", "bob"]),
        // `*.ck`, but `!www.ck`.
        ("shop.ck", ["example"]), ("ck", ["www"]),
        ("xn--55qx5d.cn", ["example", "xn--fiq228c"]),
        // On no list, so its last label alone is the suffix.
        ("internal", ["example"]),
    ]

    private static func host(_ random: inout SplitMix64) -> Host {
        func pick<T>(_ from: [T]) -> T { from[random.next(from.count)] }
        switch random.next(16) {
        case 0: return Host(name: "localhost", registrable: "localhost")
        case 1: return Host(name: pick(["127.0.0.1", "10.0.0.1", "0x7f.1", "1", "::1", "[::1]"]), registrable: nil)
        // Look-alikes that reach Loon unconverted, with a trailing dot, or with a character a host never holds.
        case 2: return Host(name: pick(["exаmple.com", "example.com.", ".example.com", "exam ple.com", "example..com", ""]),
                            registrable: nil)
        default:
            let place = pick(places)
            // A page can sit on a public suffix itself, as github.io does.
            if ["github.io", "co.uk"].contains(place.suffix), random.next(10) == 0 {
                return Host(name: place.suffix, registrable: place.suffix)
            }
            let name = pick(place.names)
            let below = (0..<random.next(3)).map { _ in pick(["login", "www", "accounts", "example", "com"]) }
            return Host(name: (below + [name, place.suffix]).joined(separator: "."), registrable: "\(name).\(place.suffix)")
        }
    }

    private struct Origin {
        let scheme: String
        let host: Host
        let port: Int?
        var site: SiteOrigin { SiteOrigin(scheme: scheme, host: host.name, port: port) }
        /// Whether a password may reach this origin at all: https, or http only on this Mac's own localhost.
        var isTrusted: Bool {
            host.registrable != nil && (scheme == "https" || (scheme == "http" && host.name == "localhost"))
        }
        var text: String { "\(scheme)://\(host.name)" + (port.map { ":\($0)" } ?? "") }
    }

    private static func origin(near host: Host, _ random: inout SplitMix64) -> Origin {
        let scheme = ["https", "https", "https", "http", "file", "data", "blob", "ftp"][random.next(8)]
        let port = [nil, nil, 8443, 3000][random.next(4)]
        return Origin(scheme: scheme, host: host, port: port)
    }

    /// A host on the same site as `host` half the time, so that sharing is tried as often as not.
    private static func neighbor(of host: Host, _ random: inout SplitMix64) -> Host {
        guard random.next(2) == 0, let registrable = host.registrable, host.name != "localhost" else { return Self.host(&random) }
        // Under a page that is itself a public suffix, a name below it is a site of its own.
        let isSuffix = places.contains { $0.suffix == host.name }
        let name = ["login", "www", "shop"][random.next(3)] + "." + registrable
        return Host(name: name, registrable: isSuffix ? name : registrable)
    }

    func testAPasswordGoesOnlyToATrustedFrameAndTopOnItsSite() throws {
        var random = SplitMix64(seed: 1029)
        var filled = 0, filledOnLoad = 0, refusedOnSite = 0
        for number in 0..<30_000 {
            let savedHost = Self.host(&random)
            let saved = Origin(scheme: random.next(5) == 0 ? "http" : "https", host: savedHost, port: [nil, 8443][random.next(2)])
            // The frame is on the saved origin itself a quarter of the time, as a returning sign-in page is.
            let frame = random.next(4) == 0 ? saved : Self.origin(near: Self.neighbor(of: savedHost, &random), &random)
            // The top document is the frame's own half the time, as a page's own form is.
            let top = random.next(2) == 0 ? frame : Self.origin(near: Self.neighbor(of: savedHost, &random), &random)
            let what = "case \(number): saved on \(saved.text), frame \(frame.text), top \(top.text)"
            let site: String? = saved.host.registrable
            let sameSite = site != nil && frame.host.registrable == site && top.host.registrable == site
            let expected = saved.isTrusted && frame.isTrusted && top.isTrusted && sameSite
            let fills = PasswordRule.mayFill(saved.text, frame: frame.site, top: top.site)
            XCTAssertEqual(fills, expected, what)
            let onLoad = PasswordRule.fillsOnLoad(saved.text, frame: frame.site, top: top.site)
            XCTAssertEqual(onLoad, expected && frame.text == saved.text, what)
            if fills { filled += 1 } else if sameSite { refusedOnSite += 1 }
            if onLoad { filledOnLoad += 1 }
        }
        // Enough of the cases reach each side of the rule for its silence to mean something.
        XCTAssertGreaterThan(filled, 2_000)
        XCTAssertGreaterThan(filledOnLoad, 200)
        XCTAssertGreaterThan(refusedOnSite, 2_000)
    }

    /// The origin a frame's document has must be the one its address loaded, so a document that borrowed or has no web
    /// origin of its own gets nothing.
    func testAFrameOnlyCountsAsTheWebOriginItLoaded() {
        func origin(_ reported: String?, _ address: String) -> String? {
            PasswordRule.frameOrigin(reported: reported.flatMap { SiteOrigin(url: URL(string: $0)) }, address: URL(string: address))
                .flatMap { PasswordOrigin($0)?.text }
        }
        XCTAssertEqual(origin("https://example.com", "https://example.com/login?next=/#top"), "https://example.com")
        XCTAssertEqual(origin("https://example.com:8443", "https://example.com:8443/"), "https://example.com:8443")
        XCTAssertEqual(origin("http://localhost:3000", "http://localhost:3000/enter"), "http://localhost:3000")
        for (reported, address) in [
            ("https://example.com", "blob:https://example.com/6c9f2a8e-1b7f-4f60-9a51-4b3a2a6b7f10"),
            ("https://example.com", "about:blank"), ("https://example.com", "about:srcdoc"),
            ("https://example.com", "data:text/html,<input type=password>"), (nil, "data:text/html,<input type=password>"),
            ("file:///Users/sam/login.html", "file:///Users/sam/login.html"), ("https://example.com", "https://example.org/"),
            ("https://example.com", "http://example.com/"), (nil, "https://example.com/"),
            ("http://example.com", "http://example.com/"), ("https://127.0.0.1", "https://127.0.0.1/"),
        ] as [(String?, String)] {
            XCTAssertNil(origin(reported, address), "\(reported ?? "no origin") at \(address)")
        }
    }

    /// A saved login keeps an origin, never a page's address, and only one Loon would fill.
    func testASavedOriginReadsBackOnlyInItsOwnForm() {
        for text in ["https://example.com", "https://accounts.example.co.uk:8443", "http://localhost:3000", "https://xn--fiq228c.cn"] {
            XCTAssertEqual(PasswordOrigin(text: text)?.text, text)
        }
        for text in ["https://example.com/", "https://example.com/login", "https://example.com:443", "HTTPS://example.com",
                     "https://sam@example.com", "http://example.com", "https://127.0.0.1", "https://exаmple.com", "example.com",
                     "https://example.com?x", ""] {
            XCTAssertNil(PasswordOrigin(text: text), text)
        }
    }
}
