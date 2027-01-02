// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import XCTest
@testable import LoonExtensions

/// A Chromium profile's extension list (the Chromium extensions brief): Manifest V3 only, each extension arrives
/// off with nothing allowed, and Chromium hears of an extension only once the person turns it on.
@MainActor
final class ChromiumExtensionHostTests: XCTestCase {
    private var root: URL!
    private var engine: RecordingEngine!
    private var host: ChromiumExtensionHost!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "loon-chromium-host-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        engine = RecordingEngine()
        host = try ChromiumExtensionHost(
            configuration: .init(storageDirectory: root.appending(path: "profile", directoryHint: .isDirectory)), engine: engine)
    }

    override func tearDown() async throws {
        host = nil
        engine = nil
        try? FileManager.default.removeItem(at: root)
    }

    func testAnExtensionArrivesOffWithNothingAllowedAndChromiumDoesNotHearOfIt() async throws {
        let installed = try await host.install(from: EngineHarness.fixture("messenger"))
        XCTAssertFalse(installed.isEnabled)
        XCTAssertEqual(installed.displayName, "Loon Fixture Messenger")
        let report = try await host.capabilityReport(for: installed.id)
        XCTAssertEqual(report.permissions.map(\.name), ["storage"])
        XCTAssertEqual(report.permissions.map(\.status), [.notDecided])
        XCTAssertEqual(report.hostAccess.map(\.pattern), ["http://127.0.0.1/*"])
        XCTAssertEqual(report.hostAccess.map(\.status), [.notDecided])
        XCTAssertEqual(engine.calls, [], "nothing is loaded into Chromium before the person turns it on")
    }

    func testManifestV2IsRefusedAndLeavesNothingBehind() async throws {
        let package = root.appending(path: "mv2", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data(#"{"manifest_version": 2, "name": "Old", "version": "1.0", "background": {"scripts": ["bg.js"]}}"#.utf8)
            .write(to: package.appending(path: "manifest.json"))
        try Data("".utf8).write(to: package.appending(path: "bg.js"))
        do {
            _ = try await host.install(from: package)
            XCTFail("a Manifest V2 package installed")
        } catch ExtensionHostError.unsupportedByBrowser {
        }
        XCTAssertEqual(host.installedExtensions.count, 0)
        let stored = root.appending(path: "profile", directoryHint: .isDirectory)
        for folder in ["packages", "staging"] {
            let contents = (try? FileManager.default.contentsOfDirectory(atPath: stored.appending(path: folder).path)) ?? []
            XCTAssertEqual(contents, [], "\(folder) is left empty")
        }
    }

    /// Chromium cannot hold back a permission an extension requires, so turning it on waits for each one.
    func testTurningOnNeedsEveryRequiredPermissionThenLoadsWithOnlyTheGrantedSites() async throws {
        let id = try await host.install(from: EngineHarness.fixture("messenger")).id
        do {
            try await host.enable(id)
            XCTFail("turned on without storage")
        } catch let error as ChromiumExtensionError {
            XCTAssertEqual(error, .requiredPermissionsNotGranted(["storage"]))
        }
        XCTAssertEqual(engine.calls, [])

        try await host.setPermission("storage", .grant(), for: id)
        try await host.enable(id)
        let loaded = try XCTUnwrap(host.loadedFolder(id))
        XCTAssertEqual(engine.calls, ["load \(loaded.lastPathComponent)", "sites [] chromium-1", "enabled true chromium-1"],
                       "a site the person did not grant stays withheld")
        XCTAssertEqual(host.chromiumID(id), "chromium-1")
        XCTAssertEqual(host.installedExtension(id)?.isEnabled, true)
        XCTAssertEqual(host.installedExtension(id)?.isLoaded, true)

        try await host.setHostAccess("http://127.0.0.1/*", .grant(), for: id)
        XCTAssertEqual(engine.calls.last, "sites [http://127.0.0.1/*] chromium-1")

        // Denying a required permission turns it off.
        try await host.setPermission("storage", .deny(), for: id)
        XCTAssertEqual(engine.calls.last, "enabled false chromium-1")
        XCTAssertEqual(host.installedExtension(id)?.isEnabled, false)
    }

    /// extensions.md promises no native messaging, as in WebKit profiles: the permission is withheld, not a
    /// reason the extension can never be turned on.
    func testARequiredNativeMessagingPermissionIsWithheldAndDoesNotBlockTurningOn() async throws {
        let package = root.appending(path: "native", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data(#"{"manifest_version": 3, "name": "Native", "version": "1", "permissions": ["nativeMessaging", "storage"]}"#.utf8)
            .write(to: package.appending(path: "manifest.json"))
        let id = try await host.install(from: package).id
        try await host.setPermission("storage", .grant(), for: id)
        try await host.enable(id)
        XCTAssertEqual(host.installedExtension(id)?.isEnabled, true)

        let loaded = root.appending(path: "native-loaded", directoryHint: .isDirectory)
        try ChromiumBridgePackage.prepare(package: package, into: loaded)
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: loaded.appending(path: "manifest.json"))) as? [String: Any])
        XCTAssertEqual(manifest["permissions"] as? [String], ["storage"], "Chromium never sees nativeMessaging")
    }

    /// Loon's own icon reads skip the profile's request rules, so they stop once a blocker runs, in Chromium
    /// profiles as in WebKit ones.
    func testATurnedOnBlockerTellsLoonRequestsMayBeBlocked() async throws {
        var started = 0
        host.onRequestBlockingStart = { started += 1 }
        let id = try await host.install(from: EngineHarness.fixture("blocker")).id
        try await host.setPermission("declarativeNetRequest", .grant(), for: id)
        XCTAssertFalse(host.mayBlockRequests, "a blocker that is off blocks nothing")
        try await host.enable(id)
        XCTAssertTrue(host.mayBlockRequests)
        XCTAssertEqual(started, 1)
        try await host.disable(id)
        XCTAssertFalse(host.mayBlockRequests)
    }

    /// The review's chosen fix: an update keeps the extension's identity in Chromium, and with it its storage, as
    /// an update does in WebKit profiles.
    func testReplacingKeepsTheChromiumIDAndLoadsTheNewFilesInPlace() async throws {
        let id = try await host.install(from: EngineHarness.fixture("marker")).id
        try await host.enable(id)
        let folder = try XCTUnwrap(host.loadedFolder(id))
        engine.calls = []

        let replaced = try await host.install(from: EngineHarness.fixture("marker"), replacing: id)
        XCTAssertEqual(replaced.id, id)
        XCTAssertFalse(replaced.isEnabled, "a new package arrives off, as a first install does")
        XCTAssertEqual(engine.calls, ["enabled false chromium-1"], "the old copy is turned off, never removed with its storage")

        try await host.enable(id)
        XCTAssertEqual(engine.calls.dropFirst(), ["load \(folder.lastPathComponent)", "sites [] chromium-1", "enabled true chromium-1"])
        XCTAssertEqual(host.chromiumID(id), "chromium-1")
        XCTAssertEqual(host.loadedFolder(id), folder)
    }

    /// Options opens the page the extension declares, with the query or fragment that says which part of it.
    func testTheOptionsPageKeepsItsQueryAndFragment() async throws {
        for (number, (page, address)) in [("index.html#/options", "index.html#/options"), ("/my page.html?x=1", "my%20page.html?x=1")].enumerated() {
            let package = root.appending(path: "options-\(number)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["manifest_version": 3, "name": "Options", "version": "1", "options_page": page])
                .write(to: package.appending(path: "manifest.json"))
            let id = try await host.install(from: package).id
            try await host.enable(id)
            let chromiumID = try XCTUnwrap(host.chromiumID(id))
            XCTAssertEqual(host.optionsPageURL(for: id)?.absoluteString, "chrome-extension://\(chromiumID)/\(address)")
        }
    }

    /// The capabilities fixture, turned on with every permission it requires.
    private func turnedOnCapabilities() async throws -> ExtensionID {
        let id = try await host.install(from: EngineHarness.fixture("capabilities")).id
        for permission in try await host.capabilityReport(for: id).permissions
        where permission.requirement == .required && permission.support == .recognized {
            try await host.setPermission(permission.name, .grant(), for: id)
        }
        try await host.enable(id)
        return id
    }

    /// Bitwarden's "make default password manager" step asks for its optional `privacy` permission, which
    /// Chromium grants only through a prompt Loon's pages never showed. Loon asks the person, and only their yes
    /// grants it.
    func testAnOptionalPermissionAnExtensionAsksForIsGrantedOnlyByThePersonsYes() async throws {
        let id = try await turnedOnCapabilities()
        let folder = try XCTUnwrap(host.loadedFolder(id)).lastPathComponent
        XCTAssertEqual(engine.loads.last, "", "nothing optional before the person allows it")
        var asked: [ExtensionPermissionRequest] = []
        var answer = ExtensionPermissionResponse.denyAll
        host.permissionPrompt = { request in
            asked.append(request)
            return answer
        }
        engine.calls = []

        let refused = try await host.requestPermissions(["cookies"], origins: [], for: id)
        XCTAssertFalse(refused)
        XCTAssertEqual(asked.map(\.extensionName), ["Loon Fixture Capabilities"])
        XCTAssertEqual(asked.map(\.permissions), [["cookies"]])
        XCTAssertEqual(try host.capabilityReportNow(for: id).permissions.first { $0.name == "cookies" }?.status, .notDecided,
                       "a no is not kept, as in Chrome")
        XCTAssertEqual(engine.calls, [], "Chromium is not touched without a yes")

        answer = ExtensionPermissionResponse(allowedPermissions: ["cookies"])
        let granted = try await host.requestPermissions(["cookies"], origins: [], for: id)
        XCTAssertTrue(granted)
        XCTAssertEqual(try host.capabilityReportNow(for: id).permissions.first { $0.name == "cookies" }?.status, .granted)
        XCTAssertEqual(engine.calls, ["load \(folder)", "sites [] chromium-1", "enabled true chromium-1"],
                       "Chromium runs it again, now with the permission")
        XCTAssertEqual(engine.loads.last, "cookies")

        engine.calls = []
        let again = try await host.requestPermissions(["cookies", "storage"], origins: [], for: id)
        XCTAssertTrue(again)
        XCTAssertEqual(asked.count, 2, "what is already allowed needs no asking")
        XCTAssertEqual(engine.calls, [])

        do {
            _ = try await host.requestPermissions(["history"], origins: [], for: id)
            XCTFail("a permission the manifest does not name was asked about")
        } catch ChromiumExtensionError.callRefused {
        }
        do {
            _ = try await host.requestPermissions(["nativeMessaging"], origins: [], for: id)
            XCTFail("a withheld permission was asked about")
        } catch ChromiumExtensionError.callRefused {
        }
        XCTAssertEqual(asked.count, 2)

        host.permissionPrompt = nil
        let unanswered = try await host.requestPermissions(["downloads"], origins: [], for: id)
        XCTAssertFalse(unanswered, "with no one to ask, the answer is no")
    }

    /// Rule: an extension gets an optional permission only when the person allows everything it asked for that it
    /// lacked; it never gets one the manifest does not name or Loon withholds. Bounded: every set of the capabilities
    /// fixture's two optional permissions, a required one, one it does not name and one Loon withholds (32 sets), each
    /// answered no, yes, or yes to all but one, on a fresh install.
    func testEveryRequestAndAnswerGrantsOnlyWhatThePersonAllowedInFull() async throws {
        let names = ["cookies", "downloads", "history", "nativeMessaging", "storage"]
        let optional: Set<String> = ["cookies", "downloads"]
        for mask in 0..<(1 << names.count) {
            let requested = Set(names.indices.filter { mask & (1 << $0) != 0 }.map { names[$0] })
            let missing = requested.intersection(optional)
            for answerKind in ["no", "yes", "all but one"] {
                let id = try await turnedOnCapabilities()
                var asked: [Set<String>] = []
                host.permissionPrompt = { request in
                    asked.append(request.permissions)
                    switch answerKind {
                    case "yes": return ExtensionPermissionResponse(allowedPermissions: request.permissions)
                    case "all but one": return ExtensionPermissionResponse(allowedPermissions: Set(request.permissions.sorted().dropFirst()))
                    default: return .denyAll
                    }
                }
                let label = "\(requested.sorted()) answered \(answerKind)"
                let refusedUpFront = requested.contains("history") || requested.contains("nativeMessaging")
                var result: Bool?
                do { result = try await host.requestPermissions(Array(requested), origins: [], for: id) } catch {}
                let granted = Set(try host.capabilityReportNow(for: id).permissions
                    .filter { optional.contains($0.name) && $0.status == .granted }.map(\.name))
                let allowedInFull = missing.isEmpty || answerKind == "yes"
                if refusedUpFront {
                    XCTAssertNil(result, "\(label): refused")
                    XCTAssertEqual(asked, [], "\(label): nobody is asked")
                    XCTAssertEqual(granted, [], label)
                } else {
                    XCTAssertEqual(result, allowedInFull, label)
                    XCTAssertEqual(asked, missing.isEmpty ? [] : [missing], "\(label): asked only for what it lacked")
                    XCTAssertEqual(granted, allowedInFull ? missing : [], label)
                }
                try await host.uninstall(id)
            }
        }
    }

    /// The same permission allowed or taken back in Settings changes what Chromium runs the extension with.
    func testAllowingAnOptionalPermissionInSettingsLoadsTheExtensionWithIt() async throws {
        let id = try await turnedOnCapabilities()
        try await host.setPermission("downloads", .grant(), for: id)
        XCTAssertEqual(engine.loads.last, "downloads")
        try await host.setPermission("downloads", .deny(), for: id)
        XCTAssertEqual(engine.loads.last, "")
        XCTAssertEqual(host.installedExtension(id)?.isEnabled, true, "an optional permission never turns it off")
    }

    func testUninstallRemovesItFromChromiumAndDeletesItsFiles() async throws {
        let id = try await host.install(from: EngineHarness.fixture("marker")).id
        try await host.enable(id)
        let package = try XCTUnwrap(host.packageFolder(id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: package.path))
        try await host.uninstall(id)
        XCTAssertEqual(engine.calls.last, "uninstall chromium-1")
        XCTAssertNil(host.installedExtension(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: package.path))
    }

    func testPrivateWindowsAreNotOffered() async throws {
        let id = try await host.install(from: EngineHarness.fixture("marker")).id
        XCTAssertFalse(host.offersPrivateBrowsingAccess)
        do {
            try await host.setPrivateBrowsingAccess(true, for: id)
            XCTFail("private access was accepted")
        } catch ExtensionHostError.unsupportedByBrowser {
        }
    }

    /// The restart brief: Chromium loads its unpacked extensions by itself at start, and one it lost is loaded again.
    func testRestoreLoadsAgainWhatChromiumLost() async throws {
        let id = try await host.install(from: EngineHarness.fixture("marker")).id
        try await host.enable(id)
        let reopened = try ChromiumExtensionHost(configuration: host.configuration, engine: engine)
        engine.loaded = []
        engine.calls = []
        let failures = await reopened.restore()
        XCTAssertTrue(failures.isEmpty, "\(failures)")
        XCTAssertEqual(engine.calls.first?.hasPrefix("load "), true, "\(engine.calls)")
        XCTAssertEqual(reopened.installedExtension(id)?.isLoaded, true)
    }
}

/// The shim each Chromium extension runs with, and the ids Chromium gives unpacked extensions.
@MainActor
final class ChromiumBridgePackageTests: XCTestCase {
    /// Chromium's own `crx_file::id_util` test expects this id for the bytes "test".
    func testIdsAreMadeAsChromiumMakesThem() {
        XCTAssertEqual(ChromiumBridgePackage.chromiumID(of: Data("test".utf8)), "jpignaibiiemhngfjkcpokkamffknabf")
    }

    func testTheBridgeExtensionsIdComesFromItsKey() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "loon-bridge-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try ChromiumBridgePackage.writeBridgeExtension(to: folder)
        XCTAssertEqual(try ChromiumBridgePackage.chromiumID(forUnpackedFolder: folder), ChromiumBridgePackage.bridgeExtensionID)
    }

    /// The extension's worker and pages run the shim before their own code; the package's own files stay as they were.
    func testPrepareRunsTheShimFirstAndKeepsTheExtensionsOwnCode() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "loon-prepare-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let package = EngineHarness.fixture("messenger")
        try ChromiumBridgePackage.prepare(package: package, into: folder)
        // Chromium refuses to load an extension with any other top-level name starting with "_".
        let topLevel = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(topLevel.filter { $0.hasPrefix("_") && !["_locales", "_metadata"].contains($0) }, [])

        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "manifest.json"))) as? [String: Any])
        XCTAssertEqual((manifest["background"] as? [String: Any])?["service_worker"] as? String, "loon-bridge-worker.js",
                       "the worker stays in the extension's own folder, so its relative addresses resolve as before")
        let worker = try String(contentsOf: folder.appending(path: "loon-bridge-worker.js"), encoding: .utf8)
        XCTAssertEqual(worker, "importScripts('/loon-bridge-shim/shim.js', '/sw.js');\n")
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "sw.js")), try Data(contentsOf: package.appending(path: "sw.js")))

        let popup = try String(contentsOf: folder.appending(path: "popup.html"), encoding: .utf8)
        let original = try String(contentsOf: package.appending(path: "popup.html"), encoding: .utf8)
        XCTAssertEqual(popup.replacingOccurrences(of: #"<script src="/loon-bridge-shim/shim.js"></script>"#, with: ""), original)
        let shim = try XCTUnwrap(popup.range(of: "loon-bridge-shim/shim.js"))
        let ownScript = try XCTUnwrap(popup.range(of: "popup.js"))
        XCTAssertLessThan(shim.lowerBound, ownScript.lowerBound, "the shim runs before the popup's own script")
    }

    func testAModuleWorkerImportsTheShimFirst() throws {
        let package = FileManager.default.temporaryDirectory.appending(path: "loon-module-\(UUID().uuidString)", directoryHint: .isDirectory)
        let folder = package.appendingPathExtension("loaded")
        defer {
            try? FileManager.default.removeItem(at: package)
            try? FileManager.default.removeItem(at: folder)
        }
        try FileManager.default.createDirectory(at: package.appending(path: "js"), withIntermediateDirectories: true)
        try Data(#"{"manifest_version": 3, "name": "M", "version": "1", "background": {"service_worker": "/js/background.js", "type": "module"}}"#.utf8)
            .write(to: package.appending(path: "manifest.json"))
        try Data("export {};".utf8).write(to: package.appending(path: "js/background.js"))
        try ChromiumBridgePackage.prepare(package: package, into: folder)
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "manifest.json"))) as? [String: Any])
        XCTAssertEqual((manifest["background"] as? [String: Any])?["service_worker"] as? String, "js/loon-bridge-worker.js")
        let worker = try String(contentsOf: folder.appending(path: "js/loon-bridge-worker.js"), encoding: .utf8)
        XCTAssertEqual(worker, "import '/loon-bridge-shim/shim.js';\nimport '/js/background.js';\n")
    }

    /// Chromium sees an optional API permission only once the person allowed it, and then as a required one, so its
    /// own prompt, which Loon's pages never show, has nothing to ask about.
    func testOptionalAPIPermissionsReachChromiumOnlyAsAllowed() throws {
        let package = EngineHarness.fixture("capabilities")
        for granted in [Set<String>(), ["cookies"]] {
            let folder = FileManager.default.temporaryDirectory.appending(path: "loon-optional-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: folder) }
            try ChromiumBridgePackage.prepare(package: package, into: folder, grantedOptionalPermissions: granted.union(["nativeMessaging"]))
            let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: folder.appending(path: "manifest.json"))) as? [String: Any])
            XCTAssertEqual(manifest["permissions"] as? [String],
                           ["storage", "tabs", "offscreen", "userScripts", "sidePanel", "loonMadeUpPermission"] + granted.sorted())
            XCTAssertEqual(manifest["optional_permissions"] as? [String], [])
            XCTAssertEqual(manifest["optional_host_permissions"] as? [String], ["<all_urls>"])
        }
    }

    func testTheShimGoesFirstInAPageWithoutAHeadTag() {
        let tag = #"<script src="/loon-bridge-shim/shim.js"></script>"#
        XCTAssertEqual(ChromiumBridgePackage.insertShim(into: "<!doctype html><title>x</title>"), "<!doctype html>\(tag)<title>x</title>")
        XCTAssertEqual(ChromiumBridgePackage.insertShim(into: "<HTML lang=en><HEAD id=h><script src=a.js></script>"),
                       "<HTML lang=en><HEAD id=h>\(tag)<script src=a.js></script>")
    }
}

