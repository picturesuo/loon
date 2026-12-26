# Loon

Loon is a macOS browser that keeps tabs in a vertical sidebar. Group pages into spaces and folders,
keep favorites within reach, or bring your sidebar over from Arc. Each profile runs on WebKit or Chromium.

[Download Loon for Mac](https://github.com/picturesuo/loon/releases/latest) · [Visit the Loon site](https://loonbrowser.com/) · [Installation guide](docs/install.md)

![Loon’s tab sidebar beside an open page](site/clip-tabs.jpg)

Loon is not affiliated with Arc or The Browser Company.

## What works today

- **Browsing**: `WKWebView` tabs, an address field that takes URLs or searches, with each profile's
  search engine chosen in Settings > General (Google, DuckDuckGo, Bing, Brave Search, Ecosia, Kagi,
  Startpage, Perplexity or an https address of your own), back/forward/reload, find in page (⌘F), popups, downloads with quarantine, in-tab permission
  and dialog prompts, error and crash recovery views.
- **Chromium profiles**: File > Profiles > New Profile can run a profile's pages on Chromium, the engine
  Chrome uses, instead of WebKit. Its pages share the sidebar, windows, split views and launcher, with their
  own cookies and site data. Peek, link gestures and sidebar sound and camera controls work on Chromium.
  Ad and tracker blocking, H.264, AAC and DRM playback are not available there; see the
  [Chromium profile guide](docs/macos.md#using-loon) for other differences.
- **Organization**: profiles (each with its own sign-ins, site data and extensions), spaces,
  favorites, kept tabs and nested folders that survive closing and are the same in every space of a profile,
  and temporary tabs that archive, idle or all at once with Clear (undoable for ten seconds). Drag tabs and folders anywhere in the sidebar, open tabs onto another
  space, or either into another window; the page keeps running without a reload. Every drag has a menu
  and keyboard equivalent.
- **Recent tabs** (⌃⇥): a tap goes back to the tab shown before; holding ⌃ shows up to nine recent tabs as
  pictures of their pages, to pick from without a reload ([docs/macos.md](docs/macos.md#keyboard)).
- **Launcher** (⌘T or ⇧⌘A) to jump to any space, folder, tab or web app in the profile, run a command
  (extensions, space settings, library, split view), or open a typed address or search the web, with the
  search engine's suggestions as you type (Settings > Privacy turns them off).
- **Spaces**: swipe left or right over the sidebar to switch, or push a mouse's horizontal wheel (or
  Shift and an ordinary one). Drag the gap beside the page to resize it; every space shows the same width
  and compact mode, and has its own name, icon and color. The sidebar look, Neutral or Tinted Glass with
  one strength, is one setting for every space; Tinted Glass draws each space in its own color.
- **Favorite icons**: a visited site can supply its own artwork, from any HTTPS host the page names,
  fetched without cookies. In a profile with an enabled extension allowed to block requests
  (`declarativeNetRequest` or `declarativeNetRequestWithHostAccess`), only artwork on the page's own
  site is read, so its blocking rules still apply. A site without artwork of its own shows one kept for
  a parent site (a sign-in page on `accounts.example.com` shows `example.com`'s) until its own arrives,
  or its initial when there is none. Loon keeps artwork in the profile, also for closed sites the launcher
  suggests, and asks no icon service. Once per
  launch it fetches, without cookies and four sites at a time, the icon each kept tab and favorite with
  none declares on its home page, or its `/favicon.ico`, and does the same for rows an Arc or bookmarks
  import adds.
- **Boosts**: click the Boost button at the end of the address on a WebKit page to restyle a site from a
  small panel over the page: a tint, a font, text size and letter case, Zap to hide parts of the page, your
  own CSS under Code, and Reset to put the page back. It changes as you go. Manage your library's Boosts in
  Settings > Boosts, where six ready-made Boosts for sites such as YouTube and Hacker News wait off until you
  turn one on. Share a Boost as a `.loonboost` file or a `loon://boost` link; opening one shows everything it
  changes before you add it, and Loon refuses one that could load anything.
- **Ad and tracker blocking**, on from the start: requests named by EasyList and EasyPrivacy are blocked in every
  WebKit profile (Chromium profiles do not block yet), with View > Block Ads and Trackers to turn it off and
  Allow Ads in the site panel to let one site's ads load.
  The lists are built into the app; Loon fetches nothing while it runs.
- **Peek**: a link to another site from a favorite or kept tab, or any ⇧-click, opens over the page;
  open it as a tab or beside the page in a split view, or close it with Escape.
- **Web apps** in their own windows, kept in the sidebar.
- **Split view**: two, three or four pages of a space together in one window (Tabs > Split With Open Tab or
  Open in Split View), each page still running.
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
  drop them when they close. A file you download there stays, marked as from the web without its address.
- **Sound, camera and microphone** in the sidebar: a row shows a speaker, which mutes its page, only while
  the page plays sound, and a page using the camera or microphone shows it there.
- **Site completion**: typing the start of a site the profile visited completes it in the address field and
  the launcher, from the profile's own visited sites; nothing is fetched for it.
- **Page zoom** from 30% to 500%, remembered per site in each profile. A page that is too wide for the room
  beside the sidebar shrinks to fit, down to 75%.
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
  bookmarks file that browser exports into the profile's kept tabs, folders and all, after a preview. See
  [docs/import.md](docs/import.md#importing-another-browsers-bookmarks).
- **Extensions** from a folder or ZIP you choose, with explicit permission grants, toolbar
  actions and popups.
- **App icon**: a loon that follows the seasons (Spring, Summer, Autumn, Winter) while Loon runs, or any of
  eight loons pinned from Loon > App Icon. Finder shows Beanie. See [docs/macos.md](docs/macos.md#app-icon).
- Everything is saved as it changes and restored after a quit or crash. Loon copies the library before an
  upgrade changes its format and once a day, keeping each library's three newest of each in a `Backups` folder beside it.
  If two launches in a row crash while restoring, or Shift is held at launch, Loon opens in safe mode: tabs
  load only when clicked and extensions wait, so the tab or extension at fault can be closed or turned off first.
  A library that is missing or cannot be opened says why and offers a way out: any copy that still loads, a new
  library with the old file kept, or the copy of Loon already running.

```sh
scripts/run-macos.sh          # build Loon.app and open it
scripts/test.sh --package-path macOS --skip PackagedAppTests   # tests with a disposable home, keeping receipts
scripts/release-macos.sh      # a release: disk image, ZIP, checksums, symbols, notes and Homebrew cask
```

See the [GitHub workflow](.github/workflows/ci.yml) for hosted checks and
[Testing Loon](docs/macos.md#tests) for the local checks.

Requires macOS 15.4 or later on an Apple silicon Mac: the packaged app is built for `arm64` only, not as a
universal binary, so it does not run on Intel Macs. See [docs/macos.md](docs/macos.md) for how to use it, the
hidden background-check mode, what the tests prove and the current limitations,
[docs/core.md](docs/core.md) for the organization model and its persistence,
[docs/command-bar.md](docs/command-bar.md) for the command bar, and
[docs/extensions.md](docs/extensions.md) for the extension host. Loon signs releases with its own certificate;
[docs/release.md](docs/release.md) describes how a release is made and
what it needs before macOS opens it from a download.

Signed releases with Sparkle check GitHub daily, verify and download updates in the background and apply
those updates when you quit. Reopen Loon to use the new version. Turn this off in **Settings > General**
or check manually with **Loon > Check for Updates…**. Older copies need one more manual update.

To install, update or completely remove Loon, see [docs/install.md](docs/install.md).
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
