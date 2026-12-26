// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// The brief: text typed or sent in a form, a password included, is never saved in Loon's library file or its backup
/// copies, and a restart loses as little back and forward history as that allows.
@MainActor
final class FormTextTests: ShellTestCase {
    private let userName = "robin-made-up-name", secret = "made-up-Passw0rd-7391", note = "made-up note kept over a reload"

    /// Types into the page's fields as a keyboard does, in the frame named `frame` or the page itself.
    private func type(_ text: String, into field: String, frame: String? = nil, in tab: BrowserTab) async throws {
        let document = frame.map { "window.frames['\($0)'].document" } ?? "document"
        let typed = try await js("""
            const field = \(document).getElementById('\(field)');
            field.focus();
            \(document).execCommand('insertText', false, '\(text)');
            return field.value;
            """, in: tab) as? String
        XCTAssertEqual(typed, text)
    }

    /// The form texts found in `files`, in either way WebKit writes them: a sent form's bytes or a field's UTF-16.
    private func formTexts(in bytes: Data) -> [String] {
        [userName, secret, note].filter { text in
            // A sent form encodes a space as "+".
            [Data(text.utf8), Data(text.replacingOccurrences(of: " ", with: "+").utf8), text.data(using: .utf16LittleEndian)!]
                .contains { bytes.range(of: $0) != nil }
        }
    }

    private func savedHistory(of id: NodeID) throws -> Data {
        browser.saveSessionNow(id)
        return try XCTUnwrap(try browser.store.sessionState(for: id), "the page's history is saved")
    }

    func testTextTypedAndSentInAFormStaysOutOfTheLibraryAndItsCopies() async throws {
        let tab = try await openTab("/page/start", title: "Page start")
        let id = tab.nodeID
        try typeAddress(server.url("/sign-in").absoluteString)
        try await waitForLoad(tab, title: "Sign in")
        // WebKit puts what is in the fields into the history when the page is reloaded.
        try await type(note, into: "note", in: tab)
        tab.reload()
        try await wait("the reload") { !tab.isLoading && self.server.count("/sign-in") == 2 }
        XCTAssertEqual(formTexts(in: try savedHistory(of: id)), [], "saved after a reload with text not sent")
        try await type(userName, into: "name", in: tab)
        try await type(secret, into: "secret", in: tab)
        try await click(elementID: "send", in: tab)
        try await waitForLoad(tab, title: "Signed in")
        let sent = try XCTUnwrap(server.requests.last { $0.path == "/signed-in" })
        XCTAssertTrue(sent.method == "POST" && sent.body.contains(secret), "the site received the password")
        XCTAssertEqual(formTexts(in: try savedHistory(of: id)), [], "saved while the form's answer shows")

        try await js("document.getElementById('next').click()", in: tab)
        try await waitForLoad(tab, title: "Long account")
        XCTAssertEqual(formTexts(in: try savedHistory(of: id)), [], "saved once the person moved on")

        try relaunch()
        let restored = try XCTUnwrap(window.selectedTab)
        try await waitForLoad(restored, title: "Long account")
        // A library's first day has no daily copy, so this one is made after the relaunch.
        let copy = try XCTUnwrap(try XCTUnwrap(browser.store.dailyBackup()).make())
        XCTAssertEqual(formTexts(in: try Data(contentsOf: copy)), [], "the library's copy")
        XCTAssertEqual(formTexts(in: try libraryBytes()), [], "the library and its write-ahead log")

        // Every page of the history is still there, and going back to the form's answer sends nothing again.
        XCTAssertEqual(restored.webView?.backForwardList.backList.map(\.url.path), ["/page/start", "/sign-in", "/signed-in"])
        XCTAssertEqual(restored.webView?.backForwardList.backList.map(\.title), ["Page start", "Sign in", "Signed in"])
        restored.goBack()
        try await waitForLoad(restored, title: "Signed in")
        XCTAssertEqual(server.requests.filter { $0.path == "/signed-in" }.map(\.method), ["POST", "GET"])
        restored.goBack()
        try await waitForLoad(restored, title: "Sign in")
        XCTAssertTrue(restored.canGoForward)
    }

    func testAFormInAFrameStaysOutOfTheLibrary() async throws {
        let tab = try await openTab("/framed-sign-in", title: "Framed sign in")
        try await waitAsync("the framed form") {
            (try? await self.js("return !!window.frames['inner'].document.getElementById('send')", in: tab)) as? Bool == true
        }
        try await type(userName, into: "name", frame: "inner", in: tab)
        try await type(secret, into: "secret", frame: "inner", in: tab)
        try await js("window.frames['inner'].document.getElementById('send').click()", in: tab)
        try await waitAsync("the frame's answer") {
            (try? await self.js("return window.frames['inner'].document.title", in: tab)) as? String == "Signed in"
        }
        XCTAssertEqual(formTexts(in: try savedHistory(of: tab.nodeID)), [])
        browser.shutDown()
        XCTAssertEqual(formTexts(in: try libraryBytes()), [])
        try openBrowser()
        window = browser.openWindow()
    }
}
