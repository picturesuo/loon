// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime

/// The first-run welcome, once per library and again from Help > Welcome to Loon: bring a browser over, make the
/// sidebar yours, pick the app icon, a short tour, then the offer to make Loon the default browser. Every step uses
/// what the rest of Loon does: the Arc and bookmarks imports, the sidebar look, space settings and the App Icon
/// choice. Closing it at any step counts as seen. See docs/macos.md, Welcome.
@MainActor
final class WelcomeWindowController: NSWindowController, NSWindowDelegate {
    enum Step: Int, CaseIterable {
        case bringOver, makeItYours, icon, tour, defaultBrowser
    }

    /// The sidebar widths Narrow, Regular and Wide set, for every space.
    static let sizes: [(title: String, width: Double)] = [("Narrow", 210), ("Regular", 250), ("Wide", 310)]
    static let contentSize = NSSize(width: 760, height: 580)
    static let tourNote = "Loon’s code is open. Through December and January, the Harvard student who made Loon is "
        + "focused on making everything as good as Arc, if not better."

    unowned let application: BrowserApplication // lint-allow: no-unowned owner reference, to become weak
    weak var browserWindow: BrowserWindowController?
    let appIcon: AppIconController
    private(set) var step: Step = .bringOver
    private var finished = false
    /// Arc is coming over from the first step: Continue waits for it, and closing meanwhile adds no starter set.
    private var bringingArcOver = false

    let backButton = CapsuleButton("Back", kind: .quiet, size: 13, height: 32)
    let continueButton = CapsuleButton("Continue", kind: .prominent, size: 13, height: 32, padding: 40)
    private let dots = NSStackView()
    let stepDots = Step.allCases.map { _ in StepDot() }
    private var pages: [Step: NSView] = [:]

    // Step 1
    let arcTile = WelcomeTile(title: "Arc", detail: "Spaces, tabs, favorites and sign-ins in one click")
    let browserTile = WelcomeTile(title: "Another Browser", detail: "Bookmarks from Chrome, Safari, Firefox and more")
    let freshTile = WelcomeTile(title: "Start Fresh", detail: "Begin with an empty Loon")
    /// What Start Fresh says in a library that will get the starter set (`StarterSet`).
    static let starterDetail = "Six favorites and two spaces to start"
    private let tiles = NSStackView()
    private let bringOverTitle = NSTextField(labelWithString: "Bring your browser over")
    private let bringOverMessage = NSTextField(labelWithString: "Start with what you already have.")
    let progress = NSProgressIndicator()
    let progressLabel = NSTextField(labelWithString: "Bringing Arc over…")
    private let progressRow = NSStackView()
    let problemLabel = NSTextField(wrappingLabelWithString: "")
    // The import's result, in place of the tiles.
    private let result = NSStackView()
    private let resultMark = NSImageView()
    let resultTitle = NSTextField(labelWithString: "")
    let resultMessage = NSTextField(labelWithString: "")
    let resultChips = ChipFlowView(chipHeight: 28, fontSize: 13)
    let resultDetails = NSTextField(wrappingLabelWithString: "")
    let detailsButton = CapsuleButton("Details", kind: .quiet, size: 13, height: 30)
    let undoButton = CapsuleButton("Undo", kind: .soft, size: 13, height: 30)
    let reviewButton = CapsuleButton("Review…", kind: .quiet, size: 13, height: 30)
    private var review: NoticeView.Action?

    // Step 2
    private(set) var look: SidebarLookController?
    let sizeControl = NSSegmentedControl(labels: WelcomeWindowController.sizes.map(\.title), trackingMode: .selectOne,
                                         target: nil, action: nil)
    private let spaceRows = NSStackView()
    let addSpaceButton = CapsuleButton("Add Space", kind: .soft, size: 12, height: 26, padding: 24)
    let preview = SidebarPreviewView()

    // Step 3
    private(set) var iconButtons: [AppIconChoiceButton] = []
    let seasonsButton = NSButton(checkboxWithTitle: "Follow the seasons", target: nil, action: nil)

    // Step 5
    let defaultButton = CapsuleButton(DefaultBrowserCard.buttonTitle, kind: .prominent, size: 16, height: 48)
    let notNowButton = CapsuleButton("Not Now", kind: .quiet, size: 13, height: 30)
    let defaultTitle = NSTextField(labelWithString: "")
    let defaultMessage = NSTextField(labelWithString: "")
    private let defaultIcon = NSImageView()

