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
- Swift Package Manager fetches Sparkle 2.11.0 for signed updates. The build embeds it in `Contents/Frameworks`;
  only a [signed release](release.md) starts it, never a local build, test or hidden background check.
- The Chromium Embedded Framework (CEF) 160 for Chromium profiles, the
  ready-made Apple silicon build, pinned by version and SHA-1 in `scripts/fetch-cef.sh`. The build and test
  scripts fetch it (about 115 MB) into `~/Library/Caches/loon-build/cef`, build its C++ wrapper library
  there with CMake, and link `macOS/.cef` to it. Alongside Sparkle and CEF, the app links three local packages
  (`LoonCore`, `LoonExtensions` and `LoonRuntime`), AppKit, WebKit and the system SQLite.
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
the ad hoc signed Chromium framework. Every Chromium helper carries the same exception. `Contents/Frameworks`
holds `Sparkle.framework`, `Chromium Embedded Framework.framework` and the five Loon Helper apps.
`scripts/chromium-runtime.sh` signs each Chromium helper ad hoc with the entitlements Chromium documents for its kind of
process: JIT memory for the base, GPU, renderer and plugin helpers, and, for the plugin helper, unsigned
executable memory and code that is not Loon's. The framework keeps only Chromium's English locales: Loon sets
no Chromium locale, so Chromium shows its own text, such as form validation messages, in US English whatever the
system language. It is built for the
host CPU only, so the packaged app is Apple silicon (`arm64`) and macOS 15.4 or later; it does not
run on Intel Macs. It is signed ad hoc, not with a Developer ID, and not notarized; `scripts/release-macos.sh`
signs a release copy with Loon's own certificate, and notarizes it once a Developer ID is set up
([release.md](release.md)). Its Info.plist claims `http` and
`https` links and HTML documents, so macOS lists it as a web browser; see [Default browser](#default-browser).
Only `--install` puts it in `/Applications`: `scripts/install-macos.sh` copies it to `/Applications/Loon.app`,
replacing only an earlier Loon there (an app with the same bundle identifier that is not running) and refusing
anything else at that path, a link included, then registers that copy with LaunchServices. Without `--install`
nothing is installed.
[install.md](install.md) says how to install it, open it on another Mac, update it and remove it
completely, and [privacy.md](privacy.md) lists every connection it makes on its own.

The app icon is `macOS/App/Icons/AppIcon.icns`, and the pictures of the eight icons the running app chooses
from ([App icon](#app-icon)) are copied from `macOS/App/Icons` to `Contents/Resources/Icons`. That artwork is not
covered by the code license, and a source copy without it still builds: the app then names no icon, so macOS
shows its generic app icon and the empty page shows no mark. A site without its own icon shows its initial in
the sidebar either way, never the app mark. `PackagedAppTests` check whichever of the two the app was
built with.

The app carries Loon's licence, the Mozilla Public License 2.0, as `Contents/Resources/LICENSE`, and the
credits for Loon and the software it includes as `Credits.html`, which the standard About panel shows on its own
(**Loon > About Loon**, or **Help > Acknowledgements**). The credits repeat, word for word, the licence texts of
the notices beside them: `Lucide-NOTICE.txt` for the Lucide icons the window controls draw, and
`CEF-LICENSE.txt`, the licence of the Chromium Embedded Framework, copied with Chromium's own credits
(`Chromium-CREDITS.html`) from the pinned CEF distribution. They name the filter lists' licence too, whose notice
is `FilterLists-NOTICE.txt` ([Filter lists](#filter-lists)). `CreditsTests` keep the credits and the Lucide notice
in step with the icons the chrome draws, and `PackagedAppTests` check these files. The bundle separately
includes `Sparkle-LICENSE.txt` with the updater’s licence and third-party notices.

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

A normal launch keeps its library in `~/Library/Application Support/Loon` (database
`loon.sqlite`) and saves downloads to `~/Downloads`; when macOS asks whether Loon may use that folder, the
request says "Loon saves the files you download here." Nothing is imported from other browsers
until you ask: File > Import from Arc reads Arc's own folder, `~/Library/Application Support/Arc`, and
File > Import Arc Export File… and File > Import Bookmarks… read an export file you choose
([import.md](import.md)). A launch with
`--data-dir` or `--background-check` has no Arc folder unless `--arc-dir` names one, so tests and checks
never read yours. A hidden run (tests, background checks) never asks the Keychain for Arc's sign-in key;
tests give the import a stand-in, and a hidden-browser test fails if an import reaches for the real one.
A library an earlier build left under the name Loom, Crest or CRS is moved there at launch; see
[Compatibility identifiers](#compatibility-identifiers).

**File Library.** The File Library button at the bottom left of the sidebar holds this session's
downloads, page captures and screenshots.
Resting the pointer on it for 0.3 s raises
the four newest files from the strip across the sidebar, over the lower tabs, as Arc's: every kind mixed,
in 56 pt rows, each with a 40 pt picture or file icon, its name, its age in seconds under a minute ("35
seconds ago"; or progress and Cancel while it downloads, or why it failed) and, for a download, its size. The
site it came from leads that line where the whole line fits. Where it does not, a download's size and then the site are left out whole rather than cut short, so the age always reads.
The rows stop at the top of the strip, whose spaces stay in view. The list stays while the pointer is on the
button or the list and goes once it leaves both, or on Escape once a row has the keyboard. Return or a double-click opens a file, a row
drags a copy of its file to a page (which takes it as a file the site can upload), to Finder or to another app, the round folder button
on the selected or pointed-at row shows it in Finder, and the row's menu does the same.

A click on the button, View > Show File Library (⌥⌘L) or the launcher's File Library opens the **Library** in the
sidebar's place, 417 pt wide, with a rail of **Media**, **Downloads** and **Archived Tabs** (see
[Library](library.md)). It opens on the section shown last, or on the section of a file that arrived since. The
page beside it makes room and stays in use; with the sidebar hidden, the Library floats over the page instead.

- **Media** lists screenshots, page captures and downloads that are pictures or movies, newest first, as two columns
  of square tiles under Today, Yesterday and earlier dates. A tile shows its picture whole; its name and age are its
  tooltip and what VoiceOver reads. **Capture Page** sits at its foot.
- **Downloads** (⇧⌘J) lists every download in 56 pt rows under the same headings, those still running first in their
  day. A downloaded picture is in both. A picture whose download failed or was cancelled is only here.

Both have a search field and a **Filter** by date (**All Dates**, **Today**, **Last 7 Days**). The arrows move
through the files, Return or a double-click opens one, ⌘Return shows it in Finder, Delete cancels a running download
(never deletes a file), and ⌘F searches. Tab goes round the rail, search, filter, files, Capture Page and Back; on
the rail Up and Down move and Space or Return chooses. ⌘Return and Delete work in the recent files too. Escape or
Back returns to the tabs. A file moved or deleted since says so and offers nothing to open or show. With Reduce
Motion the Library appears without moving and the recent files only fade; with Reduce Transparency or Increase Contrast they are
drawn solid like the sidebar.

A file's name in the list and the Library drops its copy marker such as (1), its extension and
underscores; a generic name such as document, download, IMG_1234, Scan or untitled instead takes the
file's Spotlight title, a PDF's own title or the date a photo was taken, read once from that file on a
low-priority queue, and stays as it is when none of those says more. Spotlight gets 2 seconds to answer: on a
Mac whose Spotlight has stopped answering, the first such file waits that long and later ones do not wait, each
is named from the file itself, and page names go on arriving. A capture is named after the page it
shows. The site the file came from leads a file's second line, except where a failed download says why. The original file name stays in the
tooltip and in search, and no file on disk is renamed.

**Screenshots.** Each screenshot macOS saves while Loon runs (⇧⌘3, ⇧⌘4, ⇧⌘5 or the Screenshot app) joins the
File Library in every profile. Loon watches the folder chosen under Options > Save to in the Screenshot app, or
the account’s Desktop when none was chosen (even if Loon starts with a different home folder), looks it up again whenever Loon comes to the front, and lists only the files
macOS marked as screenshots (the `kMDItemIsScreenCapture` attribute), taken since Loon started; other files in
that folder are never listed. Renaming a screenshot in that folder keeps its one entry. A small picture of a new screenshot
rises over the File Library button, stays there for a second, then shrinks into the button, whose dot then shows.
A finished download does the same for 3 seconds: its picture, what Quick Look makes of a document, or its file
type's icon. Files that arrive close together pile up there, no more than three steps high, and each goes in. A
download that fails or is cancelled shows nothing. The picture takes no click and no keyboard, and it goes in at
once when the pointer comes onto it, or does not come out where the pointer already rests. With Reduce Motion the
picture appears and goes without moving. With the sidebar hidden or a page in full screen nothing comes out over the
page, and with the list or the Library open the file is listed there at once. With macOS’s floating thumbnail on,
the file, and so the picture, arrives when that thumbnail goes. macOS asks once whether
Loon may read that folder, the Desktop or Documents; until it is allowed, no screenshot is listed. A screenshot
saved only to the clipboard, or sent straight to another app, makes no file and is not listed. Hidden test runs
and background checks never watch the person's folders.

Beyond that folder, the File Library reads only the files Loon itself saved; it never lists the download folder
or any other folder. Downloads, captures and screenshots are not kept in the list after Loon quits, so it starts
empty at each launch. Quitting while a file still downloads asks first, naming the file or counting them: **Quit**
stops every download and Loon quits once the hidden partial file each was writing is gone from the download
folder, within 5 seconds at most, and **Cancel** keeps Loon open and the downloads running.
The button fills a ring while files download and shows a dot when a capture is saved or a download's or a
screenshot's picture goes in, while neither the list nor the Library's section for it is showing. The launcher and the
Library never show at once. The download folder itself is shared by every profile, so the per-profile list is a
view and not a separation of files.

**Capture Page** (File > Capture Page, ⇧⌘2 or ⇧⌘S, the Library's Capture Page, or the launcher) saves a picture of the page
with the keyboard as a PNG in the folder macOS uses for screenshots, without a save sheet or a reload.
It uses the page title, adding a number if the name is taken, and the sidebar says where it saved the file.
The capture joins Media at once. If the folder cannot be written, Loon reports the error instead. A tab or web app whose first navigation turns into a download never showed a page: a temporary tab
closes without an archive entry, a kept tab or web app (in a tab or its own window) keeps its row,
name and home with a blank address, so a download is not repeated at the next launch or reopen;
its blank page is titled with the web app's name until a page gives a title, and says that its address
gives a file to download. Go to Home Page still fetches it on purpose. A page that was already showing and then starts a
download is left as it is, and so is a page that asks for a file in one of its frames, as a site's Export button does
with a hidden one: a response sent as an attachment, or of a kind no page can show, is downloaded from any frame.
An error, a 204 or an empty body in a frame is no file, whatever kind the server says it is, and is not saved unless it
is sent as an attachment.
An address's `name:password@` part is never shown in the
address field and never written to the library, to saved tab history (a page with it in its
history is not restored with that history) or to a download's quarantine record; the page itself
still loads with it as typed. A library from an older build that saved such addresses has the
`name:password@` part removed from them when it opens (see [core](core.md)); SQLite may keep the
old bytes in free space until it reuses that space, so this is not secure erasure.

| Option | Meaning |
|---|---|
| `--data-dir DIR` | Use another library directory. |
| `--downloads-dir DIR` | Save downloads somewhere else. |
| `--search-template URL` | Send every search to this http(s) URL, with `%s` for the query, instead of each profile's search engine. |
| `URL ...` | Open these http(s) pages as tabs (each must have a host). |

## Filter lists

The ad and tracker blocker is built from copies of [EasyList](https://easylist.to/easylist/easylist.txt) and
[EasyPrivacy](https://easylist.to/easylist/easyprivacy.txt) in `macOS/App/FilterLists`.
`scripts/build-macos.sh` converts their network filters with `scripts/filter-lists-to-content-rules.py` into
one JSON list, and prints how many rules it kept and why it left the others out: element
hiding, regular-expression filters, options WebKit cannot express (such as `csp`, `redirect` and
`removeparam`) and a `domain=` list that both includes and excludes sites. Exceptions (`@@`) are placed after
every blocking rule, because WebKit lets an exception cancel only the rules before it in the same list. The
converter refuses a result over WebKit's limit of 150,000 rules per list (`maxRuleCount` in WebKit's
`ContentExtensionParser.cpp`); the December 2026 lists give about 113,000. The app carries the list compressed
with LZMA (xz), about 1 MB in place of 13 MB, as `ContentRules/<digest>.json.xz`, named by the first 24 hex digits
of the JSON's SHA-256. The build keeps it in `macOS/.build/content-rules` under the digest of the lists and the
converter, and converts again only when one of them changes.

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
whose notes id is the previous release's unless given `--same-notes`, or whose body is over 1,000 characters,
and writes the notes into the release as `release-notes.md` ([release.md](release.md)). A missing resource
disables notes.
The last observed ID lives in `SeenReleaseNotesID` in the selected data directory, not global defaults.

## Feedback and bug reports

**Help > Send Feedback…** and **Help > Report a Bug…**, after What’s New in Loon, open one window over the front
browser window, with Idea or Bug picked; Bug, Idea and Other switch between them. It holds the person's words and the
lines sent with them, each shown in full with a tick: Loon's version, the macOS version, the Mac's model (its name in
the device tree, such as MacBook Air (M1, 2020)) and the window's engine start ticked; the page's address and a picture
of the window start unticked. The address shows under its tick in full, scrolling past three lines; one longer than the
service's 5,000 characters is refused before sending. The picture shows the window with its sidebar's tab names and every
page of a split, and its thumbnail opens it larger. Only ticked lines are sent, with fixed `User-Agent` and
`Accept-Language` headers and no cookies, and apart from what the picture shows, no History, other pages or passwords. Choosing either item again brings the open window
forward while it holds unsent words, and otherwise opens a new one over the front window. A report that fails after
the code was confirmed is tried again from the first screen, which then says Sending as.

The first time, the window asks for an email address. Send has `board.loonbrowser.com` email a 6-digit code, which
works for 15 minutes and 5 tries; Confirm and Send proves the address, keeps it and the service's key in the library
(`LoonStore.feedbackAccount`) and sends the report. After that the window says Sending as that address and sends at
once. **Delete My Account…** asks once, has the service delete the account and forgets it in the library. When the
service no longer knows the key, because the account was deleted or proven again on another Mac, the window forgets it
and emails a new code. Past a daily limit the window says when to try again. The service is the request board's Worker
([release.md](release.md#the-request-boards-service)); what it keeps is in [privacy.md](privacy.md#feedback-and-bug-reports).

## Welcome

The first time a library opens in a window, Loon shows a welcome window over it, in five steps with Back and
Continue:

1. **Bring your browser over**: **Arc** imports Arc's sidebar in one click, as the sidebar offer does (see
   [import.md](import.md#one-click-from-arcs-folder)); **Another browser** picks a bookmarks file and imports it
   ([import.md](import.md)); **Start fresh** skips both and answers the Arc offer, which does not come back. The Arc
   choice is disabled, and says why, when Arc's sidebar file is not on this Mac or the library is a separate one
   (`--data-dir`). When macOS refuses Loon the folder, the choice stays on and asks for it. After an import the
   step shows what came over as a title, one line and count chips, with the rest under **Details**, **Undo**, and
   **Review…** when Arc has [extensions](import.md#extensions) to bring over.

   On a library this build just made that is still empty, leaving this step without an import (Start fresh,
   Continue or closing the window) adds the starter set, and the Start fresh choice says "Six favorites and two
   spaces to start": the favorites Gmail, Google Calendar, Google Drive, YouTube, Spotify and Wikipedia, the
   Home space with a **Read later** folder and a **Work** space (briefcase icon, the next accent, as File > New
   Space gives) with a **Projects** folder, each folder empty and shown only in its space, at the Regular 250 pt
   sidebar. Their icons are fetched at once by the launch icon pass ([privacy.md](privacy.md)). Choosing Arc or
   Another browser first adds nothing; going Back after Start fresh and importing takes the set away in that
   import. Arc's import brings it back with its Undo; a bookmarks file has no Undo, so its question says first
   what will go for good. A later import takes away only starter items still as Loon added
   them ([import.md](import.md#the-starter-set)). A library opened from disk, an update and **Help > Welcome to
   Loon** never add it.
2. **Make it yours**: the sidebar look editor from Settings > Appearance, the sidebar size (Narrow, Regular or Wide,
   for every space of the profile), and the profile's spaces, which you can rename, give an icon or add to, beside
   a preview of the sidebar.
3. **Pick your icon**: the eight [app icons](#app-icon), Beanie chosen to start, and **Follow the seasons**.
4. **A short tour**: Boosts and the sidebar look first, then the launcher, spaces and Split View, and a note that
   Loon is open source.
5. **Make Loon default**: one large button that asks macOS, as the menu item does (see
   [Default browser](#default-browser)), or **Not Now**. Either one answers the sidebar's offer too. When Loon
   already is the default, or this copy cannot be chosen, the step says you are all set.

Closing the window at any step ends it, and the library records that in the `meta` row `welcome`, so it shows
once per library. While it is open, the sidebar holds back its Arc and default browser offers; each follows once
it closes, unless the welcome answered it. **Help > Welcome to Loon** opens it again. Hidden test runs and
background checks never show it.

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

Once per library, after the first window of a launch shows (and after the [welcome](#welcome) on a library's
first launch), the sidebar offers it above the space bar in a card with Loon's icon, "Make Loon your default
browser" and a **Make Loon Default** button as wide as the card, unless Loon already is the default. The offer
asks macOS as the menu item does; its × dismisses it. Once you choose either, use the menu item, or answer the
welcome's last step, it is gone from every window and does not come back: the library records it in the `meta` row
`default_browser_offer`. A library that cannot be written makes the offer again at the next launch. Hidden test runs
and background checks never make the offer and never ask macOS. **Settings > General** says whether Loon is the
default browser and asks macOS the same way with **Make Default…**.

## Settings

**Loon > Settings…** (⌘,) opens one window with Loon's choices on six pages, on the page it last showed. It is
drawn as the browser is: the pages are listed in a sidebar with the browser's glass and tint, and the one shown lies
on a card beside it, in the rounded tiles of the Boost panel. Choose a page there (↑ and ↓ move between them), with ⌃⇥
and ⌃⇧⇥, or from the launcher by name; ⌘W closes the window. It is 720 x 540 points on every page and can be made
larger, or smaller down to 640 x 440; a page with more to show scrolls. As in Arc, Loon's choices live here rather
than in the menu bar: the Loon menu holds only About Loon, App Icon, Settings…, Check for Updates…, Make Loon the
Default Browser…, Services, Hide and Quit. The one switch also in a menu, View > Block Ads and Trackers, changes
the same stored choice, and the window shows a change made there at once. With Keyboard Navigation off, as macOS
ships, Tab still reaches every control, and VoiceOver reads a name for each.

- **General**: whether Loon is the default browser, with the button that asks macOS (see
  [Default browser](#default-browser)); whether Loon updates itself; **Keep playing videos in view**, see **The small
  video window** below; the three **Links** choices: open links from
  other apps in a little window, Peek other sites from favorites and kept tabs, and Shift-click opens Peek; and the
  search engine, see **Search engine** below.
- **Appearance**: the sidebar look editor (Neutral or Tinted Glass, and for Tinted the current space's color and the strength),
  the same settings Edit Space holds over the sidebar, and **Launcher highlight**: the color that fills
  the chosen row in the launcher and in the address field's suggestions, in every space. The first swatch,
  **Each space's accent** (the default), uses the space's own color; the next eight each use one color everywhere,
  and **+** opens the system's color panel for any other. A row under them shows the highlight as the launcher
  draws it. A color too light for white words to read at 4.5:1 is deepened toward black just that far. The choice
  is saved in the library, and a private window uses its opening library's.
- **Privacy**: **Block ads and trackers**, the same switch as View > Block Ads and Trackers, with a note under it
  while the list is being prepared or cannot load; **Show search suggestions**, on to begin with, which lets the
  launcher ask each profile's search engine for searches to suggest while you type (see [the command
  bar](command-bar.md#search-suggestions)); and **Browsing data**, whose **Clear…** opens the sheet History > Clear
  Browsing Data… opens, shown on Settings. Its ticks cover history and site suggestions, so the page has no other
  clearing buttons. **Passkeys** has the switch **Offer Touch ID after sign-in**, on to begin with and the same for
  every profile, then lists each passkey with its site, its account and **Delete**, which asks first (see
  [Passkeys](#passkeys)). Once the library has a second profile, a **Profile** menu above both chooses whose data
  and passkeys these are, the front window's to begin with.
- **Passwords**: the passwords saved in a profile in one list, A to Z by address, each row with the site's letter, its
  address and user name, and a field that searches both. A click opens a row in place, with the password's dots,
  **Show**, **Copy**, an edit button and a delete button. Show, Copy, edit and delete ask for Touch ID or your Mac's
  password first; the passwords stay open for 5 minutes after the last use, until Settings closes or shows another
  profile, and **Hide** puts the dots back. Edit refuses a user name another password of the address already has.
  **+ Add** by the page's title saves a password by hand: a website (`https://` is assumed and any path dropped), a
  user name and a password. It refuses a website Loon would not fill, an empty password, or a user name the site
  already has, and asks for no one, since it shows nothing saved. With no passwords the page says "Sign in to a site,
  then Save." While Arc's folder is on the Mac, **Bring from Arc…**, a quiet line under the list (a button in the
  empty page), brings Arc's saved passwords ([import.md](import.md#passwords)), then shows what came over with
  **Undo** for 30 seconds.
  **Copy** marks the password as one clipboard history apps leave out, and clears it after 90 seconds unless something
  else was copied since. When Loon cannot read the profile's passwords, the page says so with **Try Again**. **Never Saved** lists
  the sites you answered **Never**, each with **Remove**. With a second profile, a **Profile** menu
  chooses whose passwords these are (see [Passwords](#passwords)).
- **Boosts**: your own Boosts under **Yours**, then the ready-made ones, each on a tile with its site and a switch.
  **Edit** goes to the tab already open on the Boost's site, or opens the site in a new tab, and shows the Boost's
  panel over the page, where it can be renamed. The dots on a tile hold its Share choices and, for your own,
  **Delete**. From ten of your own, a field searches them all by name or site.
  On a WebKit page, click the Boost button at the end of the address field (see **The address field** below). It opens the
  site's newest Boost that is on, your own before a ready-made one, else your newest that is off, else a new one;
  a second click closes it. **Boosts > New Boost** in the site controls and **New Boost** in the launcher always
  start a new one. A new Boost is saved with its first change, so closing it untouched keeps nothing.
  The Boost opens in a small panel floating over the page's top-right corner, so
  the page keeps its width. Its top row holds the close button, the Boost's name, its switch and
  **Reset**. Below them, pick a tint on the color pad or one of four swatches (the slashed circle
  takes the tint off), a font from the grid of fifteen "Aa" samples (click the lit one again for the
  site's own font), which changes the site's words and leaves its code and icon fonts, and a text
  size in pixels or a letter case from **Size** and **Case**, where **Site default** removes that
  setting. **Code** opens a box for the Boost's own CSS. Each edit
  applies immediately without reloading. **Reset** takes all of this Boost's looks, hidden parts
  and CSS off the page at once and becomes **Undo** until the next change, which puts them back.
  The close button or the Boost button closes the panel. Select a Boost by name in the site menu to edit it
  again, or choose **Turn All Off** there to restore the site.

  **Share** at the bottom of the panel, or the dots on a Boost's tile in Settings, offer **Copy Link** and
  **Save as File…**. A `.loonboost` file is the Boost as versioned JSON: its name, site, a sentence about
  it, who made it, its hidden parts, its looks and its CSS, never a script. A `loon://boost#…` link
  carries the same bytes after its `#`, so no server is sent them. Opening either one in Loon (double-click
  the file, open the link from another app or click it on a page) shows a sheet with the name, site, what
  the Boost hides and changes and its whole CSS, with **Add** and **Cancel**; nothing joins the library
  before **Add**.

  A shared Boost can hide parts of a page and change colors, sizes, spacing and other looks that load
  nothing. Loon refuses the rest by name, in that sheet and when sharing: letter case,
  font weight and style, underlines, generated content, list markers, showing what the page hid, animations,
  addresses, custom properties, nested rules, rules that depend on what a field holds, and anything else not
  on the list in [core.md](core.md). Each of those can make a page fetch one of its own web fonts, or another
  file, at a moment that tells its server what you did. Fonts travel as the nearest generic family (Georgia and
  Charter as serif, Menlo as monospace, the rest as sans-serif), since a page may declare a web font under
  any other name; the save panel says so. Loon also refuses a name over 80 characters, CSS over 32 KB, more
  than 100 hidden parts and a file from a newer Loon. Your own Boosts have none of these limits.

  Six **ready-made Boosts** come with Loon, off until you turn one on: Hide Shorts and Hide Comments for
  youtube.com, Readable for news.ycombinator.com, Hide Promoted Posts for reddit.com, Wide Pages for
  github.com and Just the Answers for stackoverflow.com. Settings > Boosts lists them
  under **Ready-made** with a switch each, and the site controls on their site offer
  **Ready-Made:** with the name. Turning one on adds it to the library like any other Boost; it keeps its place in
  that list, and turned off it stays in the library with any change you made to it. Each is a `.loonboost` file
  inside the app that passes the checks above, except that its look may name one of the panel's fonts; a file that
  fails them is left out.

  Choose **Zap** in the panel, **Boosts > Zap** in site controls, or **Zap** in the launcher.
  The shortcuts use the open enabled Boost, otherwise the last enabled local Boost for this site
  or a new one. Point to highlight a part of the page, click to hide it and press Escape to stop.
  **Remove** beside a hidden selector brings that part back. Zap treats embedded frames as a unit.
  It prefers IDs, custom element names and classes to sibling positions, but a site redesign can
  still change what matches. Matching parts on other pages of the same host also disappear.

  All enabled Boosts apply in list order to the exact host, ignoring an initial `www.` but not other
  subdomains. They apply in every WebKit profile, including web apps, Peek, little and private windows.
  Edits in a private window persist in the opening library. Safe mode skips Boosts. Use only trusted CSS
  in your own Boosts: it can load remote resources and the page can read its adopted stylesheets. Loon installs them at
  document start in a separate WebKit content world and checks once a second while visible for sheets
  the page removed. A Boost never runs user scripts.
- **Extensions**: the extension manager (see **Extensions** below), on the front window's profile. **Extensions**
  in the launcher opens Settings on this page.

A private window's Settings… opens the Settings of the library that opened it, on the profile it was opened
from. A space's own name, icon and accent, and the sidebar's look, width and compact mode, are set in Edit Space… (⌃⌘,);
Appearance sets the accent of the space the browser window shows too, while the glass is tinted.

A link another app hands over opens in a little window, or as a new tab in the front window's space with
**Settings > General > Open links from other apps in a little window** off (see **Little windows** below). Loon claims HTML
documents only so that macOS lists it as a browser: it opens web addresses, and Boost links and `.loonboost`
files (which ask to add their Boost, see **Boosts** above), so any other file macOS hands it, such as an `.html`
file double-clicked in Finder, is not opened, and the sidebar says so.

## Using Loon

Swipe two fingers **left anywhere over the sidebar** for the next space, or right
for the previous space. Both directions wrap in the same order as the Spaces menu and
⌥⌘→ / ⌥⌘← (or ⌃⌘→ / ⌃⌘←). Vertical scrolling and page history do not switch spaces. The list
follows your fingers, the other space's list comes in beside it, and the space
buttons and sidebar colors change with it. Let go past half the sidebar's width, or flick, to switch;
let go sooner, or flick back, and the list returns with nothing switched. A modifier key calls the swipe
off. With **Reduce Motion** on, a swipe switches once it has moved 56 points.
With a mouse, push a **horizontal scroll wheel** over the sidebar, or hold **Shift** and turn an ordinary
one: right or down for the next space, left or up for the previous. Each push switches one space, however
far it goes; pause for 0.15 seconds before the next.
Drag the sidebar's right edge, anywhere from beside its rows to the page, to resize; every space shows the same width.

The page and keyboard switch immediately. The space's name and its tabs slide in 0.22 seconds, after a swipe
going on at the fingers' speed, as the space buttons change emphasis. Favorites, kept items, the line and the New Tab row stay where they are, and
the list stays where it is scrolled; they move too only when you change profiles. When either space has a folder only it
shows, everything from the first such folder down slides together, the line and the New Tab row too. With
**Reduce Motion** on, the list changes in place and the colors fade in 0.12 seconds.

**Motion.** Loon has one slide, 0.22 seconds without a bounce, and one fade, 0.12 seconds (`Motion.swift`). A click or key
acts at once and only the picture catches up: when a tab or folder opens, closes, is pinned or moves, its row
fades in or out, or slides to its place, and the other rows and favorites slide to make room; the selected row's plate, notices,
panels, the page's question bar, the address and the loading line fade. A second press never waits, and rows go on from where they are
drawn. The page itself changes in one step. With Reduce Motion nothing slides and the fades stay. A hidden sidebar and
the Library are faster: they come and go in 0.1 seconds.

**Windows come back after a quit.** The next launch reopens every browser window that was open, each
on its space, where it was on screen and with the tab or web app it showed, the front one in front.
Every window shows its tabs at once and its pages load after: the front window's selected page first, then
its other panes' and the pages of the windows behind it, one at a time. Loon records the windows a second
after they open, close, move, resize, change what they show or come to the front, and again at quit, so after
a crash they come back as they were a moment before. A window that was on a display no longer connected
opens centered on the main display, a window whose space was deleted since stays closed, and with none left
one window opens on the selected space. Private and little windows never come back. Addresses given on the
command line at launch open as tabs of the front window. In safe mode every window reopens with its
notice and no page until a click or Continue Normally, which loads them in the same order.

**The sidebar** shows one space at a time: the profile's favorites, the space's name, the profile's kept
items, which are the same in every space but for folders kept to one, and the space's own tabs, with no profile badge. The first space is Home and starts with a small loon. On upgrade Loon gives it to each profile’s first space still named Home without an icon, once. Under the favorites the space's heading shows its icon and name: a click hides
the kept items at once and the next one shows them again, and a double-click renames the space in place (Return keeps the new name, Escape the old one) and leaves the kept items as they were. A right-click on the
heading opens the shown space's menu, the same as its space button's, with Edit Space… first; it neither hides the kept items nor renames, and a private window's heading has
none. At the heading's right edge, always shown outside a private window and a rename, a 20 pt sliders button (Edit Space) opens the Edit Space panel beside it, over the
page, and a second press closes it; a long name is cut short before it. With
the pointer over the heading of a profile that has kept items, a caret after the name does the same, as Arc's caret hides
pinned tabs; while they are hidden New Tab and the tabs stay, with New Tab one row under the name and no line, and the caret stays, pointing right.
VoiceOver offers it as the heading's press and as an action on it. The choice holds in every space and window and after a
relaunch. Keeping a tab, making a folder or dropping an item there, or opening a kept item from the launcher, shows
them again. A list scrolled down fades out over 16 pt under the heading instead of cutting a row in half there, and a list that runs on below fades out the same way above the space bar, the update card and the recent files.

**A folder in one space.** A folder at the top of the kept items has **Only in This Space** in its menu, right under the
moves, when the profile has more than one space. Ticked, the folder and everything in it show only in the space on
screen, below the kept items every space shows and above the line; no badge marks it. Clicked again, the folder is back
in its old place in every space. A folder inside another follows the one it is in, and has no choice of its own.
- A tab or folder dragged into it shows only there, and one dragged out to the top shows in every space. A one-space
  folder dragged into a shared folder shows where that one does.
- The two groups stay apart: a shared item dropped among the one-space folders goes to the end of the shared ones, and
  a one-space folder dropped among the shared ones to the top of its own group. The drop line shows the real place, and
  Move Up and Move Down stay within the group.
- Dropped on another space's button or sent with Move to Space, it shows only in that space, in another profile too,
  after the usual question. Dropped in the list of a window on another space, it shows only in that space. A kept tab from
  inside it sent to another space of the profile joins the items every space shows.
- A window on another space that shows one of its pages lets go of it, as when a tab moves to another space; the page
  keeps running. The launcher and the address field find its pages from every space and switch to its space.
- Deleting its space shows it in every space again: a kept item always shows in at least one. New kept tabs,
  folders and imports go to the shared items, except a folder made inside a one-space folder or around one, which shows
  where that one does. An import never adds to a one-space folder of the same name.

**The address field** at the top of the sidebar shows the site of the page while you are not editing it: a lock
for HTTPS (or the page's other security glyph: a warning for plain HTTP, the info glyph for a page on this Mac),
then the site’s icon if the profile knows it, then the host without a leading `www.`, in regular weight. A long host is cut at its start, so the end of the
domain stays in view. An IP address or a loopback name such as `localhost` keeps its port, other hosts drop it;
a file shows its name; an address's `name:password@` part never shows; an internationalized host shows in the
same ASCII (`xn--`) form as the full address. An address without a host, such as `about:blank#…` or a `blob:`
page, has no site and shows whole from its start. The tooltip is the full address. A click anywhere on the field
outside its glyphs, or ⌘L, shows the full address, all selected, for editing, behind a search glyph, and Escape shows the
site again; a click that moves up to 6 pt before it lets go, as a trackpad click can, and a double click keep it all
selected, a longer drag from the site selects the part it crosses, and a separate click while editing places the caret. A completed site and matching suggestions use the profile’s saved artwork without contacting the site. With the pointer over
the field, two glyphs show at its right: a link that copies the address without its tracking parameters, as does
**Edit > Copy Link** (⇧⌘C) whatever has the keyboard (see Copy Link below), and on a web page the site controls, which
open the site panel (below). A little window, and an address that opened no page, have no site panel, so
only the link shows there, at the field's end. Once the shown page's address is copied, either way,
the link is a checkmark for 1.5 seconds, pointer or not, and VoiceOver says "Link copied"; Copy Link in a Peek's bar
and in a little window shows the same. A page that can have a
Boost keeps the Boost button at the field's end, a paint palette, pointer or not, and the two glyphs to
its left: a click opens the site's Boost (see **Boosts** above). It is grey like them, a Boost on or not; its name,
which VoiceOver reads, says when one is on. Over a tinted sidebar the grey moves toward the text color only as far
as it needs to read at 3:1 against the field, also where the glass draws the field closer to that color. A
blank page, a Chromium page, safe mode and little windows have no Boost button. A click where a glyph sits does what
that glyph does even when the field missed the pointer coming in and has not shown them, rather than starting to edit
the address. The site comes first: where the whole site would not fit beside the glyphs, as in a narrow sidebar, they
give way in turn until it does, the site controls first (the lock opens the same panel), then the link (⇧⌘C), then the
Boost button (the site panel's Boosts row), and they stay where they are when the pointer comes. A site still cut short
with none of them, such as a long bank site at the narrowest sidebar, has the site icon give way too; the lock stays.
A secondary click on the address at rest selects all of it for editing and opens the Mac's text menu, with Cut, Copy
and Paste, as in any text field.

**The site panel.** On a web page, a click on the field's site controls or on its lock (or its other security glyph)
opens one panel for the shown page's site in the window's profile, laid out as Arc's site controls: 235 pt wide,
with a caret pointing at the glyph clicked, which stays shown while the panel is open. At the top, four tiles act on
the page as their menu items do: **Share**, **Capture Page** (⇧⌘2), **Copy Link as Markdown** (⌥⇧⌘C) and **Print**
(⌘P). Under **Extensions** come the window's extension buttons, four to a row with their badges, and a last **+**
tile that opens Settings on the Extensions pane for the window's profile. Under **Settings** each of the site's
settings is a row, its name over its state, whose click opens its choices in place: **Zoom** (Zoom Out, Zoom In and
Reset to 100%, which forgets the site's zoom as ⌘0 does and lets the page fit its room again); **Allow Ads**, On or Off (see **Ad and tracker blocking** below); **Camera** and **Microphone**, each Ask (the default), Allow or Block for
the site (see page prompts below); and **Site Data**, the kinds of data the profile keeps for the site's
registrable domain (`example.com` for `www.example.com` and `mail.example.com`, as WebKit groups it), with **Clear
Cookies and Site Data**, which removes that domain's data in that profile only. A setting that lets the site do
something is drawn with a lit icon. WebKit's public API reports which kinds of data a site keeps but not their
size, so the row names the kinds, such as "Cookies and local storage", whole in its tooltip. The open page's own
memory of what it loaded is not counted, so a site that stores nothing reads None, before Clear and after it.
Clearing does not reload the page, so a page still open can store data again. A Chromium profile's panel has no Allow Ads or site data rows. At the
bottom, a pill says whether the connection is Secure, Not secure or Local. Arc's ... menu is left out: each of its
items is already one click away, in the rows above or the address field's link glyph beside the panel. Each page action, extension and the
settings tile closes the panel first; an extension's popup then hangs from the address field. Tab moves through
every tile and row and back round, even with Keyboard Navigation off, and VoiceOver names each
with its site; with Keyboard Navigation on, Shift-Tab from the address field reaches the lock, where Space opens
the panel. Escape or a click elsewhere closes it, and so does the
window showing another site. On a blank page, or while the address is edited, the glyph is only a picture.

**Search engine.** Text the address field or the launcher reads as a search goes to the search engine of the
window's profile: Google until you choose another in **Settings > General**. It shows one **Search engine** tile
there; once there is a second profile, it shows a tile for each, named after the profile. A tile's menu lists
Google, DuckDuckGo, Bing, Brave Search, Ecosia, Kagi, Startpage and Perplexity, then **Custom…**, which asks, as a
sheet on Settings, for an address of your own with `%s` where the search words go, such as
`https://search.example/?q=%s`. Use Address stays off until the address starts with `https://`, so what you search
for is encrypted on its way, names a site and has `%s` after it; the line under the field says what is missing. A
custom engine is named after its site, as in **Custom (search.example)…**. Each profile keeps its own engine in the
library, and deleting the profile forgets it. A private window searches with the engine of the profile it was
opened from; choosing another engine for that profile changes it for both. The launcher's search row names the
engine, as in “Search DuckDuckGo for “loon birds””. `--search-template` overrides every profile's engine for that
launch, and the row then reads “Search the web for …”.

**Page commands** act on the page with the keyboard (the focused side of a split, or an open Peek), from the menu bar or the
launcher, and are off while it is blank, failed or crashed. **File > Print…** (⌘P) opens macOS's print panel,
whose PDF menu also saves the page as a PDF. **File > Share…** opens the system share menu with the page's
address and title. **Edit > Copy Link as Markdown** (⌥⇧⌘C) copies `[title](address)`, the address as Copy
Link gives it, without tracking parameters, and the title's square brackets escaped. **Tabs > Duplicate Tab** opens the same address as a
new temporary tab just below the page, or at the top of the Tabs list for a kept tab or favorite, and shows
it; the page itself stays loaded. A page row's menu has Duplicate Tab and Copy Link as Markdown for that
row's page, loaded or not. Print, Share and Copy Link as Markdown work in web app windows too.

While dragging a tab, a rounded mark in the sidebar’s text color shows where it will land. Dropping into a
folder highlights the folder instead.

**The bar at the bottom** sits 25.5 pt above the sidebar's bottom, as Arc's, with the File Library button
at the left, one button per space in the middle, 34 pt apart, each an emoji or symbol about 13 pt across or
a letter 10 pt tall (the current one at full strength and in its own colors, the others in gray at 55 %), and
**+** at the right. Opening a space makes its button's icon hop 3 pt and settle over 0.7 s (not with Reduce
Motion). **+** turns into an x over 0.2 s (at once with Reduce Motion) and opens a
panel above it in the space's accent: New Space (⌃⌘N) and New Folder (⌃⌥⌘N), then New
Split (⌃⇧=) and New Tab (⌘T), with New Tab chosen. The arrow keys move, Return picks, and Escape, a click
outside or a click on the x closes it. The panel is 210 pt wide, or as wide as a narrower sidebar has room for; it never
widens the sidebar, and it leaves the shortcuts out where they would cut the names short. A space
button's menu has Edit Space…, Rename, New Space, Move Left, Move Right and Delete Space;
Edit Space… and Rename first show the space they act on, and Move Left on the first space, Move Right on the last
and Delete Space on a profile's only space are dimmed.

- **Favorites** belong to the profile and appear in every one of its spaces, as small tiles at the top:
  each tile shows only its site's icon, 16 pt as in Arc with a square icon's corners rounded by 4 pt, or, when it has none, its host's first letter, past a leading `www.`, `m.`, `app.`, `open.`, `web.` or `my.` (S for `app.slack.com`), on a color that stays the same for that host, with the title
  for VoiceOver, on the selection plate while its page is shown and quieter while it is closed.
  Three tiles fill a row exactly at every width the sidebar can have, growing wider with it, 47 pt tall (38 pt in compact
  mode) and 8 pt apart, as in Arc. When the tiles would crowd out the tab list, scroll them separately
  above the space heading. Arrow keys bring the focused tile into view. Site artwork is larger than the navigation
  symbols; a small corner badge marks a favorite that belongs to a split. As Arc badges mail and chat favorites, an
  open favorite whose page puts an unread count in its title, at its start as X and WhatsApp do ("(3) Home / X") or
  after Inbox as Gmail does ("Inbox (3) - …"), shows the count in white on a red badge over its icon's corner, 99+
  above 99, and VoiceOver reads it ("3 unread"); a closed favorite shows none. A tile's menu is its row's, with
  Remove from Favorites first in place of Keep or Unkeep. A favorite on another site or path than its home page
  looks the same, and VoiceOver says it is away; a click on the tile while it is shown, as on a pinned tab's icon in
  Arc, loads its home page there, with the page it left one Back away, while a click on it from another page only
  shows it where it was left. With no favorites the tiles take no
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
  icon service is asked. Rows and tiles draw icons at 16 pt. An icon that would be lost on a dark sidebar
  (GitHub's and ChatGPT's are near-black on a clear background) is drawn 12 pt on a white 16 pt plate
  instead, in its own colors, as Safari draws such icons, in its row, its tile and the playing strip above the space bar. That is an icon of which under 5 % of what it
  draws reaches a contrast of 3:1 with the sidebar's background, though it does on white. A light sidebar
  never gets a plate, and an icon with a light part never needs one. The History window, the Library's
  archived tabs, the recent tabs switcher and the page request bar draw the same plate by the same rule, each
  against its own background: the list's, the Library's (the sidebar's), the cards' row and the bar's fill, and
  for a sleeping page's large icon the space's accent it sits on. The bar draws the plate at its icon's 20 pt.
  A site without artwork of its own shows
  the artwork kept for the same host with or without `www.`, or for a parent host (a sign-in page on
  `accounts.example.com` shows `example.com`'s), from the moment its page starts loading, until its own
  arrives; a sibling such as `mail.example.com` lends nothing. While a page with kept artwork loads, its
  row and tile show that artwork instead of a spinner. Bad or missing artwork shows the site's initial.
  Once per launch for each site, and again for the sites an Arc import adds, Loon also fetches an icon for
  each kept tab, web app and favorite whose site has none saved (it checks that the file is there, without
  reading it):
  it reads the first 256 KB of the row's home page for the icons its head declares, then, for a site a starter
  favorite names an icon address on (Google Calendar's, on calendar.google.com), that address, else asks for
  `/favicon.ico`, at most four sites at a time, under the same rules as an icon on another host (no
  cookies, referrer, cache or stored passwords, at most 128 KB, and none in a profile whose extensions
  may block requests). Other unopened pages and unvisited sites trigger no requests. A row's icon follows its tab to another site. A look cut short because the page replaced
  itself (as a search results page does right after it loads) is tried again on the page that replaced
  it. When a site's own address opens another site, as `gmail.com` opens `mail.google.com`, that page's
  icon is kept for the first site too, which shows it while it has none of its own. A profile retains at most
  1,000 icons on disk, only for sites its stored open or kept rows name and the up to 500 visited sites it
  suggests, so the launcher shows a site's icon after its tab is closed. Once nothing names a site, as when its
  suggestion is cleared, its icons are deleted. Misses back off for ten minutes while
  remembered. Removing the profile removes its artwork.

- **Kept** is the profile's tree of kept tabs, web apps and folders, the same in every one of its spaces except for
  [folders kept to one](#using-loon): open, rename, move or remove one in any space and it changes in all that
  show it. A kept tab is one page, whichever space or window shows it. Unkeep puts a tab at the top of the open
  tabs of the space on screen. **Delete** in its menu
  moves a kept tab, a favorite or a folder's kept tabs to the archive, each at its home page, without asking. A notice
  says "Archived 3 tabs" and offers **Undo** for ten seconds, which puts the folders and tabs back in their places with
  their names, home pages and history; after that Reopen Closed Tab still does the same, and a tab restored from the
  Library is a temporary one. A web app cannot be archived, so Delete asks first when it would remove one. Deleting a space
  keeps the kept items; deleting a profile deletes them. Folders nest without limit.
  Folders have bold names and no disclosure triangle, as in Arc: the folder glyph sits where a tab's icon does, its front tipped
  open while the folder is open, and clicking a folder's row opens or closes it; the folders inside a closed folder
  keep their own state for when it opens again. As a folder opens or closes, its front tips open or shut with a
  small bounce over 0.4 s (at once with Reduce Motion). The list stays where it is scrolled; only showing another
  tab, or moving the shown one, scrolls to its row. Every row, favorite and New Tab darkens while pressed. Double-click a folder's, tab's or web app's row to rename it
  in place, as the space's name: Return keeps the new name, Escape the old one.
  A kept tab remembers its home page, the address it was kept with. Once it shows another site or path, its menu
  offers Go to Home Page, which shows the tab and loads its home page there, with the page it left one Back away,
  and Make This Page Its Home. Closing a kept tab or a favorite (⌘W or its close button) unloads its page and, as in Arc, sends it back
  to its home page: the row stays, quieter (dimmer title and icon), with the home page's title, and clicking it opens
  the home page, even when it was the last page in the window. The × on a row whose page is already closed deletes the
  row, as Delete does, with the same Undo. Unlike Arc, the page it was left on is one Back away:
  Loon restores its saved history first and then goes to the home page. One closed at its home page simply reopens
  there. A kept tab with no home page (from an older library) reopens where it was left. Reopen Closed Tab, unlike a
  click on the row, opens the page the tab was left on (see **Tabs** below). ⌘-click on the row's icon
  opens the page the tab shows as a new temporary tab at the top of the Tabs list, with its history and without a
  reload when the page is loaded (its page moves to the new tab), and sends the kept tab back to its home page, closed
  and with no history; it does nothing for a tab at its home page or in a split view. Web apps keep their page when
  closed.
- **Easels are not shown.** Earlier builds had easels, kept canvases of notes and pictures; this build has no
  way to make, open or see one. A library that holds easels opens as usual and keeps them: their rows stay in
  `loon.sqlite` and their pictures in `Profiles/<profile>/Easels/<easel>/` in the data folder, as they were
  saved. They have no row in the sidebar and are not found by the launcher, and a window that last showed one
  shows the next tab or web app below where its row would be (else the nearest above). Deleting a folder, or
  moving it to another profile, leaves the easels it holds where the folder was. Only deleting a profile removes its easels, with
  the rest of the profile's files. At launch Loon still removes pictures in those folders that the library does
  not name (only item pictures in Loon's own folders, never through a linked folder, the profiles folder
  included, and never those of a profile only a library set aside after it could not be opened names, or those
  present when it was set aside; see **When the library cannot be opened** below).
- **Tabs** are temporary, below a thin line (shown only while kept items show above it) and a New Tab
  row, which opens the [launcher](command-bar.md). New tabs open at the top. Closing one moves it to the archive.
  **Reopen Closed Tab** (⇧⌘T) brings back what was closed last in the profile since Loon was opened, with its history: a
  temporary tab, first in Tabs; a kept tab, web app or favorite, on the page it was left on; a deleted kept tab, favorite
  or folder, in its place; the last Peek; or the tabs
  that Clear or a close of several rows archived together, all at once and back in their places. Each further press
  brings back what was closed before that. It never opens a tab archived for being idle, nor anything closed before
  Loon was last opened: the Library's **Archived tabs** list those. With nothing closed it is dim. ⌘Z does the same right
  after a click
  anywhere in the sidebar but its text, the × that closed the tab included, and while the sidebar's list has the
  keyboard, when Edit > Undo reads Undo Close Tab. A drop, a rename, and keeping or unkeeping a tab cannot be undone:
  after one, ⌘Z there does nothing, and Edit > Undo is dim, until a tab closes in the window. One that changes nothing,
  such as a rename left as it was or a row dropped back in its place, leaves ⌘Z as it was and the row's title its page's. After a click or
  typing in a page, the address field, a rename or a Boost's CSS, ⌘Z undoes typing there. Temporary tabs left idle are archived
  after the space's interval (12 hours unless changed), counted from when each was last selected or on
  screen; Loon looks every ten minutes, so a page read all day goes 12 hours after you leave it, not at once.
  **Clear**, at the right end of the New Tab row while the pointer is over it, archives at once every
  temporary tab of the space that no window shows, as closing each would; **Tabs > Clear Tabs** (⇧⌘K, as
  in Arc), Clear Tabs in the Tabs line's right-click menu and the launcher's Clear Tabs do the same. Pages on screen stay: each window's shown page, every
  pane of the split it shows and web app windows. So do pages playing sound or using the camera or microphone,
  as in Arc, and pages that took typed, pasted or dropped text since they loaded, whose text an archived tab
  would come back without; the idle archiving leaves all of these open too, and a page that loads anew holds no
  text again. Clear shows only when there is a tab to archive, and VoiceOver reads it as
  "Clear tabs" with the count. A notice then says "Archived 3 tabs" and offers **Undo** for ten seconds,
  which puts them back in their places with their history (and a split they made up). After that Reopen Closed Tab still
  does the same, and the Library's **Archived tabs** list them. Kept items are never cleared.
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
  tab, under the Peek's own page, which becomes a tab first, so a sign-in that opens this way still finds the
  page that asked for it, with what was typed there. The Peek itself also becomes a tab when its page asks
  something (a dialog, the camera or microphone), so the question shows. A Peek whose page fails to load, stops
  working or never finishes says so under its bar, as a tab does, with the same Try Again or Reload.
  While a Peek shows it has the keyboard: Back, Forward, Reload, Stop, zoom, Copy Link,
  Copy Link as Markdown, Print, Share and Capture Page act on its page, never on the page dimmed under it, and
  File > Close Tab reads Close Peek; Find waits until the Peek closes, since the Peek has no find bar. A
  window has one Peek; another link replaces it. ⇧⌘T right after closing a Peek
  reopens it with its history; a tab closed after it comes back first. A
  Peek's page has no row and is never saved. **Settings > General** holds two switches, both on
  by default as in Arc: **Peek other sites from favorites and kept tabs** and **Shift-click opens Peek**, saved in the
  library's folder (`LinkSettings.json`). Maintainers refresh the list with
  `scripts/update-public-suffix-list.py`, which writes `PublicSuffixRules.swift`.
- **Right-clicking a link** in a page offers **Open Link in New Tab**, **Open Link in Split View** and
  **Open Link in Peek**, in that order at the top of the menu, above WebKit's Open Link and in place of its
  Open Link in New Window.
  Each opens the link in the page's space and profile: as a temporary tab just after the page, loading behind
  it while the page stays on screen, as a ⌘-click or middle click does (⇧⌘-click opens the tab in front);
  beside the page in a split, or added to the split shown; or in the window's Peek. A Peek's page, a web app
  window and a little window offer the new tab only. The link comes from a script in Loon's own
  script world, which the page can neither see nor change. Items an extension adds for links, pages,
  selected text or pictures follow below a line, and choosing one tells that extension; its items for tabs
  are at the end of the tab's row menu. In a private window only extensions allowed there add items.
  Right-clicking selected text (or a word, which the click selects) offers **Search with** the profile's
  search engine, such as Search with DuckDuckGo, which opens the search as a new tab just after the page, in front;
  WebKit's own Search with Google would hand the words to Safari. Text in a password field is never searched.
  A picture's **Open Image in New Tab** (a video's Open Video in New Tab) opens it as a tab just after the page,
  in front, and Loon drops the empty lines WebKit leaves at the ends of its menus.
- **Focus Sidebar** (View menu, ⌥⌘S or ⌃Space, also in the launcher) puts the keyboard on the shown
  page's row or favorite tile. A hidden sidebar peeks out until the keyboard leaves, without docking.
  The same command or Escape returns to the page. Escape in a rename cancels the edit first.
  ↑ and ↓ move a 1.5 pt ring in the space's accent from the favorites through folders, kept items,
  web apps, split rows, New Tab and temporary tabs. VoiceOver reads the target. No page opens or loads,
  even on a blank tab, and the recent tabs order does not change. Home and End go to the ends, without
  wrapping. Type the start of a title to jump to it. ← and → move between tiles. → expands a folder,
  then enters it; ← collapses it or goes to the parent. Return shows and focuses the page, toggles a
  folder or opens the New Tab launcher. Space shows a page without leaving the sidebar.
  ⌃Return opens the same menu at a row or tile as a right-click. While the ring is there, ⌘W closes,
  ⌘D keeps or unkeeps, ⇧⌘D adds or removes a favorite, ⌥⌘E renames, ⌥⌘G groups, ⇧⌘C copies the link
  and ⌃⌥⌘ with an arrow moves the ringed item. Folders can be renamed and moved too. When the ringed row
  goes, the ring moves to the next row, or to the one before at the end. Elsewhere these
  commands still act on the shown page. ⌘⌫ uses the row’s Delete command for one kept item or folder.
  In a text field it still deletes to the start of the line.
- **Several rows at once**, as in Arc. ⌘-click adds a row to the selection or takes it out, and ⇧-click
  selects the rows from the last one clicked to this one, across folders and from the kept items into the
  Tabs; folders themselves are never selected. ⇧↑ and ⇧↓ extend a range from the ring without changing
  the page. Select All chooses all eligible rows. The last click shows its page, and a click without a
  modifier goes back to one row: below the rows, to the shown page's, which stays highlighted. VoiceOver reads how many tabs are selected. While several are: ⌘W closes them all (temporary tabs are archived, kept ones
  close and keep their rows) with the notice "Archived N tabs" and Clear's Undo; ⌘D keeps them (or, when all
  are kept already, unkeeps them to the top of the Tabs); ⌥⌘G (**New Folder with Selection**) puts them in a
  new folder; **Open in Split View** makes two to four of them a split; Copy Link (⇧⌘C) copies their
  addresses one per line, without tracking parameters, and ⌥⇧⌘C their Markdown links. A selected row's menu offers these with the count,
  plus Move to Space and Move to Folder, which move them together in their order, and **Copy N Links**, which
  turns into its Markdown twin while ⌥ is held. Dragging one of them moves them all, in order. Each of these
  is one change to the library. ⌘-click on a kept tab's icon still opens its page as a new tab.
- **Sleeping pages.** A page out of view keeps its memory until it sleeps: its history is saved (a Chromium
  page's is not; it wakes at its address) and its
  page released, and its row stays, quieter. Sleeping is not closing: a kept tab that sleeps keeps its place. Selecting it loads it again at
  the same address with its back and forward history and scroll position; typed text, sent forms and the page's
  script state are not kept, here or after a relaunch, so a page that answered a sent form is loaded by its
  address and nothing is sent again. A page sleeps after 30 minutes out of view, and while macOS reports memory
  pressure the page seen longest ago sleeps at once and one more every 5 seconds. Favorites sleep only
  under pressure, after every other page. A page never sleeps while it is on screen (every pane of a
  split and every web app and little window too), was on screen in the last 2 minutes, plays sound or video, is
  in full screen, has its video in the small window (paused too), uses the camera or microphone, took typed, pasted or
  dropped text (in any of its
  frames) since it loaded, is loading, waits on a dialog, runs a download it started,
  or has no history Loon can save (one with a password in an address). Keys that only scroll, copy or run a
  site's own shortcut give a page no text, so they do not keep it. A page that does not say within
  a second whether it plays sound counts as silent: WebKit suspends pages out of view, but never one
  playing sound. A muted page that still plays counts as playing.
- **Sound, camera and microphone.** A row shows a speaker only while its page plays sound, crossed out while the
  page is muted; clicking it mutes or unmutes the page, as does Mute Tab in the row's menu, which needs no
  speaker. A mute lasts while the tab stays on the same site (its subdomains included), ends on a page of
  another site and is kept in memory only. On WebKit both come from undocumented names: `_isPlayingAudio` says
  whether a page sounds, muted or not, and `_setPageMuted:` silences all of it, Web Audio included. Public WebKit
  offers no mute, and its playback state also counts silent clips and idle Web Audio. A WebKit without those names
  gets that state, asked every 2 seconds, beside what a script in each frame, in a world of its own that the page
  cannot see, reports of the page's `<audio>` and `<video>` elements; the script mutes those, and the speaker's
  tooltip says muting can’t silence the page's Web Audio. A Chromium page is muted by Chromium itself; a script in
  each of its frames reports its elements, and its Web Audio counts while DevTools events say it runs, once
  Chromium has heard it. Two silences still show a speaker: a clip whose audio track holds only silence, and on
  Chromium Web Audio that has sounded and runs on in silence. A row also shows a green camera or an orange
  microphone while its page uses them (slashed while the page has paused them), from WebKit's camera and
  microphone capture state. Closing a tab pauses its media first, before the library is saved, and silences the
  page as it is released: WebKit keeps a page it is done with a moment longer, and Chromium closes one in its own time.
  Chromium drops a download whose page goes before the server answers, so a closed page waits for the answer, hidden,
  for up to 60 seconds; one using the camera or microphone lets go of them at once and asks for the file again.
  While a page of the window's profile that no window shows makes sound, a strip
  above the space bar gives its icon and name, Pause (Play again for media Loon paused) and Show, which
  brings the page up in this window; with several it shows the one that started most recently and a count
  of the others.
- **The small video window.** In a WebKit profile, a video playing with sound
  goes on in a small window of Loon's own as its page leaves view, and stays up across tabs,
  spaces and macOS desktops. A page leaves view when no browser window, split, web app window or little window
  shows it, or when its window's desktop is swiped away. Minimizing or covering a window opens nothing. A video that starts within
  5 seconds of its page leaving, such as one still loading, goes out then. With several
  such videos the largest goes, and one is out at a time: a second video does not replace the first, and goes out itself
  if it leaves as the first comes back. A muted tab, a page using the camera or microphone and a video whose
  page forbids it (`disablePictureInPicture`) stay in their page. A full screen video follows by the same rules, once full
  screen has ended: Loon ends it when you choose another tab or swipe to a desktop with neither the video nor its Loon
  window. It goes back to its page, not to full screen. Choosing the tab, or swiping
  back to its desktop, puts the video back, still playing.
  Drag the window anywhere and resize it from its edges, in the video's shape; the size and place are kept for the
  next video, also after Loon quits. A drag or resize that leaves part of it past the screen's edge slides it back whole
  onto that screen. The window always shows the whole picture, and takes the new shape when its page goes
  on to a video of another one. When the page stops the video and plays another, as an ad player does with an advert in
  a video of its own, the window shows the one that plays, and the first again when it comes back; a video paused with
  the window's own Pause stays. The line along its bottom shows how far the video is (a live stream has none). With
  the pointer over it, it shows Close, which pauses the video, Back to Tab, which shows the
  tab and its space, Pause or Play, and either side of it 10 seconds back and forward. The skip buttons do nothing
  while the video's player marks an advert (such as YouTube's `ad-showing`) or while the page holds its first video paused
  for the one shown, so no advert is cut short, and a window too narrow for them shows Play alone. Closing the tab ends the window and the sound at once,
  and undo brings the tab back paused, even on a site that plays by itself: Loon pauses each video and sound there once,
  until you click or type in the page or go on to another. While the
  video is out, paused or not, its tab never sleeps and is never archived or cleared. Settings > General > **Keep
  playing videos in view** (on at first) turns it off. Private windows share the one window and the choice.
  The window holds the page itself (`SmallVideoPanel`), drawn smaller and cut to its video, so the page never learns that it
  left and no frame is lost. macOS's own Picture in Picture window is not used, as a video handed to it is on no screen until it has
  opened, and only undocumented WebKit names allow it at all: on macOS public WebKit refuses a page's own
  `requestPictureInPicture()` with `NotSupportedError`, `webkitSupportsPresentationMode('picture-in-picture')` is false, and
  `WKWebViewConfiguration.allowsPictureInPictureMediaPlayback` is iOS only (checked on macOS 26 with the macOS 27 SDK; the
  API surface is the same on 15.4). The page's script draws the video, and each frame
  around it, above everything else of its page at the place it had (a popover, so nothing moves in the document). Subtitles
  and buttons that the page draws over its video are therefore not in the window.

Empty groups say nothing: an empty space of a profile with nothing kept shows only the New Tab row (VoiceOver still names the kept and
tab sections), and New Folder, New Tab and New Web App… are in the menu of the space below the rows, the
File menu and the launcher; New Folder and New Tab are also under **+**. Every empty part of the sidebar's list, below the rows or on a
section's place, ends its menu with a line and Edit Space… for the space shown. New Folder puts the folder just
after the selected kept item, inside its folder (opening it if it is closed), or at the end of the kept items when no kept item is selected. A row's title is one line and runs to the row's end unless its close button
or badge is showing. A row shows a page's short name rather than its whole title: a search results page
shows what was searched for, a site's front page shows the site's name, and other pages leave out the
site's name, a leading unread count like (3) and the separators, then cut at the last colon or dash that
fits rather than ending in an ellipsis. The row shows only that name, never the site, which its icon
shows; VoiceOver hears the site after a name that left the site's name out. Rows come one every 41 pt (32 pt in
compact mode), each on a 36 pt plate (the whole row in compact mode) 8 pt from the sidebar's edges, with the 16 pt icon 18 pt from the
sidebar's edge and a 14 pt title 44.5 pt from it, measured against Arc's rows. A name you set
with Rename always shows as you typed it. The original title and address stay in the row's VoiceOver help and
in launcher search; nothing saved changes. Rows draw at once with the title, and short names fill in
from a low-priority background queue, worked out on this Mac from the title, the address and the name the
page gives its site, kept in memory for the session only. The launcher and the split picker show the same
short names. The selected row shows its close button. Each level of folders indents 14 pt; below a 245 pt sidebar
each indents less, down to 6 pt at the narrowest, so titles deep in a tree (an Arc import often nests five
levels) keep room. The sidebar is shown at least 180 pt wide and at most 320 pt, and never wider than two
fifths of its window (a 738 pt window shows at most 295 pt); the divider stops at both ends. A library from
an earlier build that saved a narrower width (down to 160) or a wider one (up to 640) shows at the nearest
of those limits and keeps its saved width until you move the divider. The sidebar fills its side of the window
from edge to edge, on macOS 26 too: macOS picks a window's design by the SDK its program records, and Loon's
records its deployment target, 15.4, so the sidebar is not macOS 26's floating Liquid Glass panel.

**An empty window.** A window with no tab to show, a new window with none or one whose last tab was closed,
archived or moved away (a closed kept tab leaves its row, but nothing open), opens the
[launcher](command-bar.md) for a new tab with the keyboard in it, exactly as ⌘T would. Escape dismisses it
and leaves the empty page; it comes back only after the window has shown a tab and is empty again. A launch
that restores a tab shows no launcher.

The bar shows a button for each space, including a single space, beside the File Library button. A space without
an icon shows the first letter of its name. Click a button to
switch, or drop an open tab on it to move the tab. A kept item or favorite is refused by the buttons of its own
profile ("Already in every space.") and can go to another profile's; a [folder in one space](#using-loon) and what is in
it can go to the profile's other spaces too. Tab from the sidebar's list reaches the current space's
button, and the arrow keys then switch to the space on either side. Every space stays in view and the
strip never scrolls: its buttons narrow from 34 to 16 pt, then every space but the current one becomes a
dot, all in one row (fourteen fit a 180 pt sidebar), and only past that do the dots wrap to a second row. A dot keeps its space's name
as tooltip and VoiceOver label, its menu and drops. The pointer over **+**, the File Library button or a
space shows a 34 by 32 pt rounded fill, darker while pressed. Right-click a space for its commands.
The Spaces menu, swipes and shortcuts still work. Use **File > Profiles**
to switch, create, rename, reorder or remove a local profile; Move Profile Up, Move Profile Down and Delete Profile…
are dimmed where they cannot act, such as with a single profile. These operations do not sign in to sites.
While Settings or a web app's window is in front, **File > Profiles** and **Tabs > Split With Open Tab** act on
the browser window nearest the front.

**The page island.** With the sidebar shown, the page sits 10 pt from the window's top, right and bottom
and 8 pt from the sidebar, with rounded corners, in both windowed and browser full-screen modes. No line parts the sidebar from that gap, and all of the gap and the sidebar's outermost 8 pt, top to bottom, drag the sidebar's width: 16 pt in all, up to the rows' plates. The list's scroll bar lies there too and keeps its presses while it shows. In Tinted Glass the inset takes the space's color; in Neutral Glass it is a quiet gray that
stays distinct from a white page: in Light the sidebar's near-white made a step darker, at least 5 apart in CIELAB lightness from
white, and in Dark the window background made a step lighter. Split commands live in the Tabs menu, tab context menus and the sidebar's **+** (New Split), not the New Tab
row. The sidebar's top shows the sidebar button, Back, Forward and Reload, 32 pt buttons that show the rows' rounded fill
under the pointer, darker while pressed: the sidebar button at the sidebar's left edge, the others at its right. The
native window controls, centered 24 pt below the window's top as in Arc, sit in a row of their own above them and always
show with the sidebar, docked or floating, sliding in and out with it. Full screen shows the window
controls in its own title bar, so the buttons take their row, above the address field. That title bar, which macOS slides
down when the pointer reaches the screen's top, is the sidebar's color from edge to edge, and the sidebar's rows, or
the Library's search and list, move down with it, so it covers none of them. Tuck the sidebar
with the sidebar button, ⌘S or View > Hide Sidebar: the sidebar and the page slide together for 0.1 s from the moment of the click (at once with Reduce Motion), the page is laid out once, and nothing replaces it. No button waits over the page. While the sidebar is tucked a page shown alone reaches every edge of the window,
whose own corners round it, and a split keeps 10 pt margins; there is no strip, title bar or page bar, and the native window controls wait on the sidebar's peek. Rest the
pointer for 0.05 s on the window's leftmost 16 pt, or drag a tab there, and the whole sidebar (toolbar,
address field, favorites, list and bottom strip) slides in over the page in 0.1 s, floating 5 pt from the
window's top, left and bottom at the sidebar's width with 12 pt corners and a 1 pt white hairline, with the window controls in its corner; Reduce Motion
fades it instead. The page is never resized or reloaded, and clicking a row switches the page with the peek
still out. The peek stays while the pointer is over it or while one of its menus, a rename, the address
field, a drag, the launcher, the Library, a popover or a sheet is open, and slides away 0.4 s after the
pointer leaves. A pointer that crosses the strip at 120 pt a second or faster brings nothing out, and clicks there are the page's. ⌘L, and a blank tab from the launcher (⌘T, Return), bring the peek out with the address field ready
instead of docking the sidebar: the peek stays while the address is edited and slides away once the page opens.
A peek that a menu item brings out (Edit Space…, a space's Rename) also slides away once nothing holds it, with no need for the pointer to cross it.
Drag the peek's right edge, 8 pt to either side of it, to change the sidebar's width: the docked sidebar has the same width and limits.
While the Library is open there, the edge does not drag: the Library's width is its own.
The sidebar button (Pin Sidebar there), ⌘S or View > Show Sidebar docks the sidebar again: the peek stays in place while the page slides from under it; full screen peeks the
same way. macOS's own reveal of a hidden sidebar at the window's edge is off (`canCollapse` is false while it is hidden), and
only a divider or a peek's edge the person drags changes the saved width. Page history shortcuts still work while it is tucked. The native window title remains available
to macOS and the Window menu.

**A page in full screen,** such as a video. In a Chromium profile the page fills Loon's own window, over the sidebar and
a split's other pages (`FullScreenCover`), and a window that is not in macOS full screen goes there until the page leaves.
A Loon that already is stays on its desktop. A little window and a web app's window do the same. Escape puts everything back; so do ⌃⌘F and the green
button, which also take Loon out of full screen. WebKit shows the page in a window of its own. On both, the left edge brings the sidebar out over the page, docked or tucked
in Loon's window, and a redraw leaves the page where it is. Choosing another page, also the other side of a split or in the moment of the press for full screen, the launcher, the File Library, a Peek, ⌘F, ⌘L or ⌘S leaves full screen first.
So does closing its tab, whose page goes only once WebKit has taken away the still picture it keeps in the page's place.
Loon takes WebKit's window out of full screen itself, as its green button does, so a page too busy to answer cannot hold it. Escape in the sidebar over the page leaves too.
⌃⇥, ⌃⇧⇥, ⌃` and ⌥⌘ with ↓ or ↑ leave and change the tab at once; the recent tabs' cards do not show over the page.

**A load that stops moving.** A page that has started to show but makes no loading progress for 20 seconds, such
as one whose script waits on a network connection that never connects, has its load stopped, on WebKit and
Chromium alike: the progress line goes and the page keeps whatever it had drawn. A page that had drawn nothing (a
script in its head was the one waiting) says "This page didn’t finish loading" over its address, with Reload, which
asks for the page anew, as the toolbar's Reload does.

**A site that never answers.** A site that takes the connection and sends nothing back left a tab loading for good,
with nothing said, on both engines: a clicked link or a sent form on WebKit, almost any load on Chromium. Now, once a
page's load has waited 10 seconds with no answer (no response and nothing shown yet), a slim bar at the top of that
page's own area says "example.com hasn't answered yet." with Stop, in each pane of a split view, a Peek, the little
window and web app windows. The page before stays and still works. A redirect is an answer and starts the count again,
from the site it leads to, and time the Mac sleeps does not count. The bar goes as soon as the site answers, or the load
fails, is stopped or another load starts. At 60 seconds Loon ends the load and says "example.com didn't answer", "Loon
waited 60 seconds. The site may be down or busy.", with Try Again; an engine that gives up waiting on its own says the
same, with the seconds it waited. A sent form is never ended by Loon, since a payment or a message may still be going
through: its bar stays until the site answers or you press Stop.

**Drag and drop.** Drag tabs, apps and folders within and between the groups, into folders at
any depth, favorites' tiles into the list or between each other, tabs and apps onto the tiles, open tabs onto a space's button (holding there opens that space so the item can be placed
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
space, paste an address, or type a search. The open tabs are listed most recently shown first, and with
nothing typed the first, the tab you were on just before, is chosen, so Return alone puts it in the split;
clearing the field chooses it again. Nothing is saved until you choose: with no open tab that can join,
Return on an empty field does nothing, and the empty pane is never saved, so it is gone after a relaunch. Escape, or the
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
  split (a folder, a page of another profile or space, a web app that opens in its own window, a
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
  outlined 2 pt in the space's accent with a soft 6 pt glow. Panes sit 10 pt apart and 10 pt from the
  window's edges. Each rounded pane has a 32 pt header in the page's own top color (its theme color, else the
  color under the page) with black or white text, whichever reads on it: Back, Forward and Reload on the left,
  a link glyph and the site (host and port only) centered in 13 pt semibold, and × on the right. A click on the
  site, which shows a faint plate under the pointer, gives that pane the keyboard and opens the launcher for it with the
  page's whole address in the field, selected, so typing replaces it (see **New tabs**). **Remove Pane from Split** (×) keeps the loaded tab and its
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
- **New tabs.** ⌘T (or ⇧⌘A, or the New Tab row) opens the launcher centered on the window, as it is without
  a split, for the pane with the keyboard. What it opens goes in that pane: a typed
  address or search and a blank tab (Return with nothing typed) become a new tab there, and a page of the
  space found in the list moves there as the same live page. The page that was in the pane leaves the split
  and stays in the sidebar as an ordinary tab, still open (a blank tab nobody typed in is removed); the
  other panes and every share stay as they are. A found page that is already in the split, or lives in
  another space, is shown where it is. Escape changes nothing.
- **The split's row.** When every page of the split is in the space's Tabs, the sidebar shows the split as one rounded row in the
  place of the first of them, split into two to four equal halves in the split's order, each with its
  page's 16 pt icon and short title (a half without room for the first two letters of its title shows its icon alone, centered, never an ellipsis by itself). Where three or four equal halves would each be too narrow to read (under 96 pt, as at the default 260 pt sidebar), the focused pane's half takes the room and the others show their icons alone, so one title reads instead of every title cut to a few letters. The focused pane's
  half is outlined in the space's accent. A click on a half shows the split and gives that pane the
  keyboard; choosing the row with the keyboard brings back the page that had it. The pointer over a half
  shows that page's close button. The row's menu is the menu of the half under the pointer, with
  **Separate Split** in place of Close Split View: it gives each page its own row again. Dragging the row
  up or down moves every page of the split together; dragging a half sideways pulls that page out, and
  wherever it is dropped (or let go off the row) it leaves the split, except over the page area, where it
  moves to the drop place or, refused, stays as it was. VoiceOver reads each half as its
  page with its place in the split. Nothing new is saved: the row follows from the split and the lists.
- **Leaving and coming back.** Selecting another tab shows it alone; the split's row stays, with no half
  outlined. When a page of the split is kept or a favorite, which every space shows, each page keeps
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
permission requests, file choosing, downloads (quarantined), crash view, pictures and site icons, Peek,
⌥-click (split) and ⌥⌘-click (little window) on links, dropping a page or link onto the page area to split, and
the sidebar's sound and camera controls. Muting a Chromium page silences all of its sound, Web Audio included;
the strip's Pause pauses its audio and video elements but not its Web Audio, and its camera and microphone show
as in use or not, never paused. They sleep as WebKit pages do, but a slept Chromium page wakes at its address
without its back and forward history or scroll position.
Chromium asks Spotlight to record where a finished download came from, puts no limit on that call and reports
the download finished only once it returns. Loon sends the call through the same 2 second limit as its own
(`LCSpotlight`), so on a Mac whose Spotlight has stopped answering a download still finishes and is quarantined;
it lacks only the Where from line of Finder's Get Info.
Chromium starts the first time such a profile shows a page; a session with only WebKit profiles starts no
Chromium process. Each Chromium profile keeps its cookies and site data in its own folder,
`Chromium/<profile>` in the data folder, removed when the profile is deleted.
A Chromium profile connects only where its pages lead: Loon turns off the Chromium services that reach Google
with no page asking (`LCEngine.mm`). It downloads no component updates, among them Chrome's list of revoked
certificates, fetches no Safe Browsing lists, network time, translation model or search features, and opens no
connection to Google ahead of a search. It sends no page's forms to Google's autofill server and no download to
Safe Browsing for checking, and looks up addresses with the DNS servers macOS uses rather than moving them to
DNS over HTTPS. `LOON_CHROMIUM_NET_LOG` records what it connects to
(see [Hidden background check](#hidden-background-check)). Not yet in Chromium
profiles: a tab's back and forward history after it sleeps or Loon restarts, clearing cookies, site data or cached
files with Clear Browsing Data, the ad and tracker blocker,
the fraudulent website warning (the ready-made CEF build has no Google key for Safe Browsing),
the right-click menu's tab, split and Peek places for a link, the list of pages a long press or right-click on
Back or Forward shows (a ⌘-click on them still opens the nearest page in a new tab), and H.264, AAC or DRM video
(the ready-made CEF build leaves those codecs out). A private window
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

**Private windows** (File > New Private Window, ⇧⌘N) are for browsing that Loon keeps nothing of but the files
you download. Each
private window has its own WebKit website data store that lives only in memory, so it shares no cookies,
sign-ins, caches or site data with any profile or with another private window, and all of it is gone
when the window closes. Its sidebar is one dark fill with a "Private" heading and the window's own tabs:
no spaces, favorites or kept items, and Keep, Favorites, folders, Move to Space, web apps,
Arc import and bookmarks import are not offered. ⌘T, ⌘W, ⇧⌘T, find, zoom, split view, Peek and the File Library work as in any
window; History is not offered, and ⌥⌘-clicking a link opens it as a tab of the private window, not in a little window. Nothing
of it is written to the library or the data folder: no rows, archive, site suggestions, remembered zoom,
history, saved icons or recent files. A download still saves to the download folder and shows in the
private window's File Library. It gets the from-the-web mark every download gets, so macOS checks it before it
opens, but the mark and macOS's own record of it hold neither the file's address nor the page's. Closing the window or quitting discards it, and since nothing was saved a crash leaves
nothing to restore. ⇧⌘N in a private window opens another one, each with its own data.
Ads and trackers are blocked there as in every window. View > Block Ads and Trackers in a private window turns
the library's one switch. The site panel's Allow Ads works there for that window only: the site's ads load in its
pages until the window closes, and neither the library nor another window learns of it. Camera and microphone
answers kept there last as long, and the site panel's Clear removes data from the window's own store.
Extensions of the profile whose window ⇧⌘N was pressed in run there only when they are opted into
private windows in Settings > Extensions; others do not run in it, cannot see it or its tabs, and their
buttons are not shown. An opted-in extension can read a private window's tabs, but its requests to
open, show, close, pin, mute or duplicate a tab there, or to focus or close the window, are refused.
Links that other apps open go to a little window or an ordinary window, never to a private one. A private
window's Settings… is its library's, so link choices changed from it are the library's, as in any window.

**Page zoom** (⌘= or ⌘+ to zoom in, ⌘- out, ⌘0 for actual size, also in the View menu) goes from
30% to 500% and is remembered per profile for each site: an HTTP(S) origin, meaning the scheme, host
and port, never the page's path, query or any user name or password. Other open pages of the site
in that profile, in browser and web app windows alike, follow at once; new pages of the site, pages
reached by a link, redirect or back and forward, and pages restored after a relaunch open at the
site's zoom, and every other site at actual size. Zooming never reloads a page. Actual size forgets
the site, so only sites shown at another zoom are recorded; deleting a profile forgets its zooms.
A trackpad pinch magnifies a WebKit page apart from its zoom and is never remembered; ⌘0 undoes it too,
as in Arc.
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

**A page that cannot get as narrow as its room shrinks to stay whole**, beside a wide sidebar, in a split view,
a Peek, a small window or a web app window, on WebKit and Chromium. Its zoom becomes the view's width divided by
the width the page needs, such as 93% for a page that needs 1,188 points in 1,102, and follows the divider as it
is dragged. It never goes above 100% or under 75%: a page that needs more than that stays at 100% and scrolls
sideways. So does a page that fits, adapts, scrolls a strip in place, keeps a drawer off screen, only lets a
picture or color bleed past its edge, or is still too wide once shrunk, which is left alone until its width
changes. `PageFitter` measures each document once it is laid out, when its room changes, and when it grows or
what made it wide goes. A zoom the person chose wins, and ⌘0 goes back to fitting; ⌘= and ⌘- step from the
person's own zoom, which is 100% on a fitted page. The fit is never remembered for the site; the site panel's
Zoom row shows the size on screen. Each entry of a page's back and forward history keeps the fit its page was
last shown at, also in its saved history: WebKit records a scroll position in the zoom the page shows and scrolls a
page from its history in whatever zoom it shows then, during its load or as it ends, so a page that comes back after
sleeping or a relaunch, or that Back or Forward loads again, keeps the fit it was left at until its load has
finished, and opens where it was read. A page Back or Forward brings back from memory can be scrolled before
Loon hears of it, in the zoom shown then; Loon moves it on by the zoom's change as it gives it its fit. Only once
its load has finished does a page take the fit of the room it is in now. Chromium keeps one
zoom for all of a profile's pages on a host, so two such pages on screen together, in a split view or under a Peek,
share the smaller fit; a page takes its own back once it shows alone.

**Ad and tracker blocking** is on from the start, in every WebKit profile, for browser tabs, web apps and popups;
Chromium profiles do not block yet, so their pages' site panel has no **Allow Ads**.
Loon blocks the requests that EasyList and EasyPrivacy name, so pages load fewer scripts, images and frames and
use less memory. **View > Block Ads and Trackers** (also Settings > Privacy) turns it off or on again for every
profile; the choice is kept
in the library and pages follow it from their next load. **Allow Ads** in the site panel, set to
On, lets the shown page's site load everything in that profile and
reloads the page; Off blocks the site once more. It is remembered for the site, meaning the scheme, host and port as for page zoom, in that
profile only, and deleting the profile forgets it. Extensions keep working beside the blocker, and their own
blocking rules still apply.

The lists are converted to one WebKit content rule list when Loon is built (`scripts/build-macos.sh`, see
[Filter lists](#filter-lists)); only their network filters are used, so the blank space an ad leaves is not
hidden. Loon compiles the list once per list version, off the main thread, on its first launch with that
version, and keeps it in `ContentRuleLists` in the library folder under the list's digest; later launches find it
compiled and do not read the list. Pages opened
before the first compile ends are not blocked, and while it runs the View menu item reads **Block Ads and
Trackers (Preparing List…)**. Loon never fetches a list while it runs: the list changes only when Loon is built
from newer lists. It shows no count of blocked requests, because WebKit does not report them.

**Customization** (from Edit Space… in the Spaces menu, a space button's menu, the space heading's menu or the menu of an
empty part of the sidebar, the heading's sliders button, the launcher's Edit Space, which "customize" also finds, or ⌃⌘,): name, icon (a symbol or any emoji, typed or picked from Emoji & Symbols with 🌐E, which
takes effect at once and replaces the one before), accent color and when open tabs are archived are the space's own.
The panel is one column in two parts, **This space** and **Sidebar for every space**. Its name and emoji fields are rounded
fills like the sidebar's address field, and Tab moves between them. The colors are eight dots, each with its own VoiceOver
name (Blue, Teal, Orange, Pink, Purple, Green, Sky Blue and Gold accent color), and a ninth, Custom accent color, a circle
with a plus that opens the system color panel and, while the space's color is none of the eight, shows that color ringed.
The sidebar part holds the sidebar look (Neutral or Tinted Glass, and under Tinted the strength), the
sidebar's width from 180 to 320 pt (a new library starts at 250 pt, as Arc's sidebar does; dragging the divider
also saves it, and changing another setting never rewrites it) and compact mode (denser rows) are the same in every
space. Rename a profile separately
in **File > Profiles > Rename Profile…**. Every change is saved at once and applies to every window it shows in.
The panel opens above the current space's button in the bar at the bottom, so it stays over the window; while recent files
show where the space buttons were, it opens above the bar itself. From the heading's sliders button or the heading's menu it opens to the right
of the button, over the page, so it covers no part of the sidebar. macOS moves it to the other side only when the screen has no room.
The **sidebar look** is Neutral or Tinted Glass and a strength, one setting for every space and window, and each space's
own color. Edit Space sets it over the sidebar, and **Settings > Appearance** and the welcome window draw its editor;
there is no separate look panel. **Neutral Glass** (the default) draws no tint
anywhere; **Tinted Glass** draws each space's accent color, over its sidebar and around its page, at one strength from 5
to 40 % (18 % to begin with), so switching spaces fades from one color to the next. The editor's eight hues set the accent
of the space named above them, the space shown. Edit Space
sets the same value from the same eight colors, in a shade that reads on a white page too, where the loading line draws
it. Both mark the color nearest the space's own, or none when it is far from all eight. The editor's glass and strength apply to every space, new and imported spaces included, and every window
recolors at once. An imported Arc space keeps its Arc color, which may be none of the eight; every accent's hue is drawn at
one brightness, no more saturated than the accent, so a gray accent draws gray, and the
brightest colors, such as yellows and pale ones, are drawn a little darker so text stays readable. A web app's window draws
the color of the space last shown in its profile; a little window draws its own space's.
Switching to Neutral Glass keeps the strength for when Tinted Glass is chosen again. The one hue earlier builds drew in every space stays saved and is no longer drawn.
A library from a build before the glass setting, with no glass saved, opens in Neutral
Glass, and the 0.12 strength those builds gave every space is cleared once. A library from a build
with the glass setting but before the shared strength keeps the glass it saved, Tinted included, and clears nothing.
Until a strength is saved, either kind under Tinted Glass draws each space at its own stored strength, capped at 40 %,
which may be below 5 %; a space with no strength of its own, including one whose 0.12 was
cleared, draws at 18 %. The editor shows the strength as drawn. Choosing Tinted Glass in the editor saves the strength it shows, and from then
on every space draws at that. A new library saves Neutral Glass and 18 % when it is created. Apart from that
one-time clearing of 0.12, the spaces' own stored tints are never rewritten. Both are drawn over macOS's native sidebar material, the glass in these names; only the hidden sidebar's peek is Liquid Glass, on macOS 26 and later. Reduced transparency or increased contrast uses a solid readable surface.
In Light the sidebar is drawn near-white over the glass, as Arc's is: the tint over (246, 246, 247) in sRGB, covering 90 %
of the glass, since the light glass alone reads as grey. The launcher's card uses the same near-white. Dark keeps the glass
with only the tint over it.
The New Tab row, buttons and the address field's placeholder and search glyph get only as much stronger
as a tint needs to stay readable (WCAG 4.5:1 contrast); disabled controls stay dim. Where even full-strength words
could not reach that over the address field's fill, the fill is drawn only as strong as lets them.
The address field's suggestions and the command bar hold their details, the bar's sites, Return cues
and command shortcuts, and the placeholder to the same 4.5:1 on their own backgrounds, in Light and Dark; a command bar notice (why it
did not open something) is an orange warning sign with its words in the label color.
The selected row, a selected favorite and a selected split row sit on a
neutral raised plate (the chosen row of the launcher and of the address field's suggestions is instead filled with the space's color or the launcher highlight, as in Arc, deepened only as far as
its white words need to read at 4.5:1), the same in every space: white at 85 % with a soft shadow and a hairline ring in
Light, white at 13 % with a hairline ring in Dark. It carries no accent at rest; the selected title turns
medium weight and reads at 4.5:1 on the plate wherever it does on the sidebar itself. Over a strong tint
in Dark the wash thins as far as the title needs, and its edge strengthens in step, up to a 1 pt neutral
grey that reads at 3:1 against the sidebar where no wash is left. In a selected split row the half
whose page has the keyboard keeps its accent outline. With Increase Contrast the plate gains a 1 pt edge
in the window's separator color, the same on rows and favorite tiles. The current space's button is still filled with the accent, deepened toward the
text color where a tint would swallow it, until it stands apart from the sidebar at least as clearly as
macOS's own unfocused selection does. The row or tile with the keyboard gets a 1.5 pt accent ring,
independent of the shown page's plate. A focused space button gets the same ring. Editing the address
field puts a ring around it; all read at 3:1 against what is behind them.
When the Mac or the window switches between Light and Dark they follow at once, in place: the
sidebar is not reloaded, so the selection and half-typed text stay.

**Web apps** are sites kept in Loon, not apps installed on the Mac. Add one with File > New Web
App… (filled from the current page) or Add Page as Web App. A web app opens in its own window with
minimal controls, in its profile; links to other sites open as normal tabs. Closing its window
keeps the app; Open as Tab moves its page into the browser window without reloading, and Open in
App Window moves it back.

**Little windows**, as Arc's Little Arc. A link another app hands over (Mail, Messages, a document)
opens in a little window, 900 by 640 points, centered on the screen in use, with no sidebar. Its bar
has, on one line with the window controls, Back, Forward, Reload, the site (a click, or ⌘L, edits
the address as in the sidebar), Copy Link and **Open in** followed by the space's name, a flat plate as
tall as the address field and filled like it, with its shortcut and an arrow that lists the profile's spaces. A
narrow window shortens the address field first, then drops the plate's shortcut, then shortens a long space name, so
every control stays in view down to the smallest size, 480 by 320. The page is
a temporary tab at the top of the Tabs of the most recently used space, so it is listed in that
space's sidebar and nothing opened from another app is lost. Clicking its row in a browser window,
Open in <space>, or ⌘O shows the same live page there, without a reload, and closes the little
window; the plate's arrow, ⌥⌘O, or Option-clicking Open in, first asks which of the profile's spaces, and the tab moves
to the top of that space's Tabs.
Closing the little window closes its tab, which goes to the archive like any temporary tab, and
Reopen Closed Tab (⇧⌘T) brings it back, in a little window when one is in front; what is not a single tab opens in a
browser window. The same link
again while its little window is open brings that window forward instead of opening another.
⌥⌘N, from any Loon window, opens an empty little window with its address field ready, and
⌥⌘-click on a link opens the link in one. Popups and ⌘-clicked links from a little window open as
tabs in a browser window on its space. Extensions run in its page and see it as a tab in a window
of its own. Little windows do not remember where they were put; each opens centered. To have links
from other apps open as new tabs in the front browser window's space instead, turn off **Settings > General >
Open links from other apps in a little window**, which is on by default and kept in
the library.

**Extensions** (Settings > Extensions, or **Extensions** in the launcher) lists the profile's extensions, each on a
tile with its icon, name and switch; once the library has a second profile, a menu beside the page's title chooses
whose. **Add…** takes an unpacked folder or a `.zip` you choose and shows its review: every permission and site it asks
for with a switch, all off, and what will not work in Loon. **Allow and Turn On** allows only what you switched on and
starts the extension if the engine will run it with that; **Keep Off** and leaving allow nothing. Until then its tile
reads "Nothing allowed yet" and offers **Review** in place of a switch. A second line on any other tile says what is
wrong, such as why it did not start. A click on a tile opens the extension's own page, with its version and switch; the
back arrow, Escape or ⌘[ returns to the list. There each permission and site reads **Allowed**, **Denied** or **Not
decided**, as the extension host has it, and its menu changes it. **Allow in private windows** opts the extension into
them (it runs in a private window only once opted in; the change takes effect at once). The page also names its content
rules, what won't work in Loon and the problems the engine reported, and ends with **Uninstall…**. **Options**, beside
it for a running extension that has an options page, opens that page in a window of its own titled with the extension's
name, as does the extension's own `runtime.openOptionsPage()` in a WebKit profile; a website the page opens or links to
opens as a tab, and turning the extension off closes the window. WebKit loads an extension's pages only in a web view
made with that extension's own configuration, which a tab's is not, so the page gets a window rather than a tab. Nothing
on the page claims an extension's background script runs, and declared content rules are shown as allowed but
unconfirmed, because WebKit does not report when they take effect. Toolbar actions appear as tiles in the site panel
(see the address field above), four to a row with their badges, and act on the page with the keyboard. A click opens the
extension's popup. Pages and windows an extension opens
(`tabs.create`, `windows.create`) are ordinary Loon tabs and windows. There is no extension store,
no CRX install, no native messaging. A Chromium profile takes Chrome Manifest V3 extensions in the same
window, review and toolbar, run by Chromium itself; it does not offer private windows (they run on
WebKit) and refuses Manifest V2 ([extensions.md](extensions.md#chromium-profiles)).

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

**Archived Tabs** (⇧⌘L) lists the profile's archived tabs in the Library, with search, and restores them; see [Library](library.md).

**Restart.** The library is a LoonCore SQLite file. Every change is written when it happens, so the
tree, order, settings and selection survive a crash or a forced quit. Each page's back/forward
state is saved shortly after it loads and when it closes. On launch, Loon shows the saved space and
selected tab, with the other page of its split view beside it if it is in one, and loads only those
pages; other tabs load when you open them. With no tab to show, the window opens the launcher. A split's pages, order, divider and focused side are
written when they change, so they come back after a crash too.

**When the library cannot be opened**, Loon shows a window that says what happened and offers only
the buttons that can help. It never repairs, changes or deletes the library; a button that replaces
it first keeps it, renamed, in the same folder.

- **Missing or empty**, with a copy or a library set aside beside it: the window shows instead of a new,
  empty library. With neither, a new library opens, and what the lost one left (its log, and its profiles'
  sign-ins and easel pictures) is kept.
- **Damaged, or not a Loon library** (SQLite reports it malformed or not a database, the file is a
  database another app made, or it fails Loon's checks). No Try Again: reading the file again gives the same
  answer.
- **This version could not update it**: the file reads fine, but the upgrade to this Loon's format failed, so
  it is as it was and an earlier Loon may still open it.
- **Made by a newer Loon**: the window names the library format the file is in and the newest one
  this Loon reads. No Try Again.
- **The disk could not read it** (SQLite's `SQLITE_IOERR` or the system's `EIO`): the reason, with Try Again.
- **Another copy of Loon is using it**: Try Again, and, when that copy is running (found by Loon's
  bundle identifier), Switch to Loon, which brings it forward and quits this one.
- **The disk is full** (SQLite's `SQLITE_FULL` or the system's `ENOSPC`): it says so, with Try Again.
- Anything else, such as a permission, a copy before an upgrade that could not be made, or libraries
  under two of Loon's names: the reason, with Try Again.

In the first five cases the window lists every copy in `Backups` and every library set aside beside
`loon.sqlite`, the newest first, each with its date and how many spaces and tabs it holds. Before it shows,
Loon opens a duplicate of each in a temporary folder, upgrade included; one that does not open stays in the list with the
reason and cannot be chosen. Open Copy puts a duplicate of the chosen one in place of the library, and
the copy stays where it is. The library is set aside in the same step that replaces it, so a crash at any
moment leaves a library in place and loses neither.

Start with a New Library, offered when the library is missing, damaged or could not be updated, sets it aside and
opens an empty one. A library set aside is `loon-damaged-<date>.sqlite`, `loon-newer-<date>.sqlite` when a newer
Loon made it, or `loon-older-<date>.sqlite` when this version could not update it, with the `-wal`, `-shm` and
`-journal` files SQLite keeps beside it; a second one that day gets `-2`.

Neither button removes the files of the library's profiles. At every
launch Loon removes the easel pictures the library does not name and the Chromium folder of a profile it does
not name, so before setting the library aside these buttons record, beside it, each profile with a folder in
`Profiles` or `Chromium` in `SetAsideProfiles` and each easel picture in `SetAsidePictures`. The library
opened in its place leaves those profiles' files and those pictures as they are, including pictures added
after a copy was saved to a profile the copy also has. A recorded profile the opened library does name leaves
`SetAsideProfiles` and is looked after as any profile is, apart from its recorded pictures. A recorded picture
leaves `SetAsidePictures` once its file is gone, such as when its profile is deleted; a picture saved later
that no library names is still removed at the next launch.

Closing the window leaves Loon running: clicking its Dock icon or choosing File > New Window shows
the window again. Links other apps send meanwhile are kept and open once the library does; Switch
to Loon leaves this copy open while it holds any, so they are not lost.

**Copies of the library.** Before a newer Loon changes the library to its own format, it copies the
library as it was to `Backups/loon-v<old version>-<UTC time>.sqlite` in the library's folder
(`~/Library/Application Support/Loon/Backups`). If that copy cannot be made, for example because the
`Backups` folder cannot be written or the disk is full, Loon does not change the library: it says the
library could not be opened, names the copy and why it failed, and offers to try again. If the
upgrade itself fails, for example because the library fails Loon's checks, Loon leaves the library as
it was and removes that copy, so launching again and again does not replace the earlier copies with
copies of a library that cannot be opened. A library
whose own folder cannot be written, from the Loon just before site suggestions or later, opens as it
is instead, as a read-only library does, without what that Loon's library did not have yet: site
suggestions, History or Chromium profiles. One from before kept tabs were the same in every space shows them so,
but takes no change until its folder can be written, and says why. A damaged library is
reported as a library Loon could not read, not as a failed copy. Once the first window shows, Loon
also copies the library in the background once a day (by UTC date) to
`Backups/loon-daily-<UTC date>.sqlite`. The launch that creates a library makes no daily copy of it
that day, and a library opened read-only gets none. Loon keeps the three newest copies of each kind
and removes older ones; copies of another library, such as one a new library replaced, are not counted and stay. The copies hold profiles, spaces, tabs,
favorites, archived tabs and settings. They leave out every profile's History visits and site
suggestions, so clearing them (Clear History or Clear Browsing Data) and the
90-day limit hold for the copies too; the tabs' back and forward history, which earlier builds saved with
the text typed and sent in forms; and the feedback account, so Delete My Account leaves its address in no copy. A
restored copy starts with none of the four. Copies from those
builds are written again without it, under the same name and time, in the background after the first launch. A
deleted profile's spaces, tabs, favorites and archived tabs stay in the copies made before it was deleted
until newer copies replace them, as an archived tab deleted in the Library or by Clear Browsing Data does. Sign-ins, site data, extensions
and easel pictures are not in `loon.sqlite` and are not copied. To go back to a copy while the library still opens, quit Loon, move `loon.sqlite`, `loon.sqlite-wal` and
`loon.sqlite-shm` out of the folder, and open Loon: its window lists the copies (see above). A copy made before an upgrade is in the
earlier Loon's format, so that Loon opens it as it was, and this Loon copies and upgrades it again.

**Safe mode.** Each launch counts itself in `LaunchMarker.json` in the library folder before it
restores anything, and removes the file once its windows have stayed up for 10 seconds or Loon quits
normally. If the two launches before it both left the file behind, or Shift is held as Loon opens, the
launch is in safe mode: the sidebar shows every row, but no page loads until its row is clicked (in a
split, only the page clicked; a page shown in place of one closed or taken out of the split waits too)
and no profile's extensions start, while each keeps its on or off setting. A notice at the top of the
sidebar says why and offers Continue Normally, which loads the shown pages and starts the extensions.
Chromium starts a Chromium profile's turned-on extensions by itself with the engine, so safe mode turns
them off in Chromium as soon as that profile's first page creates its Chromium storage, leaving Loon's
own list unchanged, and the profile's pages wait for that before they load. An extension's worker may
still run for the moment between. Meanwhile a tab can be closed, or an extension turned off in Settings > Extensions, which lists each one
turned on as waiting for Continue Normally. Safe mode changes nothing saved, so the launch after one
that stays up restores as usual. After Continue Normally, and after a click that loads a page, the file
is written again as if two launches had failed, so a crash in what loaded brings safe mode back at the
next launch, unless the window then stays up for 10 seconds. The hidden background check neither reads
nor writes the file.

### Passkeys

A site's **Make a passkey** and **Sign in with a passkey** work with Touch ID, in WebKit and Chromium profiles. macOS
asks for your finger, or for your Mac's password where Touch ID cannot be used, each time. Loon makes the passkeys
itself, so it needs none of the permissions Apple gives browsers for its own.

- **Loon offers one after you sign in.** Once you sign in to a site with your password, and after Loon's question
  about saving that password, Loon asks **Set Up** or **Not Now**, one time for each site in each profile. **Set Up** opens the site's own passkey page in a new tab: use the
  site's button there, then Touch ID. Only the site can make the passkey, so Loon asks only where it knows that page:
  Google, GitHub and Microsoft accounts, and sites that publish its address. It does not ask in private windows, on a
  Mac without Touch ID ready to use, on a site with a passkey in this profile, or on one that asks you itself. Return
  presses neither button. To stop the offers, turn off **Offer Touch ID after sign-in** in **Settings > Privacy >
  Passkeys**.
- **Where they work.** On https sites and `localhost`, in the page you are looking at, right after a click or a key
  press, one request at a time: a new click replaces a notice or list left open, but not a Touch ID box. Making a
  passkey always needs that click. A passkey
  made for a site works on that site's address and the ones under it, never elsewhere. Embedded frames, tabs behind
  others and addresses that are numbers get none, and Loon opens no page whose certificate macOS does not trust. A
  request waits 5 minutes for you, or as long as the site says, from 10 seconds to 10 minutes.
- **Two accounts on one site.** The page's prompt lists them and asks which one.
- **A page that asks by itself.** Some sites ask for the second step of a sign-in as the page loads. Loon then shows
  its list first, once for each page, and your choice there brings the Touch ID box.
- **No passkey for the site.** A notice says that Loon does not have it, because a passkey made in another browser stays
  there. Choose **Sign In Another Way**, use the site's other choice, such as your password or a code, then add a
  passkey here; Loon offers that too, where it knows the site's passkey page. In a Chromium profile the notice also
  has **Use USB Key**, which opens Chromium's own security key window. WebKit shows no such window in
  Loon, because Apple keeps it for apps with its permission. Requests only for a USB key or a phone are otherwise left
  to each engine, and so is a site that takes no ES256 key.
- **They stay on this Mac.** The key is made in this Mac's Secure Enclave and cannot be copied to another Mac or
  synced. If the Mac is lost or erased, or the profile is deleted, its passkeys are gone, so keep another way to sign
  in on each site. Passkeys made in another browser or in Apple's Passwords app do not show in Loon.
- **Manage them** in **Settings > Privacy > Passkeys**, for each profile. Clear Browsing Data keeps them, and private
  windows have none. The site keeps its own half: remove the passkey in the site's settings too.
- **Sites that may refuse them.** Loon's passkeys name no maker (attestation `none`), which a site that accepts only
  known makers, as some banks may, can turn down. Loon offers no passkeys in a page's own fields, so sites show their
  passkey button instead.

For developers: `LoonPasskeyScript.h` is the script both engines run, `PasskeyCenter` answers a request, `PasskeyPage`
is the rule for which site a page may use, `PasskeyKey` makes and uses keys and writes WebAuthn's bytes, and
`PasskeyStore` keeps them in `Passkeys.json` in the profile's folder (mode 0600). `PasskeySiteRuleTests` check the rule
over 20,000 generated pairs of pages, and `PasskeyPageTests` have a page make and check passkeys on each engine. No
test shows a Touch ID box, or Chromium's own window: they put Chromium in DevTools' virtual WebAuthn environment first.
`PasskeyKeyTests` check that a key refuses to sign without a person.

`PasskeyOffer` makes the offer. The script that tells the shell a page was typed in (`PageSleep.textInputScript` and
`kTextInputScript` in the Loon Helper) also tells it that the field was one for a password, never what was typed. The
offer waits until the tab shows a page of the same site whose address and fields do not look like a step of signing in.
That is a guess: a site whose code step has neither gets the offer one page early. `PasskeySetupPage` finds the
address: its own list, else `/.well-known/passkey-endpoints` on the sign-in's host, then on its registrable domain. It
opens only an https address on that same registrable domain, which `PasskeySiteRuleTests` check over 20,000 generated
addresses. `Passkeys.json` keeps the sites already offered. `PasskeyOfferTests` sign in on both engines.

### Passwords

Loon keeps the passwords you sign in with, for each profile, as Arc did, in WebKit and Chromium profiles alike.

- **Saving.** After you sign in to a site with a password, Loon asks on the next page of that site, once it no longer
  asks for a password or a code, in a card over the top of the page: **Save password?** (**Update password?** when the
  user name is saved with another password), the site under it, and a box with the user name and twelve dots, however
  long the password. **Never**, a plain word at the leading edge, then **Not Now** and **Save** (**Update**) in solid
  blue. Return presses no button. Not Now asks again at the next sign-in; Never stops asking on
  the site until you remove it in **Settings > Passwords**. A sign-in that asks for the name on one page and the
  password on the next is saved as one. The Touch ID offer, if any, comes after this question.
- **Filling.** A page on the exact address a password was saved on gets it filled in as it loads, with no click.
  Another address of the same site, such as `login.example.com` for a password saved on `www.example.com`, gets
  nothing until you click its user name or password field (or reach it with Tab or ↓) and choose the account in
  Loon's list under the field; the page cannot read a password before that. Each row has a key, the user name, the
  address under it only when it is not the field's own, and the date it was saved at the trailing edge; the row ↓
  and ↑ move to takes a soft wash of the accent. The list is Loon's own, drawn over the page, and never takes the
  keyboard: typing goes on in the field and closes it, ↓ and ↑ move through it, Return fills
  the account moved to, Escape closes it, and **Passwords…** at its foot, also reached with ↓, opens Settings >
  Passwords. A field that already holds something, typed by you or put there by the page, is never written over as a
  page loads.
- **Where a password never goes.** Loon fills only an https page, or `localhost`, on the site the password was saved
  for, in a frame whose page around it is on that same site. It never fills a plain http page elsewhere, an address
  that is a number, a `data:`, `file:` or `blob:` page, a frame from another site, or a look-alike name: a name with
  letters of other alphabets is compared in its `xn--` form, so `exаmple.com` with a Cyrillic а is not `example.com`.
- **Private windows** fill from the profile they were opened from and never ask to save.
- **They stay on this Mac.** Each profile's passwords are in one sealed file in its folder, and its key in your login
  Keychain; see [privacy.md](privacy.md#what-stays-on-your-mac). After each Loon update, macOS asks once for your
  Mac's password the first time Loon reads that key; **Always Allow** keeps it from asking again until the next
  update. They do not sync, and Loon has no password generator, export, or import from a browser other than Arc.
  Clear Browsing Data keeps them; deleting a profile deletes them.
- **From Arc.** **Bring from Arc…** in Settings > Passwords, and File > Import from Arc, bring Arc's saved passwords
  into the profiles Arc's sidebar went to, after one macOS prompt for Arc's key; see
  [import.md](import.md#passwords).

For developers: `LoonPasswordScript.h` is the script both engines run: WebKit in a content world of Loon's own in every
frame (`PageWebKitPasswords`), and the Loon Helper in each Chromium document, whose answers come back as
`loon.password` messages. It reports a document's sign-in fields with the name already in them, the field a person
picked, the keys pressed while Loon's list is open and a sent form, and never a password before a send.
`PagePasswords` decides, for each tab, what to fill and when to ask. `PasswordRule` is the rule for which document a
password may go to, from the origins the engine reports, and `PasswordSiteRuleTests` check it over 30,000 generated
cases of saved, frame and top addresses. `PasswordStore` keeps `Passwords.sealed` (mode 0600, written
whole and renamed into place), and `PasswordKeys` keeps its key: one generic password item for each profile, service
`Loon Passwords`, account the profile's ID. Hidden runs keep keys in memory, so no test touches the login Keychain;
`PasswordStoreTests` use a keychain file of their own. `PasswordManagerTests` sign in, save and fill on both engines,
and `PasswordSettingsTests` check Settings > Passwords with a stand-in for macOS's box and a pasteboard of their own.
`PasswordList` is the list under a field. The login Keychain ties the key's item to the exact build that made it:
with Loon's own certificate ([release.md](release.md)) rather than Apple's, the item's partition is `cdhash:` and that
build's hash, so each update, like any other program, reads it only after one macOS password box. That read runs off
the main thread, once for each profile (`PasswordKeys.read`): a page's report, Settings and the save prompt wait for
it, so the box holds no window.

## App icon

Loon has eight loon icons: Spring, Summer, Autumn and Winter, which follow the seasons, and Classic, Beanie,
Sailor and Stargazer. By default the icon is Beanie, the loon in a hat; **Loon > App Icon**, directly under
About Loon, pins another or follows the seasons, and so does the [welcome](#welcome)'s third step. The submenu
has Follow the Seasons, with "Now:" and today's icon under it while that is the choice, then the eight icons,
each with its picture, and a checkmark on the choice. Choosing applies at once. The choice is one preference for
the whole app (`appIconChoice` in Loon's defaults: `seasonal` or an icon's id, such as `stargazer`), not part of
the library or of a profile; a missing or unknown value is Beanie. A stored `seasonal` keeps following the
seasons.

**Seasons** are the meteorological ones, by the calendar month on that day in the Mac's time zone:

| Season | Northern Hemisphere | Southern Hemisphere | Icon |
|---|---|---|---|
| Spring | March to May | September to November | Spring |
| Summer | June to August | December to February | Summer |
| Autumn | September to November | March to May | Autumn |
| Winter | December to February | June to August | Winter |

The hemisphere comes from the region in System Settings: southern for AR, AU, BO, BR, BW, CL, FJ, LS,
MG, MZ, NA, NZ, PE, PY, SZ, UY, ZA, ZM and ZW, northern for every other region and when none is set.
There is no hemisphere setting. The month is always the Gregorian one, also when the Mac uses another
calendar, whose months do not line up with the seasons. Loon resolves the icon at launch, when the choice
changes, when the day changes, and when the time zone, the clock or the region changes.

The Dock, the app switcher, the mark on an empty page and the About panel show that icon while Loon
runs. **When Loon is not running, Finder and the Dock show the Beanie icon**, because a running app can
change only its own Dock tile: the icon in the bundle stays Beanie (`macOS/App/Icons/AppIcon.icns`),
and Loon never rewrites its bundle. A Loon kept in the Dock therefore shows Beanie
until it is opened, and for a moment while it opens. An installed Loon shows a new build's icon only once
that build is installed again (`scripts/build-macos.sh --install`). The pure rule is `AppIcon` in
`Packages/LoonRuntime`, and `AppIconController` in the shell applies it.

**Drawing.** `scripts/icons/draw-app-icons.py` draws the icons from outlines, each size on its own pixels, so
the loon stays sharp when small. To change an icon, edit the script, run it and commit what it writes; no build
step runs it. For each icon it writes these files to `macOS/App/Icons`:

- `<id>.png`: 1024 by 1024 pixels, on the 824-pixel rounded square of Apple's icon grid with clear corners.
- `<id>-<width>.png`: the same icon at each width the app shows. The App Icon menu, the welcome, an empty page,
  the default browser card and the About panel draw the nearest one.
- `<id>-dock.png`: 256 pixels, with the rim of light and the shadow macOS 26 draws on the icon of an app that is
  not running. macOS leaves both off an image a running app sets, so without them Loon's Dock tile would turn
  flat as Loon opens. Earlier versions of macOS draw neither, so there the Dock tile is `<id>-256.png`.
  It is also sharpened a little, because the Dock blurs every picture it shrinks.

The script also writes the website's icon files and `AppIcon.icns`. The website still shows the earlier loon, so
leave the files it writes in `site/` out of a commit until the website takes loon G. `AppIcon.icns` differs from
the pictures in two ways:

- It holds only 128 pixels and up. macOS 26 redraws the sizes below and draws them sharper from 128 pixels than
  from 32 or 64, and it puts what it takes from 1x images of 16 and 32 points inside a gray frame. It also does
  that to an icon whose corners reach past its own outline, so the script draws Apple's corner.
- It has a grain too faint to see. macOS 26 takes a perfectly flat drawing apart and lays its glass effect on
  the bird, which washes out the eye.

The Home space's loon (`Theme.loonIcon`) is the same bird in the sidebar's ink, its wing fainter and without collar
or eye. `scripts/icons/trace-home-loon.py` traces its two paths from the script's outlines, and the app carries what it
prints. The website's demo (`site/demo/demo.js`) keeps the earlier loon's paths.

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
| Open location (address field) | ⌘L |
| Copy the page's address without tracking parameters (Copy Link) | ⇧⌘C |
| Copy the page's title and address as a Markdown link, without tracking parameters | ⌥⇧⌘C |
| Open a copied address in a new tab, or search copied text (Paste as New Tab) | ⌥⌘V |
| Close tab (or the Peek) / window | ⌘W / ⇧⌘W |
| Reopen closed tab (or the Peek just closed) | ⇧⌘T, or ⌘Z right after a click in the sidebar or while its list has the keyboard |
| Open a link in a Peek / open the Peek as a tab | ⇧-click / ⌘O |
| Clear the space's tabs no window shows | ⇧⌘K |
| Keep or unkeep tab | ⌘D |
| Add to or remove from Favorites | ⇧⌘D |
| Move item up / down | ⌃⌥⌘↑ / ⌃⌥⌘↓ |
| Move into folder above / out of folder | ⌃⌥⌘→ / ⌃⌥⌘← |
| New folder with the selected item / rename | ⌥⌘G / ⌥⌘E |
| Add a row to the selection / select a range | ⌘-click / ⇧-click |
| Next / previous tab in sidebar order | ⌥⌘↓ / ⌥⌘↑ |
| Recent tabs: back to the tab shown before, or hold ⌃ to choose | ⌃⇥, then ⌃⇥ / ⌃⇧⇥ or ⌃` |
| Tab 1-8 / last tab | ⌘1-⌘8 / ⌘9 |
| Next / previous space, space 1-9 | ⌥⌘→ / ⌥⌘← (or ⌃⌘→ / ⌃⌘←), ⌃1-⌃9 |
| Edit space / Settings | ⌃⌘, / ⌘, |
| Next / previous Settings page, while Settings is in front | ⌃⇥ / ⌃⇧⇥, or ↓ / ↑ in its sidebar |
| File Library / Downloads / search it while open | ⌥⌘L / ⇧⌘J / ⌘F |
| Show the chosen file in Finder / cancel the chosen download | ⌘Return / Delete |
| Capture the focused page as a PNG | ⇧⌘2 or ⇧⌘S |
| Print the focused page, or save it as a PDF | ⌘P |
| Library on Archived Tabs | ⇧⌘L |
| Clear browsing data | ⇧⌘⌫ |
| Back / forward, reload / stop | ⌘[ / ⌘], ⌘R / ⌘. |
| Find in page / next / previous | ⌘F / ⌘G / ⇧⌘G |
| Zoom in / out / actual size | ⌘= or ⌘+ / ⌘- / ⌘0 |
| Focus sidebar or return to page | ⌥⌘S or ⌃Space |
| Open the focused sidebar item’s menu | ⌃Return |
| Delete one focused kept item or folder in the sidebar | ⌘⌫ |
| Toggle sidebar | ⌘S or ⌃⌘S, or the button beside the window controls |
| Add a blank split pane / focus the pane left, right, above or below | ⌃⇧= / ⌃⇧⌘← ⌃⇧⌘→ ⌃⇧⌘↑ ⌃⇧⌘↓ |
| Focus split pane 1-4 / remove the focused pane from the split | ⌃⇧1-⌃⇧4 / ⌃⇧- |

The keys follow Arc's where Arc has one, so hands used to Arc do the same thing here. Where Loon used a key
for something else, Arc's meaning won and Loon's command moved: Move Up and Down and the folder moves now use
⌃⌥⌘ with an arrow. ⌃⌘N stays New Space, as Loon has no blank window like Arc's.

**Recent tabs.** ⌃⇥ walks the tabs in the order they were last shown, as in Arc. A tap shows the tab shown
before, and another tap goes back again. Holding ⌃ for a moment (0.2 s) after ⌃⇥ shows a row of cards in the
middle of the window: the shown tab first, then the window's space's tabs (in open or closed folders) and its
profile's favorites, the most recently shown first, up to nine (Arc shows five), and only as many as fit inside
the window (six in a window 760 points wide), so none is cut off at its edge. Each card is a picture of the page
as it was last seen, with its icon and short name; a page with no picture (never shown, unloaded or asleep) shows
its icon on the space's accent. A split view is one card, its pages side by side. While ⌃ is held, ⌃⇥ (or →) moves
on, ⌃⇧⇥, ⌃` (or ←) goes back, both wrapping around, and a click picks a card. Letting go of ⌃ (or Return) shows the
chosen tab the way a sidebar click does: the same live page without a reload, a sleeping page woken, and a split
whole. Escape cancels, and W closes the highlighted tab as ⌘W does and leaves the others. The window takes these
keys before the page, as Arc does, so a page cannot keep ⌃⇥. The pictures are taken as a page leaves the screen,
320 points wide, kept in memory only, at most nine per window, and dropped when their tab closes, sleeps or moves to
another window, and all of them when the window closes; nothing is saved. Choosing Recent Tabs Forward or Backward
from the Tabs menu acts as a tap.

**Copy Link** leaves out the query parameters that only say where a click came from: every `utm_` parameter,
`fbclid`, `gclid`, `dclid`, `gbraid`, `wbraid`, `msclkid`, `mc_cid`, `mc_eid`, `igshid`, `_hsenc`, `_hsmi` and
`yclid`, compared without regard to case. The other parameters and the anchor stay as they were, and the
address field and the page keep the whole address. The same goes for Copy Link in a Peek's bar, in a little
window and on several chosen rows. **Paste as New Tab** reads a copied address first, opens a
web address as it is, searches anything else with the profile's search engine, and does nothing with an empty
pasteboard.

**Back and Forward history.** A long press or a right-click on Back or Forward, in the sidebar or a split
pane's header, lists the pages that way, nearest first; choosing one goes straight there. A ⌘-click on Back,
Forward or a listed page opens it in a new tab behind the current one (in front with Shift too), as a ⌘-click
on a link does. Chromium profiles do not list the pages yet.

Tab organization actions are also in the row's (or favorite tile's) context menu, including Move to Space
(any profile's spaces for an open tab, only other profiles' for a kept item or favorite, which its own profile's
spaces all show unless a one-space folder holds it) and Move to Folder, which checks where the item is and shows only while the kept items have
another place for it. Items extensions add for tabs follow below a line. Tab moves from the address field to the favorites' tiles,
where the arrow keys move between tiles and Return or Space shows one, on to the list and then to the
current space's button (with Keyboard Navigation on, the File Library button comes first), where the arrow
keys switch spaces, and on to **+**, where Space opens its menu. Shift-Tab goes back the same way.

**Suggestions while typing.** Typing in the address field lists, under it, up to six pages of the
window's profile whose title or address matches what is typed, matched the way the
[command bar](command-bar.md) matches: open tabs, kept tabs, favorites and web apps, in any space,
never another profile's, never folders or pages without a web address, then often visited pages of History
(below). Nothing is fetched for
it, and typing or moving through the list makes no request. None is chosen until ↓ or a click
chooses one, so Return still opens or searches what the field reads. ↓ and ↑ move through the list (↓ also brings it back after Escape; ↑ from the first row goes
back to no choice), Return or a click shows the chosen page the way a sidebar click does (the same
open page without a reload, a kept page reopened, a window web app in its window), or opens a page of History in
the window's tab and hands the keyboard to it, and a page that went away or stopped being suggested in the meantime
is refused with a notice while editing goes on. The first Escape hides
the list and keeps what is typed; the next one restores the address as before. Tab hides it too.
While an input method is composing, the arrow keys and Return stay with it.

**Site completion.** Typing the start of a site this profile visited completes it in the field:
`you` reads `youtube.com` with `tube.com` selected, so typing on replaces the selection, Backspace
removes it and leaves `you`, and Return opens the site's home page (`https://www.youtube.com/`), unless a page
of the site is visited more often (Often visited pages, below). Typing the site's name, `YouTube`, completes to `YouTube.com` and opens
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
[command bar](command-bar.md) and the split picker.

**Often visited pages.** A page you check often comes back when you type its site. A page of this profile's History
visited at least three times in its 90 days, or since its site suggestions were last cleared if that is later, is
often visited; History already counts loads of one address within 30 minutes as one visit. When the site a typed
start completes to has one such page visited more often than its home page, the field completes to that page
instead: `fin` reads `finance.yahoo.com/quote/AAPL` (no scheme, no trailing slash) and Return opens it. A tie goes
to the home page, so a site you mostly open at its home page still opens there. The home page is then the first row
under the field, labeled Home page, one ↓ Return away. Typing a word of an often visited page's title or address (`apple`, `aapl`,
`yahoo`) lists up to three such pages under the field, after open tabs, kept tabs and favorites, within its six
rows, leaving out a page a listed row already shows; nothing is chosen, so Return still searches the word. Never
suggested, comparing the pieces of a part between `-`, `_` and other marks, a word split across whole pieces
(`sign_in`, `log-in`) counting as joined: a host starting `accounts.`, `login.`, `signin.`, `auth.`, `sso.`, `oauth.`
or `idp.`; a path part, `#/` route part or bare `#` view (with or without its own query) holding login, signin,
signon, logout, logoff, signout, oauth, authorize, authenticat, callback, sso, saml, verify, confirm, reset, password,
magic, 2fa, mfa or otp, or that is auth; a query, `#`, `#/` route or `;name=` part whose name holds token, code,
state, auth, key, sig, session, sessid, nonce, ticket, otp, password, passwd, passphrase, secret, jwt, credential, saml
or hmac, or that is sid, pwd, pass, sess or pw; a results page of any search engine Loon offers or of the profile's own
search address, which is any page on the engine's site carrying the part that holds the search words, or under its
search path; and anything in a private window, which keeps no History.
Nothing new is stored: the pages are read from the History table on a connection of their own, off the main
thread, when editing starts after History or the search engine changed, and kept in memory with their search
words worked out once, so a typed letter makes no page's search words again. Clearing History removes them with the
visits; clearing Site suggestions, in any range, stops suggesting every page visited before the clear without
deleting History, by keeping the time of the clear in the library for the profile, which deleting the profile
removes. Either clear takes back a page completed in any field of the profile, a little window's included, and
leaves other profiles' pages as they are.

To remember sites, each profile keeps, in its
library, the sites (scheme, host and port, never a page's path, query or user name) of the pages it
showed in a tab or web app window, with how often each was visited, how often from typed text, and when last: at most
500 sites, the least recently visited forgotten first. **History > Clear Browsing Data…** with **Site
suggestions** ticked forgets the sites of the window's profile only (Settings > Privacy clears the profile chosen
there) that it last visited in a time range, all of them with **All time** (see
[Clearing browsing data](library.md#clearing-browsing-data)), and deleting a profile forgets its sites with it. The sites
are kept in a library table added by this version, so an earlier Loon refuses a library this one
has upgraded with that table as too new. A library from the build just before site completion that cannot be
written opens as it is, without that table: it completes no sites and remembers none until Loon opens it writable
and adds the table. An older library that cannot be written is refused until it can be. History (see
[History](library.md#history)) adds a second table the same way, so a Loon from before it refuses a library this
one has upgraded as too new, and a library from just before it that cannot be written opens without history.

Return in the address field opens the page and hands the keyboard to it, so scrolling keys and a
site's own shortcuts work without a click; on the page's address, left as it was or edited on the same host, it
opens the full address, `https://` included, and never searches; Escape restores the address and does the same. ⌘L, and a
blank tab from the launcher (⌘T, Return), bring a hidden sidebar out as a peek before focusing the address field,
and the sidebar stays hidden once the peek slides away; the launcher itself opens centered on the whole window and leaves a hidden sidebar hidden. Switching to a blank tab
while the sidebar is hidden leaves it hidden and focuses nothing.

⌘W, ⌘T, ⌘L, ⇧⌘A, ⌥⌘S and ⌃⌘F always reach Loon, even when the page has the keyboard and handles Command keys
itself, as web editors and some other pages do. Every other shortcut, such as find, zoom, print and editing
keys, goes to the page first, so a web app can use it for its own find, zoom or print. Web app windows have
only ⌃⌘F of those, so their pages keep the other five keys too. ⌃Space goes to the page first in both engines.

**Page prompts** hang from the top of the page they belong to as a 400 pt sheet (narrower only when the
page is). The header shows the asking site's icon and its name as host and port, with the scheme only when
it is not HTTPS; a frame of another site adds "embedded in" and the page's site under it. Below it the
sheet says what the site wants, such as "wants to use your camera" with a camera glyph, or "says" above
the page's own message for an alert, confirm or prompt. A permission request offers Don't Allow, marked
with ↩ because Return chooses it, and Allow, which has no key. VoiceOver reads the site and the request
as one sentence. The find bar is drawn as the same sheet, with the same corners and fill.

**Camera and microphone answers.** A Don't Allow answers that site's same request again, without asking, until
Loon quits. A camera or microphone request from the page's own site also offers **Remember for This Site**,
unticked: ticked, Allow or Don't Allow is kept for the site in the window's profile as Allow or Block, for the
camera, the microphone or both as the request asked, leaving one already set as it was. The site panel shows and
changes the same answers, and a change there replaces any Don't Allow from this session. A site set to Block is
refused without a prompt, and so is a frame of another site inside its pages. A site set to Allow gets the camera
or microphone without Loon's prompt; macOS still asks once whether Loon may use the device. A frame of another
site is still asked, and a request for both devices is asked unless both are Allow. A change applies from the
site's next request: a camera already on keeps running until the page stops it. Answers are kept per site, the
scheme, host and port as for page zoom, and deleting the profile forgets them. A private window keeps them until
it closes.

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

What you type stays as you typed it. Web pages, the address field and the launcher make no automatic spelling
corrections, so a name such as "suoben" is not offered as "Suoben" or changed to it. Pages also keep straight quotes
and dashes. The Mac's Text Replacement shortcuts still work, and spell checking stays as it was. To turn one of these
back on in web pages, right-click a text field and choose it under Spelling and Grammar or Substitutions; Loon keeps
that choice.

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
check's own servers must be named by hosts only the proxy resolves (`--resolve page.test=127.0.0.1`, with `:PORT` to
serve a name's usual port from another),
and a page can still reach this Mac's loopback services directly. The proxy covers the checked profile's
web content and icon reads, not connections macOS or WebKit's helper processes make on their own, such as fraudulent-site lookups and certificate checks, so it
cannot promise that a check reaches only the allowed hosts.

For Chromium profiles, set `LOON_CHROMIUM_NET_LOG` to a file's path in the environment of any launch, the
script's included, and Chromium writes every request, address lookup and connection of all its processes there,
as a JSON NetLog, which is complete once Loon quits. Unlike the proxy, it also shows what Chromium does on its
own. The page tests read it to check that a Chromium profile contacts only the pages it shows.

The bundle is marked as a UI element, so it has no Dock icon even before its code runs; a
normal launch then switches itself to a regular app. macOS does not give the activation of a Finder,
Dock or `open` launch to a UI element that turns regular, so a normal launch activates as if from the app
that was in front, which brings its window (or the library error window) in front of that app. A background check sets the activation
policy to *prohibited*, never orders a window in, refuses every page question, opens each URL as
a tab (or, with no URLs, restores the library's selected tab; with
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
why the script's copy has its own identifier. Like a quit, the end of a check stops Chromium, which writes its
profiles' cookies then. A check whose copy's identifier is the app's own with a suffix, as the script makes,
first moves what a copy under the earlier identifier with the same suffix left (see
[Compatibility identifiers](#compatibility-identifiers)); the script's identifiers are new for each run, so
there is nothing to move.

| Option | Meaning |
|---|---|
| `--screenshot OUT.png` | Render the window offscreen. |
| `--library-screenshot OUT.png` | Render the window offscreen with the Library open on Archived tabs; see [Library](library.md#hidden-checks). |
| `--discard-profile` | Delete the library's WebKit data stores afterwards. Without it, a check keeps what its extensions saved, so a later check of the same library can read it. |
| `--hold` | Stay running (still hidden) after the receipt, until killed. Used to test crash durability. While held, `SIGUSR1` shows each opened tab after the first once in order and then the first again, and `SIGUSR2` closes every opened tab but the first; each ends with a flow log event (`CheckSwitchedAll`, `CheckClosedToOne`). `scripts/perf/realsites.py` uses them. |
| `--find QUERY` | Search the shown page with the find bar; the receipt lists whether it stayed open, whether nothing matched and the text the page selected. |
| `--command-bar QUERY` | Open the [command bar](command-bar.md) with this search typed in; the receipt lists its results and the screenshot shows it. |
| `--check-extension DIR_OR_ZIP` | Install a test extension, allow what WebKit recognizes of its required requests, and turn it on before loading pages. |
| `--split` | Show the first two to four URLs in a split view, the first one focused; the receipt's `splitView` lists the pages with each pane's frame, the focused one, the shares, and (as before) the first and last pages' titles and widths and the first's share. A check with no URLs restores the library's split and waits for all its pages. |
| `--await-element SELECTOR` | Before the receipt, wait up to 15 minutes until every shown page has an element matching the CSS selector with text, and list that text (or null) under `awaited`. Used to read a benchmark's score. Pages in a hidden check get no animation frames, so a benchmark that needs them, such as Speedometer, never shows one. |
| `--check-proxy PORT` | Hand the selected profile's page requests and icon reads to an HTTP CONNECT proxy on this Mac's loopback port, without falling back to a direct connection; loopback addresses and helper processes' own connections go around it. `scripts/background-check.sh --allow-host` runs one. |
| `--app-icon CHOICE` | Resolve the [app icon](#app-icon) for this choice (`seasonal` or an icon's id) in place of the default, Beanie. A check never reads or writes the stored choice. The receipt's `appIcon` lists the `choice`, the `icon` it resolved to, whether the region counted as `southern`, and whether that icon's artwork was found in the bundle and shown (`applied`), beside the bundle icon's `file` and `resource`. |
| `--app-icon-date YYYY-MM-DD` | Resolve the app icon for this day in place of today. |
| `--app-icon-region CC` | Take the hemisphere from this region code in place of the system's. |

## Tests

Full suites run on GitHub (`.github/workflows/ci.yml`) for pull requests, pushes to main and manual
dispatch. The workflow skips `PackagedAppTests`, which add real download quarantine records and are
meant for a disposable Mac, and thirteen tests bound to a real display or to timing that the hosted
runner cannot give them: its small virtual display clamps windows to 760 points wide, and these grow
a 760-point window. `SidebarLightSelectTests` scrolls a list to half a point, which only a Retina
display has. They stay in the local run:

- `PaneControlsTests/testImpossibleFitIsRefusedAndCancellationRestoresTheWindow`
- `SplitFirstPaneTests/testTheEmptyPanesCloseButtonRestoresTheWindowItGrewAndTheSplitsShares`
- `SplitFirstPaneTests/testANarrowThirdPaneKeepsItsLauncherInside`
- `SplitFirstPaneTests/testGrowthForTheEmptyPaneIsTakenBackAfterARefitAndWhenTheWindowCloses`
- `SplitFirstPaneTests/testAWindowOpenedWhileThePaneWaitsDoesNotTakeTheWaitingWindowsFrameName`
- `SplitFirstPaneTests/testLostRoomTakesBackTheWindowsGrowthAndGivesThePageTheLaunchersKeyboard`
- `SplitFirstPaneTests/testLostRoomLeavesTheKeyboardWithAControlFocusedWhileThePaneWaited`
- `SplitFirstPaneTests/testGrowthAPaneMadeBeforeAZoomIsTakenBackWithGrowthTheZoomsReturnGaveIt`
- `SplitViewTests/testANarrowWindowShowsTheFocusedPageAloneAndSaysWhy`
- `MultiWindowRestoreTests/testGrowthForAWaitingPaneIsNotRecorded`
- `SidebarLightSelectTests/testATabAtTheListsEndDrawsWhatAFullReloadDrawsWithTheFirstRowJustOutOfSight`
- `PageLifecycleShellTests/testTheShellFollowsTheCoreThroughRandomSteps`
- `ProfileDeletionTests/testQuitRightAfterDeletingAProfileFinishesOnTheNextLaunch`

`SpaceSwipeDrawingTests`, which compares pixels, skips itself on a display that is not wide color at 2 pixels a
point.

`SourceLintTests` read the app's Swift sources, without comments, for AppKit, WebKit and Swift sharp edges that each
shipped as a bug once, one test per rule, and fail with the file and line. A line ending in
`// lint-allow: <rule> <reason>` is exempt from that rule; the test names its rules.

The same checks run on any Mac with Xcode, from the repository root:

```sh
scripts/test.sh --package-path Packages/LoonCore
scripts/test.sh --package-path Packages/LoonRuntime
scripts/test.sh --package-path Packages/LoonExtensions
scripts/test.sh --package-path Living
scripts/test.sh --package-path macOS --skip PackagedAppTests
scripts/build-macos.sh --output /tmp/loon-app
LOON_APP_PATH=/tmp/loon-app/Loon.app scripts/test.sh --package-path macOS --filter PackagedAppTests --skip DoesNotReplay
```

Where test runs reserve capacity and wait in line:

- **Reservation**, set before the first run: 1,800 MiB, with 1 processor for a filtered `--skip-build` run and 4 for
  a full suite or anything that builds. One such run uses under 2 with its build held to two jobs; it asks for 4
  because the number only sets how idle the Mac must be when the run starts: at 2, five ran at once and filled an
  8-processor Mac, and tests timed out. The memory is the highest footprint (Activity Monitor's Memory) measured
  for a whole debug run, about 1,200 MiB, plus 50%. It counts the compilers, the test process, its Loon helpers and
  the page helpers. Resident memory also counts files macOS can drop, so a build reads up to twice as high in it.
  The peak a run reports when it ends counts none of these processes, because SwiftPM starts the compilers and the
  test process in process groups of their own, so it reads near 500 MiB and is no reason to reserve less. Reserve
  more only when a whole run's footprint has measured higher: that peak plus 50%, so 3,100 MiB for a `-c release`
  build, which has reached 2,069. Do not cancel a waiting run just to make it smaller, since that gives up its
  place. The website's tests (`SitePageTests`) and deliberate load experiments set their own.
- **Full suite**: each change runs its own tests, then one full run covers a whole group: changes that are ready to
  merge, combined on the newest main. Do not queue one for a single change that can share. After a failure or a move
  onto newer main, run the failed tests, the classes for the files changed since, and the own tests of the group's
  changes. Run it in full again when the group touches shared test support, a `Package.swift` or the Chromium bridge,
  and always before a release, whose own checks stay as they are.
- **Join a group**: when a full run is waiting and your change merges with its changes without a conflict, give the
  run's owner your branch, commit and own tests, and queue no full run yourself. The owner adds them to the script the
  run will read, which keeps its place in line. If your commit changes before the run starts, tell the owner. Once it
  has started, it takes no more changes.
- **Start a group**: when there is no such run, queue one whose command is a script file that lists each change's
  commit and own tests, so that others can be added while it waits. It combines them on the newest main when it starts,
  runs their own tests, then the full suite.
- **Trace a failure**: before any of the group merges, run only the failed tests on main, on main with each change
  alone, and on the whole group. Failing on main, the fault is not the group's. Failing with one change alone, it is
  that change's. Failing only on the whole group, the changes clash. Take the change at fault out, rerun what
  **Full suite** asks for after a failure, and merge the rest. A failure with no cause found holds the whole group.

Five random-journey tests (in `SplitChangeTests`, `DownloadsPanelRowTests` and `PageLifecycleShellTests`, and two in
`SidebarLightSelectTests`) run the first fifth of their seeds on these runs, the same seeds each time, because
all of them together took over a third of a full run. `LOON_ALL_SEEDS=1` runs all 5,650 steps; do that before a release
([Releasing Loon](release.md#before-a-release)). `LOON_SPLIT_SEEDS`, `LOON_SIDEBAR_SEEDS` and `LOON_SHELF_SEEDS`
set one test's count, and `LOON_SHELL_SEED` replays one of `PageLifecycleShellTests`' ten seeds.

`LOON_ALL_SEEDS=1` also has `WebKitNavigationOrderTests` repeat their scenarios five times instead of running them once,
and turns on `ReleaseScriptTests`, which build and sign real disk images and are skipped without it. A change to
`scripts/release-macos.sh`, `macOS/App/Info.plist` or `macOS/App/Loon.entitlements` runs those too
([the command](release.md#tests)).

Optional:

```sh
LOON_BUILD_HYGIENE=1 scripts/test.sh --package-path macOS --filter BuildHygieneTests   # four builds from scratch
LOON_TEST_ARTIFACTS=/tmp/loon-screens scripts/test.sh --package-path macOS   # also save screenshots
LOON_TEST_ARTIFACTS=/tmp/loon-launcher scripts/test.sh --package-path macOS --filter LauncherScreensTests   # where the launcher sits
LOON_TEST_ARTIFACTS=/tmp/loon-launcher scripts/test.sh --package-path macOS --filter LauncherSearchScreensTests   # a typed search; asks Google for suggestions
LOON_LIVE_PRESETS=1 LOON_TEST_ARTIFACTS=/tmp/loon-presets scripts/test.sh --package-path macOS --filter BoostPresetLiveTests   # each ready-made Boost on its live site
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
library (211 to 10,011 items, the largest with thousands of rows in each of the two spaces it switches
between, or 1,000 rows among 8,000 items of another profile) and times, in hidden windows, space
switches with and without loaded pages and between two colors, command bar and address-field keystrokes, and moves of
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
view creation, each page's load, opening a split view, the File Library, and the work some events may
skip: telling page sleep what is on screen, pruning icon files, working out the sidebar's chrome,
rebuilding the extension toolbar, the launch's upkeep after its first window, and compiling the ad and tracker
blocker's list. They carry interval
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
loaded, opening a four-page split view and each split action alone (opening, adding a pane, closing
the focused pane, another pane and the split, with its own stall; also on a library of about 5,000 items), sidebar reloads, redraws, resizes and favorite selection at
180 pt with 48 favorites, the File Library and its recent files with 200 downloads and 20 captures, and
Archived Tabs with 500 archived tabs. Each sample is
the action and the window's layout on the wall clock; the FlowTrace intervals and stalls of each
flow go with it to `flows.json`. `scripts/perf/bench.py` launches the packaged app only as a
background check on disposable libraries, with pages from its own server on 127.0.0.1: launches that
restore one page or a four-page split (from the spawn to `main`, the window and the loaded pages, and
the stalls between), and the memory footprint of the app and its WebKit processes with one, five and
nine pages. Every library starts with the ad and tracker blocker's list already compiled, as a normal launch finds
it: a launch exits before the seconds-long compile ends, so each would otherwise compile it again, and a measured
launch that compiles it fails. It deletes each library's website data store afterwards with `--discard-profile`, checks
that none is left under `~/Library/WebKit`, and writes `app.json`. Windows are hidden, so neither
half covers compositing, and the stall figures are a main-thread proxy, not the render server's
hitches. With `LOON_BUILD_JOBS` set, `scripts/build-macos.sh` and `scripts/perf/run.sh` pass it to
`swift build` and `swift test` as `-j`, so a busy machine can cap their parallel jobs.

`scripts/perf/realsites.py` measures the same hidden app on twenty public pages instead: memory with
one, ten and twenty pages and after closing back to one, idle CPU and wakeups, tab switches and
launch to first page, and, through AppleScript, the same steps in Arc, Chrome, Brave or Safari
(`--browser`). Real sites change, so it is a probe, not a check; its docstring gives the method
and [docs/perf/versus-arc.md](perf/versus-arc.md) the results.

`scripts/test.sh` runs `swift test` with `CFFIXED_USER_HOME` and `TMPDIR` set to a new run folder,
`loon-test.XXXXXX` in your `TMPDIR`, whose path it prints when it starts and ends. That keeps the
tests' WebKit stores and temporary files out of your home. The run folder keeps the receipts: the
command (`command.txt`), environment variable names (`env-names.txt`), source revision and status
(`source.txt`), log (`test.log`), per-test results (`tests.txt`), process ID (`pid.txt`), exit
status (`exit.txt`) and what the run left in the disposable home and temporary folder
(`leftovers.txt`), which are then removed. Nothing removes the receipts. Screenshots
(`LOON_TEST_ARTIFACTS`) and extension receipts (`LOON_EXTENSIONS_RECEIPTS_DIR`) are saved only
when their variable is set, and stay in that folder.

For the macOS package it also names `scripts/test-runner.sh` as SwiftPM's test runner. Xcode's own records
the newest SDK, for which macOS 26 draws Loon's windows in a design the app does not have: the sidebar as a
glass panel 8 pt inside the window, its controls lower. The script runs a copy that records the SDK the built
Loon does, so the tests and the pictures they save show the window people get. A plain `swift test` does not.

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
extension settings' list, review, permission menus and buttons. Windows are never ordered in (a window that is not on
screen shows and hides its sidebar without animation, since AppKit's animated show does not reliably
finish its layout there), the activation policy is prohibited, every test has a fresh library and synthetic profiles that are deleted
afterwards, and pages come from a local server on 127.0.0.1. Beyond the browsing checks of the
shell (top-level loads, navigation, address truth, popups, downloads and their quarantine record, permission
prompts, error and crash recovery, keyboard tab commands), they check:

- on WebKit and Chromium, a page with a muted clip and an idle audio context shows no speaker, shows one while it
  sounds, crossed out while muted, and none when the sound stops, though the mute lasts to the next page of its
  site; the strip, VoiceOver's words, Clear and sleep follow; on Chromium a clip with no audio track shows none;
  without WebKit's undocumented names the page's clip is muted instead, also when the page unmutes it, and a Web
  Audio page's speaker says muting can’t silence it; the strip shows a page out of view, pauses
  and plays it, shows the newest of two with a count, and Show brings it up; camera and microphone glyphs
  follow the capture state, set through a test seam because WebKit holds camera requests in hidden windows.
  The WebKit checks that need a page to sound, in Clear, page sleep and private windows too, skip while macOS keeps
  the Mac running with its speaker off (dark wake: the lid closed, or a run that outlasts idle sleep), because WebKit
  then plays no sound; a display that is only asleep does not matter;
- on WebKit and Chromium, a tab closed with its x or ⌘W while another writer holds the library stops its
  clip before the library is free, and Reopen Closed Tab brings back a page that plays; a closed page WebKit still
  holds plays nothing though it asks to, and a closing Chromium page's Web Audio is muted at once; one still waiting
  for a download to start lets go of the camera and microphone at once, and the download still finishes;
- a committed page whose head script never answers stops loading after it makes no progress, on WebKit and
  Chromium, with no error; having drawn nothing it says it did not finish loading, and its Reload asks for the page
  again and shows it once its script answers;
- moving a live tab into nested folders, between sections, spaces and windows keeps the same web
  view and extension tab, its typed form value and JS state, with one request and one committed
  navigation;
- cycle, Tabs-section and favorites refusals show their reason and leave the library unchanged;
- kept tabs unload on close and reopen with their history, temporary tabs archive and restore
  with their identity, and deleting a space keeps the kept ones;
- the × on a kept tab closes its page and keeps the row, and a second × deletes the row as Delete does; deleting a kept
  tab, a favorite or a folder asks nothing, archives its tabs at their home pages and offers Undo, which puts them back
  with their folders, places, names and history, as ⌘Z and ⇧⌘T do; a folder with a web app asks first, and Cancel changes
  nothing (`KeptTabDeletionTests`; every folder of up to five rows in LoonCore's `KeptDeletionTests`);
- right after a tab's × or a click on the sidebar's list, a favorite, the space's name or the bottom bar, ⌘Z brings
  back the closed tab, shown, first in Tabs and with its history, also where Loon then moved the keyboard to the
  launcher or the address field; in every order of three clicks, keys and changes of text it does so only while the
  sidebar was clicked last; in the address field, a rename, a Boost's CSS and a page's field ⌘Z takes back the typing
  and reopens nothing; after a drop, a rename or a keep ⌘Z does nothing in the list and after a click on the sidebar,
  until a tab closes, while a rename left unchanged or a drop back in place leaves it bringing the tab back
  (`UndoClosedTabTests`);
- in every order of three closes, clears, idle sweeps, reopenings and openings by hand, ⇧⌘T brings back what was closed
  last, press after press: a kept tab or favorite on the page it was left on, in one load, and cleared tabs together; an
  idle tab, and one closed before Loon was last opened, never (`ReopenClosedTabTests`);
- every space of a profile shows the same kept rows at the same width and scroll place under its own name; a kept
  item is refused by its own profile's space buttons and its Move to Space lists only other profiles;
- a folder kept to one space shows only there, under the shared rows, and goes back to its old place; drops, moves,
  another profile, a second window, the launcher and the deletion of its space follow it (`FolderSpaceTests`), and a
  swipe draws and moves its rows as the switch then shows them (`SpaceSwipeDrawingTests`, `SpaceSwipeTests`);
- Clear archives only the temporary tabs no window shows (not the shown page, a split's panes or a page
  another window shows) in one commit, survives a relaunch, and its Undo restores the same tabs in the same
  order with their history and split in one commit; it is offered nowhere with nothing to clear, and the
  pointer shows and hides it at 180, 260 and 320 pt sidebars; Clear and the idle sweep leave a tab holding
  text given to its page until it loads anew;
- a click on the empty part of the sidebar's list, below the tabs, leaves the shown tab's row highlighted, with no
  blink while the button is down, and of several selected rows leaves that one (`ShownRowHighlightTests`);
- ⌘-click and ⇧-click select rows across folders and both lists, skip folders, show the page last clicked,
  tell VoiceOver the count and give way to a plain click; closing, keeping and unkeeping, Move to Folder,
  Move to Space and New Folder with Selection each act on a mixed selection of kept and temporary tabs in one
  commit, in order, and survive a relaunch; Undo of a multi-close restores the same rows in order; Open in
  Split View and Copy Links (plain and Markdown) take the pages in sidebar order; a drag of three selected
  rows lands them in order;
- background pages sleep under simulated memory pressure, the one seen longest ago first and
  favorites last, one per step and none once it ends, and after 30 minutes out of view except
  favorites; pages on screen (all four panes of a split), seen in the last 2 minutes, playing sound (muted too),
  typed into, given text without a key press (a paste the page handles itself too), loading, showing a dialog,
  running a download or without saveable history stay under both, and one only scrolled or copied from with keys
  sleeps under both; a slept page returns at the same address with its history and scroll;
- a cross-profile move asks, a no changes nothing, a yes reloads the page in the other profile's
  data store without its cookie or history;
- deleting a profile removes its website data store while a service worker still holds it, its
  extensions' `storage.local` and its folder, leaves another profile's data alone, and after a quit
  right away, or failed attempts, keeps only that profile's record until a later launch finishes;
- a link from another app opens one little window with one new temporary tab at the top of the
  most recent space's Tabs and no browser window change, or a new tab with that Settings > General tick off (kept
  across a relaunch); the same link twice gives one window; Open in <space>, ⌥⌘O's chosen space and a
  click on its row move the same web view into the browser window; closing archives it and ⇧⌘T brings
  it back; ⌥⌘N opens an empty one with the address field ready, ⌥⌘-click opens a link in one, an
  extension's content script runs in it, and its frame is not saved;
- quitting and relaunching restores the rows, nesting, order, selection, customization and
  rendered sidebar width, loading only the selected page;
- safe mode (`LaunchRecoveryTests`): a `LaunchMarker.json` planted in the library folder as left by
  two launches that never settled, or Shift at launch, opens the split's rows and the notice with no
  page created and no extension loaded, its enabled flag unchanged; one such launch restores as usual;
  a click creates only the page clicked, in a Chromium profile too, and writes the file again; a page
  shown in place of one taken out of the split, closed, or closed among chosen rows, waits for its own click; the selected tab can be closed and the extension, which Settings >
  Extensions lists as waiting, turned off before Continue Normally, which loads the rest; a launch that
  settles or quits removes the file, and the launch after a settled safe-mode launch restores as usual;
- quitting with two windows on two spaces reopens both on their spaces, at their frames and with their
  tabs, the front one in front, and again the same at the launch after; no page exists before the
  windows show, then the front window's selected page is created before the window's behind it; little
  and private windows are never recorded; a frame right of every screen reopens inside the main screen at
  its size; a window whose space was deleted is left out; a moved window is recorded without a quit; in
  safe mode both windows reopen with the notice and no page, and Continue Normally creates the front
  window's selected page first;
- ad and tracker blocking, with a test list that blocks a second loopback host: a page on `127.0.0.1` loading a
  script and an image from `localhost` gets neither, and the server sees no request for them; with View > Block
  Ads and Trackers off, or with the site panel's Allow Ads on for the site, both load; the
  allowed site stays allowed after a relaunch, in its own profile only, while another site and another profile
  stay blocked; turning blocking off survives a relaunch; a page opened while the list compiles loads, unblocked,
  while the menu says the list is being prepared; and a compiled list is found at the next launch, not compiled
  again. `PackagedAppTests` check the shipped list stays under WebKit's limit, compiles, carries its credit, and
  print how long the compile took;
- the search engine, through a loopback proxy that refuses every host and records which one a tab asked for, so
  no search leaves the Mac: two profiles' windows search with their own engines from the address field and the
  launcher, whose search row names the engine; the choice survives a relaunch; Custom… refuses an empty, an http
  and a `%s`-less address with its reason and takes an https one, which the engine menu names; Settings > General
  opens on the window's profile and keeps each profile's engine apart; a private window uses its opening profile's
  engine, and its Settings changes it; and `--search-template` still overrides every profile's;
- page zoom, driven by key presses from virtual key codes through the real menu bar: ⌘=, ⌘+, ⌘-
  and ⌘0, the 30% to 500% limits, the same zoom for a site's pages across tabs, browser and web app
  windows, links, redirects, back and forward and a relaunch, a new view's (popups included) first layout at the remembered zoom, zooming while a slow, cancelled or
  failed navigation leaves the page on screen, actual size elsewhere and in another profile, nothing recorded but the site, and no reload or loss of typed form text or history;
- page fit, on WebKit and Chromium: pages that need 1,188 points (plain, with a pinned panel, hiding their overflow,
  scrolling inside a box) stay whole at sidebar widths from 180 to 320 points, pages that fit, adapt or scroll a strip
  stay at 100%, a zoom the person picks wins and is the only one saved, and Zap, find, Peek, web app windows and
  split view work on a fitted page;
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
  pane; with made-up History, a page visited more often than its home page completes in the field and the launcher
  and Return opens it, ↓ Return opens the home page listed under it and hands the page the keyboard, Add Pane lists
  that home page too, a word of its title lists it in both with its site while Return still searches, a page a tab or
  the completion already offers gets no second row, typing among 3,000 often pages makes no row again, clearing Site
  suggestions takes a completed page back, and a private window suggests none;
- split view with three and four live pages: added from a row's menu, three side by side at equal
  shares and at least 260 pt each, four in two rows of two with a divider in each row and one between
  them; focus moves left, right, up and down by the menu and by a click; Move Left and Right trade
  places; removing an inactive page keeps the focus, closing the focused one hands it on; dragged
  shares of one row and between the rows are saved and, with the order and focus, come back after a
  relaunch with every page loaded; a background link keeps the split; a window too narrow for three
  columns shows the focused page alone and says so; VoiceOver names each pane, row badge and divider;
  and no page reloads or loses its typed text throughout;
- the sidebar split chooser puts a loaded chat beside a loaded document, the divider tracks its grab
  point, and Tabs > Close Split View retains both web views and the focused page;
- a tab's row menu offers one way to end a split, Close Split View, only while one is on screen, and
  Tabs > Split With Open Tab only lists pages to add, leaving Tabs > Close Split View the menu bar's one way to end it;
- with Settings in front, File > Profiles lists the browser window's profiles with its own checked, and
  Tabs > Split With Open Tab lists its pages and opens the chosen one beside the selected page;
- Settings (`SettingsWindowTests`): ⌘, through the menu bar opens it on General with General, Appearance, Privacy,
  Passwords, Boosts and Extensions in its sidebar, and nothing else claims ⌘,; every page leaves the window at one
  size, 720 x 540 to begin with, and at the size it was given; the launcher's Extensions opens the Extensions page; ⌃⇥ and ⌃⇧⇥ and the
  sidebar's arrow keys move between pages and ⌘W closes it; each General switch changes its stored
  choice, which the Loon menu does not repeat; Privacy's blocking switch changes the stored choice and its View
  menu item's tick, and the menu item changes the switch back; Appearance and the sidebar's look editor
  show and set one look, and Appearance follows the browser window to another space's color; General has a search tile for each profile and Privacy a profile menu only once there is a
  second profile, and Tab reaches them then; Privacy's one clearing button clears only the chosen profile's History
  and site suggestions; the default browser row follows macOS and asks it as the menu
  item does; the launcher finds Settings and each page by name; with Keyboard Navigation off, Tab reaches every
  control of every page, Space flips a switch, and each control has a name VoiceOver reads; Edit on a Boost shows the
  tab open on its site with the Boost's panel, or opens the site in a new tab and shows the panel once a page loads; an
  extension's page goes back to the list by its arrow, Escape and ⌘[, and long names and sites stay inside their tiles;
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
- customization controls persist and change the window (accent, width, compact, icon); Edit Space is one panel
  holding every setting, with rounded fields whose text sits inside the fill, Tab from the name to the emoji field, a
  VoiceOver name for each color and every color dot inside its margins at 22 pt; it sets Neutral or Tinted Glass and
  one strength for every space in every window at once, a new profile's
  first space too, starting at 18 % in a new library, and the color of one space, the shown one's or, from a space
  button's menu, that button's; it is the accent Settings' editor sets, from the same eight colors, marked in both. A new strength recolors the rows already on screen; the panel
  rewrites no space's own tint, keeps the solid fallback under reduced transparency and under
  increased contrast, and survives a relaunch; an Arc import draws its Arc color, and web app and little windows
  their space's; the sidebar and the gutter fade between two spaces' colors in a switch and under a swipe; a library saved with no glass setting opens in Neutral Glass with
  its 0.12 default strengths cleared and a chosen strength kept, and one with Tinted Glass saved but no shared
  strength reopens Tinted, drawing each space at its own with its rows kept; and
  the extension buttons sit in the site panel, compact or not, every one with a tile, and none under the
  address field;
- no line is drawn between the sidebar and the page, in Light and Dark and under several tints, and every part of the gap
  and of the sidebar's outermost 8 pt shows the resize pointer, drags the sidebar and saves its width, beside one page, a
  split and in full screen, while the page and the rows keep their clicks, the list's scroll bar its presses while it shows,
  and the docked Library's edge does not drag;
- the floating sidebar's right edge shows the resize pointer and drags its width between 180 and 320 pt, in a window, in full
  screen and over a full screen video, while it stays out and the page stays where it is; the docked sidebar then opens at
  that width, and a drag let go past the widest lets the floating sidebar slide back; a press on that edge over a split
  does not choose the page beneath, and the edge does not drag while the Library is open there;
- the sidebar stops at 320 pt and at two fifths of a narrow window, by the divider, the slider, a stored
  480 pt and a relaunch, without rewriting the stored width, and widens again with the window; the
  narrowest is unchanged, and a stored 180 or 160 pt stays as saved when the save that follows the
  divider's move lands, while a move by the person is still saved; a width dragged just before its window closes is saved then;
- the launcher's card is where `LauncherLayout` puts it for the window's measurements: centered on the
  whole window at every sidebar width, staying put while the divider moves or the sidebar hides and
  shows, following the window's size while open, its top staying put while the list grows and shrinks, with what was typed and the keyboard kept, inside a short window; in a split of
  two and of four for the pane with the keyboard, where a typed address, a blank tab and a found page take
  that pane's place at its size while the replaced page stays in the sidebar, live and unreloaded, the
  other panes are untouched and Escape changes nothing, even in a narrow pane;
- a window with no tab opens the launcher once, with the keyboard and hidden: after the last tab is closed,
  archived or moved away, in a new window and after a launch with none; Escape leaves the empty page until
  the window has shown a tab and is empty again; a restored session with tabs opens none;
- the current space's accent fill, over every accent preset and tint, in Light and Dark, stands apart from
  the sidebar at least as much as macOS's unfocused selection does (or stops only to keep what is drawn on
  it at 4.5:1; where the plain accent is already below that it is washed no further, and the icon or initial on a space's
  button, which shows the fill only under a drag, still reads at 3:1); the selection plate over every accent preset and tint up to 40 %, in Light and Dark, is a neutral white with no accent at rest, keeps its title at 4.5:1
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
  as icons in 16 to 34 pt slots, or as dots of at least 6 pt beside the current space's icon, in one row, in order
  and without widening the sidebar; fourteen spaces fit one row at 180 pt and fifteen wrap to a second; a
  dot keeps its tooltip, VoiceOver label, button role and space menu, takes a drop and is reached by the
  arrow keys; the pointer gives +, the File Library button, a dot and the current space a 34 × 32 pt fill with 8 pt corners
  centred on it, darker while pressed and gone when the pointer leaves; the heading's icon and one-line name sit above the kept items;
  +'s panel lists New Space and New Folder, New Split and New Tab with the menu bar's
  shortcuts, and each acts; New Tab starts chosen, the arrows move, Return picks, Escape or a click outside
  or on + closes it and gives the keyboard back to +, which turns 45° over 0.2 s, or at once with Reduce
  Motion; Tab reaches + after the current space's button, + draws its focus edge and Space opens its panel; clicks on the heading hide and show the kept items in turn and never open Edit Space, a double-click renames and leaves the kept items as they were, Escape keeps the old name and the name survives a relaunch; a right-click on the heading lists Edit Space… first and it opens the panel
  for the shown space, a private window's heading has no menu, the empty sidebar's menu ends with Edit Space…, and the heading's sliders
  button shows without the pointer and opens the panel while a click on the name only hides the kept items; a space button's
  Rename shows and names that space, a draft is saved to its own space when another space shows first, and
  Rename on an empty space keeps the keyboard until the name is done; New Space works from a space button's
  menu; at 180, 220 and 320 pt, docked and slid out, in a window and in full screen, New Tab and + leave the sidebar's
  width, its content and the page where they are and + shows every entry's whole name; the menu bar's ⌘T, ⌃⇧=, ⌃⌥⌘N and ⌃⌘N run the + entries; New Folder lands just after the selected
  kept tab, in its folder, opening a closed folder to name it;
- with nine spaces and long titles at 160 (shown at 180), 180, 240 and 260 pt every space's button shows
  whole between the File Library button and **+**, at least 16 pt wide as an icon or 6 pt as a dot, the navigation keeps clear of the window buttons and the sidebar button, rows stay one
  line with the full title in their VoiceOver label, and favorites are tiles at least 44 pt wide;
- favorites' tiles show the same live page without a reload, read as buttons to VoiceOver ("Title,
  favorite, closed"), reorder by drag, take tabs dragged from the list (the page keeps running), refuse
  folders with the reason, leave for the list or another space's button, offer an empty tile during a drag
  when there are none, move by arrow keys and open with Return, keep the row menu, and badge the unread count
  their page's title gives, dropping it when the count goes or the page closes, and a click on the shown tile of a
  favorite away from its home page takes it back there;
- switching between Light and Dark, by the window or by the whole app as the system setting does,
  recolors the sidebar's New Tab row, buttons, row controls and address placeholder for the new
  appearance over a custom tint, readably, empty or with items, at 180, 200 and 260 pt, with no
  settings change, and in place: the same row views and heights, selection, keyboard focus and
  half-typed address or inline rename, with the width's own save landing between the two appearances;
- the address field at rest shows the site (a loopback page's host and port, an HTTPS host without `www.`)
  with the full address as its tooltip; a click and ⌘L show the full address all selected, also a click near the
  field's edges, one that moves 2 pt and a double click, Escape shows the
  site again, and the hover button and ⇧⌘C copy the address without user info or tracking parameters; in a little
  window and on an address that opened no page the pointer brings only that button, at the field's end; a secondary click on the address selects
  all of it and offers the Mac's text menu;
- the Boost button (`SitePanelTests`) shows without the pointer on a page that can have a Boost, and not on a blank
  page, in safe mode or in a little window; one click opens the site's Boost and the next closes it; a new Boost
  closed untouched, from the button, New Boost or Zap, saves nothing, and its first change saves one and names it
  on the button; coming back to the site opens that Boost; its icon is a paint palette, there at 17 pt and
  in the site panel, the launcher and Settings;
- the Boost button's color (`BoostButtonTests`): the address field's grey reads at 3:1 against the field over every
  color and strength the sidebar look editor offers, in Light and Dark, never the full text color; the button in the
  window wears the grey of the glyphs beside it over the strongest teal, a Boost on or not, alone and in a split, while
  its name says when a Boost is on; and a Boosts page with none of the person's own shows the button's picture before "Click this at
  the end of any address to make one.", which VoiceOver reads with the button's name;
- Return and Escape in the address field give the page the keyboard, ⌘L and a blank tab from the launcher
  bring a hidden sidebar out as a peek that the edit holds and that slides away after the page opens, leaving
  the sidebar hidden, while the launcher leaves it hidden, and the placeholder uses the
  contrast-checked hint color;
- the sidebar's rows, its tab order, the command bar's entries and results and the address field's
  suggestions match the store through moves, space switches, collapses, changes made without a
  redraw and a relaunch, in two windows, with a typed query kept while the library changes under it;
  opening or closing a folder in the outline writes the change through at once and the outline is redrawn only
  once it has finished collapsing or expanding (redrawing in the middle crashed AppKit), keeping the
  inner folders' state and the shown page's selected row; a switch between two spaces of one profile keeps the
  shared kept rows without a reload, repainted in the new space's color and with each space's own one-space folders,
  and opening, growing, shrinking or closing a split remakes only the split's row; a launcher search that narrows the
  text before it, searching only the rows that text matched, lists what a search of every row lists, and its
  ASCII text search finds what Foundation's `contains` finds; across 500 seeded library changes the sidebar rows it
  updates from the nodes that moved are the rows it would make anew; and a letter typed in the launcher makes cells
  only for rows it adds and draws what a full reload draws;
- the command bar's sites, Return cues and notices and the suggestions' 11 pt details read at 4.5:1
  in Light and Dark; the entire New Tab row opens the launcher; the custom accent color, a row's loading spinner and the load progress have names for VoiceOver;
- no title band appears with the sidebar shown or tucked. Tucked, a page shown alone reaches every edge of the window,
  no button is over it and the window controls wait on the sidebar's peek, resting 0.05 s on the leftmost 16 pt, whose clicks stay the page's, or dragging a tab there, never crossing it at 120 pt a second or faster,
  brings the peek out over an unchanged page, menus, a rename, a drag, the launcher, the File Library and
  popovers keep it out, it leaves 0.4 s after the pointer, a peek that Edit Space…
  brings out leaves once nothing holds it, ⌘S docks it, however the sidebar docks once the pointer was at the edge it shows whole, and the window
  menu retains its title; a full screen video in a Chromium profile fills the screen in Loon's own window and brings a window
  into macOS full screen and back, with macOS's own part a stand-in, and in every order of up to six events the window ends
  where the person put it (`FullScreenCoverTests`); on WebKit another tab, the other side of a split, ⌃⇥, ⌥⌘↓, ⌃⌘F and Escape
  leave a full screen video, also at the press, on a busy page and on one that takes every key (`LeavingFullScreenTests`); a web app whose address
  gives a file says so; a favorite's command bar detail does not repeat itself;
- resting the pointer 0.3 s on the File Library button shows the four newest files, mixed and newest
  first, across the sidebar down to the top of the strip's buttons at 180, 250 and 320 pt, with no heading,
  no View Library pill, the spaces uncovered and the sidebar never widened; they stay
  while the pointer is on the button or the list and go once it leaves them; a click opens the
  Library instead; rows are 56 pt with a 40 pt picture with 6 pt corners, a file
  under a minute old says its age in seconds, show a download's size, a running download's progress and Cancel, open on Return or a
  double-click and keep their menu; a press and drag through the window on a screenshot's or download's row starts a
  drag of its own file, and that file dropped on a page reaches the page as a file on WebKit and Chromium, with no
  split; the rows a change redraws match a full reload;
- the Library opens from the button, View > Show File Library, View > Show Downloads and the launcher, never together
  with the launcher, in the sidebar's place at 417 pt from a 180, 260 or 320 pt sidebar with the page making room, and
  leaves the sidebar's saved width alone; with the sidebar hidden it floats over an unchanged page and a click outside
  puts it away; it opens on the last section or a new file's; Media lists screenshots, page captures and downloaded
  pictures, Downloads every download with the running ones first, both under Today, Yesterday and earlier dates; they
  filter by name and date, say when they are empty, are reached whole by Tab, ⌘F and the arrows, open with Return,
  show in Finder with ⌘Return, cancel a running download with Delete, its button or its menu, refresh a tile's picture
  when the file arrives, open without motion when Reduce Motion is on and are drawn solid with Reduce Transparency;
  Escape or Back returns to the tabs; Capture Page saves a PNG directly beside the screenshots with the page's title
  as its name, keeps earlier captures of the same page intact, lists the whole capture in Media, and is offered only
  with a page on screen;
- the address field's suggestions list only the window's profile's web pages, make no request
  while typing or choosing, leave Return to open what is typed until one is chosen, show a chosen
  open page with the same web view, form input and JS state and no reload, reopen a kept one, refuse
  one that went away, hide on Escape keeping the typed text, keep the keyboard flow of Tab, ⌘L, ⌘T
  and ⇧⌘A, never answer a page's waiting dialog or touch another window's editing, and fit compact
  and wide sidebars;
- work is done once: the launcher and the address field search one reading of the library, made at the
  first typed letter, made again only after the library changed and let go once both have closed; a tab
  choice checks none of the library's rows against the list until a change moved, added, removed, folded
  or split one; a row at rest holds no close button, and the row under the pointer and the selected row
  hold theirs; a change redraws a window on another space only when that window shows something of it, and
  through random steps such a window stays as a redraw would draw it; a page event that leaves the page's
  security as it was draws no new security icon;
- Loon > Make Loon the Default Browser… follows a stand-in for macOS's link handlers: enabled while Arc opens
  either scheme, **Loon Is the Default Browser** and disabled once Loon opens both (identifiers compared
  without case), disabled for a copy claiming no web links; it asks for `http` then `https`, once when the
  first answer changed both, stops when the person keeps Arc and says nothing then, and says when links now
  open in Loon. The sidebar offer shows only once the launch starts it, in every window, goes from every window
  when dismissed or accepted, does not come back after a relaunch, is not made while Loon is the default or
  cannot be chosen, and sits above What's New and the space bar in a card whose title and full-width
  **Make Loon Default** button show whole at 180, 220 and 260 pt.
  Hidden runs refuse to ask macOS. No test reads or changes this Mac's default browser. A link handed over
  without a host, or a file, opens nothing and the sidebar says so. `AppCopyScriptTests` run
  `scripts/background-check.sh` on a stand-in bundle with Loon's Info.plist and check the copy claims no web
  links or documents, and run `scripts/install-macos.sh` into a scratch folder: it installs, replaces an
  earlier Loon, and leaves another app named Loon.app, a link and a running Loon alone;
- the welcome (`FirstLaunchTests`) shows once per library and holds back the sidebar's offers until it closes, goes
  through its five steps in order and asks macOS for `http` then `https` from the last, where any answer ends
  the sidebar's default browser offer for good; Make it yours sets the sidebar color, the size of every space and a
  renamed, added space; the icon step starts on Beanie and keeps a pick; another browser's bookmarks come over with
  their counts and where they went; Arc's import shows what came over in place of the three choices, and its Undo
  restores the spaces (`ArcFolderImportTests`); its Review… lists the extensions found until they come over
  (`ArcExtensionsImportTests`); Start fresh answers the Arc offer; Start fresh, Continue or closing the first step
  gives a new library the starter set once, a bookmarks import first gives none, and its icons are asked for at
  once (`FirstLaunchTests`); an Arc import after Back, or later, takes away only untouched starter items and Undo
  puts them back (`ArcFolderImportTests`); the core rules are checked case by case in `StarterSetTests`;
- web apps open in their own window in the right profile, keep their row when closed, restore
  history, send other sites to tabs, and move between window and tab without reloading;
- the command bar lists only the current profile, groups its list (recent tabs, other spaces and three
  actions with nothing typed; a top hit, the typed text's row and groups of at most four when typed),
  steps the arrow keys over the headings, says the selected row's action, filters predictably, follows
  the library while open, activates the same live page without a reload (opening collapsed folders and switching
  spaces as needed), puts focus back on Escape, refuses removed or moved-away items, and opens a typed address or
  search in a new tab (blocked ports and non-web addresses are refused in the bar); as the launcher (⌘T)
  it sits in the middle of the page area, Return with nothing typed gives a blank tab, Escape opens and
  loads nothing, and its commands (Extensions, Library, Edit Space, About Loon, New Space, split
  view, Toggle Sidebar) do what their menu items do;
- Print… (⌘P), Share…, Copy Link as Markdown (⌥⇧⌘C) and Duplicate Tab are in the menu bar with their keys
  and in the launcher only while the page with the keyboard is loaded, off on a blank or failed page; Print
  prints the focused side of a split to a PDF holding that page's text and not the other's, a second Print chosen
  from a menu that was open as the first ended prints too, and ⌘P reaches a page first, which may keep it; Copy Link as Markdown copies `[title](address)` with the title's brackets
  escaped and no `name:password@` or tracking parameters, from the key, a row's menu and the launcher; Duplicate Tab adds one
  temporary tab just below the original (at the top for a kept tab) with the same address while the
  original keeps its web view without a reload; Print, Share and Copy Link as Markdown work in a web app
  window, where Duplicate Tab is off;
- ⌘W, ⌘T (the launcher), ⌘L, ⌥⌘S and ⇧⌘A, pressed through WebKit's real key path with the menu bar installed, run once
  in the window showing the page even when the focused page cancels Command keys, and from the
  address field, find bar and command bar; find, zoom, editing and every other shortcut still go to
  the page first, plain typing stays typing, and web app windows leave all five keys to their page;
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
  re-enable, deny, uninstall, the list with its switches, an unreviewed one offering its review and no switch, each
  permission and site reading Allowed, Denied or Not decided as the host has it, tab events keeping one id across moves, extension-opened tabs and
  windows, the options page in its own window (in a Chromium profile too), a declarative rule blocking a script, a failing service worker reporting its error
  without stalling, unsupported requests listed and never offered, broken packages refused, and
  extensions kept per profile.
- form text: a made-up name, password and note, typed, reloaded and sent in a page and in a frame, are in neither
  the saved history, the library's files nor its copy, while the back list survives a relaunch and going back
  sends nothing again;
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
tools. They run only with `LOON_ALL_SEEDS=1`; see [release.md](release.md#tests).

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
- **WebKit pages name the Safari installed on the Mac.** Every WebKit profile's configuration ends the
  user agent the way Safari does, with the installed Safari's version as major and minor, such as
  `Version/27.2 Safari/605.1.15`, read once per launch from `/Applications/Safari.app`. Pages run on the
  system's WebKit, which Safari's updates bring, so sites that check the Safari version for features or
  support judge the engine the page gets. When Safari's version cannot be read, Loon names the Safari the
  Mac's macOS came with: 18.n on macOS 15.n, and the macOS version itself from macOS 26 on.
- **A private window is a browser of its own.** ⇧⌘N makes a second `BrowserApplication` for the
  window, in private mode, whose library is an in-memory LoonCore store (`LoonStore.inMemory()`, SQLite's
  `:memory:` database with no file, lock or log) holding one profile and one space. Its profile's
  `BrowserProfile` uses `WKWebsiteDataStore.nonPersistent()` and the opening profile's `ExtensionHost`,
  attached with `configure(_:privateDataStore:)` and reported to extensions as a private window, so
  WebKit runs only extensions with private access there. The private browser accepts only commands on
  tabs in its one space, records no visits, history or zoom, and keeps icons in memory. It shares only the
  app-wide downloads, the default browser check, the ad blocker with its View menu switch, and the
  link settings of Settings > General; both settings stay in the opening library, while sites it allows ads on stay in its
  in-memory store. Its data folder is a temporary folder name that nothing creates. The browser that
  opened it holds it until its window closes, then lets go of its pages, store and library.
- **Web view lifetime.** A page is created on first display, or at once for a link opened in a background
  tab, where its video waits until the tab is picked; Chromium holds it back only for a page it counts as
  hidden (`LCBrowser.startOutOfView`). Only the shown page is in a window; others stay alive, detached,
  until they sleep (`PageSleep`: memory pressure or 30 minutes out of view), which saves their history and
  unloads them where they are.
  Closing a window unloads its pages with their history saved; their rows stay in their spaces.
- **One user content controller per page.** A configuration copy would share its profile's controller,
  so each page, popups included, gets its own (`BrowserProfile.makeUserContentController`). The ad and
  tracker list is then added to or left out of one page as its site changes, as a main-frame navigation
  is allowed and again at its commit, without compiling the list again for each allowed site: WebKit lets
  an exception cancel only rules in its own list.
- **Page content has no native bridge.** WebKit page scripts can reach no script message handler. The
  shell's handlers, added in `BrowserProfile.makeUserContentController`, live in content worlds of their own
  that WebKit pages cannot see or reach: `PageSleep`'s `loonTextInput` (`LoonTextInput`) only tells the tab
  that its page took text input, so that page does not sleep, and `PageMedia`'s `loonMedia` (`LoonMedia`)
  only reports the page's sound and video playback and answers whether to mute its elements. The one thing a page can ask
  Loon for is a passkey: Loon's script in the page answers `navigator.credentials` by an event to a relay in a world of
  its own (`PagePasskeys`), and Loon decides natively, from the engine's own record of the page's address
  ([Passkeys](#passkeys)). In Chromium profiles Loon's
  scripts run in the page's main world instead (see Page engines in [architecture.md](architecture.md)). Typed input only navigates to http(s); pages
  cannot put a `data:` document at the top level, cannot open other apps, and can open windows only from
  a user gesture.
- **Prompts are in-tab and attributed**, refusing is the default, and the address field shows the
  committed URL truthfully, as in the shell's first milestone.

## Compatibility identifiers

The browser was first called CRS, then Crest, then Loom, and is now Loon. Before its first public build
its permanent names became Loon too: the library folder, database, window frame names and bundle
identifier. The first launch of a renamed build moves everything an earlier build kept under the earlier
names, so nothing is lost and no second library or sign-in store is made. Only one writer can open the
library at a time. Loon's only Keychain items are the keys to its passwords, service `Loon Passwords`, one for each
profile ([Passwords](#passwords)); they were never named otherwise.

| Earlier names (Loom, then Crest, then CRS) | Now | How existing data gets there |
|---|---|---|
| Library folder `~/Library/Application Support/Loom`, `…/Crest`, `…/CRS` | `~/Library/Application Support/Loon` | Moved at launch, before the library opens (`LibraryRename` in `Packages/LoonCore`). Only for the default folder, which `--data-dir` may also name; another `--data-dir` folder keeps its name. |
| Database `loom.sqlite`, `crest.sqlite`, `crs.sqlite` (with their `.lock` files) | `loon.sqlite` | Renamed at launch, in the default folder or a `--data-dir` one. |
| Library copies `Backups/loom-…`, `Backups/crest-…`, `Backups/crs-…` | `Backups/loon-…` | Renamed after the database, so the three-copy limits keep counting them. |
| Window frame names `LoomBrowserWindow` and `LoomApp-<node id>`, and the Crest and CRS ones | `LoonBrowserWindow` and `LoonApp-<node id>` | A window with no frame saved under its new name takes the one saved under its newest earlier name, saves it under the new name, then forgets the earlier ones. |
| Bundle identifier `io.github.picturesuo.crs` | `io.github.picturesuo.loon` | `~/Library/WebKit/<id>` (every WebKit profile's cookies, sign-ins and site storage, and extensions' saved data) and `~/Library/HTTPStorages/<id>` are renamed at launch, before any WebKit object exists. Preferences (window frames, the App Icon choice) the new identifier lacks are copied from the earlier domain, which is then removed. The earlier `Caches/<id>` and `Saved Application State/<id>.savedState` are removed last; macOS rebuilds them. |

The library move holds the lock of every earlier database name an earlier build could be holding in the
folder (its own, and `loom.sqlite.lock`, `crest.sqlite.lock` or `crs.sqlite.lock` when that file is there)
throughout, so it waits, as "Another copy of Loon is using this library", while an earlier build has the
library open or is still moving it. Before anything moves it also waits up to five seconds for every running
app under the earlier bundle identifier to quit, then says "An earlier Loon is still open" and moves nothing.
Under those locks it moves the bundle identifier's folders and preferences, then renames the library folder,
then checkpoints the database's write-ahead log into the file and takes it out of WAL mode so the library is
one file, flushes it with `F_FULLFSYNC`, renames it and flushes the folder, renames the copies in `Backups`,
then removes the earlier lock files; the store turns WAL back on when it opens the file. Every step is one
rename on the same volume, or a preference write that leaves the earlier one in place until it is done, so a
crash or power loss leaves each thing under one name and the next launch finishes the move, including a Crest
folder that a Crest build left holding `crs.sqlite`. Profiles, spaces, folders, tabs and their saved history,
settings, zoom levels, each profile's extension folder and every Chromium profile's data are inside the
library folder and move with it.

Libraries found under more than one name, current or earlier (two or more of the folders, two or more
database files in one folder, an earlier database beside `loon.sqlite` or its write-ahead log, or a copy in
`Backups` under both names), are refused with every path named, before anything moves: Loon does not merge,
move or remove any of them, and it opens again once all but one are moved out of the way. The same holds for
website data: when `~/Library/WebKit` or `~/Library/HTTPStorages` holds files under both bundle identifiers,
Loon names both folders and moves nothing. An empty folder under the new identifier is replaced. Running an
earlier build after the move creates a new empty library under its own name, which the next Loon launch
refuses in the same way.

macOS keeps the camera, microphone and folder access answers by bundle identifier and offers no way to carry
them over, so macOS asks for them again once. If macOS still names the earlier identifier as the default web
browser, Loon offers once more to be the default browser, even when that offer had ended.

macOS keeps preferences under the account's own home even for a process given another one
(`CFFIXED_USER_HOME`), while WebKit's folders follow the home it was given. So the app's own identifier moves
only when its home is the account's own: scripts/test.sh's disposable home never moves your preferences.
A copy under another identifier (`<identifier>.<suffix>`, as scripts/background-check.sh makes) moves from
`io.github.picturesuo.crs.<suffix>`, whose preferences no one else uses.

These identifiers keep an earlier spelling:

| Identifier | Why it stays |
|---|---|
| `PRAGMA application_id` `0x43525331` (`"CRS1"`, `Packages/LoonCore`) | The library file format's marker, not a name. Every existing library carries it, so a new value would make Loon refuse them as foreign or accept two values forever. It changes only with a file format that older builds must not open. |
| Arc import ID seed `crest.arc-import.v1` (`ArcImport.stableID` in `Packages/LoonCore`) | The IDs an Arc import gives its space, folders and tabs are hashed from it, and libraries hold those IDs. A repeated import finds what an earlier one added by them, so a new seed would add everything again. |

`PackagedAppTests.testPreRenameLibraryRestoresUnderLoon` opens a library written before the
first rename (as `crs.sqlite`) and `testCrestLibraryRestoresUnderLoon` the same library as
`crest.sqlite`, and both check that Loon shows the same profiles, spaces, tabs and settings from
`loon.sqlite`; `testPackagedAppRefusesLibrariesUnderTwoNamesAndLeavesThemUntouched` checks each
pair of file names is refused byte for byte. `testRenamedBuildKeepsEverythingTheBuildBeforeTheRenameWrote`
runs a copy of the app under an earlier-style identifier on a Loom library, then a copy under the new-style
one, and checks the library, its backup copy, a WebKit cookie and site storage, extension storage, a Chromium
profile's cookie, the window frame and the App Icon choice; `testAStopAfterAnyStepOfTheMoveIsFinishedByTheRenamedBuild`
stops the move after each step and relaunches; `testTheRenamedBuildWaitsForTheEarlierBuildAndRefusesDataUnderBothIdentifiers`
covers a running earlier build and data under both identifiers. `LibraryRenameTests` (core),
`StorageNamesTests` and `IdentifierMoveTests` (shell) cover every earlier name: the moved logged changes,
a stop after each step, a Crest move left unfinished, libraries under two or more names, a library another
copy has open or is moving, backup copies, and window frames.

## Known limitations

- Loon opens web addresses, and Boost links and `.loonboost` files, only. Other local files, `.html` files
  included, are not opened, even though Loon claims HTML documents to be listed as a browser.
- No bookmarks sync: File > Import Bookmarks… reads another browser's exported file once
  ([import.md](import.md#importing-another-browsers-bookmarks)). The archive is reachable through the
  [Library](library.md); Reopen Closed Tab brings back only what was closed since Loon was opened.
- Several windows can show the same space, but a page is shown in one window at a time. When another
  window takes a page, a window that showed its row as selected drops that selection, and clicking the row
  moves the same page back without a reload.
- A window that was in full screen reopens beside it, at its size before full screen, and windows reopen on
  the current macOS desktop (Mission Control space), not the one each was on. Windows from a display no
  longer connected all open centered on the main display, one over another.
- Extension toolbar actions show in browser windows, not in web app windows or little windows. A Chromium page's
  video does not go to the small video window.
- Safe mode counts a launch as failed only when Loon ends within 10 seconds of opening its window without
  quitting normally, so a crash later in a session does not lead to it, and two force quits that soon do.
- WebKit holds camera and location requests until a page is in a visible window, so hidden tests
  drive the shell's permission handling with live frames rather than WebKit's own request path.
- The site panel names the kinds of data a site keeps but not their size: WebKit's public API does not report
  it. Blocking the camera or microphone in the panel does not stop a capture already running.
- Offscreen screenshots approximate the sidebar's material with a flat fill in the window's
  appearance; the layout and controls are real. The tests do not cover foreground focus, privacy
  (TCC) prompts, DRM media or sign-in to real sites.
- Not a production security posture: releases are signed with a self-made certificate and not notarized
  until a Developer ID is set up ([release.md](release.md)), no app sandbox, no update channel, and
  WebKit's own process isolation is whatever the installed macOS provides.
