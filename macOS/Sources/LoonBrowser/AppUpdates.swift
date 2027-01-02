// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Sparkle

@MainActor
final class AppUpdates: NSObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController?
    /// Sparkle's install-and-relaunch for the downloaded version it holds until Loon quits; nil while none waits.
    private var installNow: (() -> Void)?
    /// Called once a downloaded version waits, so every window's sidebar can show its Update available card.
    var waitingChanged: () -> Void = {}

    func start() {
        // Only releases opt in. A source build must not replace itself with a public binary.
        guard Bundle.main.object(forInfoDictionaryKey: "LoonUpdatesEnabled") as? Bool == true else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    }

    var available: Bool { controller != nil }
    var canCheck: Bool { controller?.updater.canCheckForUpdates == true }
    var waiting: Bool { installNow != nil }

    var enabled: Bool {
        get {
            guard let updater = controller?.updater else { return false }
            return updater.automaticallyChecksForUpdates && updater.automaticallyDownloadsUpdates
        }
        set {
            guard let updater = controller?.updater else { return }
            // Sparkle ignores download changes while checks are off.
            updater.automaticallyChecksForUpdates = newValue
            if newValue { updater.automaticallyDownloadsUpdates = true }
        }
    }

    // Taking charge of the downloaded update keeps it quiet until normal termination, which installs it:
    // Sparkle then opens no restart window of its own, however long Loon stays open. It is also the only
    // way Sparkle hands over `immediateInstallationBlock`; answering false ends the update session and
    // the block does nothing. Sparkle keeps Check for Updates off while it waits.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock: @escaping () -> Void) -> Bool {
        hold(installNow: immediateInstallationBlock)
        return true
    }

    /// Keeps the waiting version's install-and-relaunch and shows the Update available card.
    func hold(installNow: @escaping () -> Void) {
        self.installNow = installNow
        waitingChanged()
    }

    /// Installs the waiting version and opens Loon again, which brings back its windows and tabs. The quit asks
    /// what any quit asks first; if the person cancels it, the version still waits and this can be used again.
    func installAndRelaunch() { installNow?() }

    func check() { controller?.checkForUpdates(nil) }
}