    init(application: BrowserApplication, window: BrowserWindowController?, appIcon: AppIconController) {
        self.application = application
        self.browserWindow = window
        self.appIcon = appIcon
        let panel = NSWindow(contentRect: NSRect(origin: .zero, size: Self.contentSize),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.title = "Welcome to Loon"
        panel.isReleasedWhenClosed = false
        panel.identifier = NSUserInterfaceItemIdentifier("welcome")
        super.init(window: panel)
        panel.delegate = self
        build()
        show(.bringOver)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var accent: NSColor { browserWindow?.sidebar.accent ?? .controlAccentColor }

    // MARK: Frame

    private func build() {
        guard let content = window?.contentView else { return }
        content.identifier = NSUserInterfaceItemIdentifier("welcome.content")
        dots.spacing = 8
        dots.translatesAutoresizingMaskIntoConstraints = false
        stepDots.forEach(dots.addArrangedSubview)
        backButton.identifier = NSUserInterfaceItemIdentifier("welcome.back")
        backButton.target = self
        backButton.action = #selector(goBack)
        continueButton.identifier = NSUserInterfaceItemIdentifier("welcome.continue")
        continueButton.keyEquivalent = "\r"
        continueButton.target = self
        continueButton.action = #selector(goOn)
        for view in [dots, backButton, continueButton] as [NSView] { content.addSubview(view) }
        pages = [.bringOver: makeBringOver(), .makeItYours: makeMakeItYours(), .icon: makeIcon(), .tour: makeTour(),
                 .defaultBrowser: makeDefaultBrowser()]
        for (_, page) in pages {
            page.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(page)
            NSLayoutConstraint.activate([
                page.topAnchor.constraint(equalTo: content.topAnchor, constant: 44),
                page.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 48),
                page.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -48),
                page.bottomAnchor.constraint(equalTo: continueButton.topAnchor, constant: -20),
            ])
        }
        NSLayoutConstraint.activate([
            dots.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            dots.centerYAnchor.constraint(equalTo: continueButton.centerYAnchor),
            continueButton.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -28),
            continueButton.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
            backButton.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 28),
            backButton.centerYAnchor.constraint(equalTo: continueButton.centerYAnchor),
        ])
        applyAccent()
    }

    /// Draws the buttons and the current step's dot in the color of the space shown, which the look editor can change.
    private func applyAccent() {
        for button in [continueButton, undoButton, addSpaceButton, defaultButton] { button.accent = accent }
        for (index, dot) in stepDots.enumerated() { dot.color = index == step.rawValue ? accent : .tertiaryLabelColor }
    }

    /// Shows `step`'s page, its dot lit and the buttons it has.
    func show(_ new: Step) {
        keepTypedName()
        step = new
        for (key, page) in pages { page.isHidden = key != new }
        applyAccent()
        backButton.isHidden = new == .bringOver
        continueButton.isHidden = new == .defaultBrowser
        switch new {
        case .makeItYours: reloadMakeItYours()
        case .icon: reloadIcons()
        case .defaultBrowser: reloadDefaultBrowser()
        case .bringOver, .tour: break
        }
        window?.contentView?.layoutSubtreeIfNeeded()
    }

    @objc func goOn() {
        guard !bringingArcOver else { return }
        if step == .bringOver { application.endStarterSetOffer(in: browserWindow) }
        guard let next = Step(rawValue: step.rawValue + 1) else { return finish() }
        show(next)
    }

    @objc func goBack() {
        guard let earlier = Step(rawValue: step.rawValue - 1) else { return }
        show(earlier)
    }

    func windowWillClose(_ notification: Notification) { finish() }

    /// Seen for good, then the offers it held back: the sidebar's default browser offer, and its Arc offer for a
    /// library that neither brought Arc over nor turned it down here.
    func finish() {
        guard !finished else { return }
        finished = true
        keepTypedName()
        // Closed on the first step, which then ended with no import; on a later step the offer has already ended.
        // Closed while Arc comes over, the person chose Arc, which adds no set (bringArcOver ends the offer).
        if !bringingArcOver { application.endStarterSetOffer(in: browserWindow) }
        do { try application.store.finishWelcome() } catch { application.report(error, in: browserWindow) }
        application.welcomeDue = false
        if application.welcome === self { application.welcome = nil }
        if window?.isVisible == true { window?.close() }
        application.startDefaultBrowserOffer()
        for window in application.windows { ArcImportController.offerIfNeeded(in: window) }
    }

    // MARK: Pieces

    private static func heading(_ title: NSTextField, size: CGFloat = 26) {
        title.font = .systemFont(ofSize: size, weight: .bold)
        title.alignment = .center
    }

    private static func message(_ label: NSTextField, size: CGFloat = 14) {
        label.font = .systemFont(ofSize: size)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
    }

    private static func sectionTitle(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        return label
    }

    private static func column(_ views: [NSView], spacing: CGFloat, alignment: NSLayoutConstraint.Attribute = .centerX) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = alignment
        stack.spacing = spacing
        return stack
    }

    // MARK: 1. Bring your browser over

    private func makeBringOver() -> NSView {
        Self.heading(bringOverTitle)
        Self.message(bringOverMessage)
        arcTile.identifier = NSUserInterfaceItemIdentifier("welcome.arc")
        arcTile.image = Self.arcImage()
        arcTile.target = self
        arcTile.action = #selector(bringArcOver)
        browserTile.identifier = NSUserInterfaceItemIdentifier("welcome.otherBrowser")
        browserTile.image = Theme.symbol("book.closed", "Another Browser", pointSize: 30, weight: .regular)
        browserTile.target = self
        browserTile.action = #selector(chooseBookmarks)
        freshTile.identifier = NSUserInterfaceItemIdentifier("welcome.fresh")
        freshTile.image = Theme.loonIcon(size: 38, color: .labelColor)
        freshTile.target = self
        freshTile.action = #selector(startFresh)
        if application.store.starterSetDue { freshTile.detail = Self.starterDetail }
        if !ArcImportController.arcIsHere(for: application) {
            arcTile.isEnabled = false
            arcTile.detail = "Arc isn’t on this Mac"
        }
        for tile in [arcTile, browserTile, freshTile] { tiles.addArrangedSubview(tile) }
        tiles.spacing = 16
        tiles.distribution = .fillEqually

        progress.style = .spinning
        progress.controlSize = .small
        progressLabel.font = .systemFont(ofSize: 13)
        progressLabel.textColor = .secondaryLabelColor
        progressRow.addArrangedSubview(progress)
        progressRow.addArrangedSubview(progressLabel)
        progressRow.spacing = 8
        progressRow.isHidden = true
        problemLabel.font = .systemFont(ofSize: 12)
        problemLabel.textColor = .systemRed
        problemLabel.alignment = .center
        problemLabel.isHidden = true

        resultMark.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 44, weight: .regular).applying(.init(paletteColors: [.white, .systemGreen])))
        Self.heading(resultTitle)
        Self.message(resultMessage)
        resultChips.centered = true
        resultDetails.font = .systemFont(ofSize: 12)
        resultDetails.textColor = .secondaryLabelColor
        resultDetails.alignment = .center
        resultDetails.isHidden = true
        detailsButton.identifier = NSUserInterfaceItemIdentifier("welcome.details")
        detailsButton.target = self
        detailsButton.action = #selector(toggleDetails)
        undoButton.identifier = NSUserInterfaceItemIdentifier("welcome.undo")
        undoButton.target = self
        undoButton.action = #selector(undoImport)
        reviewButton.identifier = NSUserInterfaceItemIdentifier("welcome.review")
        reviewButton.target = self
        reviewButton.action = #selector(reviewExtensions)
        let buttons = NSStackView(views: [undoButton, detailsButton, reviewButton])
        buttons.spacing = 8
        for view in [resultMark, resultTitle, resultMessage, resultChips, resultDetails, buttons] { result.addArrangedSubview(view) }
        result.orientation = .vertical
        result.alignment = .centerX
        result.spacing = 10
        result.setCustomSpacing(16, after: resultChips)
        result.isHidden = true

        let page = Self.column([bringOverTitle, bringOverMessage, tiles, progressRow, problemLabel, result], spacing: 8)
        page.setCustomSpacing(32, after: bringOverMessage)
        page.setCustomSpacing(20, after: tiles)
        let holder = NSView()
        page.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: holder.topAnchor, constant: 40),
            page.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            tiles.widthAnchor.constraint(equalTo: page.widthAnchor),
            tiles.heightAnchor.constraint(equalToConstant: 170),
            arcTile.heightAnchor.constraint(equalTo: tiles.heightAnchor),
            browserTile.heightAnchor.constraint(equalTo: tiles.heightAnchor),
            freshTile.heightAnchor.constraint(equalTo: tiles.heightAnchor),
            resultChips.widthAnchor.constraint(equalTo: page.widthAnchor, constant: -80),
            resultDetails.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
            problemLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
        ])
        return holder
    }

    /// Arc's own icon when Arc is installed, a symbol otherwise.
    private static func arcImage() -> NSImage? {
        if let arc = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "company.thebrowser.Browser") {
            return NSWorkspace.shared.icon(forFile: arc.path(percentEncoded: false))
        }
        return Theme.symbol("arrow.down.circle", "Arc", pointSize: 30)
    }

    @objc func bringArcOver() {
        guard let browserWindow else { return }
        Task { await bringArcOver(in: browserWindow) }
    }

    /// Brings Arc over as File > Import from Arc does, then shows what came over in place of the tiles.
    func bringArcOver(in browserWindow: BrowserWindowController) async {
        problemLabel.isHidden = true
        progressLabel.stringValue = "Bringing Arc over…"
        progressRow.isHidden = false
        progress.startAnimation(nil)
        tiles.isHidden = true
        bringingArcOver = true
        // Hidden, not disabled: a capsule button looks the same either way.
        continueButton.isHidden = true
        let outcome = await ArcImportController.bringOver(in: browserWindow)
        bringingArcOver = false
        continueButton.isHidden = false
        if finished { application.endStarterSetOffer(in: browserWindow, adding: false) }
        progress.stopAnimation(nil)
        progressRow.isHidden = true
        switch outcome {
        case .imported, .nothingNew:
            if let card = ArcImportController.lastSummaryCard?.card {
                let review = ArcImportController.lastExtensionFindings.flatMap {
                    ArcImportController.reviewAction($0, in: browserWindow, summary: nil)
                }
                showResult(card, canUndo: ArcImportController.lastUndo != nil, review: review)
            } else {
                tiles.isHidden = false
            }
        case .refused(let text), .failed(let text):
            tiles.isHidden = false
            problemLabel.stringValue = text
            problemLabel.isHidden = false
        case .busy:
            tiles.isHidden = false
        }
    }

    @objc func chooseBookmarks() {
        guard let browserWindow else { return }
        if let override = ArcImportController.chooseFileOverride {
            if let url = override() { importBookmarks(at: url, in: browserWindow) }
            return
        }
        guard let panelWindow = window else { return }
        let settings = ArcImportController.panelSettings(for: .bookmarks)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = settings.allowedContentTypes
        panel.title = settings.title
        panel.message = settings.message
        panel.prompt = "Choose"
        panel.beginSheetModal(for: panelWindow) { [weak self, weak browserWindow] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url, let browserWindow else { return }
                self?.importBookmarks(at: url, in: browserWindow)
            }
        }
    }

    /// Imports another browser's bookmarks file as File > Import Bookmarks… does, preview included.
    func importBookmarks(at url: URL, in browserWindow: BrowserWindowController) {
        problemLabel.isHidden = true
        switch ArcImportController.importFile(at: url, in: browserWindow, source: .bookmarks) {
        case .imported(let links, let folders):
            var chips = ["\(links.formatted()) \(links == 1 ? "bookmark" : "bookmarks")"]
            if folders > 0 { chips.append("\(folders.formatted()) \(folders == 1 ? "folder" : "folders")") }
            showResult(NoticeView.Card(mark: .done, title: "Your bookmarks are here",
                                       message: "They’re at the top of the sidebar, in every space.", chips: chips),
                       canUndo: false)
        case .refused(let text), .failed(let text):
            problemLabel.stringValue = text
            problemLabel.isHidden = false
        default:
            break
        }
    }

    /// Nothing to bring over: the sidebar's Arc offer is answered too, so it does not ask again, and a new library gets
    /// the starter set.
    @objc func startFresh() {
        if !application.store.answeredArcOffer {
            do { try application.store.declineArcOffer() } catch { application.report(error, in: browserWindow) }
        }
        application.endStarterSetOffer(in: browserWindow)
        show(.makeItYours)
    }

    private func showResult(_ card: NoticeView.Card, canUndo: Bool, review: NoticeView.Action? = nil) {
        resultTitle.stringValue = card.title
        resultMessage.stringValue = card.message ?? ""
        resultMessage.isHidden = card.message == nil
        resultChips.set(card.chips)
        resultChips.isHidden = card.chips.isEmpty
        resultDetails.stringValue = card.details ?? ""
        resultDetails.isHidden = true
        detailsButton.title = "Details"
        detailsButton.isHidden = card.details == nil
        self.review = review
        reviewButton.isHidden = review == nil
        undoButton.isHidden = !canUndo
        if canUndo { hideUndoOnceItEnds() }
        tiles.isHidden = true
        bringOverTitle.isHidden = true
        bringOverMessage.isHidden = true
        result.isHidden = false
        window?.contentView?.layoutSubtreeIfNeeded()
    }

    /// Back to the three choices, after Undo.
    private func showChoices() {
        result.isHidden = true
        tiles.isHidden = false
        bringOverTitle.isHidden = false
        bringOverMessage.isHidden = false
    }

    @objc func toggleDetails() {
        resultDetails.isHidden.toggle()
        detailsButton.title = resultDetails.isHidden ? "Details" : "Hide Details"
    }

    @objc func reviewExtensions() { review?.perform() }

    @objc func undoImport() {
        guard let browserWindow else { return }
        Task {
            if await ArcImportController.undoLastImport(in: browserWindow) { showChoices() } else { undoButton.isHidden = true }
        }
    }

    /// The import offers Undo for a limited time; a button left after that would do nothing.
    private func hideUndoOnceItEnds() {
        guard let ends = ArcImportController.undoEnds else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, ends.timeIntervalSinceNow)))
            // A later import has its own end.
            if (ArcImportController.undoEnds ?? ends) == ends { self?.undoButton.isHidden = true }
        }
    }

    /// Whether the import's result shows in place of the choices.
    var showsResult: Bool { !result.isHidden }

    // MARK: 2. Make it yours

    private func makeMakeItYours() -> NSView {
        let title = NSTextField(labelWithString: "Make it yours")
        Self.heading(title)
        title.alignment = .left
        let look = SidebarLookController(application: application, window: browserWindow, place: .welcome)
        look.lookChanged = { [weak self] in
            self?.applyAccent()
            self?.reloadPreview()
        }
        self.look = look
        sizeControl.identifier = NSUserInterfaceItemIdentifier("welcome.size")
        sizeControl.target = self
        sizeControl.action = #selector(chooseSize)
        spaceRows.orientation = .vertical
        spaceRows.alignment = .leading
        spaceRows.spacing = 6
        let spacesScroll = NSScrollView()
        spacesScroll.drawsBackground = false
        spacesScroll.hasVerticalScroller = true
        spacesScroll.autohidesScrollers = true
        let flipped = FlippedView()
        flipped.translatesAutoresizingMaskIntoConstraints = false
        spaceRows.translatesAutoresizingMaskIntoConstraints = false
        flipped.addSubview(spaceRows)
        spacesScroll.documentView = flipped
        addSpaceButton.identifier = NSUserInterfaceItemIdentifier("welcome.addSpace")
        addSpaceButton.target = self
        addSpaceButton.action = #selector(addSpace)
        let spacesHeading = NSStackView(views: [Self.sectionTitle("Spaces"), NSView(), addSpaceButton])
        let controls = Self.column([title, Self.sectionTitle("Sidebar color"), look.view, Self.sectionTitle("Sidebar size"),
                                    sizeControl, spacesHeading, spacesScroll],
                                   spacing: 8, alignment: .leading)
        controls.setCustomSpacing(18, after: title)
        controls.setCustomSpacing(18, after: look.view)
        controls.setCustomSpacing(18, after: sizeControl)
        preview.translatesAutoresizingMaskIntoConstraints = false
        let page = NSView()
        controls.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(controls)
        page.addSubview(preview)
        NSLayoutConstraint.activate([
            controls.topAnchor.constraint(equalTo: page.topAnchor),
            controls.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            controls.widthAnchor.constraint(equalToConstant: SidebarLookController.width),
            spacesHeading.widthAnchor.constraint(equalTo: look.view.widthAnchor),
            spacesScroll.widthAnchor.constraint(equalTo: controls.widthAnchor),
            spacesScroll.heightAnchor.constraint(equalToConstant: 3 * 28 + 2 * 6),
            flipped.topAnchor.constraint(equalTo: spacesScroll.contentView.topAnchor),
            flipped.leadingAnchor.constraint(equalTo: spacesScroll.contentView.leadingAnchor),
            flipped.widthAnchor.constraint(equalTo: spacesScroll.contentView.widthAnchor),
            spaceRows.topAnchor.constraint(equalTo: flipped.topAnchor),
            spaceRows.leadingAnchor.constraint(equalTo: flipped.leadingAnchor),
            // Ends with the color controls, which leaves the scroller its own room beside the names.
            spaceRows.widthAnchor.constraint(equalTo: look.view.widthAnchor),
            spaceRows.bottomAnchor.constraint(equalTo: flipped.bottomAnchor),
            preview.topAnchor.constraint(equalTo: page.topAnchor, constant: 4),
            preview.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            preview.bottomAnchor.constraint(equalTo: page.bottomAnchor),
            preview.leadingAnchor.constraint(greaterThanOrEqualTo: controls.trailingAnchor, constant: 32),
            preview.widthAnchor.constraint(equalToConstant: 300),
        ])
        return page
    }

    private var profileSpaces: [Space] {
        guard let browserWindow else { return [] }
        return application.state.spaces(in: browserWindow.profileID)
    }

    /// Shows the library as it is now: the look, the size nearest the sidebar's width, and the spaces.
    func reloadMakeItYours() {
        look?.reload()
        let width = application.state.sidebar.width
        let nearest = Self.sizes.indices.min { abs(Self.sizes[$0].width - width) < abs(Self.sizes[$1].width - width) } ?? 1
        sizeControl.selectedSegment = nearest
        spaceRows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for space in profileSpaces {
            let row = SpaceRow(space: space)
            row.iconButton.target = self
            row.iconButton.action = #selector(chooseIcon(_:))
            row.nameField.target = self
            row.nameField.action = #selector(rename(_:))
            spaceRows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: spaceRows.widthAnchor).isActive = true
        }
        reloadPreview()
    }

    private func reloadPreview() {
        let shown = browserWindow.flatMap { application.state.spaces[$0.spaceID] }
        preview.show(tint: application.tintedLook(of: shown?.id ?? application.state.selectedSpaceID), tinted: application.sidebarGlass == .tinted,
                     width: application.state.sidebar.width, spaces: profileSpaces, current: shown?.id,
                     accent: accent)
        // The rows stay, so a name being typed is kept; only their icons follow the color, or the initial, shown now.
        for row in spaceRowViews {
            if let space = application.state.spaces[row.spaceID] { row.showIcon(of: space) }
        }
    }

    @objc func chooseSize() {
        guard Self.sizes.indices.contains(sizeControl.selectedSegment), let browserWindow else { return }
        application.perform([.setSidebarWidth(Self.sizes[sizeControl.selectedSegment].width)], in: browserWindow)
        reloadPreview()
    }

    /// A click on a button leaves the name field being edited, so a name typed without Return is saved before the
    /// list or the step changes.
    private func keepTypedName() { window?.makeFirstResponder(nil) }

    @objc func addSpace() {
        keepTypedName()
        guard let browserWindow, browserWindow.createSpace(in: browserWindow.profileID) != nil else { return }
        reloadMakeItYours()
    }

    @objc func rename(_ sender: NSTextField) {
        guard let row = sender.superview as? SpaceRow, let browserWindow else { return }
        let name = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != application.state.spaces[row.spaceID]?.name else {
            sender.stringValue = application.state.spaces[row.spaceID]?.name ?? sender.stringValue
            return
        }
        application.perform([.renameSpace(row.spaceID, name: name)], in: browserWindow)
        reloadPreview()
    }

    /// A menu of the space pictures under the space's icon.
    @objc func chooseIcon(_ sender: NSButton) {
        guard let row = sender.superview as? SpaceRow else { return }
        let menu = NSMenu()
        for symbol in Theme.spaceSymbols {
            let item = NSMenuItem(title: "", action: #selector(setIcon(_:)), keyEquivalent: "")
            item.image = Theme.spaceIcon(symbol, name: symbol, size: 16, color: .labelColor)
            item.representedObject = (row.spaceID, symbol)
            item.target = self
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc func setIcon(_ sender: NSMenuItem) {
        guard let (space, symbol) = sender.representedObject as? (SpaceID, String) else { return }
        setIcon(symbol, of: space)
    }

    func setIcon(_ icon: String, of space: SpaceID) {
        guard let browserWindow else { return }
        keepTypedName()
        application.perform([.setSpaceIcon(space, icon: icon)], in: browserWindow)
        reloadMakeItYours()
    }

    /// The rows the spaces step lists, in the sidebar's order.
    var spaceRowViews: [SpaceRow] { spaceRows.arrangedSubviews.compactMap { $0 as? SpaceRow } }

    // MARK: 3. Pick your icon

    private func makeIcon() -> NSView {
        let title = NSTextField(labelWithString: "Pick your icon")
        Self.heading(title)
        let message = NSTextField(labelWithString: "Change it any time from the Loon menu.")
        Self.message(message)
        let grid = Self.column([], spacing: 14)
        var row = NSStackView()
        for icon in AppIcon.allCases {
            let button = AppIconChoiceButton(icon: icon)
            button.identifier = NSUserInterfaceItemIdentifier("welcome.icon.\(icon.id)")
            button.target = self
            button.action = #selector(pickIcon(_:))
            iconButtons.append(button)
            if row.arrangedSubviews.count == 4 {
                grid.addArrangedSubview(row)
                row = NSStackView()
            }
            row.spacing = 18
            row.addArrangedSubview(button)
        }
        grid.addArrangedSubview(row)
        seasonsButton.identifier = NSUserInterfaceItemIdentifier("welcome.seasons")
        seasonsButton.target = self
        seasonsButton.action = #selector(followSeasons)
        let page = Self.column([title, message, grid, seasonsButton], spacing: 8)
        page.setCustomSpacing(28, after: message)
        page.setCustomSpacing(22, after: grid)
        let appIcon = appIcon
        artworkLoad = Task { [weak self] in
            for icon in AppIcon.allCases {
                guard let image = await appIcon.artwork(icon, points: 76) else { continue }
                self?.iconButtons.first { $0.icon == icon }?.artwork = image
            }
        }
        // Held at the top: stretched to the step's height, the column would push the seasons far below the icons.
        let holder = NSView()
        page.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: holder.topAnchor),
            page.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
        ])
        return holder
    }

    private var artworkLoad: Task<Void, Never>?

    /// Returns once the icon step's pictures are read.
    func settleArtwork() async { await artworkLoad?.value }

    func reloadIcons() {
        let choice = appIcon.choice
        for button in iconButtons { button.state = choice == .pinned(button.icon) ? .on : .off }
        seasonsButton.state = choice == .seasonal ? .on : .off
    }

    @objc func pickIcon(_ sender: AppIconChoiceButton) {
        appIcon.choose(.pinned(sender.icon))
        reloadIcons()
    }

    /// Follow the seasons on, or back to the default icon when unticked.
    @objc func followSeasons() {
        appIcon.choose(seasonsButton.state == .on ? .seasonal : .default)
        reloadIcons()
    }

    // MARK: 4. Tour

    private func makeTour() -> NSView {
        let title = NSTextField(labelWithString: "What makes Loon different")
        Self.heading(title)
        let hero = WelcomeFeature(symbol: "paintbrush.pointed", title: "Ultimate customization and Boosts",
                                  detail: "Color every space and sidebar your way. Boosts restyle any site and keep it that way.",
                                  large: true)
        let features = NSStackView(views: [
            WelcomeFeature(symbol: "command", title: "Launcher", detail: "Open, search and run any command from one box. Press ⌘T."),
            WelcomeFeature(symbol: "square.grid.2x2", title: "Spaces", detail: "Keep work, school and life apart, each with its own tabs."),
            WelcomeFeature(symbol: "rectangle.split.2x1", title: "Split View", detail: "Two pages side by side in one tab."),
        ])
        features.distribution = .fillEqually
        features.alignment = .top
        features.spacing = 12
        let band = WelcomeFeature(symbol: "checkmark.shield", title: "Open source, safe and here for good",
                                  detail: Self.tourNote, tint: .systemGreen)
        band.identifier = NSUserInterfaceItemIdentifier("welcome.openSource")
        let page = Self.column([title, hero, features, band], spacing: 12)
        page.setCustomSpacing(22, after: title)
        NSLayoutConstraint.activate([
            hero.widthAnchor.constraint(equalTo: page.widthAnchor),
            features.widthAnchor.constraint(equalTo: page.widthAnchor),
        ] + features.arrangedSubviews.map { $0.heightAnchor.constraint(equalTo: features.heightAnchor) } + [
            band.widthAnchor.constraint(equalTo: page.widthAnchor),
        ])
        return page
    }

    // MARK: 5. Default browser

    private func makeDefaultBrowser() -> NSView {
        defaultIcon.imageScaling = .scaleProportionallyUpOrDown
        defaultIcon.translatesAutoresizingMaskIntoConstraints = false
        Self.heading(defaultTitle, size: 28)
        Self.message(defaultMessage)
        defaultButton.identifier = NSUserInterfaceItemIdentifier("welcome.makeDefault")
        defaultButton.target = self
        defaultButton.action = #selector(makeDefault)
        notNowButton.identifier = NSUserInterfaceItemIdentifier("welcome.notNow")
        notNowButton.target = self
        notNowButton.action = #selector(notNow)
        let page = Self.column([defaultIcon, defaultTitle, defaultMessage, defaultButton, notNowButton], spacing: 10)
        page.setCustomSpacing(18, after: defaultIcon)
        page.setCustomSpacing(30, after: defaultMessage)
        let holder = NSView()
        page.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(page)
        NSLayoutConstraint.activate([
            page.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            page.centerYAnchor.constraint(equalTo: holder.centerYAnchor, constant: 10),
            defaultIcon.widthAnchor.constraint(equalToConstant: 112),
            defaultIcon.heightAnchor.constraint(equalToConstant: 112),
            defaultButton.widthAnchor.constraint(equalToConstant: 300),
        ])
        return holder
    }

    /// Whether the step asks: not when Loon already is the default browser, or this build cannot be one.
    var asksForDefault: Bool { application.defaultBrowser.canAsk }

    private func reloadDefaultBrowser() {
        defaultIcon.image = appIcon.image ?? NSApp.applicationIconImage
        let asks = asksForDefault
        defaultTitle.stringValue = asks ? DefaultBrowserCard.title : "You’re all set"
        defaultMessage.stringValue = asks ? "Links you open in other apps will open in Loon." : "Enjoy Loon."
        defaultButton.title = asks ? DefaultBrowserCard.buttonTitle : "Start Browsing"
        notNowButton.isHidden = !asks
    }

    // Both buttons answer the sidebar's offer too. `finish` makes that offer, so it goes first: on a Mac whose default
    // browser still names Loon's earlier identifier, only an offer already made can be ended for good.

    /// macOS asks the person to confirm, as from the sidebar's offer; the welcome closes either way.
    @objc func makeDefault() {
        finish()
        if asksForDefault { application.makeDefaultBrowser(from: browserWindow) }
    }

    @objc func notNow() {
        finish()
        application.endDefaultBrowserOffer()
    }
}

