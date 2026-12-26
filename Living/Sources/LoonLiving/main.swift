// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

MainActor.assumeIsolated {
    guard let identity = AppIdentity(Bundle.main.bundleIdentifier) else {
        FileHandle.standardError.write(Data("""
            LoonLiving runs only inside its app bundle, so its data never lands in another app's folder. \
            Build it with scripts/build-living.sh.\n
            """.utf8))
        exit(64)
    }
    let delegate = AppDelegate(identity)
    NSApplication.shared.delegate = delegate
    // The bundle starts with no Dock icon, so a check copy never shows one.
    NSApp.setActivationPolicy(identity.isCheck ? .prohibited : .regular)
    NSApp.run()
    withExtendedLifetime(delegate) {}
}
