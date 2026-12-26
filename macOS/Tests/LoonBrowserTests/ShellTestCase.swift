// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import IOKit.pwr_mgt
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Base for tests that drive the real browser hidden: activation policy prohibited, windows
/// never ordered in, a fresh synthetic library (LoonStore file, profiles, website data stores)
/// per test, a local fixture server, and finished downloads quarantined through a recorder.
@MainActor
class ShellTestCase: XCTestCase {
    var server: FixtureServer!
    var dataDirectory: URL!
    var browser: BrowserApplication!
    var window: BrowserWindowController!
    /// Every profile identifier the test's library created, so their stores can be removed.
    var profileIDs: Set<UUID> = []
    var profileID: UUID { window.profileID.rawValue }
    /// Every quarantine write the test's finished downloads asked for, oldest first. The recorder
    /// stands in for the real writer, which adds a record to the system's LaunchServices quarantine
    /// database that no fake home or temporary folder redirects.
    var quarantineCalls: [QuarantineCall] = []
    /// The constraints AppKit reported it had to break, which XCTest records at warning severity: views asked for two
    /// layouts at once, and AppKit chose one. XCTest records issues on the test's own thread, the main thread here.
    nonisolated(unsafe) private var brokenConstraints: [String] = []

    var downloadsDirectory: URL { dataDirectory.appending(path: "Downloads", directoryHint: .isDirectory) }

    var startsWithBlankTab: Bool { true }
    /// The ad and tracker blocker's rules the browser is opened with; none, so most tests load every request.
    var contentRules: URL? { nil }
    /// The Arc folder the browser may read: none, unless a test class writes an invented one.
    var arcDirectory: URL? { nil }
    /// The ready-made Boosts' folder: none, unless a test class names the app's own.
    var boostPresets: URL? { nil }

    override func record(_ issue: XCTIssue) {
        if issue.severity == .warning, issue.compactDescription.contains("Conflicting constraints") {
            brokenConstraints.append(issue.compactDescription)
        }
        super.record(issue)
    }

