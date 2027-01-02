// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// A drop or insertion point in the sidebar.
public struct Location: Hashable, Sendable {
    public var container: Container
    /// Destination folder; nil for the container root.
    public var parent: NodeID?
    /// Insertion index among the destination's current children, counting any
    /// nodes being moved, the way an AppKit outline view proposes a drop.
    /// nil appends at the end.
    public var index: Int?

    public init(_ container: Container, parent: NodeID? = nil, index: Int? = nil) {
        self.container = container
        self.parent = parent
        self.index = index
    }
}

/// A folder or tab for `Command.appendNodes`.
public struct NewNode: Hashable, Sendable {
    public enum Content: Hashable, Sendable {
        case folder(title: String)
        case tab(url: URL, title: String)
    }

    public var id: NodeID
    public var content: Content
    public var location: Location

    public init(id: NodeID = NodeID(), _ content: Content, at location: Location) {
        self.id = id
        self.content = content
        self.location = location
    }
}

/// Whether a move may carry nodes into a different profile.
public enum CrossProfileConsent: Hashable, Sendable {
    /// Refuse with `CoreError.crossProfileMoveNeedsConfirmation`.
    case reject
    /// The user saw the `CrossProfileNotice` and agreed.
    case confirmed
}

/// Every durable state change. The store applies one command, or a batch of
/// commands, as one atomic transaction.
public enum Command: Hashable, Sendable {
    case addBoost(Boost)
    case changeBoost(Boost)
    case switchBoost(UUID, enabled: Bool)
    case deleteBoost(UUID)

    // Profiles
    /// `engine` is fixed for the profile's life.
    case createProfile(id: ProfileID = ProfileID(), name: String, firstSpaceID: SpaceID = SpaceID(), firstSpaceName: String = Space.homeName,
                       engine: BrowserEngine = .webkit)
    case renameProfile(ProfileID, name: String)
    /// Moves a profile to `index` in the resulting order.
    case moveProfile(ProfileID, toIndex: Int)
    /// Refuses with `wouldDiscardKeptItems` when the profile holds kept tabs or
    /// apps unless `discardKeptItems` is true. The last profile cannot be deleted.
    case deleteProfile(ProfileID, discardKeptItems: Bool = false)
    /// Shows the profile's last selected space.
    case selectProfile(ProfileID)

    // Spaces
    case createSpace(id: SpaceID = SpaceID(), profileID: ProfileID, name: String, icon: String? = nil, settings: SpaceSettings = SpaceSettings(), index: Int? = nil)
    case renameSpace(SpaceID, name: String)
    case setSpaceIcon(SpaceID, icon: String?)
    /// Moves a space to `index` in its profile's resulting order.
    case moveSpace(SpaceID, toIndex: Int)
    case updateSpaceSettings(SpaceID, SpaceSettings)
    /// Temporary tabs are archived; the kept items, which are the profile's, stay. A
    /// profile's last space cannot be deleted.
    case deleteSpace(SpaceID)
    case selectSpace(SpaceID)

    // The sidebar, in every space (`SidebarLayout`)
    case setSidebarWidth(Double)
    case setCompactSidebar(Bool)
    case setHidesKeptItems(Bool)