extension BrowserApplication {
    /// The welcome's first step ended with no import: a library this build made, still empty, gets the starter set, its
    /// Work space in the accent File > New Space would give it, and the launch icon pass fetches its six sites' icons
    /// now. Any other library, or any when `adding` is false, gets nothing, and the offer ends either way.
    func endStarterSetOffer(in window: BrowserWindowController?, adding: Bool = true) {
        guard store.starterSetDue else { return }
        do {
            guard try store.endStarterSetOffer(workSettings: adding ? Theme.newSpaceSettings(at: 1) : nil) != nil else { return }
        } catch {
            report(error, in: window)
            return
        }
        refreshWindows()
        if let window { fetchIconsOfAddedRows(in: window.context) }
    }

    /// Shows the welcome over `window`, or brings the one showing to the front.
    @discardableResult
    func showWelcome(in window: BrowserWindowController?, appIcon: AppIconController = .shared) -> WelcomeWindowController {
        if let welcome {
            if !isHidden { welcome.window?.makeKeyAndOrderFront(nil) }
            return welcome
        }
        let welcome = WelcomeWindowController(application: self, window: window, appIcon: appIcon)
        self.welcome = welcome
        welcomeDue = true
        if !isHidden {
            if let frame = window?.window?.frame, let panel = welcome.window {
                panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.midY - panel.frame.height / 2))
            } else {
                welcome.window?.center()
            }
            welcome.showWindow(nil)
        }
        return welcome
    }
}

