// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import WebKit

/// What an extension asked for, what this engine and host can honor, and what the user granted.
///
/// WebKit silently drops permissions it does not recognize, so a load with zero manifest
/// errors is not evidence of compatibility. This report is built from the raw manifest and
/// compared with what the engine parsed, so every dropped request is visible.
public struct ExtensionCapabilityReport: Sendable, Equatable {
    public enum Requirement: Sendable, Equatable {
        case required
        case optional
    }

    public enum Support: Sendable, Equatable {
        /// The engine parsed the request and can act on it once granted.
        case recognized
        /// The engine dropped the request; the extension will run without it.
        case unrecognizedByEngine
        /// The engine recognizes it, but this host deliberately does not provide it.
        case unavailableInHost(reason: String)
    }

    public enum Status: Sendable, Equatable {
        case granted
        case denied
        case notDecided
    }

    public struct Permission: Sendable, Equatable {
        public var name: String
        public var requirement: Requirement
        public var support: Support
        public var status: Status
    }

    public struct HostAccess: Sendable, Equatable {
        public var pattern: String
        public var requirement: Requirement
        public var support: Support
        public var status: Status
    }

    public struct Ruleset: Sendable, Equatable {
        public var id: String
        public var path: String
        public var enabledByDefault: Bool
        /// Number of rules in the file, or nil if it could not be read as a JSON array.
        public var ruleCount: Int?
    }

    /// Declarative content-blocking state, stated only as strongly as the host can observe it.
    public enum ContentRules: Sendable, Equatable {
        case none
        /// Rules are declared but cannot apply, for the stated reason.
        case inactive(reason: String, rulesets: [Ruleset])
        /// Rules are declared and permitted. WebKit compiles them asynchronously and reports no
        /// completion, so the host does not claim that filtering is active yet.
        case permittedUnconfirmed(rulesets: [Ruleset])
    }

    public var extensionID: ExtensionID
    public var displayName: String
    public var version: String
    public var manifestVersion: Double
    public var isEnabled: Bool
    public var allowsPrivateBrowsing: Bool
    public var permissions: [Permission]
    public var hostAccess: [HostAccess]
    /// Manifest warnings reported by the engine, verbatim.
    public var engineWarnings: [String]
    /// Load errors reported by the engine for the running context, verbatim.
    public var runtimeErrors: [String]
    public var contentRules: ContentRules
    public var hasBackgroundContent: Bool
    public var hasInjectedContent: Bool
    public var hasActionPopup: Bool

    /// Requested permissions and host patterns the extension will not get on this browser.
    public var unsupportedRequests: [String] {
        permissions.filter { $0.support != .recognized }.map(\.name)
            + hostAccess.filter { $0.support != .recognized }.map(\.pattern)
    }
}

/// Permissions WebKit recognizes that this host intentionally does not provide in this milestone.
let hostWithheldPermissions: [String: String] = [
    "nativeMessaging": "Loon has no native messaging bridge.",
]