    // Nodes
    case openTab(id: NodeID = NodeID(), url: URL, title: String = "", at: Location)
    case createFolder(id: NodeID = NodeID(), title: String, at: Location)
    /// Adds folders and tabs in list order, each at the end of its location (whose `index` must be
    /// nil): a container root, an existing folder or a folder added earlier in the list. The same
    /// as `createFolder` and `openTab` appending one by one, in one pass, for imports of many items.
    case appendNodes([NewNode])
    case addWebApp(id: NodeID = NodeID(), url: URL, title: String, displayMode: WebAppDisplayMode = .window, at: Location)
    /// Moves a temporary tab into a kept container (default: the end of its
    /// profile's kept root) and records its current URL as its home URL.
    case keepTab(NodeID, at: Location? = nil)
    /// Moves a kept tab or favorite to the top of a space's temporary list (default: the
    /// space showing it if only one does, otherwise the profile's last selected space).
    case unkeepTab(NodeID, into: SpaceID? = nil)
    /// Moves nodes (and folder contents) as a group to one location, in the given order.
    case move([NodeID], to: Location, crossProfile: CrossProfileConsent = .reject)
    case renameFolder(NodeID, title: String)
    case setCustomTitle(NodeID, String?)
    case setFolderExpanded(NodeID, Bool)
    /// Records the page a tab or app currently shows.
    case updatePage(NodeID, url: URL, title: String)
    /// Makes a kept tab's or app's current URL its home URL.
    case setHomeURL(NodeID, URL)
    case setDisplayMode(NodeID, WebAppDisplayMode)
    /// Focuses a tab or app: selects its space and stamps its activity time.
    case activate(NodeID)
    /// Closing a temporary tab archives it. Closing a kept tab or app keeps it
    /// and only reports `CommandEffects.unloadedTabs`.
    case closeTab(NodeID)
    /// Removes a node and its contents. Refuses with `wouldDiscardKeptItems`
    /// when that would remove kept tabs or apps unless `discardKeptItems` is true.
    case deleteNode(NodeID, discardKeptItems: Bool = false)
    /// Shows a top-level kept folder and everything in it only in one space of its profile, or in every space again
    /// (nil), at the place it always had. The space must pass `BrowserState.folderSpaceProblem(_:in:)`. The choice also
    /// ends, in the same transaction, when the space is deleted or the folder is deleted, ungrouped, put in another
    /// folder or moved to another profile, so no kept item is ever hidden everywhere.
    case setFolderSpace(NodeID, SpaceID?)
    /// Removes a folder, putting its children where it was.
    case ungroupFolder(NodeID)
    /// Recreates an archived tab with its original id (default: top of its
    /// space's temporary list). The location must be in the same profile.
    case restoreArchived(NodeID, at: Location? = nil)
    case deleteArchived([NodeID])
    /// Adds tabs closed in another browser to the archive, each with its own id, profile, space (one of that
    /// profile's, or nil), web address, title, date and reason, as if closed in Loon. An id already used by a
    /// node or an archive entry is refused. For importing another browser's closed tabs.
    case addArchiveEntries([ArchiveEntry])
    /// Archives temporary tabs idle past their space's interval, except each
    /// space's selected tab, the pages of its split view, and the nodes in
    /// `keeping` (what the shell has in use: what its windows show, and pages
    /// playing sound or using the camera or microphone). Nodes in `keeping` count
    /// as active now, so their idle time starts when they leave use.
    case archiveIdleTabs(keeping: Set<NodeID>)

    // Split view
    /// Gives a space its split view, replacing any it had, or ends it (nil). The pages must pass
    /// `BrowserState.splitViewProblem(_:in:)`. A split view also ends, in the same transaction,
    /// when one of its pages is closed, archived or deleted, leaves the space (another space or
    /// profile) or becomes a web app that opens in its own window; moves within the space keep it.
    case setSplitView(SpaceID, SplitView?)

    // Easels
    /// Adds an empty easel to a kept tree (root or folder). Easels never go in Tabs or Favorites, never
    /// join a split view and never move to another profile, whose folder would not hold their pictures.
    case createEasel(id: NodeID = NodeID(), title: String = "Easel", at: Location)
    /// Puts a new item on top of an easel's others.
    case addEaselItem(id: EaselItemID = EaselItemID(), easel: NodeID, content: EaselItemContent, frame: EaselFrame)
    /// Moves or resizes an item. The frame must be `EaselFrame.isValid`.
    case setEaselItemFrame(EaselItemID, EaselFrame)
    case setEaselNoteText(EaselItemID, String)
    /// Brings an item in front of the easel's others.
    case raiseEaselItem(EaselItemID)
    /// Removes items, reporting their picture files in `CommandEffects.removedEaselFiles`.
    case removeEaselItems([EaselItemID])
}

/// What a new easel item holds.
public enum EaselItemContent: Hashable, Sendable {
    case note(text: String)
    /// A picture; the shell writes its file (`EaselItem.fileName`) before adding it.
    case picture
    /// A picture of a page, with the page's address and title.
    case snapshot(url: URL?, title: String)
}

/// Easel picture files the shell must delete: one item's file, or the whole folder of an easel (`itemID` nil).
public struct EaselFiles: Hashable, Sendable {
    public var profileID: ProfileID
    public var easelID: NodeID
    public var itemID: EaselItemID?