/// Records what the host asks of Chromium. As Chromium makes an unpacked extension's id from its folder's path,
/// each folder keeps the id it was first given.
@MainActor
private final class RecordingEngine: ChromiumExtensionEngine {
    var calls: [String] = []
    var loaded: [ChromiumLoadedExtension] = []
    private var ids: [URL: String] = [:]

    /// The optional permissions each load ran with, sorted and joined.
    var loads: [String] = []

    func load(package: URL, into folder: URL, grantedOptionalPermissions: Set<String>) async throws -> String {
        calls.append("load \(folder.lastPathComponent)")
        loads.append(grantedOptionalPermissions.sorted().joined(separator: ","))
        let id = ids[folder] ?? "chromium-\(ids.count + 1)"
        ids[folder] = id
        loaded.removeAll { $0.id == id }
        loaded.append(.init(id: id, isEnabled: true))
        return id
    }

    func setEnabled(_ enabled: Bool, chromiumID: String) async throws {
        calls.append("enabled \(enabled) \(chromiumID)")
        if let index = loaded.firstIndex(where: { $0.id == chromiumID }) { loaded[index].isEnabled = enabled }
    }

    func setSiteAccess(_ patterns: [String], chromiumID: String) async throws {
        calls.append("sites [\(patterns.joined(separator: ", "))] \(chromiumID)")
    }

    func uninstall(chromiumID: String) async throws {
        calls.append("uninstall \(chromiumID)")
        loaded.removeAll { $0.id == chromiumID }
    }

    func loadedExtensions() async throws -> [ChromiumLoadedExtension] { loaded }
}
