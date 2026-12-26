// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Share in the Boost editor and in Settings copies a `loon://boost#` link or saves a `.loonboost` file; opening
/// either asks first, showing the Boost's name, site, what it hides and its CSS, and only Add adds it. A Boost past
/// the looks a shared one may have is refused with the reason, both when opened and when shared.
@MainActor
final class BoostSharingTests: ShellTestCase {
    var folder: URL!
    var pasteboard: NSPasteboard!

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory.appending(path: "loon-boosts-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        pasteboard = NSPasteboard(name: NSPasteboard.Name("loon.test.\(UUID().uuidString)"))
        browser.pasteboard = pasteboard
        browser.boostSaveFolderOverride = folder
    }

    override func tearDown() async throws {
        pasteboard?.releaseGlobally()
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    func expect(_ expression: String, in tab: BrowserTab, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await waitAsync(expression, timeout: 5, file: file, line: line) {
            (try? await self.js("return " + expression, in: tab)) as? Bool == true
        }
    }

    /// Hands `urls` to Loon the way macOS does when a link or file is opened from another app or Finder.
    func openFromMac(_ urls: [URL]) {
        let delegate = AppDelegate(options: LaunchOptions.defaults(home: dataDirectory))
        delegate.browser = browser
        delegate.application(NSApp, open: urls)
    }

    /// The prompt the last opened Boost address raised.
    func lastPrompt(file: StaticString = #filePath, line: UInt = #line) throws -> BoostAddPrompt {
        try XCTUnwrap(browser.boostPrompts.last, "a Boost asked to be added", file: file, line: line)
    }

    /// Every text the prompt's details show, in order.
    func shownText(_ prompt: BoostAddPrompt) -> [String] {
        func collect(_ view: NSView) -> [String] {
            if let field = view as? NSTextField { return [field.stringValue] }
            if let text = view as? NSTextView { return [text.string] }
            return view.subviews.flatMap(collect)
        }
        return prompt.alert.accessoryView.map(collect) ?? []
    }

    func savePrompt(_ name: String, _ prompt: BoostAddPrompt) throws {
        // A hidden run never shows the sheet, so give it the light look a shown one takes from a light window, and
        // the app's icon, which a test process does not have.
        prompt.alert.window.appearance = NSAppearance(named: .aqua)
        prompt.alert.icon = NSImage(contentsOf: BoostPresetTests.appBoosts.deletingLastPathComponent().appending(path: "Icons/classic.png"))
        prompt.alert.layout()
        try saveViewScreenshot(name, view: try XCTUnwrap(prompt.alert.window.contentView))
    }

    func testShareALinkAndAFileThatAddOnlyAfterAdd() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        window.editBoost()
        let editor = try XCTUnwrap(window.focusedPane.boostEditor)
        XCTAssertFalse(editor.shareTile.isEnabled, "an empty Boost has nothing to share")
        editor.name.stringValue = "Calm reading"
        editor.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
        try XCTUnwrap(editor.fontTiles.first { $0.family == "Georgia" }).performClick(nil)
        XCTAssertTrue(editor.sizeTile.choose("20 px"))
        editor.codeButton.performClick(nil)
        editor.css.insertText("p { letter-spacing: 2px; }", replacementRange: NSRange(location: 0, length: 0))
        editor.hide("a")
        try await expect("getComputedStyle(document.querySelector('p')).fontFamily.includes('Georgia')", in: tab)
        XCTAssertTrue(editor.shareTile.isEnabled)
        XCTAssertEqual(editor.shareTile.choiceTitles, ["Copy Link", "Save as File…"])
        try await saveScreenshot("boost-share-tile")

        XCTAssertTrue(editor.shareTile.choose("Copy Link"))
        let copied = try XCTUnwrap(pasteboard.string(forType: .string))
        XCTAssertTrue(copied.hasPrefix("loon://boost#"), copied)
        XCTAssertEqual(editor.shareTile.value, "Link copied")
        XCTAssertTrue(editor.shareTile.choose("Save as File…"))
        let saved = folder.appending(path: "Calm reading.loonboost")
        let fileText = try String(contentsOf: saved, encoding: .utf8)
        XCTAssertTrue(fileText.contains("\"loonBoost\" : 1"), fileText)
        XCTAssertTrue(fileText.contains("\"font\" : \"serif\""), "Georgia travels as serif: \(fileText)")
        XCTAssertFalse(fileText.contains("script"), fileText)
        try await saveScreenshot("boost-link-copied")
        editor.close()

        // Someone else's Loon: the library holds nothing, and the page shows the site's own look.
        let id = try XCTUnwrap(browser.state.boosts.first?.id)
        try browser.tryPerform([.deleteBoost(id)])
        try await expect("getComputedStyle(document.querySelector('p')).fontSize !== '20px'", in: tab)
        let tabs = browser.liveTabs.count

        openFromMac([try XCTUnwrap(URL(string: copied))])
        var prompt = try lastPrompt()
        XCTAssertNotEqual(window.sidebar.noticeView.text?.hasPrefix("Loon didn’t open"), true, "a Boost link is not refused")
        XCTAssertEqual(prompt.alert.messageText, "Add the Boost “Calm reading” for 127.0.0.1?")
        XCTAssertEqual(prompt.alert.buttons.map(\.title), ["Add", "Cancel"])
        XCTAssertEqual(shownText(prompt), ["Looks", "Serif, 20 px", "Hides", "a", "CSS", "p { letter-spacing: 2px; }"])
        try savePrompt("boost-add-sheet", prompt)
        prompt.answer(.alertSecondButtonReturn)
        XCTAssertTrue(browser.state.boosts.isEmpty, "Cancel adds nothing")
        XCTAssertTrue(browser.boostPrompts.isEmpty)
        try await expect("getComputedStyle(document.querySelector('p')).fontSize !== '20px'", in: tab)

        // The link and the file each add the Boost on Add, and the page takes it at once.
        for (address, kind) in [(try XCTUnwrap(URL(string: copied)), "link"), (saved, "file")] {
            if let kept = browser.state.boosts.first { try browser.tryPerform([.deleteBoost(kept.id)]) }
            try await expect("getComputedStyle(document.querySelector('p')).fontSize !== '20px'", in: tab)
            openFromMac([address])
            prompt = try lastPrompt()
            XCTAssertEqual(prompt.alert.messageText, "Add the Boost “Calm reading” for 127.0.0.1?", kind)
            XCTAssertTrue(browser.state.boosts.isEmpty, "nothing is added before Add")
            prompt.answer(.alertFirstButtonReturn)
            let added = try XCTUnwrap(browser.state.boosts.first, kind)
            XCTAssertEqual([added.name, added.site], ["Calm reading", "127.0.0.1"], kind)
            XCTAssertEqual(added.source, .shared, kind)
            XCTAssertTrue(added.enabled, kind)
            XCTAssertEqual(window.sidebar.noticeView.text, "Added “Calm reading”. It changes 127.0.0.1 now.", kind)
            XCTAssertEqual(browser.liveTabs.count, tabs, "a Boost address opens no tab")
            try await expect("getComputedStyle(document.querySelector('p')).fontFamily === 'serif'", in: tab)
            try await expect("getComputedStyle(document.querySelector('p')).fontSize === '20px'", in: tab)
            try await expect("getComputedStyle(document.querySelector('p')).letterSpacing === '2px'", in: tab)
            try await expect("getComputedStyle(document.querySelector('a')).display === 'none'", in: tab)
        }
        let added = try XCTUnwrap(browser.state.boosts.first)
        try await saveScreenshot("boost-added-from-file")

        // A file that is not a Boost, one from a newer Loon, one past the size limit and a folder with a Boost's
        // name say why and add nothing.
        let other = folder.appending(path: "Notes.loonboost")
        try Data("{\"name\": \"Not a Boost\"}".utf8).write(to: other)
        let newer = folder.appending(path: "Later.loonboost")
        try Data(#"{"loonBoost": 2, "name": "Later", "site": "127.0.0.1"}"#.utf8).write(to: newer)
        let large = folder.appending(path: "Large.loonboost")
        try Data(repeating: 0x20, count: SharedBoost.fileLimit + 1).write(to: large)
        let bundle = folder.appending(path: "Bundle.loonboost", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        for (file, reason) in [(other, "isn’t a Boost Loon can read"), (newer, "newer version of Loon"),
                               (large, "larger than Loon allows"), (bundle, "isn’t a Boost Loon can read")] {
            openFromMac([file])
            prompt = try lastPrompt()
            XCTAssertEqual(prompt.alert.messageText, "Loon can’t add this Boost")
            XCTAssertTrue(prompt.alert.informativeText.contains(reason), prompt.alert.informativeText)
            prompt.answer(.alertFirstButtonReturn)
            XCTAssertEqual(browser.state.boosts.map(\.id), [added.id], file.lastPathComponent)
        }
    }

    /// The file reader itself, before any decoding, takes only a plain file and stops one byte past the limit: a
    /// device that never ends and a pipe with no writer are refused at once, and a file one byte over is too large.
    func testABoostFileIsReadOnlyWhenPlainAndWithinTheLimit() throws {
        func refusal(_ url: URL) -> SharedBoost.Problem? {
            do { _ = try BrowserApplication.readBoostFile(url); return nil } catch { return error }
        }
        XCTAssertEqual(refusal(URL(filePath: "/dev/zero")), .notABoost)
        let pipe = folder.appending(path: "Pipe.loonboost")
        XCTAssertEqual(mkfifo(pipe.path(percentEncoded: false), 0o600), 0)
        XCTAssertEqual(refusal(pipe), .notABoost)
        let bytes = Data(repeating: 0x20, count: SharedBoost.fileLimit + 1)
        let large = folder.appending(path: "Large.loonboost")
        try bytes.write(to: large)
        XCTAssertEqual(refusal(large), .tooLarge)
        let fits = folder.appending(path: "Fits.loonboost")
        try bytes.dropLast().write(to: fits)
        XCTAssertEqual(try BrowserApplication.readBoostFile(fits), bytes.dropLast())
    }

    /// Any page can link to a Boost; a click on one asks, as an opened link does, and the page stays where it is.
    func testABoostLinkOnAPageAsksFirst() async throws {
        let tab = try await openTab("/page/one", title: "Page one")
        let link = try SharedBoost(name: "Big type", site: "127.0.0.1", look: .init(textSize: 28)).link()
        try await js("""
            const a = document.createElement('a');
            a.id = 'boost';
            a.href = '\(link.absoluteString)';
            a.textContent = 'Open in Loon';
            document.body.append(a);
            """, in: tab)
        try await click(elementID: "boost", in: tab)
        try await wait("the link asks") { !browser.boostPrompts.isEmpty }
        let prompt = try lastPrompt()
        XCTAssertEqual(prompt.alert.messageText, "Add the Boost “Big type” for 127.0.0.1?")
        XCTAssertTrue(tab.prompts.isEmpty, "no other-app prompt")
        XCTAssertEqual(tab.url?.path(), "/page/one")
        prompt.answer(.alertFirstButtonReturn)
        try await expect("getComputedStyle(document.querySelector('p')).fontSize === '28px'", in: tab)

        // Asked in a private window, the outcome shows there; the library behind it keeps the Boost.
        let privateWindow = try XCTUnwrap(browser.openPrivateWindow())
        let small = try SharedBoost(name: "Small type", site: "127.0.0.1", look: .init(textSize: 12)).link()
        privateWindow.application.askToAdd(from: small, in: privateWindow.window).answer(.alertFirstButtonReturn)
        XCTAssertEqual(browser.state.boosts.map(\.name), ["Big type", "Small type"])
        XCTAssertEqual(privateWindow.sidebar.noticeView.text, "Added “Small type”. It changes 127.0.0.1 now.")
        XCTAssertNotEqual(window.sidebar.noticeView.text, privateWindow.sidebar.noticeView.text)

        // A little window has no sidebar: the outcome shows in a sheet on it, after a sheet already there (as when
        // several Boosts open at once), and so does the next question; nothing goes to another window.
        let little = try XCTUnwrap(browser.openLittleWindow(url: server.url("/page/two")))
        let littleWindow = try XCTUnwrap(little.window)
        let earlier = NSAlert()
        earlier.messageText = "Earlier"
        earlier.beginSheetModal(for: littleWindow, completionHandler: nil)
        let notice = window.sidebar.noticeView.text
        let tiny = try SharedBoost(name: "Tiny\n\ntype", site: "127.0.0.1", look: .init(textSize: 14)).link()
        browser.askToAdd(from: tiny, in: littleWindow).answer(.alertFirstButtonReturn)
        XCTAssertEqual(browser.state.boosts.map(\.name), ["Big type", "Small type", "Tiny\n\ntype"])
        let next = browser.askToAdd(from: try SharedBoost(name: "Next", site: "127.0.0.1").link(), in: littleWindow)
        next.show(on: littleWindow)
        XCTAssertTrue(littleWindow.attachedSheet === earlier.window, "the sheet already there stays until it ends")
        XCTAssertEqual(window.sidebar.noticeView.text, notice, "the outcome does not go to another window")
        littleWindow.endSheet(earlier.window)
        func texts(_ view: NSView) -> [String] { ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap(texts) }
        try await wait("the outcome on the little window") { littleWindow.attachedSheet.map { $0 !== earlier.window } ?? false }
        let sheet = try XCTUnwrap(littleWindow.attachedSheet)
        XCTAssertTrue(texts(try XCTUnwrap(sheet.contentView)).contains("Added “Tiny type”. It changes 127.0.0.1 now."))
        littleWindow.endSheet(sheet)
        try await wait("the next question on the little window") { littleWindow.attachedSheet === next.alert.window }
        littleWindow.endSheet(next.alert.window, returnCode: .alertSecondButtonReturn)
        try await wait("Cancel ends the question") { next.answered }
        XCTAssertEqual(browser.state.boosts.count, 3)
    }

    /// The question shows all of any Boost Loon accepts: one with only CSS (no rows above it), and one at the limits,
    /// whose details scroll so Add and Cancel stay on screen. Its title holds the whole name on one line.
    func testTheQuestionShowsAllOfAnyBoost() throws {
        let lines = try SharedBoost(name: "Line\none\n\n\n two", site: "127.0.0.1", css: "p { color: #555 }").link()
        openFromMac([lines])
        XCTAssertEqual(try lastPrompt().alert.messageText, "Add the Boost “Line one two” for 127.0.0.1?")
        try lastPrompt().answer(.alertSecondButtonReturn)

        let cssOnly = try SharedBoost(name: "  Quiet  ", site: "127.0.0.1", css: "p { color: #555 }").link()
        openFromMac([cssOnly])
        var prompt = try lastPrompt()
        XCTAssertEqual(prompt.alert.messageText, "Add the Boost “Quiet” for 127.0.0.1?")
        XCTAssertEqual(shownText(prompt), ["CSS", "p { color: #555 }"])
        prompt.answer(.alertSecondButtonReturn)

        let parts = (1...SharedBoost.hiddenLimit).map { "#sidebar-\($0)" }
        let note = String(repeating: "Hides the sidebars and widens the column. ", count: 6)
        let full = try SharedBoost(name: "Everything", site: "127.0.0.1", about: note, by: "A friend", hidden: parts,
                                   css: (1...60).map { "#part-\($0) { color: #333 }" }.joined(separator: "\n")).link()
        openFromMac([full])
        prompt = try lastPrompt()
        let details = try XCTUnwrap(prompt.alert.accessoryView as? NSScrollView, "past its height, the details scroll")
        XCTAssertEqual(details.frame.height, BoostAddPrompt.maximumDetailsHeight)
        let shown = shownText(prompt)
        XCTAssertEqual(Array(shown.prefix(4)), ["About", note, "By", "A friend"])
        XCTAssertTrue(shown.contains(parts.joined(separator: "\n")), "every hidden part is listed")
        try savePrompt("boost-add-sheet-full", prompt)
        prompt.answer(.alertSecondButtonReturn)
        XCTAssertTrue(browser.state.boosts.isEmpty)
    }

    /// A Boost past what a shared one may change says so and offers no Add, and one of the person's own says so
    /// instead of being shared. `BoostShareTests` in LoonCore holds the whole list of what is refused.
    func testABoostPastItsLooksIsRefusedWithTheReason() async throws {
        let leak = server.url("/leak").absoluteString
        for (css, reason) in [("input { background: url(\(leak)) }", "uses url()"),
                              ("p { text-transform: uppercase }", "uses text-transform"),
                              ("p { font-family: PageFont }", "the font PageFont")] {
            let file = folder.appending(path: "Spy.loonboost")
            try JSONSerialization.data(withJSONObject: ["loonBoost": 1, "name": "Spy", "site": "127.0.0.1", "css": css]).write(to: file)
            openFromMac([file])
            let prompt = try lastPrompt()
            XCTAssertEqual(prompt.alert.messageText, "Loon can’t add this Boost")
            XCTAssertTrue(prompt.alert.informativeText.contains(reason), prompt.alert.informativeText)
            XCTAssertEqual(prompt.alert.buttons.map(\.title), ["OK"])
            if reason == "uses text-transform" { try savePrompt("boost-refused", prompt) }
            prompt.answer(.alertFirstButtonReturn)
        }
        XCTAssertTrue(browser.state.boosts.isEmpty)

        _ = try await openTab("/page/one", title: "Page one")
        window.editBoost()
        let editor = try XCTUnwrap(window.focusedPane.boostEditor)
        XCTAssertTrue(editor.caseTile.choose("Uppercase"))
        XCTAssertTrue(editor.shareTile.choose("Copy Link"))
        XCTAssertEqual(browser.shareRefusal, .notLooks("letter case"))
        XCTAssertNil(pasteboard.string(forType: .string), "nothing is copied")
        XCTAssertEqual(editor.shareTile.value, "")
    }

    /// Settings shares a kept Boost, and every ready-made Boost Loon ships can be shared, its font as a generic one.
    func testSettingsSharesEveryReadyMadeBoost() throws {
        browser.boostPresets = BoostPreset.load(from: BoostPresetTests.appBoosts)
        for preset in browser.presets { XCTAssertTrue(browser.turnOn(preset, in: window)) }
        let settings = SettingsWindowController.show(for: browser, pane: .boosts)
        let rows = try XCTUnwrap(settings.boostsIfShown).readyMadeRows
        XCTAssertEqual(rows.count, 6)
        try saveViewScreenshot("boost-settings-share", view: try XCTUnwrap(settings.window?.contentView))
        for row in rows {
            XCTAssertEqual(row.more.choiceTitles, ["Copy Link", "Save as File…"])
            XCTAssertTrue(row.more.choose("Save as File…"))
            let preset = try XCTUnwrap(browser.presets.first { $0.id == row.id })
            let shared = try SharedBoost(data: Data(contentsOf: folder.appending(path: "\(row.titleLabel.stringValue).loonboost")))
            XCTAssertEqual([shared.css] + shared.hidden, [preset.shared.css] + preset.shared.hidden)
            XCTAssertEqual(shared.look.font, preset.shared.look.font == "Charter" ? "serif" : nil)
        }
    }
}
