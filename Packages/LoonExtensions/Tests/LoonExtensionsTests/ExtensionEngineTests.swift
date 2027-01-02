// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
@testable import LoonExtensions
import WebKit
import XCTest

/// End-to-end scenarios executed by system WebKit against self-authored MV3 fixtures and a loopback server.
@MainActor
final class ExtensionEngineTests: XCTestCase {
    private var harness: EngineHarness!

    override func setUp() async throws {
        harness = try await EngineHarness()
    }

    override func tearDown() async throws {
        await harness?.tearDown()
        harness = nil
    }

    // MARK: Helpers

    private func installMessenger(in profile: EngineHarness.Profile, grant: Bool = true, enable: Bool = true) async throws -> ExtensionID {
        let installed = try await profile.host.install(from: EngineHarness.fixture("messenger"))
        if grant {
            try await profile.host.setPermission("storage", .grant(), for: installed.id)
            try await profile.host.setHostAccess("http://127.0.0.1/*", .grant(), for: installed.id)
        }
        if enable { try await profile.host.enable(installed.id) }
        return installed.id
    }

    /// Records `id` as enabled in the install list under `storage`, as a session before a relaunch would have,
    /// without loading it in this process. A real relaunch is a new process; here the old host lives on, and when
    /// its unload of an extension reaches WebKit after the new host loaded the same id, the new copy stops
    /// answering messages for good. So a relaunch test must never load an extension in both hosts.
    private func recordAsEnabled(_ id: ExtensionID, storage: URL) throws {
        let file = ExtensionStateFile(url: storage.appending(path: "extensions.json"))
        var records = try file.load()
        let index = try XCTUnwrap(records.firstIndex { $0.id == id })
        records[index].isEnabled = true
        try file.save(records)
    }

    /// Loads the test page and waits for the messenger's content script to receive its service-worker reply.
    private func messengerReply(_ tab: ExtensionTab) async throws -> [String: Any] {
        try await harness.load(tab, "/page.html")
        return try await awaitMessengerReply(tab)
    }

    /// Waits for the content script on the current page to receive its service-worker reply.
    private func awaitMessengerReply(_ tab: ExtensionTab) async throws -> [String: Any] {
        let raw = try await harness.waitFor("messenger reply") { try await self.harness.dataset(tab)["loonMessenger"] }
        let payload = try XCTUnwrap(harness.json(raw))
        return try XCTUnwrap(payload["reply"] as? [String: Any], "content script reported \(payload)")
    }

    private func injectedMarkers(_ tab: ExtensionTab) async throws -> Set<String> {
        Set(try await harness.dataset(tab).keys.filter { $0.hasPrefix("marker_") })
    }

    private func markerKey(_ id: ExtensionID) -> String {
        "marker_" + id.rawValue.filter { $0.isLetter || $0.isNumber }
    }

    // MARK: Scenarios

    func testContentScriptMessagesServiceWorkerWithStorageRoundTrip() async throws {
        let profile = try harness.makeProfile()
        let id = try await installMessenger(in: profile)
        let tab = try harness.openTab(in: profile)

        let reply = try await messengerReply(tab)
        let dataset = try await harness.dataset(tab)
        let nonce = try XCTUnwrap(harness.json(dataset["loonMessenger"])?["nonce"] as? String)

        XCTAssertEqual(reply["from"] as? String, "service-worker")
        XCTAssertEqual(reply["extensionId"] as? String, id.rawValue, "runtime.id is the host-assigned id")
        XCTAssertEqual(reply["storedNonce"] as? String, nonce, "service worker read back what it wrote to storage.local")
        XCTAssertEqual(reply["visits"] as? Int, 1)
        XCTAssertNotNil(reply["senderTabId"] as? Int, "the sender is attributed to a tab")
        XCTAssertEqual(reply["senderUrl"] as? String, harness.url("/page.html").absoluteString)

        let storage = try await harness.extensionStorage(profile.host, id)
        XCTAssertEqual(storage["lastNonce"] as? String, nonce, "storage is visible from the extension's own page")
        await harness.snapshot(tab.webView!, name: "messenger-page")
        harness.receipt("messenger", ["reply": reply, "storage": storage])
    }

    func testNothingIsGrantedByDefault() async throws {
        let profile = try harness.makeProfile()
        let id = try await installMessenger(in: profile, grant: false)
        let report = try await profile.host.capabilityReport(for: id)
        XCTAssertTrue(report.isEnabled)
        XCTAssertEqual(report.permissions.map(\.status), [.notDecided])
        XCTAssertEqual(report.hostAccess.map(\.status), [.notDecided])

        let tab = try harness.openTab(in: profile)
        try await harness.load(tab, "/page.html")
        try await Task.sleep(for: .seconds(2))
        let dataset = try await harness.dataset(tab)
        XCTAssertNil(dataset["loonMessengerInjected"], "no host access was granted, so the content script must not run")
        XCTAssertTrue(profile.shell.prompts.isEmpty, "loading an extension must not raise prompts on its own")

        // An explicit grant is what turns it on, without waiting for a relaunch or even a reload:
        // WebKit injects into the already-open matching page.
        try await profile.host.setPermission("storage", .grant(), for: id)
        try await profile.host.setHostAccess("http://127.0.0.1/*", .grant(), for: id)
        let reply = try await awaitMessengerReply(tab)
        XCTAssertEqual(reply["visits"] as? Int, 1)
        let report2 = try await profile.host.capabilityReport(for: id)
        XCTAssertEqual(report2.permissions.map(\.status), [.granted])
        XCTAssertEqual(report2.hostAccess.map(\.status), [.granted])
    }

    func testExplicitDenialOverridesRequest() async throws {
        let profile = try harness.makeProfile()
        let id = try await installMessenger(in: profile)
        try await profile.host.setHostAccess("http://127.0.0.1/*", .deny(), for: id)
        let tab = try harness.openTab(in: profile)
        try await harness.load(tab, "/page.html")
        try await Task.sleep(for: .seconds(2))
        let dataset = try await harness.dataset(tab)
        XCTAssertNil(dataset["loonMessengerInjected"])
        let report = try await profile.host.capabilityReport(for: id)
        XCTAssertEqual(report.hostAccess.first?.status, .denied)
    }

