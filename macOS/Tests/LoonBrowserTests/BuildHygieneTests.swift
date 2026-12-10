// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import XCTest

/// Runs the real `scripts/build-macos.sh` on a copy of the sources in a temporary directory and checks
/// the packaged executable the way a downloader could: for the machine it was built on. A release build
/// must carry no checkout or home path and no debug map, leave its symbols in a local dSYM beside (never
/// inside) the app, and build the same unsigned bytes from checkouts whose paths have the same length; a
/// `--debug` build keeps paths and symbols in the executable for debugging. Each test builds from scratch (a few minutes), so they run only with LOON_BUILD_HYGIENE=1; they
/// work from a copy because SwiftPM would wait on the lock this test run holds on macOS/.build.
final class BuildHygieneTests: XCTestCase {
    func testReleaseBuildCarriesNoBuildMachinePathsOrDebugSymbols() throws {
        let (checkout, app) = try buildCopy(arguments: [])
        defer { try? FileManager.default.removeItem(at: checkout.deletingLastPathComponent()) }
        let binary = app.appending(path: "Contents/MacOS/Loon")
        let bytes = try Data(contentsOf: binary)

        for path in forbiddenPaths(checkout: checkout) {
            XCTAssertNil(bytes.range(of: Data(path.utf8)), "the release executable embeds a build machine path")
        }
        XCTAssertEqual(debugSymbolCount(binary), 0, "the release executable keeps a debug map")
        XCTAssertEqual(try run("/usr/bin/codesign", ["--verify", "--strict", app.path(percentEncoded: false)]).status, 0)
        let details = try run("/usr/bin/codesign", ["-d", "--verbose=2", app.path(percentEncoded: false)]).output
        XCTAssertTrue(details.contains("flags=0x10002(adhoc,runtime)"), "hardened runtime stays on: \(details)")

        let dsym = app.deletingLastPathComponent().appending(path: "Loon.app.dSYM")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dsym.path(percentEncoded: false)), "the release build keeps a dSYM")
        let bundled = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?.allObjects ?? []
        XCTAssertFalse(bundled.contains { ($0 as? URL)?.pathExtension == "dSYM" }, "the dSYM stays out of the app")
        XCTAssertNotNil(try uuid(binary))
        XCTAssertEqual(try uuid(dsym), try uuid(binary), "the dSYM matches the shipped executable")

        let nm = try run("/usr/bin/nm", ["-U", binary.path(percentEncoded: false)]).output
        let entry = try XCTUnwrap(nm.split(separator: "\n").first { $0.hasSuffix(" _$s11LoonBrowser0A4MainO3run9argumentss5NeverOSaySSG_tFZ") })
        let address = "0x" + entry.prefix { $0 != " " }
        let symbol = try run("/usr/bin/atos", ["-o", dsym.path(percentEncoded: false), "-l", "0x100000000", address]).output
        XCTAssertTrue(symbol.contains("LoonMain.run(arguments:)") && symbol.contains("BrowserApplication.swift:"),
                      "the dSYM symbolicates the shipped executable: \(symbol)")
    }

    func testReleaseBuildsFromSameLengthCheckoutsAreIdentical() throws {
        let builds = try (0..<2).map { _ in try buildCopy(arguments: []) }
        defer { for (checkout, _) in builds { try? FileManager.default.removeItem(at: checkout.deletingLastPathComponent()) } }
        XCTAssertEqual(builds[0].checkout.path.count, builds[1].checkout.path.count)
        XCTAssertNotEqual(builds[0].checkout, builds[1].checkout)

        let executables = try builds.map { checkout, app in
            let unsigned = checkout.deletingLastPathComponent().appending(path: "Loon-unsigned")
            try FileManager.default.copyItem(at: app.appending(path: "Contents/MacOS/Loon"), to: unsigned)
            XCTAssertEqual(try run("/usr/bin/codesign", ["--remove-signature", unsigned.path(percentEncoded: false)]).status, 0)
            return try Data(contentsOf: unsigned)
        }
        XCTAssertEqual(executables[0], executables[1], "the same source builds different unsigned executables")
    }

    func testDebugBuildKeepsItsPathsAndDebugSymbols() throws {
        let (checkout, app) = try buildCopy(arguments: ["--debug"])
        defer { try? FileManager.default.removeItem(at: checkout.deletingLastPathComponent()) }
        let binary = app.appending(path: "Contents/MacOS/Loon")
        let bytes = try Data(contentsOf: binary)
        XCTAssertNotNil(bytes.range(of: Data(checkout.path(percentEncoded: false).utf8)), "a debug build stays debuggable")
        XCTAssertGreaterThan(debugSymbolCount(binary), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.path(percentEncoded: false) + ".dSYM"))
    }

    // MARK: Helpers

    private func buildCopy(arguments: [String]) throws -> (checkout: URL, app: URL) {
        guard ProcessInfo.processInfo.environment["LOON_BUILD_HYGIENE"] == "1" else {
            throw XCTSkip("set LOON_BUILD_HYGIENE=1 to build Loon.app from a copy of the sources")
        }
        let fm = FileManager.default
        let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let checkout = fm.temporaryDirectory.appending(path: "loon-hygiene-\(UUID().uuidString)/crescent", directoryHint: .isDirectory)
        try fm.createDirectory(at: checkout, withIntermediateDirectories: true)
        for name in ["macOS", "Packages", "scripts"] {
            try copy(source.appending(path: name), to: checkout.appending(path: name))
        }
        let output = checkout.deletingLastPathComponent().appending(path: "out")
        let script = checkout.appending(path: "scripts/build-macos.sh")
        let result = try run("/bin/bash", [script.path(percentEncoded: false), "--output", output.path(percentEncoded: false)] + arguments)
        XCTAssertEqual(result.status, 0, result.output)
        // dsymutil (SwiftPM's own and the script's) notes each object or module it could not read.
        XCTAssertFalse(result.output.contains("while processing"), "dsymutil could not read what the build references: \(result.output)")
        return (checkout, output.appending(path: "Loon.app"))
    }

    /// Copies a source directory without any SwiftPM build products.
    private func copy(_ from: URL, to: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: to, withIntermediateDirectories: true)
        for item in try fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil) where item.lastPathComponent != ".build" {
            if (try item.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true {
                try copy(item, to: to.appending(path: item.lastPathComponent))
            } else {
                try fm.copyItem(at: item, to: to.appending(path: item.lastPathComponent))
            }
        }
    }

    /// The checkout (as typed and as resolved), the user's home and the account's `/Users/` root.
    private func forbiddenPaths(checkout: URL) -> [String] {
        [checkout.path(percentEncoded: false), checkout.resolvingSymlinksInPath().path(percentEncoded: false),
         NSHomeDirectory(), "/Users/"]
    }

    /// The LC_UUID of an executable or dSYM, as `dwarfdump --uuid` reports it.
    private func uuid(_ url: URL) throws -> String? {
        let output = try run("/usr/bin/dwarfdump", ["--uuid", url.path(percentEncoded: false)]).output
        return output.split(separator: " ").dropFirst().first.map(String.init)
    }

    private func debugSymbolCount(_ binary: URL) -> Int {
        let nm = (try? run("/usr/bin/nm", ["-a", binary.path(percentEncoded: false)]))?.output ?? ""
        return nm.split(separator: "\n").filter { line in [" OSO ", " SO ", " FUN "].contains { line.contains($0) } }.count
    }

    private func run(_ tool: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
