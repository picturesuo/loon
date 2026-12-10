# Loon

Loon is a browser for macOS built on the system WebKit, with
a calm vertical-tab sidebar organized into spaces, nested folders, kept tabs and favorites, plus
web apps in their own windows and WebExtensions.

## What works today

- **Browsing**: `WKWebView` tabs, an address field that takes URLs or searches,
  back/forward/reload, find in page (⌘F), popups, downloads with quarantine, in-tab permission
  and dialog prompts, error and crash recovery views.
- **Organization**: profiles (each with its own sign-ins, site data and extensions), spaces,
  favorites shared across a profile's spaces, kept tabs and nested folders that survive closing,
  and temporary tabs that archive, idle or all at once with Clear (undoable for ten seconds). Drag tabs and folders anywhere in the sidebar, onto another
  space or into another window; the page keeps running without a reload. Every drag has a menu
  and keyboard equivalent.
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
  none declares on its home page, or its `/favicon.ico`, and does the same for rows an Arc import adds.
- **Ad and tracker blocking**, on from the start: requests named by EasyList and EasyPrivacy are blocked in every
  profile, with View > Block Ads and Trackers to turn it off and Allow Ads on This Site in the address field's menu.
  The lists are built into the app; Loon fetches nothing while it runs.
- **Peek**: a link to another site from a favorite or kept tab, or any ⇧-click, opens over the page;
  open it as a tab or beside the page in a split view, or close it with Escape.
- **Web apps** in their own windows, kept in the sidebar.
- **Default browser**: Loon > Make Loon the Default Browser… (and a one-time sidebar offer) asks macOS to open
  links from other apps in Loon; macOS confirms first. `scripts/build-macos.sh --install` copies the build to
  `/Applications/Loon.app` so the choice survives rebuilds. See [docs/macos.md](docs/macos.md#default-browser).
- **Import from Arc**: one click (File > Import from Arc, the launcher, or the sidebar's offer) brings
  Arc's profiles, spaces, favorites, pinned tabs and folders, Today tabs, split views, archived tabs and
  visited sites over from Arc's own folder on this Mac, then offers Undo for 30 seconds, and offers
  each Arc profile's extensions, which arrive turned off with nothing allowed. File > Import
  Arc Export File… still reads the links in the file Arc saves with Export Data. See
  [docs/import.md](docs/import.md).
- **Extensions** from a folder or ZIP you choose, with explicit permission grants, toolbar
  actions and popups.
- Everything is saved as it changes and restored after a quit or crash. Loon copies the library before an
  upgrade changes its format and once a day, keeping the three newest of each in a `Backups` folder beside it.

```sh
scripts/run-macos.sh          # build Loon.app and open it
scripts/test.sh --package-path macOS   # swift test with a disposable home, keeping receipts
scripts/release-macos.sh      # a release: disk image, ZIP, checksums, symbols and notes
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

## License

Loon's source code is licensed under the [Mozilla Public License 2.0](LICENSE). The Loon name and
its provisional loon app icon (`macOS/App/AppIcon.png`) are not covered by that license.

The ad and tracker blocker is made from EasyList and EasyPrivacy by the EasyList authors
(<https://easylist.to/>), used under the Creative Commons Attribution-ShareAlike 3.0 Unported license; the
copies in `macOS/App/FilterLists` and the list converted from them are under that license, not the Mozilla
Public License. See `macOS/App/FilterLists/NOTICE.txt`.

## Contributing

Contributions are licensed under the same license, and each commit in a contribution must be
signed off under the Developer Certificate of Origin; see [CONTRIBUTING.md](CONTRIBUTING.md).

## Studio and authors

Loon by Good Company Company. Historical contributors and attribution are recorded in [AUTHORS](AUTHORS).
