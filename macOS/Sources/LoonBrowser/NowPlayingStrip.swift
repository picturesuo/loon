// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// At the sidebar's foot, above the space bar: a page of the window's profile that makes sound, or that Loon paused,
/// while no window shows it. It gives the page's icon and name, Play or Pause, and Show, which brings the page up in
/// this window. With several such pages it shows the one that started most recently and how many more there are.
@MainActor
final class NowPlayingStrip: NSView {
    weak var sidebar: SidebarViewController?
    let icon = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let countLabel = NSTextField(labelWithString: "")
    let playPauseButton = NSButton()
    let showButton = NSButton()
    var chrome: SidebarChrome? { didSet { needsDisplay = true } }
    /// The page the strip shows, nil while it is hidden.
    private(set) var nodeID: NodeID?
    /// How many other pages play out of view.
    private(set) var othersCount = 0

    static let height: CGFloat = 34

    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("sidebar.nowPlaying")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        wantsLayer = true
        icon.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        for (button, id) in [(playPauseButton, "nowPlaying.playPause"), (showButton, "nowPlaying.show")] {
            button.isBordered = false
            button.bezelStyle = .accessoryBarAction
            button.identifier = NSUserInterfaceItemIdentifier(id)
            button.target = self
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        playPauseButton.action = #selector(playPause)
        showButton.action = #selector(showPage)
        showButton.image = Theme.symbol("arrow.up.forward.square", "Show", pointSize: 12, weight: .medium)
        showButton.toolTip = "Show"
        showButton.setAccessibilityLabel("Show")
        for view in [icon, titleLabel, countLabel, playPauseButton, showButton] { addSubview(view) }
        NSLayoutConstraint.activate([
            // The icon and title sit in the rows' columns, so the strip reads as one more row.
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Theme.rowIconX - Theme.sidebarInset),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: Theme.siteIconSize),
            icon.heightAnchor.constraint(equalToConstant: Theme.siteIconSize),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: Theme.rowIconGap),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            countLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 4),
            countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            playPauseButton.leadingAnchor.constraint(equalTo: countLabel.trailingAnchor, constant: 4),
            playPauseButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            showButton.leadingAnchor.constraint(equalTo: playPauseButton.trailingAnchor, constant: 0),
            showButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
            showButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = Theme.sidebarCorner
        layer?.backgroundColor = Theme.controlFill.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The pages of `profile` the strip may show, the one that started most recently first: each makes sound, or holds
    /// media Loon paused, and no window shows it.
    static func candidates(in application: BrowserApplication, profile: ProfileID) -> [BrowserTab] {
        let onScreen = application.nodesOnScreen
        return application.liveTabs.values
            .filter { tab in
                tab.hasPageView && !tab.isClosed && !onScreen.contains(tab.nodeID)
                    && application.state.profileID(ofNode: tab.nodeID) == profile && (tab.playsSound || tab.canResumeMedia)
            }
            .sorted { ($0.soundStarted ?? .distantPast) > ($1.soundStarted ?? .distantPast) }
    }

    /// Shows the page that started most recently, or hides the strip; returns whether it shows.
    @discardableResult
    func reload(in browser: BrowserWindowController) -> Bool {
        let pages = Self.candidates(in: browser.application, profile: browser.profileID)
        guard let tab = pages.first, let node = browser.state.nodes[tab.nodeID] else {
            nodeID = nil
            othersCount = 0
            return false
        }
        nodeID = tab.nodeID
        othersCount = pages.count - 1
        let title = NodeCellView.title(of: node, tab: tab).text
        titleLabel.stringValue = title
        titleLabel.textColor = .labelColor
        let url = node.kind == .webApp ? node.homeURL ?? node.url : tab.iconURL ?? node.url
        var artwork = browser.context.favoriteIcons.artwork(for: url)
        if let own = artwork, let chrome { artwork = SiteIconPlate.image(own, on: chrome.background) }
        icon.image = artwork ?? Theme.monogram(for: url?.host(), size: Theme.siteIconSize)
        countLabel.isHidden = othersCount == 0
        countLabel.stringValue = "+\(othersCount)"
        countLabel.textColor = chrome?.secondary ?? .secondaryLabelColor
        countLabel.toolTip = othersCount == 1 ? "1 more page is playing" : "\(othersCount) more pages are playing"
        // A page that makes sound pauses; one whose sound Loon paused plays again.
        let playing = tab.playsSound
        let action = playing ? "Pause" : "Play"
        playPauseButton.image = Theme.symbol(playing ? "pause.fill" : "play.fill", action, pointSize: 12, weight: .medium)
        playPauseButton.toolTip = action
        playPauseButton.setAccessibilityLabel(action)
        for button in [playPauseButton, showButton] { button.contentTintColor = chrome?.secondary ?? .secondaryLabelColor }
        var spoken = "Playing elsewhere: \(title)"
        if othersCount > 0 { spoken += ", and \(countLabel.toolTip!.lowercased())" }
        setAccessibilityLabel(spoken)
        toolTip = title
        return true
    }

    @objc func playPause() {
        guard let browser = sidebar?.browser, let id = nodeID, let tab = browser.application.liveTabs[id] else { return }
        if tab.playsSound { tab.pauseMedia() } else { tab.resumeMedia() }
    }

    @objc func showPage() {
        guard let browser = sidebar?.browser, let id = nodeID else { return }
        browser.showFound(node: id)
    }
}