    public init(profileID: ProfileID, easelID: NodeID, itemID: EaselItemID? = nil) {
        self.profileID = profileID
        self.easelID = easelID
        self.itemID = itemID
    }
}

/// What a cross-profile move does, for the confirmation the shell must show.
/// LoonCore never holds cookies or site data, so moved tabs open with the target
/// profile's website data: signed out of the source profile's sites. Their
/// saved session history is discarded because it can embed form data. URLs,
/// titles and folder structure move.
public struct CrossProfileNotice: Hashable, Sendable {
    public var sourceProfileIDs: [ProfileID]
    public var targetProfileID: ProfileID
    /// Tabs and apps that will reload in the target profile.
    public var affectedNodeIDs: [NodeID]
}

/// Kept content a deletion would remove.
public struct DiscardSummary: Hashable, Sendable {
    public var keptTabs: Int
    public var webApps: Int
    public var folders: Int
    public var easels: Int = 0
}

/// What the shell must do with live web views after a command.
public struct CommandEffects: Hashable, Sendable {
    /// Tabs and apps that no longer exist (deleted or archived): close their views.
    public var closedTabs: Set<NodeID> = []
    /// Kept tabs and apps the user closed: release their views, keep the rows.
    public var unloadedTabs: Set<NodeID> = []
    /// Tabs and apps now in another profile: recreate any view in the new data store.
    public var profileChanged: Set<NodeID> = []
    /// Profiles that were deleted: the shell may remove their website data stores.
    public var deletedProfiles: Set<ProfileID> = []
    /// Picture files of removed easels and easel items: the shell deletes them.
    public var removedEaselFiles: Set<EaselFiles> = []

    public init() {}

    mutating func merge(_ other: CommandEffects) {
        closedTabs.formUnion(other.closedTabs)
        unloadedTabs.formUnion(other.unloadedTabs)
        profileChanged.formUnion(other.profileChanged)
        deletedProfiles.formUnion(other.deletedProfiles)
        removedEaselFiles.formUnion(other.removedEaselFiles)
    }
}

public enum CoreError: Error, Hashable, Sendable {
    // Command validation. The state is unchanged when one of these is thrown.
    case notFound(String)
    case duplicateID(String)
    case invalidName
    case invalidSettings(String)
    case invalidLocation(String)
    case invalidOperation(String)
    case wouldCreateCycle
    case cannotDeleteLast(String)
    case wouldDiscardKeptItems(DiscardSummary)
    case crossProfileMoveNeedsConfirmation(CrossProfileNotice)

    // Storage.
    /// A loaded or computed state broke a structural invariant.
    case invalidState(String)
    /// The database was written by a newer Loon; its contents are left as they are.
    case schemaTooNew(found: Int, supported: Int)
    /// The file is a SQLite database that Loon did not create.
    case notALoonDatabase
    /// Another store instance holds this database.
    case storeLocked
    /// A library exists under more than one of Loon's names, current or earlier (paths given,
    /// earlier names first), so none was moved, merged or removed.
    case conflictingLibraries([String])
    /// Website data is under both the app's earlier bundle identifier and its current one (paths given, earlier
    /// first), so neither was moved, merged or removed.
    case conflictingAppData([String])
    /// A copy of the app under its earlier bundle identifier (given) is still running, so nothing was moved.
    case earlierAppRunning(String)
    /// The copy of the library an upgrade makes first (`LibraryBackup`) could not be written to `path`, so the
    /// library was not upgraded and is as it was.
    case backupFailed(path: String, reason: String)
    /// The library was opened as stored, since its folder takes no copy to upgrade it from, and at that schema takes
    /// no change. A writable open upgrades it.
    case libraryNotUpgraded
    /// An existing library could not be brought to this Loon's schema, for the reason given, and is as it was. The file
    /// itself reads fine: a damaged one, a full disk and the like are thrown as `database`.
    case upgradeFailed(String)
    /// There is no library to open, and the caller asked not to create one.
    case libraryMissing
    /// SQLite reported an error; any open transaction was rolled back.
    case database(code: Int32, message: String)
    /// The store was closed.
    case closed
}
