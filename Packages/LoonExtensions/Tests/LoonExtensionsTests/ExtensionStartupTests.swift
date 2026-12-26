// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
@testable import LoonExtensions
import WebKit
import XCTest

/// Restore must register every extension without waiting for another extension's background to start.
@MainActor
final class ExtensionStartupTests: XCTestCase {
    private var harness: EngineHarness!

    override func setUp() async throws {
        harness = try await EngineHarness()
    }

    override func tearDown() async throws {
        await harness?.tearDown()
        harness = nil
    }

    /// Unloads the profile's extensions and waits, observably, until WebKit holds no service worker
    /// registration for the profile's store: the harness removes the store afterwards, and removal
    /// is refused while worker processes still use it.
    private func retire(_ profile: EngineHarness.Profile) async {
        profile.host.unloadAll()
        let store = profile.host.configuration.websiteDataStore
        let types: Set<String> = [WKWebsiteDataTypeServiceWorkerRegistrations]
        let clock = SuspendingClock()
        let deadline = clock.now + .seconds(10)
        while clock.now < deadline {
            let records = await store.dataRecords(ofTypes: types)
            if records.isEmpty { break }
            await store.removeData(ofTypes: types, for: records)
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func markerKey(_ id: ExtensionID) -> String {
        "marker_" + id.rawValue.filter { $0.isLetter || $0.isNumber }
    }

    /// Installs `workers` copies of `workerFixture`, then one marker content-script extension last, and
    /// returns a fresh host over the same storage with all of them recorded as enabled but not loaded.
    private func relaunchedProfile(
        workers: Int,
        workerFixture: String,
        startupTimeout: Duration,
        registrationConcurrency: Int = 4,
        grantAll: Bool = false
    ) async throws -> (profile: EngineHarness.Profile, workers: [ExtensionID], marker: ExtensionID) {
        try await relaunchedProfile(fixtures: Array(repeating: workerFixture, count: workers), startupTimeout: startupTimeout, registrationConcurrency: registrationConcurrency, grantAll: grantAll)
    }

    private func relaunchedProfile(
        fixtures: [String],
        startupTimeout: Duration,
        registrationConcurrency: Int = 4,
        grantAll: Bool = false
    ) async throws -> (profile: EngineHarness.Profile, workers: [ExtensionID], marker: ExtensionID) {
        let storage = harness.root.appending(path: "startup-\(UUID().uuidString)", directoryHint: .isDirectory)
        let profileID = UUID()
        let storeID = UUID()
        var profile = try harness.makeProfile(id: profileID, storeID: storeID, storageDirectory: storage, backgroundStartupTimeout: startupTimeout, registrationConcurrency: registrationConcurrency)
        var workerIDs: [ExtensionID] = []
        // Enabling here only records the extensions as enabled; the relaunch below is what is measured.
        profile.host.startBackgroundContent = { _, completion in completion(nil) }
        for fixture in fixtures {
            let installed = try await profile.host.install(from: EngineHarness.fixture(fixture))
            if grantAll { try await profile.host.setHostAccess("http://127.0.0.1/*", .grant(), for: installed.id) }
            try await profile.host.enable(installed.id)
            workerIDs.append(installed.id)
        }
        let marker = try await profile.host.install(from: EngineHarness.fixture("marker"))
        try await profile.host.setHostAccess("http://127.0.0.1/*", .grant(), for: marker.id)
        try await profile.host.enable(marker.id)
        profile.host.startBackgroundContent = nil
        profile.host.unloadAll()
        profile = try harness.makeProfile(id: profileID, storeID: storeID, storageDirectory: storage, backgroundStartupTimeout: startupTimeout, registrationConcurrency: registrationConcurrency)
        XCTAssertEqual(profile.host.installedExtensions.map(\.id), workerIDs + [marker.id])
        XCTAssertTrue(profile.host.installedExtensions.allSatisfy { $0.isEnabled && !$0.isLoaded })
        return (profile, workerIDs, marker.id)
    }

    /// Real WebKit: workers whose service worker throws never report back, so each costs a full
    /// startup timeout. The marker extension installed after them must still be registered, and inject
    /// into a page opened right then, while every one of those waits is still running.
    func testContentScriptIsReadyWhileFailingWorkersStillWait() async throws {
        for count in [0, 1, 3, 5] {
            let (profile, workers, marker) = try await relaunchedProfile(workers: count, workerFixture: "broken-worker", startupTimeout: .seconds(8))
            let host = profile.host
            let clock = ContinuousClock()
            let start = clock.now
            var restoreResult: [ExtensionID: Error]?
            Task { @MainActor in restoreResult = await host.restore() }

            try await harness.waitFor("marker registered with \(count) failing workers") { host.installedExtension(marker)?.isLoaded == true ? true : nil }
            let registered = clock.now - start
            if count > 0 { XCTAssertNil(restoreResult, "restore is still waiting on the workers when the marker is registered") }
            XCTAssertTrue(workers.allSatisfy { host.installedExtension($0)?.loadError == nil }, "no worker has timed out yet, so none of their waits is what the marker waited for")

            let tab = try harness.openTab(in: profile)
            try await harness.load(tab, "/page.html")
            let injected = try await harness.waitFor("marker on a page opened during restore") { () -> Bool? in
                try await self.harness.dataset(tab)[self.markerKey(marker)] == "1" ? true : nil
            }
            XCTAssertTrue(injected)
            let ready = clock.now - start
            if count > 0 { XCTAssertNil(restoreResult, "the document_start script ran before restore finished") }
            harness.receipt("startup-failing-\(count)", ["workers": count, "registeredSeconds": registered.seconds, "contentScriptSeconds": ready.seconds])

            try await harness.waitFor("restore with \(count) failing workers", timeout: .seconds(60)) { restoreResult }
            XCTAssertTrue(restoreResult?.isEmpty == true)
            XCTAssertTrue(workers.allSatisfy { host.installedExtension($0)?.isLoaded == true && host.installedExtension($0)?.loadError != nil })
            XCTAssertNil(host.installedExtension(marker)?.loadError)
            await retire(profile)
        }
    }

    /// Same causal claim with backgrounds that never answer through the seam, so it does not depend on
    /// how WebKit reports a failing worker. The fixtures need a background to be waited for.
    func testRegistrationDoesNotWaitForAnyNumberOfSilentBackgrounds() async throws {
        for count in [1, 3, 5] {
            let (profile, workers, marker) = try await relaunchedProfile(workers: count, workerFixture: "observer", startupTimeout: .seconds(8))
            let host = profile.host
            var started: [@MainActor (Error?) -> Void] = []
            host.startBackgroundContent = { _, completion in started.append(completion) }
            var restoreResult: [ExtensionID: Error]?
            Task { @MainActor in restoreResult = await host.restore() }

            try await harness.waitFor("everything registered") { host.installedExtensions.allSatisfy(\.isLoaded) ? true : nil }
            try await harness.waitFor("every background started") { started.count == count ? true : nil }
            XCTAssertNil(restoreResult)
            let tab = try harness.openTab(in: profile)
            try await harness.load(tab, "/page.html")
            try await harness.waitFor("marker injected") { try await self.harness.dataset(tab)[self.markerKey(marker)] == "1" ? true : nil }
            XCTAssertNil(restoreResult)

            // Each wait ends on its own answer; the marker never had one.
            for (index, completion) in started.enumerated() {
                completion(index.isMultiple(of: 2) ? nil : NSError(domain: "LoonTest", code: index, userInfo: [NSLocalizedDescriptionKey: "failure \(index)"]))
            }
            try await harness.waitFor("restore after answers") { restoreResult }
            XCTAssertTrue(restoreResult?.isEmpty == true)
            for (index, id) in workers.enumerated() {
                let expected: String? = index.isMultiple(of: 2) ? nil : "failure \(index)"
                XCTAssertEqual(host.installedExtension(id)?.loadError, expected, "an answer lands on its own extension")
            }
            host.startBackgroundContent = nil
            await retire(profile)
        }
    }

    /// Reads are bounded by the limit, registrations run in install order however the reads finish,
    /// and a load's ticket is finished before its background readiness wait begins.
    func testReadsAreBoundedAndRegistrationFollowsInstallOrder() async throws {
        let (profile, workers, marker) = try await relaunchedProfile(workers: 4, workerFixture: "observer", startupTimeout: .seconds(8), registrationConcurrency: 2)
        let host = profile.host
        let all = workers + [marker]
        var inRead = 0
        var maxInRead = 0
        var readStarted: [ExtensionID] = []
        var registered: [ExtensionID] = []
        var gates: [CheckedContinuation<Void, Never>] = []
        let gate = Gate()
        host.afterPackageRead = { id in
            inRead += 1
            maxInRead = max(maxInRead, inRead)
            readStarted.append(id)
            if gate.closed { await withCheckedContinuation { gates.append($0) } }
            inRead -= 1
        }
        host.afterRegistration = { registered.append($0) }
        var silent: [@MainActor (Error?) -> Void] = []
        host.startBackgroundContent = { _, completion in silent.append(completion) }
        var restoreResult: [ExtensionID: Error]?
        Task { @MainActor in restoreResult = await host.restore() }

        try await harness.waitFor("two reads finished and held") { gates.count == 2 ? true : nil }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(gates.count, 2, "a third load waits for a read slot")
        // The later read finishes first; it must not register ahead of the earlier one.
        gates.removeLast().resume()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(registered.isEmpty, "a later extension does not register before an earlier one")
        gate.closed = false
        gates.removeFirst().resume()
        try await harness.waitFor("all registered while backgrounds are silent") { host.installedExtensions.allSatisfy(\.isLoaded) ? true : nil }
        XCTAssertEqual(maxInRead, 2)
        XCTAssertEqual(registered, all, "registrations run in install order")
        XCTAssertEqual(Array(readStarted.prefix(2)), Array(all.prefix(2)))
        XCTAssertNil(restoreResult, "restore still waits for the silent backgrounds, which hold no ticket")
        silent.forEach { $0(nil) }
        try await harness.waitFor("restore") { restoreResult }
        host.afterPackageRead = nil
        host.afterRegistration = nil
        host.startBackgroundContent = nil
    }

    private func injectionOrder(_ tab: ExtensionTab) async throws -> [String] {
        let json = try await tab.webView!.evaluateJavaScript("JSON.stringify(Object.keys(document.documentElement.dataset))") as? String ?? "[]"
        return try JSONDecoder().decode([String].self, from: Data(json.utf8)).filter { $0.hasPrefix("marker_") }
    }

    /// Registration order is the contract; the order of different extensions' content scripts on a page
    /// is not. Restore registers in install order however the reads finish. Separately, the same load
    /// order is repeated on fresh pages and the engine's injection order is recorded: if it varies,
    /// no extension can depend on it, so there is no further ordering for Loon to preserve.
    func testRestoreRegistersInInstallOrderAndEngineInjectionOrderIsRecorded() async throws {
        var observed: [[Int]] = []
        for _ in 0..<6 {
            let (profile, workers, marker) = try await relaunchedProfile(workers: 2, workerFixture: "marker", startupTimeout: .seconds(8), grantAll: true)
            let host = profile.host
            let installOrder = workers + [marker]
            // Reads finish in reverse install order.
            var gates: [CheckedContinuation<Void, Never>] = []
            host.afterPackageRead = { _ in await withCheckedContinuation { gates.append($0) } }
            var registered: [ExtensionID] = []
            host.afterRegistration = { registered.append($0) }
            var restoreResult: [ExtensionID: Error]?
            Task { @MainActor in restoreResult = await host.restore() }
            try await harness.waitFor("all reads held") { gates.count == 3 ? true : nil }
            host.afterPackageRead = nil
            while !gates.isEmpty { gates.removeLast().resume() }
            try await harness.waitFor("restore") { restoreResult }
            XCTAssertEqual(registered, installOrder, "registration follows install order, not read completion order")

            let tab = try harness.openTab(in: profile)
            try await harness.load(tab, "/page.html")
            try await harness.waitFor("three markers") { try await self.injectionOrder(tab).count == 3 ? true : nil }
            let keys = installOrder.map(markerKey)
            observed.append(try await injectionOrder(tab).map { keys.firstIndex(of: $0)! })
            host.afterRegistration = nil
            await retire(profile)
        }
        harness.receipt("startup-injection-order", ["injectionOrderAsInstallIndexes": observed])
    }

    /// Slow (not failing) backgrounds: each does about a second and a half of busy work to finish starting.
    /// Same causal claim as the failing case, and the timings are recorded apart from it.
    func testContentScriptIsReadyWhileSlowWorkersStillStart() async throws {
        for count in [1, 3, 5] {
            let (profile, workers, marker) = try await relaunchedProfile(workers: count, workerFixture: "slow-worker", startupTimeout: .seconds(30))
            let host = profile.host
            let clock = ContinuousClock()
            let start = clock.now
            var finishedAt: ContinuousClock.Instant?
            var restoreResult: [ExtensionID: Error]?
            Task { @MainActor in
                restoreResult = await host.restore()
                finishedAt = clock.now
            }
            try await harness.waitFor("marker registered with \(count) slow workers") { host.installedExtension(marker)?.isLoaded == true ? true : nil }
            let registered = clock.now - start
            XCTAssertNil(restoreResult)
            let tab = try harness.openTab(in: profile)
            try await harness.load(tab, "/page.html")
            try await harness.waitFor("marker injected") { try await self.harness.dataset(tab)[self.markerKey(marker)] == "1" ? true : nil }
            let injected = clock.now - start
            // The slow workers' window is short, so whether restore was still running is recorded, not asserted.
            let restoreStillRunning = restoreResult == nil
            try await harness.waitFor("restore with \(count) slow workers", timeout: .seconds(60)) { restoreResult }
            let restoreSeconds = try XCTUnwrap(finishedAt).duration(to: start).seconds * -1
            XCTAssertTrue(restoreResult?.isEmpty == true)
            // WebKit does not always report a busy worker back (seen with five at once), so a worker's own outcome is recorded, not asserted.
            let workerErrors = workers.map { host.installedExtension($0)?.loadError ?? "" }
            XCTAssertTrue(workers.allSatisfy { host.installedExtension($0)?.isLoaded == true })
            harness.receipt("startup-slow-\(count)", ["workers": count, "registeredSeconds": registered.seconds, "contentScriptSeconds": injected.seconds, "restoreSeconds": restoreSeconds, "workerLoadErrors": workerErrors, "restoreStillRunningWhenInjected": restoreStillRunning])
            await retire(profile)
        }
    }

    /// Control for the timings: ten healthy content-script extensions with no background, relaunched the
    /// same way. It shows what registering that many extensions costs on this host without any slow or
    /// failing worker, so the numbers above can be read against it.
    func testControlTenHealthyExtensionsRegisterQuickly() async throws {
        let (profile, workers, marker) = try await relaunchedProfile(workers: 9, workerFixture: "marker", startupTimeout: .seconds(8), grantAll: true)
        let host = profile.host
        let clock = ContinuousClock()
        let start = clock.now
        var restoreResult: [ExtensionID: Error]?
        Task { @MainActor in restoreResult = await host.restore() }
        try await harness.waitFor("restore") { restoreResult }
        let registered = clock.now - start
        XCTAssertTrue(restoreResult?.isEmpty == true)
        XCTAssertEqual(host.installedExtensions.filter(\.isLoaded).count, workers.count + 1)
        let tab = try harness.openTab(in: profile)
        try await harness.load(tab, "/page.html")
        try await harness.waitFor("marker injected") { try await self.harness.dataset(tab)[self.markerKey(marker)] == "1" ? true : nil }
        harness.receipt("startup-control-10-healthy", ["registeredSeconds": registered.seconds, "contentScriptSeconds": (clock.now - start).seconds])
        await retire(profile)
    }

    /// Five failing and five slow workers together, installed ahead of the content-script extension.
    func testContentScriptIsReadyBehindFiveFailingAndFiveSlowWorkers() async throws {
        let fixtures = Array(repeating: "broken-worker", count: 5) + Array(repeating: "slow-worker", count: 5)
        let (profile, workers, marker) = try await relaunchedProfile(fixtures: fixtures, startupTimeout: .seconds(8))
        let host = profile.host
        let clock = ContinuousClock()
        let start = clock.now
        var restoreResult: [ExtensionID: Error]?
        Task { @MainActor in restoreResult = await host.restore() }
        try await harness.waitFor("marker registered") { host.installedExtension(marker)?.isLoaded == true ? true : nil }
        let registered = clock.now - start
        let tab = try harness.openTab(in: profile)
        try await harness.load(tab, "/page.html")
        try await harness.waitFor("marker injected") { try await self.harness.dataset(tab)[self.markerKey(marker)] == "1" ? true : nil }
        let injected = clock.now - start
        XCTAssertNil(restoreResult, "restore still waits on the workers when the content script has run")
        harness.receipt("startup-5failing-5slow", ["registeredSeconds": registered.seconds, "contentScriptSeconds": injected.seconds])
        try await harness.waitFor("restore", timeout: .seconds(60)) { restoreResult }
        XCTAssertTrue(restoreResult?.isEmpty == true)
        XCTAssertEqual(workers.count, 10)
        await retire(profile)
    }

    /// A load that already failed is not joinable while restore is still awaiting an earlier extension:
    /// a fresh `enable` starts a new load instead of rethrowing the stale error.
    func testFinishedFailedLoadIsNotJoinedWhileRestoreWaits() async throws {
        let (profile, workers, marker) = try await relaunchedProfile(workers: 1, workerFixture: "observer", startupTimeout: .seconds(8))
        let host = profile.host
        let package = profile.storageDirectory.appending(path: "packages/\(marker.rawValue)", directoryHint: .isDirectory)
        let saved = profile.storageDirectory.appending(path: "saved-\(marker.rawValue)", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: package, to: saved)
        var silent: [@MainActor (Error?) -> Void] = []
        host.startBackgroundContent = { _, completion in silent.append(completion) }
        var restoreResult: [ExtensionID: Error]?
        Task { @MainActor in restoreResult = await host.restore() }
        // The worker's background wait keeps restore running while the marker's load fails at its read.
        try await harness.waitFor("marker load failed") { host.installedExtension(marker)?.loadError != nil ? true : nil }
        XCTAssertNil(restoreResult)
        try FileManager.default.moveItem(at: saved, to: package)
        try await finishes("fresh enable") { try await host.enable(marker) }.get()
        XCTAssertEqual(host.installedExtension(marker)?.isLoaded, true)
        silent.forEach { $0(nil) }
        try await harness.waitFor("restore") { restoreResult }
        XCTAssertNotNil(restoreResult?[marker])
        XCTAssertNil(restoreResult?[workers[0]])
        host.startBackgroundContent = nil
    }

    private func finishes<T>(_ description: String, _ work: @escaping @MainActor () async throws -> T) async throws -> Result<T, Error> {
        var result: Result<T, Error>?
        Task { @MainActor in
            do { result = .success(try await work()) } catch { result = .failure(error) }
        }
        return try await harness.waitFor("\(description) to finish") { result }
    }

    /// A disable or unload during restore wins over an in-flight or queued load, and answers that
    /// arrive afterwards change nothing.
    func testDisableAndUnloadDuringRestoreWinOverLateResults() async throws {
        let (profile, workers, marker) = try await relaunchedProfile(workers: 3, workerFixture: "observer", startupTimeout: .seconds(8), registrationConcurrency: 1)
        let host = profile.host
        var gates: [CheckedContinuation<Void, Never>] = []
        let gate = Gate()
        host.afterPackageRead = { _ in if gate.closed { await withCheckedContinuation { gates.append($0) } } }
        var silent: [(ExtensionID?, @MainActor (Error?) -> Void)] = []
        host.startBackgroundContent = { context, completion in silent.append((ExtensionID(rawValue: context.uniqueIdentifier), completion)) }
        var restoreResult: [ExtensionID: Error]?
        Task { @MainActor in restoreResult = await host.restore() }

        try await harness.waitFor("first read in flight") { gates.count == 1 ? true : nil }
        // workers[0] is mid-read, workers[1] is queued behind its slot, workers[2] and the marker too.
        try host.disable(workers[0])
        try host.disable(workers[1])
        gate.closed = false
        gates.removeFirst().resume()
        try await harness.waitFor("survivors registered") {
            host.installedExtension(workers[2])?.isLoaded == true && host.installedExtension(marker)?.isLoaded == true ? true : nil
        }
        XCTAssertNil(restoreResult, "restore still waits for the surviving worker's background")
        silent.forEach { $0.1(nil) }
        try await harness.waitFor("restore") { restoreResult }
        XCTAssertEqual(host.installedExtension(workers[0])?.isLoaded, false)
        XCTAssertEqual(host.installedExtension(workers[1])?.isLoaded, false)
        XCTAssertEqual(host.installedExtension(workers[0])?.isEnabled, false)
        XCTAssertEqual(host.installedExtension(workers[1])?.isEnabled, false)
        XCTAssertNotNil(restoreResult?[workers[0]], "the superseded load is reported, not swallowed")
        XCTAssertNotNil(restoreResult?[workers[1]])
        XCTAssertEqual(host.installedExtension(workers[2])?.isLoaded, true)
        XCTAssertEqual(host.installedExtension(marker)?.isLoaded, true)
        XCTAssertEqual(silent.count, 1, "a superseded load never started its background")

        // unloadAll while a background is still starting, then its late failure: nothing is resurrected or annotated.
        host.unloadAll()
        silent.removeAll()
        var second: [ExtensionID: Error]?
        Task { @MainActor in second = await host.restore() }
        try await harness.waitFor("background started again") { silent.count == 1 ? true : nil }
        host.unloadAll()
        silent[0].1(NSError(domain: "LoonTest", code: 9, userInfo: [NSLocalizedDescriptionKey: "late"]))
        try await harness.waitFor("second restore") { second }
        XCTAssertTrue(host.installedExtensions.allSatisfy { !$0.isLoaded })
        XCTAssertTrue(host.installedExtensions.allSatisfy { $0.loadError == nil }, "a late answer for an unloaded load is dropped")
        host.afterPackageRead = nil
        host.startBackgroundContent = nil
    }
}

@MainActor private final class Gate { var closed = true }

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
