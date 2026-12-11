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
    let webContainer = NSView()
    let startView = StartView()
    let problemView = ProblemView()
    let promptBar = PromptBar()
    let findBar = FindBar()
    let finder = PageFinder()
    /// The window's extension toolbar. It lives in the sidebar, under the address field.
    let extensionActions = ExtensionActionBar()
    private weak var hostedPage: (any PageView)?
    /// Keeps the find bar under a page prompt while one is showing, so the two never overlap.
    private var findBelowPrompt: NSLayoutConstraint!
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
        findBar.translatesAutoresizingMaskIntoConstraints = false
        findBar.isHidden = true

        root.addSubview(webContainer)
        root.addSubview(startView)
        root.addSubview(problemView)
        root.addSubview(progressBar)
        root.addSubview(focusRing)
        root.addSubview(promptBar)
        root.addSubview(findBar)

        bodyTop = webContainer.topAnchor.constraint(equalTo: root.topAnchor)
        findBelowPrompt = findBar.topAnchor.constraint(greaterThanOrEqualTo: promptBar.bottomAnchor, constant: 8)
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

            promptBar.topAnchor.constraint(equalTo: webContainer.topAnchor, constant: 10),
            promptBar.centerXAnchor.constraint(equalTo: webContainer.centerXAnchor),
            promptBar.widthAnchor.constraint(lessThanOrEqualTo: webContainer.widthAnchor, constant: -24),
            // Narrower only where the page is: one side of a split view can be 320 pt wide.
            promptBar.widthAnchor.constraint(equalToConstant: PromptBar.width).withPriority(.init(999)),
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
        reloadExtensionActions()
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
            forgetFindResult()
            if let leaving = shownTab { onPageWillLeave?(leaving) }
        }
        shownTab = tab
        startView.configure(tab == nil ? placeholder : nil)
        // A web app with no page yet (its address became a download) still reads as itself, and says why.
        if let name = tab?.appName, !name.isEmpty {
            startView.show(title: name, hint: "Its address gives a file to download, not a page. Go to Home Page in its sidebar menu downloads it again.")
        }
        let webView = tab.flatMap { $0.isBlank ? nil : createsPage ? $0.ensurePage() : $0.pageView }
        if hostedPage !== webView || webView?.superview !== webContainer {
            // In a split view the other side may already have taken this area's last page; leave it there.
            if hostedPage?.superview === webContainer { hostedPage?.removeFromSuperview() }
            if let webView {
                webView.translatesAutoresizingMaskIntoConstraints = false
                webContainer.addSubview(webView)
                NSLayoutConstraint.activate([
                    webView.topAnchor.constraint(equalTo: webContainer.topAnchor),
                    webView.leadingAnchor.constraint(equalTo: webContainer.leadingAnchor),
                    webView.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor),
                    webView.bottomAnchor.constraint(equalTo: webContainer.bottomAnchor),
                ])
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
        reloadExtensionActions()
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

    func reloadExtensionActions() {
        extensionActions.reload(for: extensionActionsTab.map { $0() } ?? shownTab)
        onExtensionActionsReload?()
    }

    func refresh(_ tab: BrowserTab?) {
        guard tab === shownTab else { return }
        if position != nil { paneHeader?.refresh(tab, waiting: isWaitingForPage) }
        progressBar.set(progress: tab?.estimatedProgress ?? 0, visible: tab?.isLoading ?? false)
        startView.isHidden = !(tab?.isBlank ?? true) && tab?.hasNoPage != true

        if let tab, tab.isCrashed {
            problemView.configure(symbol: "bolt.horizontal.circle", title: "This page stopped working",
                                  detail: "Its web content process ended. Other tabs were not affected.",
                                  action: "Reload Page")
            problemView.isHidden = false
        } else if let tab, case .navigationFailed(let url, _, _, let description) = tab.pageError {
            problemView.configure(symbol: "wifi.exclamationmark", title: "Can’t open this page",
                                  detail: [url?.removingUserInfo.absoluteString, description].compactMap { $0 }.joined(separator: "\n"),
                                  action: "Try Again")
            problemView.isHidden = false
        } else {
            problemView.isHidden = true
        }
        hostedPage?.isHidden = !problemView.isHidden
        if foundNavigation != nil, tab?.committedNavigationCount != foundNavigation { forgetFindResult() }
        if !canFind, isFindOpen { closeFind() }

        let promptHadKeyboard = promptBar.hasKeyboard
        if let prompt = tab?.prompts.first {
            let isNew = promptBar.prompt !== prompt
            promptBar.configure(with: prompt, icon: tab?.context.favoriteIcons.artwork(for: prompt.origin?.url))
            promptBar.isHidden = false
            // A page waiting on its own dialog would get a key only after the answer, so a dialog that
            // appears over the focused page (or follows one that had the keyboard) takes the keyboard.
            if isNew, prompt.blocksPage, promptHadKeyboard || keyboardIsOnPage { promptBar.takeKeyboard() }
        } else {
            promptBar.clear()
            promptBar.isHidden = true
            if promptHadKeyboard { focusPage() }
        }
        findBelowPrompt.isActive = !promptBar.isHidden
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
    private var visible = false
    var color = NSColor.controlAccentColor { didSet { needsDisplay = true } }

    func set(progress: Double, visible: Bool) {
        self.progress = max(0.05, min(progress, 1))
        self.visible = visible
        isHidden = !visible
        needsDisplay = true
        setAccessibilityElement(visible)
        setAccessibilityRole(.progressIndicator)
        setAccessibilityLabel("Loading")
        setAccessibilityValue(NSNumber(value: progress))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard visible else { return }
        color.setFill()
        NSRect(x: 0, y: 0, width: bounds.width * progress, height: bounds.height).fill()
    }

}

/// The page area when there is no page: a new tab, an empty space, nothing selected, or a
/// kept tab whose page was closed. It shows Loon's mark and no instructions; a closed kept tab shows its
/// title and Open Again. VoiceOver reads what the page area is.
@MainActor
final class StartView: NSView {
    let titleLabel = NSTextField(labelWithString: "New Tab")
    let hintLabel = NSTextField(wrappingLabelWithString: "")
    let actionButton = NSButton(title: "Open", target: nil, action: nil)
    /// The icon the app shows now: the one `AppIconController` chose, or the bundle's until then.
    let mark = NSImageView(image: NSApp.applicationIconImage)

    init() {
        super.init(frame: .zero)
        // A host without its own icon, such as the test runner, would show a generic one, so the mark is
        // left out.
        mark.isHidden = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") == nil
        NotificationCenter.default.addObserver(self, selector: #selector(appIconChanged(_:)),
                                               name: AppIconController.didChangeNotification, object: nil)
        mark.imageScaling = .scaleProportionallyUpOrDown
        mark.widthAnchor.constraint(equalToConstant: 64).isActive = true
        mark.heightAnchor.constraint(equalToConstant: 64).isActive = true
        let title = titleLabel
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        let hint = hintLabel
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = .secondaryLabelColor
        hint.alignment = .center
        hint.preferredMaxLayoutWidth = 420
        actionButton.bezelStyle = .push
        actionButton.controlSize = .large
        actionButton.identifier = NSUserInterfaceItemIdentifier("start.action")
        actionButton.isHidden = true
        identifier = NSUserInterfaceItemIdentifier("start")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        configure(nil)
        let stack = NSStackView(views: [mark, title, hint, actionButton])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -30),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// AppKit redraws the one image it keeps for the Dock tile in place, which a view showing it would not
    /// notice, so the mark takes the new image from the icon's owner.
    @objc private func appIconChanged(_ notification: Notification) {
        mark.image = (notification.object as? AppIconController)?.image ?? NSApp.applicationIconImage
    }

    /// nil shows the new-tab state.
    func configure(_ placeholder: ContentViewController.Placeholder?) {
        actionButton.isHidden = true
        hintLabel.stringValue = ""
        hintLabel.isHidden = true
        titleLabel.isHidden = true
        switch placeholder {
        case nil:
            titleLabel.stringValue = "New Tab"
        case .nothingSelected:
            titleLabel.stringValue = "No tab selected"
        case .emptySpace(let name):
            titleLabel.stringValue = "\(name) is empty"
        case .unloaded(let title, let noun):
            titleLabel.stringValue = title
            titleLabel.isHidden = false
            actionButton.title = "Open Again"
            actionButton.isHidden = false
            setAccessibilityLabel("\(title), closed \(noun)")
            return
        }
        setAccessibilityLabel(titleLabel.stringValue)
    }

    /// Shows a title and a sentence that has to be said (why there is no page).
    func show(title: String, hint: String) {
        titleLabel.stringValue = title
        titleLabel.isHidden = false
        hintLabel.stringValue = hint
        hintLabel.isHidden = false
        setAccessibilityLabel("\(title). \(hint)")
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.textBackgroundColor.cgColor }
}

@MainActor
final class ProblemView: NSView {
    let icon = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(wrappingLabelWithString: "")
    let actionButton = NSButton(title: "", target: nil, action: nil)

    init() {
        super.init(frame: .zero)
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: 13)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .center
        detailLabel.isSelectable = true
        detailLabel.preferredMaxLayoutWidth = 460
        icon.contentTintColor = .tertiaryLabelColor
        actionButton.bezelStyle = .push
        actionButton.controlSize = .large
        actionButton.keyEquivalent = "\r"
        actionButton.identifier = NSUserInterfaceItemIdentifier("problem.action")
        let stack = NSStackView(views: [icon, titleLabel, detailLabel, actionButton])
        stack.orientation = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(20, after: detailLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -30),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.textBackgroundColor.cgColor }

    func configure(symbol: String, title: String, detail: String, action: String) {
        icon.image = Theme.symbol(symbol, title, pointSize: 40, weight: .light)
        titleLabel.stringValue = title
        detailLabel.stringValue = detail
        actionButton.title = action
    }
}

