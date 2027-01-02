// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonChromium
import LoonCore
import LoonExtensions

/// One of Loon's own Chromium pages that nobody sees: the chrome://extensions page that loads extensions, the bridge
/// page, or an extension's toolbar popup. It answers what a page asks with the most cautious answer.
@MainActor
class ChromiumServicePage: NSObject, LCBrowserDelegate {
    private(set) var browser: LCBrowser?
    private var loaded = false
    private var waiters: [CheckedContinuation<Void, Error>] = []
    /// What an `<input type=file>` choice on the page gets; nil cancels it.
    var openPanelAnswer: (() -> [String]?)?
    var onClose: (() -> Void)?
    var onPageRequestsClose: (() -> Void)?

    func attach(_ browser: LCBrowser) { self.browser = browser }

    var isLive: Bool { browser?.isLive == true }

    /// How long a person who asked for something waits for a page before they are told it failed. Tests shorten it.
    static var loadSeconds: Double = 30

    /// Waits for the page's first document to finish loading, however long it takes when `seconds` is nil.
    func waitUntilLoaded(seconds: Double? = ChromiumServicePage.loadSeconds) async throws {
        if loaded { return }
        let timeout = seconds.map { seconds in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                self?.finish(ChromiumExtensionError.engineRefused("its page did not load"))
            }
        }
        defer { timeout?.cancel() }
        try await withCheckedThrowingContinuation { waiters.append($0) }
    }

    private func finish(_ error: Error?) {
        if error == nil { loaded = true }
        let waiting = waiters
        waiters = []
        for waiter in waiting {
            if let error { waiter.resume(throwing: error) } else { waiter.resume() }
        }
    }

    /// Runs `body` as an async function in the page and returns its JSON result decoded, or throws what it threw.
    func evaluate(_ body: String, arguments: [String: Any] = [:]) async throws -> Any? {
        guard let browser, browser.isLive else { throw ChromiumExtensionError.engineUnavailable }
        let wrapped = "try { return {ok: true, value: await (async () => {\n\(body)\n})()}; } "
            + "catch (error) { return {ok: false, error: String(error && error.message || error)}; }"
        let argumentsJSON = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
        let json: String? = await withCheckedContinuation { continuation in
            browser.evaluateFunctionBody(wrapped, argumentsJSON: argumentsJSON) { continuation.resume(returning: $0) }
        }
        guard let json, let object = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
                as? [String: Any] else { throw ChromiumExtensionError.engineUnavailable }
        guard object["ok"] as? Bool == true else {
            throw ChromiumExtensionError.engineRefused(object["error"] as? String ?? "unknown error")
        }
        return object["value"].flatMap { $0 is NSNull ? nil : $0 }
    }

    func browserDidCreate(_ browser: LCBrowser) {}
    func browser(_ browser: LCBrowser, willNavigateMainFrameTo url: String, userGesture: Bool,
                 isRedirect: Bool, linkClick: Bool, sendsForm: Bool) -> LCNavigationDecision { .allow }
    func browser(_ browser: LCBrowser, linkClicked url: String, modifiers: NSEvent.ModifierFlags) {}
    func browser(_ browser: LCBrowser, mediaInFrame frame: String, audible: Bool, playing: Bool, resumable: Bool) {}
    func browser(_ browser: LCBrowser, mediaFrameGone frame: String) {}
    func browser(_ browser: LCBrowser, openURL url: String, disposition: LCOpenDisposition, userGesture: Bool) -> Bool { true }
    func browser(_ browser: LCBrowser, didCommitMainFrameURL url: String) {}
    func browser(_ browser: LCBrowser, didFinishMainFrameWithStatus httpStatusCode: Int32) { finish(nil) }
    func browser(_ browser: LCBrowser, didFailMainFrameURL url: String, code: Int32, text: String, committed: Bool) {
        finish(ChromiumExtensionError.engineRefused("\(url) did not load: \(text)"))
    }
    func browser(_ browser: LCBrowser, loadingChanged isLoading: Bool, canGoBack: Bool, canGoForward: Bool) {}
    func browser(_ browser: LCBrowser, addressChanged url: String) {}
    func browser(_ browser: LCBrowser, titleChanged title: String) {}
    func browser(_ browser: LCBrowser, progressChanged progress: Double) {}
    func browser(_ browser: LCBrowser, iconURLsChanged urls: [String]) {}
    func browserRenderProcessDidTerminate(_ browser: LCBrowser) { browser.close() }
    func browser(_ browser: LCBrowser, popupForURL url: String, userGesture: Bool) -> LCBrowser? { nil }
    func browserPageRequestsClose(_ browser: LCBrowser) -> Bool {
        onPageRequestsClose?()
        return false
    }
    func browserDidClose(_ browser: LCBrowser) {
        finish(ChromiumExtensionError.engineUnavailable)
        self.browser = nil
        onClose?()
    }
    func browser(_ browser: LCBrowser, runDialog kind: LCDialogKind, message: String, defaultText: String, origin: String,
                 completion: @escaping (Bool, String?) -> Void) { completion(false, nil) }
    func browser(_ browser: LCBrowser, request access: LCMediaAccess, origin: String, completion: @escaping (Bool) -> Void) {
        completion(false)
    }
    func browser(_ browser: LCBrowser, runOpenPanelAllowingMultiple multiple: Bool, directories: Bool,
                 completion: @escaping ([String]?) -> Void) { completion(openPanelAnswer?()) }
    func browser(_ browser: LCBrowser, downloadWillBegin identifier: UInt32, url: String, suggestedName: String) -> String? { nil }
    func browser(_ browser: LCBrowser, awaitsDownloads awaits: Bool) {}
    func browser(_ browser: LCBrowser, willSendKeyEvent event: NSEvent) -> Bool { false }
    func browser(_ browser: LCBrowser, unhandledKeyEvent event: NSEvent) {}
    func browserDidTakeFocus(_ browser: LCBrowser) {}
    func browserDidReceiveTextInput(_ browser: LCBrowser) {}
    func browser(_ browser: LCBrowser, passwordInputInFrameAt address: String) {}
    func browser(_ browser: LCBrowser, passwordFields kind: String, json: String, inFrame frame: String, address: String,
                 origin: String, isMain: Bool) {}
    func browser(_ browser: LCBrowser, passkeyRequest id: Int32, json: String?, gesture: Bool, origin: String) {
        if json != nil { browser.answerPasskeyRequest(id, json: PasskeyAnswer.engine.json) }
    }
    func browser(_ browser: LCBrowser, fullscreenChanged fullscreen: Bool) {}
    func browser(_ browser: LCBrowser, mediaCaptureChangedVideo video: Bool, audio: Bool) {}
    func browser(_ browser: LCBrowser, webAudioRunningChanged running: Bool) {}
    func browserWasHeard(_ browser: LCBrowser) {}
}

