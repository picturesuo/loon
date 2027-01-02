# LoonCore

`Packages/LoonCore` is the durable, engine-independent product state of Loon:
profiles, spaces, nested folders, kept and temporary tabs, web-app entries,
favorites, the temporary-tab archive and per-space customization. It is a
standalone Swift package (macOS 15+, Swift 6) that links only system libraries:
SQLite, CryptoKit for the Arc and bookmarks imports' stable IDs, and
CommonCrypto to decrypt the sign-ins an Arc import brings
([import.md](import.md)). It never imports WebKit and never holds web views or
site data; `ArcSignIns` reads Arc's cookies and hands them to the app, which
sets them in WebKit.

```sh
cd Packages/LoonCore
swift build
swift test
```

The Loon app ([macos.md](macos.md)) keeps its library in one `LoonStore`, renders spaces, folders,
kept and temporary tabs from `BrowserState`, and makes every change, including drags, through
`Command`s.

## Model

- **Profile** - the only boundary for website data. The shell uses
  `ProfileID.rawValue` as the identifier of the profile's persistent website
  data store. Each profile has at least one space, and remembers its last
  selected space. Its `engine`, WebKit or Chromium, is chosen when it is made
  and never changes; a profile from before engines is WebKit's.
- **Space** - a view inside a profile with a name, an icon (emoji or symbol
  name) and `SpaceSettings`: accent and tint colors and the idle interval
  after which temporary tabs are archived, counted from when each was last
  selected or last in a sweep's `keeping` set, the pages the host has in use. The
  accent is the space's color; how the sidebar is tinted with it depends on the
  library's one `SidebarGlass` setting and strength
  (`shownTint(under:strength:)`): Neutral draws no tint; Tinted draws the accent's
  hue at the library's strength once one is saved, otherwise at the strength of
  the space's own tint (its alpha) or 0.18 when it has none. A gray accent draws
  gray. The tint's own color, which earlier builds drew, is kept as saved and no
  longer drawn. `SpaceSettings`' default tint is hue 232
  (`RGBAColor(sidebarHue:)`) at strength 0; the macOS New Space command and the
  Arc and bookmarks imports store the space's accent color at strength 0 instead.
- **Node** - a folder, tab, web app or easel in one `Container`:
  - `.kept(profile)`: the kept tree all of a profile's spaces share. Folders nest without limit.
    A top-level folder can show in one of the spaces only (`BrowserState.folderSpaces`), with
    everything in it. `onlySpace(of:)` names the one space that shows a node, nil for every
    space, and `isVisible(_:in:)` is the one rule every list and search reads.
  - `.temporary(space)`: the space's flat list of temporary tabs.
  - `.favorites(profile)`: tabs and web apps shared by all of a profile's spaces.

  The macOS app shows no easels and sends none of the easel commands
  ([macos.md](macos.md#using-loon)). The model, the commands and the tables stay
  so that a library that holds easels loads and saves them unchanged.
- **EaselItem** - a note, picture or tab snapshot on an easel, with its frame
  (`EaselFrame`: top-left origin and size in points, each side 48 to 8000, the
  origin 0 to 100 000) and its stacking `position`, dense from 0 at the back.
  A note keeps its text; a snapshot keeps the page's address (without
  credentials) and title. The pixels of pictures and snapshots are not in the
  library: the shell keeps them as files named by the item id
  (`EaselItem.fileName`).
- **ArchiveEntry** - a closed or expired temporary tab. Restoring it recreates
  the tab with its original id.
- **SplitView** - two to four of a space's tabs or web apps shown together, in
  reading order (`members`): two or three side by side, four in two rows of two
  (`rows`). Each page has a share of its row's width (`widths`, each row adding up
  to 1; 0.2 to 0.8 with two to a row, 0.1 to 0.8 with three) and, with four, the
  top row a share of the height (`topShare`, 0.2 to 0.8). `leading`, `trailing`
  and `leadingFraction` name the two pages and the left one's share of a
  two-page split. A space has at most one. Which page has the keyboard is the
  space's `selectedNodeID` when it is one of them; selecting another page leaves
  the split in place for later.

Every entity has a stable UUID. A tab keeps its id when it is kept, unkept,
moved, archived and restored. Sibling order is a dense `position` index,
rewritten inside the same transaction as the move. `BrowserState` keeps the ids of each
container's and folder's children in an index it updates with every node it writes, so
`children(of:parent:)` and `childIDs(of:parent:)` read one group instead of every node of the library.

## Commands and the store

`LoonStore` is a `@MainActor` `@Observable` class that owns one SQLite file, or, made with
`LoonStore.inMemory()` for a private window, an SQLite database that lives only in memory and has
no file or lock.
`perform(_:)` takes a `Command`, or an array of commands applied as one atomic
batch. It validates them against the current `BrowserState` and writes the
resulting row differences in one transaction. Only after the commit does it
publish the new `state`. A refused command throws `CoreError` and changes
nothing. `perform` returns `CommandEffects`, which tells the shell which live
views to close, unload or recreate.

Every write to a node or archive entry records its id, so a commit checks the
invariants and compares rows only where its commands wrote: a tab switch no
longer checks and compares every node of the library. Rows it did not write can
only break through a profile, space or folder they name, so removing one of
those, moving a space to another profile, or changing a folder's kind or
container checks the whole library again.