/// A non-modal question anchored to the top of the page it belongs to. The requesting
/// origin is always the first thing it says.
@MainActor
final class PromptBar: NSView {
    /// The requesting site's icon, or its letter when it has none saved.
    let iconView = NSImageView()
    /// The requesting site's display name: host and any non-default port, the scheme only when not HTTPS.
    let siteLabel = NSTextField(wrappingLabelWithString: "")
    /// “embedded in …” when a frame of another site asks.
    let embeddedLabel = NSTextField(wrappingLabelWithString: "")
    let requestGlyph = NSImageView()
    /// What the site asks or says: “wants to use your camera”, “says”, or the other-app notice.
    let messageLabel = NSTextField(wrappingLabelWithString: "")
    /// The page's own message, for an alert, confirm or prompt.
    let bodyLabel = NSTextField(wrappingLabelWithString: "")
    let inputField = NSTextField()
    /// Keeps a camera or microphone answer for the site, shown when the page's own site asks.
    let rememberCheckbox = NSButton(checkboxWithTitle: "Remember for This Site", target: nil, action: nil)
    let primaryButton = NSButton(title: "", target: nil, action: nil)
    let secondaryButton = NSButton(title: "", target: nil, action: nil)
    var onAnswer: ((PagePrompt, PagePrompt.Response) -> Void)?
    private(set) var prompt: PagePrompt?

