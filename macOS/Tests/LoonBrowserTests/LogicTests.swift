// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import LoonCore
import XCTest
@testable import LoonBrowser

final class AddressInputTests: XCTestCase {
    let input = AddressInput(searchTemplate: "https://search.example/?q=%s")

    func url(_ text: String) -> String? {
        if case .url(let url) = input.resolve(text) { return url.absoluteString }
        return nil
    }

    func query(_ text: String) -> String? {
        if case .search(let query, _) = input.resolve(text) { return query }
        return nil
    }

    func testURLsAndHosts() {
        XCTAssertEqual(url("https://example.com/a?b=c"), "https://example.com/a?b=c")
        XCTAssertEqual(url("HTTP://Example.com"), "HTTP://Example.com")
        XCTAssertEqual(url("example.com"), "https://example.com")
        XCTAssertEqual(url("docs.example.co.uk/path#frag"), "https://docs.example.co.uk/path#frag")
        XCTAssertEqual(url("localhost:3000"), "http://localhost:3000")
        XCTAssertEqual(url("app.localhost/x"), "http://app.localhost/x")
        XCTAssertEqual(url("192.168.1.20:8080/admin"), "http://192.168.1.20:8080/admin")
        XCTAssertEqual(url("[::1]:8080"), "http://[::1]:8080")
        XCTAssertEqual(url("printer.local"), "http://printer.local")
        XCTAssertEqual(url("xn--bcher-kva.example"), "https://xn--bcher-kva.example")
        XCTAssertEqual(url("  example.com  "), "https://example.com")
        XCTAssertEqual(url("about:blank"), "about:blank")
    }

    func testSearches() {
        XCTAssertEqual(query("swift"), "swift")
        XCTAssertEqual(query("what is a loon"), "what is a loon")
        XCTAssertEqual(query("javascript:alert(1)"), "javascript:alert(1)")
        XCTAssertEqual(query("file:///etc/passwd"), "file:///etc/passwd")
        XCTAssertEqual(query("data:text/html,hi"), "data:text/html,hi")
        XCTAssertEqual(query("user@example.com"), "user@example.com")
        XCTAssertEqual(query("1.5"), "1.5")
        XCTAssertEqual(query("example.c"), "example.c")
        XCTAssertEqual(query("localhost:99999"), "localhost:99999")
        XCTAssertEqual(query("http://exa mple.com"), "http://exa mple.com")
        XCTAssertNil(input.resolve("   "))
    }

    /// Intent: an address is never sent to the search engine (docs/privacy.md, Searches), whatever follows its host.
    func testAnAddressHoldingAnotherAddressOrASpaceAfterItsHostOpens() {
        XCTAssertEqual(url("web.archive.org/web/2024/https://example.com/"), "https://web.archive.org/web/2024/https://example.com/")
        XCTAssertEqual(url("login.example.com/authorize?state=abc123&redirect_uri=https://app.example.com/cb"),
                       "https://login.example.com/authorize?state=abc123&redirect_uri=https://app.example.com/cb")
        XCTAssertEqual(url("https://contoso.sharepoint.com/sites/HR/Shared Documents/Plan%20B.docx"),
                       "https://contoso.sharepoint.com/sites/HR/Shared%20Documents/Plan%20B.docx", "%20 is not encoded again")
        XCTAssertEqual(url("contoso.sharepoint.com/sites/HR/Shared Documents"),
                       "https://contoso.sharepoint.com/sites/HR/Shared%20Documents")
        for text in ["https://example.com is down", "what is https://example.com", "and/or", "and/or in logic", "node.js? pros/cons"] {
            XCTAssertEqual(query(text), text, "still a search")
        }
    }

