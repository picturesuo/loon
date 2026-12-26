// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore
import LoonRuntime
import Testing

/// The sidebar editing core, row by row (S1 to S20), then 500 seeded random event sequences checked against
/// invariants 1 to 5 of machine 5.
@Suite struct SidebarEditingCoreTests {
    typealias S = SidebarEditing
    let node = NodeID(UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!)
    let other = NodeID(UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!)

    func run(_ state: S, _ event: SidebarEditingEvent) -> (S, [SidebarEditingEffect]) { SidebarEditingCore.reduce(state, event) }

    // MARK: Rows

    @Test func s1AReloadDuringAnExpansionReportWaitsATurn() {
        let (next, effects) = run(S(reload: .reportingExpansion(deferred: false)), .reloadRequested)
        #expect(next.reload == .reportingExpansion(deferred: true))
        #expect(effects == [.deferRebuild])
    }

    @Test func s2AndS3OneWaitingRebuildIsEnough() {
        #expect(run(S(reload: .reportingExpansion(deferred: true)), .reloadRequested) == (S(reload: .reportingExpansion(deferred: true)), []))
        let renaming = S(rename: .editing(node, draft: "x"), reload: .deferredForRename)
        #expect(run(renaming, .reloadRequested) == (renaming, []))
    }

    @Test func s4AReloadUnderARenameWaitsForIt() {
        let (next, effects) = run(S(rename: .editing(node, draft: "Ha")), .reloadRequested)
        #expect(next.reload == .deferredForRename)
        #expect(next.rename == .editing(node, draft: "Ha"), "the draft stays")
        #expect(effects.isEmpty)
    }

    @Test func s5AnIdleReloadRebuilds() {
        #expect(run(S(), .reloadRequested) == (S(), [.rebuildOutline]))
    }

    @Test func s6AndS7Syncing() {
        let (syncing, none) = run(S(), .syncBegan)
        #expect(syncing.syncing && none.isEmpty)
        #expect(run(syncing, .syncEnded).0 == S())
    }

    @Test func s8ARenameBeginsWithTheTitle() {
        #expect(run(S(), .renameBegan(node, title: "Research")).0.rename == .editing(node, draft: "Research"))
        #expect(run(S(rename: .editing(other, draft: "o")), .renameBegan(node, title: "R")) == (S(rename: .editing(node, draft: "R")), []))
    }

    @Test func s9TypingChangesTheDraft() {
        #expect(run(S(rename: .editing(node, draft: "R")), .draftChanged("Re")).0.rename == .editing(node, draft: "Re"))
        #expect(run(S(), .draftChanged("Re")) == (S(), []), "no rename, nothing to change")
    }

    @Test func s10ReturnSavesTheDraftAndRunsTheWaitingRebuild() {
        #expect(run(S(rename: .editing(node, draft: "New")), .renameEnded(commit: true)) == (S(), [.commitRename(node, "New")]))
        let waited = run(S(rename: .editing(node, draft: "New"), reload: .deferredForRename), .renameEnded(commit: true))
        #expect(waited == (S(), [.commitRename(node, "New"), .rebuildOutline]))
    }

    @Test func s11EscapeSavesNothing() {
        #expect(run(S(rename: .editing(node, draft: "Never"), reload: .deferredForRename), .renameEnded(commit: false)) == (S(), [.rebuildOutline]))
        #expect(run(S(), .renameEnded(commit: true)) == (S(), []), "no rename, nothing to end")
    }

    @Test func s12ARemovedNodeEndsItsRenameWithoutSaving() {
        #expect(run(S(rename: .editing(node, draft: "Half"), reload: .deferredForRename), .nodeRemoved(node)) == (S(), [.rebuildOutline]))
        let renaming = S(rename: .editing(node, draft: "Half"))
        #expect(run(renaming, .nodeRemoved(other)) == (renaming, []), "another node's removal leaves it")
    }

    @Test func s13AndS14ExpansionReports() {
        let (reporting, _) = run(S(), .expansionReport(began: true))
        #expect(reporting.reload == .reportingExpansion(deferred: false))
        #expect(run(S(reload: .reportingExpansion(deferred: true)), .expansionReport(began: false)) == (S(), []))
        let waiting = S(rename: .editing(node, draft: "x"), reload: .deferredForRename)
        let (reportingUnderRename, asked) = run(waiting, .expansionReport(began: true))
        #expect(reportingUnderRename.reload == .reportingExpansion(deferred: true), "the report is the gate now")
        #expect(asked == [.deferRebuild], "and the waiting rebuild is asked for again a turn later")
        // The renamed node goes while the outline reports: nothing rebuilds inside the report.
        let (removed, effects) = run(reportingUnderRename, .nodeRemoved(node))
        #expect(removed.rename == .none)
        #expect(!effects.contains(.rebuildOutline))
    }

