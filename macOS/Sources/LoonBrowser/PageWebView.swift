// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit

/// The web view every page is shown in.
///
/// A focused `WKWebView` shows each key equivalent to the page before the menu bar sees it, and
/// passes it on only if the page did not handle it, so a page that cancels Command keys could keep a
/// person from closing its tab (or Peek), opening a new one, typing an address, focusing the sidebar, searching their tabs
/// or leaving full screen. Those commands belong to the browser: their shortcuts are declined here and go on, the usual
/// AppKit way, to the menu bar, which validates and performs them once. Every other key, such as find, zoom and
/// editing shortcuts, still goes to the page first, as do these in a window where their command
/// does not apply (a web app window has only full screen).
@MainActor
final class PageWebView: WKWebView {
    /// The menu bar commands a page may not take over.
    static let browserActions: Set<Selector> = [
        #selector(BrowserWindowController.focusSidebar(_:)),
        #selector(BrowserWindowController.closeTab(_:)),
        #selector(BrowserWindowController.newTab(_:)),
        #selector(BrowserWindowController.openLocation(_:)),
        #selector(BrowserWindowController.showCommandBar(_:)),
        #selector(NSWindow.toggleFullScreen(_:)),
    ]
    /// The commands a page in WebKit's full screen window may not take over either. That window is no `BrowserWindow`,
    /// which takes ⌃⇥ in Loon's own, and answers `selectNextTab:` itself, as every AppKit window does for window tabs, so
    /// the menu bar would stop at it.
    static let fullScreenTabActions: Set<Selector> = [
        #selector(BrowserWindowController.selectNextTab(_:)),
        #selector(BrowserWindowController.selectPreviousTab(_:)),
        #selector(BrowserWindowController.showRecentTabForward(_:)),
        #selector(BrowserWindowController.showRecentTabBackward(_:)),
    ]

    private static var waitingPictures: [@MainActor () -> Void] = []
    private static var picture: UUID?

    /// One picture at a time, whichever page it is of. For a picture of a page with a film, WebKit's one video process
    /// waits up to a second for the film's next frame. A second film's wait started inside that one can take the first
    /// one's end, and then every video in Loon, and the first page itself, stand still for good (seen in macOS 26).
    override func takeSnapshot(with configuration: WKSnapshotConfiguration?,
                               completionHandler: @escaping @MainActor (NSImage?, (any Error)?) -> Void) {
        Self.waitingPictures.append {
            let picture = UUID()
            Self.picture = picture
            super.takeSnapshot(with: configuration) { image, error in
                Self.endPicture(picture)
                completionHandler(image, error)
            }
            // A page standing at its own alert answers only once that is closed, and must not hold up the others.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { Self.endPicture(picture) }
        }
        if Self.picture == nil { Self.waitingPictures.removeFirst()() }
    }

    private static func endPicture(_ ended: UUID) {
        guard picture == ended else { return }
        picture = nil
        if !waitingPictures.isEmpty { waitingPictures.removeFirst()() }
    }

    /// Set by the page area showing this view. A page waiting on its own alert, confirm or prompt would
    /// get a key press only after that dialog is answered, so a Return or Escape that reaches it now
    /// answers the dialog instead. The auto-repeats and release of a press that answered a dialog are
    /// dropped too: WebKit never saw that press go down. Returns whether it took the event.
    var dialogKeyHandler: ((NSEvent) -> Bool)?
    /// Set by a Peek showing this view: Escape closes the Peek before the page sees it. Returns whether it did.
    var escapeHandler: (() -> Bool)?
    static let escapeKeyCode: UInt16 = 53
    /// Set by the page area showing this view: a click into the page, or the page taking the keyboard,
    /// gives its side of a split view the focus before the page handles the click.
    var onFocusRequest: (() -> Void)?
    /// Set by the page's tab: one of the page's documents received text input (`PageSleep.textInputScript`).
    var onTextInput: (() -> Void)?
    /// Set by the page's tab: a document from this host was typed in at a password field (`PageSleep.textInputScript`).
    var onPasswordInput: ((_ host: String) -> Void)?
    /// The latest `runWaitingScript`, and who hears its answer.
    var waitingScript = 0
    var onWaitingScriptAnswer: (@MainActor (Any?) -> Void)?

    func waitingScriptAnswered(_ script: Int, with answer: Any?) {
        guard script == waitingScript, let completion = onWaitingScriptAnswer else { return }
        onWaitingScriptAnswer = nil
        completion(answer is NSNull ? nil : answer)
    }