    func testDeclarativeNetRequestBlocksOnlyOnceGranted() async throws {
        let profile = try harness.makeProfile()
        let installed = try await profile.host.install(from: EngineHarness.fixture("blocker"))
        try await profile.host.enable(installed.id)
        let tab = try harness.openTab(in: profile)

        // Not granted: the rule must not apply, and the report must say why.
        var report = try await profile.host.capabilityReport(for: installed.id)
        guard case .inactive(let reason, let rulesets) = report.contentRules else { return XCTFail("expected inactive rules, got \(report.contentRules)") }
        XCTAssertTrue(reason.contains("declarativeNetRequest"))
        XCTAssertEqual(rulesets.first?.ruleCount, 1)
        try await harness.load(tab, "/dnr.html")
        let ungranted = try await harness.waitFor("script settled") { try await self.scriptState(tab) }
        XCTAssertEqual(ungranted, "loaded")
        XCTAssertEqual(harness.server.requestCount(for: "/dnr-blocked.js"), 1)

        // Granted: the report never claims filtering is active, so the test proves it on the wire.
        try await profile.host.setPermission("declarativeNetRequest", .grant(), for: installed.id)
        report = try await profile.host.capabilityReport(for: installed.id)
        XCTAssertEqual(report.contentRules, .permittedUnconfirmed(rulesets: rulesets))
        XCTAssertTrue(report.hostAccess.isEmpty, "a block rule needs no host access")

        let started = ContinuousClock.now
        try await waitForScript(tab, "blocked", description: "rule to take effect")
        let elapsed = ContinuousClock.now - started
        let requestsWhileBlocked = harness.server.requestCount(for: "/dnr-blocked.js")
        for _ in 0..<3 {
            try await harness.load(tab, "/dnr.html")
            let state = try await harness.waitFor("script settled") { try await self.scriptState(tab) }
            XCTAssertEqual(state, "blocked")
        }
        XCTAssertEqual(harness.server.requestCount(for: "/dnr-blocked.js"), requestsWhileBlocked, "blocked requests never reach the server")
        let ranInPage = try await tab.webView!.evaluateJavaScript("window.__dnrRan === true") as? Bool
        XCTAssertEqual(ranInPage, false)
        harness.receipt("dnr", [
            "millisecondsUntilEffective": elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000,
            "serverRequestsForBlockedScript": requestsWhileBlocked,
        ])

        // Revoking must stop the rule too; WebKit only re-reads rules at load, so the host reloads.
        try await profile.host.setPermission("declarativeNetRequest", .reset, for: installed.id)
        try await waitForScript(tab, "loaded", description: "rule to be revoked")
        XCTAssertGreaterThan(harness.server.requestCount(for: "/dnr-blocked.js"), requestsWhileBlocked)

        // Disabling the extension removes the rule as well.
        try await profile.host.setPermission("declarativeNetRequest", .grant(), for: installed.id)
        try await waitForScript(tab, "blocked", description: "rule to return")
        try profile.host.disable(installed.id)
        try await waitForScript(tab, "loaded", description: "rule to be removed")
    }

