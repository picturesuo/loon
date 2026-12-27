// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import XCTest
@testable import LoonBrowser

/// Intent, from the approved plan for Touch ID sign-in: "a passkey made for one site is never used for a page outside
/// that site", over https sites and localhost only, with no IP address, opaque origin or public suffix.
final class PasskeySiteRuleTests: XCTestCase {
    /// A host whose registrable domain is known from how it was put together, not from Loon's own rules.
    private struct Host {
        let labels: [String]
        let registrable: String
        var name: String { labels.joined(separator: ".") }
    }

    /// Public suffixes of every shape the Public Suffix List has, with names people register under them. Pairs such as
    /// `ample` and `example` end alike without being parent and child.
    private static let places: [(suffix: String, names: [String])] = [
        ("com", ["example", "ample", "my-bank", "mybank", "a"]),
        ("co.uk", ["example", "ample", "bank"]),
        ("github.io", ["alice", "bob", "example"]),
        // `*.ck`, but `!www.ck`.
        ("shop.ck", ["example", "ample"]), ("ck", ["www"]),
        // `*.kawasaki.jp`, but `!city.kawasaki.jp`.
        ("bank.kawasaki.jp", ["example", "ample"]), ("kawasaki.jp", ["city"]),
        ("xn--55qx5d.cn", ["example", "xn--fiq228c"]),
        // On no list, so its last label alone is the suffix.
        ("internal", ["example", "ample"]),
    ]

    private static func host(_ random: inout SplitMix64) -> Host {
        func pick<T>(_ from: [T]) -> T { from[random.next(from.count)] }
        let place = pick(places)
        let suffix = place.suffix.components(separatedBy: ".")
        // A page can sit on a public suffix itself, as github.io does.
        if ["github.io", "co.uk", "shop.ck"].contains(place.suffix), random.next(8) == 0 {
            return Host(labels: suffix, registrable: place.suffix)
        }
        let name = pick(place.names)
        let below = (0..<random.next(4)).map { _ in pick(["login", "www", "a", "example", "com", "accounts", "x_1", "9"]) }
        return Host(labels: below + [name] + suffix, registrable: "\(name).\(place.suffix)")
    }

    /// A site a page might name: often a fitting one, often one that only looks like it.
    private static func claim(near host: Host, _ random: inout SplitMix64) -> String {
        let start = random.next(host.labels.count)
        let parent = host.labels[start...].joined(separator: ".")
        switch random.next(12) {
        case 0: return "login." + parent
        case 1: return String(parent.dropFirst())
        case 2: return parent + "."
        case 3: return parent.uppercased()
        case 4: return "." + parent
        case 5: return ["", " ", "*", "127.0.0.1", "1", "0x7f.1", "[::1]", "::1", "localhost"][random.next(9)]
        case 6: return parent + ":443"
        default: return parent
        }
    }

    private static func page(_ host: String) -> PasskeyPage? {
        PasskeyPage(origin: SiteOrigin(scheme: "https", host: host, port: nil), committed: URL(string: "https://\(host)/account"))
    }

    func testAPasskeyIsNeverUsableOutsideTheSiteItWasMadeFor() throws {
        var random = SplitMix64(seed: 870)
        var usable = 0, usableElsewhere = 0
        for number in 0..<20_000 {
            let maker = Self.host(&random)
            // Half the time a neighbour under the same registrable domain, so that sharing is tried as often as not.
            let other = Self.host(&random), below = "shop." + maker.registrable
            let onSuffix = maker.registrable == maker.name && Self.places.contains { $0.suffix == maker.name }
            let user = random.next(2) == 0 ? other
                : Host(labels: below.components(separatedBy: "."), registrable: onSuffix ? below : maker.registrable)
            let site = Self.claim(near: random.next(4) == 0 ? user : maker, &random)
            let what = "case \(number): made on \(maker.name) for “\(site)”, used on \(user.name)"
            let makes = try XCTUnwrap(Self.page(maker.name), what), uses = try XCTUnwrap(Self.page(user.name), what)
            XCTAssertTrue(makes.mayUse(maker.name) && makes.mayUse(maker.registrable), "a page's own host and domain work: \(what)")
            guard makes.mayUse(site) else { continue }
            usable += 1
            let labels = site.components(separatedBy: ".")
            XCTAssertEqual(Array(maker.labels.suffix(labels.count)), labels, "only the page's host or a parent of it: \(what)")
            XCTAssertTrue(site == maker.name || labels.count >= maker.registrable.components(separatedBy: ".").count,
                          "never a public suffix above the page: \(what)")
            guard uses.mayUse(site) else { continue }
            usableElsewhere += 1
            XCTAssertEqual(user.registrable, maker.registrable, "one registrable domain: \(what)")
            XCTAssertEqual(Array(user.labels.suffix(labels.count)), labels, what)
        }
        // Enough of the cases reach the rule for its silence to mean something.
        XCTAssertGreaterThan(usable, 3_000)
        XCTAssertGreaterThan(usableElsewhere, 1_000)
    }

    func testAPageMustBeTheSecurePageItsTabShows() {
        func page(_ origin: String?, _ committed: String?) -> String? {
            PasskeyPage(origin: SiteOrigin(url: origin.flatMap(URL.init(string:))), committed: committed.flatMap(URL.init(string:)))?.origin
        }
        XCTAssertEqual(page("https://example.com", "https://example.com/account?x#y"), "https://example.com")
        XCTAssertEqual(page("https://example.com:443", "https://example.com/"), "https://example.com")
        XCTAssertEqual(page("https://example.com:8443", "https://example.com:8443/"), "https://example.com:8443")
        XCTAssertEqual(page("http://localhost:8080", "http://localhost:8080/"), "http://localhost:8080")
        for (origin, committed) in [
            ("http://example.com", "http://example.com/"), ("https://127.0.0.1", "https://127.0.0.1/"),
            ("https://[::1]", "https://[::1]/"), ("http://127.0.0.1:80", "http://127.0.0.1/"), ("http://a.localhost", "http://a.localhost/"),
            // The document that asks is not the page the tab shows.
            ("https://example.com", "https://example.org/"), ("https://example.com", "https://login.example.com/"),
            ("https://example.com", "http://example.com/"), ("https://example.com", "https://example.com:8443/"),
            ("https://example.com", "about:blank"), ("null", "https://example.com/"), ("file:///tmp/a.html", "file:///tmp/a.html"),
        ] {
            XCTAssertNil(page(origin, committed), "\(origin) in a tab on \(committed)")
        }
        XCTAssertNil(page(nil, "https://example.com/"), "a page with no origin of its own")
        XCTAssertNil(page("https://example.com", nil), "a tab that has shown no page")
    }
}
