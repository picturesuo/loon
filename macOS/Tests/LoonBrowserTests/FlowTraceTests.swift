// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import XCTest
@testable import LoonBrowser

/// FlowTrace's intervals, events, file sink and main-thread stall watchdog, without a browser.
@MainActor
final class FlowTraceTests: XCTestCase {
    private var events: [FlowTrace.Event] = []

    override func setUp() async throws {
        try await super.setUp()
        events = []
        FlowTrace.sink = { [weak self] event in self?.events.append(event) }
    }

    override func tearDown() async throws {
        FlowTrace.stopWatchdog()
        FlowTrace.sink = nil
        try await super.tearDown()
    }

    private struct Failure: Error {}

    func testAnIntervalEmitsABeginThenAnEndWithTheSameIDAndADuration() {
        let interval = FlowTrace.begin("TestInterval")
        Thread.sleep(forTimeInterval: 0.005)
        FlowTrace.end(interval, value: 7)
        XCTAssertEqual(events.map(\.kind), [.begin, .end])
        XCTAssertEqual(events.map(\.name), ["TestInterval", "TestInterval"])
        XCTAssertEqual(events[0].id, events[1].id)
        XCTAssertNotEqual(events[0].id, 0)
        XCTAssertNil(events[0].durationNanos)
        XCTAssertGreaterThanOrEqual(events[1].durationNanos ?? 0, 5_000_000)
        XCTAssertEqual(events[1].value, 7)
        XCTAssertGreaterThanOrEqual(events[1].uptimeNanos, events[0].uptimeNanos)
        XCTAssertGreaterThan(events[0].wallNanos, 1_600_000_000 * 1_000_000_000)

        let fixed = FlowTrace.begin("TestInterval", id: 42)
        FlowTrace.end(fixed)
        XCTAssertEqual(events.suffix(2).map(\.id), [42, 42])
    }

    func testNestedIntervalsEndInsideOut() {
        let outer = FlowTrace.begin("Outer")
        let inner = FlowTrace.begin("Inner")
        FlowTrace.end(inner)
        FlowTrace.end(outer)
        XCTAssertEqual(events.map { "\($0.kind) \($0.name)" }, ["begin Outer", "begin Inner", "end Inner", "end Outer"])
        XCTAssertNotEqual(events[0].id, events[1].id, "each interval has its own identifier")
        XCTAssertEqual(events[0].id, events[3].id)
        XCTAssertEqual(events[1].id, events[2].id)
        XCTAssertGreaterThanOrEqual(events[3].durationNanos ?? 0, events[2].durationNanos ?? .max)
    }

    func testIntervalReturnsTheBodysValueAndEndsOnThrow() {
        let value = FlowTrace.interval("Body") { 41 + 1 }
        XCTAssertEqual(value, 42)
        XCTAssertEqual(events.map(\.kind), [.begin, .end])
        events = []
        XCTAssertThrowsError(try FlowTrace.interval("Throwing") { () throws -> Int in throw Failure() })
        XCTAssertEqual(events.map { "\($0.kind) \($0.name)" }, ["begin Throwing", "end Throwing"])
        XCTAssertNotNil(events.last?.durationNanos)
    }

    func testWithoutASinkNothingIsReportedAndNothingBreaks() {
        FlowTrace.sink = nil
        let interval = FlowTrace.begin("Unobserved")
        FlowTrace.event("UnobservedEvent")
        XCTAssertEqual(FlowTrace.interval("UnobservedBody") { "ok" }, "ok")
        FlowTrace.end(interval)
        XCTAssertTrue(events.isEmpty)
        // A sink set between a begin and its end reports the end without a duration.
        let late = FlowTrace.begin("Late")
        FlowTrace.sink = { [weak self] event in self?.events.append(event) }
        FlowTrace.end(late)
        XCTAssertEqual(events.map(\.kind), [.end])
        XCTAssertNil(events.first?.durationNanos)
    }

    func testTheFileSinkWritesOneParseableJSONObjectPerLine() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "loon-flowtrace-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "flow.jsonl")
        FlowTrace.installFileSink(at: file)
        FlowTrace.event("Launch.main")
        let interval = FlowTrace.begin("WindowOpen")
        FlowTrace.end(interval, value: 1.5)
        FlowTrace.sink = nil

        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        let objects = try lines.map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
        XCTAssertEqual(objects.map { $0["name"] as? String }, ["Launch.main", "WindowOpen", "WindowOpen"])
        XCTAssertEqual(objects.map { $0["kind"] as? String }, ["event", "begin", "end"])
        XCTAssertNotNil(objects[2]["duration_ns"] as? NSNumber)
        XCTAssertEqual(objects[2]["value"] as? Double, 1.5)
        XCTAssertEqual((objects[1]["id"] as? NSNumber)?.uint64Value, (objects[2]["id"] as? NSNumber)?.uint64Value)
        for object in objects {
            XCTAssertNotNil(object["wall_ns"] as? NSNumber)
            XCTAssertNotNil(object["uptime_ns"] as? NSNumber)
        }
    }

    private var stalls: [FlowTrace.Event] { events.filter { $0.name == "MainThreadStall" } }

    /// Keeps the main thread busy, as a long synchronous piece of work would.
    private func blockMainThread(seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

    /// Lets the main queue run whatever is waiting on it, for at least `milliseconds`.
    private func idle(milliseconds: Int) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in DispatchQueue.main.async { done.resume() } }
    }

    func testTheWatchdogReportsABlockedMainThreadAndNothingWhileIdle() async throws {
        FlowTrace.startWatchdog()
        // The watchdog's thread starts and sends its first ping.
        try await idle(milliseconds: 50)
        // On a busy Mac even an idle main thread can wait longer than a frame for a processor, and that is a stall.
        // A watchdog that reports pings answered in time does so in every one of these windows.
        for _ in 0..<5 {
            events = []
            try await idle(milliseconds: 150)
            if stalls.isEmpty { break }
        }
        XCTAssertEqual(stalls.map(\.durationNanos), [], "no stall while the main thread is idle")

        events = []
        // A stall is reported from the watchdog's ping, which a busy Mac can hold back for tens of milliseconds, so
        // the block is timed once a ping waits. The watchdog pings every 4 ms; one that skips 50 such pauses fails.
        for _ in 0..<50 where FlowTrace.watchdog?.isPingWaiting != true { blockMainThread(seconds: 0.004) }
        let start = FlowTrace.uptimeNanos
        blockMainThread(seconds: 0.08)
        let blocked = FlowTrace.uptimeNanos - start
        try await idle(milliseconds: 30)
        XCTAssertGreaterThanOrEqual(stalls.count, 1, "the blocked main thread was reported")
        let longest = stalls.compactMap(\.durationNanos).max() ?? 0
        XCTAssertGreaterThanOrEqual(longest, blocked, "the stall lasted at least as long as the block")
        XCTAssertLessThan(longest, 2_000_000_000)

        FlowTrace.stopWatchdog()
        try await idle(milliseconds: 20)
        events = []
        blockMainThread(seconds: 0.05)
        try await idle(milliseconds: 30)
        XCTAssertEqual(stalls.count, 0, "a stopped watchdog reports nothing")
    }
}
