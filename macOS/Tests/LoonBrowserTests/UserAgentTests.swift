// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonWebKit
import XCTest
@testable import LoonBrowser

/// Sites see Loon as the Safari installed on the Mac, so they serve neither older-Safari workarounds nor a
/// page saying the browser is not supported. Each test gives a Safari version and a macOS version.
@MainActor
final class UserAgentTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory
            .appending(path: "loon-user-agent-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    /// A Safari.app whose Info.plist carries Safari's identifiers and, unless nil, `shortVersion`.
    private func safari(_ shortVersion: String?) throws -> URL {
        let app = folder.appending(path: "\(UUID().uuidString)/Safari.app", directoryHint: .isDirectory)
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": "com.apple.Safari", "CFBundleName": "Safari",
                                   "CFBundlePackageType": "APPL", "CFBundleExecutable": "Safari"]
        if let shortVersion { info["CFBundleShortVersionString"] = shortVersion }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        return app
    }

    private func name(safari app: URL, macOS major: Int, _ minor: Int) -> String {
        WebKitPage.applicationName(
            safariApp: app, operatingSystem: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0))
    }

    /// The installed Safari's version is sent, not the macOS version: a newer Safari on an older macOS says so.
    func testTheInstalledSafarisVersionIsSent() throws {
        XCTAssertEqual(name(safari: try safari("27.2"), macOS: 26, 6), "Version/27.2 Safari/605.1.15")
        XCTAssertEqual(name(safari: try safari("26.1"), macOS: 15, 6), "Version/26.1 Safari/605.1.15")
    }

    /// Safari names itself by major and minor version: a patch release leaves out its third number, and a
    /// version with no minor number gets .0.
    func testTheVersionSentIsMajorAndMinor() throws {
        XCTAssertEqual(name(safari: try safari("18.3.1"), macOS: 15, 3), "Version/18.3 Safari/605.1.15")
        XCTAssertEqual(name(safari: try safari("27"), macOS: 26, 4), "Version/27.0 Safari/605.1.15")
    }

    /// With no Safari, no version in its Info.plist or one that is not a number, macOS 15.n sends the Safari 18.n
    /// it came with.
    func testWithoutAReadableSafariMacOS15SendsTheSafari18ItCameWith() throws {
        XCTAssertEqual(name(safari: folder.appending(path: "Missing/Safari.app"), macOS: 15, 4), "Version/18.4 Safari/605.1.15")
        XCTAssertEqual(name(safari: try safari(nil), macOS: 15, 6), "Version/18.6 Safari/605.1.15")
        XCTAssertEqual(name(safari: try safari("Unknown"), macOS: 15, 5), "Version/18.5 Safari/605.1.15")
    }

    /// From macOS 26 on, Safari shares macOS's version number, so without a readable Safari the macOS version
    /// is sent.
    func testWithoutAReadableSafariMacOS26OnSendsTheMacOSVersion() throws {
        XCTAssertEqual(name(safari: folder.appending(path: "Missing/Safari.app"), macOS: 26, 6), "Version/26.6 Safari/605.1.15")
        XCTAssertEqual(name(safari: try safari(""), macOS: 27, 1), "Version/27.1 Safari/605.1.15")
    }
}

/// What a page and its server see, on this Mac's own Safari.
@MainActor
final class PageUserAgentTests: ShellTestCase {
    /// The page's script and the server it loads from both see this Mac's Safari version, with the rest of
    /// WebKit's user agent as it is.
    func testAPageAndItsServerSeeTheInstalledSafariVersion() async throws {
        let info = try XCTUnwrap(NSDictionary(contentsOf: URL(filePath: "/Applications/Safari.app/Contents/Info.plist")))
        let installed = try XCTUnwrap(info["CFBundleShortVersionString"] as? String).split(separator: ".")
        let majorMinor = "\(installed[0]).\(installed.count > 1 ? installed[1] : "0")"

        let tab = try await openTab("/page/one", title: "Page one")
        let read = try await js("return navigator.userAgent", in: tab)
        let userAgent = try XCTUnwrap(read as? String)
        let engineAndVersion = userAgent.range(of: "AppleWebKit/").map { String(userAgent[$0.lowerBound...]) }
        XCTAssertEqual(engineAndVersion, "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(majorMinor) Safari/605.1.15",
                       "the whole user agent: \(userAgent)")
        XCTAssertEqual(server.requests.last { $0.path == "/page/one" }?.userAgent, userAgent)
    }
}
