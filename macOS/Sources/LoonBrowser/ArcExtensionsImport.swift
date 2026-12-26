// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions

/// The extensions part of Import from Arc: after the sidebar comes over, the summary says how many of Arc's
/// extensions Loon could bring over, and Review… lists them per Arc profile. Bring Over copies the ticked ones out
/// of Arc's folder through Loon's own extension importer, each turned off with nothing allowed, as one added by
/// hand. Nothing is downloaded, and nothing runs until the person turns it on in Settings > Extensions. See
/// docs/import.md.
@MainActor
extension ArcImportController {
    /// One extension the review offers, and the Loon profile it would go into.
    struct ExtensionOffer: Equatable {
        var found: ArcExtensionsImport.Found
        var arcProfileName: String
        var profileID: ProfileID
        var offer: ArcExtensionsImport.Offer
    }

    /// What Import from Arc found of Arc's extensions, for the review it opens.
    struct ExtensionFindings: Equatable {
        var folder: URL
        var offers: [ExtensionOffer]
        var unreadable: [ArcExtensionsImport.Unreadable]
    }

    /// The browser that records an extension as brought over from Arc.
    static let arcOrigin = "arc"
    /// The last findings an import showed, for tests and receipts.
    static var lastExtensionFindings: ExtensionFindings?

    /// Reads which of Arc's extensions are new to their Loon profiles, or newer than the copy brought over before.
    /// Profiles the sidebar import left out (`reserved`, or not there now) are left out here too.
    static func findExtensions(in folder: URL, library: ArcSidebarImport.Library, into profile: ProfileID,
                               application: BrowserApplication) async -> ExtensionFindings {
        let profiles = library.profiles
        let scan = await Task.detached(priority: .userInitiated) {
            ArcExtensionsImport.scan(folder: folder, profiles: profiles)
        }.value
        var offers: [ExtensionOffer] = []
        var origins: [ProfileID: [ExtensionID: ExtensionOrigin]] = [:]
        for found in scan.found {
            let loon = ArcSidebarImport.loonProfileID(for: found.profile, into: profile)
            guard application.state.profiles[loon] != nil,
                  !application.store.pendingProfileRemovals.contains(loon) else { continue }
            // Read from the install list on disk: asking for the profile's runtime would start it, which waits for Bring Over.
            if origins[loon] == nil { origins[loon] = ExtensionHost.origins(storageDirectory: application.extensionsDirectory(loon)) }
            let earlier = earlierCopy(of: found, in: origins[loon] ?? [:])
            guard let offer = ArcExtensionsImport.offer(found, broughtOver: earlier?.origin.version) else { continue }
            offers.append(ExtensionOffer(found: found, arcProfileName: arcProfileName(found.profile, library: library),
                                         profileID: loon, offer: offer))
        }
        let findings = ExtensionFindings(folder: folder, offers: offers, unreadable: scan.unreadable)
        lastExtensionFindings = findings
        return findings
    }

    /// The copy of `found` brought over from Arc before, among a profile's installed extensions' origins.
    static func earlierCopy(of found: ArcExtensionsImport.Found,
                            in origins: [ExtensionID: ExtensionOrigin]) -> (id: ExtensionID, origin: ExtensionOrigin)? {
        origins.filter { $0.value.browser == arcOrigin && $0.value.id == found.id }
            .max { ArcExtensionsImport.compareVersions($0.value.version, $1.value.version) == .orderedAscending }
            .map { ($0.key, $0.value) }
    }

    static func arcProfileName(_ profile: ArcSidebarImport.ArcProfile, library: ArcSidebarImport.Library) -> String {
        library.profileNames[profile.directory] ?? (profile == .default ? "Default" : profile.directory)
    }

    /// " 3 extensions found.", " 3 extensions found, including 1 update." or " 1 extension update found.", or nothing
    /// when there is nothing to offer.
    static func extensionsSentence(_ findings: ExtensionFindings) -> String {
        let count = findings.offers.count
        guard count > 0 else { return "" }
        let updates = findings.offers.filter { if case .update = $0.offer { true } else { false } }.count
        if updates == count { return " \(count.formatted()) extension \(count == 1 ? "update" : "updates") found." }
        var text = " \(count.formatted()) \(count == 1 ? "extension" : "extensions") found"
        if updates > 0 { text += ", including \(updates.formatted()) \(updates == 1 ? "update" : "updates")" }
        return text + "."
    }

