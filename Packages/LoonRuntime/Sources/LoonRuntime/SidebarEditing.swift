// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import LoonCore

// The sidebar editing core: machine 5 of docs/state-machines.md, one per window, hosted by
// SidebarViewController. It decides when the outline may be rebuilt (never while the outline reports an
// expansion it made itself, never under an inline rename), what a rename saves, which space a width drag is
// saved to, and when a drop hint goes. Rows S1 to S20 of the target table are cited at each branch; any
// event a state does not list leaves it unchanged and emits nothing.

public struct SidebarEditing: Hashable, Sendable {
    public enum Rename: Hashable, Sendable { case none, editing(NodeID, draft: String) }
    /// The reload gate. `reportingExpansion`: the outline is applying a disclosure change it reports; a rebuild
    /// then waits a turn (`deferred` says one is already queued). `deferredForRename`: a rebuild asked for
    /// under a rename runs when the rename ends.
    public enum Reload: Hashable, Sendable { case idle, reportingExpansion(deferred: Bool), deferredForRename }
    public struct PendingWidth: Hashable, Sendable {
        public var space: SpaceID
        public var width: Double
        public init(space: SpaceID, width: Double) {
            self.space = space
            self.width = width
        }
    }
    public var rename: Rename
    public var reload: Reload
    /// Set while the host itself changes the outline's rows, expansion or selection, so the outline's callbacks
    /// are not read as the person's actions.
    public var syncing: Bool
    public var pendingWidth: PendingWidth?
    public var hint: String?

    public init(rename: Rename = .none, reload: Reload = .idle, syncing: Bool = false,
                pendingWidth: PendingWidth? = nil, hint: String? = nil) {
        self.rename = rename
        self.reload = reload
        self.syncing = syncing
        self.pendingWidth = pendingWidth
        self.hint = hint
    }

    public static let initial = SidebarEditing()

    /// The node whose title is being edited inline.
    public var renamingNode: NodeID? {
        if case .editing(let id, _) = rename { id } else { nil }
    }
}

public enum SidebarEditingEvent: Hashable, Sendable {
    case reloadRequested
    case syncBegan, syncEnded
    case renameBegan(NodeID, title: String), draftChanged(String), renameEnded(commit: Bool), nodeRemoved(NodeID)
    case expansionReport(began: Bool)
    case widthDragged(SpaceID, Double), widthTimerFired, spaceWillChange
    case dropValidated(hint: String?), dragEnded
}

public enum SidebarEditingEffect: Hashable, Sendable {
    /// Rebuild the outline from the store now.
    case rebuildOutline
    /// Ask for the rebuild again on the next turn of the main queue.
    case deferRebuild
    case commitRename(NodeID, String)
    case startWidthTimer, saveWidth(SpaceID, Double)
    case showHint(String), clearHint
}

public enum SidebarEditingCore {
    /// A rebuild now, or, while the outline reports an expansion, once on the next turn.
    private static func rebuild(_ state: inout SidebarEditing) -> [SidebarEditingEffect] {
        switch state.reload {
        case .reportingExpansion(deferred: false):
            state.reload = .reportingExpansion(deferred: true)
            return [.deferRebuild]
        case .reportingExpansion(deferred: true):
            return []
        case .idle, .deferredForRename:
            return [.rebuildOutline]
        }
    }

    public static func reduce(_ state: SidebarEditing, _ event: SidebarEditingEvent) -> (SidebarEditing, [SidebarEditingEffect]) {
        var next = state
        switch event {
        case .reloadRequested:
            switch state.reload {
            case .reportingExpansion(deferred: false):
                // S1: rebuilding inside the outline's own report can crash AppKit; once, a turn later.
                next.reload = .reportingExpansion(deferred: true)
                return (next, [.deferRebuild])
            case .reportingExpansion(deferred: true), .deferredForRename:
                // S2, S3: one rebuild is already waiting.
                return (state, [])
            case .idle:
                if state.renamingNode != nil {
                    // S4: rebuilding would end the editor and save a half-typed draft (D07).
                    next.reload = .deferredForRename
                    return (next, [])
                }
                // S5.
                return (state, [.rebuildOutline])
            }

        case .syncBegan:
            next.syncing = true // S6
            return (next, [])
        case .syncEnded:
            next.syncing = false // S7
            return (next, [])

        case .renameBegan(let id, let title):
            // S8: a new rename replaces one in progress without saving it.
            next.rename = .editing(id, draft: title)
            return (next, [])
        case .draftChanged(let text):
            guard case .editing(let id, _) = state.rename else { return (state, []) }
            next.rename = .editing(id, draft: text) // S9
            return (next, [])
        case .renameEnded(let commit):
            guard case .editing(let id, let draft) = state.rename else { return (state, []) }
            next.rename = .none
            let waiting = state.reload == .deferredForRename
            if waiting { next.reload = .idle }
            if commit {
                // S10: Return or a click elsewhere saves the draft; a rebuild that waited runs after it.
                let effects: [SidebarEditingEffect] = [.commitRename(id, draft)] + (waiting ? rebuild(&next) : [])
                return (next, effects)
            }
            // S11: Escape restores the title the store has.
            let effects = rebuild(&next)
            return (next, effects)
        case .nodeRemoved(let id):
            guard state.renamingNode == id else { return (state, []) }
            // S12: the node is gone; its rename ends without saving, and the rebuild drops its row.
            next.rename = .none
            if state.reload == .deferredForRename { next.reload = .idle }
            let effects = rebuild(&next)
            return (next, effects)

        case .expansionReport(let began):
            if began {
                switch state.reload {
                case .idle:
                    next.reload = .reportingExpansion(deferred: false)
                    return (next, [])
                case .deferredForRename:
                    // S13: a rebuild waiting for a rename is asked for again on the next turn, so the report is
                    // the gate now and nothing rebuilds inside it (a removal included); under the rename it waits again.
                    next.reload = .reportingExpansion(deferred: true)
                    return (next, [.deferRebuild])
                case .reportingExpansion:
                    return (state, [])
                }
            }
            guard case .reportingExpansion = state.reload else { return (state, []) }
            // S14: a rebuild asked for meanwhile is already queued for the next turn (S1).
            next.reload = .idle
            return (next, [])

        case .widthDragged(let space, let width):
            // S15: the drag's own space and width, captured now (D08).
            next.pendingWidth = .init(space: space, width: width)
            return (next, [.startWidthTimer])
        case .widthTimerFired:
            guard let pending = state.pendingWidth else { return (state, []) }
            next.pendingWidth = nil // S16
            return (next, [.saveWidth(pending.space, pending.width)])
        case .spaceWillChange:
            guard let pending = state.pendingWidth else { return (state, []) }
            // S17: saved to its own space before another one shows (D08).
            next.pendingWidth = nil
            return (next, [.saveWidth(pending.space, pending.width)])

        case .dropValidated(let hint):
            next.hint = hint
            // S18, S19.
            return (next, [hint.map(SidebarEditingEffect.showHint) ?? .clearHint])
        case .dragEnded:
            // S20: every window hears the end of a drag, wherever it started (D13).
            next.hint = nil
            return (next, [.clearHint])
        }
    }
}
