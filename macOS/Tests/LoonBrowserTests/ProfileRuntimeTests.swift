// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// A profile's runtime (its data store, extension host and folder): created once on first use, released
/// and removed when the profile is deleted, and never created for a profile that is gone or going.
@MainActor
final class ProfileRuntimeTests: ShellTestCase {
    /// A second profile with one space, the window's profile staying the first.
    private func makeProfile(_ name: String) throws -> (ProfileID, SpaceID) {
        let id = ProfileID(), space = SpaceID()
        try browser.tryPerform([.createProfile(id: id, name: name, firstSpaceID: space)])
        profileIDs.insert(id.rawValue)
        return (id, space)
    }

    private func delete(_ id: ProfileID) {
        browser.confirmationHandler = { $0.kind == .deleteProfile }
        window.deleteProfile(id)
    }

    final class Attempts {
        var count = 0
        var withContext = 0
    }

    /// Counts the removal attempts for `id`, and those made while a runtime for it exists. With `removes`
    /// false an attempt succeeds without touching WebKit, which may hold a just-closed page's store for minutes.
    private func countAttempts(of id: ProfileID, removes: Bool = true) -> Attempts {
        let attempts = Attempts()
        browser.removeProfileDataOverride = { [unowned browser = browser!] removed in
            if removed == id {
                attempts.count += 1
                if browser.existingContext(for: id) != nil { attempts.withContext += 1 }
            }
            if removes || removed != id { try await browser.removeStoredData(ofDeletedProfile: removed) }
        }
        return attempts
    }

    // MARK: What happens today

    func testFirstUseCreatesTheRuntimeOnce() throws {
        let (id, _) = try makeProfile("Used")
        XCTAssertNil(browser.existingContext(for: id), "nothing exists before first use")
        let first = browser.context(for: id)
        let second = browser.context(for: id)
        XCTAssertTrue(first === second, "the runtime is created once")
        XCTAssertTrue(browser.existingContext(for: id) === first)
    }

    func testDeletingAProfileUnloadsItsPagesAndStartsOneRemoval() async throws {
        let (id, space) = try makeProfile("Doomed")
        let home = window.spaceID
        window.show(space: space)
        let tab = try await openTab("/page/doomed", title: "Page doomed")
        XCTAssertTrue(tab.context.profile.id == id)
        window.show(space: home)
        XCTAssertNotNil(browser.liveTabs[tab.nodeID], "the page stays loaded in its space")
        let attempts = countAttempts(of: id, removes: false)
        delete(id)
        XCTAssertFalse(browser.liveTabs.values.contains { $0.context.profile.id == id }, "its pages are unloaded")
        XCTAssertNil(browser.existingContext(for: id), "its runtime is released")
        XCTAssertEqual(browser.profileRemovals.count, 1, "one removal starts")
        await browser.waitForProfileRemovals()
        XCTAssertEqual(attempts.count, 1, "with a runtime: \(attempts.withContext); \(browser.profileRemovalFailures[id] ?? "")")
        XCTAssertEqual(browser.store.pendingProfileRemovals, [])
    }

    func testAFailedAttemptIsTriedAgain() async throws {
        let (id, _) = try makeProfile("Stubborn")
        _ = browser.context(for: id)
        browser.profileRemovalDelays = [.milliseconds(20), .milliseconds(20)]
        final class Tries { var count = 0 }
        let tries = Tries()
        browser.removeProfileDataOverride = { [unowned browser = browser!] removed in
            tries.count += 1
            if tries.count == 1 { throw CocoaError(.fileWriteNoPermission) }
            try await browser.removeStoredData(ofDeletedProfile: removed)
        }
        delete(id)
        await browser.waitForProfileRemovals()
        XCTAssertEqual(tries.count, 2, "the failed attempt is tried again")
        XCTAssertEqual(browser.store.pendingProfileRemovals, [])
        XCTAssertNil(browser.profileRemovalFailures[id])
    }

    func testQuittingCancelsTheRemovalAndTheNextLaunchFinishesIt() async throws {
        let (id, _) = try makeProfile("Interrupted")
        _ = browser.context(for: id)
        browser.profileRemovalDelays = [.seconds(30)]
        let attempts = countAttempts(of: id)
        delete(id)
        try relaunch()
        XCTAssertEqual(attempts.count, 0, "quitting cancelled the removal before its attempt")
        XCTAssertEqual(browser.store.pendingProfileRemovals, [id], "the record stays for the next launch")
        await browser.waitForProfileRemovals()
        XCTAssertEqual(browser.store.pendingProfileRemovals, [])
    }

