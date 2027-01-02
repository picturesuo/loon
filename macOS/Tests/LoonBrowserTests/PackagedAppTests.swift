// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import CoreGraphics
import CryptoKit
import LoonCore
import LoonRuntime
import SQLite3
import XCTest
@testable import LoonBrowser

/// Runs the packaged `Loon.app` executable in `--background-check` mode against the fixture
/// server and checks, from outside the process, that it never showed a window, a Dock icon
/// or took focus. Set LOON_APP_PATH to the built app (scripts/build-macos.sh prints it).
@MainActor
final class PackagedAppTests: XCTestCase {
    func testBuildContainsLocalNotesAndChromeLicense() throws {
        guard let path = ProcessInfo.processInfo.environment["LOON_APP_PATH"] else { throw XCTSkip("supply LOON_APP_PATH") }
        let resources = URL(filePath: path).appending(path: "Contents/Resources")
        let notes = try XCTUnwrap(ReleaseNotes.load(resources.appending(path: "ReleaseNotes.json")))
        XCTAssertFalse(notes.id.isEmpty)
        let notice = try String(contentsOf: resources.appending(path: "Lucide-NOTICE.txt"), encoding: .utf8)
        XCTAssertTrue(notice.contains("ISC License") && notice.contains("MIT License"))
        XCTAssertNotNil(NSImage(contentsOf: resources.appending(path: "AppIcon.icns")))
    }

    /// The app carries Loon's licence and the credits About Loon shows, as the source has them; CEF's licence and
    /// Chromium's credits from the pinned distribution, with CEF's licence word for word in the credits; and the
    /// reason macOS shows when it asks whether Loon may use the Downloads folder.
    func testBuildCarriesItsLicenceCreditsAndTheDownloadsReason() throws {
        guard let path = ProcessInfo.processInfo.environment["LOON_APP_PATH"] else { throw XCTSkip("supply LOON_APP_PATH") }
        let resources = URL(filePath: path).appending(path: "Contents/Resources")
        let root = CreditsTests.app.appending(path: "../..").standardizedFileURL
        XCTAssertEqual(try Data(contentsOf: resources.appending(path: "LICENSE")), try Data(contentsOf: root.appending(path: "LICENSE")))
        XCTAssertEqual(try Data(contentsOf: resources.appending(path: "Credits.html")),
                       try Data(contentsOf: CreditsTests.app.appending(path: "Credits.html")))

        let fetch = Process()
        fetch.executableURL = root.appending(path: "scripts/fetch-cef.sh")
        fetch.arguments = ["--print-path"]
        let output = Pipe()
        fetch.standardOutput = output
        try fetch.run()
        let printed = output.fileHandleForReading.readDataToEndOfFile()
        fetch.waitUntilExit()
        XCTAssertEqual(fetch.terminationStatus, 0)
        let distribution = URL(filePath: String(decoding: printed, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertEqual(try Data(contentsOf: resources.appending(path: "CEF-LICENSE.txt")),
                       try Data(contentsOf: distribution.appending(path: "LICENSE.txt")))
        XCTAssertEqual(try Data(contentsOf: resources.appending(path: "Chromium-CREDITS.html")),
                       try Data(contentsOf: distribution.appending(path: "CREDITS.html")))

        // CEF's licence is written as // comment lines; a line holding only // separates its paragraphs.
        let credits = CreditsTests.words(try CreditsTests.creditsText(resources.appending(path: "Credits.html")))
        let licence = try String(contentsOf: resources.appending(path: "CEF-LICENSE.txt"), encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in CreditsTests.words(line.hasPrefix("//") ? String(line.dropFirst(2)) : String(line)) }
            .joined(separator: "\n")
        let paragraphs = licence.components(separatedBy: "\n\n").map(CreditsTests.words).filter { !$0.isEmpty }
        XCTAssertEqual(paragraphs.count, 4, "copyright, grant, conditions, warranty")
        for paragraph in paragraphs {
            XCTAssertTrue(credits.contains(paragraph), paragraph)
        }

        let bundle = try XCTUnwrap(Bundle(url: URL(filePath: path)))
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "NSDownloadsFolderUsageDescription") as? String,
                       "Loon saves the files you download here.")
    }