    /// A copy of a fixture with its manifest changed, for a shape no other test needs.
    private func variant(of fixture: String, files: [String: String] = [:], _ change: (inout [String: Any]) -> Void) throws -> URL {
        let copy = harness.root.appending(path: "\(fixture)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: EngineHarness.fixture(fixture), to: copy)
        let manifestURL = copy.appending(path: "manifest.json")
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        change(&manifest)
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        for (name, text) in files { try Data(text.utf8).write(to: copy.appending(path: name)) }
        return copy
    }

    private struct EndedFirst: Error { let description: String }
    private struct Unexpected: Error { let description: String }

    /// Reloads under test, each with its result read once, so the waits and the cleanup see the same answer.
    @MainActor private final class Reloads {
        var tasks: [Task<Void, Error>] = []
        var results: [Int: Result<Void, Error>] = [:]

        func start(_ work: @escaping @MainActor () async throws -> Void) -> Int {
            let index = tasks.count, task = Task { try await work() }
            tasks.append(task)
            Task { @MainActor in self.results[index] = await task.result }
            return index
        }
    }

    /// A reload's result, failing after the harness deadline instead of waiting without end.
    private func outcome(of reload: Int, in reloads: Reloads, _ description: String) async throws -> Result<Void, Error> {
        try await harness.waitFor(description) { reloads.results[reload] }
    }

    /// Waits until `gate` holds, under the harness deadline; a reload that ends first fails the wait at once
    /// with its own error.
    private func reaches(_ description: String, _ reload: Int, in reloads: Reloads, _ gate: @escaping @MainActor () -> Bool) async throws {
        let reached = try await harness.waitFor(description) { gate() ? true : reloads.results[reload].map { _ in false } }
        if !reached {
            try reloads.results[reload]?.get()
            throw EndedFirst(description: description)
        }
    }

    // Review of the site-icon change: Loon makes no icon request of its own while a profile may block
    // requests, so that answer must hold at every point of a reload, and a second reload started while the
    // first still waits for its load must not lose it when the first one ends. Protection ends at once when
    // the reload that could still load the extension fails, or when the extension is turned off, even while
    // a reload they superseded still waits.
    func testRequestBlockingHoldsThroughReloadsUntilTheyCannotLoad() async throws {
        let profile = try harness.makeProfile(backgroundStartupTimeout: .seconds(60)), host = profile.host
        let source = try variant(of: "blocker", files: ["sw.js": ""]) { $0["background"] = ["service_worker": "sw.js"] }
        let id = try await host.install(from: source).id
        try await host.setPermission("declarativeNetRequest", .grant(), for: id)
        var holdStarts = false, starts: [@MainActor (Error?) -> Void] = [], reads: [CheckedContinuation<Void, Never>] = []
        var blockingStarts = 0
        let reloads = Reloads()
        func reload(_ privateAccess: Bool) -> Int { reloads.start { try await host.setPrivateBrowsingAccess(privateAccess, for: id) } }
        // Whatever fails, nothing stays held, no hook outlives the test and every reload has ended before
        // the harness removes its WebKit state. A reload's task awaits its load, so its result arriving means
        // the load ended too. Released loads still answer through the background stand-in, never real WebKit
        // background work, so the hooks go only once every reload has ended. One that cannot end is failed
        // and its load superseded; if even that does not end it, the load may still hold the profile's
        // store, so neither teardown nor the bundle's sweep removes that store.
        func settle() async {
            host.afterPackageRead = nil
            holdStarts = false
            reads.forEach { $0.resume() }
            reads.removeAll()
            starts.forEach { $0(nil) }
            starts.removeAll()
            defer {
                host.startBackgroundContent = nil
                host.onRequestBlockingStart = nil
            }
            for index in reloads.tasks.indices {
                if (try? await outcome(of: index, in: reloads, "reload \(index) to end once released")) != nil { continue }
                XCTFail("reload \(index) never ended once released")
                do { try host.disable(id) } catch { XCTFail("turning the blocker off failed: \(error)") }
                if (try? await outcome(of: index, in: reloads, "reload \(index) to end once superseded")) == nil {
                    XCTFail("reload \(index) still waits on its load; store \(profile.storeID) is left in place")
                    harness.keepStore(of: profile)
                }
            }
        }
        host.startBackgroundContent = { _, completion in if holdStarts { starts.append(completion) } else { completion(nil) } }
        host.onRequestBlockingStart = { blockingStarts += 1 }
        do {
            try await host.enable(id)
            XCTAssertTrue(host.mayBlockRequests)

            holdStarts = true
            let older = reload(true)
            try await reaches("the first reload's load waits for its background", older, in: reloads) { starts.count == 1 }
            host.afterPackageRead = { _ in await withCheckedContinuation { reads.append($0) } }
            let newer = reload(false)
            try await reaches("the second reload has unloaded and waits to load", newer, in: reloads) { reads.count == 1 }
            XCTAssertEqual(host.installedExtension(id)?.isLoaded, false)
            XCTAssertTrue(host.mayBlockRequests, "unloaded inside a reload, the blocker still counts")

            starts.removeFirst()(nil)
            _ = try await outcome(of: older, in: reloads, "the first reload")
            XCTAssertEqual(host.installedExtension(id)?.isLoaded, false, "the second reload still waits to load")
            XCTAssertTrue(host.mayBlockRequests, "the first reload ending does not end the second's protection")

            holdStarts = false
            host.afterPackageRead = nil
            reads.removeFirst().resume()
            try await outcome(of: newer, in: reloads, "the second reload").get()
            XCTAssertEqual(host.installedExtension(id)?.isLoaded, true)
            XCTAssertTrue(host.mayBlockRequests)
            XCTAssertEqual(blockingStarts, 1, "protection never dropped, so it never started again")

            // A replacement that cannot read its package fails before it registers.
            holdStarts = true
            let waiting = reload(true)
            try await reaches("a reload's load waits for its background", waiting, in: reloads) { starts.count == 1 }
            let manifest = profile.storageDirectory.appending(path: "packages/\(id.rawValue)/manifest.json")
            let aside = manifest.deletingLastPathComponent().appending(path: "manifest.aside")
            try FileManager.default.moveItem(at: manifest, to: aside)
            do {
                defer {
                    host.afterPackageRead = nil
                    do { try FileManager.default.moveItem(at: aside, to: manifest) } catch { XCTFail("the manifest was not put back: \(error)") }
                }
                // Registration rejects with the same error, so only never reaching this hook shows the read failed.
                var packageRead = false
                host.afterPackageRead = { _ in packageRead = true }
                let failing = try await outcome(of: reload(false), in: reloads, "the failing replacement")
                guard case .failure(ExtensionHostError.engineRejected(let reason)) = failing else {
                    throw Unexpected(description: "the replacement was not rejected: \(failing)")
                }
                XCTAssertFalse(packageRead, "the replacement was rejected before its package was read")
                XCTAssertEqual(host.installedExtension(id)?.loadError, reason)
            }
            XCTAssertEqual(host.installedExtension(id)?.isLoaded, false)
            XCTAssertFalse(host.mayBlockRequests, "no reload can load the blocker, though an older one still waits")
            starts.removeFirst()(nil)
            _ = try await outcome(of: waiting, in: reloads, "the superseded reload")
            XCTAssertFalse(host.mayBlockRequests)

            holdStarts = false
            try await host.enable(id)
            XCTAssertTrue(host.mayBlockRequests)
            holdStarts = true
            let disabled = reload(true)
            try await reaches("a third reload's load waits for its background", disabled, in: reloads) { starts.count == 1 }
            try host.disable(id)
            XCTAssertFalse(host.mayBlockRequests, "turned off, the blocker no longer counts while that reload waits")
            starts.removeFirst()(nil)
            _ = try await outcome(of: disabled, in: reloads, "the reload superseded by turning it off")
            XCTAssertFalse(host.mayBlockRequests)
            XCTAssertEqual(host.installedExtension(id)?.isLoaded, false)
        } catch {
            await settle()
            throw error
        }
        await settle()
    }

    private func context(_ host: ExtensionHost, _ id: ExtensionID) -> WKWebExtensionContext? {
        contexts(host, id).first
    }

    /// What WebKit holds of one extension. The host keeps an empty extension of its own loaded beside them.
    private func contexts(_ host: ExtensionHost, _ id: ExtensionID) -> [WKWebExtensionContext] {
        host.controller.extensionContexts.filter { $0.uniqueIdentifier == id.rawValue }
    }

    // Review of the site-icon change: a grant revoked without a reload (an extension with no static rules)
    // must end protection, so the next grant starts it again and stops Loon's icon reads under way.
    func testRevokingAGrantWithoutAReloadLetsTheNextGrantStartBlocking() async throws {
        let profile = try harness.makeProfile(), host = profile.host
        let source = try variant(of: "blocker") { $0["declarative_net_request"] = nil }
        let id = try await host.install(from: source).id
        try await host.enable(id)
        var blockingStarts = 0
        host.onRequestBlockingStart = { blockingStarts += 1 }
        defer { host.onRequestBlockingStart = nil }
        let loaded = try XCTUnwrap(context(host, id))
        XCTAssertFalse(host.mayBlockRequests)

        try await host.setPermission("declarativeNetRequest", .grant(), for: id)
        XCTAssertTrue(host.mayBlockRequests)
        XCTAssertEqual(blockingStarts, 1)
        try await host.setPermission("declarativeNetRequest", .reset, for: id)
        XCTAssertFalse(host.mayBlockRequests)
        try await host.setPermission("declarativeNetRequest", .grant(), for: id)
        XCTAssertEqual(blockingStarts, 2, "the second grant starts blocking again")
        XCTAssertTrue(context(host, id) === loaded, "the same loaded context throughout: nothing was reloaded")
    }

    // The whole process ended with signal 11 when a request blocker was unloaded within milliseconds of loading,
    // while WebKit still had reads of its saved rules queued (https://bugs.webkit.org/show_bug.cgi?id=305585).
    // An early unload only sometimes loses that race, so this checks that WebKit still holds the blocker right
    // after each way a person can unload it: revoking its permission, which reloads it, and turning it off.
    func testUnloadingARequestBlockerAsItLoadsWaitsForItsSavedRules() async throws {
        let profile = try harness.makeProfile(), host = profile.host
        let id = try await host.install(from: EngineHarness.fixture("blocker")).id
        func assertHeld(_ outgoing: WKWebExtensionContext, _ change: String) {
            XCTAssertEqual(host.installedExtension(id)?.isLoaded, false, "\(change): off for the person at once")
            XCTAssertFalse(host.mayBlockRequests, change)
            XCTAssertTrue(context(host, id) === outgoing, "\(change): WebKit keeps it while it may still read its rules")
        }
        for round in 1...5 {
            try await host.setPermission("declarativeNetRequest", .grant(), for: id)
            try await host.enable(id)
            let revoked = try XCTUnwrap(context(host, id))
            let reload = Task { try await host.setPermission("declarativeNetRequest", .reset, for: id) }
            // Runs right behind the task's first step, which unloads, and before any answer from WebKit.
            for _ in 0..<100 where host.installedExtension(id)?.isLoaded == true { await Task.yield() }
            assertHeld(revoked, "round \(round), revoked")
            try await reload.value
            XCTAssertEqual(contexts(host, id).count, 1, "round \(round): only the reloaded blocker is left")

            try await host.setPermission("declarativeNetRequest", .grant(), for: id)
            let disabled = try XCTUnwrap(context(host, id))
            try host.disable(id)
            assertHeld(disabled, "round \(round), turned off")
        }
        await host.waitForUnloads()
        XCTAssertEqual(contexts(host, id), [], "WebKit lets the blocker go once it has read its rules")
    }

    // A page opened while Loon turned a request blocker off was lost: WebKit ended the page's process when a report
    // of its loading arrived just after the last extension was unloaded (https://bugs.webkit.org/show_bug.cgi?id=328608).
    // Frames that load without pause keep such reports on their way at every moment.
    func testAPageLoadingWhileTheLastExtensionIsTurnedOffStaysOpen() async throws {
        let profile = try harness.makeProfile(), host = profile.host
        let id = try await host.install(from: EngineHarness.fixture("blocker")).id
        try await host.setPermission("declarativeNetRequest", .grant(), for: id)
        let tab = try harness.openTab(in: profile), page = try XCTUnwrap(tab.webView)
        for round in 1...5 {
            try await host.enable(id)
            try await harness.load(tab, "/page.html")
            _ = try await page.callAsyncJavaScript("""
                window.framesLoaded = 0;
                for (let i = 0; i < 4; i++) {
                    const frame = document.createElement('iframe');
                    frame.onload = () => { frame.srcdoc = `<p>${++framesLoaded}</p>`; };
                    document.body.append(frame);
                }
                """, contentWorld: .page)
            func framesLoaded() async -> Int { (try? await page.evaluateJavaScript("window.framesLoaded")) as? Int ?? 0 }
            _ = try await harness.waitFor("frames loading") { await framesLoaded() > 20 ? true : nil }
            try host.disable(id)
            await host.waitForUnloads()
            XCTAssertEqual(contexts(host, id), [], "round \(round): WebKit has let the blocker go")
            let atUnload = await framesLoaded()
            XCTAssertGreaterThan(atUnload, 20, "round \(round): the page is still the one that was loading")
            _ = try await harness.waitFor("round \(round): the page goes on loading") { await framesLoaded() > atUnload ? true : nil }
        }
    }

    private func waitForScript(_ tab: ExtensionTab, _ expected: String, description: String) async throws {
        _ = try await harness.waitFor(description, timeout: .seconds(30), interval: .milliseconds(250)) { () -> Bool? in
            try await self.harness.load(tab, "/dnr.html")
            let state = try await self.harness.waitFor("script settled") { try await self.scriptState(tab) }
            return state == expected ? true : nil
        }
    }

    private func scriptState(_ tab: ExtensionTab) async throws -> String? {
        let state = try await tab.webView!.evaluateJavaScript("window.__dnr") as? String
        return state == "pending" ? nil : state
    }

    /// A deleted profile's extension storage goes, through a controller of its own; another
    /// profile's storage stays.
    func testRemovingADeletedProfilesPersistentStorageLeavesOtherProfilesAlone() async throws {
        let deleted = try harness.makeProfile(persistsExtensionStorage: true)
        let other = try harness.makeProfile(persistsExtensionStorage: true)
        var extensionIDs: [UUID: ExtensionID] = [:]
        for profile in [deleted, other] {
            extensionIDs[profile.id] = try await installMessenger(in: profile)
            let reply = try await messengerReply(try harness.openTab(in: profile))
            XCTAssertEqual(reply["visits"] as? Int, 1)
        }
        let types = WKWebExtensionController.allExtensionDataTypes
        func storedBytes(_ profile: EngineHarness.Profile) async -> Int {
            await profile.host.controller.dataRecords(ofTypes: types).map(\.totalSizeInBytes).reduce(0, +)
        }
        // Where WebKit keeps `storage.local` for this test process.
        func localStorageFile(_ profile: EngineHarness.Profile) throws -> URL {
            let bundleID = try XCTUnwrap(Bundle.main.bundleIdentifier)
            return FileManager.default.homeDirectoryForCurrentUser.appending(
                path: "Library/WebKit/\(bundleID)/WebExtensions/\(profile.id.uuidString)/\(extensionIDs[profile.id]!.rawValue)/LocalStorage.db")
        }
        let beforeBytes = await storedBytes(deleted)
        XCTAssertGreaterThan(beforeBytes, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: try localStorageFile(deleted).path))

        deleted.host.unloadAll()  // as the shell does when it deletes the profile
        try await ExtensionHost.removePersistentStorage(profileID: deleted.id)

        let afterBytes = await storedBytes(deleted)
        XCTAssertEqual(afterBytes, 0, "no extension data remains for the deleted profile")
        XCTAssertFalse(FileManager.default.fileExists(atPath: try localStorageFile(deleted).path))
        let otherBytes = await storedBytes(other)
        XCTAssertGreaterThan(otherBytes, 0, "another profile's extension storage is untouched")
        XCTAssertTrue(FileManager.default.fileExists(atPath: try localStorageFile(other).path))

        // A profile that never stored anything has nothing to remove.
        let unused = UUID()
        TestDataJanitor.shared.track(controller: unused)
        try await ExtensionHost.removePersistentStorage(profileID: unused)
    }

