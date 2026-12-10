# Loon for macOS

`macOS/` is the Swift package that builds **Loon**, a native AppKit browser on the system
WebKit. It brings together the browsing shell, the durable organization model in
[`Packages/LoonCore`](core.md) and the extension host in [`Packages/LoonExtensions`](extensions.md):
spaces, nested folders, kept and temporary tabs, favorites, per-space customization, web apps in
their own windows and WebExtensions, with drag and drop between all of them.

## Requirements

- macOS 15.4 or later to run. WebKit's extension API (`WKWebExtension`) starts at 15.4, so the
  whole app requires it rather than shipping a build that silently lacks extensions.
  Built and tested on macOS 26 with Xcode 27.1 (Swift 6.4).
- Xcode (not only the Command Line Tools) to build. The scripts use
  `/Applications/Xcode.app/Contents/Developer` for their own process when `DEVELOPER_DIR` is
  unset, and never change the system-wide `xcode-select` setting.
- One third-party dependency: the Chromium Embedded Framework (CEF) 158 for Chromium profiles, the
  ready-made Apple silicon build, pinned by version and SHA-1 in `scripts/fetch-cef.sh`. The build and test
  scripts fetch it (about 140 MB) into `~/Library/Caches/loon-build/cef`, build its C++ wrapper library
  there with CMake, and link `macOS/.cef` to it. Otherwise the app links the local packages, AppKit,
  WebKit and the system SQLite.
- CMake, to build the CEF wrapper library once.

## Build and run

```sh
scripts/build-macos.sh            # release build -> macOS/.build/app/Loon.app (prints the path)
scripts/build-macos.sh --debug    # debug build
scripts/build-macos.sh --install  # release build, then copy it to /Applications/Loon.app
scripts/run-macos.sh              # build, then open Loon normally
scripts/run-macos.sh -- https://example.com
scripts/release-macos.sh          # a release: signed app, disk image, ZIP, checksums, symbols and notes
```

