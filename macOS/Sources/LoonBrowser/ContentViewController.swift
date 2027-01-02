// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import WebKit

/// One page area (the page shown alone, or one pane of a split view): the shown tab's web view with a thin
/// load progress line along its top, and the shell-drawn states that replace or sit over it (start and
/// empty states, load error, crash, prompts, find). Only a page shown in a split has its own navigation header.
@MainActor
final class ContentViewController: NSViewController {

    /// What the page area says when there is no live page to show.
    enum Placeholder: Equatable {
        case nothingSelected
        case emptySpace(String)
        /// A kept tab or app whose page was closed; its row stays.
        case unloaded(String, noun: String)
    }

    /// The window that owns this page area (a browser or web app window).
    weak var presenter: AnyObject?
    private(set) weak var shownTab: BrowserTab?

    let progressBar = ProgressLine()
    private(set) var boostEditor: BoostEditor?

    /// Shows `editor` floating over the page's top-right corner, as the find bar floats, so the page keeps its width
    /// while it is styled; nil takes the shown one away.
    func showEditor(_ editor: BoostEditor?) {
        defer { (presenter as? BrowserWindowController)?.sidebar.refreshBoostButton() }
        boostEditor?.stopZap()
        if let boostEditor { Motion.remove(boostEditor.view) }
        boostEditor?.removeFromParent()
        boostEditor = editor
        guard let editor else { return }
        addChild(editor)
        editor.pane = self
        editor.dismiss = { [weak self] in self?.showEditor(nil) }
        let panel = editor.view
        panel.translatesAutoresizingMaskIntoConstraints = false
        // Above the page and Zap's overlay, which lies on the page, so the panel stays usable while zapping.
        view.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor, constant: -12),
            panel.topAnchor.constraint(equalTo: webContainer.topAnchor, constant: 12),
            // Below the page area's floor the panel runs past its bottom rather than crushing its controls.
            panel.bottomAnchor.constraint(lessThanOrEqualTo: webContainer.bottomAnchor, constant: -12).withPriority(.init(999)),
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: webContainer.leadingAnchor, constant: 12)
        ])
        Motion.fadeIn(panel)
    }

    let webContainer = NSView()
    let startView = StartView()
    let problemView = ProblemView()
    let promptBar = PromptBar()
    let noAnswerBar = NoAnswerBar()
    let findBar = FindBar()
    let finder = PageFinder()
    /// The window's extension toolbar. It lives in the sidebar, under the address field.
    let extensionActions = ExtensionActionBar()
    private weak var hostedPage: (any PageView)?
    /// Keeps the find bar under a page prompt while one is showing, so the two never overlap.
    private var findBelowPrompt: NSLayoutConstraint!
    /// Keep the prompt and the find bar under the no-answer bar while it shows.
    private var promptBelowNoAnswer: NSLayoutConstraint!
    private var findBelowNoAnswer: NSLayoutConstraint!
    /// The navigation the last search ran on; a new document (reload, redirect, link) makes its answer stale.
    private var foundNavigation: Int?
    /// Called by the start view's button for an unloaded kept tab.
    var onReopen: (() -> Void)?
    /// Called after the extension toolbar is rebuilt for the shown page.
    var onExtensionActionsReload: (() -> Void)?
    /// The page the window's extension toolbar acts on, when that is not this area's own page: in a
    /// split view the toolbar follows the side with the keyboard, and the other side shows none.
    var extensionActionsTab: (() -> BrowserTab?)?

    // MARK: Split view

    /// Called when the person clicks into this area or its page takes the keyboard, so its side gets the focus.
    var onFocusRequest: ((ContentViewController) -> Void)?
    /// Told about a page about to leave this pane while it is still on screen, so its picture can be taken.
    var onPageWillLeave: ((BrowserTab) -> Void)?
    private(set) var paneHeader: SplitPaneHeader?
    private var bodyTop: NSLayoutConstraint!
    /// Outlines the side that has the keyboard while a split is shown.
    let focusRing = FocusRingView()
    /// Where this pane sits in a split view; nil while it shows its page alone.
    var position: SplitPosition? {
        didSet { if position != oldValue { updateSplitPresentation() } }
    }
    /// Whether this side has the keyboard: the window's address field, back, reload, find and zoom act on its page.
    var isFocusedPane = true {
        didSet { if isFocusedPane != oldValue { updateSplitPresentation() } }
    }
    /// The empty pane Open in Split View adds before a page is chosen for it.
    var isWaitingForPage = false {
        didSet {
            guard isWaitingForPage != oldValue else { return }
            updateSplitPresentation()
            refresh(shownTab)
        }
    }

    override func loadView() {
        let root = PaneView()
        root.onMouseDown = { [weak self] in
            guard let self else { return }
            self.onFocusRequest?(self)
        }
        extensionActions.translatesAutoresizingMaskIntoConstraints = false
        extensionActions.presenter = self
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        focusRing.translatesAutoresizingMaskIntoConstraints = false
        focusRing.isHidden = true

        webContainer.wantsLayer = true
        webContainer.layer?.masksToBounds = true
        webContainer.translatesAutoresizingMaskIntoConstraints = false
        for overlay in [startView, problemView] as [NSView] {
            overlay.translatesAutoresizingMaskIntoConstraints = false
            overlay.isHidden = true
        }
        promptBar.translatesAutoresizingMaskIntoConstraints = false
        promptBar.isHidden = true
        noAnswerBar.translatesAutoresizingMaskIntoConstraints = false
        noAnswerBar.isHidden = true
        findBar.translatesAutoresizingMaskIntoConstraints = false
        findBar.isHidden = true

        root.addSubview(webContainer)
        root.addSubview(startView)
        root.addSubview(problemView)
        root.addSubview(progressBar)
        root.addSubview(focusRing)
        root.addSubview(promptBar)
        root.addSubview(noAnswerBar)
        root.addSubview(findBar)

        bodyTop = webContainer.topAnchor.constraint(equalTo: root.topAnchor)
        findBelowPrompt = findBar.topAnchor.constraint(greaterThanOrEqualTo: promptBar.bottomAnchor, constant: 8)
        promptBelowNoAnswer = promptBar.topAnchor.constraint(greaterThanOrEqualTo: noAnswerBar.bottomAnchor, constant: 8)
        findBelowNoAnswer = findBar.topAnchor.constraint(greaterThanOrEqualTo: noAnswerBar.bottomAnchor, constant: 8)
        NSLayoutConstraint.activate([
            // Only a preference: below the text's own compression resistance, so with a prompt showing the find
            // bar moves down instead of squashing the prompt's text to nothing.
            findBar.topAnchor.constraint(equalTo: webContainer.topAnchor, constant: 10).withPriority(.defaultLow),
            findBar.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor, constant: -14),
            findBar.leadingAnchor.constraint(greaterThanOrEqualTo: webContainer.leadingAnchor, constant: 14),
            findBar.widthAnchor.constraint(equalToConstant: 340).withPriority(.defaultHigh),

            // Each page area's own load progress, along the top of its page.
            progressBar.leadingAnchor.constraint(equalTo: webContainer.leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor),
            progressBar.topAnchor.constraint(equalTo: webContainer.topAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 2),

            focusRing.topAnchor.constraint(equalTo: root.topAnchor),
            focusRing.leadingAnchor.constraint(equalTo: webContainer.leadingAnchor),
            focusRing.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor),
            focusRing.bottomAnchor.constraint(equalTo: webContainer.bottomAnchor),

            bodyTop,
            webContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            webContainer.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            // A preference, so a no-answer bar above can push it down.
            promptBar.topAnchor.constraint(equalTo: webContainer.topAnchor, constant: 10).withPriority(.defaultHigh),
            promptBar.centerXAnchor.constraint(equalTo: webContainer.centerXAnchor),
            promptBar.widthAnchor.constraint(lessThanOrEqualTo: webContainer.widthAnchor, constant: -24),
            // Narrower only where the page is: one side of a split view can be 320 pt wide.
            promptBar.widthAnchor.constraint(equalToConstant: PromptBar.width).withPriority(.init(999)),

            noAnswerBar.topAnchor.constraint(equalTo: webContainer.topAnchor, constant: 10),
            noAnswerBar.centerXAnchor.constraint(equalTo: webContainer.centerXAnchor),
            noAnswerBar.widthAnchor.constraint(lessThanOrEqualTo: webContainer.widthAnchor, constant: -24),
        ])
        for overlay in [startView, problemView] as [NSView] {
            NSLayoutConstraint.activate([
                overlay.topAnchor.constraint(equalTo: webContainer.topAnchor),
                overlay.leadingAnchor.constraint(equalTo: webContainer.leadingAnchor),
                overlay.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor),
                overlay.bottomAnchor.constraint(equalTo: webContainer.bottomAnchor),
            ])
        }
        problemView.actionButton.target = self
        problemView.actionButton.action = #selector(problemAction)
        startView.actionButton.target = self
        startView.actionButton.action = #selector(reopen)
        promptBar.onAnswer = { [weak self] prompt, response in
            self?.shownTab?.answer(prompt, with: response)
        }
        noAnswerBar.onStop = { [weak self] in self?.shownTab?.stopLoading() }
        findBar.onQueryChange = { [weak self] _ in self?.findQueryChanged() }
        findBar.onNext = { [weak self] in self?.findNext() }
        findBar.onPrevious = { [weak self] in self?.findPrevious() }
        findBar.onDismiss = { [weak self] in self?.dismissFind() }
        view = root
    }

    /// Applies a space's customization: its accent colors the progress line and the split view's focus outline.
    func apply(_ settings: SpaceSettings) {
        progressBar.color = NSColor(settings.accent)
        focusRing.color = NSColor(settings.accent)
    }

    /// The outline says which pane has the keyboard; VoiceOver reads each pane as a group named for where it is.
    private func updateSplitPresentation() {
        guard isViewLoaded else { return }
        let split = position != nil
        if split, paneHeader == nil {
            let header = SplitPaneHeader(pane: self)
            header.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(header, positioned: .below, relativeTo: focusRing)
            NSLayoutConstraint.activate([
                header.topAnchor.constraint(equalTo: view.topAnchor), header.heightAnchor.constraint(equalToConstant: SplitPaneHeader.height),
                header.leadingAnchor.constraint(equalTo: view.leadingAnchor), header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
            paneHeader = header
        }
        paneHeader?.isHidden = !split
        bodyTop.constant = split ? SplitPaneHeader.height : 0
        view.wantsLayer = true
        view.layer?.cornerRadius = split ? PageAreaController.islandRadius : 0
        view.layer?.masksToBounds = split
        focusRing.isHidden = !split || !isFocusedPane
        (parent as? PageAreaController)?.updateFocusGlow()
        view.setAccessibilityElement(split)
        view.setAccessibilityRole(split ? .group : nil)
        let name = position?.paneLabel ?? ""
        view.setAccessibilityLabel(split ? (isWaitingForPage ? "\(name), empty" : isFocusedPane ? "\(name), focused" : name) : nil)
        followExtensionActionsTab()
    }

    private func navigatePane(_ action: (BrowserTab) -> Void) {
        guard position != nil, let tab = shownTab, let browser = presenter as? BrowserWindowController else { return }
        browser.focus(self)
        action(tab)
        browser.focusShownPage()
    }

    /// Makes this pane the focused one before one of its header buttons moves its page.
    func focusForNavigation() { (presenter as? BrowserWindowController)?.focus(self) }

    @objc func paneBack() { navigatePane { $0.goBack() } }
    @objc func paneForward() { navigatePane { $0.goForward() } }
    @objc func paneReload() { navigatePane { $0.reload() } }
    /// A click on the site in the header: the launcher, aimed at this pane, with the page's address in it to change.
    @objc func paneSearch() {
        guard let browser = presenter as? BrowserWindowController else { return }
        if isWaitingForPage { return browser.reopenPendingLauncher() }
        guard position != nil, let tab = shownTab else { return }
        browser.focus(self)
        browser.showLauncher(editing: tab.addressDisplay.link)
    }
    @objc func removePane() {
        if isWaitingForPage {
            let browser = presenter as? BrowserWindowController
            browser?.cancelPendingPane()
            browser?.focusShownPage()
            return
        }
        guard position != nil, let id = shownTab?.nodeID else { return }
        (presenter as? BrowserWindowController)?.removeFromSplitView(id)
    }

    /// Shows `tab`, or a placeholder. Only the shown tab's web view is in the view tree; the
    /// others stay alive, detached, with their page state intact, until they sleep (`PageSleep`).
    /// - Parameter createsPage: false hosts the tab without creating a page it does not have yet: the pane shows
    ///   an empty page background until `createPageIfNeeded()`.
    func show(_ tab: BrowserTab?, placeholder: Placeholder = .nothingSelected, createsPage: Bool = true) {
        // A closed page never comes back; showing it would create a new, orphaned web view.
        let tab = tab?.isClosed == true ? nil : tab
        if tab !== shownTab {
            if boostEditor != nil { showEditor(nil) }
            forgetFindResult()
            if let leaving = shownTab { onPageWillLeave?(leaving) }
        }
        shownTab = tab
        startView.configure(tab == nil ? placeholder : nil)
        // A web app with no page yet (its address became a download) still reads as itself, and says why.
        if let name = tab?.appName, !name.isEmpty {
            startView.show(title: name, hint: "Its address gives a file to download, not a page. Go to Home Page in its sidebar menu downloads it again.")
        }
        // Read before the page is made: a new one has nothing drawn yet to put in the old one's place.
        let isDrawn = tab.map { $0.hasPageView && !$0.isLoading } ?? false
        let webView = tab.flatMap { $0.isBlank ? nil : createsPage ? $0.ensurePage() : $0.pageView }
        // A full screen page stays in WebKit's window, which puts it back here itself; taking it would leave that window empty.
        let staysInFullScreen = webView?.isFullScreen(outside: view.window) == true
        // So does one in the small video window while this window is on another desktop.
        let staysOut = staysInFullScreen || tab.map { $0.context.smallVideo?.keeps($0, from: view.window) == true } == true
        if hostedPage !== webView || (webView?.superview !== webContainer && !staysOut) {
            // Another page is shown here, so the full screen one must not keep covering it.
            if let hostedPage, hostedPage !== webView, hostedPage.isFullScreen(outside: view.window) { hostedPage.leaveFullScreen() }
            // In a split view the other side may already have taken this area's last page; leave it there.
            let leaving = hostedPage?.superview === webContainer ? hostedPage : nil
            // Back before it was taken out: its constraints from last time go.
            if webView?.superview === webContainer { webView?.removeFromSuperview() }
            if let leaving, leaving !== webView {
                // A page put back in the window can miss its first frame, which would show the empty page area. The
                // page before it lies behind it for that long.
                if isDrawn, Motion.plays(in: webContainer) {
                    // Taken out, it would have let go of the keyboard.
                    if let window = view.window, let keyboard = window.firstResponder as? NSView, keyboard.isDescendant(of: leaving) {
                        window.makeFirstResponder(nil)
                    }
                    Motion.after(0.05) { [weak self, weak leaving] in
                        guard let self, let leaving, leaving !== hostedPage, leaving.superview === webContainer else { return }
                        leaving.removeFromSuperview()
                    }
                } else {
                    leaving.removeFromSuperview()
                }
            }
            if let webView {
                if !staysOut {
                    webView.translatesAutoresizingMaskIntoConstraints = false
                    webContainer.addSubview(webView)
                    NSLayoutConstraint.activate([
                        webView.topAnchor.constraint(equalTo: webContainer.topAnchor),
                        webView.leadingAnchor.constraint(equalTo: webContainer.leadingAnchor),
                        webView.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor),
                        webView.bottomAnchor.constraint(equalTo: webContainer.bottomAnchor),
                    ])
                }
                // A Return or Escape the page gets while it waits on its dialog answers the dialog instead,
                // and the rest of a press that answered a dialog never reaches the page.
                webView.dialogKeyHandler = { [weak self, weak webView] event in
                    guard let self, let webView, self.hostedPage === webView else { return false }
                    if self.promptBar.isRestOfAnsweringPress(event) { return true }
                    guard PromptBar.answers(event), self.focusShownDialog() else { return false }
                    return self.promptBar.answer(key: event)
                }
                // A click into the page, or the page taking the keyboard, focuses its side of a split view.
                webView.onFocusRequest = { [weak self, weak webView] in
                    guard let self, let webView, self.hostedPage === webView else { return }
                    self.onFocusRequest?(self)
                }
            }
            hostedPage = webView
        }
        refresh(tab)
        followExtensionActionsTab()
    }

    /// An easel's canvas shown over the page area in place of a page; its window keeps the controller.
    private(set) weak var shownEasel: NSView?

    func showEasel(_ easel: NSView?) {
        guard easel !== shownEasel else { return }
        shownEasel?.removeFromSuperview()
        shownEasel = easel
        guard let easel else { return }
        easel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(easel, positioned: .above, relativeTo: problemView)
        NSLayoutConstraint.activate([
            easel.topAnchor.constraint(equalTo: webContainer.topAnchor),
            easel.leadingAnchor.constraint(equalTo: webContainer.leadingAnchor),
            easel.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor),
            easel.bottomAnchor.constraint(equalTo: webContainer.bottomAnchor),
        ])
    }

    /// Creates and hosts the page of the tab shown here, when it was shown without one.
    func createPageIfNeeded() {
        guard let tab = shownTab, !tab.isClosed, !tab.isBlank, !tab.hasPageView || hostedPage !== tab.pageView else { return }
        show(tab)
    }

    func refreshProgress(_ tab: BrowserTab?) {
        guard tab === shownTab else { return }
        progressBar.set(progress: tab?.estimatedProgress ?? 0, visible: tab?.isLoading ?? false, of: tab)
    }

    /// The page the extension toolbar acts on.
    private var extensionActionsTarget: BrowserTab? { extensionActionsTab.map { $0() } ?? shownTab }

    /// Rebuilds the extension toolbar for the page it acts on now.
    func reloadExtensionActions() {
        extensionActions.reload(for: extensionActionsTarget)
        onExtensionActionsReload?()
    }

    /// Rebuilds the extension toolbar only if the page it acts on changed. What changes the actions themselves (an
    /// install, a badge) calls `reloadExtensionActions`.
    func followExtensionActionsTab() {
        guard !extensionActions.isShowing(extensionActionsTarget) else { return }
        reloadExtensionActions()
    }

    func refresh(_ tab: BrowserTab?) {
        guard tab === shownTab else { return }
        if let boostEditor, boostEditor.boost?.site != Boost.site(of: tab?.committedURL) { showEditor(nil) }
        (presenter as? BrowserWindowController)?.showAwaitedBoost()
        if position != nil { paneHeader?.refresh(tab, waiting: isWaitingForPage) }
        refreshProgress(tab)
        startView.isHidden = !(tab?.isBlank ?? true) && tab?.hasNoPage != true

        // Shown first, on its own line: `hostedPage?.isHidden = ` skips its right side while there is no page view, and
        // an address that fails before one is made still has to say so.
        let hasProblem = problemView.show(problemOf: tab)
        hostedPage?.isHidden = hasProblem
        if foundNavigation != nil, tab?.committedNavigationCount != foundNavigation { forgetFindResult() }
        if !canFind, isFindOpen { closeFind() }

        let promptHadKeyboard = promptBar.hasKeyboard
        if let prompt = tab?.prompts.first {
            let isNew = promptBar.prompt !== prompt
            promptBar.configure(with: prompt, icon: tab?.context.favoriteIcons.artwork(for: prompt.origin?.url)) // lint-allow: site-icon-plate configure(with:icon:) plates it
            Motion.set(promptBar, hidden: false)
            // A page waiting on its own dialog would get a key only after the answer, so a dialog that
            // appears over the focused page (or follows one that had the keyboard) takes the keyboard.
            if isNew, prompt.blocksPage, promptHadKeyboard || keyboardIsOnPage { promptBar.takeKeyboard() }
        } else {
            promptBar.clear()
            Motion.set(promptBar, hidden: true)
            if promptHadKeyboard { focusPage() }
        }
        findBelowPrompt.isActive = !promptBar.isHidden
        let waits = noAnswerBar.show(waitOf: hasProblem ? nil : tab)
        promptBelowNoAnswer.isActive = waits
        findBelowNoAnswer.isActive = waits
    }

    // MARK: Keyboard

    /// Whether the keyboard is on the shown page, or nowhere in this window.
    private var keyboardIsOnPage: Bool {
        guard let window = view.window else { return false }
        // With the keyboard nowhere, only the side that has the focus takes it for its dialog.
        guard let responder = window.firstResponder, responder !== window else { return isFocusedPane }
        guard let hostedPage, let view = responder as? NSView else { return false }
        return view === hostedPage || view.isDescendant(of: hostedPage)
    }

    /// Gives the shown page's dialog the keyboard while the page waits on it; false when there is none.
    @discardableResult
    func focusShownDialog() -> Bool {
        guard !promptBar.isHidden, promptBar.prompt?.blocksPage == true else { return false }
        promptBar.takeKeyboard()
        return true
    }

    /// Hands the keyboard to the shown page, or to its dialog while the page waits on one.
    private func focusPage() {
        guard let window = view.window, !focusShownDialog() else { return }
        if let hostedPage, canFind { window.makeFirstResponder(hostedPage.keyView) } else { window.makeFirstResponder(nil) }
    }

    // MARK: Find in page

    /// Whether the shown page can be searched: a live page that is on screen, not crashed or failed.
    var canFind: Bool {
        guard let tab = shownTab, let page = tab.pageView, page === hostedPage else { return false }
        return !tab.isCrashed && tab.pageError == nil
    }

    /// Whether Find Next and Previous have a page and a query to work with.
    var canFindAgain: Bool { canFind && !findBar.query.isEmpty }

    var isFindOpen: Bool { !findBar.isHidden }

    /// Shows the find bar and puts the caret in its field, with the last query selected.
    func showFind(focusing: Bool = true) {
        guard canFind else { return }
        findBar.isHidden = false
        if focusing { findBar.focus() }
    }

    func findNext() { search(backwards: false) }
    func findPrevious() { search(backwards: true) }

    /// Closes the bar and hands the keyboard back to the page. The match stays selected in the page.
    func dismissFind() { closeFind() }

    private func closeFind() {
        guard isFindOpen else { return }
        forgetFindResult()
        hostedPage?.endFind()
        let hadFocus = findBar.isEditing
        findBar.isHidden = true
        if hadFocus { focusPage() }
    }

    /// Typing searches as you go, from the current match, so the match follows the query.
    private func findQueryChanged() {
        if findBar.query.isEmpty { forgetFindResult() } else { search(backwards: false, fromMatchStart: true) }
    }

    /// `fromMatchStart` is for typing: WebKit searches from the end of the selection, so the selection
    /// is collapsed to its start first and a longer query finds the match it extends instead of the next one.
    private func search(backwards: Bool, fromMatchStart: Bool = false) {
        guard canFind, let tab = shownTab, let page = tab.pageView else { return }
        if !isFindOpen { showFind(focusing: false) }
        let query = findBar.query
        guard !query.isEmpty else {
            forgetFindResult()
            return
        }
        foundNavigation = tab.committedNavigationCount
        finder.find(query, backwards: backwards, fromMatchStart: fromMatchStart, in: page, isCurrent: { [weak self, weak tab] in
            guard let self, let tab else { return false }
            return self.shownTab === tab && self.hostedPage === tab.pageView && self.findBar.query == query
        }, completion: { [weak self] outcome in
            self?.findBar.show(noMatches: outcome == .notFound)
        })
    }

    /// Drops searches still waiting and the last answer: the query, page or tab they were for is gone.
    private func forgetFindResult() {
        finder.invalidate()
        foundNavigation = nil
        findBar.show(noMatches: false)
    }

    @objc func problemAction() { shownTab?.reload() }
    @objc func reopen() { onReopen?() }
}