    func testDisableAndReenableKeepStorageAndUninstallRemovesIt() async throws {
        let profile = try harness.makeProfile(persistsExtensionStorage: true)
        let id = try await installMessenger(in: profile)
        let tab = try harness.openTab(in: profile)
        let reply1 = try await messengerReply(tab)
        XCTAssertEqual(reply1["visits"] as? Int, 1)

        try profile.host.disable(id)
        XCTAssertEqual(profile.host.installedExtension(id)?.isEnabled, false)
        try await harness.load(tab, "/page.html")
        try await Task.sleep(for: .seconds(2))
        let disabledDataset = try await harness.dataset(tab)
        XCTAssertNil(disabledDataset["loonMessengerInjected"], "a disabled extension must not inject")

        // Re-enabling injects into the already-open matching page.
        try await profile.host.enable(id)
        let reply = try await awaitMessengerReply(tab)
        XCTAssertEqual(reply["visits"] as? Int, 2, "storage survives disable and re-enable")
        XCTAssertEqual(reply["extensionId"] as? String, id.rawValue, "runtime.id is stable across re-enable")

        let dataTypes = WKWebExtensionController.allExtensionDataTypes
        let stored = await profile.host.controller.dataRecords(ofTypes: dataTypes).filter { $0.uniqueIdentifier == id.rawValue }
        XCTAssertGreaterThan(stored.map(\.totalSizeInBytes).reduce(0, +), 0)
        try await profile.host.uninstall(id)
        XCTAssertNil(profile.host.installedExtension(id))
        // WebKit may keep an empty record for an unloaded extension; what matters is that no data remains.
        let remaining = await profile.host.controller.dataRecords(ofTypes: dataTypes).filter { $0.uniqueIdentifier == id.rawValue }
        XCTAssertEqual(remaining.map(\.totalSizeInBytes).reduce(0, +), 0, "uninstall removes extension storage")
        let packages = try FileManager.default.contentsOfDirectory(atPath: profile.storageDirectory.appending(path: "packages").path)
        XCTAssertTrue(packages.isEmpty, "uninstall removes package files")

        // Enabling also injects into the page already open, so a load after the reinstall would count a second visit.
        try await harness.load(tab, "/page.html")
        let reinstalled = try await installMessenger(in: profile)
        XCTAssertNotEqual(reinstalled, id)
        let reply2 = try await awaitMessengerReply(tab)
        XCTAssertEqual(reply2["visits"] as? Int, 1, "a reinstall starts with empty storage")
    }

