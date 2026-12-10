// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit

/// Browser-shell operations a tab cannot perform by itself because they change tab UI.
///
/// Every method has a default that reports the operation as unsupported, so a shell
/// implements only what it actually offers.
@MainActor
public protocol ExtensionTabActions: AnyObject {
    func activate(_ tab: ExtensionTab) async throws
    func close(_ tab: ExtensionTab) async throws
    func setPinned(_ pinned: Bool, for tab: ExtensionTab) async throws
    func setMuted(_ muted: Bool, for tab: ExtensionTab) async throws
    func duplicate(_ tab: ExtensionTab, active: Bool) async throws -> ExtensionTab
}

extension ExtensionTabActions {
    public func activate(_ tab: ExtensionTab) async throws { throw ExtensionHostError.unsupportedByBrowser("tabs.update(active)") }
    public func close(_ tab: ExtensionTab) async throws { throw ExtensionHostError.unsupportedByBrowser("tabs.remove") }
    public func setPinned(_ pinned: Bool, for tab: ExtensionTab) async throws { throw ExtensionHostError.unsupportedByBrowser("tabs.update(pinned)") }
    public func setMuted(_ muted: Bool, for tab: ExtensionTab) async throws { throw ExtensionHostError.unsupportedByBrowser("tabs.update(muted)") }
    public func duplicate(_ tab: ExtensionTab, active: Bool) async throws -> ExtensionTab { throw ExtensionHostError.unsupportedByBrowser("tabs.duplicate") }
}

/// Browser-shell operations on a window.
@MainActor
public protocol ExtensionWindowActions: AnyObject {
    func focus(_ window: ExtensionWindow) async throws
    func close(_ window: ExtensionWindow) async throws
    func setFrame(_ frame: CGRect, for window: ExtensionWindow) async throws
    func setState(_ state: WKWebExtension.WindowState, for window: ExtensionWindow) async throws
}

extension ExtensionWindowActions {
    public func focus(_ window: ExtensionWindow) async throws { throw ExtensionHostError.unsupportedByBrowser("windows.update(focused)") }
    public func close(_ window: ExtensionWindow) async throws { throw ExtensionHostError.unsupportedByBrowser("windows.remove") }
    public func setFrame(_ frame: CGRect, for window: ExtensionWindow) async throws { throw ExtensionHostError.unsupportedByBrowser("windows.update(bounds)") }
    public func setState(_ state: WKWebExtension.WindowState, for window: ExtensionWindow) async throws { throw ExtensionHostError.unsupportedByBrowser("windows.update(state)") }
}

/// The identity extensions see for one browser tab.
///
/// Create one per shell tab and keep it for the tab's whole life, including moves between
/// windows, so the extension-visible tab id stays stable. Its window and index are owned by
/// ``ExtensionHost``; change them only through the host's tab events.
@MainActor
public final class ExtensionTab: NSObject, WKWebExtensionTab {
    /// The page this tab shows. A tab moved across profiles needs a new ``ExtensionTab``.
    public private(set) weak var webView: WKWebView?
    public internal(set) weak var window: ExtensionWindow?
    public weak var actions: (any ExtensionTabActions)?
    public weak var parent: ExtensionTab?
    public private(set) var isPinned = false
    public private(set) var isMuted = false

    weak var host: ExtensionHost?
    private var observations: [NSKeyValueObservation] = []

    public init(webView: WKWebView, actions: (any ExtensionTabActions)? = nil) {
        self.webView = webView
        self.actions = actions
        super.init()
        observe(webView)
    }

    /// Records a pinned or muted change the shell already applied, and tells extensions.
    public func shellDidChange(pinned: Bool? = nil, muted: Bool? = nil) {
        var changed: WKWebExtension.TabChangedProperties = []
        if let pinned, pinned != isPinned { isPinned = pinned; changed.insert(.pinned) }
        if let muted, muted != isMuted { isMuted = muted; changed.insert(.muted) }
        if !changed.isEmpty { report(changed) }
    }

