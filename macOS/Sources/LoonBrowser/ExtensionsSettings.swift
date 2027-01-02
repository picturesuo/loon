// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import UniformTypeIdentifiers

/// Settings > Extensions, for one profile at a time: its extensions as one list with their switches, and behind each a
/// page with its permissions, sites, problems and Uninstall. An extension just added, or off with nothing decided yet,
/// shows its review there instead, where the person allows only what they switch on before it first runs.
///
/// The wording is deliberately no stronger than what the engine lets Loon observe: "loaded" does not mean the
/// background worker runs, and declared content rules are never shown as active.
@MainActor
final class ExtensionsSettingsController: NSViewController {
    /// The pane of an open Settings window that has shown it; nil until the Extensions pane first shows, so a
    /// Settings window that never showed it reads no profile's extensions.
    static func shared(for application: BrowserApplication) -> ExtensionsSettingsController? {
        SettingsWindowController.shared(for: application)?.extensionsIfShown
    }

    /// Opens Settings on the list of `profile`'s extensions (the selected profile's when nil).
    @discardableResult
    static func show(for application: BrowserApplication, profile: ProfileID?) -> ExtensionsSettingsController {
        SettingsWindowController.show(for: application, pane: .extensions, profile: profile).extensions
    }

    unowned let application: BrowserApplication // lint-allow: no-unowned owner reference, to become weak
    private(set) var profileID: ProfileID
    /// The extension whose page is shown; nil shows the list.
    private(set) var selectedID: ExtensionID?
    private(set) var reports: [ExtensionID: ExtensionCapabilityReport] = [:]
    /// The packages whose report was read, or could not be, since the profile was chosen.
    private var read: Set<Package> = []
    /// The extension whose page shows its requests to approve before it runs.
    private(set) var reviewingID: ExtensionID?
    /// Requests switched on in the review, by permission name or host pattern.
    private(set) var reviewChoices: Set<String> = []
    /// The last change that failed, and the extension it was asked of; gone once the person leaves the page showing it.
    private(set) var lastError: String?
    private var lastErrorID: ExtensionID?

    /// What takes the place of the page's title: the list's title, profile and Add…, or an extension's name and switch.
    let header = NSView()
    let profileMenu = BoostMenuTile(label: "Profile", form: .pill, tone: .quiet)
    let addButton = BoostTile(label: "Add…", symbol: nil, form: .pill)
    let backButton = BoostTile(label: "Back to Extensions", symbol: "chevron.left", form: .plain)
    let enableSwitch = SettingsSwitch(label: "Enabled")
    private let listHeader = NSStackView()
    private let detailHeader = NSStackView()
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let versionLabel = SettingsForm.value("")

    let listPage = SettingsPage("extensions.list")
    let detailPage = SettingsPage("extensions.detail")
    private let listError = ExtensionsSettingsController.problemNote("")
    private let list = SettingsGroup(nil)
    private(set) var rows: [ExtensionRow] = []
    let emptyView = NSStackView()
    private let addFirstButton = BoostTile(label: "Add Extension…", symbol: nil, form: .pill)

    private(set) var permissionControls: [String: BoostMenuTile] = [:]
    private(set) var reviewSwitches: [String: SettingsSwitch] = [:]
    let privateSwitch = SettingsSwitch(label: "Allow in private windows")
    let optionsButton = BoostTile(label: "Options", symbol: nil, form: .pill)
    let uninstallButton = BoostTile(label: "Uninstall…", symbol: nil, form: .pill, tone: .destructive)
    private let footer = SettingsFooter()
    private var footerHeight: NSLayoutConstraint?
    let approveButton = BoostTile(label: "Allow and Turn On", symbol: nil, form: .pill, tone: .solid)
    let keepOffButton = BoostTile(label: "Keep Off", symbol: nil, form: .pill, tone: .quiet)