    /// Enabling an extension while its uninstall awaits WebKit's data removal must not leave a loaded
    /// extension without a record, or its files behind (machine 6's suspected orphan).
    func testEnableDuringUninstallLeavesNoOrphan() async throws {
        let profile = try harness.makeProfile(persistsExtensionStorage: true)
        let id = try await installMessenger(in: profile)
        let uninstalling = Task { @MainActor in try await profile.host.uninstall(id) }
        await Task.yield()
        let enabled = Task { @MainActor in try? await profile.host.enable(id) }
        try await uninstalling.value
        await enabled.value
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertNil(profile.host.installedExtension(id), "the uninstalled extension has no record")
        let loaded = profile.host.controller.extensionContexts.filter { $0.uniqueIdentifier == id.rawValue }
        XCTAssertTrue(loaded.isEmpty, "no extension stays loaded without a record")
        let packages = try FileManager.default.contentsOfDirectory(atPath: profile.storageDirectory.appending(path: "packages").path)
        XCTAssertTrue(packages.isEmpty, "no package files are left")
    }

    /// A second uninstall while the first awaits is refused before it does anything, so it can neither
    /// redo the first one's work nor end its hold on the extension.
    func testASecondUninstallDuringTheFirstIsRefused() async throws {
        let profile = try harness.makeProfile(persistsExtensionStorage: true)
        let id = try await installMessenger(in: profile)
        let first = Task { @MainActor in try await profile.host.uninstall(id) }
        await Task.yield()
        var refused = false
        do { try await profile.host.uninstall(id) } catch { refused = true }
        XCTAssertTrue(refused, "the second uninstall is refused while the first runs")
        var enableRefused = false
        do { try await profile.host.enable(id) } catch { enableRefused = true }
        XCTAssertTrue(enableRefused, "the first uninstall still holds the extension")
        try await first.value
        XCTAssertNil(profile.host.installedExtension(id))
        XCTAssertTrue(profile.host.controller.extensionContexts.filter { $0.uniqueIdentifier == id.rawValue }.isEmpty)
    }

    func testUnknownAndUnsupportedPermissionsAreReported() async throws {
        let profile = try harness.makeProfile()
        let installed = try await profile.host.install(from: EngineHarness.fixture("capabilities"))
        let report = try await profile.host.capabilityReport(for: installed.id)
        let support = Dictionary(uniqueKeysWithValues: report.permissions.map { ($0.name, $0.support) })

        XCTAssertEqual(support["storage"], .recognized)
        XCTAssertEqual(support["tabs"], .recognized)
        XCTAssertEqual(support["loonMadeUpPermission"], .unrecognizedByEngine)
        XCTAssertEqual(support["offscreen"], .unrecognizedByEngine)
        XCTAssertEqual(support["userScripts"], .unrecognizedByEngine)
        XCTAssertEqual(support["downloads"], .unrecognizedByEngine)
        if case .unavailableInHost = support["nativeMessaging"] {} else {
            XCTFail("nativeMessaging must be reported as withheld, got \(String(describing: support["nativeMessaging"]))")
        }
        XCTAssertTrue(report.unsupportedRequests.contains("loonMadeUpPermission"))
        XCTAssertTrue(report.unsupportedRequests.contains("not a pattern"))
        XCTAssertFalse(report.unsupportedRequests.contains("storage"))
        XCTAssertEqual(report.permissions.first { $0.name == "cookies" }?.requirement, .optional)
        XCTAssertEqual(report.hostAccess.first { $0.pattern == "<all_urls>" }?.requirement, .optional)
        XCTAssertTrue(report.hostAccess.allSatisfy { $0.status == .notDecided }, "nothing is granted on install, least of all <all_urls>")
        XCTAssertFalse(report.isEnabled)
        XCTAssertFalse(report.allowsPrivateBrowsing)
        harness.receipt("capabilities", [
            "unsupported": report.unsupportedRequests,
            "permissions": report.permissions.map { "\($0.name): \($0.support), \($0.status)" },
            "engineWarnings": report.engineWarnings,
        ])
    }

    func testPrivateWindowsNeedPerExtensionOptIn() async throws {
        let profile = try harness.makeProfile()
        var ids: [ExtensionID] = []
        for _ in 0..<2 {
            let installed = try await profile.host.install(from: EngineHarness.fixture("marker"))
            try await profile.host.setHostAccess("http://127.0.0.1/*", .grant(), for: installed.id)
            try await profile.host.enable(installed.id)
            ids.append(installed.id)
        }
        let (optedIn, notOptedIn) = (ids[0], ids[1])

        let normalTab = try harness.openTab(in: profile)
        try await harness.load(normalTab, "/page.html")
        let normal = try await harness.waitFor("both markers") { () -> Set<String>? in
            let markers = try await self.injectedMarkers(normalTab)
            return markers.count == 2 ? markers : nil
        }
        XCTAssertEqual(normal, [markerKey(optedIn), markerKey(notOptedIn)])

        let privateWindow = ExtensionWindow(isPrivate: true)
        try profile.host.openWindow(privateWindow)
        let privateStore = WKWebsiteDataStore.nonPersistent()
        let privateTab = try harness.openTab(in: profile, window: privateWindow, privateStore: privateStore)
        try await harness.load(privateTab, "/page.html")
        try await Task.sleep(for: .seconds(2))
        let defaultMarkers = try await injectedMarkers(privateTab)
        XCTAssertTrue(defaultMarkers.isEmpty, "private windows get no extensions by default")

        try await profile.host.setPrivateBrowsingAccess(true, for: optedIn)
        XCTAssertEqual(profile.host.installedExtension(optedIn)?.allowsPrivateBrowsing, true)
        XCTAssertEqual(profile.host.installedExtension(notOptedIn)?.allowsPrivateBrowsing, false)
        try await harness.load(privateTab, "/page.html")
        let privateMarkers = try await harness.waitFor("opted-in marker") { () -> Set<String>? in
            let markers = try await self.injectedMarkers(privateTab)
            return markers.isEmpty ? nil : markers
        }
        try await Task.sleep(for: .seconds(1))
        let settled = try await injectedMarkers(privateTab)
        XCTAssertEqual(privateMarkers, [markerKey(optedIn)])
        XCTAssertEqual(settled, [markerKey(optedIn)], "only the opted-in extension acts in the private window")

        // Private tabs cannot be smuggled onto the profile store or into normal windows.
        let persistentView = try harness.makeWebView(for: profile.host)
        XCTAssertThrowsError(try profile.host.openTab(ExtensionTab(webView: persistentView), in: privateWindow)) {
            XCTAssertEqual($0 as? ExtensionHostError, .privacyMismatch)
        }
        XCTAssertThrowsError(try profile.host.moveTab(privateTab, to: profile.window, at: 0)) {
            XCTAssertEqual($0 as? ExtensionHostError, .privacyMismatch)
        }
    }

