// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import CryptoKit
import Foundation
import XCTest

/// Runs `scripts/release-macos.sh` from a scratch git checkout on a small Loon.app compiled here: a framework
/// with a dylib in it and two helper apps with different entitlements, laid out as the Chromium Embedded
/// Framework ships them, so the release script is shown to sign nested code it was never told about. Signing
/// is real and ad hoc, with no Keychain identity; `codesign` and `hdiutil` are the real tools behind
/// recorders on a scratch PATH, and `xcrun` and `spctl` are stand-ins, so nothing reaches Apple's notary
/// service. The notarization test names a stand-in Developer ID, which a `codesign` stand-in signs ad hoc.
/// Disk images are attached only hidden, so nothing appears on screen.
final class ReleaseScriptTests: XCTestCase {
    fileprivate static let rendererEntitlements: [String: Bool] = ["com.apple.security.cs.allow-jit": true]
    fileprivate static let pluginEntitlements: [String: Bool] = [
        "com.apple.security.cs.allow-unsigned-executable-memory": true,
        "com.apple.security.cs.disable-library-validation": true,
    ]

    /// Building, signing and imaging real apps takes two and a half minutes, and few changes touch what it checks.
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LOON_ALL_SEEDS"] == "1",
                          "set LOON_ALL_SEEDS=1 to run the release script, as the run before a release does")
    }

    /// Release script: code is signed deepest first and Loon.app last, never with --deep; each helper app keeps
    /// the entitlements its build gave it and Loon.app gets macOS/App/Loon.entitlements with the hardened runtime.
    func testSigningGoesInsideOutAndEachHelperKeepsItsEntitlements() throws {
        let fixture = try Fixture(test: self)
        let out = fixture.releases.appending(path: "Loon-\(fixture.version)-424")
        let result = try fixture.release(["--app", fixture.stubApp.path, "--out", out.path], build: "424")
        XCTAssertEqual(result.status, 0, result.output)

        let signings = try fixture.calls("codesign").filter { $0.contains("--sign") }
        XCTAssertFalse(signings.contains { $0.contains("--deep") }, "signing never uses --deep: \(signings)")
        let signed = signings.map { call -> String in
            let path = call.last ?? ""
            return path.range(of: "/Loon.app").map { "Loon.app" + path[$0.upperBound...] } ?? path
        }
        let framework = "Loon.app/Contents/Frameworks/Chromium Embedded Framework.framework"
        let renderer = "Loon.app/Contents/Frameworks/Loon Helper (Renderer).app"
        let plugin = "Loon.app/Contents/Frameworks/Loon Helper (Plugin).app"
        XCTAssertEqual(signed.count, 5, "\(signed)")
        XCTAssertEqual(signed.first, framework + "/Libraries/libEGL.dylib", "the deepest code is signed first: \(signed)")
        XCTAssertEqual(Set(signed.dropFirst().dropLast()), [framework, renderer, plugin], "\(signed)")
        XCTAssertEqual(signed.last, "Loon.app", "Loon.app is signed last: \(signed)")

        for call in signings.dropLast() {
            XCTAssertTrue(call.contains("--preserve-metadata=entitlements") && !call.contains("--entitlements"), "\(call)")
        }
        let outer = try XCTUnwrap(signings.last)
        let entitlements = fixture.checkout.appending(path: "macOS/App/Loon.entitlements").path
        XCTAssertEqual(outer.firstIndex(of: "--entitlements").map { outer[$0 + 1] }, entitlements, "\(outer)")
        XCTAssertTrue(outer.contains("runtime") && outer.contains("--timestamp=none"), "\(outer)")

        let app = out.appending(path: "Loon.app")
        XCTAssertEqual(try entitlementsOf(app.appending(path: "Contents/Frameworks/Loon Helper (Renderer).app")),
                       Self.rendererEntitlements)
        XCTAssertEqual(try entitlementsOf(app.appending(path: "Contents/Frameworks/Loon Helper (Plugin).app")),
                       Self.pluginEntitlements)
        // The app's own file as the fixture copied it, so this follows the app's entitlements as they change.
        let given = try plist(URL(fileURLWithPath: entitlements)).compactMapValues { $0 as? Bool }
        XCTAssertFalse(given.isEmpty)
        XCTAssertEqual(try entitlementsOf(app), given)
        let verify = try run("/usr/bin/codesign", ["--verify", "--strict", "--deep", app.path])
        XCTAssertEqual(verify.status, 0, verify.output)
        let details = try run("/usr/bin/codesign", ["-d", "--verbose=2", app.path]).output
        XCTAssertTrue(details.contains("flags=0x10002(adhoc,runtime)"), details)
    }

    /// Release script: the released folder holds a ULFO disk image with Loon.app and an Applications link, a ZIP,
    /// the shipped executable's symbols, notes from ReleaseNotes.json, release.json and SHA256SUMS over every
    /// file; the app carries LOON_BUILD_NUMBER and its commit; the script attaches images only hidden and read-only.
    func testReleaseFolderHoldsAnImageZipSymbolsNotesAndSumsThatVerify() throws {
        let fixture = try Fixture(test: self)
        let out = fixture.releases.appending(path: "Loon-\(fixture.version)-424")
        let result = try fixture.release(["--app", fixture.stubApp.path, "--out", out.path], build: "424")
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(result.output.contains("not notarized: LOON_NOTARY_PROFILE is unset"), result.output)
        XCTAssertEqual(try fixture.calls("xcrun") + fixture.calls("spctl"), [])

        let files = ["Loon-\(fixture.version)-424.dSYM.zip", "Loon-\(fixture.version)-424.dmg", "Loon-\(fixture.version)-424.zip", "loon.rb", "release-notes.md", "release.json"]
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: out.path).sorted(),
                       (files + ["Loon.app", "SHA256SUMS"]).sorted())
        let sums = try String(contentsOf: out.appending(path: "SHA256SUMS"), encoding: .utf8)
        XCTAssertEqual(sums.split(separator: "\n").map { String($0.split(separator: " ").last ?? "") }.sorted(), files.sorted())
        let check = try run("/usr/bin/shasum", ["-a", "256", "-c", "SHA256SUMS"], in: out)
        XCTAssertEqual(check.status, 0, check.output)

        let commit = try fixture.git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let info = try plist(out.appending(path: "Loon.app/Contents/Info.plist"))
        XCTAssertEqual(info["CFBundleVersion"] as? String, "424")
        XCTAssertEqual(info["CFBundleShortVersionString"] as? String, fixture.version)
        XCTAssertEqual(info["LoonSourceCommit"] as? String, commit)

        let image = out.appending(path: "Loon-\(fixture.version)-424.dmg")
        let imageInfo = try XCTUnwrap(PropertyListSerialization.propertyList(
            from: Data(try run("/usr/bin/hdiutil", ["imageinfo", "-plist", image.path], stderr: false).output.utf8), format: nil) as? [String: Any])
        XCTAssertEqual(imageInfo["Format"] as? String, "ULFO")
        let attaches = try fixture.calls("hdiutil").filter { $0.first == "attach" }
        XCTAssertFalse(attaches.isEmpty)
        XCTAssertTrue(attaches.allSatisfy { $0.contains("-nobrowse") && $0.contains("-readonly") }, "\(attaches)")
        try withAttachedImage(image) { volume in
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: volume.appending(path: "Applications").path),
                           "/Applications")
            let verify = try run("/usr/bin/codesign", ["--verify", "--strict", "--deep", volume.appending(path: "Loon.app").path])
            XCTAssertEqual(verify.status, 0, verify.output)
        }

        let unpacked = fixture.scratch.appending(path: "unpacked")
        XCTAssertEqual(try run("/usr/bin/ditto", ["-x", "-k", out.appending(path: "Loon-\(fixture.version)-424.zip").path, unpacked.path]).status, 0)
        XCTAssertEqual(try plist(unpacked.appending(path: "Loon.app/Contents/Info.plist"))["CFBundleVersion"] as? String, "424")
        XCTAssertEqual(try run("/usr/bin/codesign", ["--verify", "--strict", "--deep", unpacked.appending(path: "Loon.app").path]).status, 0)
        XCTAssertEqual(try run("/usr/bin/ditto", ["-x", "-k", out.appending(path: "Loon-\(fixture.version)-424.dSYM.zip").path, unpacked.path]).status, 0)
        let shipped = try uuids(out.appending(path: "Loon.app/Contents/MacOS/Loon"))
        XCTAssertFalse(shipped.isEmpty)
        XCTAssertEqual(try uuids(unpacked.appending(path: "Loon.app.dSYM")), shipped, "the symbols are the shipped executable's")

        let notes = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.notes)) as? [String: String])
        let body = try XCTUnwrap(notes["body"]), title = try XCTUnwrap(notes["title"]), notesID = try XCTUnwrap(notes["id"])
        XCTAssertEqual(try String(contentsOf: out.appending(path: "release-notes.md"), encoding: .utf8),
                       "# Loon \(fixture.version) (424)\n\n## \(title)\n\n\(body)\n\nRequires macOS 15.4 or later on a Mac with Apple silicon.\n")
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: out.appending(path: "release.json"))) as? [String: Any])
        XCTAssertEqual(record["version"] as? String, fixture.version)
        XCTAssertEqual(record["build"] as? Int, 424)
        XCTAssertEqual(record["commit"] as? String, commit)
        XCTAssertEqual(record["notesId"] as? String, notesID)
        XCTAssertEqual(record["notarized"] as? Bool, false)
        XCTAssertTrue(record["designatedRequirement"] is NSNull, "an ad hoc release records no signer: \(record)")
        let recorded = try XCTUnwrap(record["sha256"] as? [String: String])
        for line in sums.split(separator: "\n") where !line.hasSuffix(" release.json") && !line.hasSuffix(" loon.rb") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            XCTAssertEqual(recorded[String(parts[1])], String(parts[0]), "release.json and SHA256SUMS agree on \(parts[1])")
        }
        XCTAssertEqual(recorded.count, 4)
    }

    /// Release script: with LOON_SIGN_IDENTITY and LOON_NOTARY_PROFILE every signature, the disk image's too, names
    /// the identity with a secure timestamp; the disk image is submitted and waited for, then the image and the
    /// app are stapled and assessed (the image by its own signature, as Apple's notarization guide checks one),
    /// and the ZIP is made from the stapled app.
    func testNotarizationSubmitsTheImageThenStaplesAndAssessesBeforeTheZip() throws {
        let fixture = try Fixture(test: self)
        try fixture.useStandInIdentity()
        let out = fixture.releases.appending(path: "Loon-\(fixture.version)-424")
        let result = try fixture.release(["--app", fixture.stubApp.path, "--out", out.path], build: "424",
                                         extra: ["LOON_SIGN_IDENTITY": Fixture.identity, "LOON_NOTARY_PROFILE": "loon-notary"])
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertFalse(result.output.contains("not notarized"), result.output)

        let signings = try fixture.calls("codesign").filter { $0.contains("--sign") }
        XCTAssertTrue(signings.contains { $0.last?.hasSuffix("/Loon-\(fixture.version)-424.dmg") == true }, "\(signings)")
        for call in signings {
            let identity = call.firstIndex(of: "--sign").map { call.index(after: $0) }
            XCTAssertEqual(identity.map { call[$0] }, Fixture.identity, "\(call)")
            XCTAssertTrue(call.contains("--timestamp"), "\(call)")
        }

        let calls = try fixture.calls(nil).filter { ["xcrun", "spctl"].contains($0.first ?? "") }.map { call in
            call.map { argument in
                argument.contains("/.Loon-\(fixture.version)-424.partial.") ? "<release>/" + URL(filePath: argument).lastPathComponent : argument
            }
        }
        XCTAssertEqual(calls, [
            ["xcrun", "notarytool", "submit", "<release>/Loon-\(fixture.version)-424.dmg", "--keychain-profile", "loon-notary", "--wait",
             "--output-format", "json"],
            ["xcrun", "stapler", "staple", "<release>/Loon-\(fixture.version)-424.dmg"],
            ["xcrun", "stapler", "staple", "<release>/Loon.app"],
            ["spctl", "-a", "-vv", "-t", "open", "--context", "context:primary-signature", "<release>/Loon-\(fixture.version)-424.dmg"],
            ["spctl", "-a", "-vv", "-t", "exec", "<release>/Loon.app"],
        ])
        let unpacked = fixture.scratch.appending(path: "unpacked")
        XCTAssertEqual(try run("/usr/bin/ditto", ["-x", "-k", out.appending(path: "Loon-\(fixture.version)-424.zip").path, unpacked.path]).status, 0)
        XCTAssertEqual(try String(contentsOf: unpacked.appending(path: "Loon.app/Contents/CodeResources"), encoding: .utf8),
                       Fixture.ticket, "the ZIP holds the stapled app")
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: out.appending(path: "release.json"))) as? [String: Any])
        XCTAssertEqual(record["notarized"] as? Bool, true)
        XCTAssertEqual(try run("/usr/bin/shasum", ["-a", "256", "-c", "SHA256SUMS"], in: out).status, 0)
        let cask = try String(contentsOf: out.appending(path: "loon.rb"), encoding: .utf8)
        XCTAssertFalse(cask.contains("com.apple.quarantine"), "a notarized release opens without removing the mark: \(cask)")
    }

    /// Release script (Homebrew installs of a release that is not notarized open without macOS's block):
    /// loon.rb is a cask for this release's disk image on the GitHub release tagged vVERSION, with its SHA-256, the
    /// app's Mac and macOS requirements, and a step that removes the quarantine mark Homebrew puts on the app.
    func testTheCaskDownloadsThisReleasesImageAndRemovesTheQuarantineMark() throws {
        let fixture = try Fixture(test: self)
        let out = fixture.releases.appending(path: "Loon-\(fixture.version)-424")
        let result = try fixture.release(["--app", fixture.stubApp.path, "--out", out.path], build: "424",
                                         extra: ["LOON_RELEASE_REPOSITORY": "example/loon-fork"])
        XCTAssertEqual(result.status, 0, result.output)

        let cask = try String(contentsOf: out.appending(path: "loon.rb"), encoding: .utf8)
        let lines = cask.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let imageSum = try run("/usr/bin/shasum", ["-a", "256", "Loon-\(fixture.version)-424.dmg"], in: out).output.prefix(64)
        XCTAssertEqual(lines.first, #"cask "loon" do"#)
        XCTAssertTrue(lines.contains(#"version "\#(fixture.version),424""#), cask)
        XCTAssertTrue(lines.contains(#"sha256 "\#(imageSum)""#), cask)
        // Homebrew splits the cask version into the app version and build number.
        XCTAssertTrue(lines.contains(#"url "https://github.com/example/loon-fork/releases/download/v#{version.csv.first}/Loon-#{version.csv.first}-#{version.csv.second}.dmg""#), cask)
        XCTAssertTrue(lines.contains(#"homepage "https://github.com/example/loon-fork""#), cask)
        XCTAssertTrue(lines.contains("depends_on arch: :arm64"), cask)
        XCTAssertTrue(lines.contains("depends_on macos: :sequoia"), cask)
        XCTAssertTrue(lines.contains(#"app "Loon.app""#), cask)
        let bundle = try XCTUnwrap(try plist(fixture.checkout.appending(path: "macOS/App/Info.plist"))["CFBundleIdentifier"] as? String)
        XCTAssertTrue(lines.contains(#"uninstall quit: "\#(bundle)""#), cask)
        XCTAssertTrue(lines.contains(#""~/Library/Preferences/\#(bundle).plist","#), cask)
        XCTAssertTrue(lines.contains(#"run "/usr/bin/xattr", args: ["-d", "com.apple.quarantine", "{{appdir}}/Loon.app"], must_succeed: false"#), cask)
        XCTAssertEqual(lines.last, "end")
        XCTAssertTrue(try String(contentsOf: out.appending(path: "SHA256SUMS"), encoding: .utf8).contains("  loon.rb\n"))

        let refused = try fixture.release(["--app", fixture.stubApp.path, "--out", fixture.releases.appending(path: "other").path],
                                          build: "425", extra: ["LOON_RELEASE_REPOSITORY": "https://github.com/example/loon"])
        XCTAssertEqual(refused.status, 64, refused.output)
        XCTAssertTrue(refused.output.contains("LOON_RELEASE_REPOSITORY must be a GitHub OWNER/NAME"), refused.output)
    }

    /// Release script (one self-made certificate kept forever, so people's camera, microphone and folder
    /// permissions survive updates): a signed release records Loon.app's designated requirement, and the next release
    /// is refused when it is signed by another certificate or ad hoc, unless --new-signer says the change is meant.
    func testAReleaseByAnotherSignerIsRefusedUnlessNewSigner() throws {
        let fixture = try Fixture(test: self)
        try fixture.useStandInIdentity()
        let first = fixture.releases.appending(path: "Loon-\(fixture.version)-423")
        let kept = "A1B2C3D4E5F60718293A4B5C6D7E8F9012345678"
        let signed = try fixture.release(["--app", fixture.stubApp.path, "--out", first.path], build: "423",
                                         extra: ["LOON_SIGN_IDENTITY": Fixture.identity, "STANDIN_LEAF": kept])
        XCTAssertEqual(signed.status, 0, signed.output)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: first.appending(path: "release.json"))) as? [String: Any])
        XCTAssertEqual(record["designatedRequirement"] as? String,
                       #"identifier "io.github.picturesuo.loon" and certificate leaf = H"\#(kept)""#)

        let next = fixture.releases.appending(path: "Loon-\(fixture.version)-424")
        let other = try fixture.release(["--app", fixture.stubApp.path, "--out", next.path, "--same-notes"], build: "424",
                                        extra: ["LOON_SIGN_IDENTITY": Fixture.identity, "STANDIN_LEAF": "0000000000000000000000000000000000000000"])
        XCTAssertEqual(other.status, 65, other.output)
        XCTAssertTrue(other.output.contains("signer is not the previous release's") && other.output.contains(kept), other.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: next.path))

        let adHoc = try fixture.release(["--app", fixture.stubApp.path, "--out", next.path, "--same-notes"], build: "424")
        XCTAssertEqual(adHoc.status, 65, adHoc.output)
        XCTAssertTrue(adHoc.output.contains("this one would be ad hoc"), adHoc.output)
        XCTAssertEqual(try fixture.calls("codesign"), [], "refused before anything was signed")

        let same = try fixture.release(["--app", fixture.stubApp.path, "--out", next.path, "--same-notes"], build: "424",
                                       extra: ["LOON_SIGN_IDENTITY": Fixture.identity, "STANDIN_LEAF": kept])
        XCTAssertEqual(same.status, 0, same.output)

        let moved = try fixture.release(["--app", fixture.stubApp.path, "--out", fixture.releases.appending(path: "Loon-\(fixture.version)-425").path,
                                         "--same-notes", "--new-signer"], build: "425",
                                        extra: ["LOON_SIGN_IDENTITY": Fixture.identity, "STANDIN_LEAF": "0000000000000000000000000000000000000000"])
        XCTAssertEqual(moved.status, 0, moved.output)
    }

    /// Release script: a notary profile without a signing identity is refused before anything is signed, since
    /// Apple's notary service rejects ad hoc signatures.
    func testANotaryProfileWithoutASigningIdentityIsRefused() throws {
        let fixture = try Fixture(test: self)
        let out = fixture.releases.appending(path: "Loon-\(fixture.version)-424")
        let result = try fixture.release(["--app", fixture.stubApp.path, "--out", out.path], build: "424",
                                         extra: ["LOON_NOTARY_PROFILE": "loon-notary"])
        XCTAssertEqual(result.status, 64, result.output)
        XCTAssertTrue(result.output.contains("LOON_NOTARY_PROFILE is set without LOON_SIGN_IDENTITY"), result.output)
        XCTAssertEqual(try fixture.calls(nil), [], "nothing was signed, imaged or submitted")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.releases.path), [])
    }

    /// Release script: a shallow clone counts only the commits it fetched, so without LOON_BUILD_NUMBER it is
    /// refused before anything is built; with LOON_BUILD_NUMBER it releases.
    func testAShallowCloneIsRefusedUnlessTheBuildNumberIsSet() throws {
        let fixture = try Fixture(test: self)
        let shallow = fixture.scratch.appending(path: "shallow")
        try fixture.git(["clone", "-q", "--depth", "1", "file://\(fixture.checkout.path)", shallow.path])

        let refused = try fixture.release([], build: nil, in: shallow)
        XCTAssertEqual(refused.status, 65, refused.output)
        XCTAssertTrue(refused.output.contains("this clone is shallow") && refused.output.contains("LOON_BUILD_NUMBER"), refused.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.buildLog.path), "nothing was built")

        let numbered = try fixture.release([], build: "424", in: shallow)
        XCTAssertEqual(numbered.status, 0, numbered.output)
        let out = shallow.appending(path: "macOS/.build/releases/Loon-\(fixture.version)-424")
        XCTAssertEqual(try plist(out.appending(path: "Loon.app/Contents/Info.plist"))["CFBundleVersion"] as? String, "424")
    }

    /// Release script: a Mach-O file in Loon.app that the release did not sign (here an unsigned dylib left in
    /// Contents/Resources, which codesign --verify --deep seals as data and passes) fails the release, and no
    /// release folder is left behind.
    func testAnUnsignedDylibInTheAppFailsTheRelease() throws {
        let fixture = try Fixture(test: self)
        let stray = fixture.stubApp.appending(path: "Contents/Resources/libstray.dylib")
        try fixture.compileDylib(to: stray, installName: "@rpath/libstray.dylib")
        XCTAssertEqual(try run("/usr/bin/codesign", ["--remove-signature", stray.path]).status, 0)

        let out = fixture.releases.appending(path: "Loon-\(fixture.version)-424")
        let result = try fixture.release(["--app", fixture.stubApp.path, "--out", out.path], build: "424")
        XCTAssertNotEqual(result.status, 0, result.output)
        XCTAssertTrue(result.output.contains("Contents/Resources/libstray.dylib: not signed"), result.output)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.releases.path), [], "no release and no partial folder")
    }

    /// Release script: without --app, uncommitted or untracked changes are refused before anything is built.
    func testADirtyWorkTreeIsRefusedWithoutABuiltApp() throws {
        let fixture = try Fixture(test: self)
        let unsaved = fixture.checkout.appending(path: "macOS/Sources/LoonBrowser/Unsaved.swift")
        try FileManager.default.createDirectory(at: unsaved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("let unsaved = true\n".utf8).write(to: unsaved)

        let result = try fixture.release([], build: nil)
        XCTAssertNotEqual(result.status, 0, result.output)
        XCTAssertTrue(result.output.contains("the work tree has changes") && result.output.contains("macOS/Sources/"), result.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.buildLog.path), "nothing was built")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.checkout.appending(path: "macOS/.build/releases").path))
    }

    /// Release script: from a clean checkout it builds through scripts/build-macos.sh into macOS/.build/release, and
    /// without LOON_BUILD_NUMBER the released copy's build is the commit count, while the committed Info.plist
    /// keeps build 1 and the work tree stays clean.
    func testACleanCheckoutBuildsAndNumbersTheReleaseByItsCommitCount() throws {
        let fixture = try Fixture(test: self)
        let result = try fixture.release([], build: nil)
        XCTAssertEqual(result.status, 0, result.output)
        let out = fixture.checkout.appending(path: "macOS/.build/releases/Loon-\(fixture.version)-2")
        XCTAssertEqual(result.output.split(separator: "\n").last.map(String.init), out.path)
        XCTAssertEqual(try String(contentsOf: fixture.buildLog, encoding: .utf8),
                       "--output \(fixture.checkout.appending(path: "macOS/.build/release").path)\n")

        let info = try plist(out.appending(path: "Loon.app/Contents/Info.plist"))
        XCTAssertEqual(info["CFBundleVersion"] as? String, "2", "two commits")
        let commit = try fixture.git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(info["LoonSourceCommit"] as? String, commit)
        XCTAssertEqual(try plist(fixture.checkout.appending(path: "macOS/App/Info.plist"))["CFBundleVersion"] as? String, "1")
        XCTAssertEqual(try fixture.git(["status", "--porcelain"]), "")
    }

    /// Release script: the next release needs a build above the previous release's and, unless --same-notes is
    /// passed, a ReleaseNotes.json id other than the previous release's.
    func testTheNextReleaseNeedsAHigherBuildAndNewNotesUnlessSameNotes() throws {
        let fixture = try Fixture(test: self)
        let first = try fixture.release(["--app", fixture.stubApp.path, "--out", fixture.releases.appending(path: "Loon-\(fixture.version)-423").path],
                                        build: "423")
        XCTAssertEqual(first.status, 0, first.output)
        let next = fixture.releases.appending(path: "Loon-\(fixture.version)-424")
        let notes = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.notes)) as? [String: Any])
        let notesId = try XCTUnwrap(notes["id"] as? String)

        let sameBuild = try fixture.release(["--app", fixture.stubApp.path, "--out", next.path, "--same-notes"], build: "423")
        XCTAssertNotEqual(sameBuild.status, 0, sameBuild.output)
        XCTAssertTrue(sameBuild.output.contains("build 423 is not above build 423 of the previous release"), sameBuild.output)

        let sameNotes = try fixture.release(["--app", fixture.stubApp.path, "--out", next.path], build: "424")
        XCTAssertNotEqual(sameNotes.status, 0, sameNotes.output)
        XCTAssertTrue(sameNotes.output.contains("ReleaseNotes.json's id '\(notesId)' is the previous release's"), sameNotes.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: next.path))

        let allowed = try fixture.release(["--app", fixture.stubApp.path, "--out", next.path, "--same-notes"], build: "424")
        XCTAssertEqual(allowed.status, 0, allowed.output)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: next.appending(path: "release.json"))) as? [String: Any])
        XCTAssertEqual(record["notesId"] as? String, notesId)
    }

    /// A bug fix: after 0.1.1 the notes grew to 3,765 characters, which made What's New taller than the screen. A body of
    /// 1,000 characters is read, so the run goes on to the notary check; one more is refused before anything is signed.
    func testNotesTooLongForWhatsNewAreRefused() throws {
        let fixture = try Fixture(test: self)
        let out = fixture.releases.appending(path: "Loon-\(fixture.version)-424")
        func release(characters: Int) throws -> (status: Int32, output: String) {
            // An apostrophe that takes three bytes, as in the real notes, so that bytes are not what is counted.
            let notes = ["id": "long", "title": "What’s New in Loon", "body": String(repeating: "’", count: characters)]
            try JSONEncoder().encode(notes).write(to: fixture.stubApp.appending(path: "Contents/Resources/ReleaseNotes.json"))
            return try fixture.release(["--app", fixture.stubApp.path, "--out", out.path], build: "424",
                                       extra: ["LOON_NOTARY_PROFILE": "loon-notary"])
        }
        let fits = try release(characters: 1000)
        XCTAssertEqual(fits.status, 64, fits.output)
        XCTAssertTrue(fits.output.contains("LOON_NOTARY_PROFILE is set without LOON_SIGN_IDENTITY"), fits.output)

        let long = try release(characters: 1001)
        XCTAssertEqual(long.status, 65, long.output)
        XCTAssertTrue(long.output.contains("has a body of 1001 characters"), long.output)
        XCTAssertEqual(try fixture.calls(nil), [], "nothing was signed, imaged or submitted")
    }

    /// Automatic updates: a release must be installable by existing copies, which trust only their embedded update key.
    func testUpdaterReleaseRequiresMatchingKeyAndPublishesTheSignedArchive() throws {
        let fixture = try Fixture(test: self)
        try fixture.useStandInIdentity()
        let out = fixture.releases.appending(path: "Loon-\(fixture.version)-424")
        let infoPath = "Contents/Info.plist"
        let info = try plist(fixture.stubApp.appending(path: infoPath))
        let key = try XCTUnwrap(info["SUPublicEDKey"] as? String)
        func release(key: String) throws -> (status: Int32, output: String) {
            try fixture.release(["--app", fixture.stubApp.path, "--out", out.path], build: "424",
                                extra: ["LOON_SIGN_IDENTITY": "Loon Release Signing", "STANDIN_KEY": key])
        }
        let missing = try release(key: key)
        XCTAssertEqual(missing.status, 65, missing.output)
        XCTAssertTrue(missing.output.contains("require Sparkle.framework"), missing.output)
        try fixture.addSparkle()
        let mismatch = try release(key: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString())
        XCTAssertEqual(mismatch.status, 65, mismatch.output)
        XCTAssertTrue(mismatch.output.contains("does not match"), mismatch.output)
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        guard mismatch.status != 0 else { return }

        let result = try release(key: key)
        XCTAssertEqual(result.status, 0, result.output)
        let released = try plist(out.appending(path: "Loon.app/\(infoPath)"))
        XCTAssertEqual(released["LoonUpdatesEnabled"] as? Bool, true)
        // Sparkle refuses to start with a signed feed unless it can verify the archive before extraction.
        XCTAssertEqual(released["SURequireSignedFeed"] as? Bool, true)
        XCTAssertEqual(released["SUVerifyUpdateBeforeExtraction"] as? Bool, true)
        let archive = "Loon-\(fixture.version)-424.zip"
        let feed = try XMLDocument(contentsOf: out.appending(path: "appcast.xml"))
        let item = try XCTUnwrap(feed.nodes(forXPath: "/rss/channel/item").first as? XMLElement)
        XCTAssertEqual(item.elements(forName: "sparkle:version").first?.stringValue, "424")
        XCTAssertEqual(item.elements(forName: "sparkle:shortVersionString").first?.stringValue, fixture.version)
        let notes = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: fixture.notes))
        XCTAssertEqual(item.elements(forName: "description").first?.stringValue,
                       try XCTUnwrap(notes["title"]) + "\n\n" + XCTUnwrap(notes["body"]))
        let enclosure = try XCTUnwrap(item.elements(forName: "enclosure").first)
        XCTAssertEqual(enclosure.attribute(forName: "url")?.stringValue,
                       "https://github.com/picturesuo/loon/releases/download/v\(fixture.version)/\(archive)")
        let bytes = try Data(contentsOf: out.appending(path: archive))
        XCTAssertEqual(enclosure.attribute(forName: "length")?.stringValue, String(bytes.count))
        XCTAssertEqual(enclosure.attribute(forName: "sparkle:edSignature")?.stringValue,
                       Data(SHA512.hash(data: bytes)).base64EncodedString())
        let sums = try run("/usr/bin/shasum", ["-a", "256", "-c", "SHA256SUMS"], in: out)
        XCTAssertEqual(sums.status, 0, sums.output)
        XCTAssertTrue(sums.output.contains("appcast.xml: OK"), sums.output)
        XCTAssertTrue(try String(contentsOf: out.appending(path: "loon.rb"), encoding: .utf8).contains("auto_updates true"))
    }

    // MARK: Helpers

    private func entitlementsOf(_ code: URL) throws -> [String: Bool] {
        let result = try run("/usr/bin/codesign", ["-d", "--entitlements", "-", "--xml", code.path], stderr: false)
        guard !result.output.isEmpty else { return [:] }
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(result.output.utf8), format: nil) as? [String: Any])
        return plist.compactMapValues { $0 as? Bool }
    }

    private func plist(_ url: URL) throws -> [String: Any] {
        try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
    }

    /// `dwarfdump --uuid` as UUID and architecture pairs.
    private func uuids(_ url: URL) throws -> Set<String> {
        Set(try run("/usr/bin/dwarfdump", ["--uuid", url.path]).output.split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ")
            return words.count >= 3 && words[0] == "UUID:" ? "\(words[1]) \(words[2])" : nil
        })
    }

    private func withAttachedImage(_ image: URL, _ body: (URL) throws -> Void) throws {
        let volume = FileManager.default.temporaryDirectory.appending(path: "loon-release-volume-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true)
        let attach = try run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", volume.path, image.path])
        XCTAssertEqual(attach.status, 0, attach.output)
        defer {
            _ = try? run("/usr/bin/hdiutil", ["detach", "-quiet", volume.path])
            try? FileManager.default.removeItem(at: volume)
        }
        try body(volume)
    }

    fileprivate func run(_ tool: String, _ arguments: [String], in directory: URL? = nil, environment: [String: String]? = nil,
                         stderr: Bool = true) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = directory }
        if let environment { process.environment = environment }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = stderr ? pipe : FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