    /// The summary's Review… button. Choosing it hides the summary, so `summary` is shown again with Undo and the
    /// `keeping` buttons for the rest of its time.
    static func reviewAction(_ findings: ExtensionFindings, in window: BrowserWindowController, summary: String?,
                             keeping: [NoticeView.Action] = []) -> NoticeView.Action? {
        guard !findings.offers.isEmpty else { return nil }
        return NoticeView.Action(title: "Review…") { [weak window] in
            guard let window else { return }
            ArcExtensionsReviewController.show(findings, in: window)
            if let summary { showWithUndo(summary, also: keeping, in: window) }
        }
    }
}

/// The list Review… opens: Arc's extensions under each Arc profile, every one ticked, with its version, what Loon's
/// extension review says won't work in Loon, and the Chrome-only parts left behind. Opening it copies each newest
/// version out of Arc's folder into a scratch folder, which Bring Over installs from and which is removed when the
/// list closes.
@MainActor
final class ArcExtensionsReviewController: NSWindowController, NSWindowDelegate {
    /// One row of the list.
    struct Row {
        var offer: ArcImportController.ExtensionOffer
        /// The scratch copy, once made; nil with `problem` when it could not be.
        var copy: URL?
        var report: ExtensionCapabilityReport?
        var problem: String?
        var ticked: Bool
    }

    /// What Bring Over came to, for tests and receipts.
    struct Outcome: Equatable {
        var installed: [ExtensionID] = []
        var updated: [ExtensionID] = []
        /// By the extension's name, why it was not brought over.
        var failed: [String: String] = [:]
    }

    private(set) static var current: ArcExtensionsReviewController?
    private(set) static var lastOutcome: Outcome?

    @discardableResult
    static func show(_ findings: ArcImportController.ExtensionFindings, in window: BrowserWindowController) -> ArcExtensionsReviewController {
        current?.close()
        let controller = ArcExtensionsReviewController(findings: findings, browserWindow: window)
        current = controller
        lastOutcome = nil
        if !window.application.isHidden { controller.showWindow(nil) }
        controller.prepareTask = Task { await controller.prepare() }
        return controller
    }

