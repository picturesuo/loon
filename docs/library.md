# Library

The Library takes the sidebar's place: the sidebar widens to 417 pt, the page beside it makes room and stays in use,
and a rail down the window's edge chooses what the Library shows:

- **Media**: this session's macOS screenshots, page captures and downloaded pictures and movies.
- **Downloads**: every download of this session.
- **Archived Tabs**: the tabs the window's profile has archived.

Media and Downloads are described under [File Library](macos.md) in the macOS notes; the rest of this page is about
Archived Tabs. **Back** at the rail's foot, or Escape, returns to the tabs, and the sidebar takes back the width it had.
With the sidebar hidden, the Library comes out over the page in the floating sidebar instead, and a click on the page
puts both away.

| Opens | With |
|---|---|
| The section this window showed last (Media at first), or the section of a file that arrived since | The File Library button, View > Show File Library (⌥⌘L), the launcher's **File Library** |
| Downloads | View > Show Downloads (⇧⌘J), the launcher's **Downloads** |
| Archived Tabs, with its search holding the keyboard | History > Show Library (⇧⌘L), the launcher's **Library** |

Each moves an open Library to its section. From a web app's own window, which has no sidebar, Show Library opens the
Library in a browser window of the app's profile: one already showing that profile, or a new one on its last space.

Archived Tabs is a view over the same LoonCore archive the rest of Loon uses. It keeps no database,
index or copy of its own: every change shows in it at once.

## What it shows

One profile: the profile of the window it is in. Each window lists only its own profile's archived
tabs, and there is no profile picker.

Beside the rail are a search field and the tabs under day headings, **Today**,
**Yesterday** and then the date, newest first. Each row is 56 pt high: the site's icon at 16 pt, or its
letter when Loon no longer keeps the icon (it drops a site's icon once no open or kept tab uses it,
so most archived tabs show their letter), then the tab's title over the site and the space it was closed
in, or "Space deleted" once that space is gone. A tab without a title is named by its site. Only the
selected row shows **Restore**; a row's menu offers **Restore** and **Delete**. Kept tabs, favorites and folders are not listed here; they stay in
the sidebar and the launcher.

The search filters as you type, ignoring case and accents. Every word must appear in the title, the
address or the space the tab was closed in. With no matches the list says so ("No matching tabs");
with nothing archived it explains how tabs get there ("No archived tabs").

## Restoring

Return, a double-click or **Restore** restores the tab with one core command, so its archive entry
leaves the archive in the same transaction. The tab comes back at the top of its original space's
tabs, and the window switches to that space and selects it. If that space was deleted, the tab comes
back at the top of the space the window shows, and the sidebar says so. A tab is never restored into
another profile. After a restore the Library returns to the tabs.

Restoring looks the tab up again when it runs. If it was deleted, restored elsewhere or belongs to
another profile after the list was drawn, nothing changes: the view says the tab is no longer in
this profile's archive and lists the archive again.

## Deleting