    /// The shipped ad and tracker list, converted from EasyList and EasyPrivacy at build time, stays under WebKit's
    /// limit of 150,000 rules per list (maxRuleCount in WebCore's ContentExtensionParser.cpp), compiles in an empty
    /// store, and is shipped with the lists' credit. It ships compressed, named by the digest of its JSON, which
    /// ContentBlocking stores the compiled list under. Prints how long the compile took on this Mac.
    func testShippedContentRulesCompileUnderWebKitsLimitWithTheirCredit() async throws {
        guard let path = ProcessInfo.processInfo.environment["LOON_APP_PATH"] else { throw XCTSkip("supply LOON_APP_PATH") }
        let resources = URL(filePath: path).appending(path: "Contents/Resources")
        let notice = try String(contentsOf: resources.appending(path: "FilterLists-NOTICE.txt"), encoding: .utf8)
        XCTAssertTrue(notice.contains("https://easylist.to/") && notice.contains("Attribution-ShareAlike 3.0"))
        let rules = try XCTUnwrap(Bundle(url: URL(filePath: path))?.urls(forResourcesWithExtension: "xz", subdirectory: "ContentRules")?.first)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rules.deletingLastPathComponent().path(percentEncoded: false)),
                       [rules.lastPathComponent], "one list")
        let json = try NSData(contentsOf: rules).decompressed(using: .lzma) as Data
        let digest = SHA256.hash(data: json).prefix(12).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(rules.lastPathComponent, "\(digest).json.xz")
        let count = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [Any]).count
        XCTAssertGreaterThan(count, 10_000)
        XCTAssertLessThanOrEqual(count, 150_000)
        let store = FileManager.default.temporaryDirectory.appending(path: "loon-rules-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: store) }
        let blocking = ContentBlocking(rules: rules, storeDirectory: store, isEnabled: true, isAllowed: { _, _ in false })
        await blocking.prepare().value
        XCTAssertEqual(blocking.status, .ready)
        let duration = try XCTUnwrap(blocking.compileDuration, "compiled, not found in a fresh store")
        print("\(rules.lastPathComponent): \(count) rules compiled in \(duration) on this Mac")
    }

    /// Chromium's framework carries only its English locales (the approved plan's smaller-app part): Loon sets no
    /// CefSettings.locale, so Chromium runs in en-US and reads its strings from en.lproj whatever the system language.
    func testPackagedChromiumFrameworkCarriesOnlyItsEnglishLocales() throws {
        guard let path = ProcessInfo.processInfo.environment["LOON_APP_PATH"] else { throw XCTSkip("supply LOON_APP_PATH") }
        let resources = URL(filePath: path).appending(path: "Contents/Frameworks/Chromium Embedded Framework.framework/Resources")
        let locales = try FileManager.default.contentsOfDirectory(atPath: resources.path(percentEncoded: false))
            .filter { $0.hasSuffix(".lproj") }
        XCTAssertEqual(locales.filter { $0 != "en.lproj" && !$0.hasPrefix("en_") }, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: resources.appending(path: "en.lproj/locale.pak").path(percentEncoded: false)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: resources.appending(path: "resources.pak").path(percentEncoded: false)),
                      "resources that are not locales are copied")
    }

    /// The hardened runtime stays on and grants only the capture devices a site can ask for, plus loading the
    /// ad hoc signed Chromium framework, whose signature carries no Team ID for library validation to match.
    func testPackagedAppSignatureEntitlesOnlyCaptureDevicesAndTheChromiumFramework() throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let entitlements = try codesign(["-d", "--entitlements", "-", "--xml", appPath])
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: entitlements, format: nil) as? [String: Any])
        XCTAssertEqual(Set(plist.keys), ["com.apple.security.device.camera", "com.apple.security.device.audio-input",
                                         "com.apple.security.cs.disable-library-validation"])
        XCTAssertTrue(plist.values.allSatisfy { $0 as? Bool == true })
        let details = String(decoding: try codesign(["-d", "--verbose=2", appPath], stderr: true), as: UTF8.self)
        let flags = try XCTUnwrap(details.split(whereSeparator: \.isWhitespace)
            .first { $0.hasPrefix("flags=0x") }?.dropFirst("flags=0x".count).prefix { $0.isHexDigit })
        XCTAssertNotEqual(try XCTUnwrap(UInt32(flags, radix: 16)) & 0x10000, 0, "hardened runtime: \(details)")
    }

    /// The packaged bundle claims web links and HTML documents as a viewer, which macOS needs before it lists Loon as a
    /// web browser in System Settings and lets it become the default. It also claims `loon:` links and the
    /// `.loonboost` files it exports the type of, which open as shared Boosts (Boost plan, share piece).
    func testPackagedAppClaimsWebLinksAndHTMLDocuments() throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let info = try XCTUnwrap(Bundle(url: URL(filePath: appPath))?.infoDictionary)
        XCTAssertTrue(DefaultBrowser.declaresWebLinks(info))
        let documents = try XCTUnwrap(info["CFBundleDocumentTypes"] as? [[String: Any]])
        let viewed = documents.filter { $0["CFBundleTypeRole"] as? String == "Viewer" }
            .flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }
        XCTAssertEqual(Set(viewed), ["public.html", "public.xhtml", SharedBoost.typeIdentifier])
        let schemes = (info["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        XCTAssertTrue(schemes.contains(SharedBoost.linkScheme), "\(schemes)")
        let exported = (info["UTExportedTypeDeclarations"] as? [[String: Any]] ?? [])
            .first { $0["UTTypeIdentifier"] as? String == SharedBoost.typeIdentifier }
        let tags = try XCTUnwrap(exported?["UTTypeTagSpecification"] as? [String: Any])
        XCTAssertEqual(tags["public.filename-extension"] as? [String], [SharedBoost.fileExtension])
    }

    /// The packaged app carries every ready-made Boost, each one passing the looks-only checks when read the way the
    /// running app reads them: from the bundle's own Boosts resource folder.
    func testPackagedAppCarriesEveryReadyMadeBoost() throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let folder = try XCTUnwrap(Bundle(url: URL(filePath: appPath))?.url(forResource: "Boosts", withExtension: nil))
        let shipped = BoostPreset.load(from: folder)
        let source = try FileManager.default.contentsOfDirectory(atPath: BoostPresetTests.appBoosts.path(percentEncoded: false))
            .filter { $0.hasSuffix("." + SharedBoost.fileExtension) }
        XCTAssertEqual(Set(shipped.map { $0.file + "." + SharedBoost.fileExtension }), Set(source), "each source preset ships and reads")
        XCTAssertEqual(shipped.map(\.shared), BoostPreset.load(from: BoostPresetTests.appBoosts).map(\.shared))
    }

    /// The bundle is named Loon throughout, its identifier included (plan for renaming Crescent to Loon, part 1;
    /// see "Compatibility identifiers" in docs/macos.md), names its creator for the About panel,
    /// and carries App/Icons/AppIcon.icns, drawn as beanie.png is, and the eight icons the running app chooses from. The icon
    /// file holds no 1x 16 or 32 pt element (ic04, ic05): macOS 26 draws the sizes it takes from those shrunk inside a
    /// gray frame, so Finder's and System Settings' small icons would not show the loon at full size.
    func testPackagedAppIsNamedLoonAndCarriesItsIcon() throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        XCTAssertEqual(URL(filePath: appPath).lastPathComponent, "Loon.app")
        let bundle = try XCTUnwrap(Bundle(url: URL(filePath: appPath)))
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleName") as? String, "Loon")
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String, "Loon")
        XCTAssertEqual(bundle.executableURL?.lastPathComponent, "Loon")
        XCTAssertEqual(bundle.bundleIdentifier, "io.github.picturesuo.loon")
        // The standard About panel shows this line under the version.
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String, "Loon by Good Company Company")
        guard let artwork = Self.iconArtwork else {
            // Built from a source copy without the artwork: the bundle names no icon and holds none.
            XCTAssertNil(bundle.object(forInfoDictionaryKey: "CFBundleIconFile"))
            XCTAssertNil(bundle.url(forResource: "AppIcon", withExtension: "icns"))
            XCTAssertNil(bundle.url(forResource: "Icons", withExtension: nil))
            return
        }
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String, "AppIcon")
        let iconURL = try XCTUnwrap(bundle.url(forResource: "AppIcon", withExtension: "icns"))
        let icon = try XCTUnwrap(NSImage(contentsOf: iconURL))
        let sizes = Set(icon.representations.map(\.pixelsWide))
        XCTAssertEqual(sizes, [128, 256, 512, 1024])
        let elements = try icnsElementTypes(iconURL)
        XCTAssertFalse(elements.contains("ic04") || elements.contains("ic05"), "elements: \(elements)")
        XCTAssertTrue(icon.representations.allSatisfy { $0.pixelsWide == $0.pixelsHigh }, "every size stays square")
        // The packed artwork is Beanie, the icon chosen for a Loon that is not running. Each size is a drawing of its
        // own, so each is held to Beanie's picture for that size. Classic, the nearest other icon, differs by over 2.
        for rep in icon.representations {
            let name = rep.pixelsWide <= 256 ? "beanie-\(rep.pixelsWide).png" : "beanie.png"
            let drawing = try XCTUnwrap(NSImage(contentsOf: artwork.deletingLastPathComponent().appending(path: name)), name)
            let packed = NSImage(size: rep.size)
            packed.addRepresentation(rep)
            XCTAssertLessThanOrEqual(try XCTUnwrap(meanDifference(packed, drawing)), 1, "\(rep.pixelsWide) px")
        }

        // The pictures in App/Icons, as they are: the eight icons at 1024 x 1024 and at each size the app shows them,
        // each one decoding, and nothing else.
        let icons = try XCTUnwrap(bundle.resourceURL).appending(path: "Icons", directoryHint: .isDirectory)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: icons.path(percentEncoded: false)).sorted(),
                       AppIcon.allCases.flatMap { icon in
                           ["\(icon.id).png", "\(icon.id)-dock.png"] + AppIconController.drawnPixels.map { "\(icon.id)-\($0).png" }
                       }.sorted())
        for name in AppIcon.allCases.flatMap({ [$0.id, "\($0.id)-dock"] }) {
            let packed = try Data(contentsOf: icons.appending(path: "\(name).png"))
            let rep = try XCTUnwrap(NSBitmapImageRep(data: packed), "\(name).png decodes")
            XCTAssertEqual([rep.pixelsWide, rep.pixelsHigh], name.hasSuffix("-dock") ? [256, 256] : [1024, 1024], name)
            XCTAssertEqual(rep.colorAt(x: 0, y: 0)?.alphaComponent, 0, "\(name)'s corner is clear")
            XCTAssertEqual(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.alphaComponent, 1, "\(name)'s middle is solid")
            XCTAssertEqual(packed, try Data(contentsOf: artwork.deletingLastPathComponent().appending(path: "\(name).png")),
                           "\(name).png is the source's artwork, byte for byte")
        }
    }

    /// A hidden run told to follow the seasons reports the icon its day and region resolve to, and that the app
    /// found that icon's artwork in its bundle and showed it; a pinned icon ignores the day (docs/macos.md, "App icon").
    func testPackagedAppResolvesItsIconBySeasonRegionAndChoice() throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-icon-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        func icon(_ arguments: [String]) throws -> [String: Any] {
            let run = work.appending(path: UUID().uuidString)
            let receiptURL = run.appending(path: "receipt.json")
            let process = Process()
            process.executableURL = URL(filePath: appPath).appending(path: "Contents/MacOS/Loon")
            process.arguments = ["--background-check", receiptURL.path(percentEncoded: false),
                                 "--data-dir", run.appending(path: "data").path(percentEncoded: false), "--discard-profile"] + arguments
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "\(arguments)")
            let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any])
            XCTAssertEqual(receipt["windowVisible"] as? Bool, false)
            XCTAssertEqual(receipt["dockIconShown"] as? Bool, false)
            return try XCTUnwrap(receipt["appIcon"] as? [String: Any], "\(receipt)")
        }
        let expected: [(arguments: [String], choice: String, icon: String, southern: Bool)] = [
            (["--app-icon-date", "2026-04-12", "--app-icon-region", "US", "--app-icon", "seasonal"], "seasonal", "spring", false),
            (["--app-icon-date", "2026-12-10", "--app-icon-region", "US", "--app-icon", "seasonal"], "seasonal", "winter", false),
            (["--app-icon-date", "2026-12-10", "--app-icon-region", "AU", "--app-icon", "seasonal"], "seasonal", "summer", true),
            (["--app-icon-date", "2026-12-10", "--app-icon-region", "US", "--app-icon", "stargazer"], "stargazer", "stargazer", false),
        ]
        for row in expected {
            let found = try icon(row.arguments)
            XCTAssertEqual(found["choice"] as? String, row.choice, "\(row.arguments)")
            XCTAssertEqual(found["icon"] as? String, row.icon, "\(row.arguments)")
            XCTAssertEqual(found["southern"] as? Bool, row.southern, "\(row.arguments)")
            XCTAssertEqual(found["applied"] as? Bool, Self.iconArtwork != nil, "the artwork is in the bundle and was shown: \(row.arguments)")
        }
    }

    /// App/Icons/beanie.png, the bundle's icon, in the source these tests were built from, or nil in a source
    /// copy without the artwork, whose app scripts/build-macos.sh builds with the generic icon.
    static var iconArtwork: URL? {
        let url = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../App/Icons/beanie.png").standardizedFileURL
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) ? url : nil
    }

    /// The four-character type of each element in an .icns file, in file order: after the 8-byte "icns" header,
    /// each element is its type, its big-endian length counting this 8-byte prefix, and its data.
    private func icnsElementTypes(_ url: URL) throws -> [String] {
        let data = try Data(contentsOf: url)
        XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "icns")
        var types: [String] = []
        var offset = 8
        while offset + 8 <= data.count {
            types.append(String(decoding: data[offset..<offset + 4], as: UTF8.self))
            let length = data[offset + 4..<offset + 8].reduce(0) { $0 << 8 | Int($1) }
            guard length >= 8 else { break }
            offset += length
        }
        return types
    }

    /// The mean difference per color channel (0-255) of two images drawn at 16 x 16.
    private func meanDifference(_ a: NSImage, _ b: NSImage) -> Double? {
        func pixels(_ image: NSImage) -> [UInt8]? {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 64, bitsPerPixel: 32),
                  let context = NSGraphicsContext(bitmapImageRep: rep), let data = rep.bitmapData else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            image.draw(in: NSRect(x: 0, y: 0, width: 16, height: 16))
            NSGraphicsContext.restoreGraphicsState()
            return Array(UnsafeBufferPointer(start: data, count: 16 * 64))
        }
        guard let x = pixels(a), let y = pixels(b) else { return nil }
        return Double(zip(x, y).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(x.count)
    }

    private func codesign(_ arguments: [String], stderr: Bool = false) throws -> Data {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/codesign")
        process.arguments = arguments
        let pipe = Pipe()
        if stderr { process.standardError = pipe } else { process.standardOutput = pipe }
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return data
    }

    func testPackagedAppBrowsesInTheBackground() async throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let server = try FixtureServer()
        defer { server.stop() }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let receiptURL = work.appending(path: "receipt.json")
        let screenshotURL = (ProcessInfo.processInfo.environment["LOON_TEST_ARTIFACTS"].map {
            URL(filePath: $0, directoryHint: .isDirectory)
        } ?? work).appending(path: "00-packaged-app.png")

        let process = Process()
        process.executableURL = URL(filePath: appPath).appending(path: "Contents/MacOS/Loon")
        process.arguments = ["--background-check", receiptURL.path(percentEncoded: false),
                             "--data-dir", work.appending(path: "data").path(percentEncoded: false),
                             "--screenshot", screenshotURL.path(percentEncoded: false), "--discard-profile",
                             server.url("/xfo").absoluteString, server.url("/cookie").absoluteString,
                             server.url("/page/third").absoluteString]
        try process.run()

        // Watch the process from outside while it runs.
        var sawApp = false
        var violations: [String] = []
        while process.isRunning {
            if let app = NSRunningApplication(processIdentifier: process.processIdentifier) {
                sawApp = true
                // `.regular` is the only policy with a Dock icon and menu bar.
                if app.activationPolicy == .regular { violations.append("regular activation policy (Dock icon)") }
                if app.isActive { violations.append("became active") }
            }
            let onScreen = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                .filter { ($0[kCGWindowOwnerPID as String] as? Int32) == process.processIdentifier }
            if !onScreen.isEmpty { violations.append("\(onScreen.count) on-screen window(s)") }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(sawApp, "the app registered as a running application")
        XCTAssertEqual(Array(Set(violations)), [])
        XCTAssertEqual(process.terminationStatus, 0)

        let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any])
        XCTAssertEqual(receipt["ok"] as? Bool, true, "\(receipt)")
        XCTAssertEqual(receipt["activationPolicy"] as? String, "prohibited")
        XCTAssertEqual(receipt["windowVisible"] as? Bool, false)
        XCTAssertEqual(receipt["appActive"] as? Bool, false)
        XCTAssertEqual(receipt["sameDataStoreForAllTabs"] as? Bool, true)
        XCTAssertEqual(receipt["profileDiscarded"] as? Bool, true)
        let icon = try XCTUnwrap(receipt["appIcon"] as? [String: Any])
        if Self.iconArtwork != nil {
            XCTAssertEqual(icon["file"] as? String, "AppIcon")
            XCTAssertEqual(icon["resource"] as? String, "AppIcon.icns", "the running app found its icon in the bundle")
        } else {
            XCTAssertTrue(icon["file"] is NSNull, "built without the artwork, the app names no icon: \(icon)")
            XCTAssertTrue(icon["resource"] is NSNull, "\(icon)")
        }
        let tabs = try XCTUnwrap(receipt["tabs"] as? [[String: Any]])
        XCTAssertEqual(tabs.map { $0["title"] as? String }, ["Framing Forbidden", "Cookie loon_session=xfo-ok", "Page third"])
        XCTAssertEqual(tabs.first?["address"] as? String, server.url("/xfo").absoluteString)
        XCTAssertTrue(FileManager.default.fileExists(atPath: screenshotURL.path(percentEncoded: false)))
        let rows = try XCTUnwrap(receipt["sidebar"] as? [[String: Any]])
        XCTAssertEqual(rows.filter { $0["section"] as? String == "temporary" && $0["row"] as? String == "tab" }.compactMap { $0["title"] as? String },
                       ["Framing Forbidden", "Cookie loon_session=xfo-ok", "Page third"], "the opened pages are rows in the sidebar")
    }

    /// The packaged app opens the command bar hidden, types a search and reports what it lists.
    func testPackagedAppCommandBarSearchesInTheBackground() async throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let server = try FixtureServer()
        defer { server.stop() }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-bar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let artifacts = ProcessInfo.processInfo.environment["LOON_TEST_ARTIFACTS"].map { URL(filePath: $0, directoryHint: .isDirectory) } ?? work
        func run(query: String, shot: String) throws -> [String: Any] {
            let receiptURL = work.appending(path: "receipt-\(shot).json")
            let process = Process()
            process.executableURL = URL(filePath: appPath).appending(path: "Contents/MacOS/Loon")
            process.arguments = ["--background-check", receiptURL.path(percentEncoded: false),
                                 "--data-dir", work.appending(path: "data-\(shot)").path(percentEncoded: false),
                                 "--screenshot", artifacts.appending(path: "\(shot).png").path(percentEncoded: false),
                                 "--command-bar", query, "--discard-profile",
                                 server.url("/page/alpha").absoluteString, server.url("/page/beta").absoluteString]
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any])
        }
        let normal = try run(query: "", shot: "80-packaged-command-bar")
        let all = try XCTUnwrap((normal["commandBar"] as? [String: Any])?["results"] as? [[String: Any]])
        // With nothing typed: the recent tab that is not the one shown, and nothing else.
        let shown = try XCTUnwrap(normal["selectedTitle"] as? String)
        let other = try XCTUnwrap(["Page alpha": "Page beta", "Page beta": "Page alpha"][shown], "a page is shown: \(shown)")
        XCTAssertEqual((normal["commandBar"] as? [String: Any])?["lines"] as? [String],
                       [other])
        XCTAssertEqual(all.compactMap { $0["kind"] as? String }, ["Tab"])
        XCTAssertEqual((normal["commandBar"] as? [String: Any])?["selected"] as? NSNull, NSNull(),
                       "with nothing typed nothing is chosen")
        let filtered = try run(query: "beta", shot: "81-packaged-command-bar-filtered")
        let bar = try XCTUnwrap(filtered["commandBar"] as? [String: Any])
        XCTAssertEqual((bar["results"] as? [[String: Any]])?.compactMap { $0["title"] as? String }, ["Page beta", "Search Google"],
                       "a matching item is followed by the explicit open-or-search action, named by a new profile's engine")
        XCTAssertEqual(filtered["windowVisible"] as? Bool, false)
        XCTAssertEqual(filtered["appActive"] as? Bool, false)
        let none = try run(query: "nothing-like-this", shot: "82-packaged-command-bar-no-match")
        let empty = try XCTUnwrap(none["commandBar"] as? [String: Any])
        XCTAssertEqual((empty["results"] as? [[String: Any]])?.compactMap { $0["kind"] as? String }, ["Search the web"],
                       "with no item matching, the only row is the explicit search action")
        XCTAssertEqual(empty["selected"] as? Int, 0)
        XCTAssertNil(empty["message"] as? String)
    }

    // MARK: Library restore after a kill

    /// A library written by LoonCore (as a previous session would leave it) is shown by the
    /// packaged app; a page the app opens is committed before it is SIGKILLed; a second launch
    /// restores the same rows, nesting, order, customization and selection, loading only the
    /// selected page.
    func testPackagedAppRestoresTheLibraryAfterBeingKilled() async throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let server = try FixtureServer()
        defer { server.stop() }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-restore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let data = work.appending(path: "data", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)

        // A previous session's library: a customized space, nested kept folders, a favorite, a second space.
        let store = try LoonStore(url: data.appending(path: StorageNames.database))
        let space = store.state.selectedSpaceID
        let profile = store.state.selectedProfile.id
        var settings = SpaceSettings()
        settings.accent = RGBAColor(red: 0.17, green: 0.62, blue: 0.56)
        settings.tint = RGBAColor(red: 0.17, green: 0.62, blue: 0.56, alpha: 0.2)
        let projects = NodeID(), drafts = NodeID()
        try store.perform([
            .renameProfile(profile, name: "Casey"),
            .renameSpace(space, name: "Studio"), .setSpaceIcon(space, icon: "paintpalette"),
            .updateSpaceSettings(space, settings), .setSidebarWidth(300),
            .createSpace(profileID: profile, name: "Errands", icon: "cart"),
            .createFolder(id: projects, title: "Projects", at: Location(.kept(store.state.selectedProfile.id))),
            .createFolder(id: drafts, title: "Drafts", at: Location(.kept(store.state.selectedProfile.id), parent: projects)),
            .openTab(url: server.url("/page/kept"), title: "Page kept", at: Location(.kept(store.state.selectedProfile.id), parent: drafts)),
            .openTab(url: server.url("/page/fav"), title: "Page fav", at: Location(.favorites(profile))),
            .openTab(url: server.url("/page/old"), title: "Page old", at: Location(.temporary(space))),
        ])
        store.close()

        let first = try await runPackaged(appPath, data: data, receipt: work.appending(path: "r1.json"),
                                          extra: ["--hold"], urls: [server.url("/page/new")], killAfterReceipt: true)
        XCTAssertEqual(first.status, SIGKILL, "the first run was killed while holding")
        XCTAssertEqual(first.receipt["ok"] as? Bool, true, "\(first.receipt)")
        let second = try await runPackaged(appPath, data: data, receipt: work.appending(path: "r2.json"),
                                           screenshot: artifacts().appending(path: "01-packaged-restored.png"),
                                           extra: ["--discard-profile"])
        XCTAssertEqual(second.status, 0, "\(second.receipt)")

        func rows(_ receipt: [String: Any]) -> [String] {
            (receipt["sidebar"] as? [[String: Any]] ?? []).map { row in
                ["row", "section", "title", "depth", "expanded", "selected", "id"].map { "\(row[$0] ?? "-")" }.joined(separator: "|")
            }
        }
        XCTAssertEqual(rows(second.receipt), rows(first.receipt), "same rows, nesting, order and selection after the kill")
        let titles = (second.receipt["sidebar"] as? [[String: Any]] ?? []).compactMap { row -> String? in
            guard let title = row["title"] as? String, let depth = row["depth"] as? Int else { return nil }
            return String(repeating: "  ", count: depth) + title
        }
        XCTAssertEqual(titles, ["Page fav", "Projects", "  Drafts", "    Page kept", "Page new", "Page old"])
        XCTAssertEqual(second.receipt["selectedTitle"] as? String, "Page new", "the page opened before the kill is still selected")
        let space2 = try XCTUnwrap(second.receipt["space"] as? [String: Any])
        XCTAssertEqual(space2["name"] as? String, "Studio")
        XCTAssertEqual(space2["icon"] as? String, "paintpalette")
        XCTAssertEqual(space2["accent"] as? String, "#2b9e8fff")
        XCTAssertEqual(space2["sidebarWidthShown"] as? Double ?? 0, 300, accuracy: 1)
        XCTAssertEqual(second.receipt["spaces"] as? [String], ["Studio", "Errands"])
        XCTAssertEqual(second.receipt["profiles"] as? [String], ["Casey"])
        let tabs = try XCTUnwrap(second.receipt["tabs"] as? [[String: Any]])
        XCTAssertEqual(tabs.map { $0["title"] as? String }, ["Page new"], "only the selected page loads")
        let loaded = (second.receipt["sidebar"] as? [[String: Any]] ?? []).filter { $0["loaded"] as? Bool == true }
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(server.count("/page/kept"), 0, "unselected kept pages stay unloaded")

        // The library on disk agrees.
        let reopened = try LoonStore(url: data.appending(path: StorageNames.database))
        defer { reopened.close() }
        XCTAssertEqual(reopened.state.children(of: .temporary(space)).map(\.title), ["Page new", "Page old"])
        XCTAssertEqual(reopened.state.selectedSpace.selectedNodeID.flatMap { reopened.state.nodes[$0]?.title }, "Page new")
    }

    // MARK: Split view

    /// The packaged app shows an editor and a chat side by side, hidden; SIGKILLed while holding, it
    /// comes back with the same two pages in the same order, the same share and the same focused side,
    /// and loads both of them.
    func testPackagedAppRestoresASplitViewAfterBeingKilled() async throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let server = try FixtureServer()
        defer { server.stop() }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-split-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let data = work.appending(path: "data", directoryHint: .isDirectory)
        let chat = URL(string: "http://localhost:\(server.port)/split-chat")!

        let first = try await runPackaged(appPath, data: data, receipt: work.appending(path: "r1.json"),
                                          screenshot: artifacts().appending(path: "90-packaged-split.png"),
                                          extra: ["--hold", "--split"], urls: [server.url("/split-docs"), chat], killAfterReceipt: true)
        XCTAssertEqual(first.status, SIGKILL, "the first run was killed while holding")
        XCTAssertEqual(first.receipt["ok"] as? Bool, true, "\(first.receipt)")
        let split = try XCTUnwrap(first.receipt["splitView"] as? [String: Any], "\(first.receipt)")
        XCTAssertEqual(split["leadingTitle"] as? String, "Project Notes")
        XCTAssertEqual(split["trailingTitle"] as? String, "Team Chat")
        XCTAssertEqual(split["focused"] as? String, "leading")
        XCTAssertEqual(split["leadingFraction"] as? Double, 0.5)
        XCTAssertGreaterThanOrEqual(split["trailingWidth"] as? Double ?? 0, 320)
        XCTAssertEqual(first.receipt["windowVisible"] as? Bool, false)
        XCTAssertEqual(first.receipt["appActive"] as? Bool, false)

        let second = try await runPackaged(appPath, data: data, receipt: work.appending(path: "r2.json"),
                                           screenshot: artifacts().appending(path: "91-packaged-split-restored.png"),
                                           extra: ["--discard-profile"])
        XCTAssertEqual(second.status, 0, "\(second.receipt)")
        let restored = try XCTUnwrap(second.receipt["splitView"] as? [String: Any], "\(second.receipt)")
        for key in ["leadingTitle", "trailingTitle", "focused"] {
            XCTAssertEqual(restored[key] as? String, split[key] as? String, key)
        }
        XCTAssertEqual(restored["leadingFraction"] as? Double, 0.5)
        let tabs = try XCTUnwrap(second.receipt["tabs"] as? [[String: Any]])
        XCTAssertEqual(tabs.map { $0["title"] as? String }, ["Project Notes", "Team Chat"], "both sides load")
        XCTAssertEqual(second.receipt["selectedTitle"] as? String, "Project Notes")

        let reopened = try LoonStore(url: data.appending(path: StorageNames.database))
        defer { reopened.close() }
        let saved = try XCTUnwrap(reopened.state.splitViews[reopened.state.selectedSpaceID])
        XCTAssertEqual(saved.members.compactMap { reopened.state.nodes[$0]?.title }, ["Project Notes", "Team Chat"])
    }

    // MARK: Deleted profile's data

    /// A profile whose page stored site data in the packaged app is deleted (the library records
    /// it, as when Loon quits or crashes right after a deletion); the next packaged launch removes
    /// that profile's website data store and retires the record.
    func testPackagedAppRemovesADeletedProfilesDataOnLaunch() async throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let server = try FixtureServer()
        defer { server.stop() }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-deleted-profile-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let data = work.appending(path: "data", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let library = data.appending(path: StorageNames.database)
        let store = try LoonStore(url: library)
        let deleted = store.state.selectedProfile.id
        store.close()
        // The packaged app keeps profile stores under its own bundle identifier.
        let bundleID = try XCTUnwrap(Bundle(url: URL(filePath: appPath))?.bundleIdentifier)
        let websiteStore = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/WebKit/\(bundleID)/WebsiteDataStore/\(deleted.rawValue.uuidString.lowercased())")

        let first = try await runPackaged(appPath, data: data, receipt: work.appending(path: "r1.json"),
                                          urls: [server.url("/site-data?v=packaged")])
        XCTAssertEqual(first.status, 0, "\(first.receipt)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: websiteStore.path(percentEncoded: false)), "the profile's store is on disk")

        let edit = try LoonStore(url: library)
        let remaining = ProfileID()
        try edit.perform([.createProfile(id: remaining, name: "Remaining"), .selectProfile(remaining), .deleteProfile(deleted)])
        XCTAssertEqual(edit.pendingProfileRemovals, [deleted])
        edit.close()

        let second = try await runPackaged(appPath, data: data, receipt: work.appending(path: "r2.json"), extra: ["--discard-profile"])
        XCTAssertEqual(second.status, 0, "\(second.receipt)")
        XCTAssertEqual(second.receipt["pendingProfileRemovals"] as? [String], [], "\(second.receipt)")
        XCTAssertEqual((second.receipt["profileRemovalFailures"] as? [String: Any])?.isEmpty, true)
        XCTAssertEqual(second.receipt["profileDiscarded"] as? Bool, true, "the remaining test profile's store is discarded")
        XCTAssertFalse(FileManager.default.fileExists(atPath: websiteStore.path(percentEncoded: false)), "the deleted profile's store is gone")
        let reopened = try LoonStore(url: library)
        defer { reopened.close() }
        XCTAssertEqual(reopened.pendingProfileRemovals, [])
        XCTAssertEqual(reopened.state.orderedProfiles.map(\.id), [remaining])
    }

    // MARK: Library from before the rename

    /// `Fixtures/pre-rename-library/crs.sqlite` was written by CRSCore before the browser was
    /// renamed Crest (commit f5af21b) then Loom and then Loon, under the first file name. The packaged app
    /// renames it to `loon.sqlite` and keeps the same profile, spaces, nodes, settings and archive.
    func testPreRenameLibraryRestoresUnderLoon() async throws {
        try await restoresUnderLoon(StorageNames.Legacy.crs, screenshot: "04-packaged-pre-rename.png")
    }

    /// The same library as a Crest build left it, under `crest.sqlite`: Crest kept the file format,
    /// so only the name differs.
    func testCrestLibraryRestoresUnderLoon() async throws {
        try await restoresUnderLoon(StorageNames.Legacy.crest, screenshot: "04-packaged-crest-library.png")
    }

    private func restoresUnderLoon(_ era: StorageNames.Legacy, screenshot: String) async throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let server = try FixtureServer()
        defer { server.stop() }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-prerename-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let data = work.appending(path: "data", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/pre-rename-library/crs.sqlite", withExtension: nil))
        try FileManager.default.copyItem(at: fixture, to: data.appending(path: era.database))
        func id(_ suffix: String) -> String { "0D5A3C9E-7B21-4F6A-9C1E-2B8D4A6F1E\(suffix)" }

        // A launch URL keeps the restored kept tab unloaded, so nothing leaves the machine.
        let run = try await runPackaged(appPath, data: data, receipt: work.appending(path: "r.json"),
                                        screenshot: artifacts().appending(path: screenshot),
                                        extra: ["--discard-profile"], urls: [server.url("/page/new")])
        XCTAssertEqual(run.status, 0, "\(run.receipt)")
        XCTAssertEqual(run.receipt["profileIdentifier"] as? String, id("01"), "same profile, so the same website data store")
        XCTAssertEqual(run.receipt["profiles"] as? [String], ["Casey"])
        XCTAssertEqual(run.receipt["spaces"] as? [String], ["Studio", "Errands"])
        let space = try XCTUnwrap(run.receipt["space"] as? [String: Any])
        XCTAssertEqual(space["name"] as? String, "Studio")
        XCTAssertEqual(space["icon"] as? String, "paintpalette")
        XCTAssertEqual(space["accent"] as? String, "#2b9e8fff")
        XCTAssertEqual(space["tint"] as? String, "#2b9e8f33")
        XCTAssertEqual(space["sidebarWidthSetting"] as? Double, 300)
        XCTAssertEqual(space["compactMode"] as? Bool, true)
        let rows = (run.receipt["sidebar"] as? [[String: Any]] ?? []).compactMap { row -> String? in
            guard let title = row["title"] as? String, let depth = row["depth"] as? Int else { return nil }
            let suffix = (row["id"] as? String).map { $0.hasPrefix(id("")) ? " " + $0.suffix(2) : "" } ?? ""
            return "\(row["section"] ?? ""):" + String(repeating: "  ", count: depth) + title + suffix
        }
        XCTAssertEqual(rows, ["favorites:Favorite page 14", "kept:Projects 11", "kept:  Drafts 12",
                              "kept:    My kept page 13", "kept:Example App 15", "temporary:Page new",
                              "temporary:Temporary page 16"])
        let library = try XCTUnwrap(run.receipt["library"] as? [String: Any])
        let archived = (library["sections"] as? [[String: Any]] ?? []).flatMap { $0["entries"] as? [[String: Any]] ?? [] }
        XCTAssertEqual(archived.compactMap { $0["title"] as? String }, ["Closed page"])

        // The library on disk is the pre-rename one under its new name, now with the page this run opened.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: data.path(percentEncoded: false))
            .filter { $0.hasPrefix("crs.") || $0.hasPrefix("crest.") }, [], "nothing is left under an earlier name")
        let reopened = try LoonStore(url: data.appending(path: StorageNames.database))
        defer { reopened.close() }
        let state = reopened.state
        XCTAssertEqual(state.selectedProfile.id.description, id("01"))
        let studio = try XCTUnwrap(state.spaces.values.first { $0.name == "Studio" })
        XCTAssertEqual(studio.id.description, id("02"))
        XCTAssertNil(studio.settings.archiveTemporaryTabsAfter)
        let errands = try XCTUnwrap(state.spaces.values.first { $0.name == "Errands" })
        XCTAssertEqual(errands.id.description, id("03"))
        XCTAssertEqual(errands.icon, "cart")
        let kept = try XCTUnwrap(state.nodes.values.first { $0.id.description == id("13") })
        XCTAssertEqual(kept.customTitle, "My kept page")
        XCTAssertEqual(kept.parentID?.description, id("12"))
        XCTAssertEqual(state.nodes.values.first { $0.id.description == id("15") }?.kind, .webApp)
    }

    // MARK: Extensions in the packaged app

    func testPackagedAppRunsAnImportedExtensionInItsTabs() async throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let server = try FixtureServer()
        defer { server.stop() }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-ext-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let fixture = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../Packages/LoonExtensions/Tests/LoonExtensionsTests/Fixtures/messenger").standardizedFileURL
        let run = try await runPackaged(appPath, data: work.appending(path: "data"), receipt: work.appending(path: "r.json"),
                                        screenshot: artifacts().appending(path: "02-packaged-extension.png"),
                                        extra: ["--check-extension", fixture.path(percentEncoded: false), "--discard-profile"] + Self.awaitsMessenger,
                                        urls: [server.url("/page/ext")])
        XCTAssertEqual(run.status, 0, "\(run.receipt)")
        let installed = try XCTUnwrap(run.receipt["installedExtension"] as? [String: Any])
        XCTAssertEqual(installed["name"] as? String, "Loon Fixture Messenger")
        XCTAssertEqual(installed["loaded"] as? Bool, true)
        let tab = try XCTUnwrap((run.receipt["tabs"] as? [[String: Any]])?.first)
        let markers = try XCTUnwrap(tab["pageMarkers"] as? [String: Any])
        XCTAssertEqual(markers["loonMessengerInjected"] as? String, "yes", "the content script ran in the app's tab")
        let message = try XCTUnwrap(markers["loonMessenger"] as? String)
        XCTAssertTrue(message.contains("\"from\":\"service-worker\""), message)
        XCTAssertEqual(run.receipt["profileDiscarded"] as? Bool, true)
    }

    /// Waits for the messenger extension's answer on every page, which takes a slow Mac longer than the check's own second.
    static let awaitsMessenger = ["--await-element", "html[data-loon-messenger]"]

    struct PackagedRun {
        var status: Int32
        var receipt: [String: Any]
    }

    func artifacts() -> URL {
        let url = ProcessInfo.processInfo.environment["LOON_TEST_ARTIFACTS"].map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? FileManager.default.temporaryDirectory.appending(path: "loon-packaged-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Runs the packaged app in background-check mode, watching from outside that it never shows
    /// a window, a Dock icon or takes focus. With `killAfterReceipt`, SIGKILLs it once the receipt exists.
    func runPackaged(_ appPath: String, data: URL, receipt: URL, screenshot: URL? = nil, extra: [String] = [],
                     urls: [URL] = [], killAfterReceipt: Bool = false) async throws -> PackagedRun {
        let process = Process()
        process.executableURL = URL(filePath: appPath).appending(path: "Contents/MacOS/Loon")
        process.arguments = ["--background-check", receipt.path(percentEncoded: false),
                             "--data-dir", data.path(percentEncoded: false)]
            + (screenshot.map { ["--screenshot", $0.path(percentEncoded: false)] } ?? []) + extra + urls.map(\.absoluteString)
        try process.run()
        var violations: [String] = []
        let deadline = Date().addingTimeInterval(90)
        while process.isRunning, Date() < deadline {
            if let app = NSRunningApplication(processIdentifier: process.processIdentifier) {
                if app.activationPolicy == .regular { violations.append("regular activation policy (Dock icon)") }
                if app.isActive { violations.append("became active") }
            }
            let onScreen = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                .filter { ($0[kCGWindowOwnerPID as String] as? Int32) == process.processIdentifier }
            if !onScreen.isEmpty { violations.append("\(onScreen.count) on-screen window(s)") }
            if killAfterReceipt, FileManager.default.fileExists(atPath: receipt.path(percentEncoded: false)) {
                kill(process.processIdentifier, SIGKILL)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        XCTAssertEqual(Array(Set(violations)), [])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receipt)) as? [String: Any])
        XCTAssertEqual(json["activationPolicy"] as? String, "prohibited")
        XCTAssertEqual(json["windowVisible"] as? Bool, false)
        // For a signal, terminationStatus is the signal number.
        return PackagedRun(status: process.terminationStatus, receipt: json)
    }

    /// A launch URL on a blocked port is reported as an error and fails the check, not loaded as a blank page.
    func testPackagedAppReportsBlockedPortLaunchURL() throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let server = try FixtureServer()
        defer { server.stop() }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-check-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let receiptURL = work.appending(path: "receipt.json")

        let process = Process()
        process.executableURL = URL(filePath: appPath).appending(path: "Contents/MacOS/Loon")
        process.arguments = ["--background-check", receiptURL.path(percentEncoded: false),
                             "--data-dir", work.appending(path: "data").path(percentEncoded: false), "--discard-profile",
                             server.url("/page/one").absoluteString, "http://127.0.0.1:6000/"]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 1)

        let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any])
        XCTAssertEqual(receipt["ok"] as? Bool, false, "\(receipt)")
        let tabs = try XCTUnwrap(receipt["tabs"] as? [[String: Any]])
        XCTAssertEqual(tabs.count, 2)
        XCTAssertEqual(tabs[0]["title"] as? String, "Page one")
        XCTAssertNil(tabs[0]["error"])
        XCTAssertEqual(tabs[1]["address"] as? String, "http://127.0.0.1:6000/")
        let error = try XCTUnwrap(tabs[1]["error"] as? [String: Any], "\(tabs[1])")
        XCTAssertEqual(error["url"] as? String, "http://127.0.0.1:6000/")
        XCTAssertEqual(error["description"] as? String, "Port 6000 is blocked for web pages for security reasons.")
    }
}

