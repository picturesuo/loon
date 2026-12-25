// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Sparkle

@MainActor
final class AppUpdates: NSObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController?

    func start() {
        // Only releases opt in. A source build must not replace itself with a public binary.
        guard Bundle.main.object(forInfoDictionaryKey: "LoonUpdatesEnabled") as? Bool == true else { return }
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
    }

    var available: Bool { controller != nil }
    var canCheck: Bool { controller?.updater.canCheckForUpdates == true }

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

    // Keep the prepared update in the installer until normal termination. Otherwise Sparkle
    // can prompt for a restart if the browser stays open for several days.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock: @escaping () -> Void) -> Bool {
        true
    }

    func check() { controller?.checkForUpdates(nil) }
}
