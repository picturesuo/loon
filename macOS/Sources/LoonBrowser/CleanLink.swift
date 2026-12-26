// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// The address Copy Link puts on the pasteboard: the page's own, without the query parameters that only
/// tell a site or an advertiser where a click came from, as Arc's Copy Link leaves them out. The page and
/// the address field keep the full address.
enum CleanLink {
    /// Removed by name, compared without regard to case; every `utm_` parameter goes too.
    static let trackingParameters: Set<String> = [
        "fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "mc_cid", "mc_eid", "igshid", "_hsenc", "_hsmi", "yclid",
    ]

    static func isTracking(_ name: String) -> Bool {
        let name = name.lowercased()
        return name.hasPrefix("utm_") || trackingParameters.contains(name)
    }

    /// `link` without its tracking parameters. Other parameters keep their order and exact spelling, and an
    /// address with nothing to remove, or one that does not read as a URL, comes back unchanged.
    static func cleaned(_ link: String) -> String {
        guard var parts = URLComponents(string: link), let query = parts.percentEncodedQuery else { return link }
        let pairs = query.split(separator: "&", omittingEmptySubsequences: false)
        // Names are compared as decoded, so `utm%5Fsource` is caught; the kept pairs are written back as they were.
        let kept = pairs.filter { pair in
            let name = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return !isTracking(name.removingPercentEncoding ?? name)
        }
        guard kept.count != pairs.count else { return link }
        parts.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
        return parts.string ?? link
    }
}
