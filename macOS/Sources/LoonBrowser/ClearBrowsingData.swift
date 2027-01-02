// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit

/// History > Clear Browsing Data… (⇧⌘⌫): a sheet on a browser window that clears, for the window's profile only,
/// what a person ticks from the start of a range (the last hour, today, today and yesterday, or all time) until now.
/// Shown as a sheet, or only built in a hidden run, where tests set its controls and call `clear()`, as its Clear
/// button does.
@MainActor
final class ClearBrowsingDataPrompt: NSObject {
    enum Item: String, CaseIterable {
        case history, cookies, cache, archivedTabs, siteSuggestions

        var title: String {
            switch self {
            case .history: "History"
            case .cookies: "Cookies and site data"
            case .cache: "Cached files"
            case .archivedTabs: "Archived tabs"
            case .siteSuggestions: "Site suggestions"
            }
        }

        var detail: String {
            switch self {
            case .history: "The pages this profile visited."
            case .cookies: "Signs you out of most sites."
            case .cache: "Copies of pages and pictures kept to load faster."
            case .archivedTabs: "Tabs closed in that time, with their back and forward history."
            case .siteSuggestions: "Sites completed as you type, and every page suggested from before now."
            }
        }

        /// Kept in the profile's WebKit website data store, not in the library.
        var isWebsiteData: Bool { self == .cookies || self == .cache }
    }

    let profileID: ProfileID
    let alert = NSAlert()
    let ranges = NSPopUpButton(frame: .zero, pullsDown: false)
    private(set) var ticks: [Item: NSButton] = [:]
    /// The clearing Clear started, for tests to wait on.
    private(set) var clearing: Task<Void, Never>?
    private let onClear: (ClearBrowsingDataPrompt, Set<Item>, HistoryClearRange) async -> Void

    var clearButton: NSButton { alert.buttons[0] }

    /// What is ticked now.
    var chosen: Set<Item> { Set(ticks.filter { $0.value.state == .on }.map(\.key)) }

    var range: HistoryClearRange {
        (ranges.selectedItem?.representedObject as? String).flatMap(HistoryClearRange.init(rawValue:)) ?? .lastHour
    }

    /// - Parameter clearsWebsiteData: false for a Chromium profile, whose pages keep their cookies and cached files in
    ///   Chromium's own storage, which Loon cannot clear for a time range; those two ticks then stay off.
    init(profile: ProfileID, name: String, clearsWebsiteData: Bool,
         onClear: @escaping (ClearBrowsingDataPrompt, Set<Item>, HistoryClearRange) async -> Void) {
        profileID = profile
        self.onClear = onClear
        super.init()
        alert.messageText = "Clear Browsing Data"
        var text = "Removes what you tick from the profile “\(name)”, from the start of the time you choose until now. "
            + "Other profiles keep theirs, and your passkeys stay."
        if !clearsWebsiteData {
            text += " This profile runs on Chromium, so Loon can’t clear its cookies, site data or cached files yet."
        }
        alert.informativeText = text
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        clearButton.identifier = NSUserInterfaceItemIdentifier("clear-data.clear")
        alert.accessoryView = makeAccessory(clearsWebsiteData: clearsWebsiteData)
        updateClearButton()
    }

    private func makeAccessory(clearsWebsiteData: Bool) -> NSView {
        let rangeLabel = NSTextField(labelWithString: "Time range:")
        for range in HistoryClearRange.allCases {
            ranges.addItem(withTitle: Self.title(of: range))
            ranges.lastItem?.representedObject = range.rawValue
        }
        ranges.identifier = NSUserInterfaceItemIdentifier("clear-data.range")
        ranges.setAccessibilityLabel("Time range")
        let rangeRow = NSStackView(views: [rangeLabel, ranges])
        rangeRow.spacing = 8

        let column = NSStackView(views: [rangeRow])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.setCustomSpacing(14, after: rangeRow)
        for item in Item.allCases {
            let tick = NSButton(checkboxWithTitle: item.title, target: self, action: #selector(tickChanged(_:)))
            tick.identifier = NSUserInterfaceItemIdentifier("clear-data.\(item.rawValue)")
            tick.setAccessibilityHelp(item.detail)
            let offered = clearsWebsiteData || !item.isWebsiteData
            tick.isEnabled = offered
            // Archived tabs and site suggestions are Loon's own organization, not traces sites left, so they are
            // cleared only when a person ticks them.
            tick.state = offered && [.history, .cookies, .cache].contains(item) ? .on : .off
            ticks[item] = tick
            column.addArrangedSubview(entry(tick, detail: item.detail))
        }
        column.frame = NSRect(x: 0, y: 0, width: Self.accessoryWidth, height: column.fittingSize.height)
        return column
    }

    /// A tick with its detail under its title, past its box, in the small secondary type, dimmed when the tick is
    /// unavailable.
    private func entry(_ tick: NSButton, detail text: String) -> NSView {
        let detail = NSTextField(wrappingLabelWithString: text)
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detail.textColor = tick.isEnabled ? .secondaryLabelColor : .tertiaryLabelColor
        detail.setAccessibilityElement(false)
        tick.sizeToFit()
        let inset = tick.cell.map { $0.titleRect(forBounds: tick.bounds).minX } ?? 20
        detail.preferredMaxLayoutWidth = Self.accessoryWidth - inset
        let entry = NSView()
        for view in [tick, detail] {
            view.translatesAutoresizingMaskIntoConstraints = false
            entry.addSubview(view)
        }
        NSLayoutConstraint.activate([
            entry.widthAnchor.constraint(equalToConstant: Self.accessoryWidth),
            tick.topAnchor.constraint(equalTo: entry.topAnchor),
            tick.leadingAnchor.constraint(equalTo: entry.leadingAnchor),
            tick.trailingAnchor.constraint(lessThanOrEqualTo: entry.trailingAnchor),
            detail.topAnchor.constraint(equalTo: tick.bottomAnchor, constant: 1),
            detail.leadingAnchor.constraint(equalTo: entry.leadingAnchor, constant: inset),
            detail.trailingAnchor.constraint(lessThanOrEqualTo: entry.trailingAnchor),
            detail.bottomAnchor.constraint(equalTo: entry.bottomAnchor),
        ])
        return entry
    }

    private static let accessoryWidth: CGFloat = 300

    @objc private func tickChanged(_ sender: NSButton) { updateClearButton() }

    /// Clear does nothing with nothing ticked, so it is offered only once something is.
    private func updateClearButton() { clearButton.isEnabled = !chosen.isEmpty }

    /// What the Clear button does: clears what is ticked for the chosen range.
    func clear() {
        let items = chosen, range = range
        guard !items.isEmpty, clearing == nil else { return }
        clearing = Task { await onClear(self, items, range) }
    }

    static func title(of range: HistoryClearRange) -> String {
        switch range {
        case .lastHour: "The last hour"
        case .today: "Today"
        case .todayAndYesterday: "Today and yesterday"
        case .all: "All time"
        }
    }
}

extension BrowserApplication {
    /// Cookies and site data: everything WebKit keeps for sites but their cached copies.
    static let siteDataTypes = WKWebsiteDataStore.allWebsiteDataTypes().subtracting(cachedFileTypes)
    static let cachedFileTypes: Set<String> = [
        WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeOfflineWebApplicationCache,
    ]

