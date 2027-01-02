// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonChromium
import LoonCore
import LoonExtensions

/// The shell side of a Chromium profile's extensions: it keeps the bridge page open while any extension runs and
/// answers through it what the extensions ask of `chrome.tabs`, `chrome.windows` and `chrome.action` from Loon's own
/// windows and tabs, tells them of tab and window changes, and shows their toolbar popups.
@MainActor
final class ChromiumExtensionCoordinator {
    /// Weak: a bridge request or tab event under way when the application shuts down outlives it, and then finds it
    /// gone rather than reading a freed object.
    private weak var application: BrowserApplication?
    let profileID: ProfileID
    let host: ChromiumExtensionHost
    let manager: ChromiumExtensionManager

    private var bridge: ChromiumServicePage?
    private var bridgeWindow: NSWindow?
    private var startingBridge: Task<Void, Error>?
    /// Each Loon window's id as extensions see it.
    private var windowIDs: [ObjectIdentifier: Int] = [:]
    private var nextWindowID = 1
    /// Chromium's tab id for each page, found once: it never changes for a page's life.
    private var chromiumTabIDs: [ObjectIdentifier: Int] = [:]
    /// Ids for tabs that have no Chromium page yet, which Chromium's own tab APIs do not know.
    private var pagelessTabIDs: [NodeID: Int] = [:]
    private var nextPagelessTabID = 1 << 30
    private struct TabSeen: Equatable {
        var url: URL?
        var title: String
        var loading: Bool
    }
    /// What extensions last heard of each tab.
    private var lastSeen: [NodeID: TabSeen] = [:]
    /// The events each extension, by Chromium id, has added a listener for, as its shim reports them.
    private var listening: [String: Set<String>] = [:]
    /// Each extension's toolbar button state, by Chromium id.
    private(set) var actions: [String: ChromiumActionState] = [:]
    /// The popup shown, if any.
    private(set) var presentedPopup: (id: ExtensionID, page: ChromiumServicePage)?
    /// The tab the shown popup acts on.
    private weak var presentedPopupTab: BrowserTab?
    /// The permission question up now, which the next one waits for.
    private var asking: Task<Void, Never>?
    private var popover: NSPopover?
    private var popupWindow: NSWindow?

    init(application: BrowserApplication, profileID: ProfileID, host: ChromiumExtensionHost, manager: ChromiumExtensionManager) {
        self.application = application
        self.profileID = profileID
        self.host = host
        self.manager = manager
        host.onChange = { [weak self] in self?.extensionsChanged() }
        host.permissionPrompt = { [weak application] request in
            application?.askForExtensionAccess(request) ?? .denyAll
        }
    }

    /// Runs whenever the set of running extensions may have changed.
    private func extensionsChanged() {
        let running = Set(host.installedExtensions.filter(\.isLoaded).compactMap { host.chromiumID($0.id) })
        actions = actions.filter { running.contains($0.key) }
        listening = listening.filter { running.contains($0.key) }
        if running.isEmpty {
            stopBridge()
        } else {
            Task { try? await self.startBridge() }
        }
        application?.extensionsDidChange(in: profileID)
    }

    /// Brings Chromium's list in line with Loon's when the profile starts, if it has extensions turned on.
    func restore() async {
        await holding?.value
        holding = nil
        guard host.installedExtensions.contains(where: \.isEnabled) else { return }
        await host.restore()
    }

    /// Safe mode: turns off in Chromium each extension Chromium started with the engine, leaving Loon's list as it
    /// is, so `restore` turns them back on. Returns the work, which the profile's pages wait for before loading;
    /// nil when nothing needs turning off.
    @discardableResult
    func holdBack() -> Task<Void, Never>? {
        let running = host.installedExtensions.filter(\.isEnabled).compactMap { host.chromiumID($0.id) }
        guard !running.isEmpty else { return nil }
        let task = Task { [manager] in
            for chromiumID in running { try? await manager.setEnabled(false, chromiumID: chromiumID) }
        }
        holding = task
        return task
    }
    private var holding: Task<Void, Never>?

    func close() {
        stopBridge()
        dismissPopup()
        manager.close()
    }

    // MARK: The bridge page