// MARK: - Views

/// One step's dot, drawn rather than set on a layer so its color follows Light and Dark.
@MainActor
final class StepDot: NSView {
    var color = NSColor.tertiaryLabelColor { didSet { needsDisplay = true } }

    override var intrinsicContentSize: NSSize { NSSize(width: 8, height: 8) }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}

/// One of the welcome's three ways to begin: a large picture, a title and a line under it, on a raised card that
/// lights in the accent under the pointer.
@MainActor
final class WelcomeTile: NSButton {
    private let picture = NSImageView()
    private let titleLabel: NSTextField
    private let detailLabel: NSTextField
    private var hovering = false { didSet { needsDisplay = true } }

    var detail: String {
        get { detailLabel.stringValue }
        set {
            detailLabel.stringValue = newValue
            setAccessibilityHelp(newValue)
        }
    }

    override var image: NSImage? {
        get { picture.image }
        set { picture.image = newValue }
    }

    init(title: String, detail: String) {
        titleLabel = NSTextField(labelWithString: title)
        detailLabel = NSTextField(wrappingLabelWithString: detail)
        super.init(frame: .zero)
        isBordered = false
        self.title = ""
        setAccessibilityLabel(title)
        setAccessibilityHelp(detail)
        translatesAutoresizingMaskIntoConstraints = false
        picture.imageScaling = .scaleProportionallyUpOrDown
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.alignment = .center
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.alignment = .center
        for view in [picture, titleLabel, detailLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: topAnchor, constant: 24),
            picture.centerXAnchor.constraint(equalTo: centerXAnchor),
            picture.widthAnchor.constraint(equalToConstant: 48),
            picture.heightAnchor.constraint(equalToConstant: 48),
            titleLabel.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 14),
            titleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            detailLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])
        detailLabel.preferredMaxLayoutWidth = 170
        trackPointer([.mouseEnteredAndExited, .activeInActiveApp])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isEnabled: Bool { didSet { alphaValue = isEnabled ? 1 : 0.55 } }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
        Theme.controlFill.setFill()
        shape.fill()
        if isEnabled && (hovering || isHighlighted) {
            NSColor.controlAccentColor.withAlphaComponent(0.10).setFill()
            shape.fill()
        }
        (isEnabled && hovering ? NSColor.controlAccentColor.withAlphaComponent(0.6) : NSColor.separatorColor).setStroke()
        shape.lineWidth = 1
        shape.stroke()
    }
}