    @Test func s15ToS17TheDraggedWidthIsSavedOnce() {
        let (pending, start) = run(S(), .widthDragged(220))
        #expect(pending.pendingWidth == 220)
        #expect(start == [.startWidthTimer])
        #expect(run(pending, .widthTimerFired) == (S(), [.saveWidth(220)]))
        #expect(run(pending, .spaceWillChange) == (S(), [.saveWidth(220)]))
        #expect(run(S(), .widthTimerFired) == (S(), []))
        #expect(run(S(), .spaceWillChange) == (S(), []))
    }

    @Test func s18ToS20DropHints() {
        let (hinted, show) = run(S(), .dropValidated(hint: "Only tabs"))
        #expect(hinted.hint == "Only tabs" && show == [.showHint("Only tabs")])
        #expect(run(hinted, .dropValidated(hint: nil)) == (S(), [.clearHint]))
        #expect(run(hinted, .dragEnded) == (S(), [.clearHint]))
    }

    @Test func aRebuildAfterARenameDuringAReportWaitsForTheReport() {
        let state = S(rename: .editing(node, draft: "x"), reload: .reportingExpansion(deferred: false))
        let (next, effects) = run(state, .renameEnded(commit: false))
        #expect(next.reload == .reportingExpansion(deferred: true))
        #expect(effects == [.deferRebuild])
    }

    // MARK: Random sequences

    @Test("Invariants 1 to 5 hold for 500 seeded random sequences", arguments: Array(UInt64(1)...500))
    func randomSequences(seed: UInt64) {
        var random = SeededRandom(seed: seed)
        var state = S.initial
        var lastDrag: Double?
        var history: [String] = []
        let nodes = [node, other]
        for step in 0..<60 {
            let event: SidebarEditingEvent = switch random.next(15) {
            case 0, 1: .reloadRequested
            case 2: .syncBegan
            case 3: .syncEnded
            case 4: .renameBegan(nodes[random.next(2)], title: "T\(random.next(3))")
            case 5: .draftChanged("D\(random.next(4))")
            case 6: .renameEnded(commit: random.next(2) == 0)
            case 7: .nodeRemoved(nodes[random.next(2)])
            case 8: .expansionReport(began: random.next(2) == 0)
            case 9: .widthDragged(Double(180 + 10 * random.next(10)))
            case 10: .widthTimerFired
            case 11: .spaceWillChange
            case 12: .dropValidated(hint: random.next(3) == 0 ? nil : "H\(random.next(2))")
            default: .dragEnded
            }
            let (next, effects) = SidebarEditingCore.reduce(state, event)
            history.append("\(step): \(event) -> \(effects)")
            var failures: [String] = []
            // 1. A rename saves only on its end with commit, and saves the draft it had.
            for case .commitRename(let id, let text) in effects {
                guard case .renameEnded(commit: true) = event, case .editing(id, text) = state.rename else {
                    failures.append("commitRename(\(id), \(text)) from \(event) in \(state.rename)")
                    continue
                }
            }
            // 2. The width saved is the last one dragged.
            for case .saveWidth(let width) in effects where state.pendingWidth != width || lastDrag != width {
                failures.append("saveWidth(\(width)) with pending \(String(describing: state.pendingWidth))")
            }
            if case .widthDragged(let width) = event {
                lastDrag = width
                if next.pendingWidth != width { failures.append("the dragged width was not kept") }
            }
            // 3. After a drag ends, no hint.
            if case .dragEnded = event, next.hint != nil || effects != [.clearHint] { failures.append("hint after dragEnded") }
            // 4 and 5. No rebuild inside an expansion report, and none under a rename.
            if effects.contains(.rebuildOutline) {
                if case .reportingExpansion = next.reload { failures.append("rebuild inside an expansion report") }
                if next.renamingNode != nil { failures.append("rebuild under a rename") }
            }
            // A reload asked for under a rename is not lost: it waits for the rename.
            if case .reloadRequested = event, state.renamingNode != nil, state.reload == .idle, next.reload != .deferredForRename {
                failures.append("a reload under a rename was dropped")
            }
            if !failures.isEmpty {
                Issue.record("seed \(seed) step \(step): \(failures.joined(separator: "; "))\n\(history.suffix(10).joined(separator: "\n"))")
                return
            }
            state = next
        }
    }
}

extension SeededRandom {
    /// A number in 0..<bound.
    mutating func next(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
}