/// Loads, turns on and off, and removes a Chromium profile's extensions through Chromium's own chrome://extensions
/// page, opened when needed in a hidden Chrome-style window of the profile and closed when idle. Chromium keeps the
/// loaded extensions in the profile's storage and loads them again at every start.
///
/// CEF offers no extension API of its own; chrome://extensions's `developerPrivate` and `management` APIs are the
/// only way to load an unpacked extension into one profile while Chromium runs. Loading one opens a folder chooser,
/// which this page answers with the folder Loon prepared.
@MainActor
final class ChromiumExtensionManager: ChromiumExtensionEngine {
    /// The profile's Chromium storage; asking for it starts Chromium.
    var context: () -> LCRequestContext? = { nil }
    /// Where the bridge extension's files live for this profile.
    private let bridgeFolder: URL
    private var page: ChromiumServicePage?
    private var opening: Task<ChromiumServicePage, Error>?
    private var idleClose: Task<Void, Never>?
    private var chosenFolder: String?
    /// How long the page stays open after its last use.
    static let idleSeconds: Double = 20

    init(bridgeFolder: URL) {
        self.bridgeFolder = bridgeFolder
    }

    func load(package: URL, into folder: URL, grantedOptionalPermissions: Set<String>) async throws -> String {
        try ChromiumBridgePackage.prepare(package: package, into: folder, grantedOptionalPermissions: grantedOptionalPermissions)
        try await ensureBridgeExtension()
        return try await loadUnpacked(folder)
    }