    init(application: BrowserApplication) {
        self.application = application
        self.profileID = application.state.selectedProfile.id
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The Settings window the pane is in.
    var window: NSWindow? { isClosed ? nil : SettingsWindowController.shared(for: application)?.window }

    override func loadView() {
        view = NSView(frame: NSRect(origin: .zero, size: SettingsWindowController.pageSize))
        view.identifier = NSUserInterfaceItemIdentifier("settings.extensions")
        build()
    }

    /// The library closed with its Settings window. A change still waiting on the engine ends later and must not read
    /// the library then: it may be gone.
    private var isClosed = false

    func close() {
        isClosed = true
        refreshTask?.cancel()
    }

    var host: (any ProfileExtensions)? {
        isClosed ? nil : application.context(for: profileID)?.profile.extensionStore
    }
    var installed: [InstalledExtension] { host?.installedExtensions ?? [] }
    private var selected: InstalledExtension? { installed.first { $0.id == selectedID } }

    // MARK: Layout

    private func build() {
        let actions: [(NSControl, Selector, String)] = [
            (addButton, #selector(addExtension), "extensions.add"),
            (addFirstButton, #selector(addExtension), "extensions.addFirst"),
            (backButton, #selector(goBack), "extensions.back"),
            (enableSwitch, #selector(enableToggled), "extensions.enabled"),
            (privateSwitch, #selector(privateToggled), "extensions.private"),
            (optionsButton, #selector(optionsClicked), "extensions.options"),
            (uninstallButton, #selector(uninstallClicked), "extensions.uninstall"),
            (approveButton, #selector(approveClicked), "extensions.approve"),
            (keepOffButton, #selector(keepOffClicked), "extensions.keepOff"),
        ]
        for (control, action, identifier) in actions {
            control.target = self
            control.action = action
            control.identifier = NSUserInterfaceItemIdentifier(identifier)
        }
        addButton.setAccessibilityLabel("Add Extension…")
        backButton.keyEquivalent = "\u{1b}"
        approveButton.keyEquivalent = "\r"
        optionsButton.toolTip = "Open this extension’s own settings"
        profileMenu.identifier = NSUserInterfaceItemIdentifier("extensions.profile")
        profileMenu.choices = { [weak self] in self?.profileChoices ?? [] }

        buildHeader()
        listPage.show([listError, list])
        buildEmptyView()
        footer.show([keepOffButton, approveButton])
        for part in [listPage, detailPage, emptyView, footer] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        let footerHeight = footer.heightAnchor.constraint(equalToConstant: 0)
        self.footerHeight = footerHeight
        NSLayoutConstraint.activate([
            footerHeight,
            footer.leadingAnchor.constraint(equalTo: view.leadingAnchor), footer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            emptyView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            // The page starts below its title, so its own middle would sit low on the card.
            emptyView.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20),
        ] + [listPage, detailPage].flatMap { page in [
            page.topAnchor.constraint(equalTo: view.topAnchor), page.bottomAnchor.constraint(equalTo: footer.topAnchor),
            page.leadingAnchor.constraint(equalTo: view.leadingAnchor), page.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ] })
    }

    private func buildHeader() {
        let title = NSTextField(labelWithString: SettingsPane.extensions.title)
        for label in [title, nameLabel] {
            label.font = .systemFont(ofSize: 15, weight: .semibold)
            label.lineBreakMode = .byTruncatingTail
        }
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        profileMenu.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        profileMenu.widthAnchor.constraint(lessThanOrEqualToConstant: 180).isActive = true
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setAccessibilityElement(false)
        iconView.widthAnchor.constraint(equalToConstant: ExtensionRow.iconSide).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: ExtensionRow.iconSide).isActive = true
        let names = NSStackView(views: [nameLabel, versionLabel])
        names.alignment = .firstBaseline
        names.spacing = 4
        listHeader.setViews([title], in: .leading)
        listHeader.setViews([profileMenu, addButton], in: .trailing)
        detailHeader.setViews([backButton, iconView, names], in: .leading)
        detailHeader.setViews([enableSwitch], in: .trailing)
        detailHeader.setCustomSpacing(4, after: backButton)
        let margin = SettingsForm.margin
        // A label draws its words 2 points in, and the back arrow's plate is wider than the arrow.
        for (stack, leading) in [(listHeader, margin - 2), (detailHeader, margin - 8)] {
            stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.centerYAnchor.constraint(equalTo: header.centerYAnchor),
                stack.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: leading),
                stack.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -margin),
            ])
        }
        header.heightAnchor.constraint(equalToConstant: BoostTile.pillHeight).isActive = true
    }

    private func buildEmptyView() {
        let icon = NSImageView(image: Theme.symbol(SettingsPane.extensions.symbol, "", pointSize: 34, weight: .regular) ?? NSImage())
        icon.contentTintColor = .tertiaryLabelColor
        icon.setAccessibilityElement(false)
        let title = NSTextField(labelWithString: "No extensions")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let line = SettingsForm.note("Add a folder or .zip file.")
        line.font = .systemFont(ofSize: 12)
        emptyView.orientation = .vertical
        emptyView.spacing = 6
        for part in [icon, title, line, addFirstButton] { emptyView.addArrangedSubview(part) }
        emptyView.setCustomSpacing(12, after: icon)
        emptyView.setCustomSpacing(16, after: line)
    }

    // MARK: Model

    func select(profile: ProfileID) {
        guard application.state.profiles[profile] != nil else { return }
        if profile != profileID {
            profileID = profile
            reports.removeAll()
            read.removeAll()
            leavePage()
        }
        reload()
    }

    /// The profile shown was deleted: show one that exists (the selected profile) instead.
    func profileWasDeleted(_ id: ProfileID) {
        guard profileID == id else { return }
        select(profile: application.state.selectedProfile.id)
    }

    /// Redraws from the host, fetching fresh capability reports.
    func reload() {
        guard !isClosed else { return }
        guard application.state.profiles[profileID] != nil else { return profileWasDeleted(profileID) }
        // The newest reading is the one shown.
        refreshTask?.cancel()
        refreshTask = Task { await refreshReports() }
        render()
    }

    private(set) var refreshTask: Task<Void, Never>?

    func refreshReports() async {
        guard !Task.isCancelled, let host else { return }
        for item in host.installedExtensions {
            let report = try? await host.capabilityReport(for: item.id)
            guard !Task.isCancelled else { return }
            if let report { reports[item.id] = report }
            read.insert(Package(item))
        }
        render()
    }

    /// Shows the page of extension `id`, or its review while it waits for one.
    func open(_ id: ExtensionID) {
        leavePage()
        selectedID = id
        render()
    }

    func showList() {
        guard selectedID != nil else { return }
        leavePage()
        render()
    }

    @objc func goBack() { showList() }

    private func leavePage() {
        // One that failed meanwhile and is not on this page has yet to be shown.
        if selectedID == nil || lastErrorID == selectedID { fail(nil) }
        selectedID = nil
        reviewingID = nil
        reviewChoices = []
    }

    private func fail(_ message: String?, on id: ExtensionID? = nil) {
        lastError = message
        lastErrorID = message == nil ? nil : id
    }

    /// Copies a package into the profile, disabled with nothing granted, and opens its review.
    @discardableResult
    func installPackage(at url: URL) async -> ExtensionID? {
        guard !isClosed else { return nil }
        guard let host else {
            fail(application.context(for: profileID)?.profile.extensionError ?? "Extensions are unavailable.")
            render()
            return nil
        }
        let profile = profileID
        do {
            let installed = try await host.install(from: url, origin: nil, replacing: nil)
            reports[installed.id] = try? await host.capabilityReport(for: installed.id)
            read.insert(Package(installed))
            leavePage()
            selectedID = installed.id
            reviewingID = installed.id
            reload()
            await refreshTask?.value
            return installed.id
        } catch {
            leavePage()
            // The person can have moved on to another profile's list, where the failure is not its own.
            let place = profile == profileID ? "" : application.state.profiles[profile].map { " to \($0.name)" } ?? ""
            fail("Couldn’t add that extension\(place): \(error.localizedDescription)")
            render()
            return nil
        }
    }

    func setReviewChoice(_ name: String, _ chosen: Bool) {
        if chosen { reviewChoices.insert(name) } else { reviewChoices.remove(name) }
        reviewSwitches[name]?.state = chosen ? .on : .off
    }

    /// Grants exactly the requests switched on, then turns the extension on.
    func approveReview() async {
        guard let id = reviewingID, let host, let report = reports[id] else { return }
        // What was on at the click: the page can show another extension's review before the last grant is recorded.
        let choices = reviewChoices
        do {
            for permission in report.permissions where choices.contains(permission.name) {
                try await host.setPermission(permission.name, .grant(), for: id)
            }
            for access in report.hostAccess where choices.contains(access.pattern) {
                try await host.setHostAccess(access.pattern, .grant(), for: id)
            }
            endReview(of: id)
            try await host.enable(id)
            coordinator?.send(.loaded(id.rawValue, problem: host.installedExtension(id)?.loadError))
            fail(nil)
        } catch {
            fail(error.localizedDescription, on: id)
        }
        await finishChange()
    }

    func keepReviewOff() async {
        guard let id = reviewingID else { return }
        endReview(of: id)
        showList()
        await finishChange()
    }

    private func endReview(of id: ExtensionID) {
        markReviewed(id)
        guard reviewingID == id else { return }
        reviewingID = nil
        reviewChoices = []
    }

    /// One installed copy of an extension. Another copy can replace it under the same id and version, with nothing
    /// decided.
    private struct Package: Hashable {
        let id: ExtensionID
        let installedAt: Date

        init(_ item: InstalledExtension) {
            id = item.id
            installedAt = item.installedAt
        }
    }

    /// Packages the person has decided about in this window. One of them that is off with nothing decided shows its
    /// ordinary page and switch rather than its review again.
    private var reviewed: Set<Package> = []

    private func markReviewed(_ id: ExtensionID) {
        if let item = host?.installedExtension(id) { reviewed.insert(Package(item)) }
    }

    /// Off, with every request it makes still undecided: it is reviewed before it is first turned on.
    static func awaitsReview(_ item: InstalledExtension, report: ExtensionCapabilityReport?) -> Bool {
        guard !item.isEnabled, let report else { return false }
        let statuses = report.permissions.filter { $0.support == .recognized }.map(\.status)
            + report.hostAccess.filter { $0.support == .recognized }.map(\.status)
        return !statuses.isEmpty && statuses.allSatisfy { $0 == .notDecided }
    }

    private func awaitsReview(_ item: InstalledExtension) -> Bool {
        !reviewed.contains(Package(item)) && Self.awaitsReview(item, report: reports[item.id])
    }

    /// Whether the switch of `item` can act. Until its requests are read, one that is off may still need its review.
    private func canSwitch(_ item: InstalledExtension) -> Bool {
        item.isEnabled || read.contains(Package(item))
    }

    func setEnabled(_ enabled: Bool, for id: ExtensionID) async {
        guard let host else { return }
        markReviewed(id)
        do {
            if enabled {
                try await host.enable(id)
                coordinator?.send(.loaded(id.rawValue, problem: host.installedExtension(id)?.loadError))
            } else {
                try await host.disable(id)
                coordinator?.send(.disabled(id.rawValue))
            }
            fail(nil)
        } catch {
            fail(error.localizedDescription, on: id)
        }
        await finishChange()
    }

    /// Records the person's decision for a permission name or host pattern; nil forgets it.
    func decide(_ name: String, grant: Bool?, for id: ExtensionID) async {
        guard let host, let report = reports[id] else { return }
        markReviewed(id)
        let decision: ExtensionPermissionDecision = grant.map { $0 ? .grant() : .deny() } ?? .reset
        do {
            if report.hostAccess.contains(where: { $0.pattern == name }) {
                try await host.setHostAccess(name, decision, for: id)
            } else {
                try await host.setPermission(name, decision, for: id)
            }
            fail(nil)
        } catch {
            fail(error.localizedDescription, on: id)
        }
        await finishChange()
    }

    func setPrivateAccess(_ allowed: Bool, for id: ExtensionID) async {
        do {
            try await host?.setPrivateBrowsingAccess(allowed, for: id)
            fail(nil)
        } catch {
            fail(error.localizedDescription, on: id)
        }
        await finishChange()
    }

    func uninstall(_ id: ExtensionID) async {
        guard let host, let item = host.installedExtension(id) else { return }
        let confirmation = Confirmation(kind: .uninstallExtension, title: "Uninstall “\(item.displayName)”?",
                                        message: "Its files, settings and stored data are removed from this profile.",
                                        confirmTitle: "Uninstall", isDestructive: true)
        guard application.confirm(confirmation, in: application.window(showing: profileID)) else { return }
        coordinator?.send(.uninstallBegan(id.rawValue))
        do {
            try await host.uninstall(id)
            coordinator?.send(.uninstalled(id.rawValue))
            reports[id] = nil
            if selectedID == id { leavePage() }
        } catch {
            // The uninstall unloaded it before it failed.
            coordinator?.send(.disabled(id.rawValue))
            fail(error.localizedDescription, on: id)
        }
        await finishChange()
    }

    /// The profile's extension action core.
    private var coordinator: ExtensionCoordinator? { isClosed ? nil : application.extensionCoordinators[profileID] }

    private func finishChange() async {
        guard !isClosed else { return }
        application.extensionsDidChange(in: profileID)
        await refreshTask?.value
    }

    // MARK: Drawing

    /// The extension whose page was last drawn, nil for the list.
    private var drawnID: ExtensionID?

    private func render() {
        guard isViewLoaded, !isClosed else { return }
        let settings = SettingsWindowController.shared(for: application)
        let held = settings?.window?.firstResponder
        if selected == nil, selectedID != nil { leavePage() }
        if let item = selected {
            if item.isEnabled, reviewingID == item.id { endReview(of: item.id) }
            if reviewingID == nil, awaitsReview(item) { reviewingID = item.id }
            renderDetail(item)
        } else {
            renderList()
        }
        let onList = selected == nil
        if !onList { emptyView.isHidden = true }
        listHeader.isHidden = !onList
        listPage.isHidden = !onList
        detailHeader.isHidden = onList
        detailPage.isHidden = onList
        footer.isHidden = reviewingID == nil
        footerHeight?.constant = reviewingID == nil ? 0 : SettingsFooter.height
        // Hidden, a key equivalent can still act.
        backButton.isEnabled = !onList
        approveButton.isEnabled = reviewingID != nil

        let left = drawnID
        let moved = left != selectedID
        drawnID = selectedID
        if moved { detailPage.scrollToTop() }
        // The pages' controls can be new, so the Tab loop is linked again.
        SettingsForm.linkKeyViews(in: view)
        settings?.restoreKeyboard(held, in: [header, view], moved: moved,
                                  next: onList ? rows.first { $0.id == left }.map { $0.openButton.isHidden ? $0.reviewButton : $0.openButton } : nil)
    }

    private func renderList() {
        let items = installed
        let blocked = application.context(for: profileID)?.profile.extensionError
        profileMenu.value = application.state.profiles[profileID]?.name ?? ""
        profileMenu.isHidden = application.state.orderedProfiles.count < 2
        addButton.isEnabled = blocked == nil
        addButton.isHidden = items.isEmpty && blocked == nil
        emptyView.isHidden = !items.isEmpty || blocked != nil
        if rows.map(\.package) != items.map(ExtensionRow.Package.init) {
            rows = items.map { item in
                let row = ExtensionRow(item, icon: icon(of: item))
                row.onOpen = { [weak self] in self?.open(item.id) }
                row.onSwitch = { [weak self] on in Task { await self?.setEnabled(on, for: item.id) } }
                return row
            }
            list.show(rows)
        }
        for (row, item) in zip(rows, items) {
            row.refresh(item, problem: problem(of: item), awaitsReview: awaitsReview(item), canSwitch: canSwitch(item))
        }
        list.isHidden = rows.isEmpty
        let failed = items.first { $0.id == lastErrorID }
        let error = blocked.map { "Extensions can’t run in this profile: \($0)" }
            ?? newError(on: lastErrorID, besides: failed.flatMap(problem(of:))).flatMap { error -> String? in
                // An extension this list does not have is another profile's.
                lastErrorID == nil ? error : failed.map { "\($0.displayName): \(error)" }
            }
        listError.stringValue = error ?? ""
        listError.isHidden = error == nil
    }

    /// The message of the last failed change when it was asked of `id`, unless `problem` already says it.
    private func newError(on id: ExtensionID?, besides problem: String?) -> String? {
        guard lastErrorID == id else { return nil }
        return lastError.flatMap { problem?.contains($0) == true ? nil : $0 }
    }

    private func icon(of item: InstalledExtension) -> NSImage {
        host?.packageFolder(item.id).flatMap { ExtensionIcon.own(in: $0, pixels: 64, side: ExtensionRow.iconSide) }
            ?? Theme.monogram(for: item.displayName, size: ExtensionRow.iconSide)
    }

    /// One part of an extension's page. The page is built anew only when its parts differ; otherwise its controls stay,
    /// with the keyboard and a switch's motion, and only their values change.
    private enum Part: Equatable {
        struct Request: Equatable {
            let name: String
            let text: String
        }
        case problems([String])
        case note(String)
        case review(String, [Request])
        case decisions(String, [Request])
        case reports(String, [String])
        case privateWindows
        case buttons(hasOptions: Bool)
    }
    private var drawnParts: (id: ExtensionID, parts: [Part])?

    private func renderDetail(_ item: InstalledExtension) {
        nameLabel.stringValue = item.displayName
        nameLabel.toolTip = item.displayName
        versionLabel.stringValue = item.version
        enableSwitch.setAccessibilityLabel("Enable \(item.displayName)")
        enableSwitch.isHidden = reviewingID != nil
        enableSwitch.state = item.isEnabled ? .on : .off
        enableSwitch.isEnabled = canSwitch(item)
        privateSwitch.state = item.allowsPrivateBrowsing ? .on : .off
        let parts = parts(of: item)
        if drawnParts?.id != item.id || drawnParts?.parts != parts {
            drawnParts = (item.id, parts)
            iconView.image = icon(of: item)
            permissionControls.removeAll()
            reviewSwitches.removeAll()
            detailPage.show(parts.map(view(for:)))
        }
        for (name, toggle) in reviewSwitches { toggle.state = reviewChoices.contains(name) ? .on : .off }
        guard let report = reports[item.id] else { return }
        let statuses = report.permissions.map { ($0.name, $0.status) } + report.hostAccess.map { ($0.pattern, $0.status) }
        for (name, status) in statuses {
            permissionControls[name]?.value = Self.name(of: status)
            permissionControls[name]?.isOn = status == .granted
        }
    }

    private func parts(of item: InstalledExtension) -> [Part] {
        let problem = problem(of: item)
        let startup = item.isLoaded ? item.loadError.map { "Startup problem: \($0)" } : nil
        let wrong = [problem, newError(on: item.id, besides: problem), startup].compactMap { $0 }
        var parts = wrong.isEmpty ? [] : [Part.problems(wrong)]
        guard let report = reports[item.id] else {
            return parts + [.note("Reading what this extension asks for…"), .buttons(hasOptions: false)]
        }
        let reviews = reviewingID == item.id
        let permissions = report.permissions.filter { $0.support == .recognized }.map {
            Part.Request(name: $0.name, text: Self.describe(permission: $0.name) + ($0.requirement == .optional ? " (optional)" : ""))
        }
        let sites = report.hostAccess.filter { $0.support == .recognized }.map { access in
            let site = Self.describe(pattern: access.pattern)
            let text = reviews ? "Read and change pages on \(site)" : site == access.pattern ? site : "All websites"
            return Part.Request(name: access.pattern, text: text + (access.requirement == .optional ? " (optional)" : ""))
        }
        if reviews {
            parts.append(.note(permissions.isEmpty && sites.isEmpty ? "It asks for no permissions."
                : "Nothing is allowed yet. Turn on only what you want it to have."))
        }
        let requests = reviews ? Part.review : Part.decisions
        if !permissions.isEmpty { parts.append(requests("Permissions", permissions)) }
        if !sites.isEmpty { parts.append(requests("Sites", sites)) }
        let unsupported = report.permissions.map { ($0.name, $0.support) } + report.hostAccess.map { ($0.pattern, $0.support) }
        var reasons: [(reason: String, names: [String])] = []
        for (name, support) in unsupported where support != .recognized {
            let reason = Self.reason(support)
            if let index = reasons.firstIndex(where: { $0.reason == reason }) {
                reasons[index].names.append(name)
            } else {
                reasons.append((reason, [name]))
            }
        }
        let wontWork = reasons.isEmpty ? []
            : [Part.reports("Won’t work in Loon", reasons.map { "\($0.names.joined(separator: ", ")): \($0.reason)" })]
        guard !reviews else { return parts + wontWork }
        parts.append(host?.offersPrivateBrowsingAccess == false ? .note("Private windows can’t run this extension.") : .privateWindows)
        switch report.contentRules {
        case .none: break
        case .inactive(let reason, let rulesets):
            parts.append(.reports("Content rules", ["\(Self.rulesText(rulesets)) declared, not applied: \(reason)"]))
        case .permittedUnconfirmed(let rulesets):
            parts.append(.reports("Content rules", ["\(Self.rulesText(rulesets)) allowed. Loon can’t confirm when they take effect."]))
        }
        parts += wontWork
        let problems = report.engineWarnings + report.runtimeErrors
        if !problems.isEmpty { parts.append(.reports("Reported problems", problems)) }
        return parts + [.buttons(hasOptions: host?.optionsPageURL(for: item.id) != nil)]
    }

    private func view(for part: Part) -> NSView {
        switch part {
        case .problems(let lines): return Self.notes(lines.map(Self.problemNote))
        case .note(let text): return Self.notes([SettingsForm.note(text)])
        case .reports(let title, let lines): return SettingsGroup(title, [Self.notes(lines.map(SettingsForm.note))])
        case .privateWindows: return SettingTile(privateSwitch.label, controls: [privateSwitch])
        case .buttons(let hasOptions):
            let buttons = NSStackView()
            buttons.setViews(hasOptions ? [optionsButton, uninstallButton] : [uninstallButton], in: .leading)
            return buttons
        case .review(let title, let requests):
            return SettingsGroup(title, requests.map { request in
                let toggle = SettingsSwitch(label: request.text)
                toggle.identifier = NSUserInterfaceItemIdentifier("review.\(request.name)")
                toggle.target = self
                toggle.action = #selector(reviewToggled(_:))
                reviewSwitches[request.name] = toggle
                return tile(request, control: toggle)
            })
        case .decisions(let title, let requests):
            return SettingsGroup(title, requests.map { request in
                let menu = BoostMenuTile(label: request.text, form: .plain)
                menu.identifier = NSUserInterfaceItemIdentifier("perm.\(request.name)")
                menu.choices = { [weak self] in self?.choices(for: request.name) ?? [] }
                permissionControls[request.name] = menu
                // The menu draws its arrows 8 points in from its edge, so they end where a switch does.
                return tile(request, control: menu, trailingInset: 4)
            })
        }
    }

    private func tile(_ request: Part.Request, control: NSView, trailingInset: CGFloat = 12) -> SettingTile {
        let tile = SettingTile(request.text, controls: [control], wraps: true, trailingInset: trailingInset)
        tile.toolTip = request.name
        return tile
    }

    /// The three states of a request. The tile shows the host's answer, not the pick, so a refused change shows as it is.
    private func choices(for name: String) -> [SiteSettingRow.Choice] {
        guard let id = selectedID, let report = reports[id] else { return [] }
        let status = report.permissions.first { $0.name == name }?.status ?? report.hostAccess.first { $0.pattern == name }?.status
        let states: [(ExtensionCapabilityReport.Status, Bool?)] = [(.granted, true), (.denied, false), (.notDecided, nil)]
        return states.map { state, grant in
            .init(title: Self.name(of: state), isSelected: status == state) { [weak self] in
                Task { await self?.decide(name, grant: grant, for: id) }
            }
        }
    }

    private var profileChoices: [SiteSettingRow.Choice] {
        application.state.orderedProfiles.map { profile in
            .init(title: profile.name, isSelected: profile.id == profileID) { [weak self] in self?.select(profile: profile.id) }
        }
    }

    // MARK: Text

    private func problem(of item: InstalledExtension) -> String? { Self.problem(of: item, held: application.holdsRestore) }

    /// What keeps an extension from running as its switch says, nil when nothing Loon knows of does.
    /// `held`: safe mode (`LaunchRecovery`) holds the profile's extensions back, so one turned on has not started
    /// yet rather than failed to.
    static func problem(of item: InstalledExtension, held: Bool = false) -> String? {
        if !item.isEnabled { return item.loadError.map { "Off. Last start failed: \($0)" } }
        if !item.isLoaded, held { return "On, waiting for Continue Normally" }
        if !item.isLoaded { return "On, but not running: \(item.loadError ?? "it did not start")" }
        return item.loadError == nil ? nil : "On and loaded, but its background script reported a problem"
    }

    static func name(of status: ExtensionCapabilityReport.Status) -> String {
        switch status {
        case .granted: "Allowed"
        case .denied: "Denied"
        case .notDecided: "Not decided"
        }
    }

    static func describe(permission name: String) -> String {
        switch name {
        case "storage", "unlimitedStorage": "Store data on this Mac"
        case "tabs": "See tab titles and addresses"
        case "activeTab": "Act on the current tab when you use it"
        case "scripting": "Run scripts on pages it can access"
        case "declarativeNetRequest", "declarativeNetRequestWithHostAccess": "Block or change page requests with its rules"
        case "contextMenus", "menus": "Add items to menus"
        case "alarms": "Run on a schedule"
        case "cookies": "Read and change cookies"
        case "webNavigation": "See which pages you visit"
        case "privacy": "Change your privacy settings"
        default: name
        }
    }

    static func describe(pattern: String) -> String {
        pattern == "<all_urls>" || pattern == "*://*/*" ? "all websites" : pattern
    }

    static func reason(_ support: ExtensionCapabilityReport.Support) -> String {
        switch support {
        case .recognized: "supported"
        case .unrecognizedByEngine: "not supported. The extension can still run."
        case .unavailableInHost(let reason): reason
        }
    }

    static func rulesText(_ rulesets: [ExtensionCapabilityReport.Ruleset]) -> String {
        let rules = rulesets.compactMap(\.ruleCount).reduce(0, +)
        return "\(rulesets.count) rule set\(rulesets.count == 1 ? "" : "s") (\(rules) rule\(rules == 1 ? "" : "s"))"
    }

    /// Notes one under another, starting where a group's heading does.
    private static func notes(_ lines: [NSTextField]) -> NSView {
        let stack = NSStackView(views: lines)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 2, bottom: 0, right: 2)
        for line in lines { line.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -4).isActive = true }
        return stack
    }

    /// A problem in the page's own words, wrapping at the page's width.
    static func problemNote(_ text: String) -> NSTextField {
        let note = SettingsForm.note(text)
        note.textColor = problemInk
        note.identifier = NSUserInterfaceItemIdentifier("extensions.error")
        return note
    }

    /// Orange that reads at the size of a note on a light card too.
    static let problemInk = Theme.adaptive(light: NSColor(srgbRed: 0.7, green: 0.33, blue: 0, alpha: 1), dark: .systemOrange)

    // MARK: Actions

    @objc func addExtension() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.zip, .folder]
        panel.message = "Choose an unpacked extension folder or a .zip file."
        guard let window, !application.isHidden else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                Task { await self?.installPackage(at: url) }
            }
        }
    }

    @objc private func reviewToggled(_ sender: SettingsSwitch) {
        guard let name = reviewSwitches.first(where: { $0.value === sender })?.key else { return }
        setReviewChoice(name, sender.state == .on)
    }

    @objc private func approveClicked() { Task { await approveReview() } }
    @objc private func keepOffClicked() { Task { await keepReviewOff() } }

    @objc private func enableToggled() {
        guard let id = selectedID else { return }
        let on = enableSwitch.state == .on
        Task { await setEnabled(on, for: id) }
    }

    @objc private func privateToggled() {
        guard let id = selectedID else { return }
        let on = privateSwitch.state == .on
        Task { await setPrivateAccess(on, for: id) }
    }

    @objc private func optionsClicked() {
        guard let id = selectedID else { return }
        ExtensionOptionsWindowController.show(id, profile: profileID, in: application)
    }

    @objc private func uninstallClicked() {
        guard let id = selectedID else { return }
        Task { await uninstall(id) }
    }
}