    let findings: ArcImportController.ExtensionFindings
    private weak var browserWindow: BrowserWindowController?
    let application: BrowserApplication
    private(set) var rows: [Row]
    /// Copying and reading each extension, started when the list opens.
    private(set) var prepareTask: Task<Void, Never>?
    private let scratch = FileManager.default.temporaryDirectory
        .appending(path: "loon-arc-extensions-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let stack = NSStackView()
    private var boxes: [Int: NSButton] = [:]
    let bringOverButton = NSButton(title: "Bring Over", target: nil, action: nil)
    let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private var isBringingOver = false
    /// Set once the list closes, so copying that finishes later removes its scratch folder instead of keeping it.
    private var isClosed = false

    init(findings: ArcImportController.ExtensionFindings, browserWindow: BrowserWindowController) {
        self.findings = findings
        self.browserWindow = browserWindow
        application = browserWindow.application
        rows = findings.offers.map { Row(offer: $0, ticked: true) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 480),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Extensions from Arc"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 460, height: 320)
        super.init(window: window)
        window.delegate = self
        build()
        rebuild()
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Model

    /// Copies each offered extension out of Arc's folder and reads what Loon's review reports for it.
    func prepare() async {
        let folder = findings.folder
        let scratch = scratch
        let jobs = rows.enumerated().map { ($0.offset, $0.element.offer.found) }
        let copies = await Task.detached(priority: .userInitiated) { () -> [Int: Result<URL, ArcExtensionsImport.CopyError>] in
            var results: [Int: Result<URL, ArcExtensionsImport.CopyError>] = [:]
            try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            for (index, found) in jobs {
                let destination = scratch.appending(path: "\(index)", directoryHint: .isDirectory)
                results[index] = Result { () throws(ArcExtensionsImport.CopyError) in
                    try ArcExtensionsImport.copy(found, from: folder, into: destination)
                    return destination
                }
            }
            return results
        }.value
        guard !isClosed else {
            try? FileManager.default.removeItem(at: scratch)
            return
        }
        for index in rows.indices {
            switch copies[index] {
            case .success(let url):
                rows[index].copy = url
                // A Chromium profile gets the package as Arc ran it; only a WebKit profile reads it through WebKit.
                let chromium = application.state.profiles[rows[index].offer.profileID]?.engine == .chromium
                do {
                    let report = chromium ? try ChromiumExtensionHost.capabilityReport(forPackageAt: url)
                        : try await ExtensionHost.capabilityReport(forPackageAt: url)
                    rows[index].report = report
                    if chromium, report.manifestVersion < 3 {
                        rows[index].problem = "Chromium no longer runs Manifest V2 extensions."
                        rows[index].ticked = false
                    }
                } catch {
                    rows[index].problem = "\(chromium ? "Chromium" : "WebKit") can’t read it: \(error.localizedDescription)"
                    rows[index].ticked = false
                }
            case .failure(let error):
                rows[index].problem = error.localizedDescription
                rows[index].ticked = false
            case nil:
                rows[index].problem = "Loon couldn’t copy it from Arc’s folder."
                rows[index].ticked = false
            }
        }
        rebuild()
    }

    func setTicked(_ ticked: Bool, id: String, profile: ProfileID) {
        guard let index = rows.firstIndex(where: { $0.offer.found.id == id && $0.offer.profileID == profile }),
              rows[index].copy != nil else { return }
        rows[index].ticked = ticked
        boxes[index]?.state = ticked ? .on : .off
    }

    /// Installs each ticked extension from its copy into its Loon profile, turned off with nothing allowed, then
    /// closes the list and says what came over.
    @discardableResult
    func bringOver() async -> Outcome {
        await prepareTask?.value
        guard !isBringingOver else { return Self.lastOutcome ?? Outcome() }
        isBringingOver = true
        bringOverButton.isEnabled = false
        var outcome = Outcome()
        var profiles: [ProfileID] = []
        for row in rows where row.ticked {
            guard let copy = row.copy else { continue }
            let offer = row.offer
            guard application.state.profiles[offer.profileID] != nil, let context = application.context(for: offer.profileID) else {
                outcome.failed[offer.found.name] = "Its Loon profile is gone."
                continue
            }
            guard let host = context.profile.extensionStore else {
                outcome.failed[offer.found.name] = "Extensions can’t run in its Loon profile: \(context.profile.extensionError ?? "unknown error")"
                continue
            }
            // Decided again against what is installed now: another window's review may have brought it over since.
            let installed = Dictionary(host.installedExtensions.compactMap { item in item.origin.map { (item.id, $0) } },
                                       uniquingKeysWith: { first, _ in first })
            let earlier = ArcImportController.earlierCopy(of: offer.found, in: installed)
            guard ArcExtensionsImport.offer(offer.found, broughtOver: earlier?.origin.version) != nil else { continue }
            let replacing = earlier?.id
            let origin = ExtensionOrigin(browser: ArcImportController.arcOrigin, id: offer.found.id, version: offer.found.version)
            do {
                let installed = try await host.install(from: copy, origin: origin, replacing: replacing)
                if replacing != nil { outcome.updated.append(installed.id) } else { outcome.installed.append(installed.id) }
                if !profiles.contains(offer.profileID) { profiles.append(offer.profileID) }
                application.extensionCoordinators[offer.profileID]?.send(.disabled(installed.id.rawValue))
            } catch {
                outcome.failed[offer.found.name] = error.localizedDescription
            }
        }
        for profile in profiles { application.extensionsDidChange(in: profile) }
        Self.lastOutcome = outcome
        if let browserWindow { Self.announce(outcome, profile: profiles.first, in: browserWindow) }
        // The welcome's button would list again what just came over.
        application.welcome?.reviewButton.isHidden = true
        close()
        return outcome
    }

    /// How long the notice saying what came over stays, Undo beside it or not.
    static let noticeSeconds: TimeInterval = 15

    static func announce(_ outcome: Outcome, profile: ProfileID?, in window: BrowserWindowController) {
        let brought = outcome.installed.count + outcome.updated.count
        var text = brought == 0 ? "No extensions came over from Arc."
            : "Brought over \(brought.formatted()) \(brought == 1 ? "extension" : "extensions") from Arc, turned off with nothing allowed."
        if !outcome.updated.isEmpty { text += " \(outcome.updated.count.formatted()) replaced an older copy." }
        if brought > 0 { text += " Turn each on in Settings > Extensions." }
        for name in outcome.failed.keys.sorted() { text += " Couldn’t bring over “\(name)”: \(outcome.failed[name]!)" }
        let message = text
        let style: NoticeView.Style = outcome.failed.isEmpty ? .info : .refusal
        let open = brought == 0 ? nil : NoticeView.Action(title: "Open Extensions") { [weak window] in
            guard let window else { return }
            ExtensionsSettingsController.show(for: window.application, profile: profile)
            // The import's Undo, offered beside it, stays for the rest of its time.
            ArcImportController.showWithUndo(message, style: style, atLeast: noticeSeconds, in: window)
        }
        // This notice takes the summary's place, so it carries the import's Undo while that lasts.
        guard !ArcImportController.showWithUndo(message, style: style, also: open.map { [$0] } ?? [], atLeast: noticeSeconds, in: window) else { return }
        window.sidebar.showNotice(message, style: style, duration: noticeSeconds, action: open)
    }

    func windowWillClose(_ notification: Notification) {
        isClosed = true
        prepareTask?.cancel()
        try? FileManager.default.removeItem(at: scratch)
        if Self.current === self { Self.current = nil }
    }

    override func close() {
        super.close()
        isClosed = true
        // A window that was never shown sends no close notice.
        try? FileManager.default.removeItem(at: scratch)
        if Self.current === self { Self.current = nil }
    }

    // MARK: Layout

    private func build() {
        let root = NSView()
        let intro = NSTextField(wrappingLabelWithString: "Loon copies the ticked extensions from Arc’s folder into the matching Loon profile. Each arrives turned off with nothing allowed: turn it on and choose what it may do in Settings > Extensions. Nothing is downloaded.")
        intro.font = .systemFont(ofSize: 12)
        intro.textColor = .secondaryLabelColor
        intro.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        let flipped = FlippedView()
        flipped.translatesAutoresizingMaskIntoConstraints = false
        flipped.addSubview(stack)
        let scroll = ListContainerScrollView()
        scroll.documentView = flipped
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.identifier = NSUserInterfaceItemIdentifier("arcExtensions.cancel")
        bringOverButton.target = self
        bringOverButton.action = #selector(bringOverClicked)
        bringOverButton.keyEquivalent = "\r"
        bringOverButton.identifier = NSUserInterfaceItemIdentifier("arcExtensions.bringOver")
        let buttons = NSStackView(views: [NSView(), cancelButton, bringOverButton])
        buttons.translatesAutoresizingMaskIntoConstraints = false
        for view in [intro, scroll, buttons] { root.addSubview(view) }
        NSLayoutConstraint.activate([
            intro.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            intro.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            intro.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: intro.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 12),
            buttons.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            buttons.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            flipped.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: flipped.topAnchor, constant: 10),
            stack.leadingAnchor.constraint(equalTo: flipped.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: flipped.trailingAnchor, constant: -12),
            stack.bottomAnchor.constraint(equalTo: flipped.bottomAnchor, constant: -10),
        ])
        window?.contentView = root
    }

