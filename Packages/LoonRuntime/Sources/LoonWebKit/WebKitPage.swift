// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonRuntime
import WebKit

/// The WebKit page rules every app built from Loon's code shares: how a page is configured, what it says it is, and
/// what WebKit's answers mean to `PageLifecycle`. It names no storage, so each app brings its own data store.
public enum WebKitPage {
    /// A configuration whose pages keep their cookies and site data in `dataStore` only.
    @MainActor
    public static func makeConfiguration(dataStore: WKWebsiteDataStore) -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore
        configuration.applicationNameForUserAgent = applicationNameForUserAgent
        configuration.upgradeKnownHostsToHTTPS = true
        configuration.preferences.isFraudulentWebsiteWarningEnabled = true
        // Pages may only open windows in response to a user gesture.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = true
        configuration.defaultWebpagePreferences.preferredContentMode = .desktop
        return configuration
    }

    /// The user agent's ending, as Safari sends it, naming the Safari installed on this Mac. Pages run on the
    /// system's WebKit, which Safari's updates bring, so sites that check the Safari version for features or
    /// support judge the engine the page gets. Read once per launch: a Safari update while Loon runs leaves
    /// the WebKit already loaded as it was.
    public static let applicationNameForUserAgent = applicationName(
        safariApp: URL(filePath: "/Applications/Safari.app"),
        operatingSystem: ProcessInfo.processInfo.operatingSystemVersion)

    /// "Version/<major.minor> Safari/605.1.15" for the Safari at `safariApp`, in Safari's own form: 605.1.15 is
    /// the frozen build number every Safari sends. Without a readable version it names the Safari
    /// `operatingSystem` came with: macOS 15.n, the only earlier macOS Loon runs on, came with Safari 18.n, and
    /// from macOS 26 on Safari shares macOS's number.
    public static func applicationName(safariApp: URL, operatingSystem: OperatingSystemVersion) -> String {
        let installed = Bundle(url: safariApp)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let shipped = operatingSystem.majorVersion == 15
            ? "18.\(operatingSystem.minorVersion)"
            : "\(operatingSystem.majorVersion).\(operatingSystem.minorVersion)"
        return "Version/\(installed.flatMap(majorAndMinor(of:)) ?? shipped) Safari/605.1.15"
    }

    /// "18.3" for "18.3.1" and "26.0" for "26"; nil for anything that does not start with a version number.
    private static func majorAndMinor(of version: String) -> String? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard let major = Int(parts[0]), major > 0,
              let minor = parts.count > 1 ? Int(parts[1]) : 0, minor >= 0 else { return nil }
        return "\(major).\(minor)"
    }

    public static func failure(from error: Error) -> PageFailure {
        let nsError = error as NSError
        let kind: PageFailure.Kind =
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { .cancelled }
            // "Frame load interrupted": the response became a download or a policy cancelled it.
            else if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { .interrupted }
            else if nsError.domain == WKError.errorDomain && nsError.code == WKError.webContentProcessTerminated.rawValue {
                .processTerminated
            } else { .other }
        // Some errors carry only the string form (the key behind the deprecated
        // NSURLErrorFailingURLStringErrorKey).
        let url = (nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL)
            ?? (nsError.userInfo["NSErrorFailingURLStringKey"] as? String).flatMap(URL.init(string:))
        return PageFailure(kind: kind, url: url, code: nsError.code, domain: nsError.domain,
                           description: nsError.localizedDescription)
    }

    public static func blockedFailure(_ url: URL, _ message: String) -> PageFailure {
        PageFailure(kind: .blocked, url: url, code: NSURLErrorBadURL, domain: NSURLErrorDomain, description: message)
    }

    /// Whether `url` differs from the page's only by its fragment (or not at all).
    public static func isSameDocument(_ url: URL, as pageURL: URL?) -> Bool {
        guard let pageURL else { return false }
        func withoutFragment(_ url: URL) -> String {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.fragment = nil
            return components?.string ?? url.absoluteString
        }
        return withoutFragment(url) == withoutFragment(pageURL)
    }
}
