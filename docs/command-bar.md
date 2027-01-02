# Command bar

The command bar is Loon's launcher: a quick way to jump to anything already in Loon (a space, a folder,
a tab, temporary, kept or favorite, or a saved web app), to run one of Loon's commands (Copy Link,
Close Tab, Settings, Extensions, Edit Space, Library, a new space or window, split view, About Loon) and to open what you type:
whatever you enter gets a row that opens it as an address or searches the web for it, followed by the searches
your search engine suggests for it. It is a search
field over at most five rows, one line to a row, with no headings and no hint line. The address field suggests the same pages while you
type, matched the same way, without spaces, folders, commands or the open-or-search row; see
[Loon for macOS](macos.md#keyboard).

## Opening

**File > New Tab** (**⌘T**), the sidebar's New Tab row, or **File > Search Tabs and Spaces…**
(**⇧⌘A**): all open the same bar. Pressing either shortcut again, Escape, or a click outside the card
closes it and opens nothing. ⌘L and the other tab and space shortcuts are unchanged. In Dark the bar lightly
shades the whole window (sidebar included), so the card stands apart from what is under it; in Light, as in Arc,
nothing is shaded and the card's shadow sets it apart. The card is near-white in Light (246, 246, 247 in sRGB).

With nothing typed nothing is chosen, so **Return opens a blank tab** with the address field ready,
as ⌘T did before it opened the bar: ⌘T then Return is the old New Tab.

A window with no tab to show opens the bar by itself, once, as if ⌘T had been pressed; see
[An empty window](macos.md#using-loon).

## Where it sits

The card is centered on the **whole window**, sidebar included, whether the sidebar shows or is hidden and
in a split view: 765 pt wide, or the window's width less 24 pt on each side. Its top sits 34.5 % of the way
down the window, never closer than 52 pt to the top, and stays there while the list grows or shrinks as you
type. It moves with the window while it resizes; dragging the sidebar's divider or hiding the sidebar does
not move it.

In a **split view** the card stays centered on the window; what the bar opens goes in the pane with the
keyboard (below).

**Open in Split View** first adds the empty *next* pane (rightmost of two or three, bottom right of four),
then opens the same card in Add Pane mode inside it: 765 pt wide, or the pane's width less 16 pt on each side,
its top 18 % of the way down the pane. It offers only other open tabs that can join this space, every one of
them (the list scrolls past five), and also accepts a typed web address or search, and completes a visited
site the way the bar does (below). Empty Return does not open a blank tab, Escape removes the empty pane, and
a click in the empty pane keeps the card open. See [Split view](macos.md) for what the empty pane does until
you choose.

The card never runs past the bottom of the window or its pane: where there is less room the list is shorter,
down to one row, and scrolls. It always ends on a whole row. With no row to show (nothing typed and no recent
tab) the card is the field alone.

## How it looks

The card has 14 pt corners and keeps its window-colored surface, dark in Dark and light in Light. The field is 64 pt tall with 18 pt medium text starting
51.5 pt in; a magnifier sits at its left, replaced by the site's icon while a visited site completes in the
field (below). The field and matching page rows reuse the profile’s site icons, including ones that arrive
while the launcher is open. A completion or page with no known artwork shows its initial. Typing starts no
icon requests. A line inset 11.5 pt from each side divides the field from the list. Each row is 50 pt apart
and 46 pt tall: a 16 pt icon in a 24 pt box, the title in 13 pt semibold, and for a page that is not open its
site, as ` - example.com`, in a quieter color. The chosen row is filled with the space's color, or the color chosen
under **Settings > Appearance > Launcher highlight**, 6 pt corners,
its text white; a color too light for white words to read at 4.5:1 is deepened toward black just that far. At its right a row says what Return does, beside an arrow in a 24 pt box:

| Row | It says |
|---|---|
| Tab, or a kept tab, favorite or web app whose page is open | Switch to Tab |
| Kept tab, favorite or web app not open, visited site or page, Open address | Open |
| Folder | Show Folder |
| Space | Go to Space |
| Search the web, search suggestion | Search |
| Command | Run |

An open tab always says it and shows no site; other rows say it once chosen. A command that is not chosen shows its menu
shortcut there instead. In Add Pane mode a tab says Open. A message (for example "That item is no longer
available.") shows on one line under the list only while there is one.

`LauncherLayout` (`Packages/LoonRuntime`) is the one function that decides where the card goes, from the
window's content size, the panes' frames, the pane with the keyboard and whether the card stays in a pane;
the views only apply the frame it returns.

## What it searches

Only the profile the window shows; another profile's spaces, tabs and apps never appear: spaces, folders,
open and kept tabs, favorites, web apps and commands. Blank tabs and archived tabs are not listed.
A page's address is searched; for a page that is not open, an often visited page of History included, its site shows
after the title.

## With nothing typed

Up to five of the profile's tabs, kept or open in any space, the most recently active first, without the
tab the window shows, and nothing else. Favorites are not listed here. Tabs active at the same moment are
ordered by title. Nothing is saved for this: the order comes from when each tab was last active, which Loon
already keeps. Spaces and commands are found by typing.

## Typed

Five rows at most, in this order:

- **Top hit**, selected: an open tab on the visited site completed in the field (below), else that
  site, else the best match of all. The tab the window already shows is never preferred: it ranks
  after the other matches of its kind of match and does not take the top from its site.
- An open tab of **another space** is never the top hit, so Return never carries you
  into another space unless you choose its row: a match in this space that matches as well (by the order
  below) takes the top instead, and when there is none, the typed text's row leads and is selected. Spaces, favorites and
  kept items, which belong to no other space, can still be the top hit. A folder another space keeps to itself, and what
  is in it, count as that space's and name it first, as “Kept tab · Home › Plans”.
- The **Visited site** row comes next when a tab took the top. When the field completed to one of the site's often
  visited pages, its row is **Visited page**, opening that page, and the site's **Home page** is listed right under it.
- Then **Search Google for “…”** (named after the profile's search engine) or **Open …**, the typed text (below).
- Then the **search suggestions** of the profile's engine, as in Arc, each with a magnifier (below).
- Then the best other matches of every kind, tabs, kept tabs, favorites, folders, web apps,
  spaces and commands together, then up to three **Visited page** rows, often visited pages of History whose title or
  address holds every typed word (see Often visited pages in [the macOS shell](macos.md)), until there are five rows.
  A Visited page row is never the top hit, and a page a listed row already shows gets none, so Return on a plain
  word still searches. While there are suggestions, the matches
  keep two rows when there are two, so a tab of another space stays one ↓ away; suggestions fill the rest.

For example, with a tab titled "hello" open only in another space and Google as the engine, typing
`hello` lists Search Google for “hello” (selected), three of Google's suggestions (such as "hello fresh"),
then the "hello" tab with Switch to Tab. Return searches; ↓ to the tab and Return switches to it.

## Commands

| Command | Same as |
|---|---|
| New Window, New Space, New Folder | File menu (⌘N, ⌃⌘N, ⌃⌥⌘N) |
| New Private Window, New Little Window | File menu (⇧⌘N, ⌥⌘N); Arc's incognito window and Little Arc, found by those words too |
| Reopen Closed Tab | File menu (⇧⌘T); listed only when there is one |
| Close Tab | File menu (⌘W); closes the shown tab, as in Arc |
| Copy Link | Edit menu (⇧⌘C), Arc's Copy Current URL: the page's address without tracking parameters; listed while the address field shows one |
| Print, Share, Copy Link as Markdown, Duplicate Tab | File > Print… (⌘P), File > Share…, Edit menu (⌥⇧⌘C), Tabs menu; listed only while the page with the keyboard is loaded |
| New Boost, Zap | The site controls' Boosts row; the Boost button at the end of the address field opens the site's own Boost first. Listed only on a page that can have a Boost. A new Boost is saved with its first change |
| Clear Tabs | Tabs menu (⇧⌘K); archives the space's tabs no window shows; listed only when there is one |
| Open in Split View, Remove from Split View, Close Split View | Tabs menu (⌃⇧=, ⌃⇧-); listed only when they can act. Remove from Split View takes the page with the keyboard out of the split on screen and leaves it open as a tab |
| Edit Space | Spaces > Edit Space… (⌃⌘,); "customize" finds it too |
| Settings | Loon > Settings… (⌘,), on the pane it showed last |
| General Settings, Appearance Settings, Privacy Settings, Boosts Settings | Settings on that pane |
| Extensions | Settings on its Extensions pane, the extension manager, where nothing is allowed until you switch it on |
| Library (opens Archived Tabs) | History > Show Library (⇧⌘L) |
| File Library, Downloads, Capture Page | View > Show File Library (⌥⌘L), View > Show Downloads (⇧⌘J), File > Capture Page (⇧⌘2) |
| Toggle Sidebar | View menu (⌘S) |
| Focus Sidebar | View menu (⌥⌘S, also ⌃Space after the page); move the keyboard to the shown row or favorite without docking a hidden sidebar |
| About Loon | Loon > About Loon, or Help > Acknowledgements: the standard About panel with the app's name, version and credits, the licences of Loon and the software it includes |

A command is found by its title or by words people use for it (for example "settings" finds Settings,
each of its panes and Edit Space, and "customize" finds Edit Space), never by its shortcut. Each word you type must start one of those words:
"sett" or "block" find them, but "loc" or "ark" find no command, so Return searches for them instead of running
Privacy Settings or Copy Link as Markdown. Loon has no feedback form or contact link, so the bar
offers none.

Typing narrows the list. Every word you type must appear in the title (or space or folder name) or
in the address, ignoring case, accents and the `https://` part. Titles that start
with your first word come first, then titles in which a later word starts with it, then titles that
contain all the words, then matches on the address only; among equals the most recently active comes first, and spaces and commands, which
have no such time, keep their usual order after them. The best match of all is chosen the same way.
Text with no word to search for, such as a bare `http://`, matches no item. Nothing is indexed or
saved, and the list follows the library while the bar is open (a renamed, moved or closed item
updates in place, and the selection stays on the same item).

## Open address and Search the web

Once something is typed, one row acts on the text itself, right after the top hit. Loon reads the
text the way the address field does: `example.com`, `localhost:8080` or an `http(s)://` address gives
**Open address**, shown as “Open example.com”, whatever follows the host's slash, even a space or another
`https://`; anything else, such as `swift concurrency`, gives
**Search the web**, which goes to the search engine of the window's profile, the one the address field uses
(chosen in Settings > General, see [the macOS shell](macos.md)), and is named after it: “Search Google for “swift
concurrency”” in a profile that kept Google, “Search DuckDuckGo for …” in one that chose DuckDuckGo, or the site
of a custom address, as in “Search search.example for …”. With `--search-template` given at launch the row reads
“Search the web for …”. The bar saves nothing.

## Search suggestions

While the typed text is a search, not an address, the bar asks the profile's search engine what it
suggests, as Arc's bar does, and lists up to four of its answers under the search row; one that only
repeats what you typed is left out. Return on a suggestion, or a click, searches it with the same engine,
in a new tab as a typed search does. Google, DuckDuckGo, Bing, Brave Search, Ecosia, Kagi and Startpage
are asked at their own suggestion addresses over https; Perplexity, a custom search address and
`--search-template` name none, so nothing is asked and only the search row shows.

- Each change of the typed text asks once, and a newer question cancels the one before. Until the answer
  comes, the earlier suggestions that still start with what is typed stay; an answer already received while
  the bar is open is reused when you type the same text again.
- An address you type (`example.com`, `localhost:8080`) is never sent; nor is anything in Add Pane mode.
- An answer that arrives after you moved the selection off the first row waits for your next keystroke, so
  the row you chose never moves under you. The search row stays selected when suggestions arrive.
- A slow (over three seconds), failed or unreadable answer lists no suggestions.
- **Settings > Privacy > Show search suggestions** turns this off for every profile; with it off nothing you
  type leaves the Mac before Return. It is on to begin with. See [privacy](privacy.md).

When what you type is the start of a site this profile visited, the bar completes it in the field the
way the address field does (`you` reads `youtube.com`, `tube.com` selected; see Site completion in
[the macOS shell](macos.md)) and lists a **Visited site** row. When a tab of this profile is open on
that site, is not the tab the window shows and matches what you typed, that tab is the top hit and Return switches to it, with the
Visited site row right under it; otherwise the Visited site row is the top hit, selected, and Return
opens that site's home page. When the site has a page visited more often than its home page, the field completes to
that page instead and the row is **Visited page**: an open tab showing that page takes the top in its place, and the
site's **Home page** is the next row. In Add Pane mode the Visited site or Visited page row is always first,
then that Home page row, and either opens in the new pane. Backspace removes the completion,
and the list always matches what you typed, not the completed text. While the site is completed,
⌘Return searches the typed text, even text that would open as an address by itself, and even when
the shown site was forgotten meanwhile. A completion belongs to the profile it was found in.
Clearing the sites, newer sites pushing the shown one out of the memory, or switching the window to
another profile takes the completion and its row back. If the Visited site row was the chosen one,
nothing is chosen in its place and the bar says "That site is no longer suggested.", so Return opens
nothing until you choose again; any other row you chose stays chosen and Return acts on it. If that
row no longer matches either, nothing is chosen and the bar says "That item is no longer available.",
so Return never acts on a row you did not choose.

- The first row is selected as you type: the top hit, or with no matching item and no visited site,
  the action row, which is then the only row. With nothing typed nothing is selected; ↓ selects the
  first row.
- **Return** on the row, or a click on it, opens a new temporary tab at the top of the Tabs list of
  the space this window shows now (in that space's profile), selects it and focuses the page. The
  sidebar is left as it is, shown or hidden. The bar closes.
- In a split view the ordinary launcher (⌘T) puts the new tab in the pane with the keyboard, in the place and at the size of the page that was there. That page leaves the split and stays
  in the sidebar as an ordinary tab, still open; the other panes are untouched and nothing reloads. The
  same goes for the blank tab Return gives with nothing typed.
- In Add Pane mode (Open in Split View) the new tab fills the empty pane instead, and no page leaves the
  split. Return with nothing typed does nothing there.
- **⌘Return** does the same for the typed text even when items match or another row is selected.
- Nothing typed, or only blanks, shows no row and ⌘Return does nothing.
- Only web pages open. `javascript:`, `file:` and similar text becomes a search, as in the address
  field. An address on a port browsers block (for example `localhost:22`), or `about:blank`, is
  refused with a message under the list; the bar stays open and the text stays so it can be fixed.
- If you switch space or profile while the bar is open, the tab opens in the one shown when you press
  Return.

## Keys

| Key | Does |
|---|---|
| ↑ / ↓ | Move the selection from row to row (it stops at the ends). The first result is selected as you type. |
| Return | Do the selected row's action; with nothing typed or selected, open a blank tab (in Add Pane mode, nothing). |
| ⌘Return | Open or search the typed text, whatever is selected; while a visited site is completed, search the typed text. |
| Escape | Close and put keyboard focus back where it was; in Add Pane mode, also remove the empty pane. |
| Click a result | Same as Return on it. |
| Click outside the card | Close and put keyboard focus back where it was. In Add Pane mode a click in another pane closes the card, leaves the empty pane waiting and gives that pane the keyboard; a click in the empty pane keeps the card open, and its × removes the pane. |

## What Return does

- **Tab, kept tab, favorite:** shows it in this window, switching to its space first when it is an open tab
  of another one or in a folder only another one shows, and opens any closed folders it is in. The page is the same live page: it is not
  reloaded or duplicated, and its scripts and typed input stay. The page gets keyboard focus. In a split
  view, a page of this space that is not in the split takes the place of the page in the pane with the
  keyboard, which stays in the sidebar as an ordinary tab; a page already in the split just gets the keyboard
  in its own pane. In Add Pane mode the chosen tab fills the empty pane and no page leaves the split.
- **Space:** shows that space, as its button does, and focuses its page.
- **Folder:** opens the folder and the folders around
  it in the sidebar, and scrolls it into view. The space stays, unless only another one shows the folder, and focus goes back to where it was.
- **Web app:** opens the way the app is set to open: in its own window (brought forward if already
  open) or as a tab in this window.
- **Command:** does what its menu item does. Focus goes back where it was, unless the command moves
  it (a new folder's name, a new tab's address field).
- **Search suggestion:** searches its words with the profile's engine, as Search the web does with the typed text.

The item is looked up again at that moment. If it was removed, or moved to another profile, the
bar stays open, says "That item is no longer available." and refreshes the list instead of acting.
