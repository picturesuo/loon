// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Something a site can ask to use that a profile remembers a person's answer about, per site (see
/// `PageZoom.site(of:)`).
public enum SiteCapability: String, CaseIterable, Sendable {
    case camera
    case microphone
}

/// What a profile does when a site asks for a `SiteCapability`.
public enum SitePermission: String, CaseIterable, Sendable {
    /// Ask the person each time. A site without a remembered answer asks, so it is stored as no row.
    case ask
    /// Grant without asking. The Mac's own privacy prompt for the device still applies.
    case allow
    /// Refuse without asking.
    case block
}
