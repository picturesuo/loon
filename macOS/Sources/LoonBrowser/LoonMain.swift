// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonChromium
import LoonCore

/// Entry point used by the `Loon` executable.
@MainActor
public enum LoonMain {
    public static func run(arguments: [String]) -> Never {
        let options: LaunchOptions
        do {
            options = try LaunchOptions.parse(arguments)
        } catch {
            try? FileHandle.standardError.write(contentsOf: Data("Loon: \(error)\n\(LaunchOptions.usage)\n".utf8))
            exit(64)
        }
        if let path = ProcessInfo.processInfo.environment["LOON_FLOW_LOG"], !path.isEmpty {
            FlowTrace.installFileSink(at: URL(filePath: path))
            FlowTrace.startWatchdog()
        }
        FlowTrace.event("Launch.main")
        // Chromium needs the application object to be Loon's own; it is made here, before anything else asks.
        LoonApplication.adoptSharedApplication()
        let app = NSApplication.shared
        if options.backgroundCheckReceipt != nil {
            // Set before the app finishes launching: no Dock icon, no menu bar, never active.
            app.setActivationPolicy(.prohibited)
            let check = BackgroundCheck(options: options)
            app.delegate = check
            app.run()
            // As at quit, Chromium writes its profiles' cookies to disk as it stops. Only just before exit: work still
            // queued on the main thread can release Chromium objects, which crashes once the engine has stopped.
            ChromiumEngine.shutDown()
            exit(check.exitCode)
        }
        // The bundle starts as a UI element (no Dock icon) so a background check is never
        // visible, even for the moment before this code runs. A normal launch opts in here.
        app.setActivationPolicy(.regular)
        let delegate = AppDelegate(options: options)
        app.delegate = delegate
        app.run()
        exit(0)
    }
}
