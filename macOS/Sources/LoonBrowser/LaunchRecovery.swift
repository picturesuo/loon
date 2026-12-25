// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// Safe mode, for a session whose restore keeps crashing Loon. Each launch counts itself in a marker file in the
/// library folder before it restores anything, and removes the marker once its window has stayed up for
/// `settleDelay` or Loon quits cleanly. A launch that finds the marker left by `threshold` launches in a row, or
/// that starts with Shift held, holds every restore back: windows show their rows and panes but create no page
/// until one is clicked, and no profile loads its extensions, until Continue Normally. A page a click creates, and
/// Continue Normally, write the marker again (`rearm()`). Nothing saved changes, so the next launch after this one
/// settles restores as usual.
@MainActor
final class LaunchRecovery {
    /// The marker's file in the library folder.
    static let markerName = "LaunchMarker.json"
    /// Launches in a row that left the marker behind before the next one starts in safe mode.
    static let threshold = 2

    enum Reason: Equatable {
        case unsettledLaunches(Int)
        case shiftHeld
    }

    struct Marker: Codable, Equatable {
        var unsettledLaunches: Int
    }

    let markerURL: URL
    /// Why this launch is in safe mode; nil for a normal launch.
    let reason: Reason?
    /// True from a safe-mode launch until Continue Normally. Every restore at launch asks it first.
    private(set) var holdsRestore: Bool
    let settleDelay: Duration
    private var settleTask: Task<Void, Never>?

    /// Reads what earlier launches left in `directory`, the library folder, and counts this launch there.
    init(directory: URL, shiftHeld: Bool, settleDelay: Duration = .seconds(10)) {
        markerURL = directory.appending(path: Self.markerName)
        self.settleDelay = settleDelay
        let before = Self.unsettledLaunches(at: markerURL)
        reason = before >= Self.threshold ? .unsettledLaunches(before) : shiftHeld ? .shiftHeld : nil
        holdsRestore = reason != nil
        write(Marker(unsettledLaunches: before + 1))
    }

    /// How many launches in a row left the marker at `url`.
    static func unsettledLaunches(at url: URL) -> Int {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return 0 }
        // A marker that cannot be read was still left by a launch that never settled.
        guard let data = try? Data(contentsOf: url), let marker = try? JSONDecoder().decode(Marker.self, from: data) else {
            return 1
        }
        return max(marker.unsettledLaunches, 1)
    }

    /// A marker that cannot be written leaves the launch as it was before safe mode existed: it only loses the
    /// protection.
    private func write(_ marker: Marker) {
        guard let data = try? JSONEncoder().encode(marker) else { return }
        try? data.write(to: markerURL, options: .atomic)
    }

    /// Removes the marker once `settleDelay` passes, unless Loon has crashed or quit before then.
    func scheduleSettle() {
        settleTask?.cancel()
        settleTask = Task { @MainActor [weak self, settleDelay] in
            do { try await Task.sleep(for: settleDelay) } catch { return }
            self?.settle()
        }
    }

    /// The session got through its restore, or quit cleanly: the next launch restores as usual.
    func settle() {
        settleTask?.cancel()
        settleTask = nil
        try? FileManager.default.removeItem(at: markerURL)
    }

    /// Continue Normally: restores are no longer held, and what it restores is armed as `rearm()` says.
    func release() {
        guard holdsRestore else { return }
        holdsRestore = false
        rearm()
    }

    /// A page or extension safe mode held back loads now, and may be what crashed the launches before. The
    /// marker is written again at the threshold, so that a crash in it, even after the safe-mode launch settled,
    /// brings safe mode back at the next launch; it settles as a launch's does.
    func rearm() {
        write(Marker(unsettledLaunches: Self.threshold))
        scheduleSettle()
    }

    /// What the sidebar notice says.
    static func explanation(_ reason: Reason) -> String {
        let cause = switch reason {
        case .unsettledLaunches: "Loon quit unexpectedly twice in a row while reopening."
        case .shiftHeld: "Shift was held as Loon opened."
        }
        return cause + " Tabs load only when clicked, and extensions don’t start. You can close a tab or turn off an extension in Settings > Extensions first."
    }
}

extension BrowserApplication {
    /// Whether restores are held back (safe mode, `LaunchRecovery`): a window's restored pages and each profile's
    /// extensions. Anything else a launch restores asks this too.
    var holdsRestore: Bool { launchRecovery?.holdsRestore == true }

    /// The launch's windows, as `AppDelegate.openLibrary` opens them: those the library recorded, restored staged
    /// (`restoreWindows`), or in safe mode shown with no page and the notice. Returns the front one. The marker
    /// settles `recovery.settleDelay` after the windows open.
    @discardableResult
    func openLaunchWindow(urls: [URL], recovery: LaunchRecovery) -> BrowserWindowController {
        launchRecovery = recovery
        let window = restoreWindows(urls: urls)
        recovery.scheduleSettle()
        return window
    }

    /// Shows the safe-mode notice in a window opened while restores are held.
    func showSafeModeNotice(in window: BrowserWindowController) {
        guard holdsRestore, let reason = launchRecovery?.reason else { return }
        window.sidebar.safeModeNotice.show(LaunchRecovery.explanation(reason)) { [weak self] in self?.continueNormally() }
    }

    /// Continue Normally: what the launch held back is restored, as a normal launch would: every window creates the
    /// pages its panes show, front to back, the front one's first, and every profile with a runtime loads its enabled
    /// extensions.
    func continueNormally() {
        guard let recovery = launchRecovery, recovery.holdsRestore else { return }
        recovery.release()
        refreshBoosts()
        for id in extensionCoordinators.keys { restoreExtensions(of: id) }
        for id in chromiumExtensionCoordinators.keys { restoreChromiumExtensions(of: id) }
        for window in windows { window.sidebar.safeModeNotice.hide() }
        createStagedPages(of: windowsFrontToBack)
    }
}

extension BrowserWindowController {
    /// A selection the person made while restores are held, above all a click on a row: creates the page the
    /// focused pane shows without one, and arms the marker for it (`LaunchRecovery.rearm()`).
    func createHeldPage() {
        guard application.holdsRestore else { return }
        let tab = focusedPane.shownTab
        let held = tab?.hasPageView == false
        focusedPane.createPageIfNeeded()
        if held, tab?.hasPageView == true { application.launchRecovery?.rearm() }
    }

    /// Whether the selected tab is shown without its page because safe mode held it back; a click on its row
    /// creates it.
    var holdsSelectedPage: Bool {
        guard application.holdsRestore, let tab = selectedTab else { return false }
        return !tab.isBlank && !tab.isClosed && !tab.hasPageView
    }
}
