// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonExtensions
import UniformTypeIdentifiers

/// Settings > Extensions, for one profile at a time: add a folder or ZIP the person chose, review
/// what it asks for, grant only what they approve, enable or disable, opt into private
/// windows, uninstall, and see load errors and what will not work in Loon.
///
/// The wording is deliberately no stronger than what WebKit lets Loon observe: "loaded" does
/// not mean the background worker runs, and declared content rules are never shown as active.
@MainActor
final class ExtensionsSettingsController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    /// The pane of an open Settings window that has shown it; nil until the Extensions pane first shows, so a
    /// Settings window that never showed it reads no profile's extensions.
    static func shared(for application: BrowserApplication) -> ExtensionsSettingsController? {
        SettingsWindowController.shared(for: application)?.extensionsIfShown
    }

    /// Drops the Settings window of a browser that is shutting down.
    static func forget(_ application: BrowserApplication) {
        // The closed window can still lay out the pane's table after the browser is gone, and the pane holds the
        // browser unowned, so the table stops asking it for rows first.
        if let pane = shared(for: application) {
            pane.table.delegate = nil
            pane.table.dataSource = nil
        }
        SettingsWindowController.forget(application)
    }

    /// Opens Settings on the Extensions pane, showing `profile`'s extensions (the selected profile's when nil).
    @discardableResult
    static func show(for application: BrowserApplication, profile: ProfileID?) -> ExtensionsSettingsController {
        SettingsWindowController.show(for: application, pane: .extensions, profile: profile).extensions
    }

    unowned let application: BrowserApplication
    private(set) var profileID: ProfileID
    private(set) var selectedID: ExtensionID?
    private(set) var reports: [ExtensionID: ExtensionCapabilityReport] = [:]
    /// The extension just added, shown with its requests to approve before it runs.
    private(set) var reviewingID: ExtensionID?
    /// Requests ticked in the review, by permission name or host pattern.
    private(set) var reviewChoices: Set<String> = []
    private(set) var lastError: String?

    let profilePopup = SettingsPopUpButton()
    let addButton = SettingsButton(title: "Add Extension…", target: nil, action: nil)
    let table = NSTableView()
    let detail = NSStackView()
    let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private(set) var permissionControls: [String: NSSegmentedControl] = [:]
    private(set) var reviewCheckboxes: [String: NSButton] = [:]
    let enableCheckbox = SettingsButton(checkboxWithTitle: "Enabled", target: nil, action: nil)
    let privateCheckbox = SettingsButton(checkboxWithTitle: "Allow in private windows", target: nil, action: nil)
    let uninstallButton = SettingsButton(title: "Uninstall…", target: nil, action: nil)
    let approveButton = SettingsButton(title: "Allow Selected and Turn On", target: nil, action: nil)
    let keepOffButton = SettingsButton(title: "Keep Turned Off", target: nil, action: nil)

    /// The size the pane opens at in Settings; the person can make it larger or down to `minimumSize`.
    static let size = NSSize(width: 760, height: 560)
    static let minimumSize = NSSize(width: 640, height: 420)

    init(application: BrowserApplication) {
        self.application = application
        self.profileID = application.state.selectedProfile.id
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The Settings window the pane is in.
    var window: NSWindow? { SettingsWindowController.shared(for: application)?.window }

    override func loadView() {
        view = NSView(frame: NSRect(origin: .zero, size: Self.size))
        view.identifier = NSUserInterfaceItemIdentifier("settings.extensions")
        build()
    }

    var host: (any ProfileExtensions)? { application.context(for: profileID)?.profile.extensionStore }
    /// The engine that runs the chosen profile's extensions, as the settings name it.
    var engineName: String { application.state.profiles[profileID]?.engine == .chromium ? "Chromium" : "WebKit" }
    var installed: [InstalledExtension] { host?.installedExtensions ?? [] }

    // MARK: Layout

    private func build() {
        let root = view
        let intro = NSTextField(wrappingLabelWithString: "Extensions run in this profile only, on its engine: WebKit or Chromium. Loon adds only folders or .zip files you choose, and extensions you bring over from Arc; it does not download from extension stores, and nothing runs until you turn it on.")
        intro.font = .systemFont(ofSize: 12)
        intro.textColor = .secondaryLabelColor
        intro.translatesAutoresizingMaskIntoConstraints = false
        profilePopup.target = self
        profilePopup.action = #selector(profileChosen)
        profilePopup.identifier = NSUserInterfaceItemIdentifier("extensions.profile")
        profilePopup.setAccessibilityLabel("Profile")
        addButton.target = self
        addButton.action = #selector(addExtension)
        addButton.identifier = NSUserInterfaceItemIdentifier("extensions.add")
        let topRow = NSStackView(views: [NSTextField(labelWithString: "Profile:"), profilePopup, NSView(), addButton])
        topRow.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("extension"))
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 44
        table.style = .inset
        table.dataSource = self
        table.delegate = self
        table.identifier = NSUserInterfaceItemIdentifier("extensions.list")
        table.setAccessibilityLabel("Extensions in this profile")
        let listScroll = ListContainerScrollView()
        listScroll.documentView = table
        listScroll.hasVerticalScroller = true
        listScroll.translatesAutoresizingMaskIntoConstraints = false

        detail.orientation = .vertical
        detail.alignment = .leading
        detail.spacing = 8
        detail.translatesAutoresizingMaskIntoConstraints = false
        let flipped = FlippedView()
        flipped.translatesAutoresizingMaskIntoConstraints = false
        flipped.addSubview(detail)
        let detailScroll = NSScrollView()
        detailScroll.documentView = flipped
        detailScroll.hasVerticalScroller = true
        detailScroll.drawsBackground = false
        detailScroll.translatesAutoresizingMaskIntoConstraints = false

        for control in [enableCheckbox, privateCheckbox] { control.target = self }
        enableCheckbox.action = #selector(enableToggled)
        enableCheckbox.identifier = NSUserInterfaceItemIdentifier("extensions.enabled")
        privateCheckbox.action = #selector(privateToggled)
        privateCheckbox.identifier = NSUserInterfaceItemIdentifier("extensions.private")
        uninstallButton.target = self
        uninstallButton.action = #selector(uninstallClicked)
        uninstallButton.identifier = NSUserInterfaceItemIdentifier("extensions.uninstall")
        approveButton.target = self
        approveButton.action = #selector(approveClicked)
        approveButton.keyEquivalent = "\r"
        approveButton.identifier = NSUserInterfaceItemIdentifier("extensions.approve")
        keepOffButton.target = self
        keepOffButton.action = #selector(keepOffClicked)
        keepOffButton.identifier = NSUserInterfaceItemIdentifier("extensions.keepOff")
        emptyLabel.textColor = .secondaryLabelColor

        for view in [intro, topRow, listScroll, detailScroll] { root.addSubview(view) }
        NSLayoutConstraint.activate([
            intro.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            intro.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            intro.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            topRow.topAnchor.constraint(equalTo: intro.bottomAnchor, constant: 12),
            topRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            topRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            listScroll.topAnchor.constraint(equalTo: topRow.bottomAnchor, constant: 12),
            listScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            listScroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            listScroll.widthAnchor.constraint(equalToConstant: 230),
            detailScroll.topAnchor.constraint(equalTo: listScroll.topAnchor),
            detailScroll.leadingAnchor.constraint(equalTo: listScroll.trailingAnchor, constant: 16),
            detailScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            detailScroll.bottomAnchor.constraint(equalTo: listScroll.bottomAnchor),
            flipped.widthAnchor.constraint(equalTo: detailScroll.contentView.widthAnchor),
            detail.topAnchor.constraint(equalTo: flipped.topAnchor, constant: 4),
            detail.leadingAnchor.constraint(equalTo: flipped.leadingAnchor, constant: 4),
            detail.trailingAnchor.constraint(equalTo: flipped.trailingAnchor, constant: -4),
            detail.bottomAnchor.constraint(equalTo: flipped.bottomAnchor, constant: -4),
        ])
    }

    // MARK: Model

    func select(profile: ProfileID) {
        guard application.state.profiles[profile] != nil else { return }
        if profile != profileID {
            profileID = profile
            selectedID = nil
            reviewingID = nil
            reports.removeAll()
        }
        reload()
    }

    /// The profile shown was deleted: show one that exists (the selected profile) instead.
    func profileWasDeleted(_ id: ProfileID) {
        guard profileID == id else { return }
        reload()
    }

    /// Redraws from the host, fetching fresh capability reports.
    func reload() {
        if application.state.profiles[profileID] == nil { profileID = application.state.selectedProfile.id }
        profilePopup.removeAllItems()
        for profile in application.state.orderedProfiles {
            profilePopup.addItem(withTitle: profile.name)
            profilePopup.lastItem?.representedObject = profile.id
            if profile.id == profileID { profilePopup.select(profilePopup.lastItem) }
        }
        if selectedID.map({ id in !installed.contains { $0.id == id } }) ?? true { selectedID = installed.first?.id }
        table.reloadData()
        if let selectedID, let row = installed.firstIndex(where: { $0.id == selectedID }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        refreshTask = Task { await refreshReports() }
        rebuildDetail()
    }

    private(set) var refreshTask: Task<Void, Never>?

    func refreshReports() async {
        // Settings closing with its library cancels the refresh (`SettingsWindowController.forget`); a refresh that
        // runs later must not read the library, which may be gone.
        guard !Task.isCancelled, let host else { return }
        for item in host.installedExtensions {
            if let report = try? await host.capabilityReport(for: item.id) { reports[item.id] = report }
        }
        guard !Task.isCancelled else { return }
        table.reloadData()
        rebuildDetail()
    }

    /// Copies a package into the profile, disabled with nothing granted, and opens its review.
    @discardableResult
    func installPackage(at url: URL) async -> ExtensionID? {
        guard let host else {
            lastError = application.context(for: profileID)?.profile.extensionError ?? "Extensions are unavailable."
            rebuildDetail()
            return nil
        }
        do {
            let installed = try await host.install(from: url, origin: nil, replacing: nil)
            selectedID = installed.id
            reviewingID = installed.id
            reviewChoices = []
            lastError = nil
            reports[installed.id] = try? await host.capabilityReport(for: installed.id)
            reload()
            await refreshTask?.value
            return installed.id
        } catch {
            lastError = "Couldn’t add that extension: \(error.localizedDescription)"
            rebuildDetail()
            return nil
        }
    }

    func setReviewChoice(_ name: String, _ chosen: Bool) {
        if chosen { reviewChoices.insert(name) } else { reviewChoices.remove(name) }
        reviewCheckboxes[name]?.state = chosen ? .on : .off
    }

    /// Grants exactly the ticked requests, then turns the extension on.
    func approveReview() async {
        guard let id = reviewingID, let host, let report = reports[id] else { return }
        do {
            for permission in report.permissions where reviewChoices.contains(permission.name) {
                try await host.setPermission(permission.name, .grant(), for: id)
            }
            for access in report.hostAccess where reviewChoices.contains(access.pattern) {
                try await host.setHostAccess(access.pattern, .grant(), for: id)
            }
            reviewingID = nil
            try await host.enable(id)
            coordinator?.send(.loaded(id.rawValue, problem: host.installedExtension(id)?.loadError))
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        await finishChange()
    }

    func keepReviewOff() async {
        if let reviewingID { keptOff.insert(reviewingID) }
        reviewingID = nil
        await finishChange()
    }

    /// Extensions brought over from Arc that the person kept off from their review in this window, which then
    /// shows their ordinary settings instead.
    private var keptOff: Set<ExtensionID> = []

    /// An extension brought over from another browser that is off with nothing decided yet: it waits for the same
    /// review as one the person just added.
    static func awaitsReview(_ item: InstalledExtension, report: ExtensionCapabilityReport?) -> Bool {
        guard item.origin != nil, !item.isEnabled, let report else { return false }
        return report.permissions.allSatisfy { $0.status == .notDecided } && report.hostAccess.allSatisfy { $0.status == .notDecided }
    }

    func setEnabled(_ enabled: Bool, for id: ExtensionID) async {
        guard let host else { return }
        do {
            if enabled {
                try await host.enable(id)
                coordinator?.send(.loaded(id.rawValue, problem: host.installedExtension(id)?.loadError))
            } else {
                try await host.disable(id)
                coordinator?.send(.disabled(id.rawValue))
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        await finishChange()
    }

    /// Records the person's decision for a permission name or host pattern; nil forgets it.
    func decide(_ name: String, grant: Bool?, for id: ExtensionID) async {
        guard let host, let report = reports[id] else { return }
        let decision: ExtensionPermissionDecision = grant.map { $0 ? .grant() : .deny() } ?? .reset
        do {
            if report.hostAccess.contains(where: { $0.pattern == name }) {
                try await host.setHostAccess(name, decision, for: id)
            } else {
                try await host.setPermission(name, decision, for: id)
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        await finishChange()
    }

    func setPrivateAccess(_ allowed: Bool, for id: ExtensionID) async {
        do {
            try await host?.setPrivateBrowsingAccess(allowed, for: id)
        } catch {
            lastError = error.localizedDescription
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
            if selectedID == id { selectedID = nil }
            if reviewingID == id { reviewingID = nil }
        } catch {
            // The uninstall unloaded it before it failed.
            coordinator?.send(.disabled(id.rawValue))
            lastError = error.localizedDescription
        }
        await finishChange()
    }

    /// The profile's extension action core.
    private var coordinator: ExtensionCoordinator? { application.extensionCoordinators[profileID] }

    private func finishChange() async {
        application.extensionsDidChange(in: profileID)
        await refreshTask?.value
    }

    // MARK: Detail

    private func rebuildDetail() {
        // The detail's controls are new each time, so the Tab loop is linked again.
        defer { SettingsForm.linkKeyViews(in: view) }
        detail.arrangedSubviews.forEach { detail.removeArrangedSubview($0); $0.removeFromSuperview() }
        permissionControls.removeAll()
        reviewCheckboxes.removeAll()
        if let lastError { detail.addArrangedSubview(Self.banner(lastError)) }
        if let error = application.context(for: profileID)?.profile.extensionError {
            detail.addArrangedSubview(Self.banner("Extensions can’t run in this profile: \(error)"))
            return
        }
        guard let id = selectedID, let item = installed.first(where: { $0.id == id }) else {
            emptyLabel.stringValue = "No extensions in this profile. Use Add Extension… to choose an unpacked folder or a .zip of a WebExtension (Manifest V3 works best)."
            detail.addArrangedSubview(emptyLabel)
            return
        }
        let title = NSTextField(labelWithString: "\(item.displayName)  \(item.version)")
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        detail.addArrangedSubview(title)
        detail.addArrangedSubview(Self.secondary(Self.status(of: item, report: reports[id], held: application.holdsRestore,
                                                             engine: engineName)))
        let report = reports[id]
        if reviewingID != id, !keptOff.contains(id), Self.awaitsReview(item, report: report) {
            reviewingID = id
            reviewChoices = []
        }

        if reviewingID == id, let report {
            detail.addArrangedSubview(Self.heading("Review before turning on"))
            detail.addArrangedSubview(Self.secondary("Nothing is allowed yet. Tick only what you want this extension to have."))
            for permission in report.permissions where permission.support == .recognized {
                addReviewBox(permission.name, Self.describe(permission: permission.name), required: permission.requirement == .required)
            }
            for access in report.hostAccess where access.support == .recognized {
                addReviewBox(access.pattern, "Read and change pages on \(Self.describe(pattern: access.pattern))",
                             required: access.requirement == .required)
            }
            addUnsupported(report)
            detail.addArrangedSubview(NSStackView(views: [keepOffButton, approveButton]))
            return
        }

        enableCheckbox.state = item.isEnabled ? .on : .off
        privateCheckbox.state = item.allowsPrivateBrowsing ? .on : .off
        detail.addArrangedSubview(enableCheckbox)
        if host?.offersPrivateBrowsingAccess != false {
            detail.addArrangedSubview(privateCheckbox)
            detail.addArrangedSubview(Self.secondary("Private windows opened from this profile run it only while this is ticked. It is off unless you turn it on."))
        } else {
            detail.addArrangedSubview(Self.secondary("Private windows open from this profile run on WebKit, so this extension does not run there."))
        }
        if let loadError = item.loadError { detail.addArrangedSubview(Self.banner("Startup problem: \(loadError)")) }
        guard let report else {
            detail.addArrangedSubview(Self.secondary("Reading what this extension asks for…"))
            detail.addArrangedSubview(uninstallButton)
            return
        }
        if !report.permissions.isEmpty {
            detail.addArrangedSubview(Self.heading("Permissions"))
            for permission in report.permissions {
                addDecisionRow(permission.name, Self.describe(permission: permission.name), requirement: permission.requirement,
                               support: permission.support, status: permission.status)
            }
        }
        if !report.hostAccess.isEmpty {
            detail.addArrangedSubview(Self.heading("Site access"))
            for access in report.hostAccess {
                addDecisionRow(access.pattern, Self.describe(pattern: access.pattern), requirement: access.requirement,
                               support: access.support, status: access.status)
            }
        }
        addUnsupported(report)
        switch report.contentRules {
        case .none: break
        case .inactive(let reason, let rulesets):
            detail.addArrangedSubview(Self.heading("Content rules"))
            detail.addArrangedSubview(Self.secondary("\(Self.rulesText(rulesets)) declared, not applied: \(reason)"))
        case .permittedUnconfirmed(let rulesets):
            detail.addArrangedSubview(Self.heading("Content rules"))
            detail.addArrangedSubview(Self.secondary(engineName == "Chromium"
                ? "\(Self.rulesText(rulesets)) allowed. Chromium applies them while the extension is on."
                : "\(Self.rulesText(rulesets)) allowed. WebKit compiles them in the background and does not report when they take effect, so Loon can’t confirm filtering is active."))
        }
        let problems = report.engineWarnings + report.runtimeErrors
        if !problems.isEmpty {
            detail.addArrangedSubview(Self.heading("Reported by \(engineName)"))
            for problem in problems { detail.addArrangedSubview(Self.secondary(problem)) }
        }
        detail.addArrangedSubview(uninstallButton)
    }

    private func addReviewBox(_ name: String, _ text: String, required: Bool) {
        let box = SettingsButton(checkboxWithTitle: required ? text : "\(text) (optional)", target: self, action: #selector(reviewToggled(_:)))
        box.identifier = NSUserInterfaceItemIdentifier("review.\(name)")
        box.state = reviewChoices.contains(name) ? .on : .off
        box.toolTip = name
        reviewCheckboxes[name] = box
        detail.addArrangedSubview(box)
    }

    private func addUnsupported(_ report: ExtensionCapabilityReport) {
        guard !report.unsupportedRequests.isEmpty else { return }
        detail.addArrangedSubview(Self.heading("Won’t work in Loon"))
        for permission in report.permissions where permission.support != .recognized {
            detail.addArrangedSubview(Self.secondary("\(permission.name): \(Self.reason(permission.support, engine: engineName))"))
        }
        for access in report.hostAccess where access.support != .recognized {
            detail.addArrangedSubview(Self.secondary("\(access.pattern): \(Self.reason(access.support, engine: engineName))"))
        }
    }

    private func addDecisionRow(_ name: String, _ text: String, requirement: ExtensionCapabilityReport.Requirement,
                                support: ExtensionCapabilityReport.Support, status: ExtensionCapabilityReport.Status) {
        let label = NSTextField(wrappingLabelWithString: requirement == .optional ? "\(text) (optional)" : text)
        label.font = .systemFont(ofSize: 12)
        label.toolTip = name
        label.preferredMaxLayoutWidth = 280
        guard support == .recognized else {
            let row = NSStackView(views: [label, Self.secondary("not available")])
            detail.addArrangedSubview(row)
            return
        }
        let control = SettingsSegmentedControl(labels: ["Allow", "Deny"], trackingMode: .selectOne, target: self,
                                               action: #selector(decisionChanged(_:)))
        control.identifier = NSUserInterfaceItemIdentifier("perm.\(name)")
        control.controlSize = .small
        control.selectedSegment = switch status {
        case .granted: 0
        case .denied: 1
        case .notDecided: -1
        }
        control.setAccessibilityLabel("\(text): \(status == .granted ? "allowed" : status == .denied ? "denied" : "not decided")")
        permissionControls[name] = control
        let state = Self.secondary(status == .notDecided ? "not decided" : "")
        detail.addArrangedSubview(NSStackView(views: [label, control, state]))
    }

    // MARK: Text

    /// `held`: safe mode (`LaunchRecovery`) holds the profile's extensions back, so one turned on has not started
    /// yet rather than failed to.
    static func status(of item: InstalledExtension, report: ExtensionCapabilityReport?, held: Bool = false,
                       engine: String = "WebKit") -> String {
        if !item.isEnabled { return item.loadError.map { "Off. Last start failed: \($0)" } ?? "Off" }
        if !item.isLoaded, held { return "On, waiting for Continue Normally" }
        if !item.isLoaded { return "On, but not running: \(item.loadError ?? "it did not start")" }
        if item.loadError != nil { return "On and loaded, but its background script reported a problem" }
        return report?.hasBackgroundContent == true && engine == "WebKit"
            ? "On and loaded (WebKit doesn’t confirm its background script runs)" : "On and loaded"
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
        default: name
        }
    }

    static func describe(pattern: String) -> String {
        pattern == "<all_urls>" || pattern == "*://*/*" ? "all websites" : pattern
    }

    static func reason(_ support: ExtensionCapabilityReport.Support, engine: String = "WebKit") -> String {
        switch support {
        case .recognized: "supported"
        case .unrecognizedByEngine: "\(engine) doesn’t support this; the extension runs without it."
        case .unavailableInHost(let reason): reason
        }
    }

    static func rulesText(_ rulesets: [ExtensionCapabilityReport.Ruleset]) -> String {
        let rules = rulesets.compactMap(\.ruleCount).reduce(0, +)
        return "\(rulesets.count) rule set\(rulesets.count == 1 ? "" : "s") (\(rules) rule\(rules == 1 ? "" : "s"))"
    }

    static func heading(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 12, weight: .semibold)
        return field
    }

    static func secondary(_ text: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 11)
        field.textColor = .secondaryLabelColor
        field.preferredMaxLayoutWidth = 440
        return field
    }

    static func banner(_ text: String) -> NSTextField {
        let field = secondary(text)
        field.textColor = .systemOrange
        field.identifier = NSUserInterfaceItemIdentifier("extensions.error")
        return field
    }

    // MARK: Actions

    @objc func profileChosen() {
        (profilePopup.selectedItem?.representedObject as? ProfileID).map(select(profile:))
    }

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

    @objc func reviewToggled(_ sender: NSButton) {
        guard let name = reviewCheckboxes.first(where: { $0.value === sender })?.key else { return }
        setReviewChoice(name, sender.state == .on)
    }

    @objc func approveClicked() { Task { await approveReview() } }
    @objc func keepOffClicked() { Task { await keepReviewOff() } }

    @objc func enableToggled() {
        guard let id = selectedID else { return }
        Task { await setEnabled(enableCheckbox.state == .on, for: id) }
    }

    @objc func privateToggled() {
        guard let id = selectedID else { return }
        Task { await setPrivateAccess(privateCheckbox.state == .on, for: id) }
    }

    @objc func uninstallClicked() {
        guard let id = selectedID else { return }
        Task { await uninstall(id) }
    }

    @objc func decisionChanged(_ sender: NSSegmentedControl) {
        guard let id = selectedID, let name = permissionControls.first(where: { $0.value === sender })?.key else { return }
        Task { await decide(name, grant: sender.selectedSegment == 0, for: id) }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { installed.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = installed[row]
        let name = NSTextField(labelWithString: item.displayName)
        name.font = .systemFont(ofSize: 13, weight: .medium)
        var text = item.isEnabled ? (item.loadError == nil ? "On" : "On, with a problem") : "Off"
        if item.origin?.browser == ArcImportController.arcOrigin { text += " · from Arc" }
        let status = Self.secondary(text)
        if item.loadError != nil { status.textColor = .systemOrange }
        let stack = NSStackView(views: [name, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 1
        return stack
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard table.selectedRow >= 0, table.selectedRow < installed.count else { return }
        let id = installed[table.selectedRow].id
        guard id != selectedID else { return }
        selectedID = id
        rebuildDetail()
    }
}

/// A document view that lays out from the top.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// The extensions list's container: a rounded well with a hairline edge, so the list stands apart from the
/// window background, which on current macOS is the same color as the list's.
@MainActor
final class ListContainerScrollView: NSScrollView {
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
