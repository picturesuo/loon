// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// App delegate for an interactive launch.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let options: LaunchOptions
    var browser: BrowserApplication?
    private(set) var errorWindow: NSWindow?
    /// A hidden run (tests) opens the library hidden and never orders the error window on screen.
    var hidden = false
    /// How many times the error window was put in front (a hidden run counts it instead of showing it).
    private(set) var errorWindowShowings = 0
    /// Links other apps handed over while the library was not open, oldest first; they open once it does.
    private(set) var heldLinks: [URL] = []
    /// Why the library did not open, while the error window says so.
    private(set) var libraryProblem: LibraryOpenProblem?
    /// Test seam: stands in for opening the library, to give errors a scratch folder cannot, such as a full disk.
    var openBrowserOverride: (() throws -> BrowserApplication)?
    /// Finds another running copy of Loon for Switch to Loon. Tests stand one in.
    var findRunningCopy: () -> RunningCopy? = { NSRunningApplication.otherCopyOfThisApp() }
    /// Ends the app; tests record it instead.
    var quit: () -> Void = { NSApp.terminate(nil) }
    /// Tells AppKit whether a quit it was asked to wait for goes on; tests record it instead.
    var replyToTerminate: (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }
    /// Where a launch deletes copies of Arc's files left behind: the temporary folder, or in a hidden run only a folder
    /// its test names, since other test runs share the temporary folder and may be reading their own copies.
    var arcCopiesFolder: URL?
    /// The date a file set aside is named after; tests fix it.
    var now: () -> Date = Date.init

    init(options: LaunchOptions) {
        self.options = options
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        openLibrary()
        NSRunningApplication.comeForwardAtLaunch()
        // After the window: the Dock shows the bundle's icon for that moment either way.
        AppIconController.shared.start()
    }

    /// `startingNew` is the person's word that a new library may open although copies of an earlier one are there.
    func openLibrary(startingNew: Bool = false) {
        // Copies of Arc's files that a quit or crash left mid-read hold its sites and user names. Deleted here, while no
        // library is open, so no import of this run can be reading one.
        if let folder = hidden ? arcCopiesFolder : FileManager.default.temporaryDirectory {
            ArcSignIns.removeLeftoverCopies(in: folder)
        }
        do {
            let browser = try openBrowserOverride?() ?? BrowserApplication(
                dataDirectory: options.dataDirectory, earlierLibraries: options.earlierLibraries,
                identifierMove: options.identifierMove,
                downloadsDirectory: options.downloadsDirectory, searchTemplateOverride: options.searchTemplate,
                hidden: hidden, arcDirectory: options.arcDirectory, startsNewLibrary: startingNew)
            self.browser = browser
            // Set before the first window opens, so its sidebar holds the offers the welcome makes itself.
            browser.welcomeDue = !hidden && !browser.store.seenWelcome
            let window = browser.openLaunchWindow(urls: options.startURLs,
                                                  recovery: LaunchRecovery(directory: options.dataDirectory,
                                                                           shiftHeld: NSEvent.modifierFlags.contains(.shift)))
            if !hidden {
                if browser.welcomeDue { browser.showWelcome(in: window) } else { browser.startDefaultBrowserOffer() }
                browser.startFetchingMissingIcons()
                browser.watchScreenshots(in: nil)
                browser.startDailyBackups()
                browser.updates.start()
            }
            errorWindow?.close()
            errorWindow = nil
            libraryProblem = nil
            let links = heldLinks
            heldLinks = []
            openFromOtherApp(links, in: browser)
        } catch {
            showLibraryError(error)
        }
    }

    private var database: URL { options.dataDirectory.appending(path: StorageNames.database) }

    /// The library could not be opened. Say why and offer what can put it right; the file that did not open is only
    /// ever renamed beside it, never deleted, repaired or changed.
    private func showLibraryError(_ error: Error) {
        let problem = LibraryOpenProblem(error)
        let copies = problem.offersCopies ? LibraryCopy.all(of: database) : []
        let runningCopy = problem == .inUse && findRunningCopy() != nil
        libraryProblem = problem
        let view = LibraryErrorView(message: problem.message(copies: copies, runningCopy: runningCopy), copies: copies,
                                    actions: problem.actions(copies: copies, runningCopy: runningCopy))
        view.onAction = { [weak self] action in self?.perform(action) }
        let window = errorWindow ?? NSWindow(contentRect: view.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Loon"
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.setContentSize(view.fittingSize)
        errorWindow = window
        showErrorWindow()
    }

    private func showErrorWindow() {
        guard let errorWindow else { return }
        errorWindowShowings += 1
        guard !hidden else { return }
        errorWindow.center()
        errorWindow.makeKeyAndOrderFront(nil)
    }

    private func perform(_ action: LibraryErrorView.Action) {
        switch action {
        case .quit: quit()
        case .showInFinder:
            let isThere = FileManager.default.fileExists(atPath: database.path(percentEncoded: false))
            NSWorkspace.shared.activateFileViewerSelecting([isThere ? database : options.dataDirectory])
        case .tryAgain: openLibrary()
        case .startNew:
            recover(startingNew: true) { try LibraryRecovery.setAside(database, as: libraryProblem?.setAside ?? .damaged, on: now()) }
        case .openCopy:
            guard let copy = (errorWindow?.contentView as? LibraryErrorView)?.selectedCopy else { return }
            recover {
                try LibraryRecovery.putBack(copy, to: database, settingAsideAs: libraryProblem?.setAside ?? .damaged, on: now())
            }
        case .switchToRunningCopy:
            // A copy that has quit since the window showed leaves the library free to open here.
            guard let copy = findRunningCopy(), copy.bringForward() else { return openLibrary() }
            // Links held here would be lost with this copy, so it stays until they can open.
            if heldLinks.isEmpty { quit() }
        }
    }

    /// Changes the library's files as `change` does, then opens the library; says why when the change fails.
    private func recover(startingNew: Bool = false, _ change: () throws -> Void) {
        do {
            try change()
        } catch {
            return showLibraryError(error)
        }
        openLibrary(startingNew: startingNew)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Typed note text that could not be saved is lost only when the person says so for every window; a
        // Cancel in any window keeps every window's text, so nothing is dropped until the quit is certain.
        let easels = browser?.windows.compactMap(\.easel) ?? []
        guard easels.allSatisfy({ $0.saveTextOrAskToDiscard() }) else { return .terminateCancel }
        // A quit ends every download, so it asks first; asked before any note text is dropped, so its Cancel keeps
        // that too.
        let downloads = browser?.downloads.running ?? []
        if let browser, !downloads.isEmpty,
           !browser.confirm(.quit(stopping: downloads.map(\.filename)), in: browser.frontWindow) {
            return .terminateCancel
        }
        easels.forEach { $0.discardUnsavedText() }
        // The quit goes on once every download has stopped and every sign-in is kept, whichever ends last. Neither is
        // done before this returns.
        var waits = 0
        let goOn: @MainActor () -> Void = { [replyToTerminate] in
            waits -= 1
            if waits == 0 { replyToTerminate(true) }
        }
        if let browser {
            if browser.keepSignIns(then: goOn) { waits += 1 }
            if !downloads.isEmpty {
                waits += 1
                browser.downloads.cancelAll(then: goOn)
            }
        }
        return waits > 0 ? .terminateLater : .terminateNow
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if let browser {
            if !hasVisibleWindows { browser.openWindow() }
        } else {
            showErrorWindow()
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let browser else { return heldLinks.append(contentsOf: urls) }
        openFromOtherApp(urls, in: browser)
    }

    private func openFromOtherApp(_ urls: [URL], in browser: BrowserApplication) {
        browser.openFromOtherApp(urls)
        // Loon claims HTML documents so macOS lists it as a browser, and macOS can then hand it a file it cannot show.
        // Boost links and `.loonboost` files are the exception: they ask to add their Boost (`openSharedBoosts`).
        if let refused = urls.first(where: { !AddressInput.isWebAddress($0) && !SharedBoost.isBoostAddress($0) }) {
            let name = refused.isFileURL ? refused.lastPathComponent : refused.absoluteString
            browser.frontWindow?.sidebar.showNotice("Loon didn’t open “\(name)”. It opens web addresses and Boosts.", style: .refusal)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        browser?.shutDown()
        ChromiumEngine.shutDown()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func newWindow(_ sender: Any?) {
        guard let browser else { return showErrorWindow() }
        browser.openWindow(space: browser.frontWindow?.spaceID)
    }
    /// ⌥⌘N, from any Loon window: an empty little window, its address field ready for typing.
    @objc func newLittleWindow(_ sender: Any?) { browser?.openLittleWindow(url: nil) }
    /// ⇧⌘N from no window, or from a window that is not a browser's; a browser window answers it itself.
    @objc func newPrivateWindow(_ sender: Any?) { browser?.openPrivateWindow() }
    @objc func showReleaseNotes(_ sender: Any?) { browser?.presentNews(in: browser?.frontWindow?.window) }
    /// Help > Welcome to Loon: the first-run welcome again, over the front window.
    @objc func showWelcome(_ sender: Any?) {
        guard let browser else { return }
        browser.showWelcome(in: browser.frontWindow ?? browser.windows.first)
    }

    /// Help > Send Feedback… and Report a Bug…: the feedback window, over the front browser window.
    @objc func sendFeedback(_ sender: Any?) { showFeedback(.idea) }
    @objc func reportBug(_ sender: Any?) { showFeedback(.bug) }

    private func showFeedback(_ kind: Feedback.Kind) {
        guard let browser else { return }
        FeedbackWindowController.show(kind, application: browser, over: browser.frontWindow)
    }

    /// Loon > Settings… (⌘,) with no browser window in front, on the profile of the browser window last in front.
    @objc func showSettings(_ sender: Any?) {
        guard let browser else { return }
        SettingsWindowController.show(for: browser, profile: browser.frontWindow?.profileID)
    }

    @objc func checkForUpdates(_ sender: Any?) { browser?.updates.check() }

    /// Loon > Make Loon the Default Browser…: macOS asks the person to confirm.
    @objc func makeDefaultBrowser(_ sender: Any?) { browser?.makeDefaultBrowser(from: browser?.frontWindow) }
}

extension AppDelegate: MenuDeciding {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { menuDecision(menuItem) ?? false }

    func menuDecision(_ menuItem: NSMenuItem) -> Bool? {
        switch menuItem.action {
        case #selector(newLittleWindow(_:)): return browser != nil
        case #selector(checkForUpdates(_:)): return browser?.updates.canCheck == true
        case #selector(makeDefaultBrowser(_:)):
            guard let browser else { return false }
            let isDefault = browser.defaultBrowser.isDefault
            menuItem.title = isDefault ? "Loon Is the Default Browser" : "Make Loon the Default Browser…"
            return !isDefault && browser.canAskForDefaultBrowser
        case #selector(newWindow(_:)), #selector(newPrivateWindow(_:)), #selector(showSettings(_:)), #selector(showWelcome(_:)),
             #selector(showReleaseNotes(_:)):
            return true
        case #selector(sendFeedback(_:)), #selector(reportBug(_:)): return browser != nil
        default: return nil
        }
    }
}