// MARK: - Pieces

@MainActor
final class ProgressLine: NSView {
    private var progress: Double = 0
    private let fill = TintedView()
    private weak var tab: BrowserTab?
    var color: NSColor {
        get { fill.tint }
        set { fill.tint = newValue }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        fill.wantsLayer = true
        fill.tint = .controlAccentColor
        addSubview(fill)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows how far `tab` has loaded. The line glides on as its load does and fades when it ends; the line of another
    /// tab is simply there, as its page is.
    func set(progress: Double, visible: Bool, of tab: BrowserTab?) {
        let goesOn = tab === self.tab, wasHidden = isHidden
        let drawn = fill.layer?.presentation()?.bounds.width ?? fill.frame.width
        self.tab = tab
        self.progress = max(0.05, min(progress, 1))
        if goesOn { Motion.set(self, hidden: !visible) } else { isHidden = !visible }
        placeFill()
        if !goesOn {
            fill.layer?.removeAllAnimations()
        } else if fill.frame.width > drawn, !wasHidden, !Motion.reduced, Motion.plays(in: self) {
            fill.layer?.add(Motion.slide("bounds.size.width", from: drawn, to: fill.frame.width), forKey: "glide")
        }
        setAccessibilityElement(visible)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("Loading")
        setAccessibilityValue(NSNumber(value: progress))
    }

    private func placeFill() { fill.frame = NSRect(x: 0, y: 0, width: bounds.width * progress, height: bounds.height) }

    override func layout() {
        super.layout()
        placeFill()
    }
}

/// The root of a page area. A click that nothing in it handles (the start or problem view, the title
/// strip) reaches here, so it can focus its side of a split view; the click itself still does nothing else.
@MainActor
final class PaneView: NSView {
    var onMouseDown: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onMouseDown?()
        super.rightMouseDown(with: event)
    }
}

