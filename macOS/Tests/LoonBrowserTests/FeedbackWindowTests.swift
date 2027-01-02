// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import Synchronization
import XCTest
@testable import LoonBrowser

/// Help > Send Feedback… and Report a Bug…, as LOON-1070's approved plan and preview draw them: the first report proves
/// the address with an emailed code, later ones send at once as that account, a report carries only the lines left
/// ticked, and Delete My Account forgets the account. The service is stood in at its HTTP boundary by `Service`, a local
/// server that answers as site/board/worker.js does; that file's own tests hold the service to its rules. Addresses are
/// example.com.
@MainActor
final class FeedbackWindowTests: ShellTestCase {
    /// The service's answers, kept as the Worker keeps them: one waiting code and one key per address.
    final class Service: Sendable {
        struct State {
            var codes: [String: String] = [:]
            var keys: [String: String] = [:]
            /// Answers this many next reports with the daily limit.
            var limitedReports = 0
            var limitedCodes = false
        }

        let state = Mutex(State())

        func answer(_ request: FixtureServer.Request) -> FixtureServer.Route? {
            let (status, json) = state.withLock { state -> (Int, Data) in
                let body = (try? JSONSerialization.jsonObject(with: Data(request.body.utf8))) as? [String: Any] ?? [:]
                let (status, json) = Self.answer(request.path, body, &state)
                return (status, (try? JSONSerialization.data(withJSONObject: json)) ?? Data())
            }
            var route = FixtureServer.Route(status: "\(status) \(HTTPURLResponse.localizedString(forStatusCode: status))", body: json)
            route.headers = [("Content-Type", "application/json")]
            return route
        }

        private static func answer(_ path: String, _ body: [String: Any], _ state: inout State) -> (Int, [String: Any]) {
            let email = body["email"] as? String ?? ""
            let owns = state.keys[email] != nil && state.keys[email] == body["key"] as? String
            let tomorrow = ["until": "2027-01-01T00:00:00.000Z"]
            switch path {
            case "/account/code":
                if state.limitedCodes { return (429, tomorrow) }
                state.codes[email] = String(format: "%06d", Int.random(in: 0..<1_000_000))
                return (200, [:])
            case "/account/confirm":
                guard let code = state.codes[email] else { return (410, ["error": "expired"]) }
                guard code == body["code"] as? String else { return (400, ["error": "code", "left": 4]) }
                state.codes[email] = nil
                let key = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
                state.keys[email] = key
                return (200, ["key": key])
            case "/report":
                guard owns else { return (401, ["error": "account"]) }
                guard state.limitedReports == 0 else {
                    state.limitedReports -= 1
                    return (429, tomorrow)
                }
                return (200, [:])
            case "/account/delete":
                guard owns else { return (401, ["error": "account"]) }
                state.keys[email] = nil
                return (200, [:])
            default: return (404, [:])
            }
        }

        var codes: [String: String] { state.withLock(\.codes) }
        var keys: [String: String] { state.withLock(\.keys) }
    }

    var service = Service()
    var serviceServer: FixtureServer!
    private let realService = Feedback.service

    override func setUp() async throws {
        try await super.setUp()
        service = Service()
        serviceServer = try FixtureServer(answer: service.answer)
        Feedback.service = serviceServer.base
    }

    override func tearDown() async throws {
        FeedbackWindowController.current?.close()
        Feedback.service = realService
        serviceServer?.stop()
        try await super.tearDown()
    }

    /// The calls the window made, as the service read them.
    var calls: [(path: String, body: [String: Any])] {
        serviceServer.requests.map { ($0.path, (try? JSONSerialization.jsonObject(with: Data($0.body.utf8))) as? [String: Any] ?? [:]) }
    }

    var reports: [[String: Any]] { calls.filter { $0.path == "/report" }.map(\.body) }

    func keepAccount(_ email: String) throws {
        let key = String(repeating: "cd", count: 32)
        try browser.store.setFeedbackAccount(FeedbackAccount(email: email, key: key))
        service.state.withLock { $0.keys[email] = key }
    }