    /// Opens the bridge page and starts answering it, once the bridge extension runs.
    func startBridge() async throws {
        if bridge?.isLive == true { return }
        if let startingBridge { return try await startingBridge.value }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            try await self.manager.ensureBridgeExtension()
            guard let context = self.manager.context() else { throw ChromiumExtensionError.engineUnavailable }
            let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 200, height: 200), styleMask: [.borderless],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let page = ChromiumServicePage()
            page.onClose = { [weak self, weak page] in
                guard let self, self.bridge === page else { return }
                self.bridge = nil
                // Extensions keep asking while they run, so a bridge page that closed or crashed opens again.
                if self.host.installedExtensions.contains(where: \.isLoaded) { Task { try? await self.startBridge() } }
            }
            let url = "chrome-extension://\(ChromiumBridgePackage.bridgeExtensionID)/\(ChromiumBridgePackage.bridgePage)"
            guard let view = window.contentView,
                  let browser = LCBrowser(context: context, parentView: view, url: url, delegate: page) else {
                throw ChromiumExtensionError.engineUnavailable
            }
            page.attach(browser)
            self.bridgeWindow = window
            self.bridge = page
            // No limit: nobody is shown this wait, and giving up on a slow page would leave it open with no one
            // answering, while extensions' requests already wait in it.
            try await page.waitUntilLoaded(seconds: nil)
            Task { await self.answer(page) }
        }
        startingBridge = task
        defer { startingBridge = nil }
        try await task.value
    }

    private func stopBridge() {
        bridge?.browser?.close()
        bridge = nil
        bridgeWindow = nil
    }

    /// Takes the bridge page's requests as they come and answers each.
    private func answer(_ page: ChromiumServicePage) async {
        while page === bridge, page.isLive {
            guard let requests = try? await page.evaluate("return await loonNext();") as? [[String: Any]] else { break }
            for request in requests {
                Task { await self.answer(request, on: page) }
            }
        }
    }

    private func answer(_ request: [String: Any], on page: ChromiumServicePage) async {
        guard let id = request["id"] as? Int else { return }
        var reply: [String: Any]
        do {
            reply = ["result": try await handle(ChromiumBridgeRequest(request)) ?? NSNull()]
        } catch {
            reply = ["error": error.localizedDescription]
        }
        _ = try? await page.evaluate("loonReply(id, reply); return null;", arguments: ["id": id, "reply": reply])
    }

    /// Whether the extension, by Chromium id, has a listener for the event. An event sent before its listener
    /// registers is lost, as in Chrome.
    func listens(_ chromiumID: String, to event: String) -> Bool {
        listening[chromiumID]?.contains(event) == true
    }

    /// Sends an event to each running extension that listens for it, which the shim hands to the extension's
    /// listeners. Each delivery wakes the extension's worker, so one that does not listen is not sent it.
    private func send(_ event: String, _ arguments: (String) -> [Any]?) {
        guard let bridge, bridge.isLive else { return }
        for installed in host.installedExtensions where installed.isLoaded {
            guard let chromiumID = host.chromiumID(installed.id), listening[chromiumID]?.contains(event) == true,
                  let args = arguments(chromiumID) else { continue }
            Task { _ = try? await bridge.evaluate("return await loonSend(extension, event, args);",
                                                  arguments: ["extension": chromiumID, "event": event, "args": args]) }
        }
    }

    // MARK: Requests

    private func handle(_ request: ChromiumBridgeRequest) async throws -> Any? {
        let world = try await snapshot()
        let args = request.args
        func tab(_ index: Int) throws -> BridgeTab {
            let id = args[safe: index] as? Int
            if let id, let tab = world.tabs.first(where: { $0.id == id }) { return tab }
            if id == nil, let tab = world.activeTab(in: world.currentWindow) { return tab }
            throw ChromiumExtensionError.engineRefused("No tab with id: \(id.map(String.init) ?? "none").")
        }
        func window(_ id: Int?) throws -> BridgeWindow {
            if id == nil || id == -2, let current = world.currentWindow { return current }
            if let window = world.windows.first(where: { $0.id == id }) { return window }
            throw ChromiumExtensionError.engineRefused("No window with id: \(id.map(String.init) ?? "none").")
        }
        let visible = visibility(for: request.sender)
        switch request.method {
        case "tabs.query":
            let info = args[safe: 0] as? [String: Any] ?? [:]
            return world.tabs.filter { world.matches($0, info, visible: visible) }.map { world.object($0, visible: visible) }
        case "tabs.get":
            return world.object(try tab(0), visible: visible)
        case "tabs.getCurrent":
            return request.tab.flatMap { id in world.tabs.first { $0.id == id } }.map { world.object($0, visible: visible) }
        case "tabs.create":
            let properties = args[safe: 0] as? [String: Any] ?? [:]
            let target = try window(properties["windowId"] as? Int)
            let url = try (properties["url"] as? String).map { try resolve($0, for: request.sender) }
            guard let created = target.controller.newTab(url: url, activate: properties["active"] as? Bool ?? true,
                                                         index: properties["index"] as? Int) else {
                throw ChromiumExtensionError.engineRefused("Loon could not open the tab.")
            }
            _ = created.ensureWebView()
            if properties["pinned"] as? Bool == true { target.controller.toggleKeep(created.nodeID) }
            return try await object(for: created, visible: visible)
        case "tabs.update":
            let hasID = args.first is Int || args.first is NSNull
            let properties = args[safe: hasID ? 1 : 0] as? [String: Any] ?? [:]
            let target = try tab(hasID ? 0 : -1)
            if let address = properties["url"] as? String {
                target.tab.load(try resolve(address, for: request.sender))
            }
            if properties["active"] as? Bool == true || properties["highlighted"] as? Bool == true {
                target.window.controller.select(node: target.tab.nodeID)
            }
            if let pinned = properties["pinned"] as? Bool,
               try live().state.nodes[target.tab.nodeID]?.isKept != pinned {
                target.window.controller.toggleKeep(target.tab.nodeID)
            }
            return try await object(for: target.tab, visible: visible)
        case "tabs.remove":
            let ids = (args[safe: 0] as? [Int]) ?? (args[safe: 0] as? Int).map { [$0] } ?? []
            for id in ids {
                guard let found = world.tabs.first(where: { $0.id == id }) else {
                    throw ChromiumExtensionError.engineRefused("No tab with id: \(id).")
                }
                found.window.controller.closeNode(found.tab.nodeID)
            }
            return nil
        case "tabs.reload":
            try tab(args.first is Int ? 0 : -1).tab.reload()
            return nil
        case "tabs.goBack":
            try tab(args.first is Int ? 0 : -1).tab.goBack()
            return nil
        case "tabs.goForward":
            try tab(args.first is Int ? 0 : -1).tab.goForward()
            return nil
        case "tabs.duplicate":
            let source = try tab(0)
            guard let copy = source.window.controller.newTab(url: source.tab.url, activate: true, after: source.tab) else {
                throw ChromiumExtensionError.engineRefused("Loon could not open the tab.")
            }
            _ = copy.ensureWebView()
            return try await object(for: copy, visible: visible)
        case "windows.getAll":
            let populate = (args[safe: 0] as? [String: Any])?["populate"] as? Bool ?? false
            return world.windows.map { world.object($0, populate: populate, visible: visible) }
        case "windows.get", "windows.getCurrent", "windows.getLastFocused":
            let hasID = request.method == "windows.get"
            let populate = (args[safe: hasID ? 1 : 0] as? [String: Any])?["populate"] as? Bool ?? false
            let found = try window(hasID ? (args[safe: 0] as? Int ?? -3) : nil)
            return world.object(found, populate: populate, visible: visible)
        case "windows.create":
            let data = args[safe: 0] as? [String: Any] ?? [:]
            let urls = try ((data["url"] as? [String]) ?? (data["url"] as? String).map { [$0] } ?? [])
                .map { try resolve($0, for: request.sender) }
            let application = try live()
            let controller = application.openWindow(space: application.state.profiles[profileID]?.lastSelectedSpaceID)
            for (index, url) in urls.enumerated() {
                _ = controller.newTab(url: url, activate: index == 0)?.ensureWebView()
            }
            let after = try await snapshot()
            guard let created = after.windows.first(where: { $0.controller === controller }) else { return nil }
            return after.object(created, populate: true, visible: visible)
        case "windows.update":
            let found = try window(args[safe: 0] as? Int ?? -3)
            if (args[safe: 1] as? [String: Any])?["focused"] as? Bool == true, try live().isHidden == false {
                found.controller.showWindow(nil)
            }
            return world.object(found, populate: false, visible: visible)
        case "windows.remove":
            let found = try window(args[safe: 0] as? Int ?? -3)
            if let shown = found.controller.window, found.controller.windowShouldClose(shown) { shown.close() }
            return nil
        case "permissions.request":
            return try await requestPermissions(request)
        case "loon.listen":
            guard let event = args[safe: 0] as? String else { return nil }
            listening[request.sender, default: []].insert(event)
            return nil
        case let name where name.hasPrefix("action."):
            return try action(String(name.dropFirst(7)), args, extension: request.sender, world: world)
        default:
            throw ChromiumExtensionError.engineRefused("Loon does not offer \(request.method) to extensions.")
        }
    }

    /// An extension's `chrome.permissions.request`, which the shim sends here. Chrome asks only in answer to the
    /// person's click; Loon cannot see the click, so it asks only for one of the extension's own pages that the person
    /// has in front of them: its popup, shown now, or a page in one of Loon's tabs. Chromium gives any page a tab of
    /// its own, a hidden one included, so the tab must be one Loon knows. One question is up at a time.
    private func requestPermissions(_ request: ChromiumBridgeRequest) async throws -> Bool {
        guard let id = host.installedExtensions.first(where: { host.chromiumID($0.id) == request.sender })?.id else {
            throw ChromiumExtensionError.callRefused("No such extension.")
        }
        let ownPage = request.url.flatMap(URL.init(string:)).map { $0.scheme == "chrome-extension" && $0.host() == request.sender } ?? false
        let fromPopup = presentedPopup?.id == id
        let world = try await snapshot()
        let inLoonTab = request.tab.map { id in world.tabs.contains { $0.id == id } } ?? false
        guard ownPage, fromPopup || inLoonTab else {
            throw ChromiumExtensionError.callRefused("This function must be called during a user gesture")
        }
        let details = request.args.first as? [String: Any] ?? [:]
        let previous = asking
        let turn = Task<Bool, Error> { @MainActor in
            await previous?.value
            return try await self.host.requestPermissions(details["permissions"] as? [String] ?? [],
                                                          origins: details["origins"] as? [String] ?? [], for: id)
        }
        asking = Task { _ = try? await turn.value }
        let popupTab = fromPopup ? presentedPopupTab : nil
        let asked = Set(details["permissions"] as? [String] ?? [])
        let runsAgain = try host.capabilityReportNow(for: id).permissions
            .contains { asked.contains($0.name) && $0.requirement == .optional && $0.status != .granted }
        let allowed = try await turn.value
        // Chromium runs an extension again to give it an optional permission, which ends its popup's page before the
        // page hears the answer; the popup opens again for the same tab, so the person can go on there.
        if allowed, runsAgain, let popupTab, host.installedExtension(id)?.isLoaded == true {
            dismissPopup()
            showPopup(for: id, in: popupTab)
        }
        return allowed
    }

    private func action(_ name: String, _ args: [Any], extension chromiumID: String, world: BridgeWorld) throws -> Any? {
        let details = args[safe: 0] as? [String: Any] ?? [:]
        let tabID = details["tabId"] as? Int ?? (args[safe: 0] as? Int)
        var state = actions[chromiumID] ?? ChromiumActionState()
        // Only a setter redraws the toolbars: an extension may read its badge often.
        let changes = name.hasPrefix("set") || name == "enable" || name == "disable"
        defer {
            if changes {
                actions[chromiumID] = state
                application?.extensionsDidChange(in: profileID)
            }
        }
        switch name {
        case "setBadgeText": state.set(\.badgeText, details["text"] as? String, tab: tabID)
        case "setBadgeBackgroundColor": state.set(\.badgeColor, ChromiumActionState.color(details["color"]), tab: tabID)
        case "setBadgeTextColor": state.set(\.badgeTextColor, ChromiumActionState.color(details["color"]), tab: tabID)
        case "setTitle": state.set(\.title, details["title"] as? String, tab: tabID)
        case "setPopup": state.set(\.popup, details["popup"] as? String, tab: tabID)
        case "enable": state.set(\.enabled, true, tab: tabID)
        case "disable": state.set(\.enabled, false, tab: tabID)
        case "setIcon": state.set(\.icon, icon(details, extension: chromiumID), tab: tabID)
        case "getBadgeText": return state.value(\.badgeText, tab: tabID) ?? ""
        case "getTitle": return state.value(\.title, tab: tabID) ?? manifestAction(chromiumID)?["default_title"] as? String ?? ""
        case "getPopup":
            guard let popup = state.value(\.popup, tab: tabID) ?? manifestAction(chromiumID)?["default_popup"] as? String,
                  !popup.isEmpty else { return "" }
            return "chrome-extension://\(chromiumID)/\(popup.trimmingPrefix("/"))"
        case "getBadgeBackgroundColor", "getBadgeTextColor":
            let color = state.value(name == "getBadgeTextColor" ? \.badgeTextColor : \.badgeColor, tab: tabID)
                ?? (name == "getBadgeTextColor" ? .white : .systemRed)
            let rgb = color.usingColorSpace(.sRGB) ?? color
            return [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent].map { Int(($0 * 255).rounded()) }
        case "isEnabled": return state.value(\.enabled, tab: tabID) ?? true
        case "getUserSettings": return ["isOnToolbar": true]
        case "openPopup":
            guard let id = extensionID(chromiumID), let tab = world.activeTab(in: world.currentWindow) else {
                throw ChromiumExtensionError.engineRefused("There is no window to show the popup in.")
            }
            showPopup(for: id, in: tab.tab)
        default:
            throw ChromiumExtensionError.engineRefused("Loon does not offer action.\(name) to extensions.")
        }
        return nil
    }

    // MARK: The toolbar

    /// What the extension's toolbar button shows in `tab`, or nil when the extension has no button.
    func buttonState(for id: ExtensionID, in tab: BrowserTab?) -> ChromiumButton? {
        guard let chromiumID = host.chromiumID(id), let manifest = manifestAction(chromiumID) else { return nil }
        let state = actions[chromiumID] ?? ChromiumActionState()
        let tabID = tab.flatMap { tabID(of: $0) }
        let popup = state.value(\.popup, tab: tabID) ?? manifest["default_popup"] as? String ?? ""
        return ChromiumButton(
            title: state.value(\.title, tab: tabID) ?? manifest["default_title"] as? String ?? "",
            badgeText: state.value(\.badgeText, tab: tabID) ?? "",
            isEnabled: state.value(\.enabled, tab: tabID) ?? true,
            icon: state.value(\.icon, tab: tabID) ?? manifestIcon(id),
            popup: popup)
    }

    /// A click on the extension's toolbar button in `tab`: its popup, or `action.onClicked`.
    func performAction(for id: ExtensionID, in tab: BrowserTab) {
        guard let button = buttonState(for: id, in: tab), button.isEnabled, let chromiumID = host.chromiumID(id) else { return }
        if !button.popup.isEmpty {
            showPopup(for: id, in: tab)
            return
        }
        _ = Task {
            let world = try await snapshot()
            guard let found = world.tabs.first(where: { $0.tab === tab }) else { return }
            let visible = visibility(for: chromiumID)
            guard let bridge, bridge.isLive else { return }
            _ = try? await bridge.evaluate("return await loonSend(extension, event, args);", arguments: [
                "extension": chromiumID, "event": "action.onClicked", "args": [world.object(found, visible: visible)]])
        }
    }

    func showPopup(for id: ExtensionID, in tab: BrowserTab) {
        guard let application, let chromiumID = host.chromiumID(id), let context = manager.context(),
              let popup = buttonState(for: id, in: tab)?.popup, !popup.isEmpty else { return }
        dismissPopup()
        let url = "chrome-extension://\(chromiumID)/\(popup.trimmingPrefix("/"))"
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 260))
        let page = ChromiumServicePage()
        guard let browser = LCBrowser(context: context, parentView: container, url: url, delegate: page) else { return }
        page.attach(browser)
        page.onPageRequestsClose = { [weak self, weak page] in
            if self?.presentedPopup?.page === page { self?.dismissPopup() }
        }
        presentedPopup = (id, page)
        presentedPopupTab = tab
        let controller = NSViewController()
        controller.view = container
        let anchor = application.windows.lazy.filter { $0.profileID == self.profileID && $0.window?.isVisible == true }
            .compactMap { $0.content.extensionActions.anchor(for: id) }.first
        if !application.isHidden, let anchor {
            let popover = NSPopover()
            popover.behavior = .transient
            popover.contentViewController = controller
            self.popover = popover
            popover.show(from: anchor, opening: .below)
            NotificationCenter.default.addObserver(forName: NSPopover.didCloseNotification, object: popover, queue: .main) {
                [weak self, weak popover] _ in
                MainActor.assumeIsolated {
                    guard let self, let popover, self.popover === popover else { return }
                    self.popover = nil
                    self.presentedPopup?.page.browser?.close()
                    self.presentedPopup = nil
                }
            }
        } else {
            let window = popupWindow ?? NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 340, height: 260),
                                                 styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = controller
            popupWindow = window
        }
    }

    func dismissPopup() {
        let page = presentedPopup?.page
        presentedPopup = nil
        let popover = self.popover
        self.popover = nil
        popover?.close()
        page?.browser?.close()
        popupWindow?.contentViewController = nil
    }

    // MARK: Events

    func tabActivated(_ tab: BrowserTab) {
        guard bridge != nil else { return }
        // Read through a snapshot, which finds the page's Chromium tab id, so the id is the one tabs.query gives.
        _ = Task {
            try await waitForPage(of: tab)
            let world = try await snapshot()
            guard let found = world.tabs.first(where: { $0.tab === tab }) else { return }
            send("tabs.onActivated") { _ in [["tabId": found.id, "windowId": found.window.id]] }
        }
    }

    func tabChanged(_ tab: BrowserTab) {
        guard bridge != nil else { return }
        // Loon tells a tab's window of every change, progress included; extensions hear of address, title and
        // loading state.
        let seen = TabSeen(url: tab.url, title: tab.title, loading: tab.isLoading)
        guard lastSeen[tab.nodeID] != seen else { return }
        lastSeen[tab.nodeID] = seen
        _ = Task {
            let world = try await snapshot()
            guard let found = world.tabs.first(where: { $0.tab === tab }) else { return }
            send("tabs.onUpdated") { chromiumID in
                let visible = self.visibility(for: chromiumID)
                let object = world.object(found, visible: visible)
                var change: [String: Any] = ["status": object["status"] ?? "complete"]
                if let url = object["url"] { change["url"] = url }
                if let title = object["title"] { change["title"] = title }
                return [found.id, change, object]
            }
        }
    }

    func tabOpened(_ tab: BrowserTab) {
        guard bridge != nil else { return }
        _ = Task {
            try await waitForPage(of: tab)
            let world = try await snapshot()
            guard let found = world.tabs.first(where: { $0.tab === tab }) else { return }
            send("tabs.onCreated") { chromiumID in [world.object(found, visible: self.visibility(for: chromiumID))] }
        }
    }

    func tabClosed(_ tab: BrowserTab, in controller: BrowserWindowController?) {
        lastSeen[tab.nodeID] = nil
        let browser = tab.chromiumView?.browser
        let window = controller.map { self.windowID(of: $0) } ?? -1
        // The id is read now: the page closes as soon as this returns. Every id an extension has heard for the tab
        // is in one of these maps, so a tab with neither is one no extension knows of.
        let id = browser.flatMap { chromiumTabIDs[ObjectIdentifier($0)] } ?? pagelessTabIDs[tab.nodeID]
        pagelessTabIDs[tab.nodeID] = nil
        if let browser { chromiumTabIDs[ObjectIdentifier(browser)] = nil }
        guard bridge != nil, let id else { return }
        send("tabs.onRemoved") { _ in [id, ["windowId": window, "isWindowClosing": false]] }
    }

    /// Tells extensions which window has focus: nil when the profile's windows lost it, sent as Chromium's
    /// no-window id, -1.
    func windowFocused(_ controller: BrowserWindowController?) {
        guard bridge != nil else { return }
        let id = controller.map { windowID(of: $0) } ?? -1
        send("windows.onFocusChanged") { _ in [id] }
    }

    // MARK: Loon's tabs and windows as extensions see them

    private func live() throws -> BrowserApplication {
        guard let application else { throw ChromiumExtensionError.engineUnavailable }
        return application
    }

    private func snapshot() async throws -> BridgeWorld {
        let application = try live()
        let controllers = application.windows.filter { $0.profileID == profileID }
        var pages: [(BrowserTab, BrowserWindowController)] = []
        for controller in controllers {
            let tabs = application.liveTabs.values.filter { $0.host === controller && $0.context.profile.id == profileID }
                .sorted { order(of: $0) < order(of: $1) }
            pages += tabs.map { ($0, controller) }
        }
        try await resolveTabIDs(pages.map(\.0))
        let focused = controllers.first { $0.window?.isKeyWindow == true } ?? application.window(showing: profileID)
        var windows: [BridgeWindow] = []
        var tabs: [BridgeTab] = []
        for controller in controllers {
            let window = BridgeWindow(id: windowID(of: controller), controller: controller, focused: controller === focused)
            windows.append(window)
            for (index, page) in pages.filter({ $0.1 === controller }).enumerated() {
                tabs.append(BridgeTab(id: tabID(of: page.0) ?? -1, tab: page.0, window: window, index: index,
                                      active: controller.selectedTab === page.0,
                                      pinned: application.state.nodes[page.0.nodeID]?.isKept ?? false))
            }
        }
        return BridgeWorld(windows: windows, tabs: tabs, currentWindow: windows.first(where: \.focused) ?? windows.first)
    }

    private func object(for tab: BrowserTab, visible: (URL?) -> Bool) async throws -> [String: Any]? {
        try await waitForPage(of: tab)
        let world = try await snapshot()
        return world.tabs.first { $0.tab === tab }.map { world.object($0, visible: visible) }
    }

    /// A new page is made a moment after its tab, and its Chromium id is known only once it is; until then the tab
    /// carries an id Loon makes. Waiting here keeps an extension from first hearing of a tab under that stand-in id.
    private func waitForPage(of tab: BrowserTab) async throws {
        for _ in 0..<40 where tab.chromiumView?.browser?.isLive != true {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Finds Chromium's tab id for each page not yet known: Loon reads each page's DevTools target id, and the bridge
    /// extension reads which tab id Chromium gave each target.
    private func resolveTabIDs(_ tabs: [BrowserTab]) async throws {
        let unknown = tabs.compactMap { $0.chromiumView?.browser }.filter { $0.isLive && chromiumTabIDs[ObjectIdentifier($0)] == nil }
        guard !unknown.isEmpty, let bridge, bridge.isLive else { return }
        var targets: [String: LCBrowser] = [:]
        for browser in unknown {
            let (json, succeeded): (String?, Bool) = await withCheckedContinuation { continuation in
                browser.executeDevToolsMethod("Target.getTargetInfo", paramsJSON: "{}") { continuation.resume(returning: ($0, $1)) }
            }
            guard succeeded, let json,
                  let info = (try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])?["targetInfo"] as? [String: Any],
                  let target = info["targetId"] as? String else { continue }
            targets[target] = browser
        }
        guard !targets.isEmpty, let list = try await bridge.evaluate("return await loonTargets();") as? [[String: Any]] else { return }
        for item in list {
            guard let target = item["id"] as? String, let tabID = item["tabId"] as? Int, let browser = targets[target] else { continue }
            chromiumTabIDs[ObjectIdentifier(browser)] = tabID
        }
    }

    func tabID(of tab: BrowserTab) -> Int? {
        if let browser = tab.chromiumView?.browser, let id = chromiumTabIDs[ObjectIdentifier(browser)] { return id }
        if let id = pagelessTabIDs[tab.nodeID] { return id }
        nextPagelessTabID += 1
        pagelessTabIDs[tab.nodeID] = nextPagelessTabID
        return nextPagelessTabID
    }

    private func windowID(of tab: BrowserTab) -> Int? {
        (tab.host as? BrowserWindowController).map { windowID(of: $0) }
    }

    private func windowID(of controller: BrowserWindowController) -> Int {
        if let id = windowIDs[ObjectIdentifier(controller)] { return id }
        nextWindowID += 1
        windowIDs[ObjectIdentifier(controller)] = nextWindowID
        return nextWindowID
    }

    private func order(of tab: BrowserTab) -> (Int, Double) {
        guard let node = application?.state.nodes[tab.nodeID] else { return (3, 0) }
        let rank = switch node.container { case .favorites: 0; case .kept: 1; case .temporary: 2 }
        return (rank, Double(node.position))
    }

    /// Whether an extension may see a page's address and title: with the `tabs` permission, or site access to it.
    private func visibility(for chromiumID: String) -> (URL?) -> Bool {
        guard let id = extensionID(chromiumID), let report = try? host.capabilityReportNow(for: id) else { return { _ in false } }
        if report.permissions.contains(where: { $0.name == "tabs" && $0.status == .granted }) { return { _ in true } }
        let patterns = report.hostAccess.filter { $0.status == .granted }.map(\.pattern)
        return { url in url.map { url in patterns.contains { ChromiumMatchPattern.matches($0, url) } } ?? false }
    }

    private func extensionID(_ chromiumID: String) -> ExtensionID? {
        host.installedExtensions.first { host.chromiumID($0.id) == chromiumID }?.id
    }

    private func manifest(_ chromiumID: String) -> [String: Any]? {
        extensionID(chromiumID).flatMap(host.packageFolder).flatMap(ExtensionIcon.manifest(in:))
    }

    // MARK: Keyboard shortcuts

    /// The running extension whose keyboard shortcut (its manifest's `commands`, the Mac key or else the default one)
    /// is `shortcut`, first in install order, and the command's name. Chromium runs these only from its own windows,
    /// which Loon's pages are not in, so Loon does.
    func command(for shortcut: ExtensionShortcut) -> (id: ExtensionID, name: String)? {
        for installed in host.installedExtensions where installed.isLoaded {
            guard let chromiumID = host.chromiumID(installed.id),
                  let commands = manifest(chromiumID)?["commands"] as? [String: Any] else { continue }
            for (name, value) in commands.sorted(by: { $0.key < $1.key }) {
                let keys = (value as? [String: Any])?["suggested_key"] as? [String: Any]
                guard let text = keys?["mac"] as? String ?? keys?["default"] as? String,
                      ExtensionShortcut(chromeSuggestedKey: text) == shortcut else { continue }
                return (installed.id, name)
            }
        }
        return nil
    }

    /// Runs an extension's command for `tab`, as Chrome does: `_execute_action` is a click on its toolbar button, and
    /// any other goes to its `commands.onCommand` listeners with the tab.
    func performCommand(_ name: String, of id: ExtensionID, in tab: BrowserTab) {
        if name == "_execute_action" { return performAction(for: id, in: tab) }
        guard let chromiumID = host.chromiumID(id), listens(chromiumID, to: "commands.onCommand") else { return }
        _ = Task {
            let world = try await snapshot()
            guard let found = world.tabs.first(where: { $0.tab === tab }), let bridge, bridge.isLive else { return }
            _ = try? await bridge.evaluate("return await loonSend(extension, event, args);", arguments: [
                "extension": chromiumID, "event": "commands.onCommand",
                "args": [name, world.object(found, visible: visibility(for: chromiumID))]])
        }
    }

    private func manifestAction(_ chromiumID: String) -> [String: Any]? {
        manifest(chromiumID)?["action"] as? [String: Any]
    }

    private func manifestIcon(_ id: ExtensionID) -> NSImage? {
        host.packageFolder(id).flatMap { ExtensionIcon.action(in: $0, pixels: 32, side: 16) }
    }

    private func icon(_ details: [String: Any], extension chromiumID: String) -> NSImage? {
        if let data = details["imageData"] as? [String: [String: Any]] {
            let best = data.min { abs((Int($0.key) ?? 0) - 32) < abs((Int($1.key) ?? 0) - 32) }?.value
            guard let best, let width = best["width"] as? Int, let height = best["height"] as? Int,
                  let text = best["rgba"] as? String, var bytes = Data(base64Encoded: text),
                  width > 0, height > 0, width <= 512, height <= 512, bytes.count == width * height * 4 else { return nil }
            let image: CGImage? = bytes.withUnsafeMutableBytes { buffer in
                CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
            }
            return image.map { NSImage(cgImage: $0, size: NSSize(width: 16, height: 16)) }
        }
        return extensionID(chromiumID).flatMap(host.packageFolder)
            .flatMap { ExtensionIcon.named(details["path"], in: $0, pixels: 32, side: 16) }
    }

    /// An address an extension gave: absolute, or relative to the extension's own pages.
    /// The page an extension asked a tab to open. Only web addresses, about:blank and the asking extension's own
    /// pages are opened: a javascript: address would run in whatever page the tab shows, file: reads the disk and
    /// chrome: pages include ones that crash the engine, none of which the extension was granted.
    private func resolve(_ address: String, for chromiumID: String) throws -> URL {
        let url = URL(string: address).flatMap { $0.scheme == nil ? nil : $0 }
            ?? URL(string: "chrome-extension://\(chromiumID)/\(address.trimmingPrefix("/"))")
        if let url, AddressInput.isWebAddress(url) || url.absoluteString.lowercased() == "about:blank"
            || (url.scheme?.lowercased() == "chrome-extension" && url.host() == chromiumID) {
            return url
        }
        throw ChromiumExtensionError.engineRefused("Loon does not open \(address) for extensions.")
    }
}

