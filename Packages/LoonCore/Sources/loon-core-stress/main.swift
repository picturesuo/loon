// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Applies a seeded random command sequence to a store forever, printing
// "committed <n>" after each successful commit. The crash-durability test
// SIGKILLs it at an arbitrary point and replays the same sequence in memory.
//
// Usage: loon-core-stress <database-path> <seed>
import LoonCore
import LoonCoreTestSupport
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 3, let seed = UInt64(arguments[2]) else {
    FileHandle.standardError.write(Data("usage: loon-core-stress <database-path> <seed>\n".utf8))
    exit(2)
}

final class StepClock {
    var step = 0
}

let clock = StepClock()
let store: LoonStore
do {
    store = try LoonStore(url: URL(fileURLWithPath: arguments[1]), clock: { replayDate(step: clock.step) })
} catch {
    FileHandle.standardError.write(Data("open failed: \(error)\n".utf8))
    exit(1)
}

var rng = SeededGenerator(seed: seed)
var committed = 0
setvbuf(stdout, nil, _IONBF, 0)
while true {
    let command = randomCommand(in: store.state, using: &rng)
    if (try? store.perform(command)) != nil {
        committed += 1
        print("committed \(committed)")
    }
    clock.step += 1
}