/// A tour feature: a symbol in a soft round plate, a title and a line; `large` for the hero, `tint` for a colored band.
@MainActor
final class WelcomeFeature: NSView {
    let titleLabel: NSTextField
    let detailLabel: NSTextField
    private let tint: NSColor?

    init(symbol: String, title: String, detail: String, large: Bool = false, tint: NSColor? = nil) {
        self.tint = tint
        titleLabel = NSTextField(labelWithString: title)
        detailLabel = NSTextField(wrappingLabelWithString: detail)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        translatesAutoresizingMaskIntoConstraints = false
        let plate = NSView()
        plate.wantsLayer = true
        let side: CGFloat = large ? 44 : 30
        plate.layer?.cornerRadius = side / 2
        plate.layer?.backgroundColor = (tint ?? .controlAccentColor).withAlphaComponent(0.16).cgColor
        let icon = NSImageView(image: Theme.symbol(symbol, title, pointSize: large ? 20 : 14, weight: .semibold) ?? NSImage())
        icon.contentTintColor = tint ?? .controlAccentColor
        titleLabel.font = .systemFont(ofSize: large ? 17 : 13, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: large ? 13 : 12)
        detailLabel.textColor = .secondaryLabelColor
        for view in [plate, icon, titleLabel, detailLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let inset: CGFloat = large ? 20 : 14
        let words = side + 12
        NSLayoutConstraint.activate([
            plate.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            plate.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            plate.widthAnchor.constraint(equalToConstant: side),
            plate.heightAnchor.constraint(equalToConstant: side),
            icon.centerXAnchor.constraint(equalTo: plate.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: plate.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset + words),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -inset),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: inset + (large ? 2 : 0)),
            detailLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            detailLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            // At most this low, so a row of features can share the tallest one's height.
            detailLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -inset),
            detailLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset).withPriority(.defaultLow),
            plate.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -inset),
        ])
        detailLabel.preferredMaxLayoutWidth = large ? 560 : 130
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        let width = detailLabel.alignmentRect(forFrame: detailLabel.frame).width
        if width > 0, abs(detailLabel.preferredMaxLayoutWidth - width) > 0.5 {
            detailLabel.preferredMaxLayoutWidth = width
            superview?.needsLayout = true
        }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = (tint?.withAlphaComponent(0.10) ?? Theme.controlFill).cgColor
    }
}

