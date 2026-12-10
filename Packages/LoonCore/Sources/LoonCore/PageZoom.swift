// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Page zoom remembered per profile and website. A site is an HTTP(S) origin: scheme, host and
/// any non-default port. User names, passwords, paths, queries and fragments are never part of it,
/// so remembering a zoom records nothing about which pages of a site were visited.
public enum PageZoom {
    /// The zoom factors a page can have; 1 is actual size.
    public static let range: ClosedRange<Double> = 0.3...5
    /// One zoom-in step multiplies the zoom by this factor.
    public static let stepFactor = 1.1

    /// The site `url` belongs to, such as `https://example.com` or `http://localhost:8080`;
    /// nil for anything but an HTTP(S) URL with a host.
    public static func site(of url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: true)?.lowercased(), !host.isEmpty else { return nil }
        let hostPart = host.contains(":") ? "[\(host)]" : host
        let defaultPort = scheme == "http" ? 80 : 443
        guard let port = url.port, port != defaultPort else { return "\(scheme)://\(hostPart)" }
        return "\(scheme)://\(hostPart):\(port)"
    }

    /// The zoom `steps` steps in (positive) or out (negative) from `zoom`, on the grid of whole
    /// powers of `stepFactor` so stepping back always returns to exactly 1, kept inside `range`.
    public static func zoom(_ zoom: Double, steps: Int) -> Double {
        let current = zoom.isFinite && zoom > 0 ? zoom : 1
        let index = (log(current) / log(stepFactor)).rounded() + Double(steps)
        let stepped = index == 0 ? 1 : pow(stepFactor, index)
        return min(max(stepped, range.lowerBound), range.upperBound)
    }
}
