// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A host's registrable domain (its "site"): its public suffix from the Public Suffix List plus one label, so
/// docs.google.com and drive.google.com are one site while alice.github.io and bob.github.io are two.
enum RegistrableDomain {
    private struct Rules: Sendable {
        var plain: Set<String> = []
        /// `*.x` rules, stored as `x`.
        var wildcard: Set<String> = []
        /// `!x` rules, stored as `x`.
        var exception: Set<String> = []
    }

    /// Parsed on first use (about 10,000 rules), off the launch path.
    private static let rules: Rules = {
        var rules = Rules()
        for line in PublicSuffixRules.text.split(separator: "\n") {
            let rule = line.trimmingCharacters(in: .whitespaces)
            if rule.hasPrefix("!") { rules.exception.insert(String(rule.dropFirst())) }
            else if rule.hasPrefix("*.") { rules.wildcard.insert(String(rule.dropFirst(2))) }
            else if !rule.isEmpty { rules.plain.insert(rule) }
        }
        return rules
    }()

    /// The registrable domain of `host`, lowercased; the host itself for an IP address, a single label such as
    /// localhost, or a host that is itself a public suffix.
    static func of(_ host: String) -> String {
        var host = host.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("[") || host.contains(":") || isIPv4(host) { return host }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count > 1, !labels.contains(where: \.isEmpty) else { return host }
        let rules = Self.rules
        // The list's default rule `*`: the last label alone is a public suffix.
        var suffixLabels = 1
        // Longest candidate first, so the first rule that matches is the longest; an exception is always longer
        // than the wildcard it overrides, so meeting it first is enough.
        for start in labels.indices {
            let candidate = labels[start...].joined(separator: ".")
            if rules.exception.contains(candidate) {
                suffixLabels = labels.count - start - 1
                break
            }
            if rules.plain.contains(candidate) {
                suffixLabels = labels.count - start
                break
            }
            if start + 1 < labels.count, rules.wildcard.contains(labels[(start + 1)...].joined(separator: ".")) {
                suffixLabels = labels.count - start
                break
            }
        }
        guard labels.count > suffixLabels else { return host }
        return labels.suffix(suffixLabels + 1).joined(separator: ".")
    }

    /// Whether two web addresses belong to the same registrable domain; false when either has no host.
    static func isSameSite(_ a: URL?, _ b: URL?) -> Bool {
        guard let first = a?.host(percentEncoded: false), let second = b?.host(percentEncoded: false),
              !first.isEmpty, !second.isEmpty else { return false }
        return of(first) == of(second)
    }

    private static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }
}