/// An app icon to pick: its artwork, its name under it, ringed in the accent while chosen.
@MainActor
final class AppIconChoiceButton: NSButton {
    let icon: AppIcon
    private let picture = NSImageView()
    private let nameLabel: NSTextField
    var artwork: NSImage? {
        get { picture.image }
        set { picture.image = newValue }
    }

    init(icon: AppIcon) {
        self.icon = icon
        nameLabel = NSTextField(labelWithString: icon.displayName)
        super.init(frame: .zero)
        isBordered = false
        title = ""
        setButtonType(.pushOnPushOff)
        setAccessibilityLabel(icon.displayName)
        translatesAutoresizingMaskIntoConstraints = false
        picture.imageScaling = .scaleProportionallyUpOrDown
        nameLabel.font = .systemFont(ofSize: 12, weight: .medium)
        nameLabel.alignment = .center
        for view in [picture, nameLabel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 112),
            heightAnchor.constraint(equalToConstant: 112),
            picture.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            picture.centerXAnchor.constraint(equalTo: centerXAnchor),
            picture.widthAnchor.constraint(equalToConstant: 76),
            picture.heightAnchor.constraint(equalToConstant: 76),
            nameLabel.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 4),
            nameLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var state: NSControl.StateValue { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        guard state == .on else { return }
        let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 16, yRadius: 16)
        NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
        ring.fill()
        NSColor.controlAccentColor.setStroke()
        ring.lineWidth = 2
        ring.stroke()
    }
}