`state` itself is not observed: an observed property compares its old and new
values at every set, which for `state` was every node of the library on each
commit. Whoever keeps something made from the library reads one of three
counters instead. `stateRevision` moves with every commit. `structureRevision`
moves only with a commit that gave the library other rows: a node added,
removed, moved or of another kind, a folder opened or closed, the kept items
hidden or shown, a folder kept to one space or shown in all again, or a split
view made, changed or ended. `revision(ofSpace:)`
moves only with a commit after which a window showing that space draws
something else: the space's tabs or split view, its profile's kept items or
favorites, or what every window shows, such as a space's name. The store works
these out from the rows the commit wrote. In the macOS shell the launcher and
the address field search one reading of the library for each `stateRevision`,
the sidebar checks its rows against the library only once `structureRevision`
has moved, and a command redraws the window it was given in and each window
whose space's revision moved since it was drawn. `lastCommitChanged` says whether the last commit
gave the library another state, worked out from the rows it wrote rather than by comparing the whole library.
`nodesPlacedOtherwise(sinceStructure:)` names the nodes whose place in the sidebar changed since a given
`structureRevision` among its last 64, or nil when a change reaches every row, so the sidebar can update only those rows.

The rules the store enforces:

- **Cycles are rejected.** Moving a folder into itself or a descendant throws
  `wouldCreateCycle`.
- **Kept items are never silently destroyed.** Closing a kept tab or web app
  only unloads it. Deleting a folder or profile that holds kept tabs or
  apps throws `wouldDiscardKeptItems` unless the caller passes
  `discardKeptItems: true`. `KeptDeletion` gives the batch that deletes a kept
  item with its kept tabs moved to the archive first, so only web apps and
  easels need that consent, and the batch that undoes it. `ungroupFolder` removes a folder but keeps its
  contents. Deleting a space archives its temporary tabs and leaves the kept
  items, which belong to the profile. The last profile, and
  a profile's last space, cannot be deleted.
- **Cross-profile moves need consent.** Moving nodes into another profile throws
  `crossProfileMoveNeedsConfirmation(CrossProfileNotice)` unless the caller
  passes `crossProfile: .confirmed`. URLs, titles and folder structure move.
  Site data never moves, because LoonCore never has it. The saved session state
  is discarded, because it lists what was browsed in the profile the node leaves. `crossProfileNotice(moving:to:)`
  previews the notice for drag feedback.
- **Session state is opaque.** `setSessionState(_:for:)` stores an engine blob,
  such as WebKit's `interactionState`, per tab. The store does not interpret it.
- **Form text is taken out before that.** WebKit's state holds what was typed in a page's fields, the body of
  each sent form, passwords included, and the page's `history.state`. The app saves it only through
  `SavedPageHistory.withoutFormText(_:)`, which keeps every entry's addresses, title, frames, scroll and zoom and
  drops those three. It returns nil for a state it cannot read to the end, which is then not saved.
- **Form text an older build stored is removed by the step to schema 8**, which runs the saved histories through
  the same function and deletes those it cannot read. It changes no other table. A `meta` row,
  `freed_pages_hold_form_text`, then stays until the store has vacuumed the file and emptied the write-ahead log,
  so an interrupted clean-up runs again at the next open.
- **Stored URLs carry no credentials.** A `user:password@` prefix is stripped
  (`URL.removingUserInfo`) from every page URL the store keeps - `openTab`,
  `appendNodes`, `addWebApp`, `updatePage` and `setHomeURL` - and from URLs read
  back out of an older library. Everything else in the URL is kept byte for byte.
- **Credentials an older build stored are removed when the library opens.** Once a
  library has loaded cleanly, any `nodes.url`, `nodes.home_url` or `archive.url`
  value that Foundation parses as having a user or password is rewritten without
  it, in one transaction, and nothing else changes; values such as `data:` payloads
  are left as stored. A refused library is never written. A write that fails (a
  read-only file, a full disk) is rolled back and tried again at the next open. The
  old bytes can stay in SQLite's free pages and write-ahead log until SQLite reuses
  them, so this is not secure erasure, and backups, Loon's own copies in `Backups`
  among them (see Persistence), keep what they copied.