    override func setUp() async throws {
        try await super.setUp()
        Self.configureChromiumStart()
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        // No test runs the app's event loop, so events one test leaves unread stay queued for the next. Past 1,000,
        // macOS can drop a queued event when a new one arrives. Losing the release a test posted leaves the mouse
        // loop that reads it waiting forever.
        app.discardEvents(matching: .any, before: nil)
        server = try FixtureServer()
        dataDirectory = FileManager.default.temporaryDirectory
            .appending(path: "loon-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try openBrowser()
        window = browser.openWindow()
        // A fresh library starts empty; most tests begin with one blank tab, as a new window used to.
        if startsWithBlankTab { window.newTab() }
    }

    /// What Chromium reads once, when it first starts in this test process, and keeps until the process ends. Any
    /// suite may be the one that starts it, so every test sets the same values before it could: the stand-in camera
    /// and microphone, the network log `ChromiumNetLog` reads, and an ad server's name sent to the fixture server for
    /// the uBlock Origin Lite test.
    static func configureChromiumStart() {
        ChromiumEngine.usesFakeMediaDevices = true
        ChromiumEngine.netLogPath = ChromiumNetLog.file.path
        ChromiumEngine.hostResolverRules = "MAP ad.doubleclick.net 127.0.0.1"
    }

    /// The address searches go to, as `--search-template` gives it: the fixture server's search page, so no test search
    /// leaves this Mac. Nil sends each profile's searches to the engine it chose.
    var searchTemplate: String? { server.base.absoluteString + "/page/search?q=%s" }

    /// Opens the browser on this test's library, as a launch would.
    func openBrowser(persistsExtensionStorage: Bool = false) throws {
        browser = try BrowserApplication(dataDirectory: dataDirectory, downloadsDirectory: downloadsDirectory,
                                         searchTemplateOverride: searchTemplate,
                                         hidden: true, persistsExtensionStorage: persistsExtensionStorage,
                                         contentRules: contentRules, boostPresets: boostPresets, arcDirectory: arcDirectory)
        browser.downloads.quarantineWriteOverride = { [weak self] file, properties in
            self?.quarantineCalls.append(QuarantineCall(
                file: file, properties: properties,
                fileExisted: FileManager.default.fileExists(atPath: file.path(percentEncoded: false))))
        }
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
    }

    /// Fails for a finished download that did not go through the recorder: the real quarantine
    /// writer ran for it.
    func checkFinishedDownloadsWereRecorded(file: StaticString = #filePath, line: UInt = #line) {
        for item in browser?.downloads.items ?? [] where item.state == .finished {
            XCTAssertTrue(quarantineCalls.contains { $0.file == item.destination },
                          "\(item.filename) was quarantined through the test recorder", file: file, line: line)
        }
    }

    /// Quits the browser the way the app does (saving session state), then launches it again on
    /// the same library and opens a window, which restores the saved selection.
    func relaunch() throws {
        profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
        checkFinishedDownloadsWereRecorded()
        browser.shutDown()
        try openBrowser()
        window = browser.openWindow()
    }

    override func tearDown() async throws {
        let visible = (browser?.windows ?? []).contains { $0.window?.isVisible == true }
            || (browser?.appWindows.values ?? [:].values).contains { $0.window?.isVisible == true }
        checkFinishedDownloadsWereRecorded()
        // A hidden browser never reads the real Keychain; this counts imports that would have, had it not refused.
        XCTAssertEqual(browser?.refusedKeychainReads ?? 0, 0, "a test reached for the real Keychain instead of a stand-in")
        await closeFixturePages()
        server.stop()
        // Only WebKit's successful removal counts, including for profiles the test already closed.
        for id in profileIDs {
            var refusal: String?
            try? await waitAsync("WebKit to delete the synthetic test profile \(id)") {
                do {
                    try await BrowserProfile.removeStorage(identifier: id)
                    refusal = nil
                } catch {
                    refusal = error.localizedDescription
                }
                return refusal == nil
            }
            XCTAssertNil(refusal, "WebKit's last answer about the synthetic test profile \(id)")
        }
        try? FileManager.default.removeItem(at: dataDirectory)
        XCTAssertFalse(visible, "a test window became visible")
        XCTAssertFalse(NSApp.isActive, "the test process became the active app")
        XCTAssertEqual(brokenConstraints, [], "AppKit broke a constraint")
        try await super.tearDown()
    }

    /// Wait for the synthetic views and their WebKit caches to finish closing. Returning also
    /// releases our store references before teardown asks WebKit to delete the profiles.
    private func closeFixturePages() async {
        let pages = NSHashTable<WKWebView>.weakObjects()
        let stores: [WKWebsiteDataStore]
        if let browser {
            profileIDs.formUnion(browser.state.profiles.keys.map(\.rawValue))
            stores = browser.state.profiles.keys.compactMap { browser.existingContext(for: $0)?.profile.dataStore }
            browser.liveTabs.values.compactMap(\.webView).forEach { pages.add($0) }
            browser.shutDown()
        } else {
            stores = []
        }
        browser = nil
        window = nil
        // wait reports a timeout to XCTest; still attempt the remaining cleanup if one occurs.
        try? await wait("the fixture's closed web views to be released") { pages.allObjects.isEmpty }
        // No active pages does not imply that WebKit's network process has released the store.
        for store in stores {
            await store.removeData(ofTypes: [WKWebsiteDataTypeMemoryCache], modifiedSince: .distantPast)
        }
    }

    // MARK: Helpers

    /// With the lid closed, or once it would have idled to sleep, a Mac kept running for a test turns its speaker off
    /// (dark wake). Starting an `<audio>` clip then hangs WebKit's media process for 15 seconds, and pages wait on it.
    /// Web Audio does not hang, but WebKit then says it makes no sound. A display that is only asleep leaves the speaker on.
    func skipWhileTheSpeakerIsOff() throws {
        let power = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        defer { IOObjectRelease(power) }
        let property = IORegistryEntryCreateCFProperty(power, "System Capabilities" as CFString, nil, 0)
        let capabilities = try XCTUnwrap(property?.takeRetainedValue() as? Int)
        try XCTSkipIf(capabilities & kIOPMSystemCapabilityAudio == 0,
                      "macOS has turned the speaker off (dark wake), so WebKit plays no sound")
    }

    /// Lets the current run-loop turn finish (committing the window's pending layout and animation
    /// setup) without waiting any time, as the end of an event does before the next one is handled.
    func finishRunLoopTurn() {
        CATransaction.flush()
        _ = CFRunLoopRunInMode(.defaultMode, 0, true)
    }

    // Wait timeouts count only time the Mac is awake (SuspendingClock): Date and ContinuousClock keep
    // running while it sleeps, so with them one sleep could spend a whole timeout.
    func wait(_ description: String, timeout: TimeInterval = 15,
              file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool) async throws {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        while !condition() {
            if clock.now > deadline {
                XCTFail("timed out waiting for \(description)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func waitAsync(_ description: String, timeout: TimeInterval = 15,
                   file: StaticString = #filePath, line: UInt = #line, until condition: () async -> Bool) async throws {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        while !(await condition()) {
            if clock.now > deadline {
                XCTFail("timed out waiting for \(description)", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    func waitForLoad(_ tab: BrowserTab, title: String? = nil, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await wait("load of \(tab.url?.absoluteString ?? "tab")", file: file, line: line) {
            !tab.isLoading && tab.committedNavigationCount > 0 && (title == nil || tab.title == title)
        }
    }

    /// Waits for a page to show, as a person does before typing in it or clicking it. A load can end before its page
    /// paints, and Chromium throws away the keys and clicks it gets before a page's first contentful paint, for up to
    /// about half a second, so nobody acts on what they cannot see yet. WebKit drops none.
    func waitForPaint(_ tab: BrowserTab, file: StaticString = #filePath, line: UInt = #line) async throws {
        guard tab.engine == .chromium else { return }
        let page = try XCTUnwrap(tab.pageView, file: file, line: line)
        try await waitAsync("the page to paint", file: file, line: line) {
            let painted = "return performance.getEntriesByName('first-contentful-paint').length > 0"
            return (try? await page.runScript(painted, arguments: [:])) as? Bool == true
        }
    }

    /// Focuses the address field, types through its field editor and presses Return.
    func typeAddress(_ text: String, in target: BrowserWindowController? = nil,
                     file: StaticString = #filePath, line: UInt = #line) throws {
        let target = target ?? window!
        let field = target.sidebar.addressField
        let nsWindow = try XCTUnwrap(target.window)
        XCTAssertTrue(nsWindow.makeFirstResponder(field.textField), file: file, line: line)
        let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView, file: file, line: line)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    @discardableResult
    func js(_ script: String, in tab: BrowserTab? = nil) async throws -> Any? {
        let webView = try XCTUnwrap((tab ?? window.selectedTab)?.webView)
        return try await webView.callAsyncJavaScript(script, contentWorld: .page)
    }

    /// Sends a real left (or middle) click to the web view at the centre of the element with `id`.
    /// Pages treat it as a user gesture, unlike a scripted `click()`.
    func click(elementID: String, in tab: BrowserTab? = nil, modifiers: NSEvent.ModifierFlags = [],
               middleButton: Bool = false) async throws {
        let tab = try XCTUnwrap(tab ?? window.selectedTab)
        let webView = try XCTUnwrap(tab.webView)
        let center = try await js("""
            const r = document.getElementById('\(elementID)').getBoundingClientRect();
            return [r.left + r.width / 2, r.top + r.height / 2];
            """, in: tab)
        let rect = try XCTUnwrap(center as? [Double])
        // Page coordinates are in CSS pixels, which the view's zoom scales to points.
        let zoom = Double(webView.pageZoom)
        let pointInView = NSPoint(x: rect[0] * zoom, y: webView.isFlipped ? rect[1] * zoom : webView.bounds.height - rect[1] * zoom)
        let pointInWindow = webView.convert(pointInView, to: nil)
        let windowNumber = try XCTUnwrap(webView.window?.windowNumber)
        let types: [NSEvent.EventType] = middleButton ? [.otherMouseDown, .otherMouseUp] : [.leftMouseDown, .leftMouseUp]
        for type in types {
            let isDown = type == .leftMouseDown || type == .otherMouseDown
            var event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: pointInWindow, modifierFlags: modifiers,
                                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: windowNumber, context: nil, eventNumber: 0,
                                                         clickCount: 1, pressure: isDown ? 1 : 0))
            if middleButton {
                let cgEvent = try XCTUnwrap(event.cgEvent)
                cgEvent.setIntegerValueField(.mouseEventButtonNumber, value: Int64(CGMouseButton.center.rawValue))
                event = try XCTUnwrap(NSEvent(cgEvent: cgEvent))
            }
            switch type {
            case .leftMouseDown: webView.mouseDown(with: event)
            case .leftMouseUp: webView.mouseUp(with: event)
            case .otherMouseDown: webView.otherMouseDown(with: event)
            default: webView.otherMouseUp(with: event)
            }
        }
    }

    /// Queues mouse events for a view's own tracking loop, once an event arrives where it was posted. macOS keeps a
    /// queued event's place on the screen and works out its place in the window as it is read. For a moment after a
    /// window moves, as a new one does to the middle of the screen, that is its place in the window as it stood before.
    func postMouse(_ events: NSEvent..., file: StaticString = #filePath, line: UInt = #line) throws {
        let first = try XCTUnwrap(events.first, file: file, line: line), mask = NSEvent.EventTypeMask(rawValue: 1 << first.type.rawValue)
        let deadline = Date(timeIntervalSinceNow: 5)
        while true {
            NSApp.discardEvents(matching: mask, before: nil)
            NSApp.postEvent(first, atStart: false)
            let arrived = NSApp.nextEvent(matching: mask, until: Date(timeIntervalSinceNow: 0.5), inMode: .eventTracking, dequeue: true)?.locationInWindow
            if let arrived, hypot(arrived.x - first.locationInWindow.x, arrived.y - first.locationInWindow.y) < 1 { break }
            guard Date() < deadline else {
                XCTFail("a mouse event posted at \(first.locationInWindow) arrives at \(arrived.map { "\($0)" } ?? "no place")", file: file, line: line)
                break
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        for event in events { NSApp.postEvent(event, atStart: false) }
    }

    /// Clicks a button with the mouse. The release is queued first, because AppKit follows the press until it comes.
    func click(_ button: NSButton, modifiers: NSEvent.ModifierFlags = []) throws {
        let nsWindow = try XCTUnwrap(button.window)
        nsWindow.layoutIfNeeded()
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: modifiers,
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: nsWindow.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
        }
        try postMouse(try event(.leftMouseUp))
        button.mouseDown(with: try event(.leftMouseDown))
    }

    /// Whether a Copy Link button shows as the checkmark that says the address was copied.
    func showsCopied(_ button: NSButton) -> Bool {
        !button.isHiddenOrHasHiddenAncestor && button.image?.accessibilityDescription == "Link copied"
    }

    func artifactsDirectory() -> URL? {
        guard let path = ProcessInfo.processInfo.environment["LOON_TEST_ARTIFACTS"], !path.isEmpty else { return nil }
        let url = URL(filePath: path, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func saveScreenshot(_ name: String, of target: BrowserWindowController? = nil,
                        appearance: NSAppearance.Name? = nil) async throws {
        guard let directory = artifactsDirectory() else { return }
        let data = try await WindowSnapshot.png(of: target ?? window, appearance: appearance.flatMap(NSAppearance.init(named:)))
        try data.write(to: directory.appending(path: "\(name).png"))
    }

    /// Renders any window's content offscreen (settings, sheets, panels).
    func saveViewScreenshot(_ name: String, view content: NSView) throws {
        guard let directory = artifactsDirectory() else { return }
        // Draw the whole window (its frame view paints the background) when the view fills it.
        let view = content.window?.contentView === content ? (content.superview ?? content) : content
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        // Offscreen caching leaves the window's own background out; put it back underneath.
        let output = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh,
                                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        output.size = view.bounds.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: output)
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: view.bounds.size).fill()
        }
        rep.draw(in: NSRect(origin: .zero, size: view.bounds.size))
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(output.representation(using: .png, properties: [:])).write(to: directory.appending(path: "\(name).png"))
    }
}

// MARK: - Reading pictures

extension NSBitmapImageRep {
    /// The color the picture shows at a pixel, in sRGB. `colorAt` calls every pixel generic RGB, whatever color space
    /// the picture records, so converting what it returns reads a dark grey of 50 as 65.
    func shownColor(x: Int, y: Int) -> NSColor? {
        guard let pixel = colorAt(x: x, y: y) else { return nil }
        var components = [pixel.redComponent, pixel.greenComponent, pixel.blueComponent, pixel.alphaComponent]
        return NSColor(colorSpace: colorSpace, components: &components, count: 4).usingColorSpace(.sRGB)
    }
}

// MARK: - Sidebar helpers

extension ShellTestCase {
    /// The window's temporary tabs, in sidebar order, from the store.
    var temporaryNodes: [Node] { browser.state.children(of: .temporary(window.spaceID)) }

    var temporaryTitles: [String] {
        temporaryNodes.map { browser.liveTabs[$0.id]?.title ?? $0.title }
    }

    /// Draws the window's sidebar under Tinted Glass with `look`, one of the editor's hues at a strength it offers: the
    /// hue is the space's color and the strength every space's.
    func drawSidebar(with look: RGBAColor, in target: BrowserWindowController? = nil,
                     file: StaticString = #filePath, line: UInt = #line) {
        let target = target ?? window!
        browser.setSidebarGlass(.tinted, in: target)
        browser.setAccent(look, of: target.spaceID, in: target)
        XCTAssertTrue(browser.setSidebarStrength(look.alpha, in: target), file: file, line: line)
        let drawn = SpaceSettings(accent: look).shownTint(under: .tinted, strength: look.alpha)
        assertSidebarIsDrawn(with: drawn, in: target, file: file, line: line)
    }

    /// Fails unless the window's sidebar is drawn with `tint`, so a check made over a tinted sidebar cannot
    /// pass over an untinted one (Neutral Glass draws no space's tint).
    func assertSidebarIsDrawn(with tint: RGBAColor, in target: BrowserWindowController? = nil,
                              file: StaticString = #filePath, line: UInt = #line) {
        let sidebar = (target ?? window!).sidebar
        XCTAssertEqual(sidebar.chrome, expectedChrome(tint, in: sidebar),
                       "the sidebar is drawn with the space's tint", file: file, line: line)
    }

    /// The chrome `sidebar` should show for `tint`: what `SidebarChrome.make` works out for its appearance, with the
    /// Increase Contrast decision the sidebar takes from its window rather than the tint.
    func expectedChrome(_ tint: RGBAColor, in sidebar: SidebarViewController) -> SidebarChrome {
        var chrome = SidebarChrome.make(tint: tint, appearance: sidebar.view.effectiveAppearance)
        chrome.increaseContrast = sidebar.chrome.increaseContrast
        return chrome
    }

    /// Opens a blank tab the way a person does (the New Tab button opens the launcher, and Return with
    /// nothing typed gives a blank tab), types an address and waits for the page.
    func openTab(_ path: String, title: String, in target: BrowserWindowController? = nil) async throws -> BrowserTab {
        let target = target ?? window!
        try openBlankTab(in: target)
        let tab = try XCTUnwrap(target.selectedTab)
        XCTAssertTrue(tab.isBlank)
        try typeAddress(server.url(path).absoluteString, in: target)
        try await waitForLoad(tab, title: title)
        return tab
    }

    /// Opens a page in a new tab of its own, the way a link from another app does. While a split view shows,
    /// the launcher opens into the pane with the keyboard, so a test that wants a tab outside the split, shown
    /// alone, opens it this way.
    func openTabAlone(_ path: String, title: String, in target: BrowserWindowController? = nil) async throws -> BrowserTab {
        let target = target ?? window!
        let tab = try XCTUnwrap(target.newTab(url: server.url(path)))
        try await waitForLoad(tab, title: title)
        return tab
    }

    /// New Tab, then Return in the launcher with nothing typed: a blank tab with the address field ready. A
    /// window with no tab has opened its launcher by itself (or is about to), so New Tab is not clicked there:
    /// under an open launcher a click only closes it.
    func openBlankTab(in target: BrowserWindowController? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
        let target = target ?? window!
        target.offerLauncherIfEmpty()
        if target.commandBar?.isOpen != true { target.sidebar.newTabButton.performClick(nil) }
        let launcher = try XCTUnwrap(target.commandBar, file: file, line: line)
        XCTAssertTrue(launcher.isOpen, "New Tab opens the launcher", file: file, line: line)
        XCTAssertNil(launcher.selectedEntry, "with nothing typed nothing is chosen", file: file, line: line)
        launcher.activateSelection()
        XCTAssertFalse(launcher.isOpen, file: file, line: line)
    }

    /// Selects a node's row as a click would.
    func clickRow(of tab: BrowserTab, in target: BrowserWindowController? = nil) {
        clickRow(of: tab.nodeID, in: target)
    }

    func clickRow(of id: NodeID, in target: BrowserWindowController? = nil) {
        let sidebar = (target ?? window).sidebar
        // A favorite is a tile above the list; clicking it does what clicking its row did.
        if let tile = sidebar.favoritesGrid.tiles.first(where: { $0.nodeID == id }) {
            sidebar.favoritesGrid.activate(tile)
            return
        }
        let row = sidebar.row(of: id)
        XCTAssertGreaterThanOrEqual(row, 0, "the node has a visible row")
        // A page of the split row is clicked on its own half.
        if sidebar.splitRow?.members.contains(id) == true, let half = sidebar.nodeCell(of: id) {
            sidebar.view.window?.contentView?.layoutSubtreeIfNeeded()
            sidebar.outlineView.clickedPointForTesting = sidebar.outlineView.convert(NSPoint(x: half.bounds.midX, y: half.bounds.midY), from: half)
        }
        defer { sidebar.outlineView.clickedPointForTesting = nil }
        sidebar.outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        // The row was already selected for another of its pages: the click lands on the half.
        if let member = sidebar.splitRow?.members.first(where: { $0 == id }), sidebar.outlineView.selectedRow == row,
           (target ?? window).selectedNodeID != member {
            sidebar.outlineView.clickedRowForTesting = row
            sidebar.outlineClicked()
            sidebar.outlineView.clickedRowForTesting = nil
        }
    }

    func cell(of tab: BrowserTab, in target: BrowserWindowController? = nil) -> NodeCellView? {
        cell(of: tab.nodeID, in: target)
    }

    /// A node's row, or its half of the split row.
    func cell(of id: NodeID, in target: BrowserWindowController? = nil) -> NodeCellView? {
        (target ?? window).sidebar.nodeCell(of: id)
    }

    /// A drag of nodes started from `source`'s outline, through its real pasteboard writer.
    func dragPasteboard(for ids: [NodeID], from source: BrowserWindowController? = nil) throws -> FakeDrag {
        let sidebar = (source ?? window).sidebar
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        let writers = try ids.map { id in
            try XCTUnwrap(sidebar.outlineView(sidebar.outlineView, pasteboardWriterForItem: sidebar.item(.node(id))))
        }
        XCTAssertTrue(pasteboard.writeObjects(writers))
        return FakeDrag(pasteboard: pasteboard, source: sidebar.outlineView)
    }

    func validateDrop(_ drag: FakeDrag, item: SidebarItem?, index: Int, in target: BrowserWindowController? = nil) -> NSDragOperation {
        let sidebar = (target ?? window).sidebar
        return sidebar.outlineView(sidebar.outlineView, validateDrop: drag, proposedItem: item, proposedChildIndex: index)
    }

    func acceptDrop(_ drag: FakeDrag, item: SidebarItem?, index: Int, in target: BrowserWindowController? = nil) -> Bool {
        let sidebar = (target ?? window).sidebar
        return sidebar.outlineView(sidebar.outlineView, acceptDrop: drag, item: item, childIndex: index)
    }

    /// Runs a menu bar item the way a click or its shortcut does, after its validation.
    func performMenu(_ menuTitle: String, _ itemTitle: String, in target: BrowserWindowController? = nil,
                     file: StaticString = #filePath, line: UInt = #line) throws {
        let target = target ?? window!
        let menu = try XCTUnwrap(MainMenu.make().item(withTitle: menuTitle)?.submenu, file: file, line: line)
        let item = try XCTUnwrap(menu.item(withTitle: itemTitle), "\(itemTitle) menu item", file: file, line: line)
        let action = try XCTUnwrap(item.action)
        XCTAssertTrue(target.validateMenuItem(item), "\(itemTitle) is enabled", file: file, line: line)
        XCTAssertTrue(NSApp.sendAction(action, to: target, from: item), file: file, line: line)
    }


    /// What the Library's Media or Downloads lists, each line as "file name|status", read from its tiles or rows (opened
    /// for the reading if it was closed).
    func shelfRows(_ section: LibrarySection = .downloads, in target: BrowserWindowController? = nil) -> [String] {
        let target = target ?? window!
        let shelf = target.library, wasOpen = shelf.isOpen
        shelf.show(section)
        defer { if !wasOpen { shelf.close(restoringFocus: false) } }
        target.window?.contentView?.layoutSubtreeIfNeeded()
        // The original file name, which identifies a file whatever short name it shows.
        let names = Dictionary(shelf.items.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        func line(_ id: UUID?, _ name: String, _ status: String) -> String { "\(id.flatMap { names[$0] } ?? name)|\(status)" }
        return section == .media ? shelf.tileStates().map { line($0.id, $0.name, $0.status) }
            : shelf.downloadRowStates().map { line($0.id, $0.name, $0.status) }
    }

    /// Shows the window's recent files, as resting the pointer on the File Library button does.
    @discardableResult
    func showRecentFiles(in target: BrowserWindowController? = nil) -> RecentFilesController {
        let target = target ?? window!
        let recent = target.recentFilesList
        recent.show()
        target.window?.contentView?.layoutSubtreeIfNeeded()
        return recent
    }

    /// The New Tab row under the kept items, which stands for the Tabs section.
    func newTabRow(in target: BrowserWindowController? = nil) throws -> NewTabRowView {
        let sidebar = (target ?? window).sidebar
        let row = sidebar.outlineView.row(forItem: sidebar.item(.section(.temporary)))
        return try XCTUnwrap(sidebar.outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? NewTabRowView)
    }

    /// Drags a split view divider to `x` (or `y` for the divider between rows) in the grid's coordinates, the way a
    /// mouse drag moves it.
    func drag(_ divider: PaneDivider, toX x: CGFloat? = nil, toY y: CGFloat? = nil) {
        let grid = window.pageArea.grid
        let line = divider.line
        grid.move(divider, to: NSPoint(x: x ?? line.midX, y: y ?? line.midY))
    }

    /// Runs a sidebar context menu item for a node.
    func performContextMenu(_ title: String, for id: NodeID, in target: BrowserWindowController? = nil,
                            file: StaticString = #filePath, line: UInt = #line) throws {
        let target = target ?? window!
        func find(_ items: [NSMenuItem]) -> NSMenuItem? {
            for item in items {
                if item.title == title { return item }
                if let found = item.submenu.flatMap({ find($0.items) }) { return found }
            }
            return nil
        }
        let item = try XCTUnwrap(find(target.contextMenuItems(for: id)), "\(title) context item", file: file, line: line)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item), file: file, line: line)
    }
}

/// One finished download's quarantine write, as the test recorder saw it.
struct QuarantineCall {
    let file: URL
    /// The record `DownloadCenter` built for the file and would hand to the system.
    let properties: [String: Any]
    /// Whether the file was already at its final name when it was handed over.
    let fileExisted: Bool

    /// One property as text, whether the record holds a `URL` or a string.
    func text(_ key: CFString) -> String? {
        guard let value = properties[key as String] else { return nil }
        if let url = value as? URL { return url.absoluteString }
        return value as? String ?? "\(value)"
    }
}

/// The parts of a drag session the sidebar and the easel canvas read; `draggingLocation` is in window points.
@MainActor final class FakeDrag: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingSource: Any?
    let draggingLocation: NSPoint
    /// What the source allows: a sidebar tab allows a move, a file from the recent files only a copy.
    let draggingSourceOperationMask: NSDragOperation
    init(pasteboard: NSPasteboard, source: Any?, location: NSPoint = .zero, operations: NSDragOperation = .move) {
        self.draggingPasteboard = pasteboard
        self.draggingSource = source
        self.draggingLocation = location
        self.draggingSourceOperationMask = operations
    }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation { get { .default } set {} }
    var animatesToDestination: Bool { get { false } set {} }
    var numberOfValidItemsForDrop: Int { get { 1 } set {} }
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    func resetSpringLoading() {}
}

/// How many seeds a random-journey test runs, or how often a repeated scenario does. The journeys take most of a
/// full run's time, so a routine run takes the first fifth of `all` (rounded up), the same seeds every time;
/// `LOON_ALL_SEEDS=1` runs all of them, a check before every release (docs/release.md). A whole number in
/// `variable` sets the count instead, to replay or widen one test's journeys.
func journeySeedCount(of all: Int, variable: String? = nil,
                      environment: [String: String] = ProcessInfo.processInfo.environment) -> Int {
    if let variable, let count = environment[variable].flatMap(Int.init) { return count }
    return environment["LOON_ALL_SEEDS"] == "1" ? all : (all + 4) / 5
}

/// A small seeded generator, so a failing journey can be replayed from its seed.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func nextValue() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A number in 0..<bound.
    mutating func next(_ bound: Int) -> Int { bound <= 0 ? 0 : Int(nextValue() % UInt64(bound)) }

    mutating func pick<T>(_ items: [T]) -> T? { items.isEmpty ? nil : items[next(items.count)] }
}