    /// Intent: an edit of the open https page's address keeps the `https://` the field hides while its host stays, and
    /// is never searched for (docs/privacy.md, Searches).
    func testAnEditOfThePagesAddressStaysOnHTTPSWhileItsHostStays() throws {
        func edited(_ text: String, of page: String) throws -> String? {
            AddressInput.editedAddress(text, of: try XCTUnwrap(URL(string: page)))?.absoluteString
        }
        let salaries = "https://intranet/hr/salaries?id=7"
        XCTAssertEqual(try edited("intranet/hr/salaries?id=8", of: salaries), "https://intranet/hr/salaries?id=8")
        XCTAssertEqual(try edited(" Intranet:8443/hr/annual review ", of: salaries), "https://Intranet:8443/hr/annual%20review")
        XCTAssertEqual(try edited("localhost:8443/admin/users", of: "https://localhost:8443/admin"), "https://localhost:8443/admin/users")
        XCTAssertEqual(try edited("192.168.1.1/status", of: "https://192.168.1.1/"), "https://192.168.1.1/status")
        for text in ["wiki/hr/salaries?id=7", "intranet outage", "intranet.example.com", "ana@intranet", "http://intranet/hr", ""] {
            XCTAssertNil(try edited(text, of: salaries), "\(text) is read as typed")
        }
        XCTAssertNil(try edited("router/status", of: "http://router/"), "a page over plain http is not moved to https")
    }

    func testSearchEncoding() {
        XCTAssertEqual(input.resolve("a&b=c #1+2")?.url.absoluteString, "https://search.example/?q=a%26b%3Dc%20%231%2B2")
        XCTAssertEqual(input.resolve("café")?.url.absoluteString, "https://search.example/?q=caf%C3%A9")
    }
}

final class AddressDisplayTests: XCTestCase {
    func testSchemeIsOnlyHiddenWhenTheChipSaysSecure() {
        XCTAssertEqual(AddressDisplay.make(url: URL(string: "https://example.com/"), hasOnlySecureContent: true),
                       AddressDisplay(text: "example.com", security: .secure, site: "example.com", link: "https://example.com/"))
        XCTAssertEqual(AddressDisplay.make(url: URL(string: "https://example.com/a?b#c"), hasOnlySecureContent: false),
                       AddressDisplay(text: "example.com/a?b#c", security: .mixed, site: "example.com",
                                      link: "https://example.com/a?b#c"))
        XCTAssertEqual(AddressDisplay.make(url: URL(string: "http://example.com/"), hasOnlySecureContent: false),
                       AddressDisplay(text: "http://example.com/", security: .notSecure, site: "example.com",
                                      link: "http://example.com/"))
        XCTAssertEqual(AddressDisplay.make(url: URL(string: "about:blank"), hasOnlySecureContent: false),
                       AddressDisplay(text: "", security: .local))
        XCTAssertEqual(AddressDisplay.make(url: nil, hasOnlySecureContent: false),
                       AddressDisplay(text: "", security: .local))
    }

    /// Plain HTTP to this Mac never leaves it, so it is not flagged as not secure; anything else over HTTP is.
    func testLoopbackHTTPIsNeitherSecureNorFlagged() {
        func security(_ text: String) -> AddressDisplay.Security {
            AddressDisplay.make(url: URL(string: text), hasOnlySecureContent: false).security
        }
        for text in ["http://localhost/", "http://LOCALHOST:8080/x", "http://app.localhost/", "http://127.0.0.1:3000/",
                     "http://127.9.9.9/", "http://[::1]:8080/"] {
            XCTAssertEqual(security(text), .loopback, text)
        }
        for text in ["http://example.com/", "http://128.0.0.1/", "http://localhost.example.com/", "http://[::2]/"] {
            XCTAssertEqual(security(text), .notSecure, text)
        }
        XCTAssertNotEqual(security("https://localhost/"), .loopback, "HTTPS keeps its own states")
        XCTAssertEqual(security("https://localhost/"), .mixed, "as for any HTTPS page with insecure content")
    }

    func testHostlessHTTPSDisplaysWithoutTrapping() {
        XCTAssertEqual(AddressDisplay.make(url: URL(string: "https:x"), hasOnlySecureContent: true).text, "https:x")
        XCTAssertEqual(AddressDisplay.make(url: URL(string: "https:/x"), hasOnlySecureContent: true).text, "https:/x")
    }