    func appDelegate() -> AppDelegate {
        let delegate = AppDelegate(options: LaunchOptions.defaults(home: dataDirectory))
        delegate.browser = browser
        return delegate
    }

    /// Opens `path` and the window over it from the Help menu, as a person would, and waits for its picture.
    func openFromHelp(_ title: String, over path: String = "/page/checkout?step=2") async throws -> FeedbackWindowController {
        let tab = try XCTUnwrap(window.selectedTab)
        if tab.url != server.url(path) {
            try typeAddress(server.url(path).absoluteString)
            try await waitForLoad(tab, title: "Page \(path.dropFirst("/page/".count).prefix { $0 != "?" })")
        }
        let help = try XCTUnwrap(MainMenu.make().item(withTitle: "Help")?.submenu)
        let item = try XCTUnwrap(help.item(withTitle: title))
        let delegate = appDelegate()
        XCTAssertTrue(delegate.validateMenuItem(item), "\(title) is enabled")
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: delegate, from: item))
        let controller = try XCTUnwrap(FeedbackWindowController.current)
        await controller.pictureTask?.value
        return controller
    }

    /// A line as the window shows it: its tick box's title, and for the page the address under it.
    func shown(_ line: Feedback.Line, in controller: FeedbackWindowController) throws -> String {
        let title = try XCTUnwrap(controller.tickBoxes[line]).title
        return line == .page ? "\(title) \(controller.pageAddressView.string)" : title
    }

    func save(_ name: String, _ controller: FeedbackWindowController) throws {
        guard let content = controller.window?.contentView else { return }
        try saveViewScreenshot("feedback-\(name)", view: content)
    }

    /// The name macOS's own `ioreg` reads for this Mac's model, such as "MacBook Air (M1, 2020)"; nil where there is none.
    func modelName() throws -> String? {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/ioreg")
        process.arguments = ["-p", "IODeviceTree", "-r", "-n", "product", "-d", "1"]
        process.standardOutput = output
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return text.firstMatch(of: /"product-name" = <"([^"]+)">/).map { String($0.1) }
    }

    /// The two items sit after What's New in Loon, each between separators as the preview draws them.
    func testTheHelpMenuHasBothItemsAfterWhatsNew() throws {
        let help = try XCTUnwrap(MainMenu.make().item(withTitle: "Help")?.submenu)
        let titles = help.items.map { $0.isSeparatorItem ? "-" : $0.title }
        let feedback = try XCTUnwrap(titles.firstIndex(of: "Send Feedback…"))
        XCTAssertEqual(Array(titles[(feedback - 1)...]), ["-", "Send Feedback…", "Report a Bug…", "-", "Acknowledgements"])
        if titles.contains("What’s New in Loon") { XCTAssertEqual(titles[feedback - 2], "What’s New in Loon") }
    }

    /// The window as the preview draws it: the kind, the words, the lines about Loon and this Mac ticked, with the Mac's
    /// model by the name the preview shows, the page's whole address and the window's picture unticked, and the email
    /// box the first time.
    func testTheWindowStartsWithThePreviewsTicks() async throws {
        let controller = try await openFromHelp("Report a Bug…")
        XCTAssertEqual(controller.window?.title, "Report a Bug")
        XCTAssertEqual(controller.kind, .bug)
        XCTAssertEqual(controller.questionLabel.stringValue, "What went wrong?")
        let ticked = Feedback.Line.allCases.filter { controller.tickBoxes[$0]?.state == .on }
        XCTAssertEqual(ticked, [.version, .macos, .mac, .engine])
        XCTAssertEqual(try shown(.page, in: controller), "This page’s address: \(server.url("/page/checkout?step=2").absoluteString)")
        XCTAssertEqual(controller.tickBoxes[.engine]?.title, "This window’s engine: WebKit")
        if let model = try modelName() {
            XCTAssertEqual(controller.tickBoxes[.mac]?.title, "Mac: \(model)")
        } else {
            XCTAssertEqual(controller.tickBoxes[.mac]?.title.hasPrefix("Mac: "), true)
        }
        XCTAssertEqual(controller.tickBoxes[.picture]?.title, "A picture of this window, with its tab names and every page it shows")
        XCTAssertEqual(controller.tickBoxes[.picture]?.state, .off)
        XCTAssertEqual(controller.tickBoxes[.picture]?.isEnabled, true, "the picture was made")
        XCTAssertFalse(controller.emailRows.isHidden)
        XCTAssertTrue(controller.accountRow.isHidden)
        XCTAssertEqual(serviceServer.requests.count, 0, "opening the window sends nothing")
        try save("write-first", controller)
        controller.cancelButton.performClick(nil)
        XCTAssertNil(FeedbackWindowController.current)
    }

    /// The first report proves the address with the emailed code and keeps the account in the library; the next one
    /// needs no code; Delete My Account deletes it at the service and forgets it here. Every request carries only the
    /// report: JSON, no cookie, and fixed User-Agent and Accept-Language headers in place of macOS's, which name Loon's
    /// build, the Darwin version and the Mac's languages.
    func testFirstReportProvesTheAddressThenNoCodeThenDeleteForgets() async throws {
        let controller = try await openFromHelp("Send Feedback…")
        XCTAssertEqual(controller.window?.title, "Send Feedback")
        controller.textView.string = "Show a clock in the sidebar."
        controller.emailField.stringValue = "sam@example.com"
        await controller.sendNow()
        XCTAssertEqual(controller.screen, .code)
        XCTAssertEqual(calls.map(\.path), ["/account/code"])
        XCTAssertEqual(controller.codeIntro.stringValue, "We sent a 6-digit code to sam@example.com. It works for 15 minutes.")
        try save("code", controller)

        controller.codeField.stringValue = service.codes["sam@example.com"] == "000000" ? "000001" : "000000"
        await controller.confirmNow()
        XCTAssertEqual(controller.codeErrorLabel.stringValue, "That code isn’t right. 4 tries left.")
        XCTAssertNil(browser.store.feedbackAccount)
        controller.codeField.stringValue = try XCTUnwrap(service.codes["sam@example.com"])
        await controller.confirmNow()
        XCTAssertEqual(controller.screen, .sent)
        let account = try XCTUnwrap(browser.store.feedbackAccount)
        XCTAssertEqual(account, FeedbackAccount(email: "sam@example.com", key: try XCTUnwrap(service.keys["sam@example.com"])))
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports[0]["kind"] as? String, "idea")
        XCTAssertEqual(reports[0]["text"] as? String, "Show a clock in the sidebar.")
        try save("sent", controller)
        controller.doneButton.performClick(nil)

        let again = try await openFromHelp("Report a Bug…")
        XCTAssertTrue(again.emailRows.isHidden, "no email box once the account is kept")
        XCTAssertFalse(again.accountRow.isHidden)
        XCTAssertEqual(again.sendingAsLabel.stringValue, "Sending as sam@example.com")
        try save("write-known", again)
        again.textView.string = "The checkout page stays blank after I press Pay."
        let before = calls.count
        await again.sendNow()
        XCTAssertEqual(calls.dropFirst(before).map(\.path), ["/report"], "no code the second time")
        XCTAssertEqual(again.screen, .sent)

        again.show(.write)
        again.deleteAccountButton.performClick(nil)
        XCTAssertEqual(again.screen, .delete)
        try save("delete", again)
        await again.deleteNow()
        XCTAssertNil(browser.store.feedbackAccount, "the library forgets the account")
        XCTAssertNil(service.keys["sam@example.com"], "the service was asked to delete it")
        XCTAssertEqual(again.screen, .write)
        XCTAssertFalse(again.emailRows.isHidden)

        let requests = serviceServer.requests
        XCTAssertEqual(requests.map(\.path), ["/account/code", "/account/confirm", "/account/confirm", "/report", "/report", "/account/delete"])
        for request in requests {
            XCTAssertEqual(request.method, "POST")
            XCTAssertEqual(request.headers["content-type"], "application/json")
            XCTAssertEqual(request.userAgent, "Loon")
            XCTAssertEqual(request.headers["accept-language"], "en")
            XCTAssertNil(request.cookie)
        }
    }

    /// A report that fails after the right code was typed must not ask for that used code again: the account is kept,
    /// so the window goes back to its first screen, now Sending as, and Send tries the report again.
    func testAReportThatFailsAfterTheCodeIsTriedAgainAsTheAccount() async throws {
        let controller = try await openFromHelp("Report a Bug…")
        controller.textView.string = "Tabs jump."
        controller.emailField.stringValue = "sam@example.com"
        await controller.sendNow()
        service.state.withLock { $0.limitedReports = 1 }
        controller.codeField.stringValue = try XCTUnwrap(service.codes["sam@example.com"])
        await controller.confirmNow()
        XCTAssertNotNil(browser.store.feedbackAccount)
        XCTAssertEqual(controller.screen, .write)
        XCTAssertFalse(controller.accountRow.isHidden, "Sending as")
        XCTAssertTrue(controller.errorLabel.stringValue.hasPrefix("Loon’s service takes no more today."))
        await controller.sendNow()
        XCTAssertEqual(controller.screen, .sent)
        XCTAssertEqual(calls.map(\.path), ["/account/code", "/account/confirm", "/report", "/report"])
    }

    /// A key the service no longer knows, after a delete or a proof on another Mac, is forgotten and a new code is sent.
    func testAKeyTheServiceForgotAsksForANewCode() async throws {
        try browser.store.setFeedbackAccount(FeedbackAccount(email: "lee@example.com", key: String(repeating: "ab", count: 32)))
        let controller = try await openFromHelp("Report a Bug…")
        controller.textView.string = "Tabs jump."
        await controller.sendNow()
        XCTAssertEqual(calls.map(\.path), ["/report", "/account/code"])
        XCTAssertNil(browser.store.feedbackAccount)
        XCTAssertEqual(controller.screen, .code)
    }

    /// Past a limit, the window says when to try again, in the person's own time.
    func testALimitSaysWhenToTryAgain() async throws {
        let until = Date(timeIntervalSince1970: 1_798_761_600) // 2027-01-01 00:00 UTC
        service.state.withLock { $0.limitedCodes = true }
        let controller = try await openFromHelp("Report a Bug…")
        controller.textView.string = "Tabs jump."
        controller.emailField.stringValue = "sam@example.com"
        await controller.sendNow()
        XCTAssertEqual(controller.errorLabel.stringValue,
                       "Loon’s service takes no more today. Try again after \(until.formatted(date: .omitted, time: .shortened)).")
        XCTAssertEqual(controller.screen, .write)
    }

    /// Choosing an item again shows a window for the page now in front, unless the open one holds unsent words.
    func testChoosingAnItemAgainOpensAFreshWindowUnlessWordsAreUnsent() async throws {
        try keepAccount("sam@example.com")
        let first = try await openFromHelp("Report a Bug…")
        first.textView.string = "Tabs jump."
        let kept = try await openFromHelp("Send Feedback…", over: "/page/other")
        XCTAssertTrue(kept === first, "unsent words keep the window")
        XCTAssertEqual(kept.kind, .idea)
        await kept.sendNow()
        XCTAssertEqual(kept.screen, .sent)

        let fresh = try await openFromHelp("Report a Bug…", over: "/page/other")
        XCTAssertFalse(fresh === first)
        XCTAssertEqual(fresh.screen, .write)
        XCTAssertEqual(try shown(.page, in: fresh), "This page’s address: \(server.url("/page/other").absoluteString)")
    }

    /// The page's address is shown whole however long it is, without pushing Send off the screen, and one longer than
    /// the service takes is refused in the window before anything is sent.
    func testALongAddressIsShownWholeAndOneTooLongIsRefusedFirst() async throws {
        try keepAccount("sam@example.com")
        let long = "/page/signin?state=" + String(repeating: "a1B2c3D4e5", count: 150)
        let controller = try await openFromHelp("Report a Bug…", over: long)
        XCTAssertEqual(try shown(.page, in: controller), "This page’s address: \(server.url(long).absoluteString)")
        let height = try XCTUnwrap(controller.window?.frame.height)
        XCTAssertLessThan(height, 760, "the window fits a 900-point screen with an address of 1,500 characters")
        try save("long-address", controller)
        controller.tickBoxes[.page]?.performClick(nil)
        controller.textView.string = "Sign-in loops."
        await controller.sendNow()
        XCTAssertEqual(controller.screen, .sent, "1,500 characters is within the service's 5,000")

        let tooLong = "/page/signin?state=" + String(repeating: "a1B2c3D4e5", count: 500)
        let again = try await openFromHelp("Report a Bug…", over: tooLong)
        again.tickBoxes[.page]?.performClick(nil)
        again.textView.string = "Sign-in loops."
        let before = calls.count
        await again.sendNow()
        XCTAssertEqual(again.errorLabel.stringValue,
                       "This page’s address is too long to send. Untick it, and copy the part that matters into your words.")
        XCTAssertEqual(calls.count, before, "nothing is sent")
    }

    /// The page's address is shown in full: for a short, a middle-length and a long address, the text is laid out no
    /// wider than the part of its field that shows, so no characters sit hidden past the edge or under the scroll bar.
    func testTheAddressIsLaidOutWithinWhatShows() async throws {
        for path in ["/page/a", "/page/middle?q=" + String(repeating: "m1N2", count: 18), "/page/signin?state=" + String(repeating: "a1B2c3D4e5", count: 150)] {
            let controller = try await openFromHelp("Report a Bug…", over: path)
            let view = controller.pageAddressView
            let scroll = try XCTUnwrap(view.enclosingScrollView)
            let manager = try XCTUnwrap(view.layoutManager), container = try XCTUnwrap(view.textContainer)
            manager.ensureLayout(for: container)
            let shows = scroll.contentView.bounds.width
            XCTAssertLessThanOrEqual(view.frame.width, shows + 0.5, "\(path.count) characters: the text view fits what shows")
            XCTAssertLessThanOrEqual(manager.usedRect(for: container).width, shows + 0.5, "\(path.count) characters: the lines fit what shows")
            XCTAssertEqual(scroll.contentView.bounds.minX, 0, "\(path.count) characters: scrolled to its start")
            controller.close()
        }
    }

    /// Rule: a report carries only the lines ticked in the window. Every one of the 64 sets of the six ticks is sent; the
    /// lines expected are read from what the window shows for each tick.
    func testAReportCarriesExactlyTheTickedLinesForEverySetOfTicks() async throws {
        try keepAccount("sam@example.com")
        let controller = try await openFromHelp("Report a Bug…")
        let lines = Feedback.Line.allCases
        XCTAssertEqual(Set(controller.tickBoxes.keys), Set(lines), "all six lines are offered over a page")
        for set in 0..<64 {
            for (at, line) in lines.enumerated() {
                let box = try XCTUnwrap(controller.tickBoxes[line])
                if (box.state == .on) != (set & (1 << at) != 0) { box.performClick(nil) }
            }
            controller.show(.write)
            controller.textView.string = "The checkout page stays blank after I press Pay."
            await controller.sendNow()
            let body = try XCTUnwrap(reports.last)
            let expected = try lines.enumerated().filter { $0.offset != 5 && set & (1 << $0.offset) != 0 }
                .map { try shown($0.element, in: controller) }
            XCTAssertEqual(body["lines"] as? [String], expected, "ticks \(set)")
            let picture = (body["picture"] as? String).flatMap { Data(base64Encoded: $0) }
            XCTAssertEqual(picture != nil, set & 32 != 0, "the picture goes only when ticked, ticks \(set)")
            if let picture {
                XCTAssertEqual(Array(picture.prefix(3)), [0xff, 0xd8, 0xff], "a JPEG")
                XCTAssertLessThanOrEqual(picture.count, 1024 * 1024)
            }
            XCTAssertEqual(Set(body.keys).subtracting(["picture"]), ["email", "key", "kind", "text", "lines"], "nothing else is sent")
        }
        XCTAssertEqual(reports.count, 64)
    }
}
