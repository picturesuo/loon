// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import LoonExtensions
import WebKit
import XCTest

/// Opt-in smoke test for an extension the developer supplies locally.
///
/// Set `LOON_EXTENSION_SMOKE_PATH` to an unpacked extension folder or `.zip`. The test installs it
/// through the normal import checks, grants exactly what it requests and the engine recognizes,
/// loads a local page, and writes the capability report to `LOON_EXTENSIONS_RECEIPTS_DIR` if set.
/// It proves only that this package installs and loads without engine errors, not that its
/// features work. Nothing is downloaded and no package is committed to the repository.
@MainActor
final class UserSuppliedExtensionSmokeTests: XCTestCase {
    func testUserSuppliedExtensionInstallsAndLoads() async throws {
        guard let path = ProcessInfo.processInfo.environment["LOON_EXTENSION_SMOKE_PATH"], !path.isEmpty else {
            throw XCTSkip("Set LOON_EXTENSION_SMOKE_PATH to run this smoke test.")
        }
        let harness = try await EngineHarness()
        let profile = try harness.makeProfile()
        let host = profile.host
        do {
            let installed = try await host.install(from: URL(filePath: path))
            let before = try await host.capabilityReport(for: installed.id)
            for permission in before.permissions where permission.support == .recognized && permission.requirement == .required {
                try await host.setPermission(permission.name, .grant(), for: installed.id)
            }
            for access in before.hostAccess where access.support == .recognized && access.requirement == .required {
                try await host.setHostAccess(access.pattern, .grant(), for: installed.id)
            }
            try await host.enable(installed.id)
            let tab = try harness.openTab(in: profile)
            try await harness.load(tab, "/page.html")
            try await Task.sleep(for: .seconds(3))
            let report = try await host.capabilityReport(for: installed.id)
            await harness.snapshot(tab.webView!, name: "smoke-page")
            harness.receipt("smoke", [
                "name": report.displayName,
                "version": report.version,
                "manifestVersion": report.manifestVersion,
                "loaded": host.installedExtension(installed.id)?.isLoaded ?? false,
                "loadError": host.installedExtension(installed.id)?.loadError ?? NSNull(),
                "granted": report.permissions.filter { $0.status == .granted }.map(\.name) + report.hostAccess.filter { $0.status == .granted }.map(\.pattern),
                "unsupported": report.unsupportedRequests,
                "engineWarnings": report.engineWarnings,
                "runtimeErrors": report.runtimeErrors,
                "contentRules": "\(report.contentRules)",
            ])
            XCTAssertEqual(host.installedExtension(installed.id)?.isLoaded, true)
            XCTAssertNil(host.installedExtension(installed.id)?.loadError)
            XCTAssertEqual(report.runtimeErrors, [])
        } catch {
            await harness.tearDown()
            throw error
        }
        await harness.tearDown()
    }
}