    func testProfilesKeepExtensionsAndStorageSeparate() async throws {
        let first = try harness.makeProfile()
        let second = try harness.makeProfile()
        let firstID = try await installMessenger(in: first)
        let secondID = try await installMessenger(in: second)
        let marker = try await first.host.install(from: EngineHarness.fixture("marker"))
        try await first.host.setHostAccess("http://127.0.0.1/*", .grant(), for: marker.id)
        try await first.host.enable(marker.id)
        XCTAssertNotEqual(firstID, secondID)

        let firstTab = try harness.openTab(in: first)
        let secondTab = try harness.openTab(in: second)
        let reply3 = try await messengerReply(firstTab)
        XCTAssertEqual(reply3["visits"] as? Int, 1)
        let reply4 = try await messengerReply(firstTab)
        XCTAssertEqual(reply4["visits"] as? Int, 2)
        let secondReply = try await messengerReply(secondTab)
        XCTAssertEqual(secondReply["visits"] as? Int, 1, "the second profile's extension storage is separate")
        XCTAssertEqual(secondReply["extensionId"] as? String, secondID.rawValue)

        let firstMarkers = try await injectedMarkers(firstTab)
        let secondMarkers = try await injectedMarkers(secondTab)
        XCTAssertEqual(firstMarkers, [markerKey(marker.id)])
        XCTAssertTrue(secondMarkers.isEmpty, "an extension installed in one profile does not run in another")

        XCTAssertEqual(first.host.installedExtensions.map(\.id), [firstID, marker.id])
        XCTAssertEqual(second.host.installedExtensions.map(\.id), [secondID])

        // A web view attached to one profile cannot be registered with another.
        let foreignView = try harness.makeWebView(for: second.host)
        XCTAssertThrowsError(try first.host.openTab(ExtensionTab(webView: foreignView), in: first.window)) {
            XCTAssertEqual($0 as? ExtensionHostError, .wrongProfile)
        }
    }

    /// Bitwarden's background ended at start in a WebKit profile because extension pages named no browser.
    func testExtensionPagesAndWorkersGiveTheConfiguredBrowserName() async throws {
        let name = "Chrome/160.0.0.0 Safari/537.36"
        let profile = try harness.makeProfile(applicationNameForUserAgent: name)
        let id = try await installMessenger(in: profile)
        let agents = try await harness.evaluateInExtension(profile.host, id, """
            return [navigator.userAgent, await chrome.runtime.sendMessage({type: "agent"})];
            """) as? [String]
        XCTAssertEqual(agents?.count, 2)
        for (place, agent) in zip(["page", "service worker"], agents ?? []) {
            XCTAssertTrue(agent.hasSuffix("(KHTML, like Gecko) " + name), "\(place): \(agent)")
        }
    }

    func testActionPopupAndBadgeAreAttributedToExtensionAndTab() async throws {
        let profile = try harness.makeProfile()
        let id = try await installMessenger(in: profile)
        let tab = try harness.openTab(in: profile)
        _ = try await messengerReply(tab)

        let badge = try await harness.waitFor("badge update") {
            profile.shell.actionStates.last { $0.extensionID == id && $0.tab === tab && $0.badgeText == "1" }
        }
        XCTAssertTrue(badge.presentsPopup)
        XCTAssertEqual(profile.host.actionState(for: id, in: tab)?.badgeText, "1")
        XCTAssertEqual(profile.host.actionState(for: id, in: tab)?.label, "Loon Messenger")

        try profile.host.performAction(for: id, in: tab)
        let popup = try await harness.waitFor("popup presentation") { profile.shell.popups.first }
        XCTAssertEqual(popup.extensionID, id)
        XCTAssertTrue(popup.tab === tab, "the popup is attributed to the tab it was opened for")
        harness.hostWebView(popup.webView)
        let state = try await harness.waitFor("popup content") { () -> [String: Any]? in
            let text = try await popup.webView.evaluateJavaScript("document.getElementById('state').textContent") as? String
            return self.harness.json(text)
        }
        XCTAssertEqual(state["popup"] as? Bool, true)
        XCTAssertEqual(state["extensionId"] as? String, id.rawValue)
        XCTAssertEqual(state["visits"] as? Int, 1, "the popup reads the same extension storage")
        await harness.snapshot(popup.webView, name: "messenger-popup")
        popup.close()

        let other = try await profile.host.install(from: EngineHarness.fixture("marker"))
        XCTAssertThrowsError(try profile.host.performAction(for: other.id, in: tab)) {
            XCTAssertEqual($0 as? ExtensionHostError, .notEnabled(other.id))
        }
    }