    func testLookalikeHostsStayInPunycode() {
        let display = AddressDisplay.make(url: URL(string: "https://xn--pple-43d.com/"), hasOnlySecureContent: true)
        XCTAssertEqual(display.text, "xn--pple-43d.com")
        XCTAssertEqual(display.site, "xn--pple-43d.com", "the site at rest spells the host as the full address does")
    }

    /// The address field at rest shows the site: the host without a leading `www.`; an IP
    /// or loopback host with its port; a file's name; never user info; nothing for a blank page.
    func testTheSiteAtRestForEachKindOfAddress() {
        func site(_ text: String, secure: Bool = true) -> String {
            AddressDisplay.make(url: URL(string: text), hasOnlySecureContent: secure).site
        }
        XCTAssertEqual(site("https://www.docs.example/field-notes/coastal-birds?tide=low#map"), "docs.example")
        XCTAssertEqual(site("https://WWW.Docs.example/"), "Docs.example", "the host keeps the spelling the address has")
        XCTAssertEqual(site("https://shop.docs.example/cart"), "shop.docs.example", "only www. is left out")
        XCTAssertEqual(site("https://www.com/"), "www.com", "www. is kept when no domain would be left")
        XCTAssertEqual(site("https://docs.example:8443/a"), "docs.example", "a named host drops its port")
        XCTAssertEqual(site("http://www.docs.example:8080/a", secure: false), "docs.example")
        XCTAssertEqual(site("http://192.168.1.20:8080/admin", secure: false), "192.168.1.20:8080", "an IP keeps its port")
        XCTAssertEqual(site("https://192.168.1.20/"), "192.168.1.20")
        XCTAssertEqual(site("http://[2001:db8::7]:8080/x", secure: false), "[2001:db8::7]:8080")
        XCTAssertEqual(site("http://127.0.0.1:6000/page/one", secure: false), "127.0.0.1:6000")
        XCTAssertEqual(site("http://localhost:3000/x", secure: false), "localhost:3000", "a loopback name keeps its port")
        XCTAssertEqual(site("http://app.localhost:5173/", secure: false), "app.localhost:5173")
        XCTAssertEqual(site("http://[::1]:8080/", secure: false), "[::1]:8080")
        XCTAssertEqual(site("https://www.xn--pple-43d.com/login"), "xn--pple-43d.com",
                       "an internationalized host stays in the punycode the full address shows")
        XCTAssertEqual(site("file:///Users/someone/Documents/Field%20Notes.pdf", secure: false), "Field Notes.pdf")
        XCTAssertEqual(site("https://name:secret@www.bank.example/account"), "bank.example")
        XCTAssertEqual(site("https://www.mybank.example:secret@attacker.example:8443/login"), "attacker.example",
                       "user info posing as a host never shows")
        XCTAssertEqual(site("about:blank", secure: false), "")
        XCTAssertEqual(AddressDisplay.make(url: nil, hasOnlySecureContent: false).site, "")
        // Without a host there is no site: the address shows from its start in the text field, never in the
        // site's place, where a page-chosen fragment cut at its start would read as a host.
        XCTAssertEqual(site("https:x"), "")
        XCTAssertEqual(site("data:text/plain,hi", secure: false), "")
        XCTAssertEqual(site("about:blank#signin.accounts.bank.example", secure: false), "")
        XCTAssertEqual(site("blob:https://evil.example/5e1f#signin.accounts.bank.example", secure: false), "")
        XCTAssertEqual(site("file:///", secure: false), "")
    }

    /// The tooltip and Copy Link carry the whole address, scheme included, without user info.
    func testTheLinkIsTheWholeAddressWithoutUserInfo() {
        func link(_ text: String) -> String { AddressDisplay.make(url: URL(string: text), hasOnlySecureContent: true).link }
        XCTAssertEqual(link("https://www.docs.example/field-notes?tide=low#map"), "https://www.docs.example/field-notes?tide=low#map")
        XCTAssertEqual(link("https://name:secret@www.bank.example/account"), "https://www.bank.example/account")
        XCTAssertEqual(link("http://127.0.0.1:6000/"), "http://127.0.0.1:6000/")
        XCTAssertEqual(link("about:blank"), "")
    }