Delete or Forward Delete in the list, or **Delete** in a row's menu, deletes that archived tab with one core
command, which also drops its saved back and forward history, and selects the next tab. It does not ask first,
as deleting a History visit does not. Like Restore, it looks the tab up again and refuses one no longer in this
profile's archive. **History > Clear Browsing Data…** deletes every tab archived in a time range (see
[Clearing browsing data](#clearing-browsing-data)). A deleted tab stays in the copies of the library Loon made
before it was deleted until newer copies replace them (see Copies of the library in
[Using Loon](macos.md#using-loon)).

## Keyboard

- The arrows move the selection from the search field or the list, past the day headings.
- Return restores the selected tab from either.
- Delete or Forward Delete in the list deletes the selected tab.
- Escape in the search field clears it first, then returns to the tabs; in the list it returns at once.
- ⌘F moves to the search field.
- Each opening starts at the newest tab with the first day's heading in view.
- Tab goes round the rail, the search field, the list and Back. On the rail Up and Down move between the
  sections and Space or Return chooses one. Choosing another section while the search or list has the keyboard
  hands it to the rail.

## Closing tabs

Closing a kept tab unloads it and keeps its row (back on its home page; see Kept in
[macos.md](macos.md)). Closing a temporary tab archives it, and so does deleting a kept one.

## Hidden checks

Hidden test runs and `--background-check` open the Library but never show or focus a window. A
background check's receipt has a `library` entry listing what Archived Tabs shows for the selected
profile, day by day, and `--library-screenshot OUT.png` renders the window offscreen with the Library
open on Archived Tabs, as `--screenshot` renders the window (see
[Hidden background check](macos.md#hidden-background-check)).

```sh
scripts/background-check.sh macOS/.build/app/Loon.app out/receipt.json -- \
  --library-screenshot out/library.png
```

`ArchivedTabsTests` drive the real window, menu item, launcher, search field, list and buttons hidden:
the ways in, the rail, day groups and rows, search, keyboard paths, restoring and its restart
durability, the deleted-space fallback, profile separation, stale rows, and deleting with the keys and a row's
menu. `ScreenGalleryTests`'
`14-library` sheet draws the window with each section open, a short window, and Archived Tabs with 0, 5 and 500
archived tabs, in Light and Dark, and
`FlowBenchmarkTests`' `archived_tabs` flow times opening and listing 500.

## History

**History > Show History** (⌘Y), as in Arc, opens the History window on the profile of the window it was
chosen from, with its search field holding the keyboard. One History window serves every window; choosing it
from a window of another profile moves it to that profile, and its title names the profile when there is more
than one. A web app's window opens it on the app's profile.

It lists the pages the profile visited, newest first, under the same day headings as Archived Tabs. Each row
shows the site's icon (or its letter), the page's title (its address when it has none), and the site with the
time of the visit. The search filters as you type: every word must appear in the title or the address,
ignoring case and accents. With no matches the list says "No matching pages"; with nothing recorded, "No
history". A list longer than 1,000 visits reads the next 1,000 as you scroll near its end.

- The arrows move the selection from the search field, past the day headings.
- Return (from the search or the list) or a double-click opens the selected page as a new tab in a browser
  window of the profile (one already showing it, else a new one on its last space), which comes to the front.
- Delete removes the selected visit from the library and selects the next.
- Escape clears the search first, then closes the window.
- **Clear History…**, a button in the window, asks which visits to remove:
  the last hour, today, today and yesterday, or all history. Days start at midnight in the Mac's time zone.
  All history also clears the profile's site suggestions. Every range removes this profile's visits only.
  From any window, **History > Clear Browsing Data…** clears History too (see below).

What is recorded: each page that commits in the main frame of a tab or a web app's window, if it is an `http`
or `https` page, with its address (without any user name or password), its title (which follows the page's
title as it changes) and the time. Loading the same address again within 30 minutes moves that visit to the
latest load instead of adding another. Changes of address inside a page (as single-page apps make) are not new
visits. Each profile keeps its own history, and deleting a profile deletes its history. The copies of the
library Loon keeps in its `Backups` folder leave out History, so a cleared visit is not kept there either
(see Copies of the library in [Using Loon](macos.md#using-loon)).

Visits are kept for 90 days, as Chromium (and so Arc) keeps them; older ones are removed each time Loon opens
the library. History is kept in a table of its own in the library, added by this version of the library
format, so an earlier Loon refuses a library this one has upgraded as too new. A library from the version
before that cannot be written opens without history: nothing is recorded or listed until Loon can write it.
The window searches on a connection of its own, off the main thread, and keeps only the rows on show in
memory.

The address field and the launcher suggest the pages of History visited at least three times (see Often visited
pages in [the macOS shell](macos.md)). Not yet: Arc's own history in the Arc import.

`HistoryWindowTests` drive the real menu item, search field, list and Clear History… choice hidden:
⌘Y and its rows, recording from tabs and web app windows, search, Return, double-click, Delete and its
restart durability, the Clear History… ranges with site suggestions cleared only by all, and profile separation. `HistoryTests` in
LoonCore check recording, the 30-minute rule, pruning, each range, profiles, the library version and a
50,000-visit timing.

## Clearing browsing data

**History > Clear Browsing Data…** (⇧⌘⌫), as in Chrome, opens a sheet on the window it was chosen from and
clears data of that window's profile only; other profiles keep theirs. Settings > Privacy offers the same sheet
for the profile chosen there. Its time range menu offers the last hour
(where it starts), today, today and yesterday, and all time; days start at midnight in the Mac's time zone. Under
it are five ticks:

- **History**: the visits made in the range.
- **Cookies and site data**: what sites stored in the profile's WebKit data store in the range: cookies, local
  storage, databases, service workers and the like. Clearing it signs you out of most sites.
- **Cached files**: the copies of pages and pictures the profile kept in the range to load faster.
- **Archived tabs**: the tabs archived in the range, with their saved back and forward history.
- **Site suggestions**: the sites the address field completes whose last visit falls in the range, with their
  saved icons unless a tab, favorite or app is on the site. Whatever the range, every often visited page from before
  the clear stops being suggested; History keeps it.

History, Cookies and site data, and Cached files start ticked. Archived tabs and Site suggestions, which are
Loon's own organization rather than traces sites leave, start unticked. Passkeys stay, and the sheet says so. **Clear** is offered only while
something is ticked, and the sidebar says when it is done. The library's parts (History, archived tabs and site
suggestions) go first, in one transaction, so a library that cannot be written changes nothing and says why;
cookies, site data and cached files then go from the profile's own WebKit data store. Unlike Clear History…'s
all history, ticking History leaves site suggestions to their own tick. Open Library and History lists follow
at once. A private window does not offer it, as it keeps nothing. In a Chromium profile the cookie and cache ticks
are off and the sheet says why: Chromium keeps them in its own storage, which Loon cannot clear by time yet;
deleting the profile removes them. Archived tabs cleared here stay in the copies of the library made before,
until newer copies replace them; History and site suggestions are never in those copies.

`ClearBrowsingDataTests` drive the real menu item and sheet hidden: ⇧⌘⌫, the ranges and ticks, Clear offered only
with something ticked, a Chromium profile's sheet, cookies and cached files cleared in one profile while another
keeps its own, and archived tabs, site suggestions and History cleared by date in one profile with the open lists
following. `BrowsingDataClearTests` in LoonCore check the ranges from midnight with a fixed clock, archived tabs
outside the range kept, site suggestions cleared by their last visit, and profile separation.
