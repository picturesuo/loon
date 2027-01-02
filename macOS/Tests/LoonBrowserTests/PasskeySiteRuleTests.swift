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

    /// A public suffix itself: each name one label below it is a site of its own.
    private static func isSuffix(_ host: Host) -> Bool { host.registrable == host.name && places.contains { $0.suffix == host.name } }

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
            let user = random.next(2) == 0 ? other
                : Host(labels: below.components(separatedBy: "."), registrable: Self.isSuffix(maker) ? below : maker.registrable)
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

    /// Intent, from the approved plan for offering Touch ID after a sign-in: "open enroll only when it is https and on
    /// the same main domain as the page signed in to."
    func testLoonOpensOnlyASecureAddressOnTheSiteSignedInTo() throws {
        var random = SplitMix64(seed: 912)
        var opened = 0, refusedElsewhere = 0
        for number in 0..<20_000 {
            let signedIn = Self.host(&random), stranger = Self.host(&random)
            let sibling = Host(labels: ["account"] + signedIn.registrable.components(separatedBy: "."),
                               registrable: Self.isSuffix(signedIn) ? "account.\(signedIn.registrable)" : signedIn.registrable)
            let target = random.next(2) == 0 ? stranger : random.next(3) == 0 ? signedIn : sibling
            let isSameSite = target.registrable == signedIn.registrable
            let name = target.name, own = signedIn.registrable
            let (address, isAllowed): (String, Bool) = switch random.next(14) {
            case 0: ("http://\(name)/passkeys", false)
            case 1: ("https://\(own)@\(name)/passkeys", false)
            case 2: ("https://\(own)%2F@\(name)/", false)
            // A name under the stranger's, so on the same site only when the stranger is.
            case 3: ("https://\(own).\(stranger.name)/passkeys", stranger.registrable == own && !Self.isSuffix(stranger))
            case 4: ("https://not\(own)/passkeys", false)
            case 5: ("https://\(name)./passkeys", false)
            case 6: (["javascript:alert(1)//\(name)", "file:///\(name)", "data:text/html,\(name)", "//\(name)/passkeys", "/passkeys",
                      "", "https://", "https:///\(name)", "loon://\(name)/"][random.next(9)], false)
            case 7: ("https://\(["127.0.0.1", "[::1]", "localhost", "0x7f.1", "1"][random.next(5)])/\(name)", false)
            case 8: ("https://\(name):25/passkeys", false)
            case 9: ("https://\(name.uppercased())/passkeys", isSameSite)
            case 10: ("HTTPS://\(name):8443/passkeys", isSameSite)
            case 11: ("https://\(name)/passkeys?next=https://\(stranger.name)/#\(own)", isSameSite)
            case 12: ("https://\(stranger.name)/\(own)?\(own)#@\(own)", stranger.registrable == own)
            default: ("https://\(name)/passkeys", isSameSite)
            }
            let page = try XCTUnwrap(Self.page(signedIn.name))
            let opens = URL(string: address).map { PasskeySetupPage.mayOpen($0, from: page) } ?? false
            XCTAssertEqual(opens, isAllowed, "case \(number): signed in on \(signedIn.name), published \(address)")
            if opens { opened += 1 } else if !isSameSite { refusedElsewhere += 1 }
        }
        XCTAssertGreaterThan(opened, 3_000)
        XCTAssertGreaterThan(refusedElsewhere, 3_000)
    }

    /// Files read from the sites themselves on Dec 26, 2026. getdropbox.com's names a page on dropbox.com.
    func testTheSetupPageIsFoundOnTheSignInHostThenTheMainDomain() async throws {
        let files = [
            "https://www.paypal.com/.well-known/passkey-endpoints": """
                {"enroll":"https://www.paypal.com/myaccount/security/passkeyLogin/createPasskey",\
                "manage":"https://www.paypal.com/myaccount/security/passkeyLogin/createPasskey"}
                """,
            "https://ebay.com/.well-known/passkey-endpoints": """
                {"enroll":"https://accounts.ebay.com/acctsec/manage/passkeys/create","manage":"https://accounts.ebay.com/acctsec/security-center"}
                """,
            "https://getdropbox.com/.well-known/passkey-endpoints":
                #"{"enroll": "https://www.dropbox.com/account/security", "manage": "https://www.dropbox.com/account/security"}"#,
            "https://123-reg.co.uk/.well-known/passkey-endpoints": "<!DOCTYPE html>\n\n<html lang=\"en-GB\" ",
        ]
        for (host, signInHost, expected) in [
            ("www.paypal.com", "www.paypal.com", "https://www.paypal.com/myaccount/security/passkeyLogin/createPasskey"),
            ("www.ebay.com", "signin.ebay.com", "https://accounts.ebay.com/acctsec/manage/passkeys/create"),
            ("getdropbox.com", "getdropbox.com", nil), ("123-reg.co.uk", "123-reg.co.uk", nil), ("example.com", "example.com", nil),
            ("mail.google.com", "accounts.google.com", "https://myaccount.google.com/signinoptions/passkeys"),
            ("github.com", "github.com", "https://github.com/settings/security"),
            ("outlook.live.com", "login.live.com", "https://account.live.com/proofs/manage"),
        ] {
            let page = try XCTUnwrap(Self.page(host))
            let found = await PasskeySetupPage.address(for: page, signInHost: signInHost) { files[$0.absoluteString].map { Data($0.utf8) } }
            XCTAssertEqual(found?.absoluteString, expected, host)
        }
    }

    /// Intent, from the approved plan: no offer on "a code step". Real sites' addresses; a prompt on the phone shows no field.
    @MainActor
    func testAnAddressTellsASignInStepFromAPageBehindIt() throws {
        for (address, isStep) in [
            ("https://github.com/login", true), ("https://github.com/sessions/two-factor/mobile", true), ("https://github.com/password_reset", true),
            ("https://accounts.google.com/v3/signin/challenge/dp", true), ("https://www.amazon.com/ap/signin", true),
            ("https://www.amazon.com/ap/cvf/approval", true), ("https://login.live.com/ppsecure/post.srf", true),
            ("https://github.com/", false), ("https://mail.google.com/mail/u/0/", false), ("https://www.amazon.com/?ref_=nav_signin", false),
            ("https://outlook.live.com/mail/0/", false), ("https://www.paypal.com/myaccount/summary", false),
            ("https://github.com/anthropics/authors", false),
        ] {
            XCTAssertEqual(PasskeyOffer.isSignInStep(try XCTUnwrap(URL(string: address))), isStep, address)
        }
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