    func testSiteOriginDisplay() {
        XCTAssertEqual(SiteOrigin(url: URL(string: "https://example.com:443/x"))?.displayName, "example.com")
        XCTAssertEqual(SiteOrigin(url: URL(string: "https://example.com:8443/x"))?.displayName, "example.com:8443")
        XCTAssertEqual(SiteOrigin(url: URL(string: "http://example.com/x"))?.displayName, "http://example.com")
        XCTAssertNil(SiteOrigin(url: URL(string: "about:blank")))
    }
}

final class DownloadFilenameTests: XCTestCase {
    func testSanitize() {
        XCTAssertEqual(DownloadFilename.sanitize("report.pdf"), "report.pdf")
        XCTAssertEqual(DownloadFilename.sanitize("../../etc/passwd"), "_.._etc_passwd")
        XCTAssertEqual(DownloadFilename.sanitize(".bashrc"), "bashrc")
        XCTAssertEqual(DownloadFilename.sanitize("a:b\\c"), "a_b_c")
        XCTAssertEqual(DownloadFilename.sanitize("invoice\u{202E}fdp.exe"), "invoicefdp.exe")
        XCTAssertEqual(DownloadFilename.sanitize("bell\u{07}name\n.txt"), "bellname.txt")
        XCTAssertEqual(DownloadFilename.sanitize("trailing.  "), "trailing")
        XCTAssertEqual(DownloadFilename.sanitize(""), "download")
        XCTAssertEqual(DownloadFilename.sanitize(nil), "download")
        XCTAssertEqual(DownloadFilename.sanitize("..."), "download")
        let long = String(repeating: "é", count: 300) + ".zip"
        let sanitized = DownloadFilename.sanitize(long)
        XCTAssertLessThanOrEqual(sanitized.utf8.count, 200)
        XCTAssertTrue(sanitized.hasSuffix(".zip"))
    }

    func testUniqueDestination() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "loon-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertEqual(DownloadFilename.uniqueDestination(for: "a.txt", in: directory).lastPathComponent, "a.txt")
        try Data().write(to: directory.appending(path: "a.txt"))
        XCTAssertEqual(DownloadFilename.uniqueDestination(for: "a.txt", in: directory).lastPathComponent, "a (2).txt")
        try Data().write(to: directory.appending(path: "a (2).txt"))
        XCTAssertEqual(DownloadFilename.uniqueDestination(for: "a.txt", in: directory).lastPathComponent, "a (3).txt")
        try Data().write(to: directory.appending(path: "noext"))
        XCTAssertEqual(DownloadFilename.uniqueDestination(for: "noext", in: directory).lastPathComponent, "noext (2)")
    }
}

final class LaunchOptionsTests: XCTestCase {
    let base = LaunchOptions.defaults(home: URL(filePath: "/Users/someone", directoryHint: .isDirectory))

    func testInteractiveDefaults() throws {
        let options = try LaunchOptions.parse([], defaults: base)
        XCTAssertEqual(options.dataDirectory.path(), "/Users/someone/Library/Application%20Support/Loon/")
        XCTAssertEqual(options.downloadsDirectory.path(), "/Users/someone/Downloads/")
        XCTAssertNil(options.backgroundCheckReceipt)
    }