    // MARK: Suspected

    /// A runtime requested while the profile's removal is pending is refused.
    func testARuntimeRequestedWhileTheRemovalIsPendingIsRefused() async throws {
        let (id, _) = try makeProfile("Pending")
        _ = browser.context(for: id)
        browser.profileRemovalDelays = [.milliseconds(300)]
        let attempts = countAttempts(of: id)
        delete(id)
        _ = browser.context(for: id)
        XCTAssertNil(browser.existingContext(for: id), "no runtime is created for a profile being removed")
        await browser.waitForProfileRemovals()
        XCTAssertEqual(attempts.withContext, 0, "no removal attempt runs while a runtime holds the store")
        XCTAssertFalse(FileManager.default.fileExists(atPath: browser.profileDirectory(id).path(percentEncoded: false)),
                       "the removed profile's folder is gone")
    }

    // MARK: D06 A deleted profile's settings window

    /// An extension's options window uses its profile's data, so it closes with the profile, before that data is removed.
    func testDeletingAProfileClosesItsExtensionsOptionsWindows() async throws {
        let deleted = try XCTUnwrap(window.createProfile())
        profileIDs.insert(deleted.rawValue)
        let settings = ExtensionsSettingsController.show(for: browser, profile: deleted)
        await settings.installPackage(at: fixture("options"))
        await settings.approveReview()
        settings.optionsButton.performClick(nil)
        XCTAssertEqual(ExtensionOptionsWindowController.shown(in: browser).map(\.profileID), [deleted])

        browser.confirmationHandler = { $0.kind == .deleteProfile }
        window.deleteProfile(deleted)
        XCTAssertNil(browser.state.profiles[deleted])
        XCTAssertTrue(ExtensionOptionsWindowController.shown(in: browser).isEmpty)
        await browser.waitForProfileRemovals()
        XCTAssertEqual(browser.store.pendingProfileRemovals, [], "the deleted profile's data is gone")
        try await settle(settings)
    }

    func test_D06_extensionsSettingsOfADeletedProfileDoNotResurrectItsRuntime() async throws {
        let deleted = ProfileID(), space = SpaceID()
        try browser.tryPerform([.createProfile(id: deleted, name: "Doomed", firstSpaceID: space)])
        profileIDs.insert(deleted.rawValue)
        let settings = ExtensionsSettingsController.show(for: browser, profile: deleted)
        XCTAssertEqual(settings.profileID, deleted)
        let installed = await settings.installPackage(at: fixture("messenger"))
        let id = try XCTUnwrap(installed)
        await settings.keepReviewOff()
        settings.open(id)
        XCTAssertFalse(settings.enableSwitch.isHiddenOrHasHiddenAncestor, "the settings show the extension with its switch")

        browser.confirmationHandler = { $0.kind == .deleteProfile }
        window.deleteProfile(deleted)
        XCTAssertNil(browser.state.profiles[deleted])
        await browser.waitForProfileRemovals()
        XCTAssertEqual(browser.store.pendingProfileRemovals, [], "the deleted profile's data is gone")
        XCTAssertNil(browser.existingContext(for: deleted), "the deleted profile's runtime is released")
        XCTAssertFalse(exists(browser.profileDirectory(deleted)), "the deleted profile's folder is removed")

        // The settings window is still open; the person turns the extension on (the switch's action, awaited).
        settings.enableSwitch.state = .on
        await settings.setEnabled(settings.enableSwitch.state == .on, for: id)
        await settings.refreshTask?.value
        XCTAssertNil(browser.existingContext(for: deleted), "D06: no context comes back for the deleted profile")
        XCTAssertFalse(exists(browser.profileDirectory(deleted)), "D06: the deleted profile's folder is not recreated")
        try await settle(settings)
    }

    // MARK: Helpers

    /// Closes an Extensions settings window and lets its last refresh finish (see KnownDefectTests).
    private func settle(_ settings: ExtensionsSettingsController) async throws {
        SettingsWindowController.forget(browser)
        try await Task.sleep(for: .milliseconds(300))
        await settings.refreshTask?.value
    }

    private func fixture(_ name: String) -> URL {
        ExtensionIntegrationTests.fixtures.appending(path: name, directoryHint: .isDirectory)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }
}