    func testTabAndWindowEventsAreCoherent() async throws {
        let profile = try harness.makeProfile()
        let installed = try await profile.host.install(from: EngineHarness.fixture("observer"))
        try await profile.host.setPermission("tabs", .grant(), for: installed.id)
        try await profile.host.setPermission("storage", .grant(), for: installed.id)
        try await profile.host.enable(installed.id)
        // Start the worker so its listeners are registered before events arrive.
        _ = try await harness.extensionStorage(profile.host, installed.id)

        let first = try harness.openTab(in: profile)
        let second = try harness.openTab(in: profile)
        try await harness.load(first, "/page.html")
        let otherWindow = ExtensionWindow()
        try profile.host.openWindow(otherWindow)
        try profile.host.moveTab(second, to: otherWindow, at: 0)
        try profile.host.closeTab(first)

        let events = try await harness.waitFor("events recorded") { () -> [[String: Any]]? in
            let events = try await self.harness.extensionStorage(profile.host, installed.id)["events"] as? [[String: Any]] ?? []
            return events.contains { $0["type"] as? String == "removed" } ? events : nil
        }
        harness.receipt("tab-events", ["events": events])
        let types = events.compactMap { $0["type"] as? String }
        let tabIDs = Dictionary(grouping: events.compactMap { event -> (String, Int)? in
            guard let type = event["type"] as? String, let tabID = event["tabId"] as? Int else { return nil }
            return (type, tabID)
        }, by: \.0).mapValues { $0.map(\.1) }

        XCTAssertEqual(tabIDs["created"]?.count, 2, "\(types)")
        let secondID = try XCTUnwrap(tabIDs["created"]?.last)
        let firstID = try XCTUnwrap(tabIDs["created"]?.first)
        XCTAssertNotEqual(firstID, secondID)
        XCTAssertEqual(tabIDs["detached"], [secondID], "moving between windows detaches the same tab id")
        XCTAssertEqual(tabIDs["attached"], [secondID], "and attaches the same tab id")
        XCTAssertEqual(tabIDs["removed"], [firstID])
        XCTAssertTrue(types.contains("windowCreated"), "\(types)")
        if let detached = types.firstIndex(of: "detached"), let attached = types.firstIndex(of: "attached") {
            XCTAssertLessThan(detached, attached)
        }

        // tabs.query agrees with the host's model after the moves.
        let query = try await harness.evaluateInExtension(profile.host, installed.id, """
            const tabs = await chrome.tabs.query({});
            return JSON.stringify(tabs.map(t => ({ id: t.id, windowId: t.windowId, index: t.index })));
            """) as? String
        let tabs = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data((query ?? "[]").utf8)) as? [[String: Int]])
        XCTAssertEqual(tabs.map { $0["id"] }, [secondID])
        XCTAssertEqual(tabs.first?["index"], 0)

        // Events cannot be reported for tabs the host never opened.
        let stray = ExtensionTab(webView: try harness.makeWebView(for: profile.host))
        XCTAssertThrowsError(try profile.host.closeTab(stray)) { XCTAssertEqual($0 as? ExtensionHostError, .tabNotOpen) }
        try profile.host.closeWindow(otherWindow)
        XCTAssertNil(second.window)
    }

    func testDecisionsAndEnabledStateSurviveRelaunch() async throws {
        let storage = harness.root.appending(path: "relaunch-profile", directoryHint: .isDirectory)
        let profileID = UUID()
        let storeID = UUID()
        var profile = try harness.makeProfile(id: profileID, storeID: storeID, storageDirectory: storage)
        let id = try await installMessenger(in: profile, enable: false)
        let disabled = try await profile.host.install(from: EngineHarness.fixture("marker"))
        try await profile.host.setHostAccess("http://127.0.0.1/*", .deny(), for: disabled.id)

        // A new host over the same storage stands in for the relaunch.
        try recordAsEnabled(id, storage: storage)
        profile = try harness.makeProfile(id: profileID, storeID: storeID, storageDirectory: storage)
        XCTAssertEqual(profile.host.installedExtensions.map(\.id), [id, disabled.id])
        XCTAssertEqual(profile.host.installedExtensions.map(\.isEnabled), [true, false])
        XCTAssertEqual(profile.host.installedExtensions.map(\.isLoaded), [false, false], "nothing runs before restore")
        let failures = await profile.host.restore()
        XCTAssertTrue(failures.isEmpty)
        XCTAssertEqual(profile.host.installedExtensions.map(\.isLoaded), [true, false])

        let tab = try harness.openTab(in: profile)
        let reply5 = try await messengerReply(tab)
        XCTAssertEqual(reply5["extensionId"] as? String, id.rawValue)
        let report = try await profile.host.capabilityReport(for: disabled.id)
        XCTAssertEqual(report.hostAccess.first?.status, .denied)
    }

    func testExtensionTabRequestsGoThroughTheShell() async throws {
        let profile = try harness.makeProfile()
        let installed = try await profile.host.install(from: EngineHarness.fixture("observer"))
        try await profile.host.setPermission("tabs", .grant(), for: installed.id)
        try await profile.host.setPermission("storage", .grant(), for: installed.id)
        try await profile.host.enable(installed.id)
        let actions = TestTabActions(host: profile.host)
        let existing = try harness.openTab(in: profile)
        existing.actions = actions
        var created: ExtensionTab?
        profile.shell.openTab = { request in
            let tab = try self.harness.openTab(in: profile, window: request.window ?? profile.window)
            tab.actions = actions
            if let url = request.url { try await self.harness.load(tab.webView!, url) }
            created = tab
            return tab
        }

        let target = harness.url("/other.html").absoluteString
        let result = try await harness.evaluateInExtension(profile.host, installed.id, """
            const tab = await chrome.tabs.create({ url: "\(target)", active: true });
            return JSON.stringify({ id: tab.id, url: tab.url, active: tab.active });
            """) as? String
        let tabInfo = try XCTUnwrap(harness.json(result))
        let request = try XCTUnwrap(profile.shell.openTabRequests.first)
        XCTAssertEqual(request.extensionID, installed.id, "the request is attributed to the extension")
        XCTAssertEqual(request.url?.absoluteString, target)
        XCTAssertTrue(request.active)
        let newTab = try XCTUnwrap(created)
        XCTAssertEqual(profile.window.tabs, [existing, newTab])
        XCTAssertTrue(profile.window.activeTab === newTab)
        XCTAssertEqual(newTab.webView?.url?.absoluteString, target)
        // WebKit hides tab URLs from an extension without host access, even with the "tabs" permission.
        XCTAssertEqual(tabInfo["url"] as? String, "")

        // tabs.update and tabs.remove are carried out by the shell's actions, which update the host.
        let tabID = try XCTUnwrap(tabInfo["id"] as? Int)
        _ = try await harness.evaluateInExtension(profile.host, installed.id, """
            const [first] = await chrome.tabs.query({ index: 0 });
            await chrome.tabs.update(first.id, { active: true });
            await chrome.tabs.remove(\(tabID));
            return "ok";
            """)
        XCTAssertEqual(actions.log, ["activate", "close"])
        XCTAssertEqual(profile.window.tabs, [existing])
        XCTAssertNil(newTab.window)

        // Without private access an extension cannot ask for a private window, and the shell is never asked.
        let incognito = try await harness.evaluateInExtension(profile.host, installed.id, """
            try { await chrome.windows.create({ incognito: true }); return "created"; } catch (error) { return "refused"; }
            """) as? String
        XCTAssertEqual(incognito, "refused")
        XCTAssertTrue(profile.shell.openWindowRequests.allSatisfy { !$0.isPrivate })
    }

    func testConcurrentEnableLoadsOnceAndDisableWins() async throws {
        let profile = try harness.makeProfile()
        let installed = try await profile.host.install(from: EngineHarness.fixture("marker"))
        let host = profile.host
        async let first: Void = host.enable(installed.id)
        async let second: Void = host.enable(installed.id)
        _ = try await (first, second)
        XCTAssertEqual(contexts(host, installed.id).count, 1)
        XCTAssertNil(profile.host.installedExtension(installed.id)?.loadError)

        try profile.host.disable(installed.id)
        let racing = Task { try await host.enable(installed.id) }
        // Let the load start reading the package, then disable while it is in flight.
        try await Task.sleep(for: .milliseconds(1))
        try profile.host.disable(installed.id)
        do {
            try await racing.value
            // The load may finish before the second disable runs; then the disable unloaded it.
        } catch {
            XCTAssertEqual(error as? ExtensionHostError, .superseded(installed.id))
        }
        XCTAssertEqual(profile.host.installedExtension(installed.id)?.isLoaded, false)
        XCTAssertEqual(profile.host.installedExtension(installed.id)?.isEnabled, false)
        XCTAssertEqual(contexts(host, installed.id), [])
    }

    func testEnableAfterDisableDuringLoadStartsFreshLoad() async throws {
        let profile = try harness.makeProfile()
        let host = profile.host
        let installed = try await host.install(from: EngineHarness.fixture("marker"))
        try await host.setHostAccess("http://127.0.0.1/*", .grant(), for: installed.id)

        // While the first load has read the package: disable, then enable again. The last call wins.
        var secondEnable: Task<Void, Error>?
        host.afterPackageRead = { id in
            guard secondEnable == nil else { return }
            try? host.disable(id)
            secondEnable = Task { try await host.enable(id) }
            await Task.yield()
        }
        let firstEnable = Task { try await host.enable(installed.id) }
        do {
            try await firstEnable.value
            XCTFail("the first enable was superseded by the disable")
        } catch {
            XCTAssertEqual(error as? ExtensionHostError, .superseded(installed.id))
        }
        try await XCTUnwrap(secondEnable).value
        host.afterPackageRead = nil

        let state = host.installedExtension(installed.id)
        XCTAssertEqual(state?.isEnabled, true)
        XCTAssertEqual(state?.isLoaded, true)
        XCTAssertNil(state?.loadError)
        XCTAssertEqual(contexts(host, installed.id).count, 1, "the superseded load must not also load")

        let tab = try harness.openTab(in: profile)
        try await harness.load(tab, "/page.html")
        let markers = try await harness.waitFor("marker") { () -> Set<String>? in
            let markers = try await self.injectedMarkers(tab)
            return markers.isEmpty ? nil : markers
        }
        XCTAssertEqual(markers, [markerKey(installed.id)])
    }

    func testPrivateAccessChangeDuringBackgroundLoadEndsLoaded() async throws {
        let profile = try harness.makeProfile()
        let host = profile.host
        let installed = try await host.install(from: EngineHarness.fixture("messenger"))
        try await host.setPermission("storage", .grant(), for: installed.id)
        try await host.setHostAccess("http://127.0.0.1/*", .grant(), for: installed.id)

        // While the first load is still finishing its background content, a settings change reloads it.
        var reloaded = false
        host.afterBackgroundContent = { id in
            guard !reloaded else { return }
            reloaded = true
            do { try await host.setPrivateBrowsingAccess(true, for: id) } catch { XCTFail("reload failed: \(error)") }
        }
        try await host.enable(installed.id)
        host.afterBackgroundContent = nil
        XCTAssertTrue(reloaded)

        let state = host.installedExtension(installed.id)
        XCTAssertEqual(state?.isEnabled, true)
        XCTAssertEqual(state?.isLoaded, true)
        XCTAssertEqual(state?.allowsPrivateBrowsing, true)
        XCTAssertNil(state?.loadError, "the superseded load must not report an error for the reloaded extension")
        XCTAssertEqual(contexts(host, installed.id).count, 1)

        let tab = try harness.openTab(in: profile)
        let reply = try await messengerReply(tab)
        XCTAssertEqual(reply["from"] as? String, "service-worker")
    }

    func testBrokenServiceWorkerDoesNotBlockRestoreOfTheNextExtension() async throws {
        let storage = harness.root.appending(path: "broken-worker-profile", directoryHint: .isDirectory)
        let profileID = UUID()
        let storeID = UUID()
        var profile = try harness.makeProfile(id: profileID, storeID: storeID, storageDirectory: storage, backgroundStartupTimeout: .seconds(3))
        let broken = try await profile.host.install(from: EngineHarness.fixture("broken-worker"))
        let good = try await installMessenger(in: profile, enable: false)

        // Enabling the broken extension finishes even though WebKit never reports its worker's startup.
        let enable = try await finishes("enable of a broken worker") { [host = profile.host] in try await host.enable(broken.id) }
        try enable.get()
        let state = profile.host.installedExtension(broken.id)
        XCTAssertEqual(state?.isEnabled, true)
        XCTAssertEqual(state?.isLoaded, true)
        XCTAssertEqual(state?.loadError, "The background content did not start within 3 seconds.", "a worker that never started is reported")

        // On relaunch the broken extension comes first and must not hold up the one after it.
        profile.host.unloadAll()
        try recordAsEnabled(good, storage: storage)
        profile = try harness.makeProfile(id: profileID, storeID: storeID, storageDirectory: storage, backgroundStartupTimeout: .seconds(3))
        XCTAssertEqual(profile.host.installedExtensions.map(\.id), [broken.id, good])
        let failures = try await finishes("restore") { [host = profile.host] in await host.restore() }.get()
        XCTAssertTrue(failures.isEmpty)
        XCTAssertEqual(profile.host.installedExtensions.map(\.isLoaded), [true, true])
        XCTAssertNotNil(profile.host.installedExtension(broken.id)?.loadError)
        XCTAssertNil(profile.host.installedExtension(good)?.loadError)

        let tab = try harness.openTab(in: profile)
        let reply = try await messengerReply(tab)
        XCTAssertEqual(reply["from"] as? String, "service-worker")
    }

    func testLateBackgroundResultsUpdateOnlyTheCurrentLoad() async throws {
        let profile = try harness.makeProfile(backgroundStartupTimeout: .milliseconds(200))
        let host = profile.host
        let installed = try await host.install(from: EngineHarness.fixture("observer"))
        // Hold every background start so the test decides when, and whether, the engine answers.
        var held: [@MainActor (Error?) -> Void] = []
        host.startBackgroundContent = { _, completion in held.append(completion) }
        let lateFailure = NSError(domain: "LoonTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "late failure"])

        try await finishes("enable without a background answer") { try await host.enable(installed.id) }.get()
        XCTAssertEqual(host.installedExtension(installed.id)?.isLoaded, true)
        XCTAssertEqual(host.installedExtension(installed.id)?.loadError, "The background content did not start within 0.2 seconds.")
        // The engine answers after the timeout: its result replaces the timeout error.
        held[0](nil)
        XCTAssertNil(host.installedExtension(installed.id)?.loadError)

        // A load that timed out and was then replaced must not report onto the newer load.
        try host.disable(installed.id)
        try await finishes("second enable") { try await host.enable(installed.id) }.get()
        XCTAssertEqual(held.count, 2)
        try host.disable(installed.id)
        host.startBackgroundContent = { _, completion in completion(nil) }
        try await finishes("third enable") { try await host.enable(installed.id) }.get()
        XCTAssertNil(host.installedExtension(installed.id)?.loadError)
        held[1](lateFailure)
        XCTAssertNil(host.installedExtension(installed.id)?.loadError, "the superseded load's answer is dropped")
        XCTAssertEqual(host.installedExtension(installed.id)?.isLoaded, true)

        // A load that is disabled before its answer leaves no error behind either.
        try host.disable(installed.id)
        host.startBackgroundContent = { _, completion in held.append(completion) }
        try await finishes("fourth enable") { try await host.enable(installed.id) }.get()
        try host.disable(installed.id)
        held[2](lateFailure)
        XCTAssertEqual(host.installedExtension(installed.id)?.loadError, "The background content did not start within 0.2 seconds.", "the disabled load keeps only what it reported while current")
        host.startBackgroundContent = nil
    }

    /// Runs `work` and fails instead of hanging when it does not finish in time.
    private func finishes<T>(_ description: String, within timeout: Duration = .seconds(30), _ work: @escaping @MainActor () async throws -> T) async throws -> Result<T, Error> {
        var result: Result<T, Error>?
        Task { @MainActor in
            do { result = .success(try await work()) } catch { result = .failure(error) }
        }
        return try await harness.waitFor("\(description) to finish", timeout: timeout) { result }
    }
}