// MARK: - Download-only tabs across launches

extension PackagedAppTests {
    /// A tab opened on a download link must not download again at every launch: five launches
    /// make one request and leave one copy.
    func testPackagedAppDoesNotReplayADownloadAtLaunch() async throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let server = try FixtureServer()
        defer { server.stop() }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-download-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let data = work.appending(path: "data", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)

        _ = try await runPackaged(appPath, data: data, receipt: work.appending(path: "r0.json"),
                                  urls: [server.url("/file?name=statement.pdf")])
        for launch in 1...4 {
            _ = try await runPackaged(appPath, data: data, receipt: work.appending(path: "r\(launch).json"),
                                      extra: launch == 4 ? ["--discard-profile"] : [])
        }
        XCTAssertEqual(server.count("/file"), 1, "one network download across five launches")
        let files = try FileManager.default.contentsOfDirectory(atPath: data.appending(path: "Downloads").path(percentEncoded: false))
        XCTAssertEqual(files.sorted(), ["statement.pdf"], "one copy, not statement (2).pdf ...")

        let library = try LoonStore(url: data.appending(path: StorageNames.database))
        defer { library.close() }
        XCTAssertTrue(library.state.nodes.values.allSatisfy { $0.url?.path() != "/file" })
        XCTAssertTrue(library.state.archiveEntries(in: library.state.selectedProfile.id).allSatisfy { $0.url?.path() != "/file" })
    }

    /// A web app shown as a tab whose start address is a download must not download again at every
    /// launch, and keeps its row and home.
    func testPackagedAppDoesNotReplayAWebAppsDownloadAtLaunch() async throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let server = try FixtureServer()
        defer { server.stop() }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-webapp-download-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let data = work.appending(path: "data", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)

        let store = try LoonStore(url: data.appending(path: StorageNames.database))
        let app = NodeID()
        try store.perform([.addWebApp(id: app, url: server.url("/file?name=statement.pdf"), title: "Statements",
                                      displayMode: .tab, at: Location(.kept(store.state.selectedProfile.id), index: 0)), .activate(app)])
        store.close()

        for launch in 0...3 {
            // Awake time, so a host sleep during the launch does not count.
            let started = ProcessInfo.processInfo.systemUptime
            let run = try await runPackaged(appPath, data: data, receipt: work.appending(path: "r\(launch).json"),
                                            extra: launch == 3 ? ["--discard-profile"] : [])
            let awake = ProcessInfo.processInfo.systemUptime - started
            XCTAssertEqual(server.count("/file"), 1, "launch \(launch) made no further request")
            // The web app shows no page, so the check fails, but it ends once the app has settled on its
            // neutral page rather than after the 20-second wait for a page load that never comes.
            XCTAssertEqual(run.status, 1, "launch \(launch)")
            XCTAssertEqual(run.receipt["ok"] as? Bool, false, "launch \(launch)")
            XCTAssertLessThan(awake, 15, "launch \(launch) waited for a page load")
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: data.appending(path: "Downloads").path(percentEncoded: false))
        XCTAssertEqual(files.sorted(), ["statement.pdf"], "one copy")

        let library = try LoonStore(url: data.appending(path: StorageNames.database))
        defer { library.close() }
        let node = try XCTUnwrap(library.state.nodes[app], "the web app row stays")
        XCTAssertEqual(node.title, "Statements")
        XCTAssertTrue(node.url == nil || node.url?.absoluteString == "about:blank", "\(String(describing: node.url))")
        XCTAssertEqual(node.homeURL?.path(), "/file")
        XCTAssertNil(try library.sessionState(for: app))
    }

    /// A check that discards its profile ends with its receipt, and not on a signal, when it restores a web app left on
    /// the neutral page, as one whose start address became a download is. With no page to wait for, the check shuts
    /// down and releases the app before the window's staged pages come up on a later turn of the main queue, and
    /// that turn must not reach the released app. Downloads nothing, so it runs without `DoesNotReplay`.
    func testPackagedAppDiscardsItsProfileAfterRestoringAWebAppWithNoPage() throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-webapp-no-page-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let data = work.appending(path: "data", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)

        let store = try LoonStore(url: data.appending(path: StorageNames.database))
        let app = NodeID()
        try store.perform([
            .addWebApp(id: app, url: URL(string: "https://statements.example/file?name=statement.pdf")!, title: "Statements",
                       displayMode: .tab, at: Location(.kept(store.state.selectedProfile.id), index: 0)),
            .updatePage(app, url: BrowserTab.blank, title: "Statements"),
            .activate(app),
        ])
        store.close()

        let receiptURL = work.appending(path: "receipt.json")
        let process = Process()
        process.executableURL = URL(filePath: appPath).appending(path: "Contents/MacOS/Loon")
        process.arguments = ["--background-check", receiptURL.path(percentEncoded: false),
                             "--data-dir", data.path(percentEncoded: false), "--discard-profile"]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .exit, "ended on signal \(process.terminationStatus)")
        // The web app shows no page, so the check reports a failure.
        XCTAssertEqual(process.terminationStatus, 1)

        let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any])
        XCTAssertEqual(receipt["selectedNode"] as? String, app.description, "\(receipt)")
        XCTAssertEqual(receipt["ok"] as? Bool, false)
        XCTAssertEqual(receipt["profileDiscarded"] as? Bool, true, "\(receipt)")
    }
}

