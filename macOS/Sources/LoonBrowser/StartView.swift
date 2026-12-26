// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore

/// The page area when there is no page: a new tab, an empty space, nothing selected, or a
/// kept tab whose page was closed. It shows Loon's mark and no instructions; a closed kept tab shows its
/// title and Open Again. VoiceOver reads what the page area is.
@MainActor
final class StartView: NSView {
    let titleLabel = NSTextField(labelWithString: "New Tab")
    let hintLabel = NSTextField(wrappingLabelWithString: "")
    let actionButton = NSButton(title: "Open", target: nil, action: nil)
    /// The icon the app shows now: the one `AppIconController` chose, or the bundle's until then.
    let mark: NSImageView

    init(appIcon: AppIconController = .shared) {
        // `NSApp.applicationIconImage` is the Dock tile's, with its rim and shadow, once an icon is shown.
        mark = NSImageView(image: appIcon.image ?? NSApp.applicationIconImage)
        super.init(frame: .zero)
        // A host without its own icon, such as the test runner, would show a generic one, so the mark is
        // left out.
        mark.isHidden = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") == nil
        NotificationCenter.default.addObserver(self, selector: #selector(appIconChanged(_:)),
                                               name: AppIconController.didChangeNotification, object: nil)
        mark.imageScaling = .scaleProportionallyUpOrDown
        mark.widthAnchor.constraint(equalToConstant: 64).isActive = true
        mark.heightAnchor.constraint(equalToConstant: 64).isActive = true
        let title = titleLabel
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        let hint = hintLabel
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = .secondaryLabelColor
        hint.alignment = .center
        hint.preferredMaxLayoutWidth = 420
        actionButton.bezelStyle = .push
        actionButton.controlSize = .large
        actionButton.identifier = NSUserInterfaceItemIdentifier("start.action")
        actionButton.isHidden = true
        identifier = NSUserInterfaceItemIdentifier("start")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        configure(nil)
        let stack = NSStackView(views: [mark, title, hint, actionButton])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -30),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// AppKit redraws the one image it keeps for the Dock tile in place, which a view showing it would not
    /// notice, so the mark takes the new image from the icon's owner.
    @objc private func appIconChanged(_ notification: Notification) {
        mark.image = (notification.object as? AppIconController)?.image ?? NSApp.applicationIconImage
    }

    /// nil shows the new-tab state.
    func configure(_ placeholder: ContentViewController.Placeholder?) {
        actionButton.isHidden = true
        hintLabel.stringValue = ""
        hintLabel.isHidden = true
        titleLabel.isHidden = true
        switch placeholder {
        case nil:
            titleLabel.stringValue = "New Tab"
        case .nothingSelected:
            titleLabel.stringValue = "No tab selected"
        case .emptySpace(let name):
            titleLabel.stringValue = "\(name) is empty"
        case .unloaded(let title, let noun):
            titleLabel.stringValue = title
            titleLabel.isHidden = false
            actionButton.title = "Open Again"
            actionButton.isHidden = false
            setAccessibilityLabel("\(title), closed \(noun)")
            return
        }
        setAccessibilityLabel(titleLabel.stringValue)
    }

    /// Shows a title and a sentence that has to be said (why there is no page).
    func show(title: String, hint: String) {
        titleLabel.stringValue = title
        titleLabel.isHidden = false
        hintLabel.stringValue = hint
        hintLabel.isHidden = false
        setAccessibilityLabel("\(title). \(hint)")
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = NSColor.textBackgroundColor.cgColor }
}