The app is signed ad hoc for local use, with the hardened runtime and only the camera and
microphone entitlements (a site still needs a per-origin grant in the tab), plus turning off library
validation: an ad hoc signature carries no Team ID, so the hardened runtime would otherwise refuse to load
the ad hoc signed Chromium framework. Every helper carries the same exception. `Contents/Frameworks` holds
`Chromium Embedded Framework.framework` and the five Loon Helper apps Chromium starts its processes from
(`scripts/chromium-runtime.sh`), each signed ad hoc with the entitlements Chromium documents for its kind of
process: JIT memory for the base, GPU, renderer and plugin helpers, and, for the plugin helper, unsigned
executable memory and code that is not Loon's. It is built for the
host CPU only, so the packaged app is Apple silicon (`arm64`) and macOS 15.4 or later; it does not
run on Intel Macs. It is not Developer ID signed or notarized; `scripts/release-macos.sh` signs and
notarizes a release copy once a Developer ID is set up ([release.md](release.md)). Its Info.plist claims `http` and
`https` links and HTML documents, so macOS lists it as a web browser; see [Default browser](#default-browser).
Only `--install` puts it in `/Applications`: `scripts/install-macos.sh` copies it to `/Applications/Loon.app`,
replacing only an earlier Loon there (an app with the same bundle identifier that is not running) and refusing
anything else at that path, a link included, then registers that copy with LaunchServices. Without `--install`
nothing is installed.

The app icon is packed from `macOS/App/AppIcon.png`. This original provisional loon mark is for
local review, not supplied seasonal artwork. It is not covered by the code license, and a source copy without it still builds: the app then names no icon, so macOS shows
its generic app icon and the empty page shows no mark. A site without its own icon shows its initial in
the sidebar either way, never the app mark. `PackagedAppTests` check whichever of the two the app was
built with.

A release build carries no path from the machine that built it: the script maps the source
folders' paths out of the debug info the compiler writes (the checkout and its `.build` keep real
paths so dsymutil can read the system modules' types) and strips the debug map and local symbols
(the linker records every object file by absolute path) before signing, so the signature seals
the stripped file. `--debug` keeps both. The same source builds the same unsigned executable
bytes from checkouts whose paths have the same length (`BuildHygieneTests` builds two and
compares them); checkouts of different path length still differ in the LC_UUID and in a few
immediates, because the compiler passes the length of the source file's path to its
escaping-closure check. Release packaging, checksums and notarization are described in [release.md](release.md).

Before stripping, a release build saves the debug symbols to `Loon.app.dSYM` beside the app
(for example `macOS/.build/app/Loon.app.dSYM`), so crash reports from that exact build can be
symbolicated with `atos -o Loon.app.dSYM` on the machine that built it. The dSYM shares the
executable's LC_UUID, is never put inside `Loon.app` and holds build machine paths, so keep it
local: do not ship or upload it with the app. The next build deletes it, so `scripts/release-macos.sh` keeps a
ZIP of it with each release ([release.md](release.md)).

A normal launch keeps its library in `~/Library/Application Support/Loom` (database
`loom.sqlite`) and saves downloads to `~/Downloads`. Nothing is imported from other browsers
until you ask: File > Import from Arc reads Arc's own folder, `~/Library/Application Support/Arc`, and
File > Import Arc Export File… reads an export file you choose ([import.md](import.md)). A launch with
`--data-dir` or `--background-check` has no Arc folder unless `--arc-dir` names one, so tests and checks
never read yours.
A library an earlier build left under the name Crest or CRS is moved there at launch; see
[Compatibility identifiers](#compatibility-identifiers).

**File Library.** The File Library button at the bottom left of the sidebar holds this session's
downloads, page captures and screenshots together in one list, newest first, with no split between them.
Resting the pointer on it for 0.3 s raises
**Recent files** from the strip inside the sidebar, over the lower tabs: up to six files of every kind
mixed, each with a 40 pt picture or file icon, its name, its age (or progress and Cancel while it
downloads, or why it failed) and, for a download, its size. The list stays while the pointer is on the
button or the list and goes once it leaves both, or on Escape once a row has the keyboard. Return or a double-click opens a file, a row
drags its file to a page or to Finder, the round folder button on the selected or pointed-at row shows it
in Finder, and the row's menu does the same. **Show all** opens the Library.

A click on the button, View > Show File Library (⌥⌘L) or the launcher's File Library opens the
**Library**: the sidebar widens over the page to 420 pt without moving or resizing the
page. A switch at its top, beside the window's buttons, chooses **Files** or **Archived tabs** with its count
(see [Library](library.md)). Under **Files** sit **Search files** and a date filter (**All Dates**, **Today**,
**Last 7 Days**), **Back** and **Capture Page…** at its foot, and between them a two-column grid of 4:3 pictures
(a capture's is the top of the page; an image or screenshot fills its box) or large file icons, every kind
together, newest first, grouped under Today, Yesterday and earlier dates. The arrows move through the grid,
Return or a double-click opens, ⌘F searches and Tab goes round the switch, search, filter, grid, Back and
Capture Page. Escape, Back or a click on the page returns to the tabs. A file moved or deleted since says so and
offers nothing to open or show. With Reduce Motion the Library and the list appear without moving; with Reduce
Transparency or Increase Contrast they are drawn solid like the sidebar.

A file's name in the list and the Library drops its copy marker such as (1), its extension and
underscores; a generic name such as document, download, IMG_1234, Scan or untitled instead takes the
file's Spotlight title, a PDF's own title or the date a photo was taken, read once from that file on a
low-priority queue, and stays as it is when none of those says more. A capture is named after the page it
shows. The site the file came from leads a recent file's second line. The original file name stays in the
tooltip and in search, and no file on disk is renamed.

**Screenshots.** Each screenshot macOS saves while Loon runs (⇧⌘3, ⇧⌘4, ⇧⌘5 or the Screenshot app) joins the
File Library in every profile. Loon watches the folder chosen under Options > Save to in the Screenshot app, or
the Desktop when none was chosen, looks it up again whenever Loon comes to the front, and lists only the files
macOS marked as screenshots (the `kMDItemIsScreenCapture` attribute), taken since Loon started; other files in
that folder are never listed. Renaming a screenshot in that folder keeps its one entry. macOS asks once whether
Loon may read that folder, the Desktop or Documents; until it is allowed, no screenshot is listed. A screenshot
saved only to the clipboard, or sent straight to another app, makes no file and is not listed. Hidden test runs
and background checks never watch the person's folders.

Beyond that folder, the File Library reads only the files Loon itself saved; it never lists the download folder
or any other folder. Downloads, captures and screenshots are not kept in the list after Loon quits, so it starts
empty at each launch. The button fills a ring while files download and shows a dot when one finishes, a capture
is saved or a screenshot arrives, while neither the list nor the Library's files are showing (the Library open on
Archived tabs shows no files). The launcher and the
Library never show at once. The download folder itself is shared by every profile, so the per-profile list is a
view and not a separation of files.

**Capture Page** (File > Capture Page… or ⇧⌘S, the Library's Capture Page…, or the launcher) saves a picture of the page
with the keyboard as a PNG, through the standard save sheet with the page's title as the name, wherever
you choose; nothing is saved without that choice, and the page is not reloaded. A tab or web app whose first navigation turns into a download never showed a page: a temporary tab
closes without an archive entry, a kept tab or web app (in a tab or its own window) keeps its row,
name and home with a blank address, so a download is not repeated at the next launch or reopen;
its blank page is titled with the web app's name until a page gives a title, and says that its address
gives a file to download. Go to Home Page still fetches it on purpose. A page that was already showing and then starts a
download is left as it is. An address's `name:password@` part is never shown in the
address field and never written to the library, to saved tab history (a page with it in its
history is not restored with that history) or to a download's quarantine record; the page itself
still loads with it as typed. A library from an older build that saved such addresses has the
`name:password@` part removed from them when it opens (see [core](core.md)); SQLite may keep the
old bytes in free space until it reuses that space, so this is not secure erasure.

| Option | Meaning |
|---|---|
| `--data-dir DIR` | Use another library directory. |
| `--downloads-dir DIR` | Save downloads somewhere else. |
| `--search-template URL` | Search URL with `%s` for the query (default: Google). |
| `URL ...` | Open these http(s) pages as tabs (each must have a host). |

## Filter lists

The ad and tracker blocker is built from copies of [EasyList](https://easylist.to/easylist/easylist.txt) and
[EasyPrivacy](https://easylist.to/easylist/easyprivacy.txt) in `macOS/App/FilterLists`.
`scripts/build-macos.sh` converts their network filters with `scripts/filter-lists-to-content-rules.py` into
`ContentRules.json` in the app, and prints how many rules it kept and why it left the others out: element
hiding, regular-expression filters, options WebKit cannot express (such as `csp`, `redirect` and
`removeparam`) and a `domain=` list that both includes and excludes sites. Exceptions (`@@`) are placed after
every blocking rule, because WebKit lets an exception cancel only the rules before it in the same list. The
converter refuses a result over WebKit's limit of 150,000 rules per list (`maxRuleCount` in WebKit's
`ContentExtensionParser.cpp`); the December 2026 lists give about 113,000.

`scripts/update-filter-lists.sh` replaces the copies with the current lists and converts them once to check
they still fit; the next build ships them. A source copy without `macOS/App/FilterLists` builds an app without
the blocker, and its View menu item says so.

The EasyList authors state that EasyList and EasyPrivacy are dual licensed under the GNU General Public License
version 3 or later and the Creative Commons Attribution-ShareAlike 3.0 Unported license or later
([licence](https://easylist.to/pages/licence.html)). Loon uses them under CC BY-SA 3.0 with credit to the EasyList
authors, in `macOS/App/FilterLists/NOTICE.txt`, which the app carries as `FilterLists-NOTICE.txt`. The converted
list is an adaptation under the same licence, not under Loon's Mozilla Public License.

## What’s New in a build

Use **Help > What’s New in Loon** for the local build’s notes. A changed content ID shows one
compact, dismissible sidebar notice. A new library, an existing library opening its first build with
notes, and a repeat launch are silent. This does not check for, download or install an update.

Maintainers: edit `macOS/App/ReleaseNotes.json` (plain title and body) and change its explicit `id`
when the notes should be announced. Run `scripts/build-macos.sh` to include that exact resource in
the next app. The build number alone does not trigger a notice. `scripts/release-macos.sh` refuses a release
whose notes id is the previous release's unless given `--same-notes`, and writes the notes into the release
as `release-notes.md` ([release.md](release.md)). A missing resource disables notes.
The last observed ID lives in `SeenReleaseNotesID` in the selected data directory, not global defaults.

## Default browser

Loon can be the Mac's default browser, so links in other apps open in it. **Loon > Make Loon the Default
Browser…** asks macOS to open `http` and then `https` links with the running Loon; macOS shows its own
confirmation, and nothing changes unless you choose Loon there. When macOS changes both with your first
answer it is asked once, and when you keep your browser it stops there. Once Loon opens both, the
item reads **Loon Is the Default Browser** and is disabled; macOS keeps this choice, not the library, so
the item follows what System Settings > Desktop & Dock > Default web browser says. A copy of Loon whose
Info.plist claims no web links (the background check's) cannot be chosen. Run Loon from
`/Applications/Loon.app` (`scripts/build-macos.sh --install`) before choosing it, so the choice keeps
naming an app that later builds into `macOS/.build` do not delete.

Once per library, after the first window of a launch shows, the sidebar offers **Make Loon Your Default
Browser** (**Make Loon Default** in a narrow sidebar) above the space bar, unless Loon already is the
default. The offer asks macOS as the menu item does; its × dismisses it. Once you choose either, or use
the menu item, it is gone from every window and does not come back: the library records it in the
`meta` row `default_browser_offer`. A library that cannot be written makes the offer again at the next
launch. Hidden test runs and background checks never make the offer and never ask macOS.

A link another app hands over opens in a little window, or as a new tab in the front window's space with
**Loon > Links > Open Links from Other Apps in a Little Window** off (see **Little windows** below). Loon claims HTML
documents only so that macOS lists it as a browser: it opens web addresses only, so a file macOS hands it,
such as an `.html` file double-clicked in Finder, is not opened, and the sidebar says so.

## Using Loon

Swipe two fingers **left over the tab list or Favorites tiles** for the next space, or right
for the previous space. Both directions wrap in the same order as the Spaces menu and
Control-Command-Left/Right. Vertical scrolling and page history do not switch spaces. Drag the sidebar divider to resize; each space keeps its own width.

**The sidebar** shows one space at a time. Profile favorites sit above the current space's
tabs, with no profile badge. Under them the space's heading shows its icon and name: a click opens the
sidebar look editor, and a double-click renames the space in place (Return keeps the new name, Escape the old one).

**The address field** at the top of the sidebar shows the site of the page while you are not editing it: a lock
for HTTPS (or the page's other security glyph: a warning for plain HTTP, the info glyph for a page on this Mac),
then the host without a leading `www.`, in medium weight. A long host is cut at its start, so the end of the
domain stays in view. An IP address or a loopback name such as `localhost` keeps its port, other hosts drop it;
a file shows its name; an address's `name:password@` part never shows; an internationalized host shows in the
same ASCII (`xn--`) form as the full address. An address without a host, such as `about:blank#…` or a `blob:`
page, has no site and shows whole from its start, in regular weight. The tooltip is the full address. A click or ⌘L shows the full
address, all selected, for editing, and Escape shows the site again. With the pointer over the field, a copy
button at its right copies the full address, as does **Edit > Copy Link** (⇧⌘C) whatever has the keyboard.
A secondary click on the field at rest opens its menu, with **Allow Ads on This Site** (see below).

**Page commands** act on the page with the keyboard (the focused side of a split), from the menu bar or the
launcher, and are off while it is blank, failed or crashed. **File > Print…** (⌘P) opens macOS's print panel,
whose PDF menu also saves the page as a PDF. **File > Share…** opens the system share menu with the page's
address and title. **Edit > Copy Link as Markdown** (⌥⇧⌘C) copies `[title](address)`, the address as Copy
Link gives it and the title's square brackets escaped. **Tabs > Duplicate Tab** opens the same address as a
new temporary tab just below the page, or at the top of the Tabs list for a kept tab or favorite, and shows
it; the page itself stays loaded. A page row's menu has Duplicate Tab and Copy Link as Markdown for that
row's page, loaded or not. Print, Share and Copy Link as Markdown work in web app windows too.

**The bar at the bottom** has the File Library button at the left, one button per space in the middle
(the current one filled and underlined) and **+** at the right. **+** opens a menu of New Tab (⌘T),
New Split (⌃⇧=), New Folder (⌃⌥⌘N), New Easel (⌃⇧E) and New Space (⌃⌘N). A space
button's menu has Customize…, Rename, Edit Sidebar Look…, New Space, Move Left, Move Right and Delete Space….

- **Favorites** belong to the profile and appear in every one of its spaces, as small tiles at the top:
  each tile shows only its site's icon, 16 pt, or the site's initial on a color that stays the same for that site when it has none, with the title in its tooltip and
  for VoiceOver, on the selection plate while its page is shown and quieter while it is closed.
  Three tiles fit a row at every width the sidebar can have. Site artwork is larger than the navigation
  symbols; a small corner badge marks a favorite that belongs to a split. With no favorites the tiles take no
  room; while you drag a tab or app from the sidebar an empty tile offers a place to drop it.
  An HTTPS main document, ordinary tab or favorite, can supply a raster icon or PNG touch icon
  it names on any HTTPS host, or its own `/favicon.ico`, read as soon as its head is parsed rather than
  after slow images finish the page. Loon reads at most two declarations, from the head's first 64 icon
  links wherever they sit among its other links (a head may name dozens of alternate-language pages
  first), and `/favicon.ico`; a declaration it never requests, such as one on a port web pages may not use, takes
  no place. An icon on the page's own origin is read inside that page under its network policy,
  without cookies, referrer or redirects; one that answers with a redirect (Google's sign-in page sends its
  `/favicon.ico` on to `www.google.com`) is then read the way an icon on another host is. An icon on another host is a request from Loon itself that
  shares nothing with the profile: no cookies sent or kept, no stored passwords, no cache and no
  referrer. It may follow that host's redirects to other HTTPS hosts, never to plain HTTP or to a port
  web pages may not use, so a visited page can lead Loon to contact the hosts its icon declarations
  name and any they redirect to. Once that page is closed, reloaded or replaced, Loon cancels the
  request, follows no further redirect and starts no other for it. That request would not pass through an extension's blocking rules, so
  in a profile with an enabled extension allowed `declarativeNetRequest` or
  `declarativeNetRequestWithHostAccess`, Loon makes none, and stops one under way once such an extension
  appears: only the page's own-origin declarations and `/favicon.ico` are read, no redirect is followed, and a site
  with no own-origin icon shows its kept artwork, or its initial when none is kept. Turning that
  extension off lets the next visit try the skipped icon at once.
  Either way it is at most 128 KB of PNG, ICO, WebP, JPEG or GIF, and no
  icon service is asked. Rows and tiles draw icons at 16 pt. A site without artwork of its own shows
  the artwork kept for the same host with or without `www.`, or for a parent host (a sign-in page on
  `accounts.example.com` shows `example.com`'s), from the moment its page starts loading, until its own
  arrives; a sibling such as `mail.example.com` lends nothing. While a page with kept artwork loads, its
  row and tile show that artwork instead of a spinner. Bad or missing artwork shows the site's initial.
  Once per launch for each site, and again for the sites an Arc import adds, Loon also fetches an icon for
  each kept tab, web app and favorite whose site has none:
  it reads the first 256 KB of the row's home page for the icons its head declares, else asks for
  `/favicon.ico`, at most four sites at a time, under the same rules as an icon on another host (no
  cookies, referrer, cache or stored passwords, at most 128 KB, and none in a profile whose extensions
  may block requests). Other unopened pages and unvisited sites trigger no requests. A row's icon follows its tab to another site. A look cut short because the page replaced
  itself (as a search results page does right after it loads) is tried again on the page that replaced
  it. A profile retains at most
  1,000 origin thumbnails on disk, only for origins referenced by its stored open or kept rows. Closing
  or navigating away from the last reference prunes its file. Misses back off for ten minutes while
  remembered. Removing the profile removes its artwork.

- **Kept** is the space's tree of kept tabs, web apps and folders. Folders nest without limit.
  Clicking a folder or its disclosure triangle opens or closes it; the folders inside a closed folder
  keep their own state for when it opens again.
  A kept tab remembers its home page, the address it was kept with (Go to Home Page and Make This Page Its Home in
  its menu). Closing a kept tab or a favorite (⌘W or its close button) unloads its page and, as in Arc, sends it back
  to its home page: the row stays, quieter (dimmer title and icon), with the home page's title, and clicking it opens
  the home page, even when it was the last page in the window. Unlike Arc, the page it was left on is one Back away:
  Loon restores its saved history first and then goes to the home page. One closed at its home page simply reopens
  there. A kept tab with no home page (from an older library) reopens where it was left. ⌘-click on the row's icon
  opens the page the tab shows as a new temporary tab at the top of the Tabs list, with its history and without a
  reload when the page is loaded (its page moves to the new tab), and sends the kept tab back to its home page, closed
  and with no history; it does nothing for a tab at its home page or in a split view. Web apps keep their page when
  closed.
- **Easels** are kept items too: File › New Easel (⌃⇧E), New Easel in the sidebar's **+** menu or in the menu
  of the kept items adds one at the end of the kept items and shows its canvas where a page would be. **Note** adds a
  note to type into, **Picture…** adds image files, ⌘V pastes a picture and image files or images
  can be dropped on the canvas (the canvas takes the keyboard when the easel opens), and
  **Snapshot of a Tab** pictures any open tab of the easel's profile with a page loaded, in any
  window, space or folder, with its title and site under it (the list is read each time the menu opens);
  the picture goes to the easel it was chosen on, even if another is shown before it is taken, and a
  page that closes, goes elsewhere or loses its document (its content process ended) before its picture
  arrives adds nothing. Drag an item to move it (a note by its top strip), drag its
  bottom right corner to resize it, click it (a note's text too) to bring it to the front, and press Delete (or
  Remove from Easel in its menu) to remove it. Pictures are decoded and saved again as PNG files,
  at most 2560 pixels on the longer side, in `Profiles/<profile>/Easels/<easel>/` in the data
  folder; removing an item, deleting the easel or deleting its profile removes them, and files the
  library no longer names are removed at the next launch (only item pictures in Loon's own folders, never
  through a linked folder, the profiles folder included). Typed note text is saved when typing pauses, when the note loses the
  keyboard and when the window closes; text whose save fails stays as typed and is saved next time,
  and closing the window (from Loon or an extension) or quitting while it still cannot be saved asks before
  losing it.
  ⌘1 to ⌘9 and next and previous tab skip easels. An easel moves between the spaces of its
  profile, never into Tabs, Favorites, a split view or another profile, and deleting one asks first.
  Arc import makes no easels.
- **Tabs** are temporary, below a thin line (shown while there are kept items to set apart) and a New Tab
  row, which opens the [launcher](command-bar.md). New tabs open at the top. Closing one moves it to the archive, and
  Reopen Closed Tab (⇧⌘T) brings it back with its history. Temporary tabs left idle are archived
  after the space's interval (12 hours unless changed).
  **Clear**, at the right end of the New Tab row while the pointer is over it, archives at once every
  temporary tab of the space that no window shows, as closing each would; **Tabs > Clear Tabs** (⇧⌘K, as
  in Arc) and the launcher's Clear Tabs do the same. Pages on screen stay: each window's shown page, every
  pane of the split it shows and web app windows. Clear shows only when there is a tab to archive, and VoiceOver reads it as
  "Clear tabs" with the count. A notice then says "Archived 3 tabs" and offers **Undo** for ten seconds,
  which puts them back in their places with their history (and a split they made up); after that they stay
  in the archive, where Reopen Closed Tab and the Library's **Archived tabs** find them. Kept items are never
  cleared.
- **Peek.** A link to another site clicked in a favorite or a kept tab (or web app), or any link clicked
  with ⇧, opens in a Peek, as in Arc: a rounded panel over the page area, 90 % of its width and height,
  over the page dimmed, with its own page in the same profile. Another site means another registrable
  domain under Mozilla's [Public Suffix List](https://publicsuffix.org) (bundled, MPL-2.0), not another
  host, so a link from docs.google.com to drive.google.com stays in the tab, where Arc peeks; temporary
  tabs follow every link without ⇧. Meeting links (meet.google.com, zoom.us, teams.microsoft.com) never
  peek. The Peek's bar names the site and has **Close**, **Copy Link**, **Open in Split View** and **Open
  as Tab** (⌘O, also File > Open Peek as Tab). Escape, ⌘W or a click on the dimmed page closes it and
  releases its page; so does selecting another tab or space. Open as Tab makes the same live page a
  temporary tab at the top of Tabs and shows it, with no reload; Open in Split View puts it beside the page
  it came from (or adds it to the split shown). Links inside a Peek stay in it; a popup from it opens as a
  tab, and so does the Peek itself when its page asks something (a dialog, the camera or microphone), so
  the question shows. A window has one Peek; another link replaces it. ⇧⌘T right after closing a Peek
  reopens it with its history; once a tab is archived after it, ⇧⌘T reopens archived tabs as before. A
  Peek's page has no row and is never saved. **Loon > Links** holds two ticks, both on by default as in
  Arc: **Peek Other Sites from Favorites and Kept Tabs** and **Shift-Click Opens Peek**, saved in the
  library's folder (`LinkSettings.json`). Maintainers refresh the list with
  `scripts/update-public-suffix-list.py`, which writes `PublicSuffixRules.swift`.
- **Several rows at once**, as in Arc. ⌘-click adds a row to the selection or takes it out, and ⇧-click
  selects the rows from the last one clicked to this one, across folders and from the kept items into the
  Tabs; folders themselves are never selected. ⇧-arrows and Select All in the list do the same. The page
  shown is the one last clicked, and a click without a modifier goes back to one row. VoiceOver reads how
  many tabs are selected. While several are: ⌘W closes them all (temporary tabs are archived, kept ones
  close and keep their rows) with the notice "Archived N tabs" and Clear's Undo; ⌘D keeps them (or, when all
  are kept already, unkeeps them to the top of the Tabs); ⌥⌘G (**New Folder with Selection**) puts them in a
  new folder; **Open in Split View** makes two to four of them a split; Copy Link (⇧⌘C) copies their
  addresses one per line and ⌥⇧⌘C their Markdown links. A selected row's menu offers these with the count,
  plus Move to Space and Move to Folder, which move them together in their order, and **Copy N Links**, which
  turns into its Markdown twin while ⌥ is held. Dragging one of them moves them all, in order. Each of these
  is one change to the library. ⌘-click on a kept tab's icon still opens its page as a new tab.
- **Sleeping pages.** A page out of view keeps its memory until it sleeps: its history is saved (a Chromium
  page's is not; it wakes at its address) and its
  page released, and its row stays, quieter. Sleeping is not closing: a kept tab that sleeps keeps its place. Selecting it loads it again at
  the same address with its back and forward history and scroll position; typed text and the page's
  script state are not kept. A page sleeps after 30 minutes out of view, and while macOS reports memory
  pressure the page seen longest ago sleeps at once and one more every 5 seconds. Favorites sleep only
  under pressure, after every other page. A page never sleeps while it is on screen (every pane of a
  split and every web app and little window too), was on screen in the last 2 minutes, plays sound or video, is
  in full screen, uses the camera or microphone, took typed, pasted or dropped text (in any of its
  frames) or any key press since it loaded, is loading, waits on a dialog, runs a download it started,
  or has no history Loon can save (one with a password in an address). A page that does not say within
  a second whether it plays sound counts as silent: WebKit suspends pages out of view, but never one
  playing sound. A muted page that still plays counts as playing.
- **Sound, camera and microphone.** A row whose page makes sound shows a speaker; clicking it mutes or
  unmutes the page, as does Mute Tab in the row's menu. WebKit has no public page mute, so Loon mutes the
  page's `<audio>` and `<video>` elements from a script world of its own that the page cannot see, in every
  frame, and mutes again an element the page unmutes. A mute lasts while the tab stays on the same site
  (its subdomains included), ends on a page of another site and is kept in memory only. Sound made through
  Web Audio, by a player the page never adds to its document or inside a shadow root is out of the script
  world's reach and keeps playing; on a page where WebKit reports playback that no element explains, the
  speaker's tooltip says muting can’t silence its Web Audio. A row also shows a green camera or an orange
  microphone while its page uses them (slashed while the page has paused them), from WebKit's camera and
  microphone capture state. While a page of the window's profile that no window shows makes sound, a strip
  above the space bar gives its icon and name, Pause (Play again for media Loon paused) and Show, which
  brings the page up in this window; with several it shows the one that started most recently and a count
  of the others. Every 2 seconds Loon asks WebKit whether each page on screen, or already playing, plays, for
  the sound the script world cannot see; it leaves other pages alone, since asking wakes a page WebKit
  suspended. Picture in Picture is not offered: on macOS public WebKit gives an app no way to allow
  it. A page's own `requestPictureInPicture()`, from Loon's script world or the page, is refused with
  `NotSupportedError`, `webkitSupportsPresentationMode('picture-in-picture')` is false so WebKit's video
  controls show no Picture in Picture button, and `WKWebViewConfiguration.allowsPictureInPictureMediaPlayback`
  is iOS only (checked on macOS 26 with the macOS 27 SDK; the API surface is the same on 15.4).

Empty groups say nothing: an empty space shows only the New Tab row (VoiceOver still names the kept and
tab sections), and New Folder, New Tab and New Web App… are in the menu of the space below the rows, the
File menu and the launcher; New Folder and New Tab are also under **+**. New Folder puts the folder just
after the selected kept item, inside its folder (opening it if it is closed), or at the end of the kept items when no kept item is selected. A row's title is one line and runs to the row's end unless its close button
or badge is showing. A row shows a page's short name rather than its whole title: a search results page
shows what was searched for, a site's front page shows the site's name, and other pages leave out the
site's name, a leading unread count like (3) and the separators, then cut at the last colon or dash that
fits rather than ending in an ellipsis. The row shows only that name, never the site, which its icon
shows; VoiceOver hears the site after a name that left the site's name out. Rows are 38 pt tall (30 pt in
compact mode), one every 40 pt, with the 16 pt icon and a 14 pt title 10 pt after it, measured against
Arc's rows. A name you set
with Rename always shows as you typed it. The original title and address stay in the row's tooltip and
in launcher search; nothing saved changes. Rows draw at once with the title, and short names fill in
from a low-priority background queue, worked out on this Mac from the title, the address and the name the
page gives its site, kept in memory for the session only. The launcher and the split picker show the same
short names. The selected row shows its close button. Below a 260 pt sidebar each level of folders
indents less, down to 6 pt at the narrowest, so titles deep in a tree (an Arc import often nests five
levels) keep room. The sidebar is shown at least 180 pt wide and at most 320 pt, and never wider than two
fifths of its window (a 736 pt window shows at most 294 pt); the divider stops at both ends. A library from
an earlier build that saved a narrower width (down to 160) or a wider one (up to 640) shows at the nearest
of those limits and keeps its saved width until you move the divider.

**An empty window.** A window with no tab to show, a new window with none or one whose last tab was closed,
archived or moved away (a closed kept tab leaves its row, but nothing open), opens the
[launcher](command-bar.md) for a new tab with the keyboard in it, exactly as ⌘T would. Escape dismisses it
and leaves the empty page; it comes back only after the window has shown a tab and is empty again. A launch
that restores a tab shows no launcher.

The footer shows a button for each space, including a single space, beside Downloads. A space without
an icon shows the first letter of its name. The current space has a short underline. Click a button to
switch, or drop a tab on it to move the tab. Tab from the sidebar's list reaches the current space's
button, and the arrow keys then switch to the space on either side. Every space stays in view and the
strip never scrolls: its buttons narrow from 26 to 16 pt, then every space but the current one becomes a
dot (about ten fit a 180 pt sidebar), then the dots wrap to a second row. A dot keeps its space's name
as tooltip and VoiceOver label, its menu and drops. The pointer over **+**, the File Library button or a
space shows a 28 pt rounded fill, darker while pressed. Right-click a space for its commands.
The Spaces menu, swipes and shortcuts still work. Use **File > Profiles**
to switch, create, rename, reorder or remove a local profile. These operations do not sign in to sites.
While Settings or a web app's window is in front, **File > Profiles** and **Tabs > Split With Open Tab** act on
the browser window nearest the front.

**The page island.** The page has an 8 pt inset and rounded corners in both windowed and
browser full-screen modes. In Tinted Glass the inset takes the sidebar look's tint; in Neutral Glass it is a quiet gray that
stays distinct from a white page. Split commands live in the Tabs menu, tab context menus and the sidebar's **+** (New Split), not the New Tab
row. The sidebar toggle is separate from Back, Forward and Reload. Tuck the sidebar with the toggle or
⌃⌘S: nothing replaces it. While the sidebar is tucked the pages fill the window inside the 8 pt inset, with
no strip, title bar or page bar, and the native window controls hide until the sidebar peeks. Rest the
pointer for 0.15 s on the window's leftmost 6 pt, or drag a tab there, and the whole sidebar (toolbar,
address field, favorites, list and bottom strip) slides in over the page in 0.2 s, floating 8 pt from the
window's top, left and bottom at the space's sidebar width, with the window controls on it; Reduce Motion
fades it instead. The page is never resized or reloaded, and clicking a row switches the page with the peek
still out. The peek stays while the pointer is over it or while one of its menus, a rename, the address
field, a drag, the launcher, the File Library, a popover or a sheet is open, and slides away 0.4 s after the
pointer leaves. Its sidebar button, ⌃⌘S or View > Show Sidebar docks the sidebar again; full screen peeks the
same way. Page history shortcuts still work while it is tucked. The native window title remains available
to macOS and the Window menu. WebKit owns web content fullscreen.

**Drag and drop.** Drag tabs, apps and folders within and between the groups, into folders at
any depth, favorites' tiles into the list or between each other, tabs and apps onto the tiles, onto a space's button (holding there opens that space so the item can be placed
exactly), and into another window. While dragging, Loon asks the core whether the drop is
allowed: a folder cannot go inside itself, folders and apps cannot go in Tabs, and folders cannot
be favorites. Refused drops show why and change nothing. Links dragged in from a page open as
tabs where they are dropped. When items leave the sidebar because they moved to another space or
profile, by a space's button, Move to Space or a menu command, a short notice under the address field
says where they went (VoiceOver reads it too); a move the sidebar shows needs none.

**The same page keeps running.** Moving a tab within its profile, between folders, sections,
spaces or windows, keeps the very same web view: no reload, scripts and typed form input intact,
the same identity for extensions.

**Split view** shows two, three or four pages of a space together in one window, such as a document
on the left and a chat on the right: two or three side by side, four in two rows of two.
To put two open pages side by side, select the first, choose **Tabs > Split With Open Tab**, then the second page's name. The chooser includes live pages
in this window and space, including those in collapsed folders. Tabs with the same title show
their site and path; identical copies are numbered. Use **Add Open Tab** to add a third or
fourth page. **Tabs > Open in Split View** (⌃⇧=) adds an empty pane at the next spot at once, growing the
window if it must, headed “Search or enter address” with Back and Forward off, and opens the **Add Pane**
launcher inside it, narrower in a narrow pane. The selected tab's row menu has the same entry (Open in
Split View, or Add Pane to Split View with a split on screen). Choose another open tab of this
space, paste an address, or type a search. Nothing is saved until you choose: Return on an empty field with
no selection does nothing, and the empty pane is never saved, so it is gone after a relaunch. Escape, or the
empty pane's ×, removes it and puts the pages, their widths and the window's size back as they were (where you moved the
window, and a size you gave it while the pane waited, are kept; zoom or full screen and back changes
nothing of this, and growth cancelled while zoomed or full screen goes once the window is back); closing the window does the same, and the
size the window grew to for the pane is never saved as its frame. The panes start the wait with even widths; widths you drag while it waits are saved only with your
choice, and widths you dragged just before you split come back if you cancel. ⌘T or a
click in another pane closes the launcher and leaves the empty pane waiting; click it, or choose Open in
Split View again (even with the ⌘T launcher open), to open the Add Pane launcher in it; that click only
opens the launcher and never picks a result under the pointer. An address or search creates one tab in the new pane. If the panes cannot fit even after growing the window,
or stop fitting while the empty pane waits, Loon removes it and tells you instead of opening the page
elsewhere. Open in Split View in another row's menu puts that tab beside the selected page instead, and with a split on screen a row's Add to Split View
adds it as the next page. Every pane is the same live page as its tab, so joining, reordering, resizing
or leaving a split never reloads a page or loses what was typed.

- **Dragging a page onto the page area.** Drag a tab, kept tab, web app or favorite from the sidebar
  over the page on screen: its left or right third lights up in the space's accent, and dropping there
  puts the dragged page on that side, as in Arc. With a split on screen, the left and right thirds of
  each pane are drop places too, before or after that pane's page, up to four pages in the usual
  layouts (two or three side by side, four in two rows). A page already in the split moves to the place
  it is dropped on; dropped where it already is, nothing happens. A link dragged out of a page (or from
  another app) and dropped on one of these places opens there as a new temporary tab; over the middle of
  a page the page takes it, as before. A sidebar page let go over the middle of a page does nothing. The
  dropped page is the same live page, never reloaded, and takes the keyboard. A drop that cannot make a
  split (a folder, an easel, a page of another profile or space, a web app that opens in its own window, a
  fifth page, more than one page at once, or a window that cannot grow enough) lights nothing, says why
  over the page, and changes nothing.
- **⌥-click.** ⌥-click on a sidebar row, a half of the split row or a favorite opens that page in a split
  beside the page on screen (after the last page of a split), without selecting it alone; a page already on
  screen just takes the keyboard. ⌥-click on a link in a page opens the link as a new temporary tab just
  after that page, rather than downloading it. A web app window opens such a link as a new tab. Refusals
  are the drop's, said the same way.
- **Focus.** Clicking a page, or anywhere in its pane, gives that pane the keyboard: the address
  field, back, forward, reload, find, zoom and ⌘W act on it. Docking the sidebar from its peek leaves the
  focused pane as it was. Focus Left Side and Focus Right Side
  (⌃⇧⌘← and ⌃⇧⌘→), and with four pages Focus Pane Above and Below (⌃⇧⌘↑ and ⌃⇧⌘↓), move it to the
  neighbouring pane from the keyboard; none uses VoiceOver's Control-Option. The focused pane is
  outlined in the space's accent. Each rounded pane has its own Back, Forward and Reload controls
  and a small site label (host and port only). **Remove Pane from Split** (×) keeps the loaded tab and its
  form or history; it only moves the keyboard if you remove the focused pane. An untouched temporary blank
  is discarded. A single page has no pane header, with the sidebar shown or tucked. A dialog, permission request or find bar
  stays in its own pane; a dialog in another pane does not take the keyboard.
- **Dividers** have a short handle in the center. Drag anywhere along a divider to change the widths
  of the pages on either side of it (two
  side by side stay at least 320 pt wide, three at least 260 pt, and with four pages each row has its
  own divider and the rows, at least 200 pt tall, have one between them); the shares are saved. A split
  page's row menu, and the Tabs menu for the focused page, have Remove from Split View, Swap Split Sides
  (two pages; each keeps its width) or Move Left and Move Right in Split View (more pages; the two trade
  places, each place keeping its size), and Close Split View. VoiceOver reads each divider as a
  splitter it can adjust.
- **New tabs.** ⌘T (or ⇧⌘A, or the New Tab row) opens the launcher over the pane with the keyboard: centered
  in that pane, as wide as usual or the pane's width less 32 pt. What it opens goes in that pane: a typed
  address or search and a blank tab (Return with nothing typed) become a new tab there, and a page of the
  space found in the list moves there as the same live page. The page that was in the pane leaves the split
  and stays in the sidebar as an ordinary tab, still open (a blank tab nobody typed in is removed); the
  other panes and every share stay as they are. A found page that is already in the split, or lives in
  another space, is shown where it is. A pane too narrow for a 280 pt launcher (three side by side in a
  small window) gets the launcher in the middle of the page area, still for that pane. Escape changes nothing.
- **The split's row.** When every page of the split is a tab or web app in the same sidebar list (the
  Tabs, the top of the kept items, or one folder), the sidebar shows the split as one rounded row in the
  place of the first of them, split into two to four equal halves in the split's order, each with its
  page's 16 pt icon and short title (a half too narrow for words shows its icon alone). The focused pane's
  half is outlined in the space's accent. A click on a half shows the split and gives that pane the
  keyboard; choosing the row with the keyboard brings back the page that had it. The pointer over a half
  shows that page's close button. The row's menu is the menu of the half under the pointer, with
  **Separate Split** in place of Close Split View: it gives each page its own row again. Dragging the row
  up or down moves every page of the split together; dragging a half sideways pulls that page out, and
  wherever it is dropped (or let go off the row) it leaves the split, except over the page area, where it
  moves to the drop place or, refused, stays as it was. VoiceOver reads each half as its
  page with its place in the split. Nothing new is saved: the row follows from the split and the lists.
- **Leaving and coming back.** Selecting another tab shows it alone; the split's row stays, with no half
  outlined. A page of the split that is a favorite or sits in another list (one kept, one in Tabs) keeps
  its own row or tile with a badge instead (halves for two pages, the split's shape for more; VoiceOver
  says "in split view on the left", "in the middle" or "at the top right"); selecting any of them shows
  the split again. A popup, or a link opened with ⇧⌘-click, opens as its own tab; a ⌘-click opens a background tab
  and keeps the split. A new tab that was left blank is removed when you leave the split.
- **Ending it.** Choose **Close Split View** (**Separate Split** on the split's row) in the context menu of any page in the split, or choose **Tabs > Close Split View**.
  The focused page stays on screen and the other loaded pages remain open, without reloading. Closing a page
  (⌘W or its row's close button), removing it, moving it to another space, window or profile, deleting
  it or setting a web app to open in its own window takes it out of the split: the others stay
  together (three side by side when one of four leaves, sharing the width equally; two keep their
  shares relative to each other), and a split left with one page ends, that page on screen alone. The
  keyboard moves on only when the page leaving had it, to the next page in reading order (else the
  previous one). Reopening a closed page shows it alone.
- **Windows.** While a split shows, the window cannot be made smaller than the sidebar and every pane
  need, and opening one in a smaller window grows it within its screen. A window that cannot get that
  big (for example in full screen on a small display) shows the focused page alone and says so;
  enlarging it, or hiding the sidebar, shows them all again. A new window on the same space does not take
  the pages another window shows; selecting one of them there moves them all.
- **Limits.** Four pages at most, in one space and one profile, and one split per space; two or three
  are always side by side and four always two rows of two, whatever the window's size. The split's
  pages, their order, their shares and the focused page are saved and come back after a relaunch or a
  crash, but there are no named, reusable layouts and no splitting inside a pane. Web app windows have
  no split view. Every page of a split is in the window, so all of them run at full speed, as a page on
  screen does. A library this build has upgraded can no longer be opened by builds
  from before site completion (see Site completion). In a library they can open, builds from before larger
  splits show a split of two pages, and show a split of three or four as the selected page alone, leaving its
  record as it is.

**Profiles** are the boundary for cookies, sign-ins, site data and extensions. Each has its own
WebKit data store and extension host.

**Chromium profiles.** **File > Profiles > New Profile** asks which engine the new profile's pages run on:
WebKit, the engine Safari uses and the choice it starts on, or Chromium, the engine Chrome uses. The engine is
fixed for the profile's life, and **Rename Profile…** shows it. A Chromium profile's pages sit in the same sidebar,
windows, split views and launcher as WebKit pages, with the same loading, history, find, zoom, dialogs,
permission requests, file choosing, downloads (quarantined), crash view, pictures and site icons. They
sleep as WebKit pages do, but a slept Chromium page wakes at its address without its back and forward history
or scroll position.
Chromium starts the first time such a profile shows a page; a session with only WebKit profiles starts no
Chromium process. Each Chromium profile keeps its cookies and site data in its own folder,
`Chromium/<profile>` in the data folder, removed when the profile is deleted. Not yet in Chromium
profiles: a tab's back and forward history after it sleeps or Loon restarts, extensions, the ad and tracker blocker,
Peek, ⌥-click (split) and ⌥⌘-click (little window) on links, dropping a page or link onto the page area to
split, the sidebar's sound and camera controls, and H.264, AAC or DRM video (the ready-made CEF build leaves those codecs out). A private window
opened from a Chromium profile runs on WebKit, as every private window does. Print shows Chromium's own
print panel. Moving a tab between profiles of different engines
reloads it, as any move between profiles does. Moving a tab into another profile asks first: the page
reloads using that profile's sign-ins and site data, and the sign-ins, history and form data of
the profile it came from are not carried over. Deleting a profile asks first and removes its
spaces, kept items, extensions, site data and the website storage its extensions kept. The library records the deletion.
Loon asks WebKit to clear the deleted profile's queued cookies before removing its named store,
extension storage and folder. Other profiles' sign-ins are not cleared.
WebKit refuses while it is still using the store (a site's service worker can keep it busy for
several seconds), so Loon tries again after longer and longer pauses. Whatever is left when Loon
quits, crashes or runs out of attempts is removed on the next launch, and Loon says so if an
attempt keeps failing; the record goes only once the data is gone.
WebKit's public API leaves some of its own records of an extension, such as remembered permissions, and Loon
does not delete WebKit's private folders. A download that is already running when a profile is deleted is not
cancelled: it can finish saving to the download folder while the removal waits.

**Private windows** (File > New Private Window, ⇧⌘N) are for browsing that leaves nothing behind. Each
private window has its own WebKit website data store that lives only in memory, so it shares no cookies,
sign-ins, caches or site data with any profile or with another private window, and all of it is gone
when the window closes. Its sidebar is one dark fill with a "Private" heading and the window's own tabs:
no spaces, favorites or kept items, and Keep, Favorites, folders, Move to Space, web apps, easels and
Arc import are not offered. ⌘T, ⌘W, ⇧⌘T, find, zoom, split view, Peek and the File Library work as in any
window; History is not offered, and ⌥⌘-clicking a link opens it as a tab of the private window, not in a little window. Nothing
of it is written to the library or the data folder: no rows, archive, site suggestions, remembered zoom,
history, saved icons or recent files. A download still saves to the download folder and shows in the
private window's File Library; macOS records where a downloaded file came from, as it does for every
download. Closing the window or quitting discards it, and since nothing was saved a crash leaves
nothing to restore. ⇧⌘N in a private window opens another one, each with its own data.
Ads and trackers are blocked there as in every window. View > Block Ads and Trackers in a private window turns
the library's one switch. Allow Ads on This Site works there for that window only: the site's ads load in its
pages until the window closes, and neither the library nor another window learns of it.
Extensions of the profile whose window ⇧⌘N was pressed in run there only when they are opted into
private windows in Loon > Extensions…; others do not run in it, cannot see it or its tabs, and their
buttons are not shown. An opted-in extension can read a private window's tabs, but its requests to
open, show, close, pin, mute or duplicate a tab there, or to focus or close the window, are refused.
Links that other apps open go to a little window or an ordinary window, never to a private one. Loon > Links
settings changed in a private window are the library's, as in any window.

**Page zoom** (⌘= or ⌘+ to zoom in, ⌘- out, ⌘0 for actual size, also in the View menu) goes from
30% to 500% and is remembered per profile for each site: an HTTP(S) origin, meaning the scheme, host
and port, never the page's path, query or any user name or password. Other open pages of the site
in that profile, in browser and web app windows alike, follow at once; new pages of the site, pages
reached by a link, redirect or back and forward, and pages restored after a relaunch open at the
site's zoom, and every other site at actual size. Zooming never reloads a page. Actual size forgets
the site, so only sites shown at another zoom are recorded; deleting a profile forgets its zooms.
Pages that are not HTTP(S) can be zoomed but keep no zoom. The zoom belongs to the page on screen:
while a slow navigation is still loading, zooming changes and records the site of the page still
shown, never the destination's, and the destination takes its own zoom only when it commits.
A tab, web app window, restored page or popup whose view is created for a site with a remembered
zoom starts at that zoom before its first document loads, so the first layout is already at it. That
uses the address the view is about to load (for a popup, the address it was asked to open, never
its opener's zoom; a popup with no address starts at actual size); a redirect to another site is
corrected when it commits.
A page that replaces the one on screen still takes its zoom at commit, so its first layout can
happen at the old page's zoom.

**Ad and tracker blocking** is on from the start, in every WebKit profile, for browser tabs, web apps and popups;
Chromium profiles do not block yet, and **Allow Ads on This Site** is unavailable on their pages.
Loon blocks the requests that EasyList and EasyPrivacy name, so pages load fewer scripts, images and frames and
use less memory. **View > Block Ads and Trackers** turns it off or on again for every profile; the choice is kept
in the library and pages follow it from their next load. **Allow Ads on This Site**, in the address field's
menu, lets the shown page's site load everything in that profile and reloads the page; choosing it again blocks
the site once more. It is remembered for the site, meaning the scheme, host and port as for page zoom, in that
profile only, and deleting the profile forgets it. Extensions keep working beside the blocker, and their own
blocking rules still apply.

The lists are converted to one WebKit content rule list when Loon is built (`scripts/build-macos.sh`, see
[Filter lists](#filter-lists)); only their network filters are used, so the blank space an ad leaves is not
hidden. Loon compiles the list once per list version, off the main thread, on its first launch with that
version, and keeps it in `ContentRuleLists` in the library folder; later launches find it compiled. Pages opened
before the first compile ends are not blocked, and while it runs the View menu item reads **Block Ads and
Trackers (Preparing List…)**. Loon never fetches a list while it runs: the list changes only when Loon is built
from newer lists. It shows no count of blocked requests, because WebKit does not report them.

**Customization** (per space, from Customize Space… in the Spaces menu or a space button's menu, the
launcher, or ⌃⌘,): name, icon (a symbol or any emoji), accent color, sidebar width from
180 to 320 pt (dragging the divider also saves it; changing another setting never rewrites the width),
compact mode (denser rows) and when open tabs are archived. Rename a profile separately
in **File > Profiles > Rename Profile…**. Every change is saved at once and applies to every window showing the space.
The **sidebar look** is one setting for every space and window, new and imported spaces included. Its editor opens
from **Loon > Sidebar Settings…**, a click on the space's heading, **Edit Sidebar Look…** in a space button's menu, or the
Sidebar Look… button in the space panel. **Neutral Glass** (the default) draws no tint anywhere; **Tinted Glass** draws one of eight hues at a
strength from 5 to 40 % (hue 232 at 18 % to begin with) over every space, new profiles' first spaces and imported
spaces included. The look is saved once for the library, and every window recolors at once; the accent colors only
a space's button, its keyboard rings and its controls. Switching to Neutral Glass keeps the look, so the hue and strength come back when
Tinted Glass is chosen again. A library from a build before the glass setting, with no glass saved, opens in Neutral
Glass, and the 0.12 strength those builds gave every space is cleared once, keeping the hue. A library from a build
with the glass setting but before the shared look keeps the glass it saved, Tinted included, and clears nothing.
Until a look is saved, either kind under Tinted Glass draws each space's own stored hue and strength, capped at 40 %,
which may be none of the eight hues or below 5 %; a space with no strength of its own, including one whose 0.12 was
cleared, draws its hue at 18 %. The editor shows the strength as drawn. Choosing Tinted Glass in the editor saves the look it shows, and from then
on every space draws that. A new library saves Neutral Glass and hue 232 at 18 % when it is created. Apart from that
one-time clearing of 0.12, the spaces' own stored tints are never rewritten. macOS 26 and later supplies Liquid Glass; earlier versions use the native sidebar material. Reduced transparency or increased contrast uses a solid readable surface.
The New Tab row, buttons and the address field's placeholder and search glyph get only as much stronger
as a tint needs to stay readable (WCAG 4.5:1 contrast); disabled controls stay dim.
The address field's suggestions and the command bar hold their details, key hints and
placeholder to the same 4.5:1 on their own backgrounds, in Light and Dark; a command bar notice (why it
did not open something) is an orange warning sign with its words in the label color.
The selected row, a selected favorite, a selected split row and the launcher's chosen result sit on a
neutral raised plate, the same in every space: white at 85 % with a soft shadow and a hairline ring in
Light, white at 13 % with a hairline ring in Dark. It carries no accent at rest; the selected title turns
medium weight and reads at 4.5:1 on the plate wherever it does on the sidebar itself. Over a strong tint
in Dark the wash thins as far as the title needs, and its edge strengthens in step, up to a 1 pt neutral
grey that reads at 3:1 against the sidebar where no wash is left. In a selected split row the half
whose page has the keyboard keeps its accent outline. With Increase Contrast the plate gains a 1 pt edge
in the window's separator color, the same on rows, favorite tiles and the launcher. The current space's button is still filled with the accent, deepened toward the
text color where a tint would swallow it, until it stands apart from the sidebar at least as clearly as
macOS's own unfocused selection does. While the sidebar's list has the keyboard, the plate gets a 1.5 pt
accent ring, as does a space button with the keyboard, and while the address field is being edited a
ring in the accent goes around it; all read at 3:1 against what is behind them.
When the Mac or the window switches between Light and Dark they follow at once, in place: the
sidebar is not reloaded, so the selection and half-typed text stay.

**Web apps** are sites kept in Loon, not apps installed on the Mac. Add one with File > New Web
App… (filled from the current page) or Add Page as Web App. A web app opens in its own window with
minimal controls, in its profile; links to other sites open as normal tabs. Closing its window
keeps the app; Open as Tab moves its page into the browser window without reloading, and Open in
App Window moves it back.

**Little windows**, as Arc's Little Arc. A link another app hands over (Mail, Messages, a document)
opens in a little window, 900 by 640 points, centered on the screen in use, with no sidebar. Its bar
has Back, Forward, Reload, the site (a click, or ⌘L, edits the address as in the sidebar), Copy Link
and **Open in** followed by the space's name. The page is a temporary tab at the top of the Tabs of
the most recently used space, so it is listed in that space's sidebar and nothing opened from
another app is lost. Clicking its row in a browser window, Open in <space>, or ⌘O shows the same
live page there, without a reload, and closes the little window; ⌥⌘O, or Option-clicking Open in,
first asks which of the profile's spaces, and the tab moves to the top of that space's Tabs.
Closing the little window closes its tab, which goes to the archive like any temporary tab, and
Reopen Closed Tab (⇧⌘T) brings it back, in a little window when one is in front. The same link
again while its little window is open brings that window forward instead of opening another.
⌥⌘N, from any Loon window, opens an empty little window with its address field ready, and
⌥⌘-click on a link opens the link in one. Popups and ⌘-clicked links from a little window open as
tabs in a browser window on its space. Extensions run in its page and see it as a tab in a window
of its own. Little windows do not remember where they were put; each opens centered. To have links
from other apps open as new tabs in the front browser window's space instead, untick **Loon > Links >
Open Links from Other Apps in a Little Window**, which is on by default and kept in the library.

**Extensions** (Loon > Extensions…, ⌘,): add an unpacked folder or a `.zip` you choose. Loon shows
what it asks for and what will not work in Loon, and nothing is allowed until you tick it and turn
the extension on. Each permission and site pattern can be allowed or denied later; extensions can
be turned off, opted into private windows (an extension runs in a private window only once opted in;
the change takes effect at once) and uninstalled. Startup problems reported by WebKit are shown. "Loaded" never claims the
background script runs, and declared content rules are shown as allowed but unconfirmed, because
WebKit does not report when they take effect. Toolbar actions appear in a row under the address field,
with their badges, and act on the page with the keyboard; actions that do not fit a narrow sidebar are
listed behind its » button. A click opens the extension's popup. Pages and windows an extension opens
(`tabs.create`, `windows.create`) are ordinary Loon tabs and windows. There is no extension store,
no CRX install, no native messaging.

**Find in page** (⌘F, in browser and web app windows) opens a compact bar at the top right of the
page and puts the caret in its field. Typing searches as you go, Return or ⌘G goes to the next
match and Shift-Return or ⇧⌘G to the previous one, wrapping around the page, ignoring case. The
search is WebKit's own, so the match is selected and scrolled to in the page, which keeps its form
input, scroll position and running scripts. WebKit reports only whether a match exists, so the bar
says "No matches" after a miss and shows no count. Escape closes the bar and gives the page the
keyboard back; the match stays selected. Each window remembers its last query only while it is
open. The commands are disabled without a live page, and the bar closes if the page crashes or fails.

Find is not private from the page. WebKit's find has no option to search without selecting, so each
matching prefix of what you type becomes the page's selection, and a page that listens for
`selectionchange` can read it and send it to its server. Observed with WebKit's find on a hidden
test fixture, the page also saw its own selection destroyed; a closed `<details>` forced open
(`open` mutation, `toggle` event); `hidden="until-found"` content revealed (`beforematch` and a
`hidden` mutation); the match position inside `<input>` and `<textarea>` values through
`selectionStart` and `selectionEnd`; `document.activeElement` moving to the iframe holding the match;
and scrolling, plus lazy content requested near a match. Before each typed search Loon collapses
the old selection in its own content world, so a page cannot intercept that call; the selection
WebKit then makes stays visible. This describes what that fixture showed, not unmatched text, other
pages or any promise of secrecy. Avoid find for sensitive text on pages you do not trust.

**Archived tabs** (⇧⌘L) lists the profile's archived tabs in the sidebar Library, with search, and restores them; see [Library](library.md).

**Restart.** The library is a LoonCore SQLite file. Every change is written when it happens, so the
tree, order, settings and selection survive a crash or a forced quit. Each page's back/forward
state is saved shortly after it loads and when it closes. On launch, Loon shows the saved space and
selected tab, with the other page of its split view beside it if it is in one, and loads only those
pages; other tabs load when you open them. With no tab to show, the window opens the launcher. A split's pages, order, divider and focused side are
written when they change, so they come back after a crash too. If the library cannot be
opened (another Loon is using it, it is from a newer Loon, or it is damaged), Loon says the library
could not be opened and offers to try again. It does not repair, change, delete or replace the file.

**Copies of the library.** Before a newer Loon changes the library to its own format, it copies the
library as it was to `Backups/loom-v<old version>-<UTC time>.sqlite` in the library's folder
(`~/Library/Application Support/Loom/Backups`). If that copy cannot be made, for example because the
`Backups` folder cannot be written or the disk is full, Loon does not change the library: it says the
library could not be opened, names the copy and why it failed, and offers to try again. A library
whose own folder cannot be written, from the Loon just before site suggestions or later, opens as it
is instead, as a read-only library does, without what that Loon's library did not have yet: site
suggestions, History or Chromium profiles. A damaged library is
reported as a library Loon could not read, not as a failed copy. Once the first window shows, Loon
also copies the library in the background once a day (by UTC date) to
`Backups/loom-daily-<UTC date>.sqlite`. The launch that creates a library makes no daily copy of it
that day, and a library opened read-only gets none. Loon keeps the three newest copies of each kind
and removes older ones. The copies hold profiles, spaces, tabs with each tab's saved back and forward
history, favorites, archived tabs and settings. They leave out every profile's History visits and site
suggestions, so Clear History, Clear Site Suggestions and the 90-day limit hold for the copies too, and
a restored copy starts with no History or site suggestions. A deleted profile's spaces, tabs,
favorites and archived tabs stay in the copies made before it was deleted until newer copies replace
them. Sign-ins, site data, extensions
and easel pictures are not in `loom.sqlite` and are not copied. To go back to a copy, quit Loon, move `loom.sqlite`, `loom.sqlite-wal` and `loom.sqlite-shm`
out of the folder, and copy the backup in as `loom.sqlite`. A copy made before an upgrade is in the
earlier Loon's format, so that Loon opens it as it was, and this Loon copies and upgrades it again.

## Keyboard

| Command | Keys |
|---|---|
| Launcher ([command bar](command-bar.md)): new tab, search, commands | ⌘T or ⇧⌘A |
| Blank new tab | ⌘T, then Return |
| New window / folder / space | ⌘N / ⌃⌥⌘N / ⌃⌘N |
| New little window, its address field ready | ⌥⌘N |
| In a little window: open in its space / choose the space | ⌘O / ⌥⌘O |
| Open a link in a little window | ⌥⌘-click |
| New private window | ⇧⌘N |
| New easel | ⌃⇧E |
| Open location (address field) | ⌘L |
| Copy the page's full address (Copy Link) | ⇧⌘C |
| Copy the page's title and address as a Markdown link | ⌥⇧⌘C |
| Close tab (or the Peek) / window | ⌘W / ⇧⌘W |
| Reopen closed tab (or the Peek just closed) | ⇧⌘T |
| Open a link in a Peek / open the Peek as a tab | ⇧-click / ⌘O |
| Clear the space's tabs no window shows | ⇧⌘K |
| Keep or unkeep tab | ⌘D |
| Add to or remove from Favorites | ⇧⌘D |
| Move item up / down | ⌥⌘↑ / ⌥⌘↓ |
| Move into folder above / out of folder | ⌥⌘→ / ⌥⌘← |
| New folder with the selected item / rename | ⌥⌘G / ⌥⌘E |
| Add a row to the selection / select a range | ⌘-click / ⇧-click |
| Next / previous tab | ⌃⇥ / ⌃⇧⇥ |
| Tab 1-8 / last tab | ⌘1-⌘8 / ⌘9 |
| Next / previous space, space 1-9 | ⌃⌘→ / ⌃⌘←, ⌃1-⌃9 |
| Customize space / extensions | ⌃⌘, / ⌘, |
| File Library / search it while open | ⌥⌘L / ⌘F |
| Capture the focused page as a PNG | ⇧⌘S |
| Print the focused page, or save it as a PDF | ⌘P |
| Library on Archived tabs | ⇧⌘L |
| Back / forward, reload / stop | ⌘[ / ⌘], ⌘R / ⌘. |
| Find in page / next / previous | ⌘F / ⌘G / ⇧⌘G |
| Zoom in / out / actual size | ⌘= or ⌘+ / ⌘- / ⌘0 |
| Toggle sidebar | ⌃⌘S |
| Add a blank split pane / focus the pane left, right, above or below | ⌃⇧= / ⌃⇧⌘← ⌃⇧⌘→ ⌃⇧⌘↑ ⌃⇧⌘↓ |

Tab organization actions are also in the row's (or favorite tile's) context menu, including Move to Space
(any profile's spaces) and Move to Folder. Tab moves from the address field to the favorites' tiles,
where the arrow keys move between tiles and Return or Space shows one, on to the list and then to the
current space's button (with Keyboard Navigation on, the File Library button comes first), where the arrow
keys switch spaces, and on to **+**, where Space opens its menu. Shift-Tab goes back the same way.

**Suggestions while typing.** Typing in the address field lists, under it, up to six pages of the
window's profile whose title or address matches what is typed, matched the way the
[command bar](command-bar.md) matches: open tabs, kept tabs, favorites and web apps, in any space,
never another profile's, never folders or pages without a web address. Nothing is fetched for
it, and typing or moving through the list makes no request. None is chosen until ↓ or a click
chooses one, so Return still opens or searches what the field reads. ↓ and ↑ move through the list (↓ also brings it back after Escape; ↑ from the first row goes
back to no choice), Return or a click shows the chosen page the way a sidebar click does (the same
open page without a reload, a kept page reopened, a window web app in its window), and a page that
went away in the meantime is refused with a notice while editing goes on. The first Escape hides
the list and keeps what is typed; the next one restores the address as before. Tab hides it too.
While an input method is composing, the arrow keys and Return stay with it.

**Site completion.** Typing the start of a site this profile visited completes it in the field:
`you` reads `youtube.com` with `tube.com` selected, so typing on replaces the selection, Backspace
removes it and leaves `you`, and Return opens the site's home page (`https://www.youtube.com/`), not a
page visited there before. Typing the site's name, `YouTube`, completes to `YouTube.com` and opens
the same home page. While a completion shows, ⌘Return searches exactly what was typed (`you`)
instead, even text that would open as an address by itself (`localhost`). Text with a blank, a
scheme or a path, and a word no visited site starts with, complete nothing, so a first visit still
searches or opens what is typed. Text that reads as a whole address of its own (`example.co`, `www.you`,
`localhost:8080`, `127.0.0.1`, a host ending in an `xn--` label) completes nothing either, so it opens
as typed, over `https://` for a public host, never as a remembered `http://` site, alias or longer
host. A name typed alone goes to its remembered `.com` site first (`youtube` keeps `youtube.com` even
when `youtube.test`, a one-label `youtube` host, `youtubekids.com` or `youtube.example.org` was visited
more); with no `.com` remembered, a host that is exactly the name (`https://docs/` for `docs`) comes
before a busier `docs.test`, and a host named after it before longer names. A local host typed whole
(`localhost`) completes only to that same host with a port (`localhost:8080`), never to a public host
it starts or a `www.` alias of it, and a completion always reads as what was typed followed by the
added part. Otherwise, among the sites the text starts, the one visited most often wins, visits opened
from typed text counting twice, then the most recent. A visit counts as typed only when the page
opened from typed text is the one that commits. A completion belongs to the profile it was found in:
clearing the sites, or switching the window to another profile, takes back a completion that is
showing. A shown site that another site overtakes while you type stays. Choosing Open Location again (⌘L)
starts over: the page's address comes back all selected, without the completion or the text it added,
so Return opens that address, and typing again completes again. A shown site pushed out of the memory by newer sites is taken back when you press Return,
which then opens what was typed the way the field opens any typed text: `loc` searches, while
`localhost` opens as an address. ⌘Return searches what was typed whenever the completion still
shows. The same completion works in the
[command bar](command-bar.md) and the split picker. To remember sites, each profile keeps, in its
library, the sites (scheme, host and port, never a page's path, query or user name) of the pages it
showed in a tab or web app window, with how often each was visited, how often from typed text, and when last: at most
500 sites, the least recently visited forgotten first. **History > Clear Site Suggestions** forgets
the sites of the window's profile only, and deleting a profile forgets its sites with it. The sites
are kept in a library table added by this version, so an earlier Loon refuses a library this one
has upgraded with that table as too new. A library from the build just before site completion that cannot be
written opens as it is, without that table: it completes no sites and remembers none until Loon opens it writable
and adds the table. An older library that cannot be written is refused until it can be. History (see
[History](library.md#history)) adds a second table the same way, so a Loon from before it refuses a library this
one has upgraded as too new, and a library from just before it that cannot be written opens without history.

Return in the address field opens the page and hands the keyboard to it, so scrolling keys and a
site's own shortcuts work without a click; Escape restores the address and does the same. ⌘L, and a
blank tab from the launcher (⌘T, Return), show a hidden sidebar before focusing the address field; the
launcher itself opens over the page area (the whole window while the sidebar is hidden) and leaves a hidden
sidebar hidden. Switching to a blank tab
while the sidebar is hidden leaves it hidden and focuses nothing.

⌘W, ⌘T, ⌘L and ⇧⌘A always reach Loon, even when the page has the keyboard and handles Command keys
itself, as web editors and some other pages do. Every other shortcut, such as find, zoom, print and editing
keys, goes to the page first, so a web app can use it for its own find, zoom or print. Web app windows have
none of those four commands, so their pages keep those keys too.

**Page prompts** hang from the top of the page they belong to as a 400 pt sheet (narrower only when the
page is). The header shows the asking site's icon and its name as host and port, with the scheme only when
it is not HTTPS; a frame of another site adds "embedded in" and the page's site under it. Below it the
sheet says what the site wants, such as "wants to use your camera" with a camera glyph, or "says" above
the page's own message for an alert, confirm or prompt. A permission request offers Don't Allow, marked
with ↩ because Return chooses it, and Allow, which has no key. VoiceOver reads the site and the request
as one sentence. The find bar is drawn as the same sheet, with the same corners and fill.

A page's own alert, confirm or prompt stops the page until it is answered, so a key the page got
meanwhile would reach it only afterwards. While one is showing it takes the keyboard from the page,
in browser and web app windows: Return chooses its default button (OK, with the typed text for a
prompt), Escape cancels, and the keyboard goes back to the page after the answer. The dialog takes
the whole key press: the page never sees the auto-repeat or release of the key that answered it. A
Return or Escape that still reaches the waiting page, for example after a click into it, answers the
dialog the same way. Text typed into a prompt stays with it until it is answered, while you switch
tabs or move its page to another window. A dialog that appears while you type in the address field,
find bar or command bar leaves the keyboard there; leaving them for the page lands on the dialog.
Another tab's dialog waits for its tab.

## Hidden background check

For automation, the same executable can run without a Dock icon, without showing or focusing a
window, and with its own library. `--data-dir` moves only the library: WebKit keeps each profile's
website data under `~/Library/WebKit/<bundle id>/`, and the app's defaults are keyed by the bundle
identifier too (see [Compatibility identifiers](#compatibility-identifiers)), so a check run straight
from the shipped bundle creates and removes its stores inside the everyday app's folders. Run checks
through `scripts/background-check.sh`, which copies the app, gives the copy a new identifier for that
run, signs it ad hoc and refuses to launch unless the copy reads and is signed as exactly that
identifier and nothing under the real home already uses it. The copy claims no web links or documents, so macOS
never lists it as a browser or hands it a link. It runs the copy with its home, temporary
folder, library and downloads in a new run folder. Afterwards, before deleting anything, it reports
whether the checked profile's website data store (named by this run's receipt's `profileIdentifier`) is
in the run's home and whether anything for that identifier is under the real home. It deletes the run
folder and only that run's identifier's state, and exits with the check's status, or 70 when the copy
wrote under the real home. With `--expect-store` a missing store fails with 70 too; leave it off for a
run that opens no page, which may never make one. The script needs `python3` on your
PATH and refuses to start without it. The receipt is written inside the run folder and
copied to RECEIPT afterwards as a new entry, which must be a new path; anything that appears there
during the run, a pipe included, is left alone and fails the run with 70:

```sh
scripts/background-check.sh macOS/.build/app/Loon.app out/receipt.json -- \
  --screenshot out/shot.png http://127.0.0.1:8000/
```

The script refuses `--discard-profile`, since the run folder goes anyway and the store must still be
there to be checked. `--library DIR` keeps the library in DIR instead, so a second pass can restore it.
DIR must not exist yet, and the script then creates it as a scratch library with a marker holding its
physical path, or must be one the script created there; it refuses a link, any other folder, and a
scratch library holding links or hard-linked files, so a typo cannot open a real library.

`--allow-host HOST` (repeatable) audits where a check that reaches real sites connects: the script
starts `scripts/check-proxy.py`, a CONNECT-only proxy on a loopback port that opens tunnels only to
those exact hosts, and passes `--check-proxy PORT`, which hands the checked profile's page requests and
icon reads to it, with no fallback to a direct connection when the proxy refuses or is gone. It is an
audit of the traffic that reaches the proxy, not containment: what goes around it is neither seen nor
stopped, and a missing tunnel is reported only after the app has run. The script prints every tunnel the
proxy opened, every connection that failed and every refusal, and fails with 70 unless each start URL's
host and port was reached through an opened tunnel, so it needs start URLs. It refuses a start URL with
`name@` or a host it cannot name exactly, and does not count the value of an option such as `--find`
as a start URL. `--stop-proxy-first`, which needs `--allow-host`, stops the proxy before launch, to
check that once it is gone the requests fail and nothing reaches the check's servers.
macOS sends loopback addresses such as `127.0.0.1` and `localhost` around any configured proxy, so a
check's own servers must be named by hosts only the proxy resolves (`--resolve page.test=127.0.0.1`),
and a page can still reach this Mac's loopback services directly. The proxy covers the checked profile's
web content and icon reads, not connections macOS or WebKit's helper processes make on their own, such as fraudulent-site lookups and certificate checks, so it
cannot promise that a check reaches only the allowed hosts.

The bundle is marked as a UI element, so it has no Dock icon even before its code runs; a
normal launch then switches itself to a regular app. A background check sets the activation
policy to *prohibited*, never orders a window in, refuses every page question, opens each URL as
a tab (or, with no URLs, restores the library's selected tab or easel, which shows its canvas and no page; with
none to restore the hidden window opens its launcher, as any empty window does, which takes no focus), and writes a JSON receipt: the
sidebar rows (section, kind, title, depth, selection, whether loaded), the space's customization,
profiles and spaces, extensions, the [Library](library.md)'s archived tabs, deleted profiles whose data
removal is still pending and why attempts failed, and for each page its title, address, errors and the root
element's data attributes and whether Loon holds an icon for its site. Before reading the rows it
waits, up to 10 seconds, for icon looks the pages started to end. `iconsSettled` is true only when every
shown page had finished its document then and still shows it after the screenshot, and no icon look was
running at either moment or began in between. It exits 0 only if every shown page loaded. A shown tab with nothing to
load (a blank tab, or a kept tab or web app whose address became a download) is reported at once as
not loaded, without waiting for a page; the check still waits, up to 20 seconds, for a download in
progress to land. `--data-dir` is required, but the app accepts any folder, a real library's
included, so give it a fresh scratch folder (the script does); it does not move WebKit data, which is
why the script's copy has its own identifier.

| Option | Meaning |
|---|---|
| `--screenshot OUT.png` | Render the window offscreen. |
| `--library-screenshot OUT.png` | Render the window offscreen with the Library open on Archived tabs; see [Library](library.md#hidden-checks). |
| `--discard-profile` | Delete the library's WebKit data stores afterwards. |
| `--hold` | Stay running (still hidden) after the receipt, until killed. Used to test crash durability. |
| `--find QUERY` | Search the shown page with the find bar; the receipt lists whether it stayed open, whether nothing matched and the text the page selected. |
| `--command-bar QUERY` | Open the [command bar](command-bar.md) with this search typed in; the receipt lists its results and the screenshot shows it. |
| `--check-extension DIR_OR_ZIP` | Install a test extension, allow what WebKit recognizes of its required requests, and turn it on before loading pages. |
| `--split` | Show the first two to four URLs in a split view, the first one focused; the receipt's `splitView` lists the pages with each pane's frame, the focused one, the shares, and (as before) the first and last pages' titles and widths and the first's share. A check with no URLs restores the library's split and waits for all its pages. |
| `--check-proxy PORT` | Hand the selected profile's page requests and icon reads to an HTTP CONNECT proxy on this Mac's loopback port, without falling back to a direct connection; loopback addresses and helper processes' own connections go around it. `scripts/background-check.sh --allow-host` runs one. |

## Tests

Full suites run on GitHub (`.github/workflows/ci.yml`) for pull requests, pushes to main and manual
dispatch. The workflow skips `PackagedAppTests`, which add real download quarantine records and are
meant for a disposable Mac, and eleven tests bound to a real display or to timing that the hosted
runner cannot give them: its small virtual display clamps windows to 760 points wide, and these grow
a 760-point window. They stay in the local run:

- `PaneControlsTests/testImpossibleFitIsRefusedAndCancellationRestoresTheWindow`
- `SplitFirstPaneTests/testTheEmptyPanesCloseButtonRestoresTheWindowItGrewAndTheSplitsShares`
- `SplitFirstPaneTests/testANarrowThirdPaneKeepsItsLauncherInside`
- `SplitFirstPaneTests/testGrowthForTheEmptyPaneIsTakenBackAfterARefitAndWhenTheWindowCloses`
- `SplitFirstPaneTests/testAWindowOpenedWhileThePaneWaitsDoesNotTakeTheWaitingWindowsFrameName`
- `SplitFirstPaneTests/testLostRoomTakesBackTheWindowsGrowthAndGivesThePageTheLaunchersKeyboard`
- `SplitFirstPaneTests/testLostRoomLeavesTheKeyboardWithAControlFocusedWhileThePaneWaited`
- `SplitFirstPaneTests/testGrowthAPaneMadeBeforeAZoomIsTakenBackWithGrowthTheZoomsReturnGaveIt`
- `SplitViewTests/testANarrowWindowShowsTheFocusedPageAloneAndSaysWhy`
- `PageLifecycleShellTests/testTheShellFollowsTheCoreThroughRandomSteps`
- `ProfileDeletionTests/testQuitRightAfterDeletingAProfileFinishesOnTheNextLaunch`

The same checks run on any Mac with Xcode, from the repository root:

```sh
scripts/test.sh --package-path Packages/LoonCore
scripts/test.sh --package-path Packages/LoonRuntime
scripts/test.sh --package-path Packages/LoonExtensions
scripts/test.sh --package-path macOS --skip PackagedAppTests
scripts/build-macos.sh --output /tmp/loon-app
LOON_APP_PATH=/tmp/loon-app/Loon.app scripts/test.sh --package-path macOS --filter PackagedAppTests --skip DoesNotReplay
```

Optional:

```sh
LOON_BUILD_HYGIENE=1 scripts/test.sh --package-path macOS --filter BuildHygieneTests   # four builds from scratch
LOON_TEST_ARTIFACTS=/tmp/loon-screens scripts/test.sh --package-path macOS   # also save screenshots
LOON_TEST_ARTIFACTS=/tmp/loon-launcher scripts/test.sh --package-path macOS --filter LauncherScreensTests   # where the launcher sits
LOON_BENCHMARK_OUT=/tmp/loon-bench scripts/test.sh --package-path macOS -c release -Xswiftc -enable-testing \
  --filter ResponsivenessTests/testBenchmarkSmallLibrary   # time journeys; also Medium, MediumLibraryAmongUnrelatedItems, Large
```

```sh
LOON_MEMORY_OUT=/tmp/loon-memory scripts/test.sh --package-path macOS -c release -Xswiftc -enable-testing \
  --filter PageMemoryTests   # what sleeping pages saves, on this Mac
```

`PageMemoryTests` run only with `LOON_MEMORY_OUT` set, through `scripts/test.sh`. On 4 synthetic text
pages and 4 script-heavy ones with 1 on screen they check that a simulated pressure warning brings the
app and its WebKit processes to at most 120 MB and 1 page process within 45 seconds, as does the clock
moved past 30 minutes; that each slept page returns ready within 300 ms median at the same address,
history and scroll; that switching between loaded pages stays at most 10 ms median; that without a
trigger three cycles of opening, switching, idling and closing 8 pages sleep nothing and end within
5 MB of each other; and that 1,000 saved kept tabs cost at most 6 MB and start no page. Every sample
goes to `<test>.json` in that folder. The sizes hold for those pages on one Mac.

The `ResponsivenessTests` benchmarks run only with `LOON_BENCHMARK_OUT` set. Each builds a synthetic
library (211 to 10,011 items, the largest with 5,000 rows in each of the two spaces it switches
between, or 1,000 rows among 8,000 items of another profile) and times, in hidden windows, space
switches with and without loaded pages, command bar and address-field keystrokes, and moves of
tabs and folders within a space, to another space and with two windows, plus where a switch and a
keystroke spend their time. Every sample (awake and wall time, thermal state), each window's
redraws per action and the memory footprint go to `<shape>.json` in that folder as each journey
finishes. A sample during which the Mac slept is set apart, and a run stops at its awake-time budget
and says which journeys it did not reach. They time the shell's own work in a window that is never
drawn on screen, not drawing or WebKit page loads, so they compare builds on one Mac rather than
predict what a person sees.

### Performance flows

`FlowTrace` (`macOS/Sources/LoonBrowser/FlowTrace.swift`) marks the shell's main-thread flows as
signpost intervals in Instruments' Points of Interest: opening the library and a window, a window's
redraw, tab switches, the page area's layout, sidebar reloads, store commits, session saves, web
view creation, each page's load, opening a split view, and the File Library. They carry interval
names, opaque identifiers and numbers, never an address or title. With `LOON_FLOW_LOG` set to a file,
the app also appends each begin, end and event to it as one JSON object per line and runs a watchdog
that reports every main-thread stall longer than 16.7 ms (`MainThreadStall`). Without it, each
interval costs only its signpost.

The flows are timed in two halves:

```sh
LOON_FLOW_BENCH_OUT=/tmp/loon-flows scripts/test.sh --package-path macOS -c release -Xswiftc -enable-testing \
  --filter FlowBenchmarkTests   # LOON_FLOW_BENCH_ITERATIONS samples per flow, 20 by default
scripts/build-macos.sh && python3 scripts/perf/bench.py --out /tmp/loon-flows   # --runs, --memory-runs, --xctrace
python3 scripts/perf/report.py --flows /tmp/loon-flows/flows.json --app /tmp/loon-flows/app.json \
  --title Baseline --out /tmp/loon-flows/report.md
scripts/perf/run.sh /tmp/loon-flows/report.md   # all three, on a release build
```

`FlowBenchmarkTests` run only with `LOON_FLOW_BENCH_OUT` set. In a hidden 1280 by 820 window on a
synthetic library (300 kept tabs in 20 folders with two subfolders each, 40 open tabs, 12 or 48
favorites) they time switching between loaded tabs, opening an unloaded kept tab until its page has
loaded, opening a four-page split view, sidebar reloads, redraws, resizes and favorite selection at
180 pt with 48 favorites, the File Library and its recent files with 200 downloads and 20 captures, and
Archived tabs with 500 archived tabs. Each sample is
the action and the window's layout on the wall clock; the FlowTrace intervals and stalls of each
flow go with it to `flows.json`. `scripts/perf/bench.py` launches the packaged app only as a
background check on disposable libraries, with pages from its own server on 127.0.0.1: launches that
restore one page or a four-page split (from the spawn to `main`, the window and the loaded pages, and
the stalls between), and the memory footprint of the app and its WebKit processes with one, five and
nine pages. It deletes each library's website data store afterwards with `--discard-profile`, checks
that none is left under `~/Library/WebKit`, and writes `app.json`. Windows are hidden, so neither
half covers compositing, and the stall figures are a main-thread proxy, not the render server's
hitches. With `LOON_BUILD_JOBS` set, `scripts/build-macos.sh` and `scripts/perf/run.sh` pass it to
`swift build` and `swift test` as `-j`, so a busy machine can cap their parallel jobs.

`scripts/test.sh` runs `swift test` with `CFFIXED_USER_HOME` and `TMPDIR` set to a new run folder,
`loon-test.XXXXXX` in your `TMPDIR`, whose path it prints when it starts and ends. That keeps the
tests' WebKit stores and temporary files out of your home. The run folder keeps the receipts: the
command (`command.txt`), environment variable names (`env-names.txt`), source revision and status
(`source.txt`), log (`test.log`), per-test results (`tests.txt`), process ID (`pid.txt`), exit
status (`exit.txt`) and what the run left in the disposable home and temporary folder
(`leftovers.txt`), which are then removed. Nothing removes the receipts. Screenshots
(`LOON_TEST_ARTIFACTS`) and extension receipts (`LOON_EXTENSIONS_RECEIPTS_DIR`) are saved only
when their variable is set, and stay in that folder.

A watchdog ends a run that prints nothing for `LOON_TEST_IDLE_LIMIT` seconds (600 by default): it
prints the last test that started, saves a 5 second `sample` of the test process under the run
folder's `hang.noindex`, ends the run and exits with 124.

Those variables do not redirect the system's LaunchServices quarantine records, so the browser tests
never call the real quarantine writer: a test seam in `DownloadCenter` replaces only the system
write, and a recorder checks the record Loon built for each finished file. The two
`PackagedAppTests` download tests (`DoesNotReplay`) run the real app, which adds real records to
that database, so the commands above skip them. They still build with every test run, but nothing
runs them by default: run them on a disposable Mac or virtual machine before distributing a build
and after a change to how downloads are quarantined, with
`LOON_APP_PATH=… scripts/test.sh --package-path macOS --filter DoesNotReplay`.

The tests' waits (`ShellTestCase.wait` and `waitAsync`, `EngineHarness.waitFor`) and the broken
extension worker's 15 second check count only time the Mac is awake: they read `SuspendingClock`,
which stops while the Mac sleeps, not `Date` or `ContinuousClock`, which keep counting. A sleep
during a run no longer spends a wait's whole timeout at once. That does not make every test immune
to sleep: Loon's own timeouts, such as an extension worker's startup, run on `ContinuousClock`, a
sleep can still break WebKit work in flight, and the waits in `PackagedAppTests` and LoonCore's
`CrashDurabilityTests` still use `Date`.

The UI tests drive the real windows and controls hidden: the outline's drag-and-drop data source
and pasteboard writer, space buttons as drop targets, context menus and menu-bar commands, inline
rename through the field editor, the customization panel's controls, the web app sheet, and the
extension settings' review, toggles and buttons. Windows are never ordered in (a window that is not on
screen shows and hides its sidebar without animation, since AppKit's animated show does not reliably
finish its layout there), the activation policy is prohibited, every test has a fresh library and synthetic profiles that are deleted
afterwards, and pages come from a local server on 127.0.0.1. Beyond the browsing checks of the
shell (top-level loads, navigation, address truth, popups, downloads and their quarantine record, permission
prompts, error and crash recovery, keyboard tab commands), they check:

- a page playing a looping silent clip shows a speaker that goes when it pauses; the speaker and Mute Tab
  mute its clip, which stays muted on the next page of its site and when the page unmutes it, until Unmute
  Tab; a Web Audio page's speaker says muting can’t silence it; the strip shows a page out of view, pauses
  and plays it, shows the newest of two with a count, and Show brings it up; camera and microphone glyphs
  follow the capture state, set through a test seam because WebKit holds camera requests in hidden windows;
- moving a live tab into nested folders, between sections, spaces and windows keeps the same web
  view and extension tab, its typed form value and JS state, with one request and one committed
  navigation;
- cycle, Tabs-section and favorites refusals show their reason and leave the library unchanged;
- kept tabs unload on close and reopen with their history, temporary tabs archive and restore
  with their identity, deleting a folder or space with kept items asks first;
- Clear archives only the temporary tabs no window shows (not the shown page, a split's panes or a page
  another window shows) in one commit, survives a relaunch, and its Undo restores the same tabs in the same
  order with their history and split in one commit; it is offered nowhere with nothing to clear, and the
  pointer shows and hides it at 180, 260 and 320 pt sidebars;
- ⌘-click and ⇧-click select rows across folders and both lists, skip folders, show the page last clicked,
  tell VoiceOver the count and give way to a plain click; closing, keeping and unkeeping, Move to Folder,
  Move to Space and New Folder with Selection each act on a mixed selection of kept and temporary tabs in one
  commit, in order, and survive a relaunch; Undo of a multi-close restores the same rows in order; Open in
  Split View and Copy Links (plain and Markdown) take the pages in sidebar order; a drag of three selected
  rows lands them in order;
- background pages sleep under simulated memory pressure, the one seen longest ago first and
  favorites last, one per step and none once it ends, and after 30 minutes out of view except
  favorites; pages on screen (all four panes of a split), seen in the last 2 minutes, playing sound (muted too),
  typed into with a key press or given text without one, loading, showing a dialog, running a download or without saveable
  history stay under both; a slept page returns at the same address with its history and scroll;
- a cross-profile move asks, a no changes nothing, a yes reloads the page in the other profile's
  data store without its cookie or history;
- deleting a profile removes its website data store while a service worker still holds it, its
  extensions' `storage.local` and its folder, leaves another profile's data alone, and after a quit
  right away, or failed attempts, keeps only that profile's record until a later launch finishes;
- a link from another app opens one little window with one new temporary tab at the top of the
  most recent space's Tabs and no browser window change, or a new tab with Loon > Links' tick off (kept
  across a relaunch); the same link twice gives one window; Open in <space>, ⌥⌘O's chosen space and a
  click on its row move the same web view into the browser window; closing archives it and ⇧⌘T brings
  it back; ⌥⌘N opens an empty one with the address field ready, ⌥⌘-click opens a link in one, an
  extension's content script runs in it, and its frame is not saved;
- quitting and relaunching restores the rows, nesting, order, selection, customization and
  rendered sidebar width, loading only the selected page;
- ad and tracker blocking, with a test list that blocks a second loopback host: a page on `127.0.0.1` loading a
  script and an image from `localhost` gets neither, and the server sees no request for them; with View > Block
  Ads and Trackers off, or with Allow Ads on This Site chosen through the address field's menu, both load; the
  allowed site stays allowed after a relaunch, in its own profile only, while another site and another profile
  stay blocked; turning blocking off survives a relaunch; a page opened while the list compiles loads, unblocked,
  while the menu says the list is being prepared; and a compiled list is found at the next launch, not compiled
  again. `PackagedAppTests` check the shipped list stays under WebKit's limit, compiles, carries its credit, and
  print how long the compile took;
- page zoom, driven by key presses from virtual key codes through the real menu bar: ⌘=, ⌘+, ⌘-
  and ⌘0, the 30% to 500% limits, the same zoom for a site's pages across tabs, browser and web app
  windows, links, redirects, back and forward and a relaunch, a new view's (popups included) first layout at the remembered zoom, zooming while a slow, cancelled or
  failed navigation leaves the page on screen, actual size elsewhere and in another profile, nothing recorded but the site, and no reload or loss of typed form text or history;
- site completion, typed key by key into the real field editor: a visited site's start completes with
  the added part selected and Return opens the stored home page (an https site, not the http address
  the shown text would give), the site's name in other capitals does too and beats a more visited
  longer site, a whole address typed opens as typed rather than as a more visited `www.` alias, a shown
  site stays when another overtakes it, choosing Open Location again puts back the page's address with no
  completion so Return opens that address and typing again completes again, Return opens what was
  typed as typed text once the shown site was pushed out (`loc` searches) and ⌘Return searches it, Backspace drops the completion,
  ⌘Return searches even text that reads as an address, a never-visited word searches, another profile
  completes nothing and its Return searches, typed credit stays with the typed navigation when a
  clicked link replaces it and when a page commits after the next load was issued (W19), a refused new
  tab, split pane or Add Pane leaves no typed address staged, History > Clear Site
  Suggestions clears only its own profile and takes back a completion showing in the field, launcher or
  split picker, after which Return opens nothing from it, as does switching the launcher's window to
  another profile, even one that remembers the same site, a launcher refresh keeps another chosen row
  but chooses nothing for a forgotten site, Return that finds the shown site forgotten and the chosen row
  no longer listed opens nothing, as does a real commit that changes the chosen row and pushes the site
  out of a full memory, only the site is remembered across a relaunch, and the
  launcher lists the visited site first or right after an open tab on it, the split picker lists it first, and both open its home page in a new tab or the new
  pane;
- split view with three and four live pages: added from a row's menu, three side by side at equal
  shares and at least 260 pt each, four in two rows of two with a divider in each row and one between
  them; focus moves left, right, up and down by the menu and by a click; Move Left and Right trade
  places; removing an inactive page keeps the focus, closing the focused one hands it on; dragged
  shares of one row and between the rows are saved and, with the order and focus, come back after a
  relaunch with every page loaded; a background link keeps the split; a window too narrow for three
  columns shows the focused page alone and says so; VoiceOver names each pane, row badge and divider;
  and no page reloads or loses its typed text throughout;
- the sidebar split chooser puts a loaded chat beside a loaded document, the divider tracks its grab
  point, and Leave Split View retains both web views and the focused page;
- a tab's row menu offers one way to end a split, Close Split View, only while one is on screen, and
  Leave Split View is unavailable without one;
- with Settings in front, File > Profiles lists the browser window's profiles with its own checked, and
  Tabs > Split With Open Tab lists its pages and opens the chosen one beside the selected page;
- split view with a document editor and a chat page: Tabs > Open in Split View, the launcher
  and a row's menu open it; typing goes to the focused side; a click (on the page or a blank side's
  start view) and Focus Left or Right Side move the focus, and the address field, back, reload, zoom and
  find follow it; swapping and closing the split keep the same web views, typed text and page
  state with no reload; the dragged divider share, order and focused side come back after a
  relaunch, a crash without saving and a reopened window; closing either side (⌘W, the row's close
  button, a kept page) leaves the other usable and a reopened tab comes back alone; other tabs,
  popups and background links, a move to another space or a drag into another window (the page
  that stays is shown and focused) and a delete leave clear ownership; a
  narrow window shows the focused page alone with a notice that goes when it widens, and a window
  that can grow is widened; a second window takes both pages only when asked; a dialog stays on its
  side without taking the keyboard; VoiceOver names each side, the divider and the rows; web app
  windows have none; hiding the sidebar and bringing it back, with a split on screen and after closing
  it, in compact mode and not, always leaves the pages beside the sidebar, at least 320 pt wide;
  ⌃⇧=, ⌃⇧⌘← and ⌃⇧⌘→ belong to one menu item each, none uses VoiceOver's
  Control-Option, and they reach the menu bar from a page;
- customization controls persist and change the window (accent, width, compact, icon); the sidebar look
  editor, from Loon > Sidebar Settings… and a space button's menu, sets Neutral or Tinted Glass and one hue
  and strength that draw every space in every window at once, new spaces, a new profile's first space and an
  Arc import too, starting at hue 232 and 18 % in a new library, recolor the rows already on screen without a
  reload, rewrite no space's own tint, keep the solid fallback under reduced transparency and under
  increased contrast, and survive a relaunch; a library saved with no glass setting opens in Neutral Glass with
  its 0.12 default strengths cleared and a chosen strength kept, and one with Tinted Glass saved but no shared
  look reopens Tinted, drawing each space's own tint with its rows kept; and
  the extension toolbar stays usable in the sidebar, compact or not, overflowing into a menu when the
  sidebar is narrow;
- the sidebar stops at 320 pt and at two fifths of a narrow window, by the divider, the slider, a stored
  480 pt and a relaunch, without rewriting the stored width, and widens again with the window; the
  narrowest is unchanged; a width dragged just before its window closes is saved then;
- the launcher's card is where `LauncherLayout` puts it for the window's measurements: in the middle of
  the page area at every sidebar width, following the divider, the sidebar hiding and showing and the
  window's size while open with what was typed and the keyboard kept, inside a short window; in a split of
  two and of four over the pane with the keyboard, where a typed address, a blank tab and a found page take
  that pane's place at its size while the replaced page stays in the sidebar, live and unreloaded, the
  other panes are untouched and Escape changes nothing; a pane too narrow gets the page area's card;
- a window with no tab opens the launcher once, with the keyboard and hidden: after the last tab is closed,
  archived or moved away, in a new window and after a launch with none; Escape leaves the empty page until
  the window has shown a tab and is empty again; a restored session with tabs opens none;
- the current space's accent fill, over every accent preset and tint, in Light and Dark, stands apart from
  the sidebar at least as much as macOS's unfocused selection does (or stops only to keep what is drawn on
  it at 4.5:1); the selection plate over every accent preset and tint, the sidebar look's hues up to 40 %
  included, in Light and Dark, is a neutral white with no accent at rest, keeps its title at 4.5:1
  wherever the bare sidebar does and its keyboard ring at 3:1, thins in Dark only as far as the title
  needs with an edge that strengthens in step to 3:1 at no wash, gains the window's separator edge on rows and
  favorite tiles alike when the sidebar learns Increase Contrast is on, and the drawn pixels match it, its Light shadow falling below a row and a
  favorite tile alike; the launcher's chosen result alone has a medium title; after the reload each selection causes, the selected row still shows its
  close button and medium title; titles use the space of hidden buttons; closed kept rows dim their
  icon; the address field's ring follows its editing through Escape and Light/Dark switches; keyboard
  focus in the list shows as a solid edge at 3:1 (set directly, as a hidden window is never key);
  eight spaces leave the sidebar at its width down to the narrowest, every space's button shows whole
  and the current one takes drops; moves to another space by button, menu or command say
  where the items went, moves in view say nothing, and the page is not reloaded;
- an empty space shows only its own heading (icon and name, one line) and no instructions at 180, 200 and
  260 pt, compact or not, besides the kept items' sliver and the one-line New Tab row (VoiceOver still names both sections); a stored 160 pt
  shows at 180 and is not rewritten; resizing back and forth keeps the rows, selection and keyboard;
- populated sidebars keep the space name legible in the window's light and dark high-contrast appearances;
  choosing among identical long tab titles uses a separate site/path subtitle and stable copy numbers;
- a space without an icon shows its initial, so two such spaces with different initials look different
  and neither looks like the grid symbol; Tab from the list reaches the current space's button (after the
  File Library button when Keyboard Navigation is on), which draws its focus edge, the right arrow switches
  to the next space with the keyboard on its button, and Shift-Tab returns the same way to the list;
- the bottom strip at 180, 260 and 320 pt in light and dark has the File Library button left of the space
  buttons, which sit in the middle, and + right of them, none cut off; with 1, 4, 9 and 14 spaces at 180,
  260 and 320 pt in light and dark every space's button shows whole between the two without scrolling,
  as 16 to 26 pt icons, as dots of at least 9 pt beside the current space's icon, or in two rows (14 at
  180 pt), in order and without widening the sidebar; ten spaces fit one row at 180 pt and eleven wrap; a
  dot keeps its tooltip, VoiceOver label, button role and space menu, takes a drop and is reached by the
  arrow keys; the pointer gives +, the File Library button, a dot and the current space a 28 pt fill
  centred on it, darker while pressed and gone when the pointer leaves; the heading's icon and one-line name sit above the kept items;
  + lists New Tab, New Split, New Folder, New Easel and New Space with the menu
  bar's shortcuts, and each acts; Tab reaches + after the current space's button, + draws its focus edge
  and Space opens its menu; a click on the heading opens the sidebar look editor, a double-click renames
  without opening it, Escape keeps the old name and the name survives a relaunch; a space button's
  Rename shows and names that space, a draft is saved to its own space when another space shows first, and
  Rename on an empty space keeps the keyboard until the name is done; New Space works from a space button's
  menu; the menu bar's ⌘T, ⌃⇧=, ⌃⌥⌘N, ⌃⇧E and ⌃⌘N run the + entries, and New Easel from + or ⌃⇧E adds
  one easel and shows its canvas; New Folder lands just after the selected
  kept tab, in its folder, opening a closed folder to name it;
- with nine spaces and long titles at 160 (shown at 180), 180, 240 and 260 pt every space's button shows
  whole between the File Library button and **+**, at least 16 pt wide as an icon or 9 pt as a dot, the navigation keeps clear of the window buttons, rows stay one
  line with the full title in their tooltip and VoiceOver label, and favorites are tiles at least 44 pt wide;
- favorites' tiles show the same live page without a reload, read as buttons to VoiceOver ("Title,
  favorite, closed"), reorder by drag, take tabs dragged from the list (the page keeps running), refuse
  folders with the reason, leave for the list or another space's button, offer an empty tile during a drag
  when there are none, move by arrow keys and open with Return, and keep the row menu;
- switching between Light and Dark, by the window or by the whole app as the system setting does,
  recolors the sidebar's New Tab row, buttons, row controls and address placeholder for the new
  appearance over a custom tint, readably, empty or with items, at 180, 200 and 260 pt, with no
  settings change, and in place: the same row views and heights, selection, keyboard focus and
  half-typed address or inline rename;
- the address field at rest shows the site (a loopback page's host and port, an HTTPS host without `www.`)
  with the full address as its tooltip; a click and ⌘L show the full address all selected, Escape shows the
  site again, and the hover button and ⇧⌘C copy the full address without user info;
- Return and Escape in the address field give the page the keyboard, ⌘L and a blank tab from the launcher
  show a hidden sidebar first while the launcher leaves it hidden, and the placeholder uses the
  contrast-checked hint color;
- the sidebar's rows, its tab order, the command bar's entries and results and the address field's
  suggestions match the store through moves, space switches, collapses, changes made without a
  redraw and a relaunch, in two windows, with a typed query kept while the library changes under it;
  a folder's disclosure triangle writes the change through at once and the outline is redrawn only
  once it has finished collapsing or expanding (redrawing in the middle crashed AppKit), keeping the
  inner folders' state and the shown page's selected row;
- the command bar's details, key hints and notices and the suggestions' 11 pt details read at 4.5:1
  in Light and Dark; the entire New Tab row opens the launcher; the custom accent color, a row's loading spinner and the load progress have names for VoiceOver;
- no title band appears with the sidebar shown or tucked. Tucked, the pages fill the window inside the inset,
  the window controls hide until the sidebar peeks, resting 0.15 s on the left edge or dragging a tab there
  brings the peek out over an unchanged page, menus, a rename, a drag, the launcher, the File Library and
  popovers keep it out, it leaves 0.4 s after the pointer, ⌃⌘S and its sidebar button dock it, and the window
  menu retains its title; a web app whose address
  gives a file says so; a favorite's command bar detail does not repeat itself;
- resting the pointer 0.3 s on the File Library button shows the six newest files, mixed and newest
  first, inside the sidebar just above the strip at 180, 260 and 320 pt; they stay while the pointer is on
  the button or the list and go once it leaves both; a click opens the Library instead; rows are 52 pt with
  a 40 pt picture, show a download's size, a running download's progress and Cancel, open on Return or a
  double-click, drag their file and keep their menu; the rows a change redraws match a full reload;
- the Library opens from the button, View > Show File Library and the launcher, one overlay at a time,
  widens from the sidebar's edge to 420 pt over the page at 180, 260 and 320 pt (and at the window's edge
  with the sidebar hidden) while the page keeps its frame, counts and chooses All, Screenshots and
  Downloads, groups tiles under Today, Yesterday and earlier dates, filters by name and date, says when each
  collection is empty, reaches every control by Tab, ⌘F and the arrows, opens with Return, returns to the
  tabs on Escape or Back, cancels a running download from its tile or menu, refreshes a tile's picture when
  the file arrives, widens in 0.2 s unless Reduce Motion is on and is drawn solid with Reduce Transparency;
  Capture Page saves a PNG through the save sheet (answered by the test) with the page's title as its name,
  saves nothing when cancelled, puts nothing in the download folder, lists the capture with the top of the
  page as its picture, and is offered only with a page on screen;
- the address field's suggestions list only the window's profile's web pages, make no request
  while typing or choosing, leave Return to open what is typed until one is chosen, show a chosen
  open page with the same web view, form input and JS state and no reload, reopen a kept one, refuse
  one that went away, hide on Escape keeping the typed text, keep the keyboard flow of Tab, ⌘L, ⌘T
  and ⇧⌘A, never answer a page's waiting dialog or touch another window's editing, and fit compact
  and wide sidebars;
- Loon > Make Loon the Default Browser… follows a stand-in for macOS's link handlers: enabled while Arc opens
  either scheme, **Loon Is the Default Browser** and disabled once Loon opens both (identifiers compared
  without case), disabled for a copy claiming no web links; it asks for `http` then `https`, once when the
  first answer changed both, stops when the person keeps Arc and says nothing then, and says when links now
  open in Loon. The sidebar offer shows only once the launch starts it, in every window, goes from every window
  when dismissed or accepted, does not come back after a relaunch, is not made while Loon is the default or
  cannot be chosen, and sits above What's New and the space bar with its title whole at 180, 220 and 260 pt.
  Hidden runs refuse to ask macOS. No test reads or changes this Mac's default browser. A link handed over
  without a host, or a file, opens nothing and the sidebar says so. `AppCopyScriptTests` run
  `scripts/background-check.sh` on a stand-in bundle with Loon's Info.plist and check the copy claims no web
  links or documents, and run `scripts/install-macos.sh` into a scratch folder: it installs, replaces an
  earlier Loon, and leaves another app named Loon.app, a link and a running Loon alone;
- web apps open in their own window in the right profile, keep their row when closed, restore
  history, send other sites to tabs, and move between window and tab without reloading;
- the command bar lists only the current profile, groups its list (recent tabs, other spaces and three
  actions with nothing typed; a top hit, the typed text's row and groups of at most four when typed),
  steps the arrow keys over the headings, says the selected row's action, filters predictably, follows
  the library while open, activates the same live page without a reload (opening collapsed folders and switching
  spaces as needed), puts focus back on Escape, refuses removed or moved-away items, and opens a typed address or
  search in a new tab (blocked ports and non-web addresses are refused in the bar); as the launcher (⌘T)
  it sits in the middle of the page area, Return with nothing typed gives a blank tab, Escape opens and
  loads nothing, and its commands (Extensions, Library, Customize Space, About Loon, New Space, split
  view, Toggle Sidebar) do what their menu items do;
- Print… (⌘P), Share…, Copy Link as Markdown (⌥⇧⌘C) and Duplicate Tab are in the menu bar with their keys
  and in the launcher only while the page with the keyboard is loaded, off on a blank or failed page; Print
  prints the focused side of a split to a PDF holding that page's text and not the other's, and ⌘P reaches a
  page first, which may keep it; Copy Link as Markdown copies `[title](address)` with the title's brackets
  escaped and no `name:password@`, from the key, a row's menu and the launcher; Duplicate Tab adds one
  temporary tab just below the original (at the top for a kept tab) with the same address while the
  original keeps its web view without a reload; Print, Share and Copy Link as Markdown work in a web app
  window, where Duplicate Tab is off;
- ⌘W, ⌘T (the launcher), ⌘L and ⇧⌘A, pressed through WebKit's real key path with the menu bar installed, run once
  in the window showing the page even when the focused page cancels Command keys, and from the
  address field, find bar and command bar; find, zoom, editing and every other shortcut still go to
  the page first, plain typing stays typing, and web app windows leave all four keys to their page;
- a page's alert, confirm and prompt take the keyboard from the focused page in browser and web app
  windows: Return accepts (a confirm guarding a page button runs its action once, with no key
  replayed into the page afterwards), Escape cancels, the prompt answers with typed text, a Return
  that reaches the waiting page answers too, whole presses (down, an auto-repeat, up) of Return,
  keypad Enter and Escape leave nothing of the answering press for the page while the page's own
  later presses reach it once, typed prompt text survives a tab switch and a move to another window
  and back, the page gets the keyboard back, the address field,
  find bar and command bar keep it when a dialog appears, another tab's or window's dialog is left
  alone, and ⌘L, ⇧⌘A and ⌘W still act at once;
- every kind of page prompt (permission, alert, confirm, prompt, another app's link) shows the asking site
  beside its icon, its request, message and answer field at full height, 400 pt wide where the page has
  room, at the narrowest window and a wide one, with the find bar open or not and drawn as the same sheet,
  and its answers at the trailing edge with their keys unchanged; Return refuses a camera, microphone and camera-and-microphone
  request, and Don't Allow shows ↩; the New Web App sheet is as tall as its content, title included;
- find in page (in browser and web app windows) searches as you type, goes to the next and previous
  match with wrapping, says "No matches" after a miss, moves below a page prompt, hands the keyboard
  back to the page on Escape, is disabled for crashed or failed pages, drops an answer that
  arrives after the tab, profile or window changed, and collapses the old selection where a page
  that wraps its own selection calls cannot intercept it;
- imported synthetic MV3 fixtures run in Loon tabs: explicit grants, content script to service
  worker messaging with storage, badge and toolbar popup attributed to the tab, disable and
  re-enable, deny, uninstall, tab events keeping one id across moves, extension-opened tabs and
  windows, a declarative rule blocking a script, a failing service worker reporting its error
  without stalling, unsupported requests listed and never offered, broken packages refused, and
  extensions kept per profile.
- private windows: two private windows and the profile share no cookie; private browsing, a zoom, a
  site icon and a closed tab leave the library and every file in the data folder but Downloads
  unchanged while a download still saves; quitting discards them; ⇧⌘N, ⌘T, ⌘W and find work there;
  the sidebar shows only a Private heading and its tabs and refuses keeping; only an extension opted
  into private windows runs in one, sees it, and shows its popup from that window's button.

`PackagedAppTests` checks the built app's Info.plist claims `http`, `https`, HTML and XHTML as a viewer. It
runs the built app in background-check mode and verifies from outside the
process that it never had an on-screen window, never became active and kept the prohibited
activation policy. It also SIGKILLs the app on a synthetic library after it opened a page, then
relaunches it and checks the same rows, nesting, order, customization and selection come back with
only the selected page loaded; it runs an imported extension's content script in the packaged
app's tab; it opens the command bar hidden and checks the results in the receipt; it removes, on
launch, the store of a profile deleted from its library after the packaged app had stored site data in it;
and on a library holding `name:password@` addresses an older build saved, it removes them from the file
while every other stored value stays as it was.

`BuildHygieneTests` runs the real build script on a copy of the sources in a temporary directory
and checks the packaged executable's bytes: a release build holds no checkout, home or `/Users/`
path and no debug map, its signature verifies with the hardened runtime on, its dSYM sits outside
the app with the same LC_UUID and resolves a shipped symbol to its source file, two release builds
from same-length checkouts are byte-identical once unsigned, and a `--debug` build keeps its paths
and symbols and writes no dSYM. Each build also fails if dsymutil, SwiftPM's own or the script's,
reports an object or module it could not read.

`ReleaseScriptTests` run `scripts/release-macos.sh` from a scratch git checkout on a small app compiled for
the test, with a framework and two helper apps, signed for real and ad hoc with stand-ins for Apple's notary
tools; see [release.md](release.md#tests).

## Design notes

- **One source of truth.** `LoonStore` holds every profile, space, node, order, selection and
  setting. Windows render it and change it only through `Command`s, then apply the returned
  `CommandEffects` to live pages (close, unload and keep the row, or recreate in a new profile).
  The live page map is keyed by the persisted `NodeID`; a page's runtime id and web view are
  never stored.
- **One profile, one store, one extension host.** `WKWebsiteDataStore(forIdentifier:)` uses the
  core `ProfileID`, and the profile's `ExtensionHost` is attached to every configuration before
  its web view is created. Popups use the configuration WebKit hands over, so they stay in the
  opener's profile and extension controller. Extensions restore in the background; a broken one
  cannot hold up launch.
- **A private window is a browser of its own.** ⇧⌘N makes a second `BrowserApplication` for the
  window, in private mode, whose library is an in-memory LoonCore store (`LoonStore.inMemory()`, SQLite's
  `:memory:` database with no file, lock or log) holding one profile and one space. Its profile's
  `BrowserProfile` uses `WKWebsiteDataStore.nonPersistent()` and the opening profile's `ExtensionHost`,
  attached with `configure(_:privateDataStore:)` and reported to extensions as a private window, so
  WebKit runs only extensions with private access there. The private browser accepts only commands on
  tabs in its one space, records no visits, history or zoom, and keeps icons in memory. It shares only the
  app-wide downloads, the default browser check, the ad blocker with its View menu switch, and the
  Loon > Links settings; both settings stay in the opening library, while sites it allows ads on stay in its
  in-memory store. Its data folder is a temporary folder name that nothing creates. The browser that
  opened it holds it until its window closes, then lets go of its pages, store and library.
- **Web view lifetime.** A page is created on first display. Only the shown page is in a window;
  others stay alive, detached, until they sleep (`PageSleep`: memory pressure or 30 minutes out of
  view), which saves their history and unloads them where they are. Closing a window
  unloads its pages with their history saved; their rows stay in their spaces.
- **One user content controller per page.** A configuration copy would share its profile's controller,
  so each page, popups included, gets its own (`BrowserProfile.makeUserContentController`). The ad and
  tracker list is then added to or left out of one page as its site changes, as a main-frame navigation
  is allowed and again at its commit, without compiling the list again for each allowed site: WebKit lets
  an exception cancel only rules in its own list.
- **Page content has no native bridge.** The shell registers no script message handlers. Typed
  input only navigates to http(s); pages cannot put a `data:` document at the top level, cannot
  open other apps, and can open windows only from a user gesture.
- **Prompts are in-tab and attributed**, refusing is the default, and the address field shows the
  committed URL truthfully, as in the shell's first milestone.

## Compatibility identifiers

The browser was first called CRS, then Crest, then Loom, and is now Loon. The last
rename changes the product, **not its storage**. New installs and upgrades use exactly
the same path, database, writer lock and window frame keys as Loom. Neither app
creates a second default library; only one writer can open it at a time. There is
no new migration era and no copy, replacement or deletion of an existing Loom library.
Loon has no separate app-managed Keychain namespace. WebKit identity stays intact.

| Earlier names (Crest, then CRS) | Now | How existing data gets there |
|---|---|---|
| Library folder `~/Library/Application Support/Crest`, `~/Library/Application Support/CRS` | `~/Library/Application Support/Loom` | Moved at launch, before the library opens (`LibraryRename` in `Packages/LoonCore`). Only for the default folder; a `--data-dir` folder keeps its name. |
| Database `crest.sqlite`, `crs.sqlite` (with their `.lock` files) | `loom.sqlite` | Renamed at launch, in the default folder or a `--data-dir` one. |
| Window frame names `CrestBrowserWindow` and `CrestApp-<node id>`, `CRSBrowserWindow` and `CRSApp-<node id>` | `LoomBrowserWindow` and `LoomApp-<node id>` | A window with no frame saved under its new name takes the one saved under its newest earlier name, saves it under the new name, then forgets the earlier ones. |

The move holds the lock of every earlier database name an earlier build could be holding in the
folder (its own, and `crs.sqlite.lock` or `crest.sqlite.lock` when that file is there) throughout,
so it waits, as "Another copy of Loon is using this library", while an earlier build has the
library open or is still moving it. It first renames the folder, then checkpoints the database's
write-ahead log into the file and takes it out of WAL mode so the library is one file, flushes it
with `F_FULLFSYNC`, renames it and flushes the folder, then removes the earlier lock files; the
store turns WAL back on when it opens the file. Every step is one rename on the same volume, so a
crash or power loss leaves the whole library under one name and the next launch finishes the move,
including a Crest folder that a Crest build left holding `crs.sqlite`. Profiles, spaces, folders,
tabs and their saved history, settings, zoom levels and each profile's extension folder are inside
the library folder and move with it. Sign-ins, site data, extension storage and camera or
microphone grants are not in the library folder and do not move (see the bundle identifier below).

Libraries found under more than one name, current or earlier (two or three of the folders, two or
more database files in one folder, or an earlier database beside `loom.sqlite` or its write-ahead
log), are refused with every path named, before anything moves: Loon does not merge, move or remove
any of them, and it opens again once all but one are moved out of the way. Running a Crest or CRS build
after the legacy move creates a new empty library under its own name, which the next Loon launch refuses
in the same way.

These identifiers keep an earlier spelling:

| Identifier | Why it stays |
|---|---|
| Bundle identifier `io.github.picturesuo.crs` (`macOS/App/Info.plist`) | WebKit keeps each profile's cookies, logins and site storage under `~/Library/WebKit/<bundle id>/WebsiteDataStore/<profile id>`, and persistent extension storage, the app's defaults (window frames) and camera or microphone grants are keyed by it too. WebKit has no supported way to move a website data store to another bundle identifier, and privacy grants cannot be transferred, so a new identifier would sign every profile out and reset those grants. It changes only by an explicit decision to accept that. |
| `PRAGMA application_id` `0x43525331` (`"CRS1"`, `Packages/LoonCore`) | The library file format's marker, not a name. Every existing library carries it, so a new value would make Loon refuse them as foreign or accept two values forever. It changes only with a file format that older builds must not open. |
| Arc import ID seed `crest.arc-import.v1` (`ArcImport.stableID` in `Packages/LoonCore`) | The IDs an Arc import gives its space, folders and tabs are hashed from it, and libraries hold those IDs. A repeated import finds what an earlier one added by them, so a new seed would add everything again. |

`PackagedAppTests.testPreRenameLibraryRestoresUnderLoon` opens a library written before the
first rename (as `crs.sqlite`) and `testCrestLibraryRestoresUnderLoon` the same library as
`crest.sqlite`, and both check that Loon shows the same profiles, spaces, tabs and settings from
`loom.sqlite`; `testPackagedAppRefusesLibrariesUnderTwoNamesAndLeavesThemUntouched` checks each
pair of file names is refused byte for byte. `LibraryRenameTests` (core) and `StorageNamesTests`
(shell) cover both earlier names: the moved logged changes, a stop after each step, a Crest move
left unfinished, libraries under two or three names, a library another copy has open or is moving,
and window frames.

## Known limitations

- Loon opens web addresses only. Local files, `.html` files included, are not opened, even though Loon claims
  HTML documents to be listed as a browser.
- No bookmarks import or sync. The archive is reachable through Reopen Closed Tab and the [Library](library.md).
- Several windows can show the same space, but a page is shown in one window at a time; the
  library remembers one selected space, so a relaunch opens one window. When another window takes
  a page, a window that showed its row as selected drops that selection, and clicking the row
  moves the same page back without a reload.
- Extension toolbar actions show in browser windows, not in web app windows or little windows. Muting a tab
  silences its audio and video elements only: WebKit has no public page mute, so sound made through Web Audio
  keeps playing. No Picture in Picture: public WebKit on macOS does not allow it.
- WebKit holds camera and location requests until a page is in a visible window, so hidden tests
  drive the shell's permission handling with live frames rather than WebKit's own request path.
- Offscreen screenshots approximate the macOS 26 glass sidebar with a flat fill in the window's
  appearance; the layout and controls are real. The tests do not cover foreground focus, privacy
  (TCC) prompts, DRM media or sign-in to real sites.
- Not a production security posture: ad hoc signing until a Developer ID is set up for releases
  ([release.md](release.md)), no app sandbox, no update channel, and
  WebKit's own process isolation is whatever the installed macOS provides.
