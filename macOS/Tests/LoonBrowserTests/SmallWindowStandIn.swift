// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest
@testable import LoonBrowser

/// Keeps the small video window off the person's screen: it comes up past every display and unseen. All else is real.
@MainActor
enum SmallWindowStandIn {
    /// Every time the window came up so far.
    private(set) static var opened = 0
    /// Where it would have been, last time.
    private(set) static var frame = NSRect.zero
    private static var isInstalled = false

    static func install() {
        guard !isInstalled else { return }
        isInstalled = true
        NSWindow.removeFrame(usingName: SmallVideoPanel.savedFrame)
        let show = #selector(NSWindow.orderFrontRegardless)
        guard let method = class_getInstanceMethod(NSWindow.self, show) else { return XCTFail("no \(show)") }
        let come: @convention(block) (SmallVideoPanel) -> Void = { panel in
            MainActor.assumeIsolated {
                opened += 1
                frame = panel.frame
                panel.alphaValue = 0
                panel.setFrameOrigin(NSPoint(x: -30000, y: -30000))
                panel.orderBack(nil)
            }
        }
        class_addMethod(SmallVideoPanel.self, show, imp_implementationWithBlock(come), method_getTypeEncoding(method))
    }
}