/// A space on the welcome's spaces list: its icon, which opens a menu of pictures, and its name, edited in place.
@MainActor
final class SpaceRow: NSView {
    let spaceID: SpaceID
    let iconButton = NSButton()
    let nameField = NSTextField()

    init(space: Space) {
        spaceID = space.id
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        iconButton.bezelStyle = .flexiblePush
        iconButton.imagePosition = .imageOnly
        iconButton.setAccessibilityLabel("Icon for \(space.name)")
        iconButton.translatesAutoresizingMaskIntoConstraints = false
        nameField.stringValue = space.name
        nameField.font = .systemFont(ofSize: 13)
        nameField.bezelStyle = .roundedBezel
        nameField.cell?.sendsActionOnEndEditing = true
        nameField.setAccessibilityLabel("Name of \(space.name)")
        nameField.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconButton)
        addSubview(nameField)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            iconButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            iconButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconButton.widthAnchor.constraint(equalToConstant: 32),
            iconButton.heightAnchor.constraint(equalTo: nameField.heightAnchor),
            nameField.leadingAnchor.constraint(equalTo: iconButton.trailingAnchor, constant: 6),
            nameField.trailingAnchor.constraint(equalTo: trailingAnchor),
            nameField.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    func showIcon(of space: Space) {
        iconButton.image = Theme.spaceIcon(space.icon, name: space.name, size: 16, color: NSColor(space.settings.accent))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}

/// A small drawing of the sidebar as the welcome's choices make it: its color, its width against the others, and
/// the spaces along its foot, the shown one lit.
@MainActor
final class SidebarPreviewView: NSView {
    private(set) var tint = RGBAColor(red: 0, green: 0, blue: 0, alpha: 0)
    private var tinted = false
    private var width: Double = 250
    private var spaces: [Space] = []
    private var current: SpaceID?
    private var accent = NSColor.controlAccentColor