/// An extension's tile in the list: its icon and name over what is wrong with it, if anything, then its switch and an
/// arrow to its page. One still waiting for its review has Review in their place, so nothing turns it on unreviewed.
@MainActor
final class ExtensionRow: SettingTile {
    static let iconSide: CGFloat = 26

    /// What the tile's name and icon come from.
    struct Package: Equatable {
        let id: ExtensionID
        let name: String
        let version: String

        init(_ item: InstalledExtension) {
            id = item.id
            name = item.displayName
            version = item.version
        }
    }

    let package: Package
    var id: ExtensionID { package.id }
    let reviewButton = BoostTile(label: "Review", symbol: nil, form: .pill)
    let enabled: SettingsSwitch
    let openButton = BoostTile(label: "Open", symbol: "chevron.right", form: .plain)
    var onOpen: () -> Void = {}
    var onSwitch: (Bool) -> Void = { _ in }

    init(_ item: InstalledExtension, icon: NSImage) {
        package = Package(item)
        enabled = SettingsSwitch(label: "Enable \(item.displayName)")
        super.init(item.displayName, detail: "", icon: icon, controls: [reviewButton, enabled, openButton])
        titleLabel.toolTip = item.displayName
        reviewButton.setAccessibilityLabel("Review \(item.displayName)")
        openButton.setAccessibilityLabel("Open \(item.displayName)")
        let controls: [(NSControl, Selector, String)] = [
            (reviewButton, #selector(openPage), "review"), (enabled, #selector(switched), "enabled"),
            (openButton, #selector(openPage), "open"),
        ]
        for (control, action, name) in controls {
            control.target = self
            control.action = action
            control.identifier = NSUserInterfaceItemIdentifier("extensions.\(name).\(item.id.rawValue)")
        }
    }

    required init?(coder: NSCoder) { nil }

    func refresh(_ item: InstalledExtension, problem: String?, awaitsReview: Bool, canSwitch: Bool) {
        let line = problem ?? (awaitsReview ? "Nothing allowed yet" : nil)
        detailLabel?.stringValue = line ?? ""
        detailLabel?.isHidden = line == nil
        detailLabel?.textColor = problem == nil ? .secondaryLabelColor : ExtensionsSettingsController.problemInk
        detailLabel?.toolTip = problem
        reviewButton.isHidden = !awaitsReview
        enabled.isHidden = awaitsReview
        openButton.isHidden = awaitsReview
        // The arrow stands inside its button, which would leave it farther in than a pill or a switch.
        trailingInset = awaitsReview ? 12 : 4
        enabled.state = item.isEnabled ? .on : .off
        enabled.isEnabled = canSwitch
    }

    @objc private func openPage() { onOpen() }
    @objc private func switched() { onSwitch(enabled.state == .on) }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onOpen()
    }
}
