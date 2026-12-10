// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

// The extension action core: machine 6 of docs/state-machines.md, one per profile, hosted by
// ExtensionCoordinator. It decides when the profile's toolbars rebuild (as each extension loads, D09)
// and which popup a close belongs to (D14). Extension ids are their raw strings.

public struct PopupToken: Hashable, Sendable {
    public let raw: UUID
    public init(_ raw: UUID) { self.raw = raw }
}

public struct ExtensionAction: Hashable, Sendable {
    public enum Load: Hashable, Sendable { case off, loading, loaded(problem: String?), uninstalling }
    /// The popup on screen and the popover holding it; the popover is nil in hidden runs.
    public struct Presented: Hashable, Sendable {
        public var popup: PopupToken
        public var popover: PopupToken?
        public init(popup: PopupToken, popover: PopupToken?) {
            self.popup = popup
            self.popover = popover
        }
    }
    public var loads: [String: Load]
    public var presented: Presented?

    public init(loads: [String: Load] = [:], presented: Presented? = nil) {
        self.loads = loads
        self.presented = presented
    }
}

public enum ExtensionActionEvent: Hashable, Sendable {
    case restoreBegan([String]), loaded(String, problem: String?), failed(String, String)
    case disabled(String), uninstallBegan(String), uninstalled(String)
    case actionChanged(String)
    case present(PopupToken, popover: PopupToken?), popoverClosed(PopupToken), dismiss
}

public enum ExtensionActionEffect: Hashable, Sendable {
    case rebuildToolbars          // every window of the profile
    case closePopup(PopupToken), closePopover(PopupToken)
}

public enum ExtensionActionCore {
    public static func reduce(_ state: ExtensionAction, _ event: ExtensionActionEvent) -> (ExtensionAction, [ExtensionActionEffect]) {
        var next = state
        switch event {
        case .restoreBegan(let ids):
            for id in ids where next.loads[id] != .uninstalling { next.loads[id] = .loading }
            return (next, [])
        case .loaded(let id, let problem):
            // A load that ends while its uninstall runs does not bring the extension back.
            if next.loads[id] != .uninstalling { next.loads[id] = .loaded(problem: problem) }
            return (next, [.rebuildToolbars])
        case .failed(let id, _):
            if next.loads[id] != .uninstalling { next.loads[id] = .off }
            return (next, [.rebuildToolbars])
        case .disabled(let id):
            next.loads[id] = .off
            return (next, [.rebuildToolbars])
        case .uninstallBegan(let id):
            next.loads[id] = .uninstalling
            return (next, [])
        case .uninstalled(let id):
            next.loads[id] = nil
            return (next, [.rebuildToolbars])
        case .actionChanged:
            return (state, [.rebuildToolbars])
        case .present(let popup, let popover):
            // The next popup closes the one on screen; that popover's late close notice is then not its own.
            var effects = close(state.presented)
            next.presented = ExtensionAction.Presented(popup: popup, popover: popover)
            if state.presented?.popup == popup { effects = [] }
            return (next, effects)
        case .popoverClosed(let popover):
            // Only the presented popup's own popover closes it (D14).
            guard let presented = state.presented, presented.popover == popover else { return (state, []) }
            next.presented = nil
            return (next, [.closePopup(presented.popup)])
        case .dismiss:
            guard let presented = state.presented else { return (state, []) }
            next.presented = nil
            return (next, close(presented))
        }
    }

    private static func close(_ presented: ExtensionAction.Presented?) -> [ExtensionActionEffect] {
        guard let presented else { return [] }
        return (presented.popover.map { [.closePopover($0)] } ?? []) + [.closePopup(presented.popup)]
    }
}