    /// Routes the answers of `runWaitingScript` to the page's own view.
    final class WaitingScriptMessages: NSObject, WKScriptMessageHandler {
        static let name = "loonWaitingScript"

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                guard let body = message.body as? [Any], body.count == 2, let script = body[0] as? Int else { return }
                (message.webView as? PageWebView)?.waitingScriptAnswered(script, with: body[1])
            }
        }
    }
    /// Set by the page's tab: a frame's `PageMedia.script` reported, by its own identifier. Returns the reply to a
    /// greeting.
    var onMediaMessage: ((String, [String: Any], WKFrameInfo) -> Any?)?

    /// Holds the page to the window WebKit has just moved it to. The constraints that held it in Loon's ended with the move,
    /// and WebKit brings them back after. Without its own the page shrinks to nothing as soon as anything in WebKit's window
    /// is laid out by constraints, as the sidebar's edge is, also from an earlier time: WebKit keeps the window.
    func fillFullScreenWindow() {
        guard let superview else { return }
        fullScreenWindow = window
        // Taken from no place in Loon, the page has no stand-in, and this is the page shown over it when it left.
        fullScreenStandIn = viewAbove is any PageView ? nil : viewAbove
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: superview.topAnchor),
            leadingAnchor.constraint(equalTo: superview.leadingAnchor),
            trailingAnchor.constraint(equalTo: superview.trailingAnchor),
            bottomAnchor.constraint(equalTo: superview.bottomAnchor),
        ])
    }

    /// WebKit's own window while the page is in it.
    private weak var fullScreenWindow: NSWindow?
    private var isInFullScreenWindow: Bool { fullScreenWindow != nil && window === fullScreenWindow }
    /// WebKit is taking the page into full screen or back. It says it is out as the slide back starts when its window was
    /// taken out of full screen, not the page.
    var isSlidingFullScreen: Bool {
        switch fullscreenState {
        case .enteringFullscreen, .exitingFullscreen: true
        case .notInFullscreen: isInFullScreenWindow
        default: false
        }
    }
    /// Waits for the page to be all the way in, to take it out again.
    private var fullScreenArrival: NSKeyValueObservation?
    /// The page left WebKit's window. A busy page is still `isShowingFullScreen` then, until it answers.
    var onFullScreenReturn: (() -> Void)?

    /// Takes WebKit's window out of full screen, as its green button does. Asking the page instead would wait for as long
    /// as the page is busy.
    func exitFullScreen() {
        guard fullScreenArrival == nil else { return }
        if fullscreenState == .enteringFullscreen {
            // macOS ignores a request made while it takes a window in, and takes the next one the turn after.
            fullScreenArrival = observe(\.fullscreenState) { page, _ in
                MainActor.assumeIsolated {
                    DispatchQueue.main.async {
                        page.fullScreenArrival = nil
                        page.exitFullScreen()
                    }
                }
            }
        } else if fullscreenState == .inFullscreen, isInFullScreenWindow, let window, window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let left = fullScreenWindow, window !== left else { return }
        fullScreenWindow = nil
        // WebKit is in the middle of moving the page.
        DispatchQueue.main.async { [weak self] in
            guard let self, window !== left else { return }
            // WebKit takes its window, now empty, off the screen only once the page answers.
            if isShowingFullScreen { left.orderOut(nil) }
            onFullScreenReturn?()
        }
    }

    /// The view that was right above this one as it last left a superview.
    private weak var viewAbove: NSView?
    /// The still picture WebKit puts right above the page, just before it takes it, and leaves in its place in Loon.
    private weak var fullScreenStandIn: NSView?

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        if let superview { viewAbove = superview.subviews.drop { $0 !== self }.dropFirst().first }
    }

    /// Takes the page out of its window for good. A page taken from WebKit's full screen window would leave that window
    /// on the screen, empty, so it leaves full screen first. WebKit then puts it back under the stand-in, which it takes
    /// away only after the page's next redraw: were the page gone by then, the stand-in would stay for good. What
    /// `fullscreenState` says is no guide to any of this: it can say out while the page is still in WebKit's window.
    func removeOnceOutOfFullScreen() {
        if isShowingFullScreen { leaveFullScreen() }
        guard let fullScreenStandIn, fullScreenStandIn.superview != nil else {
            // With no stand-in WebKit has no place to put the page back in, and takes it out of its window itself.
            if !isInFullScreenWindow { removeFromSuperview() }
            return
        }
        // Another page may have taken its place already, and then only the watcher keeps this one until WebKit is done.
        // Any other time the watcher must not: if Loon's window goes first, WebKit never ends, and both would stay for good.
        fullScreenStandIn.addSubview(RemovalWatcher { [weak self, kept = superview == nil ? self : nil] in
            // WebKit is not done with the page this turn: it gives the page's window the keyboard next.
            DispatchQueue.main.async {
                self?.removeFromSuperview()
                _ = kept
            }
        })
    }

    /// Set by the page's tab: the view got another width.
    var onWidthChange: (() -> Void)?

    override func setFrameSize(_ newSize: NSSize) {
        let width = frame.width
        super.setFrameSize(newSize)
        if frame.width != width { onWidthChange?() }
    }

    // MARK: The right-click menu

    /// The link under the latest right-click, as `PageContextMenu.script` reported it; nil when that click was on no
    /// link Loon opens in a tab. Forgotten as a right-click goes down and when the menu closes, so a menu never offers
    /// the link of an earlier click.
    var contextMenuLink: URL?
    /// The text selected under the latest right-click, as `PageContextMenu.script` reported it; forgotten with the link.
    var contextMenuText: String?
    /// Set by the page's tab: what the profile searches with, for the menu's Search with item.
    var searchInput: (() -> AddressInput?)?
    /// Set by the page's tab: the places its link menu offers, in order.
    var linkMenuPlaces: (() -> [PageContextMenu.Place])?
    /// Set by the page's tab: the person chose to open `link` in `place` from the menu.
    var onOpenLink: ((URL, PageContextMenu.Place) -> Void)?
    /// Set by the page's tab: the person chose Search with, whose results are at the address.
    var onSearch: ((URL) -> Void)?

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        PageContextMenu.offer(linkMenuPlaces?() ?? [], for: contextMenuLink, in: menu, target: self,
                              action: #selector(openContextMenuLink(_:)))
        PageContextMenu.offerSearch(contextMenuText, engineName: searchInput?()?.searchEngineName, in: menu, target: self,
                                    action: #selector(searchContextMenuText(_:)))
        PageContextMenu.tidy(menu)
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        contextMenuLink = nil
        contextMenuText = nil
    }

    @objc func openContextMenuLink(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? PageContextMenu.Choice else { return }
        onOpenLink?(choice.link, choice.place)
    }

    /// Search with: the words in a new tab in front, beside the page, with the engine the profile searches with.
    @objc func searchContextMenuText(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String, let input = searchInput?(),
              case .search(_, let url) = input.search(text) else { return }
        onSearch?(url)
    }

    // MARK: Printing

    /// Draws only on the main thread. WebKit's print thread has this view draw before a job if the window draws by
    /// itself, and the views it asks on the way up belong to the main thread, so Swift would stop the app. The drawing
    /// can wait: the window draws again once the job ends. Turning the window's own drawing off before a job is no
    /// substitute, since the end of an earlier job turns it back on at any time.
    override nonisolated func displayIfNeeded() {
        guard Thread.isMainThread else { return }
        MainActor.assumeIsolated { super.displayIfNeeded() }
    }

    // MARK: Dropping a page to split

    /// Whether the drag over this view is at one of the page area's drop places (or is a sidebar page), which the
    /// page area answers; WebKit, which never heard of it, gets the drag back when it moves on to the page.
    private var dragIsSplitDrop = false

    private var splitDropTarget: PageAreaController? { PageAreaController.splitDropTarget(of: self) }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if let operation = splitDropTarget?.dragUpdated(sender) {
            dragIsSplitDrop = true
            return operation
        }
        dragIsSplitDrop = false
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if let operation = splitDropTarget?.dragUpdated(sender) {
            if !dragIsSplitDrop { super.draggingExited(sender) }
            dragIsSplitDrop = true
            return operation
        }
        if dragIsSplitDrop {
            dragIsSplitDrop = false
            return super.draggingEntered(sender)
        }
        return super.draggingUpdated(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if dragIsSplitDrop {
            dragIsSplitDrop = false
            splitDropTarget?.endDropFeedback()
        } else {
            super.draggingExited(sender)
        }
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dragIsSplitDrop ? true : super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard dragIsSplitDrop else { return super.performDragOperation(sender) }
        return splitDropTarget?.performDrop(sender) ?? false
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        guard dragIsSplitDrop else { return super.concludeDragOperation(sender) }
        dragIsSplitDrop = false
    }

    override func mouseDown(with event: NSEvent) {
        onFocusRequest?()
        // A Control-click opens the right-click menu.
        if event.modifierFlags.contains(.control) { contextMenuLink = nil; contextMenuText = nil }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onFocusRequest?()
        contextMenuLink = nil
        contextMenuText = nil
        super.rightMouseDown(with: event)
    }

    override func otherMouseDown(with event: NSEvent) {
        onFocusRequest?()
        super.otherMouseDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocusRequest?() }
        return became
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Declining lets the window offer the key to the menu bar next; the page never sees it.
        if let item = Self.browserCommand(for: event, in: self, menu: NSApp.mainMenu) {
            guard let action = item.action, Self.fullScreenTabActions.contains(action) else { return false }
            return NSApp.sendAction(action, to: Self.windowBehindFullScreen, from: item)
        }
        // WebKit claims every key offered here while the view has the keyboard, and only then.
        if window?.firstResponder === self, dialogKeyHandler?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if dialogKeyHandler?(event) == true { return }
        if event.keyCode == Self.escapeKeyCode, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            // WebKit would leave full screen too, but only once the page has the key.
            if isInFullScreenWindow { return exitFullScreen() }
            if escapeHandler?() == true { return }
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if dialogKeyHandler?(event) == true { return }
        super.keyUp(with: event)
    }

    /// The menu item of a browser command whose shortcut `event` is, when the window showing `view`
    /// can perform it now; nil for every other key.
    static func browserCommand(for event: NSEvent, in view: NSView, menu: NSMenu?) -> NSMenuItem? {
        guard event.type == .keyDown, let menu else { return nil }
        let modifiers: NSEvent.ModifierFlags = [.command, .shift, .option, .control]
        let pressed = event.modifierFlags.intersection(modifiers)
        let isFullScreen = (view as? PageWebView)?.isInFullScreenWindow == true
        var actions = pressed.contains(.command) ? browserActions : []
        if isFullScreen { actions.formUnion(fullScreenTabActions) }
        guard !actions.isEmpty else { return nil }
        // On a non-Latin layout the Command variant of the key is the Latin letter the menu bar matches.
        let keys = Set([event.charactersIgnoringModifiers, event.characters, event.characters(byApplyingModifiers: .command)]
            .compactMap { $0?.lowercased() }.filter { !$0.isEmpty })
        guard let item = items(in: menu).first(where: { item in
            guard let action = item.action, actions.contains(action), !item.keyEquivalent.isEmpty else { return false }
            var mask = item.keyEquivalentModifierMask.intersection(modifiers)
            // An upper-case key equivalent implies Shift.
            if item.keyEquivalent != item.keyEquivalent.lowercased() { mask.insert(.shift) }
            return mask == pressed && keys.contains(item.keyEquivalent.lowercased())
        }), let action = item.action else { return nil }
        // Only a command this window performs now: elsewhere the key stays the page's, as before.
        let handler = fullScreenTabActions.contains(action) ? windowBehindFullScreen : responder(to: action, from: view)
        guard let target = item.target ?? handler else { return nil }
        if let validating = target as? NSMenuItemValidation, !validating.validateMenuItem(item) { return nil }
        return item
    }

    /// Loon's window behind WebKit's, which cannot be the main one.
    private static var windowBehindFullScreen: AnyObject? { NSApp.mainWindow?.delegate as? BrowserWindowController }

    /// Every item of `menu` and its submenus.
    private static func items(in menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in [item] + (item.submenu.map(items(in:)) ?? []) }
    }

    /// What the menu bar would send `action` to from `view`: the first object in its responder chain,
    /// or its window's delegate, that handles it.
    static func responder(to action: Selector, from view: NSView) -> AnyObject? {
        var responder: NSResponder? = view
        while let current = responder {
            if current.responds(to: action) { return current }
            responder = current.nextResponder
        }
        if let delegate = view.window?.delegate, delegate.responds(to: action) { return delegate }
        return nil
    }
}

/// Runs `onRemoval` once the view it was added to has been taken out of its window and its superview.
private final class RemovalWatcher: NSView {
    private var onRemoval: (() -> Void)?

    init(onRemoval: @escaping () -> Void) {
        self.onRemoval = onRemoval
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window == nil, superview?.superview == nil else { return }
        onRemoval?()
        onRemoval = nil
    }
}
