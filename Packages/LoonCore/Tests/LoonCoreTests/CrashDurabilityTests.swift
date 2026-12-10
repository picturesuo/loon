// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import LoonCoreTestSupport
import Foundation
import Testing
@testable import LoonCore

private final class BundleMarker {}

@MainActor
@Suite struct CrashDurabilityTests {
    /// Runs `loon-core-stress` in a child process, SIGKILLs it mid-stream, and
    /// replays the same seeded commands in memory. The reopened file must hold
    /// exactly the last commit the child reported, or the one it committed but
    /// died before reporting: never a partial or older state.
    @Test func killedWriterLeavesTheLastCommittedState() throws {
        let helper = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent().appendingPathComponent("loon-core-stress")
        try #require(FileManager.default.isExecutableFile(atPath: helper.path), "missing \(helper.path)")
        let dir = try TempDirectory()
        LoonStore.closeAfterCreating(at: dir.database)
        var rng = SeededGenerator(seed: 99)

        for round in 0..<6 {
            let initial = try LoonStore.loadAndClose(dir.database)
            let seed = UInt64(1000 + round)
            let target = Int.random(in: 20...400, using: &rng)

            let process = Process()
            process.executableURL = helper
            process.arguments = [dir.database.path, String(seed)]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()

            var text = ""
            let deadline = Date().addingTimeInterval(60)
            while lastCommitted(text) < target, Date() < deadline {
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                text += String(decoding: chunk, as: UTF8.self)
            }
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            text += String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            #expect(process.terminationReason == .uncaughtSignal)
            let reported = lastCommitted(text)
            try #require(reported >= target, "round \(round): child reported only \(reported) commits")

            // Replay until one commit past the last reported one.
            var state = initial
            var replayRNG = SeededGenerator(seed: seed)
            var history = [state]
            var step = 0
            while history.count <= reported + 1 {
                let command = randomCommand(in: state, using: &replayRNG)
                if let result = try? state.applying([command], now: replayDate(step: step)) {
                    state = result.0
                    history.append(state)
                }
                step += 1
            }

            let recovered = try LoonStore.loadAndClose(dir.database)
            try recovered.validate()
            #expect(recovered == history[reported] || recovered == history[reported + 1],
                    "round \(round): recovered state is not commit \(reported) or \(reported + 1)")
        }
    }

    /// The last fully written report; a line cut off by the kill is ignored.
    private func lastCommitted(_ text: String) -> Int {
        let complete = text.hasSuffix("\n") ? text : String(text[..<(text.lastIndex(of: "\n") ?? text.startIndex)])
        return complete.split(separator: "\n").last.flatMap { Int($0.dropFirst("committed ".count)) } ?? 0
    }
}

extension LoonStore {
    static func closeAfterCreating(at url: URL) {
        (try? LoonStore(url: url))?.close()
    }

    static func loadAndClose(_ url: URL) throws -> BrowserState {
        let store = try LoonStore(url: url)
        defer { store.close() }
        return store.state
    }
}
