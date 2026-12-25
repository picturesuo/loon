// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import WebKit
import XCTest
@testable import LoonBrowser

/// An extension's toolbar button and its popup: when the button shows, and what closes the popup.
@MainActor
final class ExtensionActionTests: ShellTestCase {

    // MARK: What a click, a dismiss and a second popup do

    /// Installs the messenger fixture through Extensions settings and opens a page it badges.
    private func installMessenger() async throws -> (ExtensionID, ExtensionsSettingsController) {
        let settings = ExtensionsSettingsController.show(for: browser, profile: window.profileID)
        let installed = await settings.installPackage(at: fixture("messenger"))
        let id = try XCTUnwrap(installed)
        for name in ["storage", "http://127.0.0.1/*"] { try XCTUnwrap(settings.reviewCheckboxes[name]).performClick(nil) }
        await settings.approveReview()
        XCTAssertNil(settings.lastError)
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/ext").absoluteString)
        try await waitForLoad(tab, title: "Page ext")
        try await wait("badge") { self.window.content.extensionActions.button(for: id)?.badgeText == "1" }
        return (id, settings)
    }

    func testAClickPresentsThePopupAndDismissClosesIt() async throws {
        let (id, settings) = try await installMessenger()
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[window.profileID])
        try XCTUnwrap(window.content.extensionActions.button(for: id)).performClick(nil)
        try await wait("popup") { coordinator.presentedPopups.count == 1 }
        coordinator.dismissPopup()
        XCTAssertTrue(coordinator.presentedPopups.isEmpty, "dismiss closes the popup")
        try await settle(settings)
    }

    func testASecondExtensionsPopupClosesTheFirst() async throws {
        let (first, settings) = try await installMessenger()
        let installed = await settings.installPackage(at: fixture("messenger"))
        let second = try XCTUnwrap(installed)
        for name in ["storage", "http://127.0.0.1/*"] { try XCTUnwrap(settings.reviewCheckboxes[name]).performClick(nil) }
        await settings.approveReview()
        XCTAssertNotEqual(first, second)
        let tab = try XCTUnwrap(window.selectedTab)
        tab.reload()
        try await wait("both buttons") {
            self.window.content.extensionActions.button(for: first) != nil && self.window.content.extensionActions.button(for: second) != nil
        }
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[window.profileID])
        try XCTUnwrap(window.content.extensionActions.button(for: first)).performClick(nil)
        try await wait("the first popup") { coordinator.presentedPopups.first?.extensionID == first }
        try XCTUnwrap(window.content.extensionActions.button(for: second)).performClick(nil)
        try await wait("the second popup") { coordinator.presentedPopups.first?.extensionID == second }
        XCTAssertEqual(coordinator.presentedPopups.count, 1, "the second popup closed the first")
        coordinator.dismissPopup()
        try await settle(settings)
    }

    /// Deleting a profile closes its open popup, which stayed on screen with no profile behind it.
    func testDeletingTheProfileClosesItsPopup() async throws {
        let profile = ProfileID(), space = SpaceID()
        try browser.tryPerform([.createProfile(id: profile, name: "Doomed", firstSpaceID: space)])
        profileIDs.insert(profile.rawValue)
        window = browser.openWindow(space: space)
        window.newTab()
        let (id, settings) = try await installMessenger()
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[profile])
        try XCTUnwrap(window.content.extensionActions.button(for: id)).performClick(nil)
        try await wait("popup") { coordinator.presentedPopups.count == 1 }
        browser.confirmationHandler = { $0.kind == .deleteProfile }
        window.deleteProfile(profile)
        XCTAssertNil(browser.state.profiles[profile])
        XCTAssertTrue(coordinator.presentedPopups.isEmpty, "the deletion closes the popup")
        await browser.waitForProfileRemovals()
        try await settle(settings)
    }

    func testDisablingRemovesTheButton() async throws {
        let (id, settings) = try await installMessenger()
        await settings.setEnabled(false, for: id)
        try await wait("the button goes") { self.window.content.extensionActions.button(for: id) == nil }
        try await settle(settings)
    }

    // MARK: Following the launch restore

    /// An extension the person disabled after the launch listed it is not loaded again by the step that
    /// follows the restore: that step joins loads, it never starts one.
    func testFollowingTheRestoreDoesNotEnableADisabledExtension() async throws {
        let (id, settings) = try await installMessenger()
        await settings.setEnabled(false, for: id)
        let host = try XCTUnwrap(window.context.profile.extensions)
        XCTAssertEqual(host.installedExtension(id)?.isLoaded, false)
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[window.profileID])
        await coordinator.followRestore(of: [id])
        XCTAssertEqual(host.installedExtension(id)?.isEnabled, false, "the extension stays disabled")
        XCTAssertEqual(host.installedExtension(id)?.isLoaded, false, "and unloaded")
        try await settle(settings)
    }

    /// A deleted profile releases its coordinator and unloads its extensions. The step that follows the
    /// restore, running after that, does not begin a fresh load on the deleted profile's host.
    func testFollowingTheRestoreOfADeletedProfileLoadsNothing() async throws {
        let profile = ProfileID()
        try browser.tryPerform([.createProfile(id: profile, name: "Doomed", firstSpaceID: SpaceID())])
        profileIDs.insert(profile.rawValue)
        let host = try XCTUnwrap(browser.requireContext(for: profile).profile.extensions)
        await browser.extensionRestores[profile]?.value
        let id = try await host.install(from: fixture("messenger")).id
        try await host.enable(id)
        XCTAssertEqual(host.installedExtension(id)?.isLoaded, true)
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[profile])
        browser.confirmationHandler = { $0.kind == .deleteProfile }
        browser.profileRemovalDelays = [.milliseconds(20), .milliseconds(20), .milliseconds(20)]
        window.deleteProfile(profile)
        XCTAssertNil(browser.extensionCoordinators[profile], "the deletion releases the coordinator")
        XCTAssertEqual(host.installedExtension(id)?.isEnabled, true, "the extension is still listed as enabled")
        XCTAssertEqual(host.installedExtension(id)?.isLoaded, false, "and the deletion unloaded it")
        await coordinator.followRestore(of: [id])
        XCTAssertEqual(host.installedExtensions.filter(\.isLoaded).map(\.id), [], "nothing is loaded on the deleted profile's host")
        await browser.waitForProfileRemovals()
    }

    // MARK: Screens

    /// With LOON_TEST_ARTIFACTS set: the window with the extension's toolbar button (light, dark, and a
    /// narrow window) and its popup. The screen gallery has no cell that shows either.
    func testScreensOfTheToolbarAndThePopup() async throws {
        guard artifactsDirectory() != nil else { throw XCTSkip("set LOON_TEST_ARTIFACTS to write the screens") }
        let (id, settings) = try await installMessenger()
        settings.window?.close()
        try await saveScreenshot("extension-toolbar-light", appearance: .aqua)
        try await saveScreenshot("extension-toolbar-dark", appearance: .darkAqua)
        let wide = try XCTUnwrap(window.window).frame
        window.window?.setContentSize(NSSize(width: 760, height: 560))
        window.window?.contentView?.layoutSubtreeIfNeeded()
        try await saveScreenshot("extension-toolbar-narrow", appearance: .aqua)
        window.window?.setFrame(wide, display: false)
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[window.profileID])
        try XCTUnwrap(window.content.extensionActions.button(for: id)).performClick(nil)
        try await wait("popup") { coordinator.presentedPopups.count == 1 }
        let popup = try XCTUnwrap(coordinator.presentedPopups.first).webView
        try await wait("the popup draws") { !(popup.isLoading) && popup.url != nil }
        try await Task.sleep(for: .milliseconds(300))
        for (name, appearance) in [("extension-popup-light", NSAppearance.Name.aqua), ("extension-popup-dark", .darkAqua)] {
            let view = try XCTUnwrap(popup.superview)
            view.appearance = NSAppearance(named: appearance)
            try saveViewScreenshot(name, view: view)
        }
        coordinator.dismissPopup()
        try await settle(settings)
    }

    // MARK: D09 The toolbar after launch

    func test_D09_toolbarButtonShowsOnceItsExtensionLoadsWithoutWaitingForASlowerWorker() async throws {
        let host = try XCTUnwrap(window.context.profile.extensions)
        let messenger = try await host.install(from: fixture("messenger"))
        try await host.setPermission("storage", .grant(), for: messenger.id)
        try await host.setHostAccess("http://127.0.0.1/*", .grant(), for: messenger.id)
        try await host.enable(messenger.id)
        let broken = try await host.install(from: fixture("broken-worker"))
        // Its worker never reports back, so enabling waits out the startup timeout.
        try await host.enable(broken.id)
        XCTAssertEqual(host.installedExtension(broken.id)?.isEnabled, true)
        // The window shows a blank tab, where no content script runs, so nothing but the restore redraws the toolbar.
        XCTAssertTrue(try XCTUnwrap(window.selectedTab).isBlank)

        try relaunch()
        let restored = try XCTUnwrap(window.context.profile.extensions)
        try await wait("the messenger is loaded again", timeout: 20) {
            restored.installedExtension(messenger.id)?.isLoaded == true
        }
        let shown = await eventually(within: 2) { self.window.content.extensionActions.button(for: messenger.id) != nil }
        XCTAssertTrue(shown, "D09: the loaded extension's toolbar button shows within 2 s")
        await browser.extensionRestores[window.profileID]?.value
    }

    // MARK: D14 Another popover's close

    func test_D14_anotherPopoversCloseLeavesThePresentedPopupOpen() async throws {
        let settings = ExtensionsSettingsController.show(for: browser, profile: window.profileID)
        let installed = await settings.installPackage(at: fixture("messenger"))
        let id = try XCTUnwrap(installed)
        for name in ["storage", "http://127.0.0.1/*"] { try XCTUnwrap(settings.reviewCheckboxes[name]).performClick(nil) }
        await settings.approveReview()
        XCTAssertNil(settings.lastError)
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/ext").absoluteString)
        try await waitForLoad(tab, title: "Page ext")
        try await wait("badge") { self.window.content.extensionActions.button(for: id)?.badgeText == "1" }
        let coordinator = try XCTUnwrap(browser.extensionCoordinators[window.profileID])
        try XCTUnwrap(window.content.extensionActions.button(for: id)).performClick(nil)
        try await wait("popup") { coordinator.presentedPopups.count == 1 }

        // A popover that is not the extension's (another window's, or one that closed earlier) reports closing.
        coordinator.popoverDidClose(Notification(name: NSPopover.didCloseNotification, object: NSPopover()))
        XCTAssertEqual(coordinator.presentedPopups.count, 1, "D14: the presented popup stays open")
        coordinator.dismissPopup()
        try await settle(settings)
    }

    // Goal: the extension toolbar rebuilds once per tab switch, and still shows the tab's own badge.
    func testATabSwitchRebuildsTheToolbarOnceAndKeepsEachTabsBadge() async throws {
        let (id, settings) = try await installMessenger()
        let badged = try XCTUnwrap(window.selectedTab)
        let plain = try XCTUnwrap(window.newTab(url: server.url("/page/plain")))
        try await waitForLoad(plain, title: "Page plain")
        for tab in [badged, plain, badged] {
            var rebuilds = 0
            FlowTrace.sink = { event in if event.name == "ExtensionToolbar", event.kind == .end { rebuilds += 1 } }
            window.select(node: tab.nodeID)
            FlowTrace.sink = nil
            XCTAssertEqual(rebuilds, 1, "one rebuild switching to \(tab.title)")
        }
        XCTAssertEqual(window.content.extensionActions.button(for: id)?.badgeText, "1", "the badged page's badge is back")
        try await settle(settings)
    }

    // MARK: Helpers

    /// Polls until `condition` holds or `timeout` (awake time) passes; never fails the test itself.
    private func eventually(within timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        while !condition() {
            if clock.now > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// Closes an Extensions settings window and lets its last refresh finish (see KnownDefectTests).
    private func settle(_ settings: ExtensionsSettingsController) async throws {
        ExtensionsSettingsController.forget(browser)
        try await Task.sleep(for: .milliseconds(300))
        await settings.refreshTask?.value
    }

    private func fixture(_ name: String) -> URL {
        ExtensionIntegrationTests.fixtures.appending(path: name, directoryHint: .isDirectory)
    }
}