// MARK: - Credentials an older build stored in the library

extension PackagedAppTests {
    /// Builds before URL userinfo was dropped could store `user:password@` in page addresses.
    /// The packaged app opens such a library, shows every page without the userinfo, and removes
    /// it from the file's `nodes.url`, `nodes.home_url` and `archive.url`, changing nothing else.
    /// Every check of the file reads the raw SQL text, since loading the library strips userinfo.
    func testPackagedAppRemovesCredentialsAnOlderBuildStoredInTheLibrary() async throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let server = try FixtureServer()
        defer { server.stop() }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-legacy-userinfo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let data = work.appending(path: "data", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let library = data.appending(path: StorageNames.database)

        let store = try LoonStore(url: library)
        let space = store.state.selectedSpaceID
        let unselected = NodeID(), kept = NodeID(), archived = NodeID(), plain = NodeID(), payload = NodeID(), selected = NodeID()
        func open(_ id: NodeID, _ url: String, _ title: String, _ container: Container) -> Command {
            .openTab(id: id, url: URL(string: url)!, title: title, at: Location(container))
        }
        try store.perform([
            open(unselected, "https://unselected.test/page", "Unselected", .temporary(space)),
            open(kept, "https://kept.test/page", "Kept", .kept(store.state.selectedProfile.id)),
            open(archived, "https://archived.test/page", "Archived", .temporary(space)),
            open(plain, "https://plain.test/@writer?mail=a@b.test", "Plain", .temporary(space)),
            open(payload, "data:text/plain,see", "Payload", .temporary(space)),
        ])
        try store.perform(.closeTab(archived))
        try store.perform([.openTab(id: selected, url: server.url("/page/selected"), title: "", at: Location(.temporary(space))),
                           .activate(selected)])
        store.close()

        // The rows as an older build wrote them.
        let legacy: [(table: String, column: String, id: NodeID, stored: String, expected: String)] = [
            ("nodes", "url", unselected, "https://pkg%40user:PKG-SECRET-1@unselected.test/page?q=1#f",
             "https://unselected.test/page?q=1#f"),
            ("nodes", "url", kept, "https://kept:PKG-SECRET-2@kept.test/page", "https://kept.test/page"),
            ("nodes", "home_url", kept, "https://home:PKG-SECRET-3@kept.test/start", "https://kept.test/start"),
            ("archive", "url", archived, "http://arch:PKG-SECRET-4@archived.test/page", "http://archived.test/page"),
        ]
        let untouched: [(column: String, id: NodeID, stored: String)] = [
            ("url", plain, "https://plain.test/@writer?mail=a@b.test#@top"),
            ("url", payload, "data:text/plain,see%20http://u:PKG-PAYLOAD@h.test/x"),
        ]
        for row in legacy {
            XCTAssertEqual(sqlite(library, "UPDATE \(row.table) SET \(row.column) = '\(row.stored)' WHERE id = '\(row.id)'"), [])
        }
        for row in untouched {
            XCTAssertEqual(sqlite(library, "UPDATE nodes SET \(row.column) = '\(row.stored)' WHERE id = '\(row.id)'"), [])
        }
        let otherColumns = "SELECT id, kind, section, owner_id, parent_id, position, title, custom_title, is_expanded, "
            + "display_mode, created_at, last_active_at FROM nodes WHERE id IN ('\(unselected)', '\(kept)', '\(plain)', '\(payload)') "
            + "ORDER BY id"
        let archiveColumns = "SELECT id, profile_id, space_id, title, archived_at, reason FROM archive ORDER BY id"
        let before = sqlite(library, otherColumns) + sqlite(library, archiveColumns) + sqlite(library, "SELECT * FROM profiles")
        let schema = sqlite(library, "PRAGMA user_version")

        let run = try await runPackaged(appPath, data: data, receipt: work.appending(path: "r.json"), extra: ["--discard-profile"])
        XCTAssertEqual(run.status, 0, "\(run.receipt)")
        // The app opened this library: its rows are listed, and none shows userinfo.
        let titles = (run.receipt["sidebar"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }
        XCTAssertTrue(Set(["Unselected", "Kept", "Plain", "Payload"]).isSubset(of: titles), "\(titles)")
        let archivedRows = ((run.receipt["library"] as? [String: Any])?["sections"] as? [[String: Any]] ?? [])
            .flatMap { $0["entries"] as? [[String: Any]] ?? [] }
        XCTAssertEqual(archivedRows.compactMap { $0["address"] as? String }, ["http://archived.test/page"])

        for row in legacy {
            XCTAssertEqual(sqlite(library, "SELECT \(row.column) FROM \(row.table) WHERE id = '\(row.id)'"), [row.expected])
        }
        for row in untouched {
            XCTAssertEqual(sqlite(library, "SELECT \(row.column) FROM nodes WHERE id = '\(row.id)'"), [row.stored])
        }
        XCTAssertEqual(sqlite(library, "SELECT count(*) FROM nodes WHERE instr(ifnull(url, '') || ifnull(home_url, ''), 'PKG-SECRET') > 0"), ["0"])
        XCTAssertEqual(sqlite(library, otherColumns) + sqlite(library, archiveColumns) + sqlite(library, "SELECT * FROM profiles"), before)
        XCTAssertEqual(sqlite(library, "PRAGMA user_version"), schema, "the removal changes no schema")
    }

    /// Runs one statement on a library file the way another tool would, returning each result row's
    /// columns joined by "|".
    private func sqlite(_ file: URL, _ sql: String) -> [String] {
        var handle: OpaquePointer?
        guard sqlite3_open(file.path(percentEncoded: false), &handle) == SQLITE_OK else { return ["open failed"] }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return ["prepare failed"] }
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(statement)).map { column in
                sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "NULL"
            }.joined(separator: "|"))
        }
        return rows
    }
}