    private func observe(_ webView: WKWebView) {
        // URL, title and loading changes are reported automatically so tabs.onUpdated stays truthful.
        observations = [
            webView.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.report(.URL) } },
            webView.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.report(.title) } },
            webView.observe(\.isLoading) { [weak self] _, _ in MainActor.assumeIsolated { self?.report(.loading) } },
        ]
    }

    private func report(_ property: WKWebExtension.TabChangedProperties) {
        host?.tabPropertiesChanged(self, property)
    }

    // MARK: WKWebExtensionTab

    public func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { window }
    public func indexInWindow(for context: WKWebExtensionContext) -> Int { window?.tabs.firstIndex(of: self) ?? NSNotFound }
    public func parentTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { parent }
    public func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }
    public func title(for context: WKWebExtensionContext) -> String? { webView?.title }
    public func url(for context: WKWebExtensionContext) -> URL? { webView?.url }
    public func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !(webView?.isLoading ?? false) }
    public func isPinned(for context: WKWebExtensionContext) -> Bool { isPinned }
    public func isMuted(for context: WKWebExtensionContext) -> Bool { isMuted }
    public func isSelected(for context: WKWebExtensionContext) -> Bool { window?.activeTab === self }
    public func size(for context: WKWebExtensionContext) -> CGSize { webView?.bounds.size ?? .zero }
    public func zoomFactor(for context: WKWebExtensionContext) -> Double { Double(webView?.pageZoom ?? 1) }

    public func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        guard let webView else { return completionHandler(ExtensionHostError.tabClosed) }
        webView.load(URLRequest(url: url))
        completionHandler(nil)
    }

    public func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        guard let webView else { return completionHandler(ExtensionHostError.tabClosed) }
        if fromOrigin { webView.reloadFromOrigin() } else { webView.reload() }
        completionHandler(nil)
    }

    public func goBack(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        guard let webView else { return completionHandler(ExtensionHostError.tabClosed) }
        webView.goBack()
        completionHandler(nil)
    }

    public func goForward(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        guard let webView else { return completionHandler(ExtensionHostError.tabClosed) }
        webView.goForward()
        completionHandler(nil)
    }

    public func activate(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        perform(completionHandler) { try await $0.activate(self) }
    }

    public func close(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        perform(completionHandler) { try await $0.close(self) }
    }

    public func setPinned(_ pinned: Bool, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        perform(completionHandler) { try await $0.setPinned(pinned, for: self) }
    }

    public func setMuted(_ muted: Bool, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        perform(completionHandler) { try await $0.setMuted(muted, for: self) }
    }

    public func duplicate(
        using configuration: WKWebExtension.TabConfiguration,
        for context: WKWebExtensionContext,
        completionHandler: @escaping ((any WKWebExtensionTab)?, Error?) -> Void
    ) {
        guard let actions else { return completionHandler(nil, ExtensionHostError.unsupportedByBrowser("tabs.duplicate")) }
        Task { @MainActor in
            do { completionHandler(try await actions.duplicate(self, active: configuration.shouldBeActive), nil) } catch { completionHandler(nil, error) }
        }
    }

    private func perform(_ completion: @escaping (Error?) -> Void, _ body: @escaping @MainActor (any ExtensionTabActions) async throws -> Void) {
        guard let actions else { return completion(ExtensionHostError.unsupportedByBrowser("tab operation")) }
        Task { @MainActor in
            do { try await body(actions); completion(nil) } catch { completion(error) }
        }
    }
}

/// The identity extensions see for one browser window.
///
/// Whether a window is private is fixed at creation. Private windows must host web views on a
/// non-persistent ``WKWebsiteDataStore``; extensions see them only after an explicit per-extension opt-in.
@MainActor
public final class ExtensionWindow: NSObject, WKWebExtensionWindow {
    public let isPrivate: Bool
    public internal(set) var tabs: [ExtensionTab] = []
    public internal(set) var activeTab: ExtensionTab?
    public var windowType: WKWebExtension.WindowType
    public var windowState: WKWebExtension.WindowState = .normal
    /// The window frame in screen coordinates, kept current by the shell.
    public var frame: CGRect = .zero
    public var screenFrame: CGRect = .zero
    public weak var actions: (any ExtensionWindowActions)?

    public init(isPrivate: Bool = false, type: WKWebExtension.WindowType = .normal, actions: (any ExtensionWindowActions)? = nil) {
        self.isPrivate = isPrivate
        self.windowType = type
        self.actions = actions
    }

    // MARK: WKWebExtensionWindow

    public func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { tabs }
    public func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { activeTab }
    public func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { windowType }
    public func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { windowState }
    public func isPrivate(for context: WKWebExtensionContext) -> Bool { isPrivate }
    public func frame(for context: WKWebExtensionContext) -> CGRect { frame }
    public func screenFrame(for context: WKWebExtensionContext) -> CGRect { screenFrame }

    public func focus(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        perform(completionHandler) { try await $0.focus(self) }
    }

    public func close(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        perform(completionHandler) { try await $0.close(self) }
    }

    public func setFrame(_ frame: CGRect, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        perform(completionHandler) { try await $0.setFrame(frame, for: self) }
    }

    public func setWindowState(_ state: WKWebExtension.WindowState, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        perform(completionHandler) { try await $0.setState(state, for: self) }
    }

    private func perform(_ completion: @escaping (Error?) -> Void, _ body: @escaping @MainActor (any ExtensionWindowActions) async throws -> Void) {
        guard let actions else { return completion(ExtensionHostError.unsupportedByBrowser("window operation")) }
        Task { @MainActor in
            do { try await body(actions); completion(nil) } catch { completion(error) }
        }
    }
}