/// What a toolbar button shows.
struct ChromiumButton {
    var title: String
    var badgeText: String
    var isEnabled: Bool
    var icon: NSImage?
    var popup: String
}

/// One extension's `chrome.action` state: its defaults and what it set for single tabs.
struct ChromiumActionState {
    struct Values {
        var title: String?
        var badgeText: String?
        var badgeColor: NSColor?
        var badgeTextColor: NSColor?
        var popup: String?
        var enabled: Bool?
        var icon: NSImage?
    }

    var defaults = Values()
    var tabs: [Int: Values] = [:]

    mutating func set<Value>(_ key: WritableKeyPath<Values, Value?>, _ value: Value?, tab: Int?) {
        if let tab { tabs[tab, default: Values()][keyPath: key] = value } else { defaults[keyPath: key] = value }
    }

    func value<Value>(_ key: KeyPath<Values, Value?>, tab: Int?) -> Value? {
        tab.flatMap { tabs[$0]?[keyPath: key] } ?? defaults[keyPath: key]
    }

    /// A CSS color string or an `[r, g, b, a]` array, as `action.setBadgeBackgroundColor` takes.
    static func color(_ value: Any?) -> NSColor? {
        if let parts = value as? [Int], parts.count == 4 {
            return NSColor(srgbRed: CGFloat(parts[0]) / 255, green: CGFloat(parts[1]) / 255, blue: CGFloat(parts[2]) / 255,
                           alpha: CGFloat(parts[3]) / 255)
        }
        guard var text = (value as? String)?.lowercased() else { return nil }
        let named: [String: String] = ["red": "#ff0000", "green": "#008000", "blue": "#0000ff", "black": "#000000",
                                       "white": "#ffffff", "gray": "#808080", "grey": "#808080", "orange": "#ffa500"]
        text = named[text] ?? text
        guard text.hasPrefix("#") else { return nil }
        var hex = String(text.dropFirst())
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6, let number = UInt32(hex, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(number >> 16 & 0xff) / 255, green: CGFloat(number >> 8 & 0xff) / 255,
                       blue: CGFloat(number & 0xff) / 255, alpha: 1)
    }
}

