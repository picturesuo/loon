# Command bar

The command bar is Loon's launcher: a quick way to jump to anything already in Loon (a space, a folder,
an easel, a tab, temporary, kept or favorite, or a saved web app), to run one of Loon's commands (Extensions,
Customize Space, Library, a new space or window, split view, About Loon) and to open what you type:
whatever you enter gets a row that opens it as an address or searches the web for it. It is a search
field over a short list in groups, one line to a row. The address field suggests the same pages while you
type, matched the same way, without spaces, folders, commands or the open-or-search row; see
[Loon for macOS](macos.md#keyboard).

## Opening

**File > New Tab** (**⌘T**), the sidebar's New Tab row, or **File > Search Tabs and Spaces…**
(**⇧⌘A**): all open the same bar. Pressing either shortcut again, Escape, or a click outside the card
closes it and opens nothing. ⌘L and the other tab and space shortcuts are unchanged. The bar lightly
shades the whole window (sidebar included), so the card stands apart from what is under it.

With nothing typed nothing is chosen, so **Return opens a blank tab** with the address field ready,
as ⌘T did before it opened the bar: ⌘T then Return is the old New Tab.

A window with no tab to show opens the bar by itself, once, as if ⌘T had been pressed; see
[An empty window](macos.md#using-loon).

## Where it sits

The card is in the middle of the **page area**, the window less its sidebar, a little above center: 640 pt
wide, or the page area's width less 24 pt on each side. It moves with the sidebar while the divider is
dragged or the sidebar hides or shows, and with the window while it resizes. With the sidebar hidden the
page area is the whole window.

In a **split view** the card sits over the pane with the keyboard, centered in it: 640 pt wide, or the
pane's width less 32 pt. What the bar opens then goes in that pane (below). If that would leave the card
under 280 pt wide (three pages side by side in a small window), it sits in the middle of the page area
instead and still opens into the pane with the keyboard. In Add Pane mode (below) the card always stays
inside the empty pane, narrower when the pane is.

**Open in Split View** first adds the empty *next* pane (rightmost of two or three, bottom right of four),
then opens the same card in Add Pane mode centered in it. It offers only other open tabs that can join this
space in one list without headings, and also accepts a typed web address or search, and completes a visited site the way the bar does (below). Empty Return does not open a blank tab, Escape
removes the empty pane, and a click in the empty pane keeps the card open. See [Split view](macos.md) for what the empty pane does until you choose.

The list grows to ten rows under three headings (432 pt), the fullest it is with nothing typed; a longer
one scrolls. The card never runs past the bottom of the window or its pane: where there is less room the
list is shorter, down to one row, and scrolls. It always ends on a whole row, so no line is cut at the hint
line and no heading is left above the bottom edge without its first row.

## How it looks

The card has 16 pt corners. The field is 52 pt tall with 20 pt text. Each row is 36 pt: a 16 pt icon, the
title, then what the row is and where it lives in a quieter color on the same line. Where the line is too
short the location gives way first, then the title. A group's heading is 24 pt tall; headings cannot be
chosen, and the arrow keys step over them. The selected row is drawn with the sidebar's selection
(`SelectionStyle`), its title a little heavier, and says at its right what Return does:

| Row | Selected, it says |
|---|---|
| Tab | Switch to Tab ↩ |
| Kept tab, favorite, web app, easel, visited site, Open address | Open ↩ |
| Folder | Show Folder ↩ |
| Space | Go to Space ↩ |
| Search the web | Search ↩ |
| Command | Run ↩ |

A command that is not selected shows its menu shortcut there instead. In Add Pane mode a tab says Open ↩.

`LauncherLayout` (`Packages/LoonRuntime`) is the one function that decides this, from the window's content
size, the sidebar's width and whether it is hidden, the panes' frames and the pane with the keyboard; the
views only apply the frame it returns.

## What it searches

Only the profile the window shows; another profile's spaces, tabs and apps never appear. Each
row says after its title what it is and where it lives:

| Kind | After the title |
|---|---|
| Space | `Space`, or `Space · Current` |
| Folder | `Folder · Space › Outer folder` |
| Easel | `Easel · Space › Folder` |
| Tab, Kept tab | `Tab · Space`, `Kept tab · Space › Folder › Folder` |
| Favorite | `Favorite · every space` |
| Web app | `Web app · Space › Folder` or `Web app · Favorites` |
| Command | nothing; its menu shortcut at the right |

Blank tabs and archived tabs are not listed. A page's address is searched but not shown.

## With nothing typed

Three groups, so a tab used a moment ago is one or two arrow keys away:

- **Recent tabs:** up to five open or kept tabs from every space of the profile, the most recently
  active first, without the tab the window shows. Each says its space, and `· kept` for a kept tab.
  Favorites are not listed here. Tabs active at the same moment are ordered by title.
- **Spaces:** the profile's other spaces.
- **Actions:** New Space, Reopen Closed Tab (when there is one to reopen) and Open in Split View (when
  it can act). Every other command is found by typing.

A group with nothing in it is left out with its heading. Nothing is saved for this: the order comes
from when each tab was last active, which Loon already keeps.

`CommandBarSearch` can also list every space and then every action (`EmptyOrder.commands`); the
launcher uses the recent order.

## Typed

- **Top hit**, selected: an open tab on the visited site completed in the field (below), else that
  site, else the best match of all. The tab the window already shows is never preferred: it ranks
  after the other matches of its kind of match and does not take the top from its site.
- The **Visited site** row comes next when a tab took the top.
- Then **Search the web for “…”** or **Open …**, the typed text (below).
- Then the other matches under **Tabs**, **Kept and favorites** (kept tabs, favorites, folders, easels
  and web apps), **Spaces** and **Actions**, at most four each. A group with no match is left out.

## Commands

| Command | Same as |
|---|---|
| New Window, New Space, New Folder | File menu (⌘N, ⌃⌘N, ⌃⌥⌘N) |
| Reopen Closed Tab | File menu (⇧⌘T); listed only when there is one |
| Print, Share, Copy Link as Markdown, Duplicate Tab | File > Print… (⌘P), File > Share…, Edit menu (⌥⇧⌘C), Tabs menu; listed only while the page with the keyboard is loaded |
| Clear Tabs | Tabs menu (⇧⌘K); archives the space's tabs no window shows; listed only when there is one |
| Open in Split View, Close Split View | Tabs menu; listed only when they can act |
| Customize Space | Spaces > Customize Space… (⌃⌘,) |
| Extensions | Loon > Extensions… (⌘,), the extension manager, where nothing is allowed until you tick it |
| Library (opens Archived tabs) | History > Show Library (⇧⌘L) |
| Toggle Sidebar | View menu (⌃⌘S) |
| About Loon | Loon > About Loon: the standard About panel with the app's name, version and credits |

A command is found by its title or by words people use for it (for example "settings" finds Customize
Space and Extensions), never by its shortcut. Loon has no feedback form or contact link, so the bar
offers none.

Typing narrows the list. Every word you type must appear in the title (or space or folder name) or
in the address, ignoring case, accents and the `https://` part. Within a group, titles that start
with your first word come first, then titles in which a later word starts with it, then titles that
contain all the words, then matches on the address only; among equals the most recently active comes first, and spaces and commands, which
have no such time, keep their usual order after them. The best match of all is chosen the same way.
Text with no word to search for, such as a bare `http://`, matches no item. Nothing is indexed or
saved, and the list follows the library while the bar is open (a renamed, moved or closed item
updates in place, and the selection stays on the same item).

## Open address and Search the web

Once something is typed, one row acts on the text itself, right after the top hit. Loon reads the
text the way the address field does: `example.com`, `localhost:8080` or an `http(s)://` address gives
**Open address**, shown as “Open example.com”; anything else, such as `swift concurrency`, gives
**Search the web**, shown as “Search the web for “swift concurrency””, with the search provider the
address field uses. Nothing is fetched while you type, and the bar saves nothing.

When what you type is the start of a site this profile visited, the bar completes it in the field the
way the address field does (`you` reads `youtube.com`, `tube.com` selected; see Site completion in
[the macOS shell](macos.md)) and lists a **Visited site** row. When a tab of this profile is open on
that site, is not the tab the window shows and matches what you typed, that tab is the top hit and Return switches to it, with the
Visited site row right under it; otherwise the Visited site row is the top hit, selected, and Return
opens that site's home page. In Add Pane mode the Visited site row is always first and opens in the
new pane. Backspace removes the completion,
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
  the action row, which is then the only row and has no heading. With nothing typed nothing is
  selected; ↓ selects the first row.
- **Return** on the row, or a click on it, opens a new temporary tab at the top of the Tabs list of
  the space this window shows now (in that space's profile), selects it and focuses the page. The
  sidebar is left as it is, shown or hidden. The bar closes.
- In a split view the ordinary launcher (⌘T) puts the new tab in the pane it sits over (the one with the
  keyboard), in the place and at the size of the page that was there. That page leaves the split and stays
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
| ↑ / ↓ | Move the selection from row to row, over the headings (it stops at the ends). The first result is selected as you type. |
| Return | Do the selected row's action; with nothing typed or selected, open a blank tab (in Add Pane mode, nothing). |
| ⌘Return | Open or search the typed text, whatever is selected; while a visited site is completed, search the typed text. |
| Escape | Close and put keyboard focus back where it was; in Add Pane mode, also remove the empty pane. |
| Click a result | Same as Return on it. A click on a heading does nothing. |
| Click outside the card | Close and put keyboard focus back where it was. In Add Pane mode a click in another pane closes the card, leaves the empty pane waiting and gives that pane the keyboard; a click in the empty pane keeps the card open, and its × removes the pane. |

## What Return does

- **Tab, kept tab, favorite:** shows it in this window, switching to its space first when it lives
  in another one, and opens any closed folders it is in. The page is the same live page: it is not
  reloaded or duplicated, and its scripts and typed input stay. The page gets keyboard focus. In a split
  view, a page of this space that is not in the split takes the place of the page in the pane the bar sits
  over, which stays in the sidebar as an ordinary tab; a page already in the split just gets the keyboard
  in its own pane. In Add Pane mode the chosen tab fills the empty pane and no page leaves the split.
- **Space:** shows that space, as its button does, and focuses its page.
- **Folder:** switches to the folder's space if needed, opens the folder and the folders around
  it in the sidebar, and scrolls it into view. Focus goes back to where it was, or to the page
  shown when the space changed.
- **Easel:** shows its canvas, switching to the easel's space and opening the folders around its row if
  needed, as for a tab found in another space; the page the window last showed in that space is not
  opened on the way. The canvas gets keyboard focus.
- **Web app:** opens the way the app is set to open: in its own window (brought forward if already
  open) or as a tab in this window.
- **Command:** does what its menu item does. Focus goes back where it was, unless the command moves
  it (a new folder's name, a new tab's address field).

The item is looked up again at that moment. If it was removed, or moved to another profile, the
bar stays open, says "That item is no longer available." and refreshes the list instead of acting.
