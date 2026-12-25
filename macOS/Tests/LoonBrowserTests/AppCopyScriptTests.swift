// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import XCTest
@testable import LoonBrowser

/// The scripts that put a copy of Loon.app somewhere, run on stand-in bundles carrying Loon's real Info.plist, so
/// nothing is built or registered with LaunchServices: the background check's throwaway copy never claims web links,
/// and `--install`'s copy in Applications replaces only an earlier Loon.
final class AppCopyScriptTests: XCTestCase {
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "loon-copies-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A bundle with Loon's packaged Info.plist, an optional other identifier, and `executable` as its program.
    func makeApp(at app: URL, identifier: String? = nil, executable: Data) throws {
        let contents = app.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        var info = try DefaultBrowserTests.packagedInfo()
        if let identifier { info["CFBundleIdentifier"] = identifier }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
        let program = contents.appending(path: "MacOS/Loon")
        try executable.write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path(percentEncoded: false))
    }

    func info(of app: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: app.appending(path: "Contents/Info.plist"))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @discardableResult
    func run(_ script: String, _ arguments: [String], environment: [String: String] = [:]) throws -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = Self.root.appending(path: "scripts/\(script)")
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }

    func testTheBackgroundChecksCopyClaimsNoWebLinks() throws {
        // The stand-in program writes its own copy's Info.plist where the check's receipt goes.
        let app = folder.appending(path: "Loon.app")
        try makeApp(at: app, executable: Data("""
            #!/bin/sh
            exec /usr/bin/plutil -convert json -o "$2" "$(dirname "$0")/../Info.plist"

            """.utf8))
        let receipt = folder.appending(path: "receipt.json")
        let result = try run("background-check.sh", [app.path(percentEncoded: false), receipt.path(percentEncoded: false)])
        XCTAssertEqual(result.status, 0, result.output)

        let copy = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: receipt)) as? [String: Any])
        XCTAssertNil(copy["CFBundleURLTypes"], "the copy claims no web links")
        XCTAssertNil(copy["CFBundleDocumentTypes"], "the copy claims no documents")
        XCTAssertNil(copy["UTExportedTypeDeclarations"], "the copy declares no Boost file type")
        XCTAssertTrue((copy["CFBundleIdentifier"] as? String)?.hasPrefix("io.github.picturesuo.loon.check-") == true)
        XCTAssertTrue(DefaultBrowser.declaresWebLinks(try info(of: app)), "the app it copied is unchanged")
        XCTAssertNotNil(try info(of: app)["UTExportedTypeDeclarations"], "the app it copied declares the Boost file type")
    }

    func testInstallReplacesOnlyAnEarlierLoon() throws {
        let built = folder.appending(path: "build/Loon.app")
        try makeApp(at: built, executable: Data("new build".utf8))
        let applications = folder.appending(path: "Applications", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
        let target = applications.appending(path: "Loon.app")
        let environment = ["LOON_INSTALL_DIR": applications.path(percentEncoded: false)]
        func program() throws -> String { try String(contentsOf: target.appending(path: "Contents/MacOS/Loon"), encoding: .utf8) }
        func leftovers() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: applications.path(percentEncoded: false)).filter { $0 != "Loon.app" }
        }

        var result = try run("install-macos.sh", [built.path(percentEncoded: false)], environment: environment)
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertEqual(result.output.split(separator: "\n").last.map(String.init), target.path(percentEncoded: false))
        XCTAssertEqual(try program(), "new build")
        XCTAssertTrue(DefaultBrowser.declaresWebLinks(try info(of: target)))

        // An earlier Loon is replaced.
        try FileManager.default.removeItem(at: target)
        try makeApp(at: target, executable: Data("earlier build".utf8))
        result = try run("install-macos.sh", [built.path(percentEncoded: false)], environment: environment)
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertEqual(try program(), "new build")
        XCTAssertEqual(try leftovers(), [], "nothing is left beside it")

        // So is a Loon from before its rename, under the identifier it had then (plan for renaming Crescent to Loon,
        // part 1: "scripts/install-macos.sh replaces an /Applications/Loon.app that carries the old identifier").
        try FileManager.default.removeItem(at: target)
        try makeApp(at: target, identifier: "io.github.picturesuo.crs", executable: Data("build before the rename".utf8))
        result = try run("install-macos.sh", [built.path(percentEncoded: false)], environment: environment)
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertEqual(try program(), "new build")
        XCTAssertEqual(try info(of: target)["CFBundleIdentifier"] as? String, "io.github.picturesuo.loon")
        XCTAssertEqual(try leftovers(), [])

        // Another app named Loon.app is left alone.
        try FileManager.default.removeItem(at: target)
        try makeApp(at: target, identifier: "org.example.loon-player", executable: Data("another app".utf8))
        result = try run("install-macos.sh", [built.path(percentEncoded: false)], environment: environment)
        XCTAssertEqual(result.status, 64, result.output)
        XCTAssertEqual(try program(), "another app")

        // So is a link.
        try FileManager.default.removeItem(at: target)
        let elsewhere = folder.appending(path: "elsewhere/Loon.app")
        try makeApp(at: elsewhere, executable: Data("linked".utf8))
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: elsewhere)
        result = try run("install-macos.sh", [built.path(percentEncoded: false)], environment: environment)
        XCTAssertEqual(result.status, 64, result.output)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: target.path(percentEncoded: false)),
                       elsewhere.path(percentEncoded: false))
        XCTAssertEqual(try leftovers(), [])
    }

    func testInstallLeavesALoonThatIsRunning() throws {
        let built = folder.appending(path: "build/Loon.app")
        try makeApp(at: built, executable: Data("new build".utf8))
        let applications = folder.appending(path: "Applications", directoryHint: .isDirectory)
        let target = applications.appending(path: "Loon.app")
        // A running program holding the installed Loon's program file open, as a running Loon does. (A copy of a
        // system program such as /bin/sleep is killed by macOS as it starts, so it cannot stand in.)
        let program = Data("""
            #!/bin/bash
            exec 3<"$0"
            echo open
            exec /bin/sleep 30

            """.utf8)
        try makeApp(at: target, executable: program)
        let running = Process()
        running.executableURL = target.appending(path: "Contents/MacOS/Loon")
        let ready = Pipe()
        running.standardOutput = ready
        try running.run()
        defer { running.terminate(); running.waitUntilExit() }
        // Read until it says its program file is open, so the install cannot look before it is.
        XCTAssertEqual(String(decoding: ready.fileHandleForReading.availableData, as: UTF8.self), "open\n")

        let result = try run("install-macos.sh", [built.path(percentEncoded: false)],
                             environment: ["LOON_INSTALL_DIR": applications.path(percentEncoded: false)])
        XCTAssertEqual(result.status, 64, result.output)
        XCTAssertTrue(result.output.contains("quit it first"), result.output)
        XCTAssertEqual(try Data(contentsOf: target.appending(path: "Contents/MacOS/Loon")), program)
    }
}