    func setEnabled(_ enabled: Bool, chromiumID: String) async throws {
        _ = try await run("await chrome.management.setEnabled(id, enabled); return null;",
                          ["id": chromiumID, "enabled": enabled])
    }

    func setSiteAccess(_ patterns: [String], chromiumID: String) async throws {
        // Withholding every site first, then granting each pattern, leaves exactly the granted ones.
        _ = try await run("""
            const info = await chrome.developerPrivate.getExtensionInfo(id);
            if (!info.runtimeHostPermissions) return null;
            if (patterns.some(pattern => pattern === '<all_urls>' || pattern === '*://*/*')) {
              await chrome.developerPrivate.updateExtensionConfiguration({extensionId: id, hostAccess: 'ON_ALL_SITES'});
              return null;
            }
            await chrome.developerPrivate.updateExtensionConfiguration({extensionId: id, hostAccess: 'ON_CLICK'});
            for (const pattern of patterns) await chrome.developerPrivate.addHostPermission(id, pattern);
            return null;
            """, ["id": chromiumID, "patterns": patterns])
    }

    func uninstall(chromiumID: String) async throws {
        // Chromium asks the person to confirm any uninstall chrome://extensions requests, in a dialog a hidden page
        // never shows, so the call would never return. An extension removing itself needs no confirmation, so Loon
        // opens the page it wrote into the loaded copy (ChromiumBridgePackage.removePage), which does that.
        let enabled = try await run("try { return (await chrome.management.get(id)).enabled; } catch (error) { return null; }",
                                    ["id": chromiumID]) as? Bool
        guard let enabled else { return }
        if !enabled {
            // Its pages open only while it is on. With every site withheld first, none of its scripts reaches a page
            // in the moment before it is gone.
            try await setSiteAccess([], chromiumID: chromiumID)
            try await setEnabled(true, chromiumID: chromiumID)
        }
        do {
            try await removeItself(chromiumID)
        } catch {
            // Loon lists it off, so it must not stay on in Chromium when the removal fails.
            if !enabled { try? await setEnabled(false, chromiumID: chromiumID) }
            throw error
        }
    }