    func testBackgroundCheckIsolatesData() throws {
        let options = try LaunchOptions.parse(["--background-check", "/tmp/r.json", "--data-dir", "/tmp/loon-x",
                                               "--screenshot", "/tmp/s.png", "--discard-profile",
                                               "http://127.0.0.1:8000/"], defaults: base)
        XCTAssertEqual(options.backgroundCheckReceipt?.path(), "/tmp/r.json")
        XCTAssertEqual(options.downloadsDirectory.path(), "/tmp/loon-x/Downloads/")
        XCTAssertEqual(options.startURLs, [URL(string: "http://127.0.0.1:8000/")!])
        XCTAssertTrue(options.discardProfileAfterCheck)
        let held = try LaunchOptions.parse(["--background-check", "/tmp/r.json", "--data-dir", "/tmp/loon-x", "--hold",
                                            "--check-extension", "/tmp/ext.zip", "--await-element", "#summary.valid #result-number"],
                                           defaults: base)
        XCTAssertTrue(held.holdAfterCheck)
        XCTAssertEqual(held.awaitElement, "#summary.valid #result-number")
        XCTAssertEqual(held.checkExtension?.path(), "/tmp/ext.zip")
        let split = try LaunchOptions.parse(["--background-check", "/tmp/r.json", "--data-dir", "/tmp/loon-x", "--split",
                                             "http://127.0.0.1:8000/a", "http://localhost:8000/b"], defaults: base)
        XCTAssertTrue(split.splitView)
        XCTAssertEqual(split.startURLs.count, 2)
        XCTAssertThrowsError(try LaunchOptions.parse(["--background-check", "/tmp/r.json", "--data-dir", "/tmp/loon-x", "--split",
                                                      "http://127.0.0.1:8000/a"], defaults: base), "a split needs two pages")
        XCTAssertThrowsError(try LaunchOptions.parse(["--split", "http://127.0.0.1:8000/a", "http://127.0.0.1:8000/b"], defaults: base),
                             "--split only applies to a background check")
    }

    /// Only --search-template gives a search address that overrides every profile's chosen engine.
    func testOnlyTheFlagGivesASearchTemplate() throws {
        XCTAssertNil(try LaunchOptions.parse([], defaults: base).searchTemplate, "without it each profile's engine is used")
        XCTAssertEqual(try LaunchOptions.parse(["--search-template", "https://find.test/?q=%s"], defaults: base).searchTemplate,
                       "https://find.test/?q=%s")
    }

    func testRejectsUnsafeOrAmbiguousInput() {
        XCTAssertThrowsError(try LaunchOptions.parse(["--background-check", "/tmp/r.json"], defaults: base))
        XCTAssertThrowsError(try LaunchOptions.parse(["file:///etc/hosts"], defaults: base))
        XCTAssertThrowsError(try LaunchOptions.parse(["--unknown"], defaults: base))
        XCTAssertThrowsError(try LaunchOptions.parse(["--data-dir"], defaults: base))
        XCTAssertThrowsError(try LaunchOptions.parse(["--search-template", "https://x/?q="], defaults: base))
        XCTAssertThrowsError(try LaunchOptions.parse(["--search-template", "https:%s"], defaults: base))
        for hostless in ["https:x", "https:/x", "http:///path", "https://"] {
            XCTAssertThrowsError(try LaunchOptions.parse([hostless], defaults: base), hostless)
        }
        XCTAssertEqual(try LaunchOptions.parse(["HTTPS://example.com/a"], defaults: base).startURLs,
                       [URL(string: "HTTPS://example.com/a")!])
        XCTAssertNoThrow(try LaunchOptions.parse(["-NSDocumentRevisionsDebugMode", "YES", "-psn_0_1234"], defaults: base))
    }

    func testBackgroundCheckFlagsNeedBackgroundCheck() throws {
        let checkOnly: [[String]] = [["--screenshot", "/tmp/s.png"], ["--library-screenshot", "/tmp/l.png"],
                                     ["--discard-profile"], ["--hold"], ["--check-extension", "/tmp/ext"],
                                     ["--command-bar", "github"], ["--check-proxy", "8899"], ["--await-element", "#result-number"], ["--app-icon", "stargazer"],
                                     ["--app-icon-date", "2026-12-10"], ["--app-icon-region", "AU"]]
        for flag in checkOnly {
            XCTAssertThrowsError(try LaunchOptions.parse(flag, defaults: base), flag[0]) { error in
                XCTAssertTrue((error as? LaunchOptions.UsageError)?.description.hasSuffix("only apply to --background-check") == true,
                              "\(flag[0]): \(error)")
            }
            XCTAssertNoThrow(try LaunchOptions.parse(["--background-check", "/tmp/r.json", "--data-dir", "/tmp/loon-x"] + flag,
                                                     defaults: base), flag[0])
        }
    }
}