/// A scratch git checkout holding the release script and the app's real Info.plist, entitlements and release
/// notes, a stand-in scripts/build-macos.sh that delivers the stub app, the stub Loon.app with its dSYM, and a
/// PATH folder whose tools record each call to `calls.log`.
private struct Fixture {
    static let ticket = "stand-in notarization ticket"
    static let identity = "Developer ID Application: Stand-in (TEAMID0000)"

    let version: String
    let test: ReleaseScriptTests
    let scratch: URL
    let checkout: URL
    let bin: URL
    let stubApp: URL
    let releases: URL
    var notes: URL { checkout.appending(path: "macOS/App/ReleaseNotes.json") }
    var buildLog: URL { scratch.appending(path: "build-macos.log") }
    private var callLog: URL { scratch.appending(path: "calls.log") }
    /// A shell line that appends the running tool's name and arguments, tab separated, to `calls.log`.
    private var record: String {
        "printf '%s' \"$(basename \"$0\")\" >> '\(callLog.path)'; printf '\\t%s' \"$@\" >> '\(callLog.path)'; echo >> '\(callLog.path)'"
    }

    init(test: ReleaseScriptTests) throws {
        self.test = test
        let fm = FileManager.default
        scratch = fm.temporaryDirectory.appending(path: "loon-release-\(UUID().uuidString)", directoryHint: .isDirectory)
        checkout = scratch.appending(path: "checkout")
        bin = scratch.appending(path: "bin")
        stubApp = scratch.appending(path: "stub/Loon.app")
        releases = scratch.appending(path: "releases")
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let info = try Data(contentsOf: source.appending(path: "macOS/App/Info.plist"))
        let values = try PropertyListSerialization.propertyList(from: info, format: nil) as? [String: Any]
        version = try XCTUnwrap(values?["CFBundleShortVersionString"] as? String)
        for folder in [checkout.appending(path: "scripts"), checkout.appending(path: "macOS/App"), bin, stubApp, releases] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let scratch = scratch
        test.addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }

        try fm.copyItem(at: source.appending(path: "scripts/release-macos.sh"), to: checkout.appending(path: "scripts/release-macos.sh"))
        for name in ["Info.plist", "Loon.entitlements", "ReleaseNotes.json"] {
            try fm.copyItem(at: source.appending(path: "macOS/App/\(name)"), to: checkout.appending(path: "macOS/App/\(name)"))
        }
        try fm.copyItem(at: source.appending(path: "macOS/.gitignore"), to: checkout.appending(path: "macOS/.gitignore"))
        try script(checkout.appending(path: "scripts/build-macos.sh"), """
            # Stands in for the real build: delivers the stub app and its dSYM where --output names.
            [ "$1" = --output ] || exit 64
            echo "$*" >> '\(buildLog.path)'
            rm -rf "$2/Loon.app" "$2/Loon.app.dSYM" && mkdir -p "$2"
            /usr/bin/ditto '\(stubApp.path)' "$2/Loon.app" && /usr/bin/ditto '\(stubApp.path).dSYM' "$2/Loon.app.dSYM"
            echo "$2/Loon.app"
            """)

        try makeStubApp()
        try git(["init", "-q", "-b", "main"])
        try git(["add", "-A"])
        try git(["commit", "-q", "-m", "Add the app's release inputs"])
        try git(["commit", "-q", "--allow-empty", "-m", "Prepare the release"])

