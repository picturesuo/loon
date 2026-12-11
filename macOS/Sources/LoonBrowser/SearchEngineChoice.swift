// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// Settings › General › Search engine › Custom…: asks for the address a profile's searches go to, as a sheet on
/// Settings. Use Address stays off until the field holds an address `SearchEngine.custom(_:)` accepts, and the line
/// under the field says why it does not, or where searches will go.
@MainActor
final class CustomSearchEnginePrompt: NSObject, NSTextFieldDelegate {
    let alert = NSAlert()
    let field = NSTextField()
    let reason = NSTextField(wrappingLabelWithString: "")
    /// The engine the field names now; nil while it names none.
    private(set) var engine: SearchEngine?
    private let choose: (SearchEngine) -> Void

    static let placeholder = "https://search.example/?q=%s"

    /// `current` fills the field when it is a custom address, so it can be edited rather than typed again.
    init(profileName: String, current: SearchEngine, choose: @escaping (SearchEngine) -> Void) {
        self.choose = choose
        super.init()
        alert.messageText = "Custom Search Engine"
        alert.informativeText = "Searches typed in the \(profileName) profile’s windows go to this address. Put %s where the search words go."
        field.placeholderString = Self.placeholder
        field.stringValue = current.isCustom ? current.template : ""
        field.setAccessibilityLabel("Search address")
        field.delegate = self
        field.lineBreakMode = .byTruncatingHead
        field.usesSingleLineMode = true
        reason.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        reason.textColor = .secondaryLabelColor
        reason.preferredMaxLayoutWidth = Self.width
        let stack = NSStackView(views: [field, reason])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        for view in [field, reason] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        }
        // Two lines of the reason, so the sheet keeps its size whichever one shows.
        let reasonHeight = ceil((reason.font?.boundingRectForFont.height ?? 14) * 2) + 2
        reason.heightAnchor.constraint(equalToConstant: reasonHeight).isActive = true
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
        alert.accessoryView = stack
        alert.addButton(withTitle: "Use Address")
        alert.addButton(withTitle: "Cancel")
        update()
        alert.layout()
        alert.window.initialFirstResponder = field
    }

    private static let width: CGFloat = 320

    var useButton: NSButton { alert.buttons[0] }

    func controlTextDidChange(_ notification: Notification) { update() }

    /// Reads the field again: the engine it names, the line under it, and whether Use Address is on.
    func update() {
        do throws(SearchEngine.CustomAddressProblem) {
            let named = try SearchEngine.custom(field.stringValue)
            engine = named
            reason.stringValue = "Searches will go to \(named.name)."
        } catch {
            engine = nil
            reason.stringValue = error.description
        }
        useButton.isEnabled = engine != nil
    }

    /// Use Address: the field's engine becomes the profile's. Does nothing while the field names none.
    func confirm() {
        guard let engine else { return }
        choose(engine)
    }
}