@MainActor
final class SidebarChromeTests: XCTestCase {
    /// Headings, hints, enabled buttons and the address field's placeholder reach WCAG small-text
    /// contrast (4.5:1, WCAG 2 AA) over the color every space can draw (every preset accent, hues all around the wheel
    /// as an Arc space can bring, and gray), at every whole-percent strength the sidebar look editor offers (5 to 40 %,
    /// the approved sidebar plan's piece 7), in light and dark mode.
    func testChromeStaysReadableOverEveryTint() throws {
        let wcagSmallText = 4.5
        let accents = Theme.accentPresets
            + stride(from: 0.0, to: 360, by: 15).map { RGBAColor(sidebarHue: $0, saturation: 1) }
            + [RGBAColor(red: 0.5, green: 0.5, blue: 0.5)]
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            for settings in accents.map({ SpaceSettings(accent: $0) }) {
                for percent in [0] + Array(5...40) {
                    let tint = settings.shownTint(under: percent == 0 ? .neutral : .tinted, strength: Double(percent) / 100)
                    let chrome = SidebarChrome.make(tint: tint, appearance: appearance)
                    XCTAssertGreaterThanOrEqual(chrome.contrast(of: chrome.secondary), wcagSmallText,
                                                "\(name.rawValue) \(tint)")
                    XCTAssertGreaterThanOrEqual(chrome.contrast(of: chrome.tertiary), wcagSmallText,
                                                "\(name.rawValue) \(tint)")
                    XCTAssertGreaterThanOrEqual(chrome.contrast(of: chrome.fieldHint, over: chrome.field),
                                                wcagSmallText, "address placeholder, \(name.rawValue) \(tint)")
                }
            }
        }
    }

    /// Without a tint the chrome keeps its quiet look; it only gets stronger when it has to.
    func testUntintedChromeStaysQuiet() throws {
        let chrome = SidebarChrome.make(tint: RGBAColor(red: 0, green: 0, blue: 0, alpha: 0),
                                        appearance: try XCTUnwrap(NSAppearance(named: .darkAqua)))
        XCTAssertLessThan(chrome.tertiary.alphaComponent, 1)
        XCTAssertLessThanOrEqual(chrome.tertiary.alphaComponent, chrome.secondary.alphaComponent)
    }
}

/// Arc badges favorites with their unread counts (its release notes: "Slack, Twitter, GCal, and Gmail now have custom
/// badging"); Loon reads the count sites put in their titles. The titles are the forms those sites use.
@MainActor
final class FavoriteUnreadCountTests: XCTestCase {
    func testCountsComeFromTheTitlesStartOrAfterInbox() {
        XCTAssertEqual(FavoriteTile.unreadCount(inTitle: "Inbox (3) - someone@example.com - Gmail"), 3)
        XCTAssertEqual(FavoriteTile.unreadCount(inTitle: "(12) Home / X"), 12)
        XCTAssertEqual(FavoriteTile.unreadCount(inTitle: "(2) WhatsApp"), 2)
        XCTAssertEqual(FavoriteTile.unreadCount(inTitle: "(1) Discord | #general | Loon"), 1)
        XCTAssertEqual(FavoriteTile.unreadCount(inTitle: "(20+) Facebook"), 20)
    }

    func testOtherNumbersInParenthesesAreNotCounts() {
        XCTAssertNil(FavoriteTile.unreadCount(inTitle: "Inbox - someone@example.com - Gmail"))
        XCTAssertNil(FavoriteTile.unreadCount(inTitle: "Heat (1995) - IMDb"))
        XCTAssertNil(FavoriteTile.unreadCount(inTitle: "Python 3.13 (64-bit) download"))
        XCTAssertNil(FavoriteTile.unreadCount(inTitle: "(0) Home / X"))
        XCTAssertNil(FavoriteTile.unreadCount(inTitle: "Home / X"))
    }

    func testABadgeShowsAtMost99Plus() {
        XCTAssertEqual(FavoriteTile.badgeText(7), "7")
        XCTAssertEqual(FavoriteTile.badgeText(99), "99")
        XCTAssertEqual(FavoriteTile.badgeText(100), "99+")
    }
}
