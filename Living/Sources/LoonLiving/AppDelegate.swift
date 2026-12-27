// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let identity: AppIdentity
    private var library: LivingLibrary?
    private var windows: [LivingWindowController] = []

    init(_ identity: AppIdentity) { self.identity = identity }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMenu()
        do {
            library = try LivingLibrary(url: identity.library(home: FileManager.default.homeDirectoryForCurrentUser))
        } catch {
            if identity.isCheck { fatalError("the library did not open: \(error)") }
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "\(AppIdentity.displayName) can’t open its library"
            alert.informativeText = if case CoreError.storeLocked = error { "Another copy of it is already open." } else { "\(error)" }
            alert.addButton(withTitle: "Quit")
            alert.runModal()
            return NSApp.terminate(nil)
        }
        guard let library else { return }
        let page = library.makePage()
        page.onRecord = { [weak library] url, title in library?.record(url, title: title) }
        let window = show(page, size: NSSize(width: 1100, height: 760), frameName: "Browser")
        // A check names the page to open; there is no one to type it.
        let asked = identity.isCheck ? CommandLine.arguments.dropFirst().first.flatMap(URL.init(string:)) : nil
        if let url = asked ?? library.lastPage { page.load(url) } else { window.openLocation(nil) }
        if !identity.isCheck { NSApp.activate() }
    }

    @discardableResult
    private func show(_ page: LivingPage, size: NSSize, frameName: String? = nil) -> LivingWindowController {
        let window = LivingWindowController(page: page, size: size) { [weak self] in self?.library?.addressInput ?? AddressInput() }
        page.onPopup = { [weak self] in self?.show($0, size: NSSize(width: 560, height: 700)) }
        window.onClose = { [weak self, weak window] in self?.windows.removeAll { $0 === window } }
        windows.append(window)
        window.window?.center()
        if let frameName { window.windowFrameAutosaveName = frameName }
        if !identity.isCheck { window.showWindow(nil) }
        return window
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) { library?.store.close() }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: The menu bar

    private func makeMenu() -> NSMenu {
        let name = AppIdentity.displayName
        func item(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            return item
        }
        let menus: [(String, [NSMenuItem])] = [
            (name, [
                item("About \(name)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), .separator(),
                item("Hide \(name)", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]), .separator(),
                item("Quit \(name)", #selector(NSApplication.terminate(_:)), "q"),
            ]),
            ("File", [
                item("Open Location…", #selector(LivingWindowController.openLocation(_:)), "l"), .separator(),
                item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
            ]),
            ("Edit", [
                item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]), .separator(),
                item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
                item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a"),
            ]),
            ("View", [
                item("Back", #selector(LivingWindowController.goBack(_:)), "["),
                item("Forward", #selector(LivingWindowController.goForward(_:)), "]"),
                item("Reload Page", #selector(LivingWindowController.reloadPage(_:)), "r"), .separator(),
                item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
            ]),
            ("Window", [
                item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
                item("Zoom", #selector(NSWindow.performZoom(_:))),
            ]),
        ]
        let bar = NSMenu()
        for (title, items) in menus {
            let menu = NSMenu(title: title)
            menu.items = items
            let holder = NSMenuItem()
            holder.submenu = menu
            bar.addItem(holder)
            if title == "Window" { NSApp.windowsMenu = menu }
        }
        return bar
    }
}
