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
    /// The link glyph and the site as one button, with room around them.
    let address: PaneAddressButton
    /// The page's top color; nil while the pane has no WebKit page, which shows the window's color.
    private(set) var pageColor: NSColor?
    private weak var observedPage: WKWebView?
    private var colorObservations: [NSKeyValueObservation] = []

    init(pane: ContentViewController) {
        address = PaneAddressButton(link: link, site: site)
        super.init(frame: .zero)
        for (button, action) in [(back, #selector(pane.paneBack)), (forward, #selector(pane.paneForward)),
                                 (reload, #selector(pane.paneReload)), (remove, #selector(pane.removePane)),
                                 (address, #selector(pane.paneSearch))] as [(NSButton, Selector)] {
            button.target = pane
            button.action = action
        }
        for button in [back, forward] {
            button.tab = { [weak pane] in pane?.position == nil ? nil : pane?.shownTab }
            button.willNavigate = { [weak pane] in pane?.focusForNavigation() }
        }
        link.image = Theme.symbol("link", "Address", pointSize: 12, weight: .semibold)
        link.setAccessibilityElement(false)
        site.setAccessibilityElement(false)
        site.font = Self.siteFont
        site.alignment = .center
        site.lineBreakMode = .byTruncatingTail
        site.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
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
        address.isHidden = !waiting && name == nil
        address.setAccessibilityLabel(site.stringValue)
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
        address.ink = ink
        for button in [back, forward, reload, remove] as [NSButton] { button.contentTintColor = ink }
    }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        bounds.fill()
    }
}

/// A click on the site searches or opens another address in its pane. Under the pointer it shows a plate in the
/// header's ink, so it reads on any page color.
@MainActor
final class PaneAddressButton: NSButton {
    var ink: NSColor = .white { didSet { needsDisplay = true } }
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }

    init(link: NSImageView, site: NSTextField) {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        toolTip = "Search or Enter Address"
        setAccessibilityHelp("Search or enter an address in this pane")
        identifier = NSUserInterfaceItemIdentifier("pane.address")
        let content = NSStackView(views: [link, site])
        content.spacing = 5
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 26),
        ])
        trackPointer([.mouseEnteredAndExited, .activeInActiveApp])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // The size comes from the glyph and the site inside; an empty title's own size would fight it.
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    // The glyph and the label would otherwise take the click themselves, and they have no action.
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func draw(_ dirtyRect: NSRect) {
        guard isEnabled, isHighlighted || hovering else { return }
        ink.withAlphaComponent(isHighlighted ? 0.16 : 0.08).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill() }
    override var focusRingMaskBounds: NSRect { bounds }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    // A button that moved to another window under the pointer would keep its plate until the pointer left it.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hovering = false
    }
}
