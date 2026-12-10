// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit

public enum ExtensionHostError: Error, Equatable, Sendable, LocalizedError {
    case unknownExtension(ExtensionID)
    case notEnabled(ExtensionID)
    /// The extension was disabled, unloaded or removed while it was loading.
    case superseded(ExtensionID)
    case engineRejected(String)
    case profileStoreMustBePersistent
    case privateStoreMustBeNonPersistent
    /// The web view belongs to another profile's data store or extension controller.
    case wrongProfile
    case windowNotOpen
    case windowAlreadyOpen
    /// The browser kept the window open, as the person chose when asked.
    case windowKeptOpen
    case tabNotOpen
    case tabAlreadyOpen
    case privacyMismatch
    case tabClosed
    case invalidMatchPattern(String)
    case nativeMessagingUnsupported
    case unsupportedByBrowser(String)
    /// WebKit still reports stored data for these extensions after removing a profile's storage.
    case storageNotRemoved([String])

    public var errorDescription: String? {
        switch self {
        case .unknownExtension(let id): "No extension with id \(id) is installed in this profile."
        case .notEnabled(let id): "Extension \(id) is not enabled."
        case .superseded(let id): "Extension \(id) was disabled or removed while it was loading."
        case .engineRejected(let detail): "WebKit could not load the extension: \(detail)"
        case .profileStoreMustBePersistent: "A profile's website data store must be persistent; non-persistent stores are private."
        case .privateStoreMustBeNonPersistent: "Private windows must use a non-persistent website data store."
        case .wrongProfile: "The web view is attached to a different profile."
        case .windowNotOpen: "The window has not been opened with this host."
        case .windowAlreadyOpen: "The window is already open."
        case .windowKeptOpen: "The window was kept open."
        case .tabNotOpen: "The tab has not been opened with this host."
        case .tabAlreadyOpen: "The tab is already open."
        case .privacyMismatch: "A tab's privacy must match its window's."
        case .tabClosed: "The tab has closed."
        case .invalidMatchPattern(let pattern): "\(pattern) is not a valid match pattern."
        case .nativeMessagingUnsupported: "Native messaging is not supported."
        case .unsupportedByBrowser(let operation): "This browser does not support \(operation)."
        case .storageNotRemoved(let ids): "Extension storage could not be removed for \(ids.joined(separator: ", "))."
        }
    }
}

/// A permission prompt the engine raised for an extension at runtime, such as `permissions.request()`.
///
/// Exactly one of the three sets is non-empty.
public struct ExtensionPermissionRequest: Sendable {
    public var extensionID: ExtensionID
    public var extensionName: String
    /// The tab the request is about, if any.
    public var tab: ExtensionTab?
    public var permissions: Set<String>
    public var hostPatterns: Set<String>
    public var urls: Set<URL>
}

/// The shell's answer to an ``ExtensionPermissionRequest``. Anything not listed is denied,
/// and anything listed that was not requested is ignored.
public struct ExtensionPermissionResponse: Sendable {
    public var allowedPermissions: Set<String>
    public var allowedHostPatterns: Set<String>
    public var allowedURLs: Set<URL>
    public var expires: Date?

    public init(allowedPermissions: Set<String> = [], allowedHostPatterns: Set<String> = [], allowedURLs: Set<URL> = [], expires: Date? = nil) {
        self.allowedPermissions = allowedPermissions
        self.allowedHostPatterns = allowedHostPatterns
        self.allowedURLs = allowedURLs
        self.expires = expires
    }

    public static let denyAll = ExtensionPermissionResponse()
}

/// A toolbar action's current presentation, attributed to its extension and, when tab-specific, its tab.
public struct ExtensionActionState: Sendable {
    public var extensionID: ExtensionID
    public var tab: ExtensionTab?
    public var label: String
    public var badgeText: String
    public var hasUnreadBadgeText: Bool
    public var isEnabled: Bool
    public var presentsPopup: Bool
}

/// An action popup that is loaded and ready for the shell to show, attributed to its extension and tab.
@MainActor
public struct ExtensionActionPopup {
    public var extensionID: ExtensionID
    public var tab: ExtensionTab?
    /// The loaded popup page. The shell places it in its own popover or panel.
    public var webView: WKWebView
    private let action: WKWebExtension.Action

    init(extensionID: ExtensionID, action: WKWebExtension.Action, webView: WKWebView) {
        self.extensionID = extensionID
        self.tab = action.associatedTab as? ExtensionTab
        self.webView = webView
        self.action = action
    }

    /// Tells the engine the popup was dismissed so it can unload the page.
    public func close() {
        action.closePopup()
    }
}

/// An extension's request to open a tab, from `tabs.create()` or similar.
public struct ExtensionOpenTabRequest: Sendable {
    public var extensionID: ExtensionID
    public var url: URL?
    public var window: ExtensionWindow?
    public var index: Int?
    public var active: Bool
    public var pinned: Bool
    public var muted: Bool
    public var parent: ExtensionTab?
}

/// An extension's request to open a window, from `windows.create()`.
public struct ExtensionOpenWindowRequest: Sendable {
    public var extensionID: ExtensionID
    public var urls: [URL]
    public var isPrivate: Bool
    public var focused: Bool
    public var type: WKWebExtension.WindowType
    public var frame: CGRect?
}

/// The browser shell's side of extension hosting: prompts, popups and tab or window creation.
///
/// Every method has a conservative default: prompts deny, and operations that need shell UI
/// fail as unsupported. The host never shows UI itself.
@MainActor
public protocol ExtensionHostDelegate: AnyObject {
    func extensionHost(_ host: ExtensionHost, promptFor request: ExtensionPermissionRequest) async -> ExtensionPermissionResponse
    func extensionHost(_ host: ExtensionHost, actionDidChange state: ExtensionActionState)
    func extensionHost(_ host: ExtensionHost, present popup: ExtensionActionPopup) async throws
    /// Open the tab, register it with ``ExtensionHost/openTab(_:in:at:activate:)``, then return it.
    func extensionHost(_ host: ExtensionHost, openTab request: ExtensionOpenTabRequest) async throws -> ExtensionTab
    /// Open the window, register it with ``ExtensionHost/openWindow(_:focus:)``, then return it.
    func extensionHost(_ host: ExtensionHost, openWindow request: ExtensionOpenWindowRequest) async throws -> ExtensionWindow
    func extensionHost(_ host: ExtensionHost, openOptionsPageFor extensionID: ExtensionID, url: URL) async throws
}

extension ExtensionHostDelegate {
    public func extensionHost(_ host: ExtensionHost, promptFor request: ExtensionPermissionRequest) async -> ExtensionPermissionResponse { .denyAll }
    public func extensionHost(_ host: ExtensionHost, actionDidChange state: ExtensionActionState) {}
    public func extensionHost(_ host: ExtensionHost, present popup: ExtensionActionPopup) async throws {
        throw ExtensionHostError.unsupportedByBrowser("action popups")
    }
    public func extensionHost(_ host: ExtensionHost, openTab request: ExtensionOpenTabRequest) async throws -> ExtensionTab {
        throw ExtensionHostError.unsupportedByBrowser("tabs.create")
    }
    public func extensionHost(_ host: ExtensionHost, openWindow request: ExtensionOpenWindowRequest) async throws -> ExtensionWindow {
        throw ExtensionHostError.unsupportedByBrowser("windows.create")
    }
    public func extensionHost(_ host: ExtensionHost, openOptionsPageFor extensionID: ExtensionID, url: URL) async throws {
        throw ExtensionHostError.unsupportedByBrowser("options pages")
    }
}