@MainActor
enum CapabilityReportBuilder {
    static func build(
        record: ExtensionRecord,
        extension webExtension: WKWebExtension,
        context: WKWebExtensionContext?,
        packageURL: URL
    ) -> ExtensionCapabilityReport {
        let manifest = webExtension.manifest
        let recognizedPermissions = Set((webExtension.requestedPermissions.union(webExtension.optionalPermissions)).map(\.rawValue))
        let recognizedPatterns = Set(
            webExtension.requestedPermissionMatchPatterns.union(webExtension.optionalPermissionMatchPatterns).map(\.string)
        )

        // MV3 keeps hosts in host_permissions; MV2 mixes them into permissions.
        let isPattern: (String) -> Bool = { $0 == "<all_urls>" || $0.contains("://") }
        let required = strings(manifest["permissions"])
        let optional = strings(manifest["optional_permissions"])
        let requiredHosts = strings(manifest["host_permissions"]) + required.filter(isPattern)
        let optionalHosts = strings(manifest["optional_host_permissions"]) + optional.filter(isPattern)

        func support(permission name: String) -> ExtensionCapabilityReport.Support {
            guard recognizedPermissions.contains(name) else { return .unrecognizedByEngine }
            if let reason = hostWithheldPermissions[name] { return .unavailableInHost(reason: reason) }
            return .recognized
        }

        func status(permission name: String) -> ExtensionCapabilityReport.Status {
            if let context {
                return map(context.permissionStatus(for: WKWebExtension.Permission(rawValue: name)))
            }
            return map(record.permissions[name])
        }

        func status(pattern: String) -> ExtensionCapabilityReport.Status {
            if let context, let matchPattern = try? WKWebExtension.MatchPattern(string: pattern) {
                return map(context.permissionStatus(for: matchPattern))
            }
            return map(record.hostPatterns[pattern])
        }

        var permissions: [ExtensionCapabilityReport.Permission] = []
        for (names, requirement) in [(required, ExtensionCapabilityReport.Requirement.required), (optional, .optional)] {
            for name in unique(names.filter { !isPattern($0) }) {
                permissions.append(.init(name: name, requirement: requirement, support: support(permission: name), status: status(permission: name)))
            }
        }

        var hostAccess: [ExtensionCapabilityReport.HostAccess] = []
        for (patterns, requirement) in [(requiredHosts, ExtensionCapabilityReport.Requirement.required), (optionalHosts, .optional)] {
            for pattern in unique(patterns) {
                let recognized = recognizedPatterns.contains(pattern)
                    || (pattern == "<all_urls>" && recognizedPatterns.contains { $0 == "<all_urls>" || $0 == "*://*/*" })
                hostAccess.append(.init(
                    pattern: pattern,
                    requirement: requirement,
                    support: recognized ? .recognized : .unrecognizedByEngine,
                    status: status(pattern: pattern)
                ))
            }
        }

        let rulesets = Self.rulesets(manifest: manifest, packageURL: packageURL)
        let contentRules: ExtensionCapabilityReport.ContentRules
        if rulesets.isEmpty {
            contentRules = .none
        } else if !record.isEnabled {
            contentRules = .inactive(reason: "The extension is disabled.", rulesets: rulesets)
        } else if !["declarativeNetRequest", "declarativeNetRequestWithHostAccess"].contains(where: { status(permission: $0) == .granted }) {
            contentRules = .inactive(reason: "The declarativeNetRequest permission is not granted.", rulesets: rulesets)
        } else {
            contentRules = .permittedUnconfirmed(rulesets: rulesets)
        }

        return ExtensionCapabilityReport(
            extensionID: record.id,
            displayName: record.displayName,
            version: record.version,
            manifestVersion: webExtension.manifestVersion,
            isEnabled: record.isEnabled,
            allowsPrivateBrowsing: record.allowsPrivateBrowsing,
            permissions: permissions,
            hostAccess: hostAccess,
            engineWarnings: webExtension.errors.map(\.localizedDescription),
            runtimeErrors: context?.errors.map(\.localizedDescription) ?? [],
            contentRules: contentRules,
            hasBackgroundContent: webExtension.hasBackgroundContent,
            hasInjectedContent: webExtension.hasInjectedContent,
            hasActionPopup: (manifest["action"] as? [String: Any])?["default_popup"] != nil
                || (manifest["browser_action"] as? [String: Any])?["default_popup"] != nil
        )
    }

    private static func rulesets(manifest: [String: Any], packageURL: URL) -> [ExtensionCapabilityReport.Ruleset] {
        guard let dnr = manifest["declarative_net_request"] as? [String: Any],
              let resources = dnr["rule_resources"] as? [[String: Any]]
        else { return [] }
        return resources.compactMap { resource in
            guard let id = resource["id"] as? String, let path = resource["path"] as? String else { return nil }
            var count: Int?
            // The path came from an already validated package, but it is still resolved defensively.
            let file = packageURL.appending(path: path).standardizedFileURL
            if file.path.hasPrefix(packageURL.standardizedFileURL.path + "/"),
               let data = try? Data(contentsOf: file),
               let rules = try? JSONSerialization.jsonObject(with: data) as? [Any] {
                count = rules.count
            }
            return .init(id: id, path: path, enabledByDefault: resource["enabled"] as? Bool ?? false, ruleCount: count)
        }
    }

    private static func map(_ status: WKWebExtensionContext.PermissionStatus) -> ExtensionCapabilityReport.Status {
        switch status {
        case .grantedExplicitly, .grantedImplicitly: .granted
        case .deniedExplicitly, .deniedImplicitly: .denied
        default: .notDecided
        }
    }

    private static func map(_ stored: StoredDecision?) -> ExtensionCapabilityReport.Status {
        guard let stored, stored.expires.map({ $0 > Date() }) ?? true else { return .notDecided }
        return stored.granted ? .granted : .denied
    }

    private static func strings(_ value: Any?) -> [String] {
        (value as? [Any])?.compactMap { $0 as? String } ?? []
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { seen.insert($0).inserted }
    }
}
