// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonRuntime
import Testing

/// The downloads core, row by row (D1 to D12), then 500 seeded random event sequences: terminal phases absorb,
/// only a finished download has a destination, every cancel or failure that had a partial file deletes it, and a
/// destination asked for after the end is refused.
@Suite struct DownloadsCoreTests {
    let id = UUID(uuidString: "00000000-0000-0000-0000-0000000000D1")!
    let partial = URL(filePath: "/tmp/loon-downloads/.report.txt.loondownload")
    let final = URL(filePath: "/tmp/loon-downloads/report.txt")
    let at = Date(timeIntervalSince1970: 1_800_000_000)

    func item(_ phase: DownloadPhase, progress: Double = 0) -> DownloadItem { DownloadItem(id: id, phase: phase, progress: progress) }
    func run(_ state: DownloadItem, _ event: DownloadEvent) -> (DownloadItem, [DownloadEffect]) { DownloadsCore.reduce(state, event) }

    @Test func d1ALateDestinationRequestIsRefused() {
        for phase in [DownloadPhase.finished(final), .failed("x"), .cancelled] {
            let state = DownloadItem(id: id, phase: phase, progress: 0.5, endedAt: at)
            #expect(run(state, .destinationRequested(partial: partial)) == (state, [.answerDestination(nil)]))
        }
    }

    @Test func d2TerminalPhasesAbsorbEverythingElse() {
        for phase in [DownloadPhase.finished(final), .failed("x"), .cancelled] {
            let state = DownloadItem(id: id, phase: phase, progress: 0.5, endedAt: at)
            for event in [DownloadEvent.progress(0.9), .finished(destination: final, at: at), .failed("late", at: at), .cancel(at: at)] {
                #expect(run(state, event) == (state, []), "\(phase) absorbs \(event)")
            }
        }
    }

    @Test func d3TheFirstDestinationRequestIsTheWrite() {
        #expect(run(item(.adopted), .destinationRequested(partial: partial)) == (item(.writing(partial: partial)), [.answerDestination(partial), .changed]))
    }

    @Test func d4ASecondDestinationRequestIsRefused() {
        let writing = item(.writing(partial: partial))
        #expect(run(writing, .destinationRequested(partial: final)) == (writing, [.answerDestination(nil)]))
    }

    @Test func d5ProgressOnlyGrows() {
        let (half, changed) = run(item(.writing(partial: partial)), .progress(0.5))
        #expect(half.progress == 0.5 && changed == [.changed])
        #expect(run(half, .progress(0.25)) == (half, []), "a smaller fraction changes nothing")
        #expect(run(half, .progress(2)).0.progress == 1)
    }

    @Test func d6AFinishMovesAndQuarantinesThePartial() {
        let (done, effects) = run(item(.writing(partial: partial), progress: 0.7), .finished(destination: final, at: at))
        #expect(done == DownloadItem(id: id, phase: .finished(final), progress: 1, endedAt: at))
        #expect(effects == [.moveAndQuarantine(from: partial, to: final), .changed])
    }

    @Test func d7AFinishWithoutAFileIsAFailure() {
        let (failed, effects) = run(item(.adopted), .finished(destination: final, at: at))
        if case .failed = failed.phase {} else { Issue.record("\(failed.phase)") }
        #expect(effects == [.changed])
    }

    @Test func d8AndD9AFailureDeletesThePartial() {
        #expect(run(item(.adopted), .failed("Gone", at: at)) == (DownloadItem(id: id, phase: .failed("Gone"), endedAt: at), [.changed]))
        #expect(run(item(.writing(partial: partial)), .failed("Gone", at: at))
                == (DownloadItem(id: id, phase: .failed("Gone"), endedAt: at), [.deleteFile(partial), .changed]))
    }

    @Test func d10AndD11ACancelStopsWebKitAndDeletesThePartial() {
        #expect(run(item(.adopted), .cancel(at: at)) == (DownloadItem(id: id, phase: .cancelled, endedAt: at), [.cancelWebKit, .changed]))
        #expect(run(item(.writing(partial: partial)), .cancel(at: at))
                == (DownloadItem(id: id, phase: .cancelled, endedAt: at), [.cancelWebKit, .deleteFile(partial), .changed]))
    }

    @Test func theRowKeyFollowsThePhaseNotTheProgress() {
        let writing = item(.writing(partial: partial), progress: 0.2)
        let further = run(writing, .progress(0.6)).0
        #expect(DownloadsCore.rowKey(writing) == DownloadsCore.rowKey(further))
        let done = run(further, .finished(destination: final, at: at)).0
        #expect(DownloadsCore.rowKey(done) != DownloadsCore.rowKey(further), "the icon is rebuilt once the file is there")
    }

    @Test("Machine 7's invariants hold for 500 seeded random sequences", arguments: Array(UInt64(1)...500))
    func randomSequences(seed: UInt64) {
        var random = SeededRandom(seed: seed)
        var state = DownloadItem(id: id)
        var history: [String] = []
        let partials = [partial, URL(filePath: "/tmp/loon-downloads/.other.loondownload")]
        for step in 0..<30 {
            let event: DownloadEvent = switch random.next(6) {
            case 0, 1: .destinationRequested(partial: partials[random.next(2)])
            case 2: .progress(Double(random.next(11)) / 10)
            case 3: .finished(destination: final, at: at)
            case 4: .failed("F\(random.next(2))", at: at)
            default: .cancel(at: at)
            }
            let (next, effects) = DownloadsCore.reduce(state, event)
            history.append("\(step): \(event) -> \(effects)")
            var failures: [String] = []
            if state.phase.isTerminal {
                if next != state { failures.append("a terminal phase changed") }
                let expected: [DownloadEffect] = if case .destinationRequested = event { [.answerDestination(nil)] } else { [] }
                if effects != expected { failures.append("a terminal phase emitted \(effects)") }
            }
            switch next.phase {
            case .finished(let destination):
                if destination != final { failures.append("finished at the wrong place") }
            default:
                break
            }
            if case .writing(let file) = state.phase, next.phase == .cancelled || { if case .failed = next.phase { true } else { false } }() {
                if !effects.contains(.deleteFile(file)) { failures.append("the partial file of a cancel or failure was not deleted") }
            }
            for case .answerDestination(let url?) in effects where !(state.phase == .adopted) {
                failures.append("a destination \(url) answered outside adopted")
            }
            if !failures.isEmpty {
                Issue.record("seed \(seed) step \(step): \(failures.joined(separator: "; "))\n\(history.suffix(8).joined(separator: "\n"))")
                return
            }
            state = next
        }
    }
}
