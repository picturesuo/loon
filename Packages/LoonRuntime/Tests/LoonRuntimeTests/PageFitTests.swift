// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import LoonRuntime
import Testing

/// Intent, from the approved plan for pages beside a wide sidebar: zoom is room divided by needed width, never above
/// 100% nor under 75%. The widths are the ones measured in a 1,440 point window.
struct PageFitTests {
    @Test(arguments: [
        (room: 1102.0, needed: 1188.0, zoom: 0.9276),  // a 320 point sidebar
        (1187, 1188, 0.9992),
        (1188, 1188, 1),
        (1242, 1188, 1),                               // a 180 point sidebar
        (900, 1200, 0.75),
        (899, 1200, 1),                                // under 75%, so the page scrolls sideways instead
        (1102, 2400, 1),
        (0, 1188, 1),                                  // a view that is not laid out yet
    ])
    func zoom(room: Double, needed: Double, zoom: Double) {
        #expect(abs(PageFit.zoom(room: room, needed: needed) - zoom) < 0.0001)
    }
}
