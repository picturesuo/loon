// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The page prompt and the New Web App sheet as laid out in a hidden window: nothing they say is squashed or
/// cut off, and their actions sit at the trailing edge in their usual order, with their keys unchanged.
@MainActor
final class DialogLayoutTests: ShellTestCase {
    private func prompts(for tab: BrowserTab) -> [(String, PagePrompt)] {
        let origin = SiteOrigin(url: tab.url)
        func make(_ kind: PagePrompt.Kind, _ message: String) -> PagePrompt {
            PagePrompt(kind: kind, origin: origin, embeddingOrigin: nil, message: message) { _ in }
        }
        return [
            ("permission", make(.permission(.camera), "")),
            ("alert", make(.alert, "Your changes were saved.")),
            ("confirm", make(.confirm, "Delete the draft “Weekly plan”? This can’t be undone.")),
            ("prompt", make(.textInput(defaultText: "Notes"), "Name the new list")),
            ("external app", make(.externalApp(scheme: "zoommtg"), "")),
            ("no passkey, with a USB key", make(.passkeyNotice(.none(takesKeys: true)), "")),
            ("Touch ID offer", make(.passkeyOffer, "")),
        ]
    }

    func testEveryPromptShowsItsTextWithTheActionsAtTheTrailingEdge() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/page/one").absoluteString)
        try await waitForLoad(tab, title: "Page one")
        let content = window.content
        let bar = content.promptBar