    /// Opens the extension's own remove page and returns once Chromium reports it gone.
    private func removeItself(_ chromiumID: String) async throws {
        // The listener is in place before the page opens, so the removal cannot be missed.
        _ = try await run("""
            globalThis.loonRemovals = globalThis.loonRemovals || {};
            globalThis.loonRemovals[id] = new Promise(resolve => {
              const timer = setTimeout(() => resolve(false), 10000);
              chrome.management.onUninstalled.addListener(function heard(removed) {
                if (removed !== id) return;
                chrome.management.onUninstalled.removeListener(heard);
                clearTimeout(timer);
                resolve(true);
              });
            });
            return null;
            """, ["id": chromiumID])
        guard let context = context() else { throw ChromiumExtensionError.engineUnavailable }
        let page = ChromiumServicePage()
        let url = "chrome-extension://\(chromiumID)/\(ChromiumBridgePackage.folderName)/\(ChromiumBridgePackage.removePage)"
        // A plain page in a window off every screen, as the bridge page is, rather than a hidden Chrome-style
        // window: when the extension goes, Chromium turns a Chrome-style window's only tab showing its page into the
        // New Tab Page, which asks www.google.com for its doodle, account bar and suggestions.
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 200, height: 200), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        guard let view = window.contentView,
              let browser = LCBrowser(context: context, parentView: view, url: url, delegate: page) else {
            throw ChromiumExtensionError.engineUnavailable
        }
        page.attach(browser)
        defer { if page.isLive { page.browser?.close() }; withExtendedLifetime(window) {} }
        let removed = try await run("const removed = await globalThis.loonRemovals[id]; delete globalThis.loonRemovals[id]; return removed;",
                                    ["id": chromiumID]) as? Bool
        guard removed == true else { throw ChromiumExtensionError.engineRefused("Chromium did not remove it") }
    }

    func loadedExtensions() async throws -> [ChromiumLoadedExtension] {
        let list = try await run("return (await chrome.management.getAll()).map(item => [item.id, item.enabled]);") as? [[Any]] ?? []
        return list.compactMap { item in
            guard let id = item.first as? String, id != ChromiumBridgePackage.bridgeExtensionID else { return nil }
            return ChromiumLoadedExtension(id: id, isEnabled: item.last as? Bool ?? false)
        }
    }

    /// Loads Loon's bridge extension when Chromium does not have it turned on.
    func ensureBridgeExtension() async throws {
        let id = ChromiumBridgePackage.bridgeExtensionID
        let state = try await run("""
            try { return (await chrome.management.get(id)).enabled; } catch (error) { return null; }
            """, ["id": id]) as? Bool
        if state == true { return }
        if state == false {
            try await setEnabled(true, chromiumID: id)
            return
        }
        try ChromiumBridgePackage.writeBridgeExtension(to: bridgeFolder)
        _ = try await loadUnpacked(bridgeFolder)
    }

    func close() {
        idleClose?.cancel()
        opening?.cancel()
        opening = nil
        page?.browser?.close()
        page = nil
    }

    // MARK: Private

    private func loadUnpacked(_ folder: URL) async throws -> String {
        let expected = try ChromiumBridgePackage.chromiumID(forUnpackedFolder: folder)
        guard let real = realpath(folder.path, nil) else { throw CocoaError(.fileNoSuchFile) }
        chosenFolder = String(cString: real)
        free(real)
        defer { chosenFolder = nil }
        let problem = try await run("""
            const problem = await chrome.developerPrivate.loadUnpacked({failQuietly: true, populateError: true});
            return problem ? (problem.error || 'Chromium refused it') : null;
            """)
        if let problem = problem as? String { throw ChromiumExtensionError.engineRefused(problem) }
        let found = try await run("try { await chrome.management.get(id); return true; } catch (error) { return false; }",
                                  ["id": expected]) as? Bool
        guard found == true else { throw ChromiumExtensionError.engineRefused("Chromium did not list it after loading") }
        return expected
    }

    private func run(_ body: String, _ arguments: [String: Any] = [:]) async throws -> Any? {
        let page = try await openPage()
        defer { scheduleClose() }
        return try await page.evaluate(body, arguments: arguments)
    }

    private func openPage() async throws -> ChromiumServicePage {
        idleClose?.cancel()
        if let page, page.isLive { return page }
        if let opening { return try await opening.value }
        let task = Task { @MainActor [weak self] () throws -> ChromiumServicePage in
            guard let self, let context = self.context() else { throw ChromiumExtensionError.engineUnavailable }
            let page = ChromiumServicePage()
            page.openPanelAnswer = { [weak self] in self?.chosenFolder.map { [$0] } }
            page.onClose = { [weak self, weak page] in if self?.page === page { self?.page = nil } }
            guard let browser = LCBrowser(hiddenWith: context, url: "chrome://extensions", delegate: page) else {
                throw ChromiumExtensionError.engineUnavailable
            }
            page.attach(browser)
            do {
                try await page.waitUntilLoaded()
                _ = try await page.evaluate("await chrome.developerPrivate.updateProfileConfiguration({inDeveloperMode: true}); return null;")
            } catch {
                // The next try opens a page of its own, so this one would stay open and hidden until Loon quits.
                page.browser?.close()
                throw error
            }
            return page
        }
        opening = task
        defer { opening = nil }
        let page = try await task.value
        self.page = page
        return page
    }

    private func scheduleClose() {
        idleClose?.cancel()
        idleClose = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.idleSeconds))
            guard !Task.isCancelled, let self else { return }
            self.page?.browser?.close()
            self.page = nil
        }
    }
}
