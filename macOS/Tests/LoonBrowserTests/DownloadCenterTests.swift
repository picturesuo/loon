// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AppKit
import LoonCore
import WebKit
import XCTest
@testable import LoonBrowser

/// Downloads (machine 7 of docs/state-machines.md) through real `WKDownload`s from the fixture server, in a hidden
/// window: what an item, the folder and the panel show for a download that finishes, one cancelled while it
/// writes and one that fails; what WebKit's callbacks arriving after a cancel or a failure may still do; a file a
/// page sends to a hidden frame; and a quit while a download runs.
/// Finished files are quarantined through the recorder, never the system's database.
@MainActor
final class DownloadCenterTests: ShellTestCase {
    var downloads: DownloadCenter { browser.downloads }

    /// Files in the downloads folder, hidden partial files included.
    private func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: downloads.directory.path(percentEncoded: false))) ?? []).sorted()
    }

    private func partials() -> [String] { files().filter { $0.hasSuffix(".loondownload") } }

    /// Starts a download of `name` from a link in the selected tab, as a click on it does.
    @discardableResult
    private func startDownload(_ name: String, mode: String? = nil) async throws -> DownloadCenter.Item {
        let tab = try XCTUnwrap(window.selectedTab)
        let query = "name=\(name)" + (mode.map { "&mode=\($0)" } ?? "")
        try typeAddress(server.url("/file-link?\(query)").absoluteString)
        try await waitForLoad(tab, title: "File Link")
        try await click(elementID: "dl", in: tab)
        try await wait("the download adopted") { self.downloads.items.contains { $0.sourceURL?.query()?.contains(name) == true || $0.filename.hasPrefix(name) } }
        return try XCTUnwrap(downloads.items.last)
    }

    private func waitWriting(_ name: String, _ item: DownloadCenter.Item) async throws {
        try await wait("the download writing") {
            self.server.isHolding(name) && item.state == .inProgress
                && item.partialURL.map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) } == true
        }
    }

    // MARK: Characterization

    func testAFinishedDownloadIsSavedUnderItsNameAndListed() async throws {
        let item = try await startDownload("saved-report.txt")
        try await wait("finished") { item.state == .finished }
        let destination = try XCTUnwrap(item.destination)
        XCTAssertEqual(destination.lastPathComponent, "saved-report.txt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)))
        XCTAssertEqual(partials(), [], "no partial file is left")
        XCTAssertNil(item.partialURL)
        XCTAssertEqual(item.progress, 1)
        XCTAssertNotNil(item.endedAt)
        XCTAssertEqual(shelfRows(), ["saved-report.txt|Just now"])
        checkFinishedDownloadsWereRecorded()
    }

    func testADownloadCancelledWhileWritingLeavesNothing() async throws {
        let name = "cancelled-report.txt"
        let item = try await startDownload(name, mode: "slow")
        try await waitWriting(name, item)
        let partial = try XCTUnwrap(item.partialURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial.path(percentEncoded: false)), "WebKit is writing the partial file")
        downloads.cancel(item)
        XCTAssertEqual(item.state, .cancelled)
        XCTAssertNil(item.destination)
        XCTAssertNotNil(item.endedAt)
        // WebKit stops writing only once its own cancel completes; what it leaves goes then.
        try await wait("the partial file gone", timeout: 3) { self.partials().isEmpty }
        XCTAssertEqual(shelfRows(), ["\(name)|Cancelled"])
        server.release(name)
    }

    /// A download started under the same name right after a cancel keeps its file when the cancelled one's
    /// cleanup runs.
    func testACancelsCleanupLeavesTheNextDownloadsFileAlone() async throws {
        let name = "same-name.txt"
        let first = try await startDownload(name, mode: "slow")
        try await waitWriting(name, first)
        let firstPartial = try XCTUnwrap(first.partialURL)
        downloads.cancel(first)
        server.release(name)
        try await startDownload(name, mode: "slow")
        try await wait("a second download adopted") { self.downloads.items.count == 2 }
        let second = downloads.items[1]
        try await wait("the second download writing") { second.state == .inProgress && second.partialURL != nil }
        let secondPartial = try XCTUnwrap(second.partialURL)
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(FileManager.default.fileExists(atPath: secondPartial.path(percentEncoded: false)),
                      "the second download's file is still there (same path as the first's: \(secondPartial == firstPartial))")
        downloads.cancel(second)
        server.release(name)
    }

    func testAFailedDownloadLeavesNothing() async throws {
        let name = "broken-report.txt"
        let item = try await startDownload(name, mode: "broken")
        try await wait("failed", timeout: 30) { if case .failed = item.state { true } else { false } }
        XCTAssertNil(item.destination)
        XCTAssertEqual(partials(), [], "the partial file goes with the failure")
        XCTAssertTrue(shelfRows().first?.hasPrefix("\(name)|Failed: ") ?? false, "\(shelfRows())")
    }

    // MARK: A file sent to a hidden frame

    /// The ask: in a WebKit profile, a download started in a hidden frame works. A site's Export button points a
    /// hidden frame at the file; the file is saved and listed, and the page that asked stays.
    func testAnAttachmentSentToAHiddenFrameIsDownloaded() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/frame-export?/file?name=exported.csv").absoluteString)
        try await waitForLoad(tab, title: "Frame Export")
        try await click(elementID: "export", in: tab)
        try await wait("the download adopted") { !self.downloads.items.isEmpty }
        let item = try XCTUnwrap(downloads.items.first)
        try await wait("finished") { item.state == .finished }
        XCTAssertEqual(item.destination?.lastPathComponent, "exported.csv")
        XCTAssertEqual(partials(), [])
        XCTAssertEqual(shelfRows(), ["exported.csv|Just now"])
        XCTAssertEqual(tab.title, "Frame Export", "the page that asked stays")
        XCTAssertEqual(temporaryNodes.map(\.id), [tab.nodeID], "and so does its tab")
        try await saveScreenshot("frame-export")
    }

    /// The same ask, for a file a frame gets with no attachment header: bytes no page can show are a download
    /// in a frame as they are in the tab itself.
    func testBytesNoPageCanShowSentToAHiddenFrameAreDownloaded() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/frame-export?/raw/export.bin").absoluteString)
        try await waitForLoad(tab, title: "Frame Export")
        try await click(elementID: "export", in: tab)
        try await wait("the download adopted") { !self.downloads.items.isEmpty }
        let item = try XCTUnwrap(downloads.items.first)
        try await wait("finished") { item.state == .finished }
        XCTAssertEqual(item.destination?.lastPathComponent, "export.bin")
        XCTAssertEqual(tab.title, "Frame Export", "the page that asked stays")
    }

    /// The same ask, its other side: a hidden frame gives a person only the files they asked for. An error, a 204 and
    /// an empty answer that a server labels as bytes save and list nothing, beside an export that does.
    func testAnswersThatAreNoFileSaveNothingFromAHiddenFrame() async throws {
        let tab = try XCTUnwrap(window.selectedTab)
        try typeAddress(server.url("/frame-export?/file?name=exported.csv").absoluteString)
        try await waitForLoad(tab, title: "Frame Export")
        let answers = ["error", "none", "empty"]
        _ = try await js("""
            for (const answer of \(answers)) {
              const frame = document.createElement('iframe')
              frame.hidden = true
              frame.src = '/raw/' + answer + '?' + answer
              document.body.append(frame)
            }
            """, in: tab)
        try await wait("the three frames answered") {
            answers.allSatisfy { answer in self.server.requests.contains { $0.path.hasPrefix("/raw/\(answer)") } }
        }
        try await click(elementID: "export", in: tab)
        try await wait("the export finished") { self.downloads.items.contains { $0.filename == "exported.csv" && $0.state == .finished } }
        XCTAssertEqual(downloads.items.map(\.filename), ["exported.csv"])
        XCTAssertEqual(files(), ["exported.csv"])
    }

    // MARK: Quitting

    private func appDelegate() -> AppDelegate {
        let delegate = AppDelegate(options: LaunchOptions.defaults(home: dataDirectory))
        delegate.browser = browser
        return delegate
    }

    /// The ask: quitting while a download runs asks first. Answered Cancel, Loon stays open and the download goes
    /// on to finish; with nothing running, quitting asks nothing.
    func testQuittingWhileADownloadRunsAsksFirstAndCancelLetsItFinish() async throws {
        let name = "quit-kept.txt"
        let item = try await startDownload(name, mode: "slow")
        try await waitWriting(name, item)
        let delegate = appDelegate()
        var replies: [Bool] = []
        delegate.replyToTerminate = { replies.append($0) }
        browser.confirmationHandler = { _ in false }
        let asked = browser.confirmationsAsked.count

        XCTAssertEqual(delegate.applicationShouldTerminate(NSApp), .terminateCancel)
        XCTAssertEqual(browser.confirmationsAsked.count, asked + 1)
        let question = try XCTUnwrap(browser.confirmationsAsked.last)
        XCTAssertEqual(question, Confirmation(
            kind: .quitDuringDownloads, title: "Quit and stop the download?",
            message: "“quit-kept.txt” is still downloading. If you quit now, it stops and the file is not saved.",
            confirmTitle: "Quit", isDestructive: false))
        let alert = question.alert()
        alert.window.appearance = NSAppearance(named: .aqua)
        alert.layout()
        try saveViewScreenshot("quit-question", view: try XCTUnwrap(alert.window.contentView))
        // Several at once are counted, not named.
        let several = Confirmation.quit(stopping: ["a.zip", "b.zip", "c.zip"])
        XCTAssertEqual(several.title, "Quit and stop 3 downloads?")
        XCTAssertEqual(several.message, "3 files are still downloading. If you quit now, they stop and the files are not saved.")
        XCTAssertEqual(item.state, .inProgress, "the download goes on")

        server.release(name)
        try await wait("finished") { item.state == .finished }
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApp), .terminateLater)
        XCTAssertEqual(browser.confirmationsAsked.count, asked + 1, "with nothing running, quitting asks nothing")
        XCTAssertEqual(replies, [], "the quit waits for the sign-ins alone")
        try await wait("Loon to let the quit go on") { !replies.isEmpty }
        XCTAssertEqual(replies, [true])
    }

    /// The ask: quitting anyway cancels the downloads cleanly, with no hidden part-file left in the folder. Loon
    /// has AppKit wait, and lets the quit go on only once WebKit has stopped writing and what it left is removed.
    func testQuittingAnywayCancelsEveryDownloadAndLeavesNoPartFile() async throws {
        let names = ["quit-one.txt", "quit-two.txt"]
        var items: [DownloadCenter.Item] = []
        for name in names {
            let item = try await startDownload(name, mode: "slow")
            try await waitWriting(name, item)
            items.append(item)
        }
        XCTAssertEqual(partials(), [".quit-one.txt.loondownload", ".quit-two.txt.loondownload"])
        let delegate = appDelegate()
        var replies: [Bool] = []
        delegate.replyToTerminate = { replies.append($0) }
        browser.confirmationHandler = { $0.kind == .quitDuringDownloads }

        XCTAssertEqual(delegate.applicationShouldTerminate(NSApp), .terminateLater)
        XCTAssertEqual(items.map(\.state), [.cancelled, .cancelled])
        XCTAssertEqual(replies, [], "the quit waits for WebKit to stop writing")
        // Sooner than `cancelAll` gives up waiting, so it is WebKit's answer that lets the quit go on.
        try await wait("Loon to let the quit go on", timeout: 3) { !replies.isEmpty }
        XCTAssertEqual(replies, [true])
        XCTAssertEqual(files(), [], "by then nothing of either download is left in the folder")
    }

    /// The asks together: a quit keeps the sign-ins and stops the downloads, and goes on only once both are done.
    func testAQuitDoesNotGoOnWhenOnlyTheSignInsAreDone() async throws {
        let name = "quit-both.txt"
        let item = try await startDownload(name, mode: "slow")
        try await waitWriting(name, item)
        let delegate = appDelegate()
        var replies: [Bool] = []
        delegate.replyToTerminate = { replies.append($0) }
        browser.confirmationHandler = { $0.kind == .quitDuringDownloads }
        // Stopped, WebKit's network process answers neither, so the sign-ins give up after their second.
        let store = window.context.profile.dataStore
        let networkProcess = try XCTUnwrap(store.value(forKey: "_networkProcessIdentifier") as? pid_t)
        XCTAssertGreaterThan(networkProcess, 0)
        XCTAssertEqual(kill(networkProcess, SIGSTOP), 0)
        defer { kill(networkProcess, SIGCONT) }

        XCTAssertEqual(delegate.applicationShouldTerminate(NSApp), .terminateLater)
        // Asked for after the quit's own, so it gives up after it too.
        var laterSignInsDone = false
        XCTAssertTrue(browser.keepSignIns { laterSignInsDone = true })
        try await wait("the sign-ins to give up", timeout: 3) { laterSignInsDone }
        XCTAssertEqual(replies, [], "the download has not stopped yet")
        kill(networkProcess, SIGCONT)
        try await wait("Loon to let the quit go on", timeout: 3) { !replies.isEmpty }
        XCTAssertEqual(replies, [true])
        XCTAssertEqual(files(), [], "the download stopped and left nothing")
    }

    // MARK: Late callbacks (suspected 4 and 9 of the doc)

    private func response(for item: DownloadCenter.Item) -> URLResponse {
        URLResponse(url: item.sourceURL ?? server.url("/file"), mimeType: "text/plain", expectedContentLength: 16, textEncodingName: nil)
    }

    /// WebKit asks where to write after the person cancelled: the answer is no, and nothing changes.
    func testALateDestinationRequestAfterACancelIsRefused() async throws {
        let name = "late-ask.txt"
        let item = try await startDownload(name, mode: "slow")
        try await waitWriting(name, item)
        downloads.cancel(item)
        let answer = await downloads.download(try XCTUnwrap(item.webKitDownload), decideDestinationUsing: response(for: item), suggestedFilename: "late-ask-again.txt")
        XCTAssertNil(answer, "no file is offered to a cancelled download")
        XCTAssertEqual(item.state, .cancelled)
        XCTAssertNil(item.partialURL)
        XCTAssertNil(item.destination)
        server.release(name)
    }

    /// WebKit reports the download finished after the person cancelled it (and after it asked where to write):
    /// the item stays cancelled and no file is saved.
    func testALateFinishAfterACancelSavesNothing() async throws {
        let name = "late-finish.txt"
        let item = try await startDownload(name, mode: "slow")
        try await waitWriting(name, item)
        downloads.cancel(item)
        if let partial = await downloads.download(try XCTUnwrap(item.webKitDownload), decideDestinationUsing: response(for: item), suggestedFilename: name) {
            // What WebKit would write there.
            try Data("late bytes".utf8).write(to: partial)
        }
        downloads.downloadDidFinish(try XCTUnwrap(item.webKitDownload))
        XCTAssertEqual(item.state, .cancelled, "a late finish does not undo the cancel")
        XCTAssertNil(item.destination)
        XCTAssertFalse(files().contains(name), "no file is saved under its name")
        // WebKit stops writing only once its own cancel completes; what it leaves goes then.
        try await wait("no partial file left", timeout: 3) { self.partials().isEmpty }
        server.release(name)
    }

    /// After a cancel or a failure, whatever WebKit still does leaves no partial file in the folder.
    func testNoPartialFileOutlivesACancelOrAFailure() async throws {
        let name = "outlive.txt"
        let item = try await startDownload(name, mode: "slow")
        try await waitWriting(name, item)
        downloads.cancel(item)
        server.release(name)
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(partials(), [], "nothing left after the cancel")
        let broken = try await startDownload("outlive-broken.txt", mode: "broken")
        try await wait("failed", timeout: 30) { if case .failed = broken.state { true } else { false } }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(partials(), [], "nothing left after the failure")
        // A late request for a destination after the failure.
        if let partial = await downloads.download(try XCTUnwrap(broken.webKitDownload), decideDestinationUsing: response(for: broken), suggestedFilename: "x") {
            try Data("late".utf8).write(to: partial)
        }
        XCTAssertEqual(partials(), [], "nothing is offered to write after the failure")
    }
}

