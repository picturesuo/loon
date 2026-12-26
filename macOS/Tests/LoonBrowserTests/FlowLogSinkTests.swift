// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import WebKit
import XCTest
@testable import LoonBrowser

/// The flow log's file sink and clock, and which navigation a "PageLoad" interval belongs to.
@MainActor
final class FlowLogSinkTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        try await super.setUp()
        directory = FileManager.default.temporaryDirectory.appending(path: "flow-log-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        FlowTrace.sink = nil
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    private func lines(_ file: URL) throws -> [String] {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    /// Two sinks on one file (two launches sharing LOON_FLOW_LOG) both append: neither overwrites the other's lines,
    /// nor what the file held before.
    func testSinksSharingAFileAppendWithoutOverwriting() throws {
        let file = directory.appending(path: "flow.ndjson")
        try Data("{\"earlier\":true}\n".utf8).write(to: file)
        FlowTrace.installFileSink(at: file)
        let first = try XCTUnwrap(FlowTrace.sink)
        FlowTrace.installFileSink(at: file)
        let second = try XCTUnwrap(FlowTrace.sink)
        FlowTrace.sink = nil
        func event(_ id: UInt64) -> FlowTrace.Event {
            FlowTrace.Event(name: "Probe", kind: .event, id: id, wallNanos: 1, uptimeNanos: 2)
        }
        first(event(1))
        second(event(2))
        first(event(3))
        let written = try lines(file)
        XCTAssertEqual(written.count, 4, "\(written)")
        XCTAssertEqual(written.first, "{\"earlier\":true}")
        XCTAssertEqual(written.dropFirst().compactMap { $0.contains("\"id\":") ? $0.components(separatedBy: "\"id\":")[1].prefix(1) : nil },
                       ["1", "2", "3"])
    }

    /// A path that is not a regular file (here a FIFO with no reader, which would block a plain open forever) is
    /// refused at once, and the browser runs without a flow log.
    func testANonRegularFileIsRefusedWithoutBlocking() throws {
        let fifo = directory.appending(path: "flow.fifo")
        XCTAssertEqual(mkfifo(fifo.path(percentEncoded: false), 0o600), 0)
        FlowTrace.installFileSink(at: fifo)
        XCTAssertNil(FlowTrace.sink)
    }

    /// A symbolic link is not followed: the log never writes into the file it points at.
    func testASymbolicLinkIsNotFollowed() throws {
        let target = directory.appending(path: "target.txt")
        try Data("keep\n".utf8).write(to: target)
        let link = directory.appending(path: "flow.ndjson")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        FlowTrace.installFileSink(at: link)
        FlowTrace.sink?(FlowTrace.Event(name: "Probe", kind: .event, id: 1, wallNanos: 1, uptimeNanos: 2))
        XCTAssertNil(FlowTrace.sink)
        XCTAssertEqual(try lines(target), ["keep"])
    }

    /// Durations are measured on a clock that stops while the Mac sleeps, the same as the system's uptime.
    func testTheClockExcludesSleep() {
        let systemUptime = UInt64(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
        let uptime = FlowTrace.uptimeNanos
        XCTAssertLessThan(uptime > systemUptime ? uptime - systemUptime : systemUptime - uptime, 1_000_000_000,
                          "the flow clock agrees with the system uptime, which leaves out sleep")
    }
}

/// Which navigation a "PageLoad" interval belongs to, driven through a real tab's navigation callbacks.
@MainActor
final class PageLoadIntervalTests: ShellTestCase {
    /// A navigation that was superseded can report its failure after the next one started; that must not end the
    /// next one's "PageLoad" interval.
    func testAStaleNavigationsCallbackDoesNotEndTheCurrentPageLoad() throws {
        var events: [FlowTrace.Event] = []
        FlowTrace.sink = { events.append($0) }
        defer { FlowTrace.sink = nil }
        let tab = try XCTUnwrap(window.selectedTab)
        let webView = WKWebView()
        // Stand-ins for WebKit's navigations. One made outside WebKit has no backing object and traps when freed, so
        // these are deliberately never freed.
        func navigation() -> WKNavigation { Unmanaged.passRetained(WKNavigation()).takeUnretainedValue() }
        let first = navigation(), second = navigation()
        tab.webView(webView, didStartProvisionalNavigation: first)
        tab.webView(webView, didStartProvisionalNavigation: second)
        tab.webView(webView, didFailProvisionalNavigation: first, withError: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
        tab.webView(webView, didFinish: second)
        let loads = events.filter { $0.name == "PageLoad" }
        XCTAssertEqual(loads.map(\.kind), [.begin, .end, .begin, .end], "\(loads)")
        XCTAssertEqual(loads.last?.value, 1, "the second load ends as finished, not as the first one's failure")
        XCTAssertEqual(loads[2].id, loads[3].id)
        XCTAssertLessThan(loads[0].id, 1_000_000, "a small process-local identifier, not one derived from the library")
    }
}