    override var isFlipped: Bool { true }

    func show(tint: RGBAColor, tinted: Bool, width: Double, spaces: [Space], current: SpaceID?, accent: NSColor) {
        self.tint = tint
        self.tinted = tinted
        self.width = width
        self.spaces = spaces
        self.current = current
        self.accent = accent
        setAccessibilityLabel("Sidebar preview, \(Int(width)) points wide")
        needsDisplay = true
    }

    /// The drawn sidebar's width: the widest size fills the view.
    var drawnWidth: CGFloat {
        let widest = WelcomeWindowController.sizes.map(\.width).max() ?? 310
        return bounds.width * CGFloat(min(width, widest) / widest)
    }

    override func draw(_ dirtyRect: NSRect) {
        let frame = NSRect(x: 0, y: 0, width: drawnWidth, height: bounds.height).insetBy(dx: 0.5, dy: 0.5)
        let shape = NSBezierPath(roundedRect: frame, xRadius: 14, yRadius: 14)
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (dark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.95, alpha: 1)).setFill()
        shape.fill()
        if tinted {
            NSColor(RGBAColor(red: tint.red, green: tint.green, blue: tint.blue, alpha: tint.alpha)).setFill()
            shape.fill()
        }
        NSColor.separatorColor.setStroke()
        shape.stroke()
        let ink = NSColor.labelColor.withAlphaComponent(0.10)
        // The window buttons, the address field and four favorites.
        for (index, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            color.withAlphaComponent(0.8).setFill()
            NSBezierPath(ovalIn: NSRect(x: 14 + CGFloat(index) * 14, y: 14, width: 9, height: 9)).fill()
        }
        let inner = frame.width - 28
        ink.setFill()
        NSBezierPath(roundedRect: NSRect(x: 14, y: 36, width: inner, height: 26), xRadius: 8, yRadius: 8).fill()
        let tile = (inner - 3 * 8) / 4
        for index in 0..<4 {
            NSBezierPath(roundedRect: NSRect(x: 14 + CGFloat(index) * (tile + 8), y: 72, width: tile, height: 34),
                         xRadius: 8, yRadius: 8).fill()
        }
        // The shown space's name, then its tabs.
        let shown = spaces.first { $0.id == current } ?? spaces.first
        if let shown {
            let icon = Theme.spaceIcon(shown.icon, name: shown.name, size: 13, color: .labelColor)
            icon.draw(in: NSRect(x: 16, y: 120, width: 14, height: 14))
            NSAttributedString(string: shown.name, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                                                               .foregroundColor: NSColor.labelColor])
                .draw(in: NSRect(x: 36, y: 119, width: inner - 24, height: 16))
        }
        for index in 0..<6 {
            let y = 146 + CGFloat(index) * 30
            guard y + 22 < bounds.height - 44 else { break }
            if index == 0 {
                NSColor.labelColor.withAlphaComponent(0.08).setFill()
                NSBezierPath(roundedRect: NSRect(x: 10, y: y - 4, width: frame.width - 20, height: 28), xRadius: 7, yRadius: 7).fill()
            }
            ink.setFill()
            NSBezierPath(roundedRect: NSRect(x: 18, y: y + 3, width: 14, height: 14), xRadius: 4, yRadius: 4).fill()
            NSBezierPath(roundedRect: NSRect(x: 40, y: y + 6, width: (inner - 30) * [0.8, 0.6, 0.7, 0.5, 0.65, 0.55][index],
                                             height: 8), xRadius: 4, yRadius: 4).fill()
        }
        // The space bar along the foot.
        let shownSpaces = spaces.prefix(8)
        let pitch: CGFloat = 26
        let start = frame.midX - CGFloat(shownSpaces.count) * pitch / 2
        for (index, space) in shownSpaces.enumerated() {
            let lit = space.id == shown?.id
            let rect = NSRect(x: start + CGFloat(index) * pitch + 4, y: bounds.height - 36, width: 18, height: 18)
            Theme.spaceIcon(space.icon, name: space.name, size: 14, color: lit ? accent : .secondaryLabelColor).draw(in: rect)
        }
    }
}