/// The ask: quitting anyway leaves no hidden part-file, however many downloads run. So the quit goes on once, and
/// only when every cancelled download has stopped or the wait for them ran out.
@MainActor
final class DownloadStopsTests: XCTestCase {
    private enum Event: CaseIterable { case began, ended, quit, ranOut }

    /// Every order of up to 9 events in which a download ends only after it began and one quit waits.
    func testTheQuitGoesOnOnceAndOnlyWhenNothingIsStillStopping() {
        var orders = 0
        func check(_ order: [Event], stopping: Int, asked: Bool, released: Bool) {
            if asked { orders += 1 }
            let stops = DownloadStops()
            var quits = 0
            for event in order {
                switch event {
                case .began: stops.began()
                case .ended: stops.ended()
                case .quit: stops.wait { quits += 1 }
                case .ranOut: stops.goOn()
                }
            }
            XCTAssertEqual(quits, released ? 1 : 0, "\(order)")
            guard order.count < 9 else { return }
            for event in Event.allCases {
                let left = stopping + (event == .began ? 1 : event == .ended ? -1 : 0)
                guard left >= 0, !(event == .quit && asked) else { continue }
                let waiting = asked || event == .quit
                check(order + [event], stopping: left, asked: waiting,
                      released: released || waiting && (left == 0 || event == .ranOut))
            }
        }
        check([], stopping: 0, asked: false, released: false)
        XCTAssertGreaterThan(orders, 10_000)
    }
}