/// A request the bridge page passed on.
struct ChromiumBridgeRequest {
    /// The asking extension's Chromium id.
    var sender: String
    /// The asking page or worker's address.
    var url: String?
    var tab: Int?
    var method: String
    var args: [Any]

    init(_ object: [String: Any]) {
        sender = object["extension"] as? String ?? ""
        tab = object["tab"] as? Int
        url = object["url"] as? String
        method = object["method"] as? String ?? ""
        args = object["args"] as? [Any] ?? []
    }
}

struct BridgeWindow {
    var id: Int
    var controller: BrowserWindowController
    var focused: Bool
}

struct BridgeTab {
    var id: Int
    var tab: BrowserTab
    var window: BridgeWindow
    var index: Int
    var active: Bool
    var pinned: Bool
}

/// Loon's windows and tabs in a profile at one moment, in the shapes `chrome.tabs` and `chrome.windows` use.
@MainActor
struct BridgeWorld {
    var windows: [BridgeWindow]
    var tabs: [BridgeTab]
    var currentWindow: BridgeWindow?

    func activeTab(in window: BridgeWindow?) -> BridgeTab? {
        guard let window else { return nil }
        return tabs.first { $0.window.controller === window.controller && $0.active }
    }

    func object(_ tab: BridgeTab, visible: (URL?) -> Bool) -> [String: Any] {
        var object: [String: Any] = [
            "id": tab.id, "index": tab.index, "windowId": tab.window.id, "active": tab.active, "highlighted": tab.active,
            "selected": tab.active, "pinned": tab.pinned, "audible": false, "discarded": !tab.tab.hasPageView,
            "autoDiscardable": true, "incognito": false, "frozen": false, "groupId": -1,
            "mutedInfo": ["muted": false], "status": tab.tab.isLoading ? "loading" : "complete",
        ]
        if visible(tab.tab.url) {
            if let url = tab.tab.url?.absoluteString { object["url"] = url }
            object["title"] = tab.tab.title
        }
        return object
    }

