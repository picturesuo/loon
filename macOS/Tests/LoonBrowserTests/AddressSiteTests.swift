// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import XCTest
@testable import LoonBrowser

/// The address field at rest shows the site; clicking it or ⌘L shows the full address selected, Escape
/// shows the site again, and the hover button and Edit › Copy Link (⇧⌘C) copy the full address.
@MainActor
final class AddressSiteTests: ShortcutTestCase {
    var field: AddressField { window.sidebar.addressField }
    let shiftCommand: CGEventFlags = [.maskCommand, .maskShift]

    /// A pasteboard of the test's own, so the person's clipboard is never read or changed.
    func ownPasteboard(for field: AddressField? = nil) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        (field ?? self.field).pasteboard = pasteboard
        return pasteboard
    }

    func pointer(_ entered: Bool, over field: AddressField? = nil) {
        let field = field ?? self.field
        let event = NSEvent.enterExitEvent(with: entered ? .mouseEntered : .mouseExited, location: .zero, modifierFlags: [],
                                           timestamp: 0, windowNumber: field.window?.windowNumber ?? 0, context: nil,
                                           eventNumber: 0, trackingNumber: 0, userData: nil)!
        if entered { field.mouseEntered(with: event) } else { field.mouseExited(with: event) }
    }

    /// A click at the middle of the address, or of `spot`, a button of the field that is hidden.
    func clickField(_ field: AddressField? = nil, at spot: NSView? = nil, type: NSEvent.EventType = .leftMouseDown) throws {
        let field = field ?? self.field
        let spot = spot ?? field.textField
        let center = spot.convert(NSPoint(x: spot.bounds.midX, y: spot.bounds.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [], timestamp: 0,
                                                     windowNumber: field.window?.windowNumber ?? 0, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1))
        // The pointer lands on the site label, which passes it to the text field beneath.
        let hit = try XCTUnwrap(field.hitTest(try XCTUnwrap(field.superview).convert(center, from: nil)))
        XCTAssertTrue(hit === field.textField, "a click on the site reaches the text field, not \(hit)")
        if type == .rightMouseDown { hit.rightMouseDown(with: event) } else { hit.mouseDown(with: event) }
    }

    var showsCopied: Bool { showsCopied(field.copyButton) }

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

    /// Intent: Return opens the address the field reads, as it was or edited, also when the page went on to another site
    /// meanwhile.
    func testThePageAddressIsTheOneTheFieldReadsUntilSomethingElseIsTyped() throws {
        func display(_ address: String) -> AddressDisplay { .make(url: URL(string: address), hasOnlySecureContent: true) }
        field.abandonEditing()
        field.show(display("https://intranet/hr/salaries?id=7"))
        field.focus()
        field.show(display("https://wiki/reviews"))
        XCTAssertEqual(field.stringValue, "intranet/hr/salaries?id=7", "the page never overwrites the field while it is edited")
        XCTAssertEqual(field.pageAddress?.absoluteString, "https://intranet/hr/salaries?id=7")

        let editor = try XCTUnwrap(field.textField.currentEditor() as? NSTextView)
        editor.insertText("8", replacementRange: NSRange(location: 24, length: 1))
        XCTAssertEqual(field.pageAddress?.absoluteString, "https://intranet/hr/salaries?id=8")
        editor.insertText("loons", replacementRange: NSRange(location: 0, length: 25))
        XCTAssertNil(field.pageAddress)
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
        XCTAssertEqual(field.boostButton.frame.midX - field.siteControlsButton.frame.midX, 28, accuracy: 0.5, "28 pt apart")
        XCTAssertEqual(field.bounds.maxX - field.boostButton.frame.midX, 18, accuracy: 0.5,
                       "the Boosts button's 16 pt glyph ends 10 pt from the field's end")
        // Seen in this button's first picture: a plate 34 pt tall that touched the field's top edge.
        for button in [field.siteControlsButton, field.boostButton] {
            XCTAssertEqual(button.frame.size, NSSize(width: 28, height: 28), "the plate is 28 pt square")
            XCTAssertEqual(button.frame.midY, field.bounds.midY, accuracy: 0.5, "and centered in the field")
        }
        pointer(false)
        XCTAssertTrue(field.copyButton.isHidden)
        pointer(true)
        var pasteboard = ownPasteboard()
        field.copyButton.performClick(nil)
        XCTAssertEqual(pasteboard.string(forType: .string), address)
        XCTAssertEqual(pasteboard.string(forType: .URL), address)
        pointer(false)
        XCTAssertTrue(showsCopied, "the checkmark outlasts a pointer that leaves right after the click")
        try await wait("the checkmark to go") { self.field.copyButton.isHidden }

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
        XCTAssertTrue(showsCopied, "the keys show the same checkmark")
        field.show(AddressDisplay.make(url: server.url("/page/next"), hasOnlySecureContent: false))
        XCTAssertFalse(showsCopied, "another page's address was not copied")
    }

    /// Intent: no button that could open nothing. A little window and an address that opened no page have no site panel, so
    /// there the pointer brings only Copy Link, at the field's end.
    func testWithoutASitePanelCopyLinkIsTheOnlyButtonAndTakesTheFieldsEnd() async throws {
        // Web pages may not use port 6000, so this address opens no page, without waiting on a network.
        try typeAddress("http://127.0.0.1:6000/")
        XCTAssertNotNil(window.selectedTab?.pageError)
        let little = try XCTUnwrap(browser.openLittleWindow(url: server.url("/page/handed")))
        try await waitForLoad(try XCTUnwrap(little.tab), title: "Page handed")

        for (name, field, page) in [("no-page", field, ":6000/"), ("little-window", little.addressField, "/page/handed")] {
            let pasteboard = ownPasteboard(for: field)
            pointer(true, over: field)
            field.window?.layoutIfNeeded()
            if field === self.field {
                try await saveScreenshot("address-hover-\(name)")
            } else {
                try saveViewScreenshot("address-hover-\(name)", view: little.bar)
            }
            XCTAssertFalse(field.copyButton.isHidden, name)
            XCTAssertTrue(field.siteControlsButton.isHidden, "\(name) has no site panel to open")
            XCTAssertEqual(field.bounds.maxX - field.copyButton.frame.midX, 18, accuracy: 0.5, "\(name): no gap at the end")

            pointer(false, over: field)
            try clickField(field, at: field.copyButton)
            XCTAssertEqual(pasteboard.string(forType: .string)?.hasSuffix(page), true, "\(name): a click there copies the address")
        }
    }

    /// Records the menu a right-click would open and opens none: a menu on screen would hold the test until it is closed.
    private final class MenuRecorder: NSTextView {
        static var offered: NSMenu?
        override func menu(for event: NSEvent) -> NSMenu? {
            Self.offered = super.menu(for: event)
            return nil
        }
    }

    /// Intent: a right-click on the address at rest does what it does in any Mac text field, which is to select it all, in
    /// view, and offer Cut, Copy and Paste. The rest of the field has no menu of its own.
    func testARightClickOnTheAddressSelectsItAndOffersTheTextMenu() async throws {
        _ = try await openTab("/page/one", title: "Page one")
        let nsWindow = try XCTUnwrap(window.window)
        nsWindow.layoutIfNeeded()
        let editor = try XCTUnwrap(nsWindow.fieldEditor(true, for: field.textField))
        let editorClass: AnyClass = try XCTUnwrap(object_getClass(editor))
        object_setClass(editor, MenuRecorder.self)
        defer {
            object_setClass(editor, editorClass)
            MenuRecorder.offered = nil
        }

        try clickField(type: .rightMouseDown)
        try assertEditsWholeAddress(server.url("/page/one").absoluteString)
        let actions = try XCTUnwrap(MenuRecorder.offered).items.compactMap(\.action)
        for action in [#selector(NSText.cut(_:)), #selector(NSText.copy(_:)), #selector(NSText.paste(_:))] {
            XCTAssertTrue(actions.contains(action), "\(action) is in \(actions)")
        }

        field.abandonEditing()
        let edge = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0,
                                                    clickCount: 1, pressure: 1))
        XCTAssertNil(field.menu(for: edge))
    }

    // The report this pins: on a real screen the buttons once stayed hidden with the pointer moving over the field, until
    // it left and came back. Losing the one entered event AppKit queues per visit does that. AppKit sends none in a
    // window that is never shown, so here the field has only the app's moves to go by.
    func testTheHoverButtonsFollowThePointerWithoutAnEnteredEvent() async throws {
        _ = try await openTab("/page/copy", title: "Page copy")
        let nsWindow = try XCTUnwrap(window.window)
        nsWindow.layoutIfNeeded()
        func movePointer(to point: NSPoint) throws {
            NSApp.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: nsWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)))
        }
        XCTAssertTrue(field.copyButton.isHidden)
        try movePointer(to: field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil))
        XCTAssertFalse(field.copyButton.isHidden, "the link icon shows")
        XCTAssertFalse(field.siteControlsButton.isHidden, "the sliders icon shows")
        try await saveScreenshot("hover-without-an-entered-event")
        try movePointer(to: field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.minY - 20), to: nil))
        XCTAssertTrue(field.copyButton.isHidden, "and they go when the pointer is below the field")
        XCTAssertTrue(field.siteControlsButton.isHidden)
    }

    /// A left click where the hover Copy Link button sits, delivered to the view the window's hit test finds there, with
    /// the release queued first so a button's own click tracking ends at once.
    func clickWhereCopyLinkSits(file: StaticString = #filePath, line: UInt = #line) throws {
        let nsWindow = try XCTUnwrap(window.window, file: file, line: line)
        nsWindow.layoutIfNeeded()
        let button = field.copyButton
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let frameView = try XCTUnwrap(nsWindow.contentView?.superview, file: file, line: line)
        let hit = try XCTUnwrap(frameView.hitTest(frameView.superview?.convert(point, from: nil) ?? point), file: file, line: line)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: nsWindow.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1), file: file, line: line)
        }
        NSApp.postEvent(try event(.leftMouseUp), atStart: false)
        hit.mouseDown(with: try event(.leftMouseDown))
        while NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true) != nil {}
    }

    // The report this pins: "copy url button doesnt work in loon", on WebKit and Chromium profiles alike. On a real
    // screen the field once missed the pointer coming in, so the buttons stayed hidden and a click on the link icon's
    // place started editing the address and copied nothing. The first click comes with no pointer-entered event.
    // "copy link buttons doesn't show that you copied the URL" is the second report: each click shows a checkmark.
    func testClickingCopyLinkCopiesTheAddressOnWebKit() async throws { try await checkCopyLinkClick(on: .webkit) }

    func testClickingCopyLinkCopiesTheAddressOnChromium() async throws {
        ChromiumShutdown.registerOnce()
        let runtime = try XCTUnwrap(ProcessInfo.processInfo.environment["LOON_CHROMIUM_RUNTIME"], "run through scripts/test.sh")
        ChromiumEngine.runtimeFolder = URL(filePath: runtime, directoryHint: .isDirectory)
        let id = try XCTUnwrap(window.createProfile(engine: .chromium))
        profileIDs.insert(id.rawValue)
        window.newTab()
        try await checkCopyLinkClick(on: .chromium)
    }

    private func checkCopyLinkClick(on engine: BrowserEngine) async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        let address = server.url("/page/copy").absoluteString
        try typeAddress(address)
        try await waitForLoad(tab, title: "Page copy")
        XCTAssertEqual(tab.engine, engine)
        window.focusShownPage()
        let pasteboard = ownPasteboard()
        try clickWhereCopyLinkSits()
        XCTAssertTrue(showsCopied, "a checkmark says the address was copied")
        XCTAssertEqual(pasteboard.string(forType: .string), address)
        XCTAssertEqual(pasteboard.string(forType: .URL), address)
        if field.isEditing {
            // Ended here, or the click on the field below would land on the field editor and wait for a release.
            field.abandonEditing()
            return XCTFail("the click started editing the address instead of copying it")
        }

        pointer(true)
        try await wait("the link icon to come back") { !self.showsCopied }
        XCTAssertEqual(field.copyButton.image?.accessibilityDescription, "Copy Link")
        pasteboard.clearContents()
        try clickWhereCopyLinkSits()
        XCTAssertTrue(showsCopied, "and so does a click on the icon itself")
        try await saveScreenshot("copy-link-click-\(engine)")
        XCTAssertEqual(pasteboard.string(forType: .string), address)

        // Away from the buttons, a click on the field at rest still edits the whole address.
        pointer(false)
        try clickField()
        try assertEditsWholeAddress(address)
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