        for tool in ["codesign", "hdiutil"] {
            try script(bin.appending(path: tool), "\(record)\nexec /usr/bin/\(tool) \"$@\"")
        }
        try script(bin.appending(path: "xcrun"), """
            \(record)
            case "$1 $2" in
              "notarytool submit") echo '{"id":"6f1d1c2e-35a4-4c55-9d27-6c1fb5d0f3a1","message":"Successfully received submission info","status":"Accepted"}' ;;
              "stapler staple") case "$3" in *.app) printf '%s' '\(Self.ticket)' > "$3/Contents/CodeResources" ;; esac
                echo "The staple and validate action worked!" ;;
              *) echo "stand-in xcrun: not expected: $*" >&2; exit 1 ;;
            esac
            """)
        try script(bin.appending(path: "spctl"), "\(record)\necho \"${@: -1}: accepted\" >&2\necho 'source=Notarized Developer ID' >&2")
    }

    func addSparkle() throws {
        let framework = stubApp.appending(path: "Contents/Frameworks/Sparkle.framework")
        try compileDylib(to: framework.appending(path: "Sparkle"), installName: "@rpath/Sparkle.framework/Sparkle")
        try writePlist(["CFBundleExecutable": "Sparkle", "CFBundleIdentifier": "org.sparkle-project.Sparkle",
                        "CFBundlePackageType": "FMWK", "CFBundleName": "Sparkle"], to: framework.appending(path: "Resources/Info.plist"))
        let tools = checkout.appending(path: "macOS/.build/artifacts/sparkle/Sparkle/bin")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        try script(tools.appending(path: "generate_keys"), """
            [ "$*" = "--account loon-release -p" ] || exit 64
            echo "$STANDIN_KEY"
            """)
        // A digest binds the signature field to the actual ZIP without accessing a signing identity.
        try script(tools.appending(path: "sign_update"), """
            set -eu -o pipefail
            [ "$1 $2" = "--account loon-release" ] || exit 64
            shift 2
            digest() { /usr/bin/openssl dgst -sha512 -binary "$1" | /usr/bin/base64; }
            case "$1" in
              -p) digest "$2" ;;
              --verify) case "$2" in
                *.xml) grep -q '<!-- signed -->' "$2" ;;
                *) [ "$(digest "$2")" = "$3" ] ;;
              esac ;;
              *.xml) echo '<!-- signed -->' >> "$1" ;;
              *) exit 64 ;;
            esac
            """)
    }

    /// Replaces the `codesign` recorder with a stand-in for a Developer ID identity, so no keychain is read: it
    /// records the call as given, signs ad hoc without a timestamp in place of the identity, and where
    /// `codesign --display` says a signature is ad hoc it names the identity instead. Asked for the designated
    /// requirement, it names a certificate leaf by the hash in STANDIN_LEAF, as for a self-made certificate.
    func useStandInIdentity() throws {
        try script(bin.appending(path: "codesign"), """
            \(record)
            arguments=()
            while [ $# -gt 0 ]; do
              case "$1" in
                --sign) arguments+=(--sign -); shift ;;
                --timestamp) arguments+=(--timestamp=none) ;;
                *) arguments+=("$1") ;;
              esac
              shift
            done
            case " ${arguments[*]} " in
              *" --display -r- "*)
                echo 'designated => identifier "io.github.picturesuo.loon" and certificate leaf = H"'"${STANDIN_LEAF:-0123456789ABCDEF0123456789ABCDEF01234567}"'"'
                exit 0 ;;
            esac
            set -o pipefail
            /usr/bin/codesign "${arguments[@]}" 2>&1 | sed 's/^Signature=adhoc$/Authority=\(Self.identity)/'
            """)
    }

    /// Runs the release script of `checkout` (the fixture's own unless named) with the recording tools first on
    /// PATH and no Developer ID or notary profile unless `extra` names one.
    func release(_ arguments: [String], build: String?, extra: [String: String] = [:],
                 in checkout: URL? = nil) throws -> (status: Int32, output: String) {
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("LOON_") && !$0.key.hasPrefix("GIT_") }
        environment["PATH"] = "\(bin.path):/usr/bin:/bin:/usr/sbin:/sbin"
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        if let build { environment["LOON_BUILD_NUMBER"] = build }
        environment.merge(extra) { $1 }
        try? FileManager.default.removeItem(at: callLog)
        let script = (checkout ?? self.checkout).appending(path: "scripts/release-macos.sh")
        return try test.run("/bin/bash", [script.path] + arguments, environment: environment)
    }

    /// The recorded calls of one tool (or of all, in order), each as its name and arguments.
    func calls(_ tool: String?) throws -> [[String]] {
        guard FileManager.default.fileExists(atPath: callLog.path) else { return [] }
        return try String(contentsOf: callLog, encoding: .utf8).split(separator: "\n").map { line in
            line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        }.compactMap { call in
            guard let tool else { return call }
            return call.first == tool ? Array(call.dropFirst()) : nil
        }
    }

    @discardableResult
    func git(_ arguments: [String]) throws -> String {
        let environment = [
            "PATH": "/usr/bin:/bin", "HOME": scratch.path, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Release Test", "GIT_AUTHOR_EMAIL": "release-test@example.invalid",
            "GIT_COMMITTER_NAME": "Release Test", "GIT_COMMITTER_EMAIL": "release-test@example.invalid",
        ].merging(ProcessInfo.processInfo.environment.filter { $0.key == "DEVELOPER_DIR" }) { $1 }
        let result = try test.run("/usr/bin/git", arguments, in: checkout, environment: environment)
        XCTAssertEqual(result.status, 0, "git \(arguments): \(result.output)")
        return result.output
    }

    func compileDylib(to url: URL, installName: String) throws {
        let source = scratch.appending(path: "library.c")
        try Data("int loon_stub_library(void) { return 1; }\n".utf8).write(to: source)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try tool("/usr/bin/clang", ["-dynamiclib", "-install_name", installName, "-o", url.path, source.path])
    }

    /// Loon.app with the real Info.plist and release notes, an executable whose symbols are in Loon.app.dSYM
    /// beside it (stripped as scripts/build-macos.sh strips it), the framework, and two helper apps signed ad hoc
    /// with their own entitlements, as their build would leave them.
    private func makeStubApp() throws {
        let fm = FileManager.default
        let contents = stubApp.appending(path: "Contents")
        try fm.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: contents.appending(path: "Resources"), withIntermediateDirectories: true)
        try fm.copyItem(at: checkout.appending(path: "macOS/App/Info.plist"), to: contents.appending(path: "Info.plist"))
        try fm.copyItem(at: notes, to: contents.appending(path: "Resources/ReleaseNotes.json"))

        let main = scratch.appending(path: "main.c"), object = scratch.appending(path: "main.o")
        try Data("int main(void) { return 0; }\n".utf8).write(to: main)
        try compileExecutable(main, object: object, to: contents.appending(path: "MacOS/Loon"))
        try tool("/usr/bin/dsymutil", [contents.appending(path: "MacOS/Loon").path, "-o", stubApp.path + ".dSYM"])
        try tool("/usr/bin/strip", ["-S", "-x", contents.appending(path: "MacOS/Loon").path])

        let framework = contents.appending(path: "Frameworks/Chromium Embedded Framework.framework")
        try compileDylib(to: framework.appending(path: "Chromium Embedded Framework"),
                         installName: "@rpath/Chromium Embedded Framework.framework/Chromium Embedded Framework")
        try compileDylib(to: framework.appending(path: "Libraries/libEGL.dylib"), installName: "@rpath/libEGL.dylib")
        try writePlist(["CFBundleExecutable": "Chromium Embedded Framework", "CFBundleIdentifier": "org.cef.framework",
                        "CFBundlePackageType": "FMWK", "CFBundleName": "Chromium Embedded Framework"],
                       to: framework.appending(path: "Resources/Info.plist"))

        for (name, entitlements) in [("Loon Helper (Renderer)", ReleaseScriptTests.rendererEntitlements),
                                     ("Loon Helper (Plugin)", ReleaseScriptTests.pluginEntitlements)] {
            let helper = contents.appending(path: "Frameworks/\(name).app")
            try fm.createDirectory(at: helper.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
            try compileExecutable(main, object: object, to: helper.appending(path: "Contents/MacOS/\(name)"))
            try writePlist(["CFBundleExecutable": name, "CFBundleIdentifier": "io.github.picturesuo.loon.helper",
                            "CFBundlePackageType": "APPL", "CFBundleName": name], to: helper.appending(path: "Contents/Info.plist"))
            let entitlementsFile = scratch.appending(path: "\(name).entitlements")
            try writePlist(entitlements, to: entitlementsFile)
            try tool("/usr/bin/codesign", ["--force", "--sign", "-", "--options", "runtime", "--entitlements", entitlementsFile.path,
                                           "--timestamp=none", helper.path])
        }
    }

    private func compileExecutable(_ source: URL, object: URL, to url: URL) throws {
        try tool("/usr/bin/clang", ["-g", "-c", source.path, "-o", object.path])
        try tool("/usr/bin/clang", ["-g", object.path, "-o", url.path])
    }

    private func writePlist(_ value: [String: Any], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0).write(to: url)
    }

    private func script(_ url: URL, _ body: String) throws {
        try Data("#!/bin/bash\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func tool(_ path: String, _ arguments: [String]) throws {
        let result = try test.run(path, arguments)
        guard result.status == 0 else { throw NSError(domain: "ReleaseScriptTests", code: Int(result.status),
                                                      userInfo: [NSLocalizedDescriptionKey: "\(path) \(arguments): \(result.output)"]) }
    }
}