// MARK: - Libraries that cannot be opened

extension PackagedAppTests {
    /// A garbage, a truncated and a malformed-record library each fail the check with an
    /// open-failure message, never the failed-edit one, and the file's bytes are unchanged.
    func testPackagedAppReportsALibraryThatCannotBeOpenedAndLeavesItUntouched() throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-refused-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        func library(_ name: String, _ make: (URL) throws -> Data) throws -> (data: URL, bytes: Data) {
            let data = work.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            let file = data.appending(path: StorageNames.database)
            let bytes = try make(file)
            try bytes.write(to: file)
            return (data, bytes)
        }
        func seeded(_ file: URL) throws -> Data {
            let store = try LoonStore(url: file)
            store.close()
            return try Data(contentsOf: file)
        }
        let cases = [
            try library("garbage") { _ in Data(repeating: 0x5A, count: 8192) },
            try library("truncated") { file in try seeded(file).prefix(5000) },
            try library("malformed") { file in
                _ = try seeded(file)
                var handle: OpaquePointer?
                XCTAssertEqual(sqlite3_open(file.path(percentEncoded: false), &handle), SQLITE_OK)
                XCTAssertEqual(sqlite3_exec(handle, "INSERT INTO meta (key, value) VALUES ('pending_profile_removal:not-a-uuid', '0')",
                                            nil, nil, nil), SQLITE_OK)
                sqlite3_close(handle)
                return try Data(contentsOf: file)
            },
        ]
        for (index, refused) in cases.enumerated() {
            let receiptURL = work.appending(path: "r\(index).json")
            let process = Process()
            process.executableURL = URL(filePath: appPath).appending(path: "Contents/MacOS/Loon")
            process.arguments = ["--background-check", receiptURL.path(percentEncoded: false),
                                 "--data-dir", refused.data.path(percentEncoded: false)]
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 1)
            let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any])
            XCTAssertEqual(receipt["ok"] as? Bool, false)
            let failure = try XCTUnwrap(receipt["failure"] as? String, "\(receipt)")
            XCTAssertFalse(failure.contains("save that change"), failure)
            XCTAssertFalse(failure.contains("Nothing was changed"), failure)
            XCTAssertFalse(failure.localizedCaseInsensitiveContains("try again"), failure)
            XCTAssertEqual(try Data(contentsOf: refused.data.appending(path: StorageNames.database)), refused.bytes)
        }
    }
}

