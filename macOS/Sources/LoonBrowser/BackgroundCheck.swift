// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import Network
import WebKit

/// `Loon --background-check`: launches the real browser hidden (activation policy prohibited,
/// windows never ordered in) on the library in `--data-dir`, opens the given pages as tabs (or
/// restores the saved selection when none are given), and writes a JSON receipt of what the
/// shell shows: the sidebar rows, the space's customization, the pages and any extensions.
/// Page questions are refused automatically. Exit code 0 means every shown page committed
/// without a load error or crash.
@MainActor
final class BackgroundCheck: NSObject, NSApplicationDelegate {
    let options: LaunchOptions
    private(set) var exitCode: Int32 = 1
    private var browser: BrowserApplication?
    /// The run's own app icon: the options' choice, date and region, never the person's preference.
    private let appIcon: AppIconController
    /// What a held check acts on when signalled: its window and the tabs it opened, in order.
    private var window: BrowserWindowController?
    private var opened: [NodeID] = []
    private var signalSources: [DispatchSourceSignal] = []

    init(options: LaunchOptions) {
        self.options = options
        appIcon = AppIconController(hiddenRun: options)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            await run()
            if options.holdAfterCheck {
                // Stay up, still hidden, until the caller kills the process (crash-durability checks).
                FileHandle.standardError.write(Data("Loon: holding after background check\n".utf8))
                listenForHeldCommands()
                return
            }
            NSApp.stop(nil)
            // `stop` only takes effect after an event; post one so `run()` returns.
            NSApp.postEvent(NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                               timestamp: 0, windowNumber: 0, context: nil, subtype: 0,
                                               data1: 0, data2: 0)!, atStart: false)
        }
    }

    /// While held, SIGUSR1 shows each opened tab after the first once in order and then the first again, and SIGUSR2 closes every
    /// opened tab but the first, so a benchmark can time tab switches and see what closing gives back. Each ends with a
    /// FlowTrace event (CheckSwitchedAll, CheckClosedToOne), which is how the caller knows it is done.
    private func listenForHeldCommands() {
        for number in [SIGUSR1, SIGUSR2] {
            // The default action of both signals ends the process; the source needs it ignored to see them.
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let window = self.window else { return }
                    Task { @MainActor in
                        if number == SIGUSR1 {
                            await self.switchThroughTabs(in: window)
                        } else {
                            await self.closeAllButFirst(in: window)
                        }
                    }
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func switchThroughTabs(in window: BrowserWindowController) async {
        let open = opened.filter { browser?.state.nodes[$0] != nil }
        // The first is already shown, so each step is a real switch.
        for id in open.dropFirst() + open.prefix(1) {
            window.select(node: id)
            // A turn of the run loop between switches lets WebKit and the layout catch up, as between clicks.
            try? await Task.sleep(for: .milliseconds(300))
        }
        FlowTrace.event("CheckSwitchedAll")
    }

    private func closeAllButFirst(in window: BrowserWindowController) async {
        guard let first = opened.first else { return }
        window.select(node: first)
        for id in opened.dropFirst() where browser?.state.nodes[id] != nil { window.closeNode(id) }
        opened = [first]
        FlowTrace.event("CheckClosedToOne")
    }

    /// Waits, up to 15 minutes, for every shown page to match `selector` with text, and returns that text (nil where
    /// it never did). Long enough for a full Speedometer run on a busy Mac.
    private static func awaitElement(_ selector: String, in tabs: [BrowserTab]) async -> [String?] {
        let deadline = Date().addingTimeInterval(15 * 60)
        var texts = [String?](repeating: nil, count: tabs.count)
        while Date() < deadline {
            for (index, tab) in tabs.enumerated() where texts[index] == nil {
                let text = try? await tab.webView?.callAsyncJavaScript(
                    "const e = document.querySelector(selector); return e ? e.textContent.trim() : ''",
                    arguments: ["selector": selector], contentWorld: .page) as? String
                if let text, !text.isEmpty { texts[index] = text }
            }
            if !texts.contains(nil) { break }
            try? await Task.sleep(for: .seconds(1))
        }
        return texts
    }

    /// The `--check-proxy` route: an HTTP CONNECT proxy on this Mac's loopback port.
    nonisolated static func proxy(port: UInt16) -> ProxyConfiguration? {
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else { return nil }
        var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: endpointPort))
        // An unreachable or refusing proxy fails the request rather than letting it go out directly.
        proxy.allowFailover = false
        return proxy
    }

    /// Hands the profile's page requests and its shell icon reads to `proxy`. macOS still sends loopback
    /// destinations around it, and WebKit's helper processes connect on their own, so this audits what
    /// reaches the proxy rather than containing the check. `anchors` are for tests' local HTTPS hosts only.
    static func route(_ context: BrowserContext, through proxy: ProxyConfiguration, anchors: [SecCertificate] = []) {
        context.profile.dataStore.proxyConfigurations = [proxy]
        context.favoriteIcons.fetcher = SiteIconFetcher(anchors: anchors, proxy: proxy)
    }

    /// Opens the find bar on the shown page, searches for `query` and reports what the page selected.
    private static func runFind(_ query: String, in window: BrowserWindowController) async -> [String: Any] {
        window.findInPage(nil)
        window.content.findBar.query = query
        window.content.findNext()
        try? await Task.sleep(for: .milliseconds(800))
        let selected = try? await window.selectedTab?.webView?.callAsyncJavaScript(
            "return getSelection().toString()", contentWorld: .page) as? String
        return ["open": window.content.isFindOpen, "query": query, "noMatches": window.content.findBar.statusLabel.stringValue == "No matches",
                "selection": selected ?? NSNull()]
    }

    private func run() async {
        var receipt: [String: Any] = [
            "activationPolicy": NSApp.activationPolicy() == .prohibited ? "prohibited" : "other",
            "pid": ProcessInfo.processInfo.processIdentifier,
        ]
        var profileIDs: [UUID] = []
        do {
            let browser = try BrowserApplication(dataDirectory: options.dataDirectory,
                                                 earlierLibraries: options.earlierLibraries,
                                                 identifierMove: options.identifierMove,
                                                 downloadsDirectory: options.downloadsDirectory,
                                                 searchTemplateOverride: options.searchTemplate,
                                                 promptPolicy: .denyAll, hidden: true,
                                                 // A check that keeps its profile keeps what its extensions saved,
                                                 // so a later check of the same library can read it.
                                                 persistsExtensionStorage: !options.discardProfileAfterCheck)
            self.browser = browser
            let profile = browser.state.selectedProfile.id
            if let port = options.checkProxyPort, let proxy = Self.proxy(port: port) {
                // Before any page or extension of the profile exists, so none of its requests is made before
                // the proxy is set.
                Self.route(browser.requireContext(for: profile), through: proxy)
            }
            if let package = options.checkExtension {
                receipt["installedExtension"] = await installForCheck(package, in: browser.requireContext(for: profile))
            }
            _ = browser.requireContext(for: profile)
            await browser.extensionRestores[profile]?.value

            // Settled before the window opens, so its empty page shows the run's icon from the start. A wait after
            // the window would let an empty window's launcher, which opens on the next turn of the main loop, open
            // before the screenshot and cover the page.
            appIcon.start()
            await appIcon.settle()
            let window = browser.openWindow(urls: options.startURLs, stagedRestore: true)
            self.window = window
            var shown: [BrowserTab] = []
            if options.startURLs.isEmpty {
                // A restored split view shows both of its pages.
                shown = window.pageArea.panes.compactMap(\.shownTab)
                if shown.isEmpty, let tab = window.selectedTab { shown = [tab] }
            } else {
                let opened = browser.state.children(of: .temporary(window.spaceID)).prefix(options.startURLs.count).map(\.id)
                self.opened = opened
                // One at a time, in order, so a page can rely on what an earlier one stored.
                for id in opened {
                    window.select(node: id)
                    if let tab = window.selectedTab {
                        shown.append(tab)
                        await waitUntilSettled(tab, timeout: 20)
                    }
                }
                if let first = opened.first { window.select(node: first) }
                if options.splitView, opened.count >= 2 {
                    // The first page with the next ones beside it, up to four.
                    for other in opened.dropFirst().prefix(SplitView.maximumPages - 1) {
                        window.select(node: opened[0])
                        window.openSplitView(with: other)
                    }
                    window.select(node: opened[0])
                }
            }
            for tab in shown { await waitUntilSettled(tab, timeout: 20) }
            // A page looks for its icon once its head is parsed; the rows and screenshot should show where that ended.
            let iconDeadline = Date().addingTimeInterval(10)
            while browser.iconLooksUnderWay > 0, Date() < iconDeadline { try? await Task.sleep(for: .milliseconds(50)) }
            func documents() -> [Int?] {
                shown.map { $0.finishedDocument == $0.committedNavigationCount && !$0.isLoading ? $0.committedNavigationCount : nil }
            }
            let settledDocuments = documents()
            let looksAtSettle = (underWay: browser.iconLooksUnderWay, started: browser.iconLooksStarted)
            // Deleted profiles whose data this launch is removing: report how that ended.
            await browser.waitForProfileRemovals()
            receipt["pendingProfileRemovals"] = browser.store.pendingProfileRemovals.map(\.description).sorted()
            receipt["profileRemovalFailures"] = Dictionary(uniqueKeysWithValues: browser.profileRemovalFailures.map { ($0.key.description, $0.value) })
            // A page that became a download is done only once the file has landed.
            let deadline = Date().addingTimeInterval(20)
            while browser.downloads.items.contains(where: { $0.state == .inProgress }), Date() < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            // Let content scripts and extension messaging settle before reading page markers.
            if options.checkExtension != nil { try? await Task.sleep(for: .seconds(1)) }
            browser.flushSessionSaves()

            if let selector = options.awaitElement {
                receipt["awaited"] = await Self.awaitElement(selector, in: shown).map { $0 ?? NSNull() as Any }
            }
            var tabs: [[String: Any]] = []
            for tab in shown { tabs.append(await Self.describe(tab)) }
            receipt["tabs"] = tabs
            receipt["sidebar"] = window.sidebar.rowSummaries()
            let space = window.space
            receipt["space"] = [
                "name": space.name, "icon": space.icon ?? NSNull(),
                "accent": Self.hex(space.settings.accent), "tint": Self.hex(space.settings.tint),
                "sidebarWidthSetting": browser.state.sidebar.width,
                "sidebarWidthShown": window.sidebarWidth,
                "compactMode": browser.state.sidebar.isCompact,
            ] as [String: Any]
            receipt["splitView"] = Self.describeSplit(in: window)
            receipt["selectedNode"] = window.selectedNodeID?.description ?? NSNull()
            receipt["selectedTitle"] = window.selectedNodeID.flatMap { browser.state.nodes[$0]?.displayTitle } ?? NSNull()
            receipt["profiles"] = browser.state.orderedProfiles.map(\.name)
            receipt["spaces"] = browser.state.spaces(in: profile).map(\.name)
            receipt["extensions"] = (browser.requireContext(for: profile).profile.extensions?.installedExtensions ?? []).map {
                ["name": $0.displayName, "enabled": $0.isEnabled, "loaded": $0.isLoaded,
                 "loadError": $0.loadError ?? NSNull()] as [String: Any]
            }
            if let query = options.commandBarQuery {
                // A window with no tab has opened its launcher already.
                if window.commandBar?.isOpen != true { window.showCommandBar(nil) }
                window.commandBar?.setQuery(query)
                receipt["commandBar"] = window.commandBar?.summary()
            }
            if let query = options.findQuery {
                receipt["find"] = await Self.runFind(query, in: window)
            }
            receipt["windowVisible"] = window.window?.isVisible ?? false
            receipt["appActive"] = NSApp.isActive
            receipt["dockIconShown"] = NSApp.activationPolicy() == .regular
            receipt["appIcon"] = Self.describeAppIcon(appIcon)
            receipt["profileIdentifier"] = profile.description
            receipt["sameDataStoreForAllTabs"] = shown.allSatisfy {
                $0.webView?.configuration.websiteDataStore === browser.requireContext(for: profile).profile.dataStore
            }
            profileIDs = browser.state.orderedProfiles.map(\.id.rawValue)

            if let screenshot = options.screenshot {
                let data = try await WindowSnapshot.png(of: window)
                try FileManager.default.createDirectory(at: screenshot.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try data.write(to: screenshot)
                receipt["screenshot"] = screenshot.path(percentEncoded: false)
            }
            // After the main screenshot: opening the Library closes the launcher, which that picture shows. The
            // Library on Archived Tabs, as History > Show Library opens it, then back to the tabs.
            receipt["libraryVisible"] = false
            window.showLibrary(nil)
            if let library = window.shelf {
                receipt["library"] = library.archiveSummary()
                if let screenshot = options.libraryScreenshot {
                    try FileManager.default.createDirectory(at: screenshot.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try await WindowSnapshot.png(of: window).write(to: screenshot)
                    receipt["libraryScreenshot"] = screenshot.path(percentEncoded: false)
                }
                receipt["libraryVisible"] = library.isOpen && window.window?.isVisible == true
                library.close(restoringFocus: true)
            }
            // The rows, icons and screenshot describe one set of documents only if every shown page had
            // finished its document at the wait, still shows that document, and no icon look ran or began
            // in between: a replacement that loads and looks entirely inside the capture starts a look.
            receipt["iconsSettled"] = looksAtSettle.underWay == 0 && browser.iconLooksUnderWay == 0
                && browser.iconLooksStarted == looksAtSettle.started
                && !settledDocuments.contains(nil) && documents() == settledDocuments

            let healthy = shown.allSatisfy {
                $0.pageError == nil && !$0.isCrashed && $0.committedNavigationCount > 0 && !$0.isLoading
            }
            let expectsPage = !options.startURLs.isEmpty || window.selectedNodeID != nil
            receipt["ok"] = healthy && (!shown.isEmpty || !expectsPage) && receipt["windowVisible"] as? Bool == false
                && receipt["libraryVisible"] as? Bool == false
            exitCode = receipt["ok"] as? Bool == true ? 0 : 1
            if !options.holdAfterCheck { browser.shutDown() }
        } catch {
            receipt["ok"] = false
            receipt["failure"] = BrowserApplication.describe(error, context: browser == nil ? .open : .edit)
        }

        if options.discardProfileAfterCheck, !options.holdAfterCheck {
            // WebKit releases a store shortly after its last web view goes away; retry briefly.
            self.browser = nil
            var failures: [String] = []
            for id in profileIDs {
                var lastError: Error?
                for _ in 0..<20 {
                    try? await Task.sleep(for: .milliseconds(250))
                    do {
                        try await BrowserProfile.removeStorage(identifier: id)
                        lastError = nil
                        break
                    } catch {
                        lastError = error
                    }
                }
                if let lastError { failures.append("\(id): \(lastError)") }
            }
            receipt["profileDiscarded"] = failures.isEmpty ? true : failures.joined(separator: "; ") as Any
        }

        do {
            let data = try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
            try FileManager.default.createDirectory(at: options.backgroundCheckReceipt!.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: options.backgroundCheckReceipt!, options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("Loon: could not write receipt: \(error)\n".utf8))
            exitCode = 1
        }
    }

    /// Installs a synthetic test extension, grants what its manifest asks for that WebKit
    /// recognizes, and turns it on. Only reachable from a background check on its own data dir.
    private func installForCheck(_ package: URL, in context: BrowserContext) async -> [String: Any] {
        guard let host = context.profile.extensions else {
            return ["error": context.profile.extensionError ?? "no extension host"]
        }
        do {
            let installed = try await host.install(from: package)
            let report = try await host.capabilityReport(for: installed.id)
            for permission in report.permissions where permission.support == .recognized && permission.requirement == .required {
                try await host.setPermission(permission.name, .grant(), for: installed.id)
            }
            for access in report.hostAccess where access.support == .recognized && access.requirement == .required {
                try await host.setHostAccess(access.pattern, .grant(), for: installed.id)
            }
            try await host.enable(installed.id)
            let after = host.installedExtension(installed.id)
            return ["name": installed.displayName, "loaded": after?.isLoaded ?? false,
                    "loadError": after?.loadError ?? NSNull(), "unsupported": report.unsupportedRequests]
        } catch {
            return ["error": error.localizedDescription]
        }
    }

    /// The split view on screen: its pages in order with each pane's frame, which one has the keyboard and
    /// the shares (and, as before, the first and last pages' titles, widths and the first's share); null
    /// when the window shows one page.
    static func describeSplit(in window: BrowserWindowController) -> Any {
        guard let split = window.shownSplit, let trailing = window.pageArea.panes.last else { return NSNull() }
        let state = window.application.state
        let panes = window.pageArea.panes
        return [
            "leadingTitle": state.nodes[split.leading]?.displayTitle ?? "",
            "trailingTitle": state.nodes[split.trailing]?.displayTitle ?? "",
            "focused": window.selectedNodeID == split.leading ? "leading" : window.selectedNodeID == split.trailing ? "trailing" : "other",
            "leadingFraction": split.leadingFraction,
            "leadingWidth": window.content.view.frame.width,
            "trailingWidth": trailing.view.frame.width,
            "pages": zip(split.members, panes).map { id, pane in
                ["title": state.nodes[id]?.displayTitle ?? "", "focused": window.selectedNodeID == id,
                 "frame": NSStringFromRect(pane.view.frame)] as [String: Any]
            },
            "widths": split.widths,
            "topShare": split.topShare,
        ] as [String: Any]
    }

    private static func describe(_ tab: BrowserTab) async -> [String: Any] {
        var entry: [String: Any] = [
            "title": tab.title,
            "url": tab.url?.absoluteString ?? NSNull(),
            "address": tab.addressDisplay.text,
            "security": "\(tab.addressDisplay.security)",
            "loading": tab.isLoading,
            "crashed": tab.isCrashed,
            "committedNavigations": tab.committedNavigationCount,
            "canGoBack": tab.canGoBack,
            "siteIcon": tab.context.favoriteIcons.image(for: tab.committedURL) != nil,
        ]
        if case .navigationFailed(let url, let code, let domain, let description) = tab.pageError {
            entry["error"] = ["url": url?.absoluteString ?? NSNull(), "code": code, "domain": domain,
                              "description": description]
        }
        // Data attributes pages and content scripts put on the root element.
        if let webView = tab.webView,
           let markers = try? await webView.callAsyncJavaScript("return JSON.stringify(document.documentElement.dataset)",
                                                                contentWorld: .page) as? String {
            entry["pageMarkers"] = (try? JSONSerialization.jsonObject(with: Data(markers.utf8))) ?? markers
        }
        return entry
    }

    /// The icon file the bundle names and whether the running app finds it in its bundle; then the app
    /// icon choice, the icon it resolves to, whether the region counts as the Southern Hemisphere, and
    /// whether that icon's bundled artwork was found and shown in place of the bundle's icon.
    static func describeAppIcon(_ appIcon: AppIconController) -> [String: Any] {
        let file = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String
        let resource = file.flatMap { Bundle.main.url(forResource: $0, withExtension: "icns") }
        return ["file": file ?? NSNull(), "resource": resource?.lastPathComponent ?? NSNull(),
                "choice": appIcon.choice.stored, "icon": appIcon.icon.id, "southern": appIcon.isSouthern,
                "applied": appIcon.shownIcon == appIcon.icon]
    }

    static func hex(_ color: RGBAColor) -> String {
        func byte(_ v: Double) -> String { String(format: "%02x", Int((v * 255).rounded())) }
        return "#" + byte(color.red) + byte(color.green) + byte(color.blue) + byte(color.alpha)
    }

    private func waitUntilSettled(_ tab: BrowserTab, timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        // Wait for the load to start, then to finish (or fail).
        while Date() < deadline {
            // A tab whose navigation became a download closes: that is as settled as it gets.
            if tab.isClosed { return }
            let started = tab.committedNavigationCount > 0 || tab.pageError != nil || tab.isCrashed
            if started && !tab.isLoading {
                // WebKit can end a fresh page process's load before it hands over the page's title, by tens of
                // milliseconds, so a receipt read at once named no title. A page may have none, so this waits a
                // second at most.
                let titleDeadline = min(deadline, Date().addingTimeInterval(1))
                while tab.title.isEmpty, tab.pageError == nil, !tab.isClosed, Date() < titleDeadline {
                    try? await Task.sleep(for: .milliseconds(20))
                }
                return
            }
            // A kept tab or web app whose first navigation became a download stays open on the neutral
            // page with no address in its row, as does a blank tab: nothing will load, so there is no
            // load to wait for. The receipt still reports that no page committed.
            if !started, !tab.isLoading, let node = browser?.state.nodes[tab.nodeID], BrowserTab.isBlankURL(node.url) {
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}
