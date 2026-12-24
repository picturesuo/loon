// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import WebKit

/// Navigation belongs to the live page in this card, not to whichever page was selected last. As in Arc, the header
/// takes the page's own top color, with black or white text and glyphs, whichever reads on it.
@MainActor
final class SplitPaneHeader: NSView {
    static let height: CGFloat = 32
    static let siteFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    let back = HistoryButton(.back, id: "pane.back", size: 26)
    let forward = HistoryButton(.forward, id: "pane.forward", size: 26)
    let reload = BarButton(symbol: "arrow.clockwise", label: "Reload Page", id: "pane.reload", side: 26)
    let remove = BarButton(symbol: "xmark", label: "Remove Pane from Split", id: "pane.remove", side: 26)
    let link = NSImageView()
    let site = NSTextField(labelWithString: "")
    /// The page's top color; nil while the pane has no WebKit page, which shows the window's color.
    private(set) var pageColor: NSColor?
    private weak var observedPage: WKWebView?
    private var colorObservations: [NSKeyValueObservation] = []

    init(pane: ContentViewController) {
        super.init(frame: .zero)
        for (button, action) in [(back, #selector(pane.paneBack)), (forward, #selector(pane.paneForward)),
                                 (reload, #selector(pane.paneReload)), (remove, #selector(pane.removePane))] {
            button.target = pane
            button.action = action
        }
        for button in [back, forward] {
            button.tab = { [weak pane] in pane?.position == nil ? nil : pane?.shownTab }
            button.willNavigate = { [weak pane] in pane?.focusForNavigation() }
        }
        link.image = Theme.symbol("link", "Address", pointSize: 12, weight: .semibold)
        link.setAccessibilityElement(false)
        site.font = Self.siteFont
        site.alignment = .center
        site.lineBreakMode = .byTruncatingTail
        site.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let address = NSStackView(views: [link, site])
        address.spacing = 5
        address.setHuggingPriority(.defaultHigh, for: .horizontal)
        let nav = NSStackView(views: [back, forward, reload])
        nav.spacing = 1
        for child in [nav, address, remove] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        NSLayoutConstraint.activate([
            nav.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5), nav.centerYAnchor.constraint(equalTo: centerYAnchor),
            remove.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5), remove.centerYAnchor.constraint(equalTo: centerYAnchor),
            address.centerYAnchor.constraint(equalTo: centerYAnchor),
            address.centerXAnchor.constraint(equalTo: centerXAnchor).withPriority(.defaultHigh),
            address.leadingAnchor.constraint(greaterThanOrEqualTo: nav.trailingAnchor, constant: 5),
            address.trailingAnchor.constraint(lessThanOrEqualTo: remove.leadingAnchor, constant: -5),
        ])
        updateInk()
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
        let name = Self.siteName(tab?.url)
        site.stringValue = waiting ? Self.waitingTitle : name ?? ""
        link.isHidden = waiting || name == nil
        observe(waiting ? nil : tab?.webView)
    }

    /// Follows the page's theme color, else the color under the page, as the page loads and changes them.
    private func observe(_ page: WKWebView?) {
        if page !== observedPage {
            observedPage = page
            colorObservations = page.map { page in
                [page.observe(\.themeColor) { [weak self] _, _ in MainActor.assumeIsolated { self?.updatePageColor() } },
                 page.observe(\.underPageBackgroundColor) { [weak self] _, _ in MainActor.assumeIsolated { self?.updatePageColor() } }]
            } ?? []
        }
        updatePageColor()
    }

    private func updatePageColor() {
        var color: NSColor?
        if let page = observedPage {
            // Until a page first paints, WebKit answers with a blank page's color in whichever appearance is current,
            // which outside drawing need not be the window's: asked in the page's own, it matches the blank page below.
            page.effectiveAppearance.performAsCurrentDrawingAppearance { color = page.themeColor ?? page.underPageBackgroundColor }
        }
        guard color != pageColor else { return }
        pageColor = color
        updateInk()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePageColor()
        updateInk()
    }

    /// The header's fill: the page's color, or the window's while there is no page.
    var fill: NSColor {
        if let pageColor { return pageColor }
        var color = NSColor.windowBackgroundColor
        // The window's color is dynamic: resolved in this view's appearance, it can be measured for contrast.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = NSColor.windowBackgroundColor.usingColorSpace(.sRGB) ?? color
        }
        return color
    }

    /// Black or white, whichever has more contrast with `fill` (WCAG relative luminance).
    static func ink(on fill: NSColor) -> NSColor {
        guard let rgb = fill.usingColorSpace(.sRGB) else { return .labelColor }
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
        // Contrast with black is (L + 0.05) / 0.05 and with white 1.05 / (L + 0.05); they are equal at L ≈ 0.179.
        return luminance > 0.179 ? .black : .white
    }

    private(set) var ink: NSColor = .white

    private func updateInk() {
        ink = Self.ink(on: fill)
        site.textColor = ink
        link.contentTintColor = ink
        for button in [back, forward, reload, remove] as [NSButton] { button.contentTintColor = ink }
    }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        bounds.fill()
    }
}