    /// Clears `items` of `profile` from `range`'s start until now. The library's part goes first, as one transaction,
    /// so a library that refuses (read-only, full) leaves everything as it was and throws. Cookies, site data and
    /// cached files then go from the profile's own WebKit website data store; no other profile's store is touched.
    func clearBrowsingData(_ items: Set<ClearBrowsingDataPrompt.Item>, from range: HistoryClearRange,
                           in profile: ProfileID) async throws(CoreError) {
        var library: LibraryBrowsingData = []
        if items.contains(.history) { library.insert(.history) }
        if items.contains(.siteSuggestions) { library.insert(.siteSuggestions) }
        if items.contains(.archivedTabs) { library.insert(.archivedTabs) }
        let start = range.start(now: Date(), calendar: .autoupdatingCurrent)
        if !library.isEmpty {
            // Deleting archive entries ends no live page, so its effects need no carrying out; the windows redraw.
            try store.clearBrowsingData(library, from: range, in: profile)
            if library.contains(.siteSuggestions) {
                siteSuggestionsCleared(in: profile)
            } else if library.contains(.history) {
                historyRemoved(in: profile)
            }
            refreshWindows()
        }
        var types: Set<String> = []
        if items.contains(.cookies) { types.formUnion(Self.siteDataTypes) }
        if items.contains(.cache) { types.formUnion(Self.cachedFileTypes) }
        guard !types.isEmpty, state.profiles[profile]?.engine == .webkit,
              let dataStore = context(for: profile)?.profile.dataStore else { return }
        await dataStore.removeData(ofTypes: types, modifiedSince: start ?? .distantPast)
    }
}

extension BrowserApplication {
    /// The Clear Browsing Data sheet for `profile`, shown on `window` unless the run is hidden. A clear that worked
    /// calls `cleared`; one the library refuses is reported in `reportWindow`. `ended` hands the prompt back once it
    /// is cancelled or its clearing is over, for its owner to let it go.
    func showClearBrowsingData(for profile: ProfileID, on window: NSWindow?, reportingIn reportWindow: BrowserWindowController?,
                               cleared: @escaping () -> Void,
                               ended: @escaping (ClearBrowsingDataPrompt) -> Void) -> ClearBrowsingDataPrompt {
        let prompt = ClearBrowsingDataPrompt(
            profile: profile, name: state.profiles[profile]?.name ?? "",
            clearsWebsiteData: state.profiles[profile]?.engine == .webkit
        ) { [weak self, weak reportWindow] prompt, items, range in
            defer { ended(prompt) }
            guard let self else { return }
            do {
                try await self.clearBrowsingData(items, from: range, in: profile)
            } catch {
                self.report(error, in: reportWindow)
                return
            }
            cleared()
        }
        guard !isHidden, let window else { return prompt }
        prompt.alert.beginSheetModal(for: window) { [weak prompt] response in
            guard let prompt else { return }
            if response == .alertFirstButtonReturn { prompt.clear() } else { ended(prompt) }
        }
        return prompt
    }
}

extension BrowserWindowController {
    /// History > Clear Browsing Data… (⇧⌘⌫): asks, as a sheet on this window, what to clear for this window's profile
    /// and from when; a private window keeps nothing to clear and does not offer it.
    @objc func clearBrowsingData(_ sender: Any?) {
        guard window?.attachedSheet == nil else { return }
        clearBrowsingDataPrompt = application.showClearBrowsingData(
            for: profileID, on: window, reportingIn: self,
            cleared: { [weak self] in self?.sidebar.showNotice("Browsing data cleared for this profile.", style: .info) },
            ended: { [weak self] prompt in
                if self?.clearBrowsingDataPrompt === prompt { self?.clearBrowsingDataPrompt = nil }
            })
    }
}
