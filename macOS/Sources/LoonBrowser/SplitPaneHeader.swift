// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit

/// Navigation belongs to the live page in this card, not to whichever page was selected last.
@MainActor
final class SplitPaneHeader: NSView {
    static let height: CGFloat = 32
    let back = SidebarViewController.iconButton("chevron.left", "Back", id: "pane.back", size: 26)
    let forward = SidebarViewController.iconButton("chevron.right", "Forward", id: "pane.forward", size: 26)
    let reload = SidebarViewController.iconButton("arrow.clockwise", "Reload Page", id: "pane.reload", size: 26)
    let remove = SidebarViewController.iconButton("xmark", "Remove Pane from Split", id: "pane.remove", size: 26)
    let site = NSTextField(labelWithString: "")

    init(pane: ContentViewController) {
        super.init(frame: .zero)
        for (button, action) in [(back, #selector(pane.paneBack)), (forward, #selector(pane.paneForward)),
                                 (reload, #selector(pane.paneReload)), (remove, #selector(pane.removePane))] {
            button.target = pane
            button.action = action
            button.contentTintColor = .secondaryLabelColor
        }
        site.font = .systemFont(ofSize: 11, weight: .medium)
        site.textColor = .secondaryLabelColor
        site.alignment = .center
        site.lineBreakMode = .byTruncatingTail
        site.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let nav = NSStackView(views: [back, forward, reload])
        nav.spacing = 1
        for child in [nav, site, remove] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        NSLayoutConstraint.activate([
            nav.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5), nav.centerYAnchor.constraint(equalTo: centerYAnchor),
            remove.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5), remove.centerYAnchor.constraint(equalTo: centerYAnchor),
            site.centerYAnchor.constraint(equalTo: centerYAnchor), site.centerXAnchor.constraint(equalTo: centerXAnchor).withPriority(.defaultHigh),
            site.leadingAnchor.constraint(greaterThanOrEqualTo: nav.trailingAnchor, constant: 5),
            site.trailingAnchor.constraint(lessThanOrEqualTo: remove.leadingAnchor, constant: -5),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Only a network host and optional port, never a title, credentials, path, query or fragment.
    static func siteName(_ url: URL?) -> String? {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased()), let host = url.host() else { return nil }
        return host + (url.port.map { ":\($0)" } ?? "")
    }

    static let waitingTitle = "Search or enter address"

    /// - Parameter waiting: the pane is the empty one Open in Split View added, still waiting for its page.
    func refresh(_ tab: BrowserTab?, waiting: Bool = false) {
        back.isEnabled = tab?.canGoBack == true
        forward.isEnabled = tab?.canGoForward == true
        reload.isEnabled = tab.map { !$0.isBlank || $0.pageError != nil } ?? false
        site.stringValue = waiting ? Self.waitingTitle : Self.siteName(tab?.url) ?? ""
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1 / (window?.backingScaleFactor ?? 1)).fill()
    }
}