    /// The rows under one heading per Arc profile, in the order found.
    private func rebuild() {
        stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
        boxes.removeAll()
        var shownProfiles: [ArcSidebarImport.ArcProfile] = []
        for (index, row) in rows.enumerated() {
            let found = row.offer.found
            if !shownProfiles.contains(found.profile) {
                shownProfiles.append(found.profile)
                addProfileHeading(found.profile, name: row.offer.arcProfileName, loon: row.offer.profileID)
            }
            let box = NSButton(checkboxWithTitle: Self.title(row), target: self, action: #selector(boxToggled(_:)))
            box.state = row.ticked ? .on : .off
            box.isEnabled = row.copy != nil && !isBringingOver
            box.tag = index
            box.identifier = NSUserInterfaceItemIdentifier("arcExtensions.\(found.id)")
            boxes[index] = box
            stack.addArrangedSubview(box)
            for line in Self.details(row) { stack.addArrangedSubview(Self.indented(Self.secondary(line))) }
        }
        if !findings.unreadable.isEmpty { stack.addArrangedSubview(Self.heading("Not readable")) }
        for item in findings.unreadable {
            stack.addArrangedSubview(Self.secondary("Couldn’t read the extension \(item.id) in Arc profile folder “\(item.profile.directory)”: none of its versions has a manifest Loon can use."))
        }
        bringOverButton.isEnabled = !isBringingOver
    }

    private func addProfileHeading(_ profile: ArcSidebarImport.ArcProfile, name: String, loon: ProfileID) {
        let loonName = application.state.profiles[loon]?.name ?? "?"
        stack.addArrangedSubview(Self.heading("Arc profile “\(name)”, into Loon profile “\(loonName)”"))
    }

    static func title(_ row: Row) -> String {
        let found = row.offer.found
        if case .update(let from) = row.offer.offer { return "\(found.name)  \(found.version), an update from \(from)" }
        return "\(found.name)  \(found.version)"
    }

    /// What won't work and what is left behind, as lines under the row.
    static func details(_ row: Row) -> [String] {
        var lines: [String] = []
        if let problem = row.problem { lines.append("Can’t bring this over: \(problem)") }
        if row.copy != nil, row.report == nil, row.problem == nil { lines.append("Reading what it asks for…") }
        if let report = row.report {
            // Native messaging is named with the other Chrome-only parts below.
            let unsupported = report.unsupportedRequests.filter { $0 != "nativeMessaging" }
            if !unsupported.isEmpty { lines.append("Won’t work in Loon: \(ListFormatter.localizedString(byJoining: unsupported))") }
        }
        let left = row.offer.found.chromeOnly.map(describe)
        if !left.isEmpty { lines.append("Left behind, Chrome only: \(ListFormatter.localizedString(byJoining: left))") }
        if row.offer.found.olderVersions > 0 {
            let n = row.offer.found.olderVersions
            lines.append("Only the newest version is copied; \(n.formatted()) older \(n == 1 ? "one stays" : "ones stay") in Arc.")
        }
        return lines
    }

    static func describe(_ part: ArcExtensionsImport.ChromeOnlyPart) -> String {
        switch part {
        case .nativeMessaging: "native messaging with apps on this Mac"
        case .signingData: "Chrome Web Store signing data (_metadata)"
        case .storeUpdates: "updates from the Chrome Web Store"
        }
    }

    private static func heading(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 12, weight: .semibold)
        return field
    }

    private static func secondary(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 11)
        field.textColor = .secondaryLabelColor
        field.preferredMaxLayoutWidth = 440
        return field
    }

    private static func indented(_ view: NSView) -> NSView {
        let row = NSStackView(views: [view])
        row.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 0)
        return row
    }

    // MARK: Actions

    @objc private func boxToggled(_ sender: NSButton) {
        guard rows.indices.contains(sender.tag) else { return }
        rows[sender.tag].ticked = sender.state == .on
    }

    @objc private func bringOverClicked() { Task { await bringOver() } }
    @objc private func cancelClicked() { close() }
}

/// The container of the extensions Arc has: a rounded well with a hairline edge, so the list stands apart from the
/// window background, which on current macOS is the same color as the list's.
@MainActor
private final class ListContainerScrollView: NSScrollView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        borderType = .noBorder
        drawsBackground = true
        backgroundColor = .controlBackgroundColor
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        applyBorderColor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBorderColor()
    }

    private func applyBorderColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}
