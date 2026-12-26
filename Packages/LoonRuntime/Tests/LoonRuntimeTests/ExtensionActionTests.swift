// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonRuntime
import Testing

/// Machine 6's transition table (docs/state-machines.md), one test per row, and a seeded property test.
@Suite struct ExtensionActionTableTests {
    let p1 = PopupToken(UUID()), popover1 = PopupToken(UUID()), p2 = PopupToken(UUID()), popover2 = PopupToken(UUID())

    private func check(_ from: ExtensionAction, _ event: ExtensionActionEvent, _ expected: ExtensionAction,
                       _ effects: [ExtensionActionEffect], sourceLocation: SourceLocation = #_sourceLocation) {
        let (next, emitted) = ExtensionActionCore.reduce(from, event)
        #expect(next == expected, sourceLocation: sourceLocation)
        #expect(emitted == effects, sourceLocation: sourceLocation)
    }

    @Test("restoring, A registered: the toolbars rebuild at once (D09)") func fastExtensionLoads() {
        let restoring = ExtensionActionCore.reduce(ExtensionAction(), .restoreBegan(["a", "b"])).0
        #expect(restoring.loads == ["a": .loading, "b": .loading])
        check(restoring, .loaded("a", problem: nil), ExtensionAction(loads: ["a": .loaded(problem: nil), "b": .loading]),
              [.rebuildToolbars])
    }

    @Test("restoring, B times out: its state updates, A already shown (D09)") func slowExtensionTimesOut() {
        let from = ExtensionAction(loads: ["a": .loaded(problem: nil), "b": .loading])
        check(from, .loaded("b", problem: "did not start"),
              ExtensionAction(loads: ["a": .loaded(problem: nil), "b": .loaded(problem: "did not start")]), [.rebuildToolbars])
        check(from, .failed("b", "rejected"), ExtensionAction(loads: ["a": .loaded(problem: nil), "b": .off]), [.rebuildToolbars])
    }

    @Test("presented, another popover closes: ignored (D14)") func foreignPopoverClose() {
        let presented = ExtensionAction(presented: .init(popup: p1, popover: popover1))
        check(presented, .popoverClosed(PopupToken(UUID())), presented, [])
        check(presented, .popoverClosed(popover1), ExtensionAction(), [.closePopup(p1)])
        // A hidden run's popup has no popover: no popover's close is its own.
        let offscreen = ExtensionAction(presented: .init(popup: p1, popover: nil))
        check(offscreen, .popoverClosed(popover1), offscreen, [])
    }

    @Test("presented P1, present P2: P1 closes, and its popover's late close is a no-op") func nextPopup() {
        let presented = ExtensionAction(presented: .init(popup: p1, popover: popover1))
        let second = ExtensionAction(presented: .init(popup: p2, popover: popover2))
        check(presented, .present(p2, popover: popover2), second, [.closePopover(popover1), .closePopup(p1)])
        check(second, .popoverClosed(popover1), second, [])
    }

    @Test("dismiss closes the presented popup and its popover") func dismiss() {
        check(ExtensionAction(presented: .init(popup: p1, popover: popover1)), .dismiss, ExtensionAction(),
              [.closePopover(popover1), .closePopup(p1)])
        check(ExtensionAction(), .dismiss, ExtensionAction(), [])
    }

    @Test("uninstalling, enable's load ends: the extension stays uninstalling") func loadDuringUninstall() {
        let uninstalling = ExtensionActionCore.reduce(ExtensionAction(loads: ["a": .loaded(problem: nil)]), .uninstallBegan("a")).0
        #expect(uninstalling.loads["a"] == .uninstalling)
        check(uninstalling, .loaded("a", problem: nil), uninstalling, [.rebuildToolbars])
        check(uninstalling, .uninstalled("a"), ExtensionAction(), [.rebuildToolbars])
    }

    @Test("loading, disable: off") func disableWhileLoading() {
        check(ExtensionAction(loads: ["a": .loading]), .disabled("a"), ExtensionAction(loads: ["a": .off]), [.rebuildToolbars])
    }

    @Test("an action change rebuilds the toolbars") func actionChanged() {
        let state = ExtensionAction(loads: ["a": .loaded(problem: nil)])
        check(state, .actionChanged("a"), state, [.rebuildToolbars])
    }

    /// 500 seeded random sequences: at most one popup is presented; `closePopup(t)` is emitted only for the
    /// presented token, and only by its own popover's close, a dismiss, or the next present; every
    /// loaded, failed, disabled, uninstalled and actionChanged rebuilds the toolbars.
    @Test func propertiesHoldOverRandomSequences() {
        let ids = ["a", "b", "c"]
        for seed in UInt64(1)...500 {
            var random = SeededRandom(seed: seed)
            var state = ExtensionAction()
            var popups: [PopupToken] = [], popovers: [PopupToken] = []
            for step in 0..<60 {
                func pick<T>(_ values: [T]) -> T { values[Int.random(in: 0..<values.count, using: &random)] }
                let event: ExtensionActionEvent
                switch Int.random(in: 0..<10, using: &random) {
                case 0: event = .restoreBegan(ids.filter { _ in Bool.random(using: &random) })
                case 1: event = .loaded(pick(ids), problem: Bool.random(using: &random) ? nil : "problem")
                case 2: event = .failed(pick(ids), "failed")
                case 3: event = .disabled(pick(ids))
                case 4: event = Bool.random(using: &random) ? .uninstallBegan(pick(ids)) : .uninstalled(pick(ids))
                case 5: event = .actionChanged(pick(ids))
                case 6:
                    let popup = PopupToken(UUID()), popover = Bool.random(using: &random) ? PopupToken(UUID()) : nil
                    popups.append(popup)
                    if let popover { popovers.append(popover) }
                    event = .present(popup, popover: popover)
                case 7: event = .popoverClosed(popovers.isEmpty || Bool.random(using: &random) ? PopupToken(UUID()) : pick(popovers))
                case 8: event = .dismiss
                default: event = .popoverClosed(state.presented?.popover ?? PopupToken(UUID()))
                }
                let (next, effects) = ExtensionActionCore.reduce(state, event)
                let closed = effects.compactMap { if case .closePopup(let t) = $0 { t } else { nil } }
                #expect(closed.count <= 1, "seed \(seed) step \(step): one popup at a time")
                for token in closed {
                    #expect(token == state.presented?.popup, "seed \(seed) step \(step): \(event) closed a popup not presented")
                    switch event {
                    case .popoverClosed(let popover):
                        #expect(popover == state.presented?.popover, "seed \(seed) step \(step): another popover closed it")
                    case .dismiss, .present: break
                    default: Issue.record("seed \(seed) step \(step): \(event) closed a popup")
                    }
                    #expect(next.presented?.popup != token, "seed \(seed) step \(step): a closed popup stays presented")
                }
                switch event {
                case .loaded, .failed, .disabled, .uninstalled, .actionChanged:
                    #expect(effects.contains(.rebuildToolbars), "seed \(seed) step \(step): \(event) did not rebuild")
                default: break
                }
                state = next
            }
        }
    }
}