/// A plain view washed with a space's tint.
@MainActor
class TintedView: NSView {
    var tint: NSColor = .clear { didSet { needsDisplay = true } }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = tint.cgColor }
}

/// Full screen's title bar in the sidebar's color. macOS keeps that bar in a window of its own, slides it down over the
/// browser window's top, and paints it one way over the sidebar and another over the page.
@MainActor
final class FullScreenBarView: TintedView {
    /// Called with the bar's window at every step of its slide, and when it comes into sight or goes out of it.
    var onMove: ((NSWindow) -> Void)?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        let center = NotificationCenter.default
        for name in [NSWindow.didMoveNotification, NSWindow.didChangeOcclusionStateNotification] {
            if let window { center.removeObserver(self, name: name, object: window) }
            if let newWindow { center.addObserver(self, selector: #selector(barMoved), name: name, object: newWindow) }
        }
    }

    @objc private func barMoved(_ notification: Notification) {
        if let window { onMove?(window) }
    }
}

extension NSColor {
    convenience init(_ color: RGBAColor) {
        self.init(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
    }
}

extension RGBAColor {
    init(_ color: NSColor) {
        let c = color.usingColorSpace(.sRGB) ?? .gray
        self.init(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent),
                  alpha: Double(c.alphaComponent))
    }
}