        // The narrowest window, a wide one, and the narrow left side of a three-page split, where the page is
        // under 424 pt and the sheet narrower than 400 pt. `window.content` is the split's left pane.
        let narrowest = BrowserWindowController.minimumWindowSize.width
        for (windowWidth, inSplit) in [(narrowest, false), (1440, false), (1440, true)] {
            window.window?.setContentSize(NSSize(width: windowWidth, height: 720))
            if inSplit {
                let others = [try await openTabAlone("/page/two", title: "Page two"),
                              try await openTabAlone("/page/three", title: "Page three")]
                try browser.tryPerform([.setSplitView(window.spaceID, SplitView(members: ([tab] + others).map(\.nodeID),
                                                                                widths: [0.24, 0.52, 0.24]))])
                window.select(others[0])
                window.select(tab)
                content.view.window?.contentView?.layoutSubtreeIfNeeded()
                XCTAssertEqual(window.pageArea.panes.count, 3)
                XCTAssertTrue(window.pageArea.panes.first === content, "the prompt's page is the split's left side")
                XCTAssertLessThan(content.webContainer.frame.width, PromptBar.width + 24, "the side is narrower than the sheet's room")
            }
            for withFind in [false, true] {
                if withFind {
                    window.findInPage(nil)
                    XCTAssertTrue(content.isFindOpen)
                } else if content.isFindOpen {
                    content.dismissFind()
                }
                for (name, prompt) in prompts(for: tab) {
                    let context = "\(name)\(withFind ? ", find bar open" : ""), \(Int(windowWidth)) pt window\(inSplit ? ", split side" : "")"
                    tab.enqueue(prompt)
                    content.refresh(tab)
                    content.view.layoutSubtreeIfNeeded()
                    XCTAssertFalse(bar.isHidden, context)

                    // A 400 pt sheet, narrower only where the page leaves less room.
                    XCTAssertEqual(bar.frame.width, min(PromptBar.width, content.webContainer.frame.width - 24), accuracy: 0.5, context)
                    // The header names the site beside its 20 pt icon.
                    XCTAssertEqual(bar.siteLabel.stringValue, prompt.origin?.displayName, context)
                    XCTAssertEqual(bar.iconView.frame.size, NSSize(width: PromptBar.iconSize, height: PromptBar.iconSize), context)
                    XCTAssertNotNil(bar.iconView.image, context)
                    if inSplit {
                        XCTAssertLessThan(bar.frame.width, PromptBar.width, "\(context): narrower than 400 pt where the page is")
                    } else {
                        // In the 400 pt sheet a short site name and the request each read on one line, prompt after
                        // prompt in the same bar.
                        for label in [bar.siteLabel, bar.messageLabel] where label.stringValue.count < 40 {
                            let line = NSTextField(labelWithString: label.stringValue)
                            line.font = label.font
                            XCTAssertLessThan(label.frame.height, line.fittingSize.height * 1.5, "\(context): “\(label.stringValue)” is one line")
                        }
                    }

                    // What it says reads in full: the site, the request, the message, the field to answer in.
                    var texts: [NSView] = [bar.siteLabel, bar.messageLabel]
                    if !prompt.message.isEmpty { texts.append(bar.bodyLabel) }
                    for label in texts {
                        XCTAssertFalse(label.isHidden, context)
                        XCTAssertGreaterThanOrEqual(label.frame.height, label.fittingSize.height - 0.5,
                                                    "\(context): “\((label as? NSTextField)?.stringValue ?? "")” has its full height")
                        XCTAssertGreaterThan(label.frame.width, 0, context)
                    }
                    if case .textInput = prompt.kind {
                        XCTAssertFalse(bar.inputField.isHidden, context)
                        XCTAssertGreaterThanOrEqual(bar.inputField.frame.height, 20, "\(context): the answer field is tall enough to type in")
                        XCTAssertEqual(bar.inputField.stringValue, "Notes", context)
                    }
                    let buttons = [bar.secondaryButton, bar.primaryButton].filter { !$0.isHidden }
                    for button in buttons + texts {
                        XCTAssertTrue(bar.bounds.contains(button.convert(button.bounds, to: bar)), "\(context): inside the bar")
                    }
                    for button in buttons {
                        XCTAssertGreaterThanOrEqual(button.frame.height, 20, "\(context): \(button.title) is tall enough to click")
                    }

                    // The answers end at the trailing edge, the other answer first and the primary one last.
                    let edges = buttons.map { $0.drawnFrame(in: bar) }
                    let trailing = try XCTUnwrap(edges.map(\.maxX).max())
                    XCTAssertEqual(trailing, bar.bounds.maxX - 16, accuracy: 1, "\(context): actions at the trailing edge")
                    if buttons.count == 2 { XCTAssertLessThan(edges[0].maxX, edges[1].minX, "\(context): \(bar.secondaryButton.title) comes first") }

                    // Keys are unchanged: Return refuses a permission, leaves the Touch ID offer alone and accepts the others.
                    if case .permission = prompt.kind {
                        XCTAssertEqual(bar.secondaryButton.keyEquivalent, "\r", "\(context): Return refuses")
                        XCTAssertEqual(bar.primaryButton.keyEquivalent, "", context)
                    } else if case .passkeyOffer = prompt.kind {
                        XCTAssertEqual([bar.secondaryButton.keyEquivalent, bar.primaryButton.keyEquivalent], ["\u{1b}", ""],
                                       "\(context): Return presses neither")
                    } else {
                        XCTAssertEqual(bar.primaryButton.keyEquivalent, "\r", context)
                    }

                    if withFind {
                        XCTAssertFalse(content.findBar.frame.intersects(bar.frame), "\(context): the find bar is not over the prompt")
                        XCTAssertLessThanOrEqual(content.findBar.frame.maxY, bar.frame.minY - 7.5, "\(context): the find bar sits below the prompt")
                    }
                    if withFind {
                        content.view.displayIfNeeded()
                        XCTAssertNotNil(bar.layer?.backgroundColor, context)
                        // The find bar is drawn as the same sheet as the prompt above it.
                        XCTAssertEqual(content.findBar.layer?.cornerRadius, bar.layer?.cornerRadius, context)
                        XCTAssertEqual(content.findBar.layer?.backgroundColor, bar.layer?.backgroundColor, context)
                    }
                    if name == "confirm" { try await saveScreenshot("dialog-prompt-confirm\(withFind ? "-find" : "")-\(Int(windowWidth))\(inSplit ? "-split" : "")") }
                    tab.answer(prompt, with: prompt.safeDefault)
                    XCTAssertTrue(bar.isHidden, context)
                }
            }
        }
        // Without a prompt the find bar goes back to the top of the page.
        content.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(content.findBar.frame.maxY, content.webContainer.frame.maxY - 10, accuracy: 0.5)
    }

    func testNewWebAppSheetShowsItsTitleWithTheActionsAtTheTrailingEdge() throws {
        window.newWebApp(nil)
        let sheet = try XCTUnwrap(window.webAppSheet)
        let root = sheet.view
        root.layoutSubtreeIfNeeded()
        XCTAssertEqual(root.frame.width, 420, "as wide as before")

        let stack = try XCTUnwrap(root.subviews.first as? NSStackView)
        for view in stack.arrangedSubviews where !view.isHidden {
            let frame = view.convert(view.bounds, to: root)
            XCTAssertTrue(root.bounds.contains(frame), "\(view) lies inside the sheet")
        }
        let title = try XCTUnwrap(stack.arrangedSubviews.first as? NSTextField)
        XCTAssertEqual(title.stringValue, "New Web App")
        XCTAssertEqual(root.bounds.maxY - title.convert(title.bounds, to: root).maxY, 18, accuracy: 0.5,
                       "the title keeps its top inset")

        let add = try XCTUnwrap(root.firstSubview(identifier: "webapp.add") as? NSButton)
        let cancel = try XCTUnwrap(root.firstSubview(withTitle: "Cancel"))
        let addFrame = add.drawnFrame(in: root), cancelFrame = cancel.drawnFrame(in: root)
        XCTAssertEqual(addFrame.maxX, root.bounds.maxX - 20, accuracy: 1, "Add Web App ends at the trailing edge")
        XCTAssertLessThan(cancelFrame.maxX, addFrame.minX, "Cancel comes first")
        XCTAssertEqual(add.keyEquivalent, "\r")
        XCTAssertEqual(cancel.keyEquivalent, "\u{1b}")
        try saveViewScreenshot("dialog-new-web-app", view: root)
        window.webAppSheet = nil
    }
}

private extension NSView {
    /// Where the control draws its edges: a push button's own frame reaches a few points past them for its shadow.
    func drawnFrame(in view: NSView) -> NSRect {
        superview!.convert(alignmentRect(forFrame: frame), to: view)
    }

    func firstSubview(identifier: String) -> NSView? {
        for view in subviews {
            if view.identifier?.rawValue == identifier { return view }
            if let found = view.firstSubview(identifier: identifier) { return found }
        }
        return nil
    }

    func firstSubview(withTitle title: String) -> NSButton? {
        for view in subviews {
            if let button = view as? NSButton, button.title == title { return button }
            if let found = view.firstSubview(withTitle: title) { return found }
        }
        return nil
    }
}
