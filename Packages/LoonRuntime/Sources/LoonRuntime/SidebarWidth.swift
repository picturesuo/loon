// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// How wide a browser window's sidebar is shown: a pure function of the width its space saved and the
/// window's width, which `BrowserWindowController` applies. The library keeps any width in
/// `SpaceSettings.sidebarWidthRange`; a saved width outside these limits is shown inside them and stays as
/// saved until the person moves the divider.
public enum SidebarWidth {
    /// The narrowest the sidebar is shown. Below it the navigation buttons meet the window buttons and too
    /// little of a title shows.
    public static let minimum: Double = 180
    /// The widest the sidebar is shown in any window.
    public static let maximum: Double = 320
    /// The most of its window's width the sidebar takes.
    public static let maximumWindowShare: Double = 0.4

    /// The widest the sidebar is shown in a window whose content is `windowWidth` wide: 320 pt, or two fifths
    /// of the window (in whole points) when that is less, and never under the minimum.
    public static func maximum(inWindowOfWidth windowWidth: Double) -> Double {
        max(minimum, min(maximum, (windowWidth * maximumWindowShare).rounded(.down)))
    }

    /// The width a saved sidebar width is shown at in a window whose content is `windowWidth` wide.
    public static func shown(_ stored: Double, inWindowOfWidth windowWidth: Double) -> Double {
        min(max(stored, minimum), maximum(inWindowOfWidth: windowWidth))
    }
}
