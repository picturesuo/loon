// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Darwin
import Foundation
import os
import Synchronization

/// Measurement of the shell's main-thread flows: intervals and events emitted as signposts in the
/// Points of Interest category (so they show in Instruments), and, only when `sink` is set, also handed
/// to it as `Event`s. Without a sink each call costs just its signpost. Names are fixed interval names;
/// nothing here ever carries a page's address or title. An optional watchdog reports main-thread stalls.
@MainActor
public enum FlowTrace {
    public struct Event: Sendable, Equatable {
        public enum Kind: String, Sendable { case begin, end, event }

        public var name: String
        public var kind: Kind
        public var id: UInt64
        /// Nanoseconds since the Unix epoch.
        public var wallNanos: UInt64
        /// Nanoseconds on a monotonic clock (it stops while the Mac sleeps).
        public var uptimeNanos: UInt64
        /// For `.end`, the interval's length; for a "MainThreadStall" event, the stall's length.
        public var durationNanos: UInt64?
        public var value: Double?
    }

    /// An interval begun and not yet ended.
    public struct Interval {
        let name: StaticString
        let id: OSSignpostID
        let state: OSSignpostIntervalState
        /// The monotonic start, read only while a sink is set (0 otherwise).
        let startNanos: UInt64
    }

    static let signposter = OSSignposter(subsystem: "io.github.picturesuo.loon", category: .pointsOfInterest)
    private static var nextID: UInt64 = 1

    /// Receives every begin, end and event while set. Nil in normal runs.
    public static var sink: (@MainActor (Event) -> Void)?

    /// CLOCK_UPTIME_RAW stops while the Mac sleeps; CLOCK_MONOTONIC_RAW does not.
    nonisolated static var uptimeNanos: UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
    nonisolated static var wallNanos: UInt64 { clock_gettime_nsec_np(CLOCK_REALTIME) }

    public static func begin(_ name: StaticString, id: UInt64? = nil) -> Interval {
        let raw: UInt64
        if let id { raw = id } else {
            raw = nextID
            nextID = nextID == .max - 1 ? 1 : nextID + 1
        }
        let signpostID = OSSignpostID(raw)
        let state = signposter.beginInterval(name, id: signpostID)
        guard let sink else { return Interval(name: name, id: signpostID, state: state, startNanos: 0) }
        let start = uptimeNanos
        sink(Event(name: "\(name)", kind: .begin, id: raw, wallNanos: wallNanos, uptimeNanos: start))
        return Interval(name: name, id: signpostID, state: state, startNanos: start)
    }

    public static func end(_ interval: Interval, value: Double? = nil) {
        signposter.endInterval(interval.name, interval.state)
        guard let sink else { return }
        let now = uptimeNanos
        let duration = interval.startNanos == 0 || now < interval.startNanos ? nil : now - interval.startNanos
        sink(Event(name: "\(interval.name)", kind: .end, id: interval.id.rawValue, wallNanos: wallNanos, uptimeNanos: now,
                   durationNanos: duration, value: value))
    }

    public static func interval<T, Failure: Error>(_ name: StaticString, _ body: () throws(Failure) -> T) throws(Failure) -> T {
        let interval = begin(name)
        defer { end(interval) }
        return try body()
    }

    public static func event(_ name: StaticString, value: Double? = nil) {
        signposter.emitEvent(name)
        guard let sink else { return }
        sink(Event(name: "\(name)", kind: .event, id: 0, wallNanos: wallNanos, uptimeNanos: uptimeNanos, value: value))
    }

    // MARK: File sink

    /// Appends one compact JSON object per event, one per line, to `url`. Each line is its own write,
    /// so a process killed outright still leaves every earlier line. The file is opened in one step, for appending
    /// (several launches can share it), without following a symbolic link, and only if it is a regular file, so a
    /// FIFO or device never blocks the launch. A failed write ends the log instead of the browser.
    public static func installFileSink(at url: URL) {
        let descriptor = open(url.path(percentEncoded: false),
                              O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        var info = stat()
        guard descriptor >= 0, fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              fcntl(descriptor, F_SETFL, O_APPEND) == 0 else {
            if descriptor >= 0 { close(descriptor) }
            report("Loon: could not open the flow log (it must be a regular file)")
            return
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        sink = { event in
            do {
                try handle.write(contentsOf: Data((jsonLine(event) + "\n").utf8))
            } catch {
                sink = nil
                report("Loon: writing the flow log failed; it is off for this launch")
            }
        }
    }

    private static func report(_ message: String) {
        try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
    }

    static func jsonLine(_ event: Event) -> String {
        var name = ""
        for scalar in event.name.unicodeScalars {
            switch scalar {
            case "\"": name += "\\\""
            case "\\": name += "\\\\"
            case _ where scalar.value < 0x20: name += String(format: "\\u%04x", scalar.value)
            default: name.unicodeScalars.append(scalar)
            }
        }
        var line = "{\"name\":\"\(name)\",\"kind\":\"\(event.kind.rawValue)\",\"id\":\(event.id),"
            + "\"wall_ns\":\(event.wallNanos),\"uptime_ns\":\(event.uptimeNanos)"
        if let duration = event.durationNanos { line += ",\"duration_ns\":\(duration)" }
        if let value = event.value, value.isFinite { line += ",\"value\":\(value)" }
        return line + "}"
    }

    // MARK: Main-thread stall watchdog

    /// Stalls longer than one 60 Hz frame are reported.
    nonisolated static let stallThresholdNanos: UInt64 = 16_700_000
    private(set) static var watchdog: FlowWatchdog?

    /// Starts a background thread that, every 4 ms while no ping is waiting, sends a ping to the main
    /// queue and reports a "MainThreadStall" event, with the ping's latency as its duration, whenever
    /// the main thread took longer than a frame to answer. Off unless started.
    public static func startWatchdog() {
        guard watchdog == nil else { return }
        let dog = FlowWatchdog()
        watchdog = dog
        dog.start()
    }

    public static func stopWatchdog() {
        watchdog?.stop()
        watchdog = nil
    }

    static func noteStall(latencyNanos: UInt64) {
        signposter.emitEvent("MainThreadStall")
        guard let sink else { return }
        sink(Event(name: "MainThreadStall", kind: .event, id: 0, wallNanos: wallNanos, uptimeNanos: uptimeNanos,
                   durationNanos: latencyNanos))
    }
}

/// The watchdog's thread and its shared state, behind a lock.
final class FlowWatchdog: Sendable {
    private struct State {
        var running = true
        var pingOutstanding = false
    }

    private let state = Mutex(State())

    /// While true, the main thread has yet to answer a ping: a stall is reported from when that ping was sent.
    var isPingWaiting: Bool { state.withLock { $0.pingOutstanding } }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "Loon main-thread watchdog"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() { state.withLock { $0.running = false } }

    private func run() {
        while true {
            let send: Bool = state.withLock { state in
                guard state.running else { return false }
                if state.pingOutstanding { return false }
                state.pingOutstanding = true
                return true
            }
            if !state.withLock({ $0.running }) { return }
            if send {
                let sent = FlowTrace.uptimeNanos
                DispatchQueue.main.async { [self] in
                    let latency = FlowTrace.uptimeNanos &- sent
                    let running = state.withLock { state in
                        state.pingOutstanding = false
                        return state.running
                    }
                    guard running, latency > FlowTrace.stallThresholdNanos else { return }
                    MainActor.assumeIsolated { FlowTrace.noteStall(latencyNanos: latency) }
                }
            }
            usleep(4_000)
        }
    }
}