    static let width: CGFloat = 400
    static let iconSize: CGFloat = 20
    /// The request, message and field start under the site's name, past the icon and its gap.
    static let bodyIndent: CGFloat = iconSize + 9
    private static let inset = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)

    /// Drawn after Don’t Allow, so the key that refuses is visible before it is pressed. A push button lowers its
    /// title about 1.5 pt to line it up with a symbol image's baseline; drawn into a plain 10 pt template image,
    /// which has no such baseline, the symbol leaves Don’t Allow on Allow's baseline and height. The symbol is
    /// 12 pt tall with its ink in the middle 10, so the canvas cuts none of it.
    private static let returnGlyph: NSImage? = {
        guard let symbol = NSImage(systemSymbolName: "return", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold)) else { return nil }
        let size = NSSize(width: symbol.size.width, height: 10)
        let glyph = NSImage(size: size, flipped: false) { _ in
            symbol.draw(in: NSRect(x: 0, y: (size.height - symbol.size.height) / 2,
                                   width: symbol.size.width, height: symbol.size.height))
            return true
        }
        glyph.isTemplate = true
        return glyph
    }()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Theme.sheetCorner
        shadow = Theme.cardShadow()
        setAccessibilityRole(.group)
        setAccessibilityLabel("Page request")
        identifier = NSUserInterfaceItemIdentifier("prompt")

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        iconView.layer?.cornerRadius = 5
        iconView.layer?.masksToBounds = true
        iconView.setAccessibilityElement(false)
        iconView.identifier = NSUserInterfaceItemIdentifier("prompt.icon")
        siteLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        // A long host wraps instead of being cut: the end of a host is where the real domain sits.
        siteLabel.lineBreakMode = .byCharWrapping
        siteLabel.identifier = NSUserInterfaceItemIdentifier("prompt.site")
        embeddedLabel.font = .systemFont(ofSize: 11)
        embeddedLabel.textColor = .secondaryLabelColor
        embeddedLabel.lineBreakMode = .byCharWrapping
        embeddedLabel.identifier = NSUserInterfaceItemIdentifier("prompt.embedded")
        requestGlyph.contentTintColor = .secondaryLabelColor
        requestGlyph.setAccessibilityElement(false)
        requestGlyph.setContentHuggingPriority(.required, for: .horizontal)
        messageLabel.font = .systemFont(ofSize: 13)
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.identifier = NSUserInterfaceItemIdentifier("prompt.request")
        bodyLabel.font = .systemFont(ofSize: 13)
        bodyLabel.isSelectable = true
        bodyLabel.identifier = NSUserInterfaceItemIdentifier("prompt.message")
        for label in [siteLabel, embeddedLabel, messageLabel, bodyLabel] {
            label.preferredMaxLayoutWidth = Self.width - Self.inset.left - Self.inset.right - Self.bodyIndent
        }
        inputField.placeholderString = ""
        inputField.identifier = NSUserInterfaceItemIdentifier("prompt.input")
        inputField.delegate = self
        rememberCheckbox.font = .systemFont(ofSize: 12)
        rememberCheckbox.identifier = NSUserInterfaceItemIdentifier("prompt.remember")
        rememberCheckbox.target = self
        rememberCheckbox.action = #selector(rememberToggled)
        primaryButton.bezelStyle = .push
        primaryButton.keyEquivalent = "\r"
        primaryButton.identifier = NSUserInterfaceItemIdentifier("prompt.primary")
        primaryButton.target = self
        primaryButton.action = #selector(primary)
        secondaryButton.bezelStyle = .push
        secondaryButton.keyEquivalent = "\u{1b}"
        secondaryButton.imagePosition = .imageTrailing
        secondaryButton.imageHugsTitle = true
        secondaryButton.identifier = NSUserInterfaceItemIdentifier("prompt.secondary")
        secondaryButton.target = self
        secondaryButton.action = #selector(secondary)

        let names = NSStackView(views: [siteLabel, embeddedLabel])
        names.orientation = .vertical
        names.alignment = .leading
        names.spacing = 1
        let header = NSStackView(views: [iconView, names])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = Self.bodyIndent - Self.iconSize
        let request = NSStackView(views: [requestGlyph, messageLabel])
        request.orientation = .horizontal
        request.alignment = .centerY
        request.spacing = 7
        let body = NSStackView(views: [request, bodyLabel, inputField, rememberCheckbox])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 8
        body.edgeInsets = NSEdgeInsets(top: 0, left: Self.bodyIndent, bottom: 0, right: 0)
        // The answers sit at the trailing edge, as in macOS alerts.
        let buttons = NSStackView()
        buttons.setViews([secondaryButton, primaryButton], in: .trailing)
        buttons.spacing = 8
        let stack = NSStackView(views: [header, body, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(6, after: header)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: Self.iconSize),
            iconView.heightAnchor.constraint(equalToConstant: Self.iconSize),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: Self.inset.top),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset.left),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset.right),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.inset.bottom),
            body.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            inputField.trailingAnchor.constraint(equalTo: body.trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// A wrapping label measures its height at its preferred width, which is the width the sheet offers it:
    /// the sheet less its insets and the indent under the icon, and for the request also less its glyph. One side
    /// of a split can make the sheet narrower than 400 pt. A label's own frame is no measure, since the leading-
    /// aligned stacks size it to its text, and copying that back narrows it again on every pass.
    override func layout() {
        super.layout()
        guard bounds.width > 0 else { return }
        let offered = bounds.width - Self.inset.left - Self.inset.right - Self.bodyIndent
        let glyph = requestGlyph.isHidden ? 0 : requestGlyph.intrinsicContentSize.width + 7
        var changed = false
        for (label, width) in [(siteLabel, offered), (embeddedLabel, offered), (messageLabel, offered - glyph), (bodyLabel, offered)]
        where abs(label.preferredMaxLayoutWidth - width) > 0.5 {
            label.preferredMaxLayoutWidth = width
            changed = true
        }
        if changed { super.layout() }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.sheetFill.cgColor
        layer?.borderColor = Theme.hairline.cgColor
        layer?.borderWidth = 1
    }

    /// Shows `prompt`. `icon` is the requesting site's saved icon; without one the header shows the site's letter.
    /// Calling it again for the same prompt only refreshes the icon, which may arrive after the prompt.
    func configure(with prompt: PagePrompt, icon: NSImage? = nil) {
        iconView.image = icon ?? prompt.origin.map { Theme.monogram(for: $0.host, size: Self.iconSize) }
            ?? Theme.symbol("globe", "Page", pointSize: 15)
        iconView.contentTintColor = icon == nil && prompt.origin == nil ? .secondaryLabelColor : nil
        guard self.prompt !== prompt else { return }
        self.prompt = prompt
        siteLabel.stringValue = prompt.siteName
        embeddedLabel.stringValue = prompt.embeddingNote ?? ""
        embeddedLabel.isHidden = prompt.embeddingNote == nil
        messageLabel.stringValue = prompt.request
        bodyLabel.stringValue = prompt.message
        inputField.isHidden = true
        rememberCheckbox.isHidden = !prompt.offersRemember
        rememberCheckbox.state = prompt.remembersAnswer ? .on : .off
        secondaryButton.isHidden = false
        secondaryButton.image = nil
        requestGlyph.isHidden = true
        switch prompt.kind {
        case .permission(let permission):
            requestGlyph.image = NSImage(systemSymbolName: permission.symbolName, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
            requestGlyph.isHidden = false
            primaryButton.title = "Allow"
            secondaryButton.title = "Don’t Allow"
            secondaryButton.image = Self.returnGlyph
            // Refusing is the default action so a stray Return never grants access.
            primaryButton.keyEquivalent = ""
            secondaryButton.keyEquivalent = "\r"
        case .alert, .externalApp:
            primaryButton.title = "OK"
            primaryButton.keyEquivalent = "\r"
            secondaryButton.isHidden = true
        case .confirm:
            primaryButton.title = "OK"
            secondaryButton.title = "Cancel"
            primaryButton.keyEquivalent = "\r"
            secondaryButton.keyEquivalent = "\u{1b}"
        case .textInput(let defaultText):
            primaryButton.title = "OK"
            secondaryButton.title = "Cancel"
            primaryButton.keyEquivalent = "\r"
            secondaryButton.keyEquivalent = "\u{1b}"
            inputField.stringValue = prompt.draftText ?? defaultText ?? ""
            inputField.isHidden = false
        }
        // Permission requests and the other-app notice have no page message; a page's own dialog may have none too.
        bodyLabel.isHidden = prompt.message.isEmpty
        setAccessibilityLabel(prompt.title)
        needsLayout = true
    }

    func clear() { prompt = nil }

    // MARK: Keyboard

    /// Whether a key press answers a prompt: Return and Enter choose its default button, Escape its
    /// safe answer. Keys with Command, Control or Option never do.
    static func answers(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.modifierFlags.intersection([.command, .control, .option]).isEmpty
            && ["\r", "\u{3}", "\u{1b}"].contains(event.charactersIgnoringModifiers ?? "")
    }

    /// Answers the shown prompt for a Return, Enter or Escape key press; false for any other key.
    func answer(key event: NSEvent) -> Bool {
        guard prompt != nil, Self.answers(event) else { return false }
        answeringKeyCode = event.keyCode
        if event.charactersIgnoringModifiers == "\u{1b}" { secondary() } else { defaultButton?.performClick(nil) }
        return true
    }

    /// The key whose press just answered a prompt from the keyboard. The page gets the keyboard back
    /// as soon as its dialog is answered, so that press's auto-repeats and release would reach a page
    /// that never saw it go down (and would act on them, as on any key); the page area drops them.
    private var answeringKeyCode: UInt16?

    /// Whether `event`, reaching the page, is the rest of the press that answered a prompt: an
    /// auto-repeat or the release of that key. Its release ends that press, and so does any new press
    /// reaching the page; the page then gets every key as usual.
    func isRestOfAnsweringPress(_ event: NSEvent) -> Bool {
        guard let code = answeringKeyCode else { return false }
        switch event.type {
        case .keyUp where event.keyCode == code:
            answeringKeyCode = nil
            return true
        case .keyDown where event.isARepeat && event.keyCode == code:
            return true
        case .keyDown:
            answeringKeyCode = nil
            return false
        default:
            return false
        }
    }

    /// The button Return chooses: OK, or Don’t Allow for a permission request.
    private var defaultButton: NSButton? {
        [primaryButton, secondaryButton].first { !$0.isHidden && $0.keyEquivalent == "\r" }
    }

    /// Gives the prompt the keyboard: its text field when it asks for text, otherwise the bar itself.
    func takeKeyboard() {
        window?.makeFirstResponder(inputField.isHidden ? self : inputField)
    }

    /// Whether the keyboard is in the prompt: the bar, a control in it, or its text field's editor.
    var hasKeyboard: Bool {
        guard let responder = window?.firstResponder else { return false }
        let view = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSView : nil } ?? responder as? NSView
        return view.map { $0 === self || $0.isDescendant(of: self) } ?? false
    }

    override var acceptsFirstResponder: Bool { prompt != nil }

    override func keyDown(with event: NSEvent) {
        if !answer(key: event) { super.keyDown(with: event) }
    }

    @objc func primary() {
        guard let prompt else { return }
        let response: PagePrompt.Response = switch prompt.kind {
        case .permission: .allow
        case .alert, .confirm, .externalApp: .ok
        case .textInput: .text(inputField.stringValue)
        }
        onAnswer?(prompt, response)
    }

    @objc func secondary() {
        guard let prompt else { return }
        onAnswer?(prompt, prompt.safeDefault)
    }

    @objc private func rememberToggled() {
        prompt?.remembersAnswer = rememberCheckbox.state == .on
    }
}

extension PromptBar: NSTextFieldDelegate {
    /// Return in the prompt's text field answers with its text, Escape cancels.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:))].contains(selector) else {
            return false
        }
        if let event = NSApp.currentEvent, event.type == .keyDown { answeringKeyCode = event.keyCode }
        if selector == #selector(NSResponder.cancelOperation(_:)) { secondary() } else { defaultButton?.performClick(nil) }
        return true
    }

    /// Typing keeps the text with the prompt, so it outlives this bar showing it.
    func controlTextDidChange(_ notification: Notification) {
        prompt?.draftText = inputField.stringValue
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
