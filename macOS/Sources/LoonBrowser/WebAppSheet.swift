// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// Adds a web app from a URL: its name, whether it opens in its own window, and whether it is
/// a favorite (shared by the profile's spaces) or kept in this profile.
@MainActor
final class WebAppSheetController: NSViewController, NSTextFieldDelegate {
    weak var browser: BrowserWindowController?
    let urlField = NSTextField()
    let nameField = NSTextField()
    let windowCheckbox = NSButton(checkboxWithTitle: "Open in its own window", target: nil, action: nil)
    let favoriteCheckbox = NSButton(checkboxWithTitle: "Add to Favorites in every space", target: nil, action: nil)
    let addButton = NSButton(title: "Add Web App", target: nil, action: nil)
    let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    let errorLabel = NSTextField(labelWithString: "")
    var onFinish: (() -> Void)?

    init(browser: BrowserWindowController, url: URL?, title: String) {
        self.browser = browser
        super.init(nibName: nil, bundle: nil)
        _ = view
        urlField.stringValue = url?.absoluteString ?? ""
        nameField.stringValue = title
        validate()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 230))
        let title = NSTextField(labelWithString: "New Web App")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let detail = NSTextField(wrappingLabelWithString: "A web app is a site you keep in Loon. It uses this profile’s sign-ins. It is not installed on your Mac.")
        detail.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize: 11)
        detail.preferredMaxLayoutWidth = 380
        urlField.placeholderString = "https://example.com"
        urlField.identifier = NSUserInterfaceItemIdentifier("webapp.url")
        urlField.delegate = self
        nameField.placeholderString = "Name"
        nameField.identifier = NSUserInterfaceItemIdentifier("webapp.name")
        nameField.delegate = self
        windowCheckbox.state = .on
        windowCheckbox.identifier = NSUserInterfaceItemIdentifier("webapp.window")
        favoriteCheckbox.identifier = NSUserInterfaceItemIdentifier("webapp.favorite")
        errorLabel.textColor = .systemRed
        errorLabel.font = .systemFont(ofSize: 11)
        addButton.keyEquivalent = "\r"
        addButton.target = self
        addButton.action = #selector(add)
        addButton.identifier = NSUserInterfaceItemIdentifier("webapp.add")
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        // The actions sit at the trailing edge, the default one rightmost, as in macOS sheets.
        let buttons = NSStackView()
        buttons.setViews([cancelButton, addButton], in: .trailing)
        let stack = NSStackView(views: [title, detail, urlField, nameField, windowCheckbox, favoriteCheckbox, errorLabel, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -16),
            urlField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            nameField.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
        ])
        // The sheet is as tall as its content, so the title is never cut off at the top.
        root.setFrameSize(NSSize(width: root.frame.width, height: ceil(stack.fittingSize.height) + 18 + 16))
        view = root
    }

    /// The typed address as a web URL, adding https:// when no scheme was typed.
    var url: URL? {
        var text = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), AddressInput.isWebAddress(url) else { return nil }
        return url
    }

    @discardableResult
    func validate() -> Bool {
        let ok = url != nil
        addButton.isEnabled = ok
        errorLabel.stringValue = ok || urlField.stringValue.isEmpty ? "" : "Enter an http or https address with a host."
        return ok
    }

    func controlTextDidChange(_ notification: Notification) { validate() }

    @objc func add() {
        guard validate(), let url, let browser else { return }
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let location = favoriteCheckbox.state == .on ? Location(.favorites(browser.profileID)) : Location(.kept(browser.profileID))
        browser.addWebApp(url: url, title: name.isEmpty ? (url.host() ?? url.absoluteString) : name,
                          displayMode: windowCheckbox.state == .on ? .window : .tab, at: location)
        finish()
    }

    @objc func cancel() { finish() }

    private func finish() {
        if let window = view.window, let parent = window.sheetParent { parent.endSheet(window) }
        onFinish?()
    }
}

extension BrowserWindowController {
    @discardableResult
    func addWebApp(url: URL, title: String, displayMode: WebAppDisplayMode, at location: Location) -> NodeID? {
        let id = NodeID()
        guard application.perform([.addWebApp(id: id, url: url, title: title, displayMode: displayMode, at: location)],
                                  in: self) != nil else { return nil }
        return id
    }

    /// Opens the New Web App sheet, filled from the selected page.
    @objc func newWebApp(_ sender: Any?) {
        let page = selectedTab
        let controller = WebAppSheetController(browser: self, url: page?.url.flatMap { AddressInput.isWebAddress($0) ? $0 : nil },
                                               title: page?.title ?? "")
        webAppSheet = controller
        controller.onFinish = { [weak self] in self?.webAppSheet = nil }
        guard !application.isHidden, let window, window.isVisible else { return }
        let sheet = NSWindow(contentViewController: controller)
        sheet.styleMask = [.titled]
        window.beginSheet(sheet)
    }

    /// Makes a tab's current page a web app that opens in its own window, kept in this profile.
    @objc func addAsWebAppAction(_ sender: Any?) {
        guard let id = targetNode(sender), let node = state.nodes[id],
              let url = application.liveTabs[id]?.url ?? node.url, AddressInput.isWebAddress(url) else { return }
        let title = application.liveTabs[id]?.title ?? node.title
        if let app = addWebApp(url: url, title: title.isEmpty ? (url.host() ?? "Web App") : title, displayMode: .window,
                               at: Location(.kept(profileID))) {
            sidebar.showNotice("Added “\(state.nodes[app]?.displayTitle ?? "web app")” to Kept. It opens in its own window.",
                               style: .info)
        }
    }

    /// Switches a web app between its own window and a browser tab, moving its live page.
    @objc func toggleDisplayModeAction(_ sender: Any?) {
        guard let id = targetNode(sender), let node = state.nodes[id], node.kind == .webApp else { return }
        if node.displayMode == .window {
            if let appWindow = application.appWindows[id] {
                appWindow.openInBrowser()
            } else {
                application.perform([.setDisplayMode(id, .tab)], in: self)
                select(node: id)
            }
        } else {
            application.perform([.setDisplayMode(id, .window)], in: self)
            application.openAppWindow(id)
        }
    }
}
