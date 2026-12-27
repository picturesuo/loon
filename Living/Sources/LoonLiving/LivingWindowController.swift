// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import LoonRuntime
import SwiftUI

/// A window with one page under a row of Back, Forward, the address and Reload.
@MainActor
final class LivingWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSTextFieldDelegate,
                                    NSMenuItemValidation {
    let page: LivingPage
    let addressField = NSTextField()
    private(set) var problem: NSView?
    private let addressInput: () -> AddressInput
    private let lock = NSImageView()
    private var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
    var onClose: () -> Void = {}

    init(page: LivingPage, size: NSSize, addressInput: @escaping () -> AddressInput) {
        self.page = page
        self.addressInput = addressInput
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 420, height: 300)
        window.delegate = self
        let toolbar = NSToolbar(identifier: "Page")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [.address]
        window.toolbar = toolbar
        page.onChange = { [weak self] in self?.refresh() }
        page.onClose = { [weak self] in self?.close() }
        page.ask = { [weak window] alert in
            guard let window else { return .cancel }
            return await alert.beginSheetModal(for: window)
        }
        page.chooseFiles = { [weak window] panel in
            guard let window else { return .cancel }
            return await panel.beginSheetModal(for: window)
        }
        page.dismissQuestions = { [weak window] in
            if let window, let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func windowWillClose(_ notification: Notification) {
        page.close()
        onClose()
    }

    // MARK: Drawing the page

    private func refresh() {
        guard let window, let content = window.contentView else { return }
        if let webView = page.webView, webView.superview !== content {
            webView.frame = content.bounds
            webView.autoresizingMask = [.width, .height]
            content.addSubview(webView, positioned: .below, relativeTo: nil)
        }
        window.title = page.state.committed.map { $0.title.isEmpty ? $0.url.host() ?? "" : $0.title }
            .flatMap { $0.isEmpty ? nil : $0 } ?? AppIdentity.displayName
        showProblem(in: content)
        items[.back]?.isEnabled = page.canGoBack
        items[.forward]?.isEnabled = page.canGoForward
        if let reload = items[.reload] {
            reload.isEnabled = page.isLoading || PageLifecycle.surface(page.state) != .start
            reload.label = page.isLoading ? "Stop" : "Reload"
            reload.toolTip = reload.label
            reload.image = NSImage(systemSymbolName: page.isLoading ? "xmark" : "arrow.clockwise", accessibilityDescription: reload.label)
        }
        // Words being typed stay.
        if addressField.currentEditor() == nil { showAddress() }
    }

    private func showAddress() {
        let address = page.address
        addressField.stringValue = address.text
        let (symbol, words): (String?, String) = switch address.security {
        case .secure: ("lock.fill", "Secure connection")
        case .mixed: ("exclamationmark.triangle.fill", "Parts of this page are not secure")
        case .notSecure: ("exclamationmark.triangle.fill", "Not secure")
        case .local, .loopback: (nil, "")
        }
        lock.isHidden = symbol == nil
        lock.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: words) }
        lock.toolTip = words
    }

    private func showProblem(in content: NSView) {
        problem?.removeFromSuperview()
        problem = nil
        let view: NSView
        switch PageLifecycle.surface(page.state) {
        case .failed:
            guard let failure = page.failure else { return }
            view = NSHostingView(rootView: ProblemView(
                title: "Can’t open this page", symbol: "wifi.exclamationmark", detail: failure.description,
                action: failure.kind == .blocked ? nil : "Try Again", retry: page.reload))
        case .crashed:
            view = NSHostingView(rootView: ProblemView(
                title: "This page stopped working", symbol: "bolt.horizontal.circle", detail: "",
                action: "Reload", retry: page.reload))
        default:
            page.webView?.isHidden = false
            return
        }
        page.webView?.isHidden = true
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view)
        problem = view
    }

    // MARK: The address

    func controlTextDidEndEditing(_ notification: Notification) { showAddress() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            open(addressField.stringValue)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            leaveAddress()
            return true
        default: return false
        }
    }

    func open(_ text: String) {
        guard let destination = addressInput().resolve(text) else { return }
        page.load(destination.url)
        leaveAddress()
    }

    private func leaveAddress() {
        // Abandoned first: ending the edit would put the typed words back.
        addressField.abortEditing()
        showAddress()
        window?.makeFirstResponder(page.webView)
    }

    // MARK: Commands

    @objc func openLocation(_ sender: Any?) { addressField.selectText(nil) }
    @objc func goBack(_ sender: Any?) { page.goBack() }
    @objc func goForward(_ sender: Any?) { page.goForward() }
    @objc func reloadPage(_ sender: Any?) { page.reload() }
    @objc func reloadOrStop(_ sender: Any?) { page.isLoading ? page.stop() : page.reload() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(goBack): page.canGoBack
        case #selector(goForward): page.canGoForward
        case #selector(reloadPage): PageLifecycle.surface(page.state) != .start
        default: true
        }
    }

    // MARK: The row

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.back, .forward, .flexibleSpace, .address, .flexibleSpace, .reload]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        item.autovalidates = false
        func button(_ label: String, _ symbol: String, _ action: Selector) {
            item.label = label
            item.toolTip = label
            item.isBordered = true
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            item.target = self
            item.action = action
        }
        switch id {
        case .back:
            button("Back", "chevron.left", #selector(goBack))
            item.isNavigational = true
        case .forward:
            button("Forward", "chevron.right", #selector(goForward))
            item.isNavigational = true
        case .reload: button("Reload", "arrow.clockwise", #selector(reloadOrStop))
        case .address:
            item.label = "Address"
            item.view = makeAddress()
        default: return nil
        }
        items[id] = item
        return item
    }

    private func makeAddress() -> NSView {
        addressField.placeholderString = "Search or enter an address"
        addressField.setAccessibilityLabel("Address")
        addressField.isBordered = false
        addressField.drawsBackground = false
        addressField.focusRingType = .none
        addressField.font = .systemFont(ofSize: 13)
        addressField.usesSingleLineMode = true
        addressField.lineBreakMode = .byTruncatingTail
        addressField.cell?.isScrollable = true
        addressField.delegate = self
        lock.contentTintColor = .secondaryLabelColor
        lock.symbolConfiguration = .init(pointSize: 10, weight: .medium)
        let row = AddressRow(views: [lock, addressField])
        row.wantsLayer = true
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        row.setHuggingPriority(.defaultLow, for: .horizontal)
        addressField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let width = row.widthAnchor.constraint(equalToConstant: 560)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([width, row.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),
                                     row.heightAnchor.constraint(equalToConstant: 28)])
        return row
    }
}

/// The address on a field's rounded background.
private final class AddressRow: NSStackView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
    }
}

private extension NSToolbarItem.Identifier {
    static let back = Self("back")
    static let forward = Self("forward")
    static let address = Self("address")
    static let reload = Self("reload")
}

private struct ProblemView: View {
    var title: String
    var symbol: String
    var detail: String
    var action: String?
    var retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(detail).textSelection(.enabled)
        } actions: {
            if let action { Button(action, action: retry).controlSize(.large) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }
}
