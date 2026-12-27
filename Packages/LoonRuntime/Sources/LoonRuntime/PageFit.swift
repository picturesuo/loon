// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// How far a page that cannot get as narrow as its room shrinks to stay whole.
public enum PageFit {
    /// A page that would have to go under this stays at actual size and scrolls sideways.
    public static let least = 0.75

    /// The zoom at which a page `needed` points wide at actual size fills `room` points.
    public static func zoom(room: Double, needed: Double) -> Double {
        guard room > 0, needed > room, needed.isFinite else { return 1 }
        let zoom = room / needed
        return zoom < least ? 1 : zoom
    }
}