- **An easel lives only in a profile's kept tree.** It goes at the top or in a
  folder, never in Tabs or Favorites, never in a split view, and never into
  another profile (its pictures live in its profile's folder). Closing one is
  refused: it has no page. It counts as kept work, so deleting it, or a folder,
  or profile that holds one, needs `discardKeptItems: true`
  (`DiscardSummary.easels`). Removing an item, an easel or anything holding one
  reports the picture files to delete in `CommandEffects.removedEaselFiles`;
  the store never touches files.
- **A deleted profile's data removal is recorded.** Deleting a profile adds it to
  `pendingProfileRemovals` in the same transaction, as a `meta` row holding only
  the profile id and the time, so the schema is unchanged. The shell removes the
  profile's website and extension data and then calls
  `completeProfileRemoval(_:)`, which retires that one record. Until then the id
  cannot be used for a new profile, and a file whose record names a present
  profile is refused (`invalidState`).

- **A split view only holds pages its space shows.** `setSplitView(_:_:)` gives
  a space its split, replacing any it had, or ends it with nil. Its two to four
  pages must be different tabs or web apps the space shows (its temporary tabs
  and its profile's kept items and favorites), no web app that opens in its own window, and
  its shares in range (`BrowserState.splitViewProblem(_:in:)` says why one is
  refused). A page closed (a kept page too), archived, deleted, moved to another
  space's tabs or another profile, or set to open in its own window leaves its split in the same
  transaction: the others stay (one of four leaving makes three sharing the width
  equally; from three, the two left keep their shares relative to each other),
  and a split left with one page ends, as does one whose space or profile is
  deleted. Moves within the space keep a page in. Restoring a closed page does not
  bring it back into its split. Idle archiving spares every page of a split,
  since the ones beside the focused page are on screen too.
- **A kept item always shows in at least one space of its profile.**
  `setFolderSpace(_:_:)` shows a top-level kept folder in one space only, or in
  every space again with nil. It changes no node, so the folder has its old
  place back. `folderSpaceProblem(_:in:)` says why a choice is refused
  (`invalidState`): not a folder, not at the top of a kept tree, or a space of
  another profile. The choice ends in the same transaction when its space is
  deleted or the folder is deleted, ungrouped, put in another folder or moved to
  another profile. A selection or split of another space that held one of its
  pages lets go of it, as when a tab moves to another space.
- **Page zoom is remembered per profile and site.** `setPageZoom(_:forSite:in:)`
  keeps the zoom a person chose for a site (`PageZoom.site(of:)`: an HTTP(S)
  origin, never a path, query or user name) in a `meta` row keyed by profile
  and site, so it needs no schema change of its own.
  Actual size removes the row, and deleting a profile removes its rows in the
  same transaction. A row that does not name a present profile, a well-formed
  site and a zoom in `PageZoom.range` is ignored and left as it is.
- **Camera and microphone answers are remembered per profile and site.**
  `setSitePermission(_:for:onSite:in:)` keeps Allow or Block for a
  `SiteCapability` (camera or microphone) on a site (`PageZoom.site(of:)`) in a
  `meta` row keyed by profile, capability and site, so it needs no schema change
  of its own; Ask, the default, removes the row. Deleting a profile removes its
  rows in the same transaction. A row that does not name a present profile, a
  known capability, a well-formed site and Allow or Block is ignored and left as
  it is.
- **Sidebar glass is one setting for the library.** `setSidebarGlass(_:)` keeps
  Neutral or Tinted in the `meta` row `sidebar_glass`, so it needs no schema
  change of its own and builds that do not know the row ignore it; it rewrites no
  space beyond the one-time clearing below. A new library starts Neutral. A library without the row (one an earlier build saved)
  opens Neutral, and once it has loaded cleanly every space whose tint strength
  is exactly 0.12, the default those builds gave every space, gets strength 0
  with its hue kept, in the same transaction that writes the row, so it happens
  once: a 0.12 chosen later stays. Any other strength is kept. A read-only file
  at the current schema opens as stored, in Neutral, and is adopted at the next
  writable open. A value
  this build does not know reads as Neutral and is left as it is.
  `setSidebarStrength(_:)` keeps the library's one strength (`sidebarStrength`),
  changed in macOS Edit Space or the sidebar look editor, as the alpha of the four numbers in
  the `meta` row `sidebar_tint`; the color before it, which earlier builds drew in
  every space, stays as it was saved and is not drawn. It rewrites no space
  either. A new library is created with Neutral
  in `sidebar_glass` and hue 232 at 0.18 in `sidebar_tint`, in the migration
  transaction that writes its first profile and space. A
  library without the row (one an earlier build saved), or with a value this
  build cannot read, has no strength of its own and draws each space at that
  space's until one is chosen; `setSidebarGlass(_:strength:)` saves the first one
  with the glass in one transaction.
- **The launcher highlight is one `meta` row.** `setLauncherHighlight(_:)` keeps the color the macOS launcher fills
  its chosen row with (`launcherHighlight`), as four numbers in the `meta` row `launcher_highlight`, and `nil` deletes
  the row so each space's accent is used again. It refuses a color that is out of range or not opaque. It needs no
  schema change; a library without the row, or with a value this build cannot read, uses each space's accent.
- **The default browser offer is answered once per library.** `endDefaultBrowserOffer()` writes the
  `meta` row `default_browser_offer`, and `defaultBrowserOfferEnded` reads it, so the macOS shell's
  sidebar offer to make Loon the default browser is not made again. It needs no schema change, and
  builds that do not know the row ignore it.
- **A new library is offered the starter set once.** The migration that creates a library writes the `meta` row
  `starter_set` as `due`, in the creation transaction, so a library opened from disk or made by an earlier build is
  never offered it. `endStarterSetOffer(workSettings:)` ends the offer: on a library that still has one profile, one
  space and nothing kept or in favorites (`StarterSet.fits`), it adds the six favorites, the Work space and the two
  folders and, in the same transaction, replaces the row with a JSON record of what it added; otherwise it writes
  `skipped`. `StarterSet.removal(of:from:)` names the recorded items still as they were added (same title, never
  activated, a folder still empty and expanded, a favorite at the same address, in the same order among the others)
  and the Work space while it is unchanged, empty and has no folder kept to it; an import deletes those and its
  `ArcSidebarImport.Undo` puts them back at their places. Builds that do not know the row ignore it.
- **The open windows are one `meta` row.** `setOpenWindows(_:)` keeps the shell's open browser windows,
  front to back, each with its space, the tab, web app or easel it showed and its frame (`WindowPlacement`),
  in the `meta` row `open_windows`, so the next launch reopens them; `openWindows` reads them. The row is
  written `v1` followed by one `<space id>,<selected id or nothing>,<x>,<y>,<width>,<height>` per window
  (numbers in their shortest round-trip form), and no windows remove it. A space that is not in the library
  or a frame without a positive, finite size is refused, leaving the row as it was; a window whose space is
  deleted later stays in the row for the shell to skip. A malformed window is skipped and a value in another
  form reads as no windows and is left as it is. It needs no schema change, and builds that do not know the
  row ignore it.
- **Visited sites live in the `site_visits` table** (schema 3) for site
  completion: one row per profile and site (`SiteMemory.site(of:)`, the same
  HTTP(S) origin as page zoom) with its visit count, typed visit count and last
  visit. The row's profile is a foreign key, so a commit that deletes a profile
  but keeps its sites is refused. Schema 3 only adds the table; builds from
  before it refuse the upgraded library as too new (`schemaTooNew`). A schema 2
  library that cannot be written opens as stored at schema 2, unchanged, with
  `keepsSiteMemory` false: it completes no site and records no visit until a
  writable open upgrades it.
  `recordSiteVisit(to:typed:in:)` counts a committed top-level page, holding
  each count at its largest value instead of overflowing; when a profile passes
  `SiteMemory.capacity` (500) sites, the least recently visited is removed in
  the same transaction. `clearSiteVisits(in:)` removes one profile's rows and
  writes the time of the clear to the `meta` row
  `site_suggestions_cleared:<profile id>`, as does `clearBrowsingData` with site
  suggestions at any range; deleting a profile removes its rows and that row in
  the same transaction.
  `oftenPages(in:)`, and `HistoryReader.oftenPages` off the main thread, read
  the profile's pages from `history_visits` visited at least three times since
  the later of 90 days ago and that clear, leaving out what
  `OftenPages.isNeverSuggested` names; `historyRemovals(in:)` changes with each
  removal from the profile's History or suggestions, so pages read before it are
  not offered again. A row whose
  site is not a plain site is ignored and left as it is.
  `SiteMemory.completion(for:among:)` picks the site for the typed text. Text
  that already reads as a whole address completes nothing, so the shell opens it
  as typed; a leading `www.` counts as a label, so `www.you` is a whole address.
  Otherwise what was typed decides before visit counts: a bare name (no dot or
  colon) goes to its remembered `.com` site (or its `www.` alias) first, so
  `youtube` keeps `youtube.com` over any busier host of that name; then a site
  whose address is exactly the text (`https://docs/` for `docs`); then one whose
  shown form is (`https://www.docs/`); then a site whose name (the part before
  the first dot or colon, after any `www.`) it is, one label after the name
  before more; then any site it is the start of. A local host typed whole
  completes only to its own stored host and ports. Within a step the most
  visited site wins, typed visits counting twice, then the most recent.

- **History lives in the `history_visits` table** (schema 4): one row per visit
  with its profile, address (`History.address(of:)`: an HTTP(S) page with a
  host, without user name or password), title, time and a folded copy of title
  and address for search, indexed by (profile, time). The profile is a foreign
  key, so deleting a profile removes its visits first in the same transaction.
  Schema 4 only adds the table and its index; builds from before it refuse the
  upgraded library as too new (`schemaTooNew`). A schema 3 (or 2) library that
  cannot be written opens as stored with `keepsHistory` false: it records and
  lists no visits until a writable open upgrades it. History is never loaded
  into memory: `historyVisits(in:matching:limit:)` reads it on the calling
  thread and `makeHistoryReader()` gives a `HistoryReader` with its own
  read-only connection and queue, so the shell searches off the main thread.
  `recordHistoryVisit(to:title:in:)` adds a visit, or, when the profile loaded
  the same address within `History.repeatWindow` (30 minutes), moves that visit
  to now; `updateHistoryTitle(_:for:in:)` retitles the latest visit to an
  address; `deleteHistoryVisit(_:in:)` removes one; and
  `clearHistory(_:in:calendar:)` removes the last hour, today, today and
  yesterday (from midnight in the calendar's time zone) or everything, where
  `.all` also clears the profile's `site_visits` in the same transaction. Every
  history write bumps `historyRevision`. Opening a writable library removes
  visits older than `History.retention` (90 days), profile by profile on the
  index. A search matches when every word, folded for case, accents and width,
  appears in the folded title and address, newest first.

- **An Arc import is one transaction.** `performArcImport(_:siteVisits:)`
  applies the commands `ArcSidebarImport.plan` made, merges each profile's
  visited sites into `site_visits` (a site already there keeps the larger
  count and the later visit, and a profile past 500 sites forgets its least
  recently visited) and writes the `meta` row `arc_sidebar_offer`, all in one
  transaction, so a failure leaves the library as it was. `declineArcOffer()`
  writes the same row when the person turns the offer down; `answeredArcOffer`
  reads it. The import adds archived tabs with `addArchiveEntries`, which takes
  entries with their own ids, dates and reasons, refuses an id a node or entry
  already has, a space of another profile and anything but a web page, and
  strips `user:password@` as every other write does. Its `Undo` lists what one
  import added, and `Undo.commands(for:)` gives the batch that removes it again.
  `giveArcSpacesTheirIcons(from:)` fills in the icons earlier builds left out of
  an import, once: it writes the `meta` row `arc_space_icons` in the same
  transaction.

- **Split views live in `meta` rows**, one per space, keyed
  `split_view:<space id>`, so they need no schema change of their own. A split
  of two pages is written `v1 <leading id> <trailing id> <share>`, exactly the form builds before larger splits read and show, so they
  keep showing it. A split of three or four is written
  `v2 <id>,<id>,... <share>,<share>,... <top share>` (every field always present,
  shares in their shortest round-trip form), which those earlier builds ignore
  and leave exactly as it is; when a larger split shrinks back to two pages its
  row is rewritten in the `v1` form, so earlier builds show it again. (Those
  builds are from before schema 2, so they no longer open a library this build
  has upgraded; the forms still matter for a library they wrote.) A row that
  does not describe a valid split is ignored when the library loads, never a
  reason to refuse it. One in either of this build's forms that is malformed,
  names a missing space or holds pages that no longer fit (an earlier build may
  have closed one) is removed once the library has loaded cleanly (a read-only
  file keeps it until a writable open); a row in any other form, such as a later
  build's, is left exactly as it is.

- **One-space folders live in `meta` rows**, one per folder, keyed
  `folder_space:<folder id>` with the space's id as the value, so they need no
  schema change and rewrite no node. An earlier build of the same schema ignores
  the rows and shows the folders in every space. What it then leaves behind never
  refuses the library: a row whose folder or space no longer fits is ignored,
  and removed once the library has loaded cleanly; a selection of a page another
  space's folder holds is cleared, in the file with the next commit; and a row in
  any other form, such as a later build's, is left as it is.

- **The sidebar's layout lives in one `meta` row**, `sidebar_layout`, for every space and window
  (`BrowserState.sidebar`): its width, whether its rows are compact and whether the kept items are hidden, written
  `<width> <compact> <hides kept items>` with the last two `1` or `0`. `setSidebarWidth(_:)`,
  `setCompactSidebar(_:)` and `setHidesKeptItems(_:)` change it. A missing row, or one this build cannot read, gives
  the defaults (250 pt, regular, shown). A command that puts a node into the hidden kept items (keeping, making,
  moving or restoring it there) shows them again in the same transaction, so the item does not vanish; changes inside
  the list, and items leaving it, leave it hidden.

- **Kept items belong to the profile from schema 7.** Before it each space had its own list, and its own width,
  compact mode and hidden items. The step to 7 joins the lists of a profile's spaces in the order of the space
  buttons (`BrowserState.joinKeptLists`):
  - folders of the same name in the same place become one, open if either was, and hold what both held;
  - a tab whose home page an earlier space's list already has in the same place is a repeat: the earlier tab stays,
    takes the repeat's name if it has none of its own, and the repeat goes to the archive. Two tabs with different
    names given by the person both stay, as do two in one list or in different folders, and every web app and easel;
  - every item keeps its id. A selection or split that names a repeat names the tab that stays; a split left with one
    page ends;
  - the layout is the selected space's.

  The step runs in the one transaction of every upgrade, after the copy the store makes first, so a failure leaves
  the library as it was and the copy opens in the build before. A library at schemas 2 to 6 that cannot be written
  shows the joined list and takes no change (`libraryNotUpgraded` where only its folder is locked) until it is opened writable. The `sidebar_width` and
  `compact_mode` columns of `spaces` stay and hold the defaults.

## Persistence

- The store keeps one SQLite file in WAL mode with `synchronous = FULL`. Every
  structural mutation is one `BEGIN IMMEDIATE` transaction, with foreign keys
  deferred to the commit.
- Schema versions live in `PRAGMA user_version`. The migrations a library needs run
  in one transaction with their version bumps and the checks of opening (integrity,
  the model's invariants, pending removals, page zooms, visited sites and the sidebar glass), so a
  library that fails a migration or is refused keeps its previous version and rows.
  Because a migration writes, a library at an earlier schema opens only once its
  file is writable; a read-only one is refused as it stands, except at schemas 2,
  3 and 4, which open as stored without site memory (schema 2) and history (2 and 3;
  see visited sites and history above), every profile on WebKit. Migrations run with
  foreign keys off, so a table can be rebuilt, and each checks `foreign_key_check`. `PRAGMA application_id` marks the file as a Loon
  database (its value spells CRS1, from Loon's first name, and is frozen).
- Before the first migration step runs on a library this open did not create
  (`user_version` above 0 and below the current one) and can write, the store
  copies it as it stands with `VACUUM INTO` to
  `Backups/<name>-v<old version>-<UTC time>.sqlite` beside it (for example
  `Backups/loon-v2-20261209T141502Z.sqlite`), where `<name>` is the database
  file's name without its extension. A copy that cannot be made (a `Backups`
  folder that cannot be written, a full disk, a failed check) stops the upgrade
  before any step runs with `backupFailed`, naming the copy and why, and the
  library keeps its version and rows. At schemas 2, 3 and 4, a library whose own
  folder cannot be written opens as stored instead, as a read-only file does.
  An error reading the library itself (`SQLITE_CORRUPT`, `SQLITE_NOTADB` from
  `VACUUM INTO`) is thrown as SQLite gave it, not as `backupFailed`; the same
  error from the new copy after it is `backupFailed`. The copy is kept, and
  older ones removed, only once the upgrade commits; an upgrade that a step or
  the checks of opening refuse removes its copy, so a library that fails them at
  every launch never pushes the copies made before it out. `LoonStore.dailyBackup()`
  gives that UTC day's copy, `Backups/<name>-daily-<UTC date>.sqlite`; its
  `make()` blocks while it copies, so the caller runs it off the main thread, and
  it writes nothing when that day's copy is already there. It reads through its own read-only connection,
  which in WAL mode neither waits for the store's writes nor holds them up.
  There is no daily copy for a read-only open, for an in-memory store
  (`LoonStore.inMemory()`), or on the UTC day this store created the library. Each kind keeps its three newest copies of the library and removes
  older ones. Another library's copies under the same name stay: the `meta` row `library_id`, a random id each
  library gets when it first opens at this build's schema and its copies carry, tells them apart, or the profiles they name when either
  has no id yet. No other file in the folder is changed or removed.
  `LibraryBackup.copies(of:)` lists the whole copies by those names and the libraries set aside
  beside the library, newest first; the macOS app's library error window lists them all.
- `LibraryBackup.test(_:)` opens a duplicate of a copy in a temporary folder with this build's own
  migrations and checks, so a copy that passes opens once it is put back. `putBack` writes that duplicate
  beside the library, gives the library a second name (`<name>-damaged-<date>.sqlite`, `-newer-` or
  `-older-`), then renames the duplicate over it, so there is a library file at every moment.
- `LoonStore(url:createsLibrary: false)` throws `libraryMissing` for a missing or empty file instead of
  creating a library, before SQLite could delete the log beside it. An upgrade that a step or the checks refuse
  throws `upgradeFailed`; a file SQLite cannot read, a failed `quick_check` included, throws `database`.
- A copy leaves out History visits, site suggestions, the tabs' saved histories and the feedback account: in the
  `.partial` file, with `secure_delete` on, `history_visits`, `site_visits` and `tab_sessions` are emptied, the
  `feedback_account` row of `meta` is deleted and the file is vacuumed, so clearing them, the 90-day limit and
  Delete My Account hold for every copy and nothing of those rows stays in it. `Daily.make()` first writes any earlier copy that still has rows in
  `tab_sessions` again the same way, keeping its name and modification time. A deleted profile's other rows
  stay in the copies made before it was deleted until newer copies replace them.
- Each copy is written under a `.partial` name, must pass `PRAGMA quick_check`,
  is flushed with `F_FULLFSYNC`, and only then takes its name, so a copy's name
  always means a whole, checked copy. A copy is one file in rollback journal
  mode at the library's own schema version and `application_id`, so the build
  that wrote that version opens it as its library, and a newer build copies and
  upgrades it again.
- `addBoost`, `changeBoost`, `switchBoost` and `deleteBoost` update the ordered `BrowserState.boosts`
  across profiles. The `boosts` table stores ID, position, name, host, enabled flag, selectors and look
  settings as JSON blobs, CSS, inert script text, source and last change date. An earlier library opened
  read-only has no Boosts. Daily copies include them; a pre-upgrade copy keeps the source schema.
- `SharedBoost` is a Boost as it travels: version 1 JSON (`loonBoost: 1`, `name`, `site`, and when set
  `about`, `by`, `hidden`, `look` and `css`), written as a `.loonboost` file or, deflated (raw DEFLATE,
  RFC 1951) and base64url without padding, after the `#` of a `loon://boost` link. It has no script field,
  and a script key in a file is ignored. Reading refuses a newer version, a file or an unpacked link over
  256 KB, and anything `check()` refuses: a site that is not a bare host as `Boost.site(of:)` gives it, a
  text size outside `sizeRange`, a tint that is not `#rrggbb`, any letter case, a look font that is not one
  of `Boost.genericFonts`, a hidden part that could close its rule (`{ } ; /* */ < @`) or holds `url(`, and
  CSS that is not looks-only. Writing runs the same check, so what Loon shares, Loon opens.
  `SharedBoost(_:)` turns a library Boost's font into `Boost.genericFont(for:)`. Reading with
  `fonts: .loons`, as Loon does for its ready-made Boosts, also takes a look font from `Boost.fonts`.
- `LooksOnlyCSS` is the CSS a Boost file may carry: rules, plain or inside `@media` or `@supports`, made only
  of the properties, functions, units and pseudo-classes it lists. A font family is a generic one written
  plainly (a page may declare a web font named `"serif"`, in quotes), `display` only `none`, `visibility`
  only `hidden` and `text-decoration` only `none`. Selectors, a Boost's hidden parts included, name
  no pseudo-element and no `value` attribute. It is a list of what is allowed because a page fetches a font it
  declared as soon as it draws a character or a face it had not used, or measures the font, which other letter
  case, generated content, list markers, a weight, an underline, a width in `ch` or text shown again each
  cause without naming a font. The macOS app's `BoostFontTests` tries every listed property in WebKit.
- Opening refuses, without changing the library's contents (SQLite may still switch the journal
  mode or checkpoint a leftover write-ahead log into the file, so its bytes can change):
  - a database from a newer Loon (`schemaTooNew`). Schema 2 adds easels (the
    `nodes` table rebuilt to accept the `easel` kind, and an `easel_items`
    table), schema 3 adds `site_visits`, schema 4 adds `history_visits` and
    schema 5 adds the profiles' `engine` column. Schema 6 adds `boosts`, schema 7 gives each
    profile one kept list, and schema 8 changes no table but takes form text out of the saved histories, so
    earlier builds
    refuse a library this build has upgraded;
  - a SQLite file that Loon did not create (`notALoonDatabase`);
  - a non-database file (`database(SQLITE_NOTADB)`);
  - a database that fails the integrity check or the model's structural
    invariants (`invalidState`).

  The store never repairs data silently, and a refusal edits, repairs and erases no row.
- A store holds an exclusive lock (`<file>.lock`) for its lifetime, so a second
  store on the same file fails with `storeLocked`.

## Tests

The tests run against real SQLite files in temporary directories, and the in-memory library
against SQLite's own in-memory database:

- **Commands.** Profile and space lifecycle, nested reorders and moves, cycle
  rejection, keeping and unkeeping identity, cross-space and cross-profile
  moves, deletion safety, archive and restore, customization round trips, and
  batch atomicity.
- **Deleted profiles.** The removal record is written with the deletion and
  survives a reopen, a failed deletion writes none, completing retires exactly
  one record, a pending id cannot be reused, and a contradictory file is refused
  with its rows unchanged.
- **Page zoom.** Site keys keep only scheme, host and non-default port, zoom
  steps return to exactly actual size within the range, zooms survive a reopen
  per profile and site, bad sites and zooms are refused, malformed rows are
  ignored without being changed, and a profile's deletion takes its zooms
  with it (a failed one keeps them).
- **Sidebar glass.** A library an earlier build saved, with spaces at the old
  0.12 default in two profiles, one at a chosen 0.24 and one with none, opens
  Neutral with only the 0.12 strengths cleared and their hues kept, read back as
  raw SQL, with no schema version of its own; a second open commits nothing and keeps
  a 0.12 chosen after the first; switching the glass draws every space and
  rewrites no space row; a new library starts Neutral; a read-only file at the
  current schema opens as stored and is adopted once writable; and a schema 1
  library with Tinted Glass and a space at 0.12 keeps both through the upgrade
  to the current schema.
- **Open windows.** Two windows, the front one on a display left of the main
  one with a fractional origin and its selected tab, come back after a reopen in
  order with every number exact; recording no windows removes the row; and a
  value in another form reads as no windows and is left as it is.
- **Site memory.** Typed starts and names complete to the right site with its
  home page, text with blanks, schemes or paths completes nothing, a whole
  address (numeric, `xn--` and `www.` hosts included) completes nothing, not even a
  remembered `http://` site or `www.` alias, an exact name beats a more visited
  longer site, a name's remembered `.com` beats a busier host with the same name
  (a one-label host included) while without one the exact host still beats a busier same-name host,
  a local host typed whole completes only to its own stored host and ports, not a `www.` alias, a completion always starts with what was typed,
  ranking prefers often then recent visits, counts as large as the library holds neither overflow
  ranking nor recording, only the site and its counts are written to
  `site_visits` (no path, query or user name), a schema 2 library upgrades with
  its state kept while a schema 2 build refuses it unchanged, a schema 2 library
  refused while loading stays at schema 2 unchanged, a read-only schema 2 library
  opens as stored and unchanged with site memory off and upgrades once writable, rows survive a reopen,
  clearing touches one profile, the 501st site forgets the least recent, a
  profile's deletion takes its sites (a failed one keeps them on disk), and
  rows that are not a plain site are ignored without being changed.
- **History.** A committed page is recorded without user name or password and
  takes its later title, non-HTTP(S) pages are not recorded, loads of one
  address within 30 minutes are one visit moved to the latest load while 31
  minutes apart make two, visits past 90 days go at the next open in every
  profile while those at 89 days stay, each Clear range removes exactly its
  visits (checked at a fixed clock and time zone) and only all clears site
  memory, listing, deleting and clearing touch one profile, a deleted profile's
  visits go with it, search matches every word of title or address regardless
  of case and accents on the store and on a reader, and a schema 3 library
  upgrades with its state and sites kept while a schema 3 build refuses it
  unchanged and a read-only schema 3 file opens as stored with history off. At
  50,000 visits in one profile beside another, search and pruning are shown by
  `EXPLAIN QUERY PLAN` to use the (profile, time) index, and the open with
  pruning, a search and a full listing are timed and printed.
- **Split views.** A split of two, three or four pages comes back bit for bit
  after a reopen in its `meta` row (`v1` for two, `v2` for more) with the schema
  and its version unchanged; a two-page row reads the same through an earlier
  build's reader, which ignores and keeps a `v2` row; closing one of four leaves
  three at equal shares and closing another leaves two rewritten as `v1`; five
  pages, a repeated page, a folder and shares out of range or not filling a row
  are refused; moving a page out or switching a web app to its own window shrinks
  a larger split; every refusal (one page twice,
  a folder, another space's page, a window web app, a missing page or space, a
  share out of range) leaves the library as it was; closing, archiving and
  deleting a page, moving it to another space or profile, a web app switched to
  its own window and deleting the space or profile end the split in the same
  transaction, while keeping, unkeeping, folders and favorites keep it; idle
  archiving spares both pages; malformed and stale rows are ignored, this form's
  are removed after a clean open while a later form's and foreign keys stay (a
  read-only file keeps them, a refused library is not written); and seeded random sequences with split views mixed in keep every
  invariant, end a split only through its own command or one of those rules,
  and reopen to the same state.
- **One-space folders.** Seeded random commands (`FolderSpaceRuleTests`), with an
  earlier build's edits to the file simulated among them, keep four rules after
  every step: every kept item shows in at least one space of its profile; on then
  off gives back the same library; what was written reads back the same; and a
  library an earlier build edited opens with every kept item. Examples
  (`FolderSpaceTests`) cover the refusals, each way a choice ends, the rows'
  form, stale and foreign rows, and an import beside a folder of the same name.
- **Children index.** Seeded random commands (`ChildrenIndexTests`), with reopens among them, check
  after every step that each container's and folder's listed children are the nodes with that parent,
  in order, that `lastCommitChanged` is true exactly when the library differs from before the commit, and that
  `nodesPlacedOtherwise(sinceStructure:)` names every node placed otherwise since any of its last 64 revisions.
- **One kept list.** A schema 6 library's lists join by the rules above, every item with its id, across profiles,
  nested folders, chosen names, selections and splits; 300 seeded libraries lose and double no page; the sidebar takes the
  selected space's layout; the copy made first still opens at schema 6; and a library that cannot be written shows
  the joined list with its file unchanged.
- **Sidebar layout.** Width, compact mode and hidden kept items come back after a reopen; keeping a tab, making a
  folder, moving a tab in and restoring one there show hidden items again, while changes inside the list, a new
  temporary tab and a tab leaving the list leave them hidden.
- **Form text.** A history WebKit recorded, holding a typed name, a sent password and a script's draft, keeps its
  pages and loses all three; one cut short anywhere gives nothing to save; a schema 7 library with that history,
  an archived tab's and an unreadable one upgrades with its state unchanged, and neither it, its log nor any of its
  copies, an earlier build's among them, holds the text.
- **Going back.** A missing, empty or table-less file is not made into a library unasked, and the log beside it stays;
  each library keeps its own three copies, with ids or without; a copy is tested by opening and upgrading a
  duplicate, leaving its bytes as they were; a set-aside library comes back with the rows only its log holds; and a crash after
  each step of putting a copy back leaves a library in place and the old one whole.
- **Copies.** A schema 2 library being upgraded is first copied at schema 2
  with its `application_id`, passing `quick_check`, holding the same rows and
  reopening to the same state under schema 2's migrations, and a reopen copies
  nothing; a `Backups` folder that cannot be written stops the upgrade with
  `backupFailed` naming the copy, leaving no file behind and the library
  unchanged, and the upgrade runs once the folder is writable; a schema 2
  library whose own folder cannot be written opens as stored and unchanged with
  no copy, and upgrades once the folder is writable; a damaged library throws
  SQLite's `SQLITE_CORRUPT`, leaving no copy; a library that fails the checks
  of opening during its upgrade (a pending removal naming a profile it has) at
  three launches in a row leaves the three earlier pre-upgrade copies as they
  were and adds none; only the three newest pre-upgrade
  copies stay, while daily copies, other names and other
  files are kept; a daily copy is written once a UTC day off the main thread
  with the same rows, keeping three; daily and pre-upgrade copies hold no
  saved tab history, History visit or site suggestion, nor any of their text, and every other row; a new library and a read-only open get
  none; and copies made after a Crest folder or `crest.sqlite` is moved stay
  beside `loon.sqlite` unchanged through the next launch.
- **Opening.** Reopening in a fresh store, newer schemas, foreign files, junk
  files, invariant-breaking files, migration rollback, and the second-store
  lock.
- **Credentials from older builds.** Opening removes `user:password@`
  (including percent-encoded, IPv6-host and empty-password forms) from
  `nodes.url`, `nodes.home_url` and `archive.url`, read back as raw SQL; `@`
  outside the authority, `data:` payloads and `mailto:` stay as stored, and every
  other row, setting, zoom, pending removal and session blob is unchanged. A
  second open commits nothing, a write failing midway rolls every value back and
  the library still opens, a read-only file opens and is cleaned once writable,
  and a library that fails to load is not written.
- **Saving existing rows.** One save that changes every column of an existing
  profile, space, node, archive entry and easel item reads back exactly, so no
  column is left out of the update that saves a row in place.
- **Failed writes.** A write failing in the middle of a transaction (injected
  after N rows), and a write blocked by another SQLite writer. In both cases
  the published state and the file stay unchanged.
- **Commit checks.** Each invariant broken through the writes a command makes,
  including rows that lose the profile, space or folder they name, is refused
  by the commit's check for the reason the full check gives.
- **Randomized sequences.** Seeded random command sequences run through the
  store, checking the invariants and loss rules after every command and
  reloading periodically.
- **Crash durability.** The `loon-core-stress` child process is SIGKILLed while
  it writes. The seeded sequence is replayed in memory, and the reopened file
  must equal exactly the last reported commit or the next one.