    func object(_ window: BridgeWindow, populate: Bool, visible: (URL?) -> Bool) -> [String: Any] {
        let frame = window.controller.window?.frame ?? .zero
        let screenTop = NSScreen.screens.first?.frame.maxY ?? frame.maxY
        var object: [String: Any] = [
            "id": window.id, "focused": window.focused, "incognito": false, "type": "normal", "state": "normal",
            "alwaysOnTop": false, "left": Int(frame.minX), "top": Int(screenTop - frame.maxY),
            "width": Int(frame.width), "height": Int(frame.height),
        ]
        if populate {
            object["tabs"] = tabs.filter { $0.window.controller === window.controller }.map { self.object($0, visible: visible) }
        }
        return object
    }

    /// Whether `tab` matches a `tabs.query` query.
    func matches(_ tab: BridgeTab, _ info: [String: Any], visible: (URL?) -> Bool) -> Bool {
        if let active = info["active"] as? Bool, tab.active != active { return false }
        if let highlighted = info["highlighted"] as? Bool, tab.active != highlighted { return false }
        if let pinned = info["pinned"] as? Bool, tab.pinned != pinned { return false }
        if let index = info["index"] as? Int, tab.index != index { return false }
        if let status = info["status"] as? String, (tab.tab.isLoading ? "loading" : "complete") != status { return false }
        if let current = info["currentWindow"] as? Bool,
           (tab.window.controller === currentWindow?.controller) != current { return false }
        if let last = info["lastFocusedWindow"] as? Bool,
           (tab.window.controller === currentWindow?.controller) != last { return false }
        if let windowID = info["windowId"] as? Int {
            let wanted = windowID == -2 ? currentWindow?.id : windowID
            if tab.window.id != wanted { return false }
        }
        if let patterns = (info["url"] as? [String]) ?? (info["url"] as? String).map({ [$0] }) {
            guard visible(tab.tab.url), let url = tab.tab.url,
                  patterns.contains(where: { ChromiumMatchPattern.matches($0, url) }) else { return false }
        }
        if let title = info["title"] as? String {
            guard visible(tab.tab.url), ChromiumMatchPattern.glob(title, tab.tab.title) else { return false }
        }
        return true
    }
}

