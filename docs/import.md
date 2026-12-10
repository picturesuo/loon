# Importing from Arc

Loon brings Arc over in two ways:

- **File > Import from Arc** reads Arc's own folder on this Mac and brings everything over in one
  click: profiles, spaces, favorites, pinned tabs and folders, Today tabs, split views, archived tabs
  and visited sites.
- **File > Import Arc Export File…** reads the links in the file Arc saves with Export Data, for a
  Mac without Arc's folder.

Arc for macOS and Windows stops working on December 22, 2026 (The Browser Company's
[Arc Sunset: Key Dates](https://resources.arc.net/hc/en-us/articles/44412972248471)). Arc's own files
stay on disk when the app stops, so the one-click import should keep working after that date, but
nobody has published that, so import before then if you can.

## One click from Arc's folder

Loon offers it once per library: when Arc's sidebar file is on this Mac and the library has never
brought Arc over, the sidebar says "Bring over your Arc spaces, tabs and favorites", with **Bring
Over** and **Not Now**. Either answer is kept, and the offer never comes back. The same import is in
**File > Import from Arc** and in the launcher (type "Import from Arc"), with no file to pick.

The click imports at once, with no preview, as Arc's own import from Chrome does. Loon then shows
the first imported space and says under the address field what came over (profiles, spaces,
favorites, tabs and folders, archived tabs) and what it skipped, with **Undo** for 30 seconds. Undo
removes, in one change, every profile, space, folder, tab, favorite and archived tab that import
added, wherever they now are. Visited sites stay; History > Clear Site Suggestions clears them.

### What Loon reads

Only these files in `~/Library/Application Support/Arc`, and only when you click:

| File | What Loon takes from it |
| --- | --- |
| `StorableSidebar.json` | Spaces, their pinned trees, Today tabs, favorites and splits |
| `StorableArchiveItems.json` | The 2,000 newest archived tabs |
| `User Data/Local State` | Each Arc profile's name |
| `User Data/<profile>/History` | Each profile's 500 busiest sites, for site completion |

Loon copies each `History` file (and its journal) to a temporary folder, reads the copy and deletes
it, because Arc may hold the original open. It never reads cookies, saved passwords or anything else
that needs the Keychain, and it opens no page: imported rows load when you click them.

Arc publishes none of these formats. Loon reads the keys that public readers of Arc's sidebar file
describe; anything else is skipped and counted, never a reason to fail:

- The sidebar's `containers` list holds one object with a `spaces` and an `items` list, each an id
  followed by its object. Space order is the synced order Arc saves, else the list's order.
- A space's pinned and Today lists are the items after its `pinned` and `unpinned` markers, in
  either of the two forms Arc has saved (`containerIDs` or `newContainerIDs`).
- Favorites come from `topAppsContainerIDs`: each profile's tag followed by its favorites' list.
- A tab is `data.tab` (`savedURL`, `savedTitle`); a folder is `data.list`; a split is
  `data.splitView`, its tabs its children; an easel is `data.easel`.
- A space's emoji is `customInfo.iconType.emoji_v2`, or the older `emoji` code point. A symbol icon
  is not brought over; Loon shows the space's first letter. Its theme's first color
  (`customInfo.windowTheme`) becomes the space's accent.

If Arc is saving its sidebar at that moment, Loon waits a second and reads it again, then says
"Arc is saving its sidebar; try again in a moment." A sidebar file over 32 MB, or with more than
50,000 items, is refused, and nothing is written. If macOS refuses to let Loon read the folder, Loon
shows an Open panel on it; choosing it there lets Loon read it.

### Where things go

| In Arc | In Loon |
| --- | --- |
| The Default profile | The window's profile |
| Another profile | A new Loon profile with Arc's name for it |
| A space | A space with Arc's title, emoji and color, after the profile's own spaces, in Arc's order |
| Favorites | That profile's favorites, in order |
| Pinned tabs and folders | The space's kept tree, folders nested to any depth; a tab's home page is its pinned address, and a name you gave it in Arc is its custom title |
| Today tabs | The space's Tabs, in Arc's order |
| A split view | Its tabs, where the split was. The split last used in each space becomes that space's split, at Arc's widths, when it holds two to four tabs |
| An archived tab | The archive of its space's profile, with its date; one from a space not imported goes to that profile's first imported space |
| History | Site completion: typing `you` completes `youtube.com` at once |
| Easels, notes and other kinds | Skipped and counted. Save easels in Arc with Library > Easels > Export All Easels |

Only `http` and `https` addresses come over, and a `user:password@` part is removed, as everywhere in
Loon.

### Importing again

Every profile, space, folder, tab and archived tab gets an ID made from Arc's own ID and the Loon
profile. So importing again adds only what is new since the last import, under its Arc folder's Loon
counterpart wherever that now is (renamed or moved), or at the top of the space when that folder is
now in another profile. An import never removes, moves or renames anything already in Loon. An item
you deleted in Loon comes back if its folder or space is still there (or comes back with it). A
profile you just removed is left out until Loon has finished removing its data. A library holding an
earlier export-file import keeps its "Arc" space; the summary names it so you can delete it.

Decoding and planning happen away from the main thread; only the one commit blocks Loon: under 3
seconds for a 10,000-item sidebar, which takes under half a second to read and plan (measured
on an M1 MacBook Air with other tests running; see Tests).

### Extensions

The same click looks for the extensions installed in each Arc profile it brings over. Arc keeps them
as Chrome does, unpacked under `User Data/<profile>/Extensions/<id>/<version>_0/`. When it finds any
Loon can bring over, the summary ends "3 extensions found." with **Review…**. Review opens a list
under each Arc profile, every extension ticked, with its name (a `__MSG_` name is looked up in its
`_locales`), its version, what Loon's extension review says won't work in Loon, and the Chrome-only
parts left behind:

- `_metadata`, the Chrome Web Store's signing data, is not copied.
- `nativeMessaging`, talking to an app on the Mac, is named; Loon has no native messaging.
- `update_url`, updates from the Chrome Web Store, is named; Loon never downloads an extension.

**Bring Over** copies each ticked one, its newest version only, through the same importer as Loon >
Extensions > Add Extension…, into the Loon profile its Arc profile went to. Each arrives turned off
with nothing allowed, exactly as one added by hand: select it in Loon > Extensions, tick what it may
have and click Allow Selected and Turn On. Nothing runs before that. The import's Undo stays offered
for its 30 seconds through Review… and Bring Over. Undo removes the profiles the import made, with
the extensions brought into them, but leaves extensions brought into a profile that was already
there; uninstall those in Loon > Extensions.

Chromium profiles run no extensions yet, so an Arc profile whose extensions would go into a Chromium
profile (Arc's default one, when you import from a Chromium profile's window) is not offered: its
extensions stay in Arc, and the summary says how many, for example "3 of Arc’s extensions stay in
Arc: Chromium profiles don’t run extensions yet."

Arc's folder is only read, through the same file access as the rest of the import, which never
follows a link: a manifest or `messages.json` is read only when its folder's listing shows it as a
plain file, and an extension holding a link is not copied, and the list says why. Finding the
extensions reads each Loon profile's install list from disk, so a profile with no window open is
started only when you click Bring Over. A version folder
whose `manifest.json` lacks `manifest_version` 2 or 3, a `name` or a `version` is ignored; an
extension with no readable version is named as not readable. Importing again skips an extension
already brought over at the same version, and offers a newer one as an update, which replaces the
copy in place: its stored data stays, and it too arrives turned off with nothing allowed.

## Importing Arc's export file

File > Import Arc Export File… adds the links in Arc's own export file to the current Loon profile.
It takes two steps, one in each browser: Arc saves the file, then Loon reads it. It reads only the
file you pick, and imports nothing until you have seen what it will add and chosen Import. The saved
file keeps working in Loon after Arc stops.

## Steps

1. In Arc, choose **Arc > Settings > Advanced > Export Data** and save the file. Arc names it
   `Arc Data Export.md`
   ([How Do I Export My Data from Arc?](https://resources.arc.net/hc/en-us/articles/25583851606039), updated October 29, 2026).
2. In a Loon window showing the profile you want the links in, choose **File > Import Arc Export File…** and
   pick that file.
3. Loon reads the file and says what it will add, what is already in Loon and which lines it
   skips, by line number. Choose **Import** to add it, or **Cancel** to leave everything as it was.
   The import is one change, and Loon does not respond until it is written and shown: about a tenth
   of a second for 1,000 links, about 2.5 seconds for 10,000 (measured on an M1 MacBook Air). From
   5,000 new folders and tabs the preview says so.
4. Loon adds everything in one change and shows the space that received most of it (the "Arc"
   space, unless a later import adds mostly to folders you moved elsewhere), with a short summary
   under the address field: how many links and folders were added and into which spaces, how many
   were already in Loon or left out, and how many lines were skipped. No page opens until you click it.

Arc also copies one folder's links with **Copy All Links as Markdown** (hold Option in the folder's
context menu). Arc does not document what that text looks like; pasted into a `.md` file, it imports
the same way as long as each link is on its own line.

## What Loon reads

Arc describes its export only as "a section for each Space, listing your Favorites, pinned tabs,
folders and other sidebar tabs as links", and calls it "a list of links rather than a bookmarks
file". It does not publish the file's exact layout, and the original Loom implementation had no real export to check against,
so Loon reads it as a plain Markdown outline of links and does not rely on the names Arc gives its
sections:

- Each heading (`#` to `######`) becomes a folder, nested under the nearest heading above it with
  fewer `#`. A heading without text becomes a folder named "Untitled".
- Each line that holds exactly one link becomes a kept tab in its heading's folder, whether it is a
  list item (`-`, `*`, `+`, `1.` or `1)`, at any indentation up to eight levels) or not: a bare
  address, `<address>`, or `[title](address)`. Links before the first heading go at the top of the
  space.
- Only `http` and `https` addresses are imported.

Everything else is reported, never imported silently:

| In the file | What Loon does |
| --- | --- |
| Text that is not a heading or a link on its own | skipped, listed by line |
| A list item that is not exactly one link | skipped, listed by line |
| A link to anything but a web page (`mailto:`, `javascript:`, `file:`, `data:`, `about:`, `arc:` and so on) | skipped, listed by line with its scheme |
| A link without a complete web address (no host, a relative path) | skipped, listed by line |
| A file that is not UTF-8 text, contains a NUL byte, is larger than 4 MB, has a line longer than 64 KB or more than 10,000 links | refused whole |
| A metadata block (`---` on the first line), a code block, a table, raw HTML, or a list item indented more than 32 columns (eight levels of four spaces; a tab counts four) | refused whole, with the line |

A refused file imports nothing. A file with no web links has nothing to import, and Loon says so.

## Where the links go

- One new space named "Arc", last in the profile, holds the whole outline. Nothing else in the
  library changes, apart from what showing a space always does: it becomes the selected space, and an
  untouched blank tab in the window is dropped.
- There is no automatic undo. To remove an import, delete the imported folders and tabs where they
  now are (some may have been moved to other spaces). Deleting a space deletes everything in it,
  including anything you added there and anything an earlier import put there.
- Folder and tab order follow the file. Titles are kept exactly as written (Markdown backslash
  escapes such as `\]` removed); a bare address has no title, so the sidebar shows its host until the
  page is opened.
- Loon does not try to tell Arc's Spaces, Favorites, pinned tabs or other sidebar tabs apart:
  every section is a folder named as in the file and every link a kept tab. So Arc's Favorites
  arrive as a folder, not as Loon favorites, and Arc's Spaces are not made into Loon spaces or
  profiles. Afterwards, folders and tabs can be dragged to any space, and tabs into Favorites.
- A user name or password in an address (`https://user:pass@…`) is left out, as everywhere in Loon,
  and the preview counts them.

**Fidelity.** Each tab's address is the file's address as Foundation's `URL(string:)` reads it, with
any user name and password removed. That parser writes an internationalized host in its ASCII form
(`münchen.de` becomes `xn--mnchen-3ya.de`) and percent-encodes non-ASCII characters in the path and
query; the address means the same. Loon makes no claim about how a site behaves when the page loads.

## Importing again

Every folder and tab an import adds gets an ID made from the profile and its place in the outline
(its heading path and, for a tab, its address and how many times that address came before it under
the same heading). So:

- Importing the same file again adds nothing and says everything is already in Loon.
- A newer export adds only what is new, at the end of the folder an earlier import made, wherever
  that folder now is in the profile, even renamed or in another space. If the "Arc" space was
  deleted, it is made again for whatever is no longer in the library.
- An imported tab or folder you deleted comes back if you import the file again. A tab you unkept
  and closed (in the archive) does not.
- Titles do not identify a link: a link Arc has retitled is already in Loon and keeps the title it
  has there, as does one you renamed.
- Items whose folder you moved to another profile are left out, and the preview says how many.
- Each profile gets its own import, so importing into another profile adds a separate copy.
- Renaming a heading in Arc makes everything under it new to Loon, and so does the same heading
  saved with its accents encoded differently (Unicode normalization). An import never removes
  anything: links removed in Arc stay in Loon.
- Headings with the same name under the same parent are told apart only by their order. If Arc
  drops or reorders one of them, a later import can add its links to the other folder of that name,
  or add a link again.
- A file cut short is read as far as it goes: a link cut inside `[title](address` is skipped and
  listed, but a cut heading or bare address is imported as the shorter text, because the file has no
  end marker to show it was cut. A cut inside a character is not UTF-8, and the file is refused.

## Never imported

Arc's export holds only links. Passwords, history, cookies and sign-ins, open-tab state, split
views, Easels and Boosts are not in it, so this import cannot bring them; File > Import from Arc
brings history, open tabs and split views from Arc's own folder. Arc saves Easels separately (Library > Easels > Export All Easels, a ZIP of
web pages); Loon does not import that file.

## Tests

`ArcSidebarImportTests` (LoonCore) read an invented Arc folder through a file access that fails the
test if it reaches outside that folder, Arc's real folder above all: two profiles, three spaces in
both container forms, favorites in each profile, folders five deep, custom titles, emoji and symbol
icons, two splits in one space, Today tabs, an easel, an unknown kind, a sidebar cut off mid-write,
an archive and a small History database. They check the decoding, the result item by item, that a
repeat import adds nothing, that a newer folder adds only new items under moved and renamed
folders, that Undo restores the library exactly, that a failed write leaves the file as it was, and
that a 10,000-item sidebar comes over whole; that test prints each step's time (`ARC-SIDEBAR-TIMING`)
for the figure above. `ArcFolderImportTests` (the hidden browser) check the offer showing once and staying
dismissed across a relaunch, File > Import from Arc and the launcher, the summary and Undo, the new
profile in File > Profiles, a sidebar Arc is saving, and that a library a test or check opens never
has an Arc folder unless `--arc-dir` names one.

`ArcExtensionsImportTests` (LoonCore) read invented extension folders through a file access that
fails the test outside the fixture: a manifest v3 extension with a service worker and `_metadata`, a
manifest v2 one with a background page in two versions (1.9 and 1.10, which sort the other way as
text), a `__MSG_` name, a broken manifest, Chromium's `Temp` folder, native messaging, a link
inside an extension, which refuses its copy without being followed, and a linked manifest and
`messages.json`, which are never opened. `ArcExtensionsImportTests` (the
hidden browser) check the summary, the list, that Bring Over copies only ticked extensions, newest
version only and without `_metadata`, into the mapped profiles, each turned off with nothing
granted, Undo staying through Review… and Bring Over, a repeat import, an update replacing a copy
that was turned on under the same id, which comes back off with nothing granted, and the review in
Loon > Extensions.

`ArcImportTests` (LoonCore) and `ArcImportFlowTests` (the hidden browser) cover the outline mapping
field by field on synthetic exports (nested and repeated headings, titled, bare and angle links,
duplicates, Unicode and internationalized addresses, line endings and a byte-order mark), skipped and
refused input with nothing written, repeat imports, a write failing mid-import, a reopened library,
the rest of the library left unchanged, the source file left unchanged, and the File menu flow
including cancel, refusal, the target profile and a relaunch. `ArcImportJourneyTests` (both) follow
what a person does over several imports: importing into a library with live pages, settling in and
importing newer exports, a folder moved to another profile, changes while the preview is open,
refused files between good ones, a failed import tried again, files cut short, and the IDs an import
gives, which are pinned so later versions still recognize earlier imports. `appendNodes`, the core command an
import uses to add many items in one pass, is checked against creating each item one by one. A test
imports a file at the 10,000-link limit and prints how long each step took.
