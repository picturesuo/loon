// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import XCTest
@testable import LoonBrowser

/// The address field at rest shows the site; clicking it or ⌘L shows the full address selected, Escape
/// shows the site again, and the hover button and Edit › Copy Link (⇧⌘C) copy the full address.
@MainActor
final class AddressSiteTests: ShortcutTestCase {
    var field: AddressField { window.sidebar.addressField }
    let shiftCommand: CGEventFlags = [.maskCommand, .maskShift]

    /// A pasteboard of the test's own, so the person's clipboard is never read or changed.
    func ownPasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        field.pasteboard = pasteboard
        return pasteboard
    }

    func pointer(_ entered: Bool) {
        let event = NSEvent.enterExitEvent(with: entered ? .mouseEntered : .mouseExited, location: .zero, modifierFlags: [],
                                           timestamp: 0, windowNumber: window.window?.windowNumber ?? 0, context: nil,
                                           eventNumber: 0, trackingNumber: 0, userData: nil)!
        if entered { field.mouseEntered(with: event) } else { field.mouseExited(with: event) }
    }

    func clickField() throws {
        let center = field.textField.convert(NSPoint(x: field.textField.bounds.midX, y: field.textField.bounds.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: center, modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.window?.windowNumber ?? 0, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1))
        // The pointer lands on the site label, which passes it to the text field beneath.
        let hit = try XCTUnwrap(field.hitTest(try XCTUnwrap(field.superview).convert(center, from: nil)))
        XCTAssertTrue(hit === field.textField, "a click on the site reaches the text field, not \(hit)")
        hit.mouseDown(with: event)
    }

    func assertShowsSite(_ site: String, link: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(field.isEditing, file: file, line: line)
        XCTAssertFalse(field.siteLabel.isHidden, "the site shows", file: file, line: line)
        XCTAssertEqual(field.siteLabel.stringValue, site, file: file, line: line)
        XCTAssertEqual(field.textField.alphaValue, 0, "the full address beneath is not drawn", file: file, line: line)
        XCTAssertEqual(field.textField.toolTip, link, "the tooltip is the full address", file: file, line: line)
    }

    func assertEditsWholeAddress(_ text: String, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertTrue(field.isEditing, file: file, line: line)
        let editor = try XCTUnwrap(field.textField.currentEditor(), file: file, line: line)
        XCTAssertEqual(editor.string, text, "the full address is what is edited", file: file, line: line)
        XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: (text as NSString).length), "all of it selected",
                       file: file, line: line)
        XCTAssertTrue(field.siteLabel.isHidden, file: file, line: line)
        XCTAssertEqual(field.textField.alphaValue, 1, file: file, line: line)
    }

    func testALoopbackPageShowsItsHostAndPortAndEditsTheFullAddress() async throws {
        installMenu(for: window)
        _ = try await openTab("/page/one", title: "Page one")
        let address = server.url("/page/one").absoluteString
        assertShowsSite("127.0.0.1:\(server.port)", link: address)
        XCTAssertEqual(field.securityIcon.accessibilityLabel(), "Local address on this Mac", "today's info glyph")
        XCTAssertEqual(field.siteLabel.font, .systemFont(ofSize: 13), "13 pt regular, as in Arc")

        try clickField()
        try assertEditsWholeAddress(address)
        try XCTUnwrap(field.textField.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        assertShowsSite("127.0.0.1:\(server.port)", link: address)

        try await expectPress(lKey, performs: ["Open Location…"], "⌘L")
        try assertEditsWholeAddress(address)
        try XCTUnwrap(field.textField.currentEditor() as? NSTextView).doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        assertShowsSite("127.0.0.1:\(server.port)", link: address)
    }

    func testAnHTTPSPageShowsTheLockAndTheHostWithoutWWW() throws {
        let url = try XCTUnwrap(URL(string: "https://www.docs.example/field-notes/coastal-birds?tide=low"))
        field.abandonEditing()
        field.show(AddressDisplay.make(url: url, hasOnlySecureContent: true))
        assertShowsSite("docs.example", link: url.absoluteString)
        XCTAssertEqual(field.securityIcon.accessibilityLabel(), "Secure connection")
        field.focus()
        try assertEditsWholeAddress("www.docs.example/field-notes/coastal-birds?tide=low")
    }

    func testABlankPageShowsThePlaceholderAndNothingToCopy() async throws {
        try openBlankTab()
        field.abandonEditing()
        XCTAssertTrue(field.siteLabel.isHidden)
        XCTAssertEqual(field.textField.alphaValue, 1, "the placeholder shows")
        pointer(true)
        XCTAssertTrue(field.copyButton.isHidden, "a blank page has no link to copy")
        let pasteboard = ownPasteboard()
        XCTAssertFalse(field.copyLink())
        XCTAssertNil(pasteboard.string(forType: .string))
    }

    func testTheHoverButtonAndShiftCommandCCopyTheFullAddress() async throws {
        installMenu(for: window)
        let tab = try await openTab("/page/copy", title: "Page copy")
        let address = server.url("/page/copy").absoluteString

        XCTAssertTrue(field.copyButton.isHidden, "no button until the pointer is over the field")
        XCTAssertTrue(field.siteControlsButton.isHidden)
        pointer(true)
        XCTAssertFalse(field.copyButton.isHidden)
        XCTAssertFalse(field.siteControlsButton.isHidden, "the site controls show beside Copy Link, as in Arc")
        field.layoutSubtreeIfNeeded()
        XCTAssertEqual(field.siteControlsButton.frame.midX - field.copyButton.frame.midX, 28, accuracy: 0.5, "28 pt apart")
        XCTAssertEqual(field.bounds.maxX - field.siteControlsButton.frame.midX, 18, accuracy: 0.5,
                       "the site controls' 16 pt glyph ends 10 pt from the field's end")
        var pasteboard = ownPasteboard()
        field.copyButton.performClick(nil)
        XCTAssertEqual(pasteboard.string(forType: .string), address)
        XCTAssertEqual(pasteboard.string(forType: .URL), address)
        pointer(false)
        XCTAssertTrue(field.copyButton.isHidden)

        pointer(true)
        field.focus()
        XCTAssertTrue(field.copyButton.isHidden, "no button while editing")
        field.abandonEditing()
        pointer(false)

        let edit = try XCTUnwrap(NSApp.mainMenu?.item(withTitle: "Edit")?.submenu?.item(withTitle: "Copy Link"))
        XCTAssertEqual(edit.keyEquivalent, "c")
        XCTAssertEqual(edit.keyEquivalentModifierMask, [.command, .shift])
        pasteboard = ownPasteboard()
        try XCTUnwrap(tab.webView).window?.makeFirstResponder(tab.webView)
        try await expectPress(cKey, shiftCommand, performs: ["Copy Link"], "⇧⌘C with the page focused")
        XCTAssertEqual(pasteboard.string(forType: .string), address)
    }

    func testCopyLinkLeavesOutUserInfo() throws {
        let url = try XCTUnwrap(URL(string: "https://name:secret@www.bank.example/account"))
        field.abandonEditing()
        field.show(AddressDisplay.make(url: url, hasOnlySecureContent: true))
        assertShowsSite("bank.example", link: "https://www.bank.example/account")
        let pasteboard = ownPasteboard()
        XCTAssertTrue(field.copyLink())
        XCTAssertEqual(pasteboard.string(forType: .string), "https://www.bank.example/account")
    }
}