// MARK: - Libraries under both names

extension PackagedAppTests {
    /// A folder holding libraries under more than one file name, earlier or current, fails the
    /// check naming each file, and none of them changes.
    func testPackagedAppRefusesLibrariesUnderTwoNamesAndLeavesThemUntouched() throws {
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/pre-rename-library/crs.sqlite", withExtension: nil))
        let pairs = [(StorageNames.Legacy.crs.database, StorageNames.database), (StorageNames.Legacy.crest.database, StorageNames.database),
                     (StorageNames.Legacy.crest.database, StorageNames.Legacy.crs.database)]
        for (earlier, other) in pairs {
            try refusesLibraries(named: [earlier, other]) { data in
                try FileManager.default.copyItem(at: fixture, to: data.appending(path: earlier))
                if other == StorageNames.database {
                    try LoonStore(url: data.appending(path: other)).close()
                } else {
                    try FileManager.default.copyItem(at: fixture, to: data.appending(path: other))
                }
            }
        }
    }

    private func refusesLibraries(named names: [String], seed: (URL) throws -> Void) throws {
        guard let appPath = ProcessInfo.processInfo.environment["LOON_APP_PATH"], !appPath.isEmpty else {
            throw XCTSkip("set LOON_APP_PATH to a built Loon.app to run this check")
        }
        let work = FileManager.default.temporaryDirectory.appending(path: "loon-app-both-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }
        let data = work.appending(path: "data", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try seed(data)
        let files = names.map { data.appending(path: $0) }
        let before = try FileManager.default.contentsOfDirectory(atPath: data.path(percentEncoded: false)).sorted()
        let bytes = try files.map { try Data(contentsOf: $0) }

        let receiptURL = work.appending(path: "r.json")
        let process = Process()
        process.executableURL = URL(filePath: appPath).appending(path: "Contents/MacOS/Loon")
        process.arguments = ["--background-check", receiptURL.path(percentEncoded: false), "--data-dir", data.path(percentEncoded: false)]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 1, "\(names)")
        let receipt = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receiptURL)) as? [String: Any])
        XCTAssertEqual(receipt["ok"] as? Bool, false)
        let failure = try XCTUnwrap(receipt["failure"] as? String, "\(receipt)")
        for file in files { XCTAssertTrue(failure.contains(file.path(percentEncoded: false)), failure) }
        XCTAssertEqual(try files.map { try Data(contentsOf: $0) }, bytes, "\(names) keep every byte")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: data.path(percentEncoded: false)).sorted(), before,
                       "nothing is added, moved or removed beside \(names)")
    }
}
