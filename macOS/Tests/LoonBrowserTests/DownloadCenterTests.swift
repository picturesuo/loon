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
/// writes and one that fails; and what WebKit's callbacks arriving after a cancel or a failure may still do.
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
