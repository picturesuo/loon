# Loon

Loon is a browser for macOS built on the system WebKit, with
a calm vertical-tab sidebar organized into spaces, nested folders, kept tabs and favorites, plus
web apps in their own windows and WebExtensions.

Loon is not affiliated with Arc or The Browser Company.

## What works today

- **Browsing**: `WKWebView` tabs, an address field that takes URLs or searches, with each profile's
  search engine chosen in Settings > General (Google, DuckDuckGo, Bing, Brave Search, Ecosia, Kagi,
  Startpage, Perplexity or an https address of your own), back/forward/reload, find in page (⌘F), popups, downloads with quarantine, in-tab permission
  and dialog prompts, error and crash recovery views.
- **Chromium profiles**: File > Profiles > New Profile can run a profile's pages on Chromium, the engine
  Chrome uses, instead of WebKit. Its pages share the sidebar, windows, split views and launcher, with their
  own cookies and site data; extensions, ad and tracker blocking, Peek, some link gestures, the sidebar's sound
  and camera controls and H.264 or DRM video are not there yet ([docs/macos.md](docs/macos.md#using-loon)).
- **Organization**: profiles (each with its own sign-ins, site data and extensions), spaces,
  favorites shared across a profile's spaces, kept tabs and nested folders that survive closing,
  and temporary tabs that archive, idle or all at once with Clear (undoable for ten seconds). Drag tabs and folders anywhere in the sidebar, onto another
  space or into another window; the page keeps running without a reload. Every drag has a menu
  and keyboard equivalent.
- **Recent tabs** (⌃⇥): a tap goes back to the tab shown before; holding ⌃ shows up to nine recent tabs as
  pictures of their pages, to pick from without a reload ([docs/macos.md](docs/macos.md#keyboard)).
- **Launcher** (⌘T or ⇧⌘A) to jump to any space, folder, tab or web app in the profile, run a command
  (extensions, space settings, library, split view), or open a typed address or search the web.
- **Spaces**: swipe left or right over tabs or favorites to switch. Drag the sidebar divider to
  resize it; each space remembers its width, along with its name, icon, accent and compact mode. The
  sidebar look, Neutral or Tinted Glass with one hue and strength, is one setting for every space.
- **Favorite icons**: a visited site can supply its own artwork, from any HTTPS host the page names,
  fetched without cookies. In a profile with an enabled extension allowed to block requests
  (`declarativeNetRequest` or `declarativeNetRequestWithHostAccess`), only artwork on the page's own
  site is read, so its blocking rules still apply. A site without artwork of its own shows one kept for
  a parent site (a sign-in page on `accounts.example.com` shows `example.com`'s) until its own arrives,
  or its initial when there is none. Loon keeps artwork in the profile and asks no icon service. Once per
  launch it fetches, without cookies and four sites at a time, the icon each kept tab and favorite with
  none declares on its home page, or its `/favicon.ico`, and does the same for rows an Arc or bookmarks
  import adds.
- **Ad and tracker blocking**, on from the start: requests named by EasyList and EasyPrivacy are blocked in every
  WebKit profile (Chromium profiles do not block yet), with View > Block Ads and Trackers to turn it off and
  Allow Ads on This Site in the address field's menu or its site panel.
  The lists are built into the app; Loon fetches nothing while it runs.
- **Peek**: a link to another site from a favorite or kept tab, or any ⇧-click, opens over the page;
  open it as a tab or beside the page in a split view, or close it with Escape.
- **Web apps** in their own windows, kept in the sidebar.
- **Split view**: two, three or four pages of a space together in one window (Tabs > Split With Open Tab or
  Open in Split View), each page still running.
- **Easels**: kept canvases in the sidebar for notes, pictures and snapshots of open tabs (File > New Easel).
- **Sleeping tabs**: a page out of view for 30 minutes, or under memory pressure, saves its history and
  unloads; its row stays, and selecting it loads the page again. A page on screen, playing sound or typed
  into does not sleep.
- **Archive in the Library**: closed and cleared tabs go to the archive, and History > Show Library (⇧⌘L)
  lists them with search and restores or deletes them. The Library's Files half shows this session's downloads,
  page captures and screenshots.
- **History**: History > Show History (⌘Y) lists the pages each profile visited in the last 90 days by day,
  with search; History > Clear History… removes them. History > Clear Browsing Data… (⇧⌘⌫) clears a profile's
  History, cookies and site data, cached files, archived tabs or site suggestions for a time range.
- **Private windows** (File > New Private Window, ⇧⌘N) keep cookies, site data and tabs only in memory and
  leave nothing behind when they close.
- **Sound, camera and microphone** in the sidebar: a row whose page makes sound shows a speaker that mutes it,
  and a page using the camera or microphone shows it there (WebKit profiles only).
- **Site completion**: typing the start of a site the profile visited completes it in the address field and
  the launcher, from the profile's own visited sites; nothing is fetched while you type.
- **Page zoom** from 30% to 500%, remembered per site in each profile.
- **Site panel**: the address field's site controls (or its lock) open Arc's site controls: Share, Capture
  Page, Copy Link as Markdown and Print, the window's extension buttons, and the site's zoom, Allow Ads, Camera
  and Microphone as Ask, Allow or Block kept per site in each profile, and the kinds of data the profile keeps
  for the site, with Clear.
- **Print, Share, Copy Link as Markdown and Duplicate Tab** for the focused page, from the File, Edit and Tabs
  menus.
- **Little windows**: a link another app hands to Loon opens in a small window with no sidebar, and Open in
  moves its page into a space.
- **Default browser**: Loon > Make Loon the Default Browser… (and a one-time sidebar offer) asks macOS to open
  links from other apps in Loon; macOS confirms first. `scripts/build-macos.sh --install` copies the build to
  `/Applications/Loon.app` so the choice survives rebuilds. See [docs/macos.md](docs/macos.md#default-browser).
- **Import from Arc**: one click (File > Import from Arc, the launcher, or the sidebar's offer) brings
  Arc's profiles, spaces, favorites, pinned tabs and folders, Today tabs, split views, archived tabs,
  visited sites and, after one macOS Keychain prompt, website sign-ins except Google's over from Arc's own
  folder on this Mac, then offers Undo for 30 seconds, and offers each Arc profile's extensions, which
  arrive turned off with nothing allowed. File > Import
  Arc Export File… still reads the links in the file Arc saves with Export Data. See
  [docs/import.md](docs/import.md).
- **Import bookmarks** from Chrome, Brave, Edge, Vivaldi, Safari or Firefox: File > Import Bookmarks… reads the
  bookmarks file that browser exports into a "Bookmarks" space, folders and all, after a preview. See
  [docs/import.md](docs/import.md#importing-another-browsers-bookmarks).
- **Extensions** from a folder or ZIP you choose, with explicit permission grants, toolbar
  actions and popups.
- **App icon**: a loon that follows the seasons (Spring, Summer, Autumn, Winter) while Loon runs, or any of
  eight loons pinned from Loon > App Icon. Finder shows Beanie. See [docs/macos.md](docs/macos.md#app-icon).
- Everything is saved as it changes and restored after a quit or crash. Loon copies the library before an
  upgrade changes its format and once a day, keeping the three newest of each in a `Backups` folder beside it.
  If two launches in a row crash while restoring, or Shift is held at launch, Loon opens in safe mode: tabs
  load only when clicked and extensions wait, so the tab or extension at fault can be closed or turned off first.
  A library that cannot be opened says why and offers a way out: a new library with the damaged file kept,
  the last backup, or the copy of Loon already running.

```sh
scripts/run-macos.sh          # build Loon.app and open it
scripts/test.sh --package-path macOS   # swift test with a disposable home, keeping receipts
scripts/release-macos.sh      # a release: disk image, ZIP, checksums, symbols, notes and Homebrew cask
```

There is no hosted CI; [docs/macos.md](docs/macos.md#tests) lists the local checks.

Requires macOS 15.4 or later on an Apple silicon Mac: the packaged app is built for `arm64` only, not as a
universal binary, so it does not run on Intel Macs. See [docs/macos.md](docs/macos.md) for how to use it, the
hidden background-check mode, what the tests prove and the current limitations,
[docs/core.md](docs/core.md) for the organization model and its persistence,
[docs/command-bar.md](docs/command-bar.md) for the command bar, and
[docs/extensions.md](docs/extensions.md) for the extension host. Loon is an early, locally
signed build, not a released browser; [docs/release.md](docs/release.md) describes how a release is made and
what it needs before macOS opens it from a download.

To install, update or completely remove Loon, see [docs/install.md](docs/install.md). Once a release is out,
`brew install --cask picturesuo/tap/loon` installs it. Every connection Loon
makes on its own, and what it keeps on your Mac, is in [docs/privacy.md](docs/privacy.md).

## License

Loon's source code is licensed under the [Mozilla Public License 2.0](LICENSE). The Loon name and
its app icons (`macOS/App/Icons`) are not covered by that license.

The ad and tracker blocker is made from EasyList and EasyPrivacy by the EasyList authors
(<https://easylist.to/>), used under the Creative Commons Attribution-ShareAlike 3.0 Unported license; the
copies in `macOS/App/FilterLists` and the list converted from them are under that license, not the Mozilla
Public License. See `macOS/App/FilterLists/NOTICE.txt`.

## Contributing

Contributions are licensed under the same license, and each commit in a contribution must be
signed off under the Developer Certificate of Origin; see [CONTRIBUTING.md](CONTRIBUTING.md).

## Studio and authors

Loon by Good Company Company. Historical contributors and attribution are recorded in [AUTHORS](AUTHORS).