/// Chrome's match patterns: `<all_urls>`, or scheme://host/path with `*` wildcards.
enum ChromiumMatchPattern {
    static func matches(_ pattern: String, _ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if pattern == "<all_urls>" { return ["http", "https", "ws", "wss", "file", "ftp"].contains(scheme) }
        guard let range = pattern.range(of: "://") else { return false }
        let patternScheme = pattern[..<range.lowerBound].lowercased()
        if patternScheme == "*" ? !["http", "https"].contains(scheme) : patternScheme != scheme { return false }
        let rest = pattern[range.upperBound...]
        let slash = rest.firstIndex(of: "/") ?? rest.endIndex
        var patternHost = String(rest[..<slash]).lowercased()
        if let colon = patternHost.lastIndex(of: ":"), !patternHost.hasSuffix("]") { patternHost = String(patternHost[..<colon]) }
        let path = String(rest[slash...])
        let host = (url.host(percentEncoded: false) ?? "").lowercased()
        if patternHost != "*" {
            if patternHost.hasPrefix("*.") {
                let base = String(patternHost.dropFirst(2))
                guard host == base || host.hasSuffix("." + base) else { return false }
            } else if patternHost != host {
                return false
            }
        }
        var urlPath = url.path(percentEncoded: true)
        if urlPath.isEmpty { urlPath = "/" }
        if let query = url.query(percentEncoded: true) { urlPath += "?" + query }
        return glob(path.isEmpty ? "/*" : path, urlPath)
    }

    /// `*` matches any run of characters; everything else matches itself.
    static func glob(_ pattern: String, _ text: String) -> Bool {
        let pattern = Array(pattern), text = Array(text)
        var p = 0, t = 0, star = -1, mark = 0
        while t < text.count {
            if p < pattern.count, pattern[p] != "*", pattern[p] == text[t] {
                p += 1; t += 1
            } else if p < pattern.count, pattern[p] == "*" {
                star = p; mark = t; p += 1
            } else if star >= 0 {
                p = star + 1; mark += 1; t = mark
            } else {
                return false
            }
        }
        while p < pattern.count, pattern[p] == "*" { p += 1 }
        return p == pattern.count
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
