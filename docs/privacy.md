# Privacy: what Loon connects to on its own

Loon loads the pages you open, as any browser does. This page lists every connection it makes besides
those, and what it keeps on your Mac. It describes the code in this repository; where WebKit, Chromium or
macOS connect on their own behalf, it says so.

## No telemetry, update check or crash upload

Loon has no analytics, usage statistics, accounts or sync. It never checks for, downloads or installs an
update, and it uploads no crash reports. If Loon crashes, macOS writes a report on your Mac and shares it
only as your **Analytics & Improvements** settings say. The ad and tracker lists and the What's New notes
are built into the app, so Loon fetches neither while it runs.

## Connections Loon makes

| When | Where it connects | What it sends |
|---|---|---|
| An HTTPS page you open has no saved icon | The page's own site, from inside the page | Up to two icons the page names there, then `/favicon.ico` |
| An HTTPS page you open names its icon on another HTTPS host | That host | One request for each such icon, at most two per page |
| Once per launch, for each kept tab, web app and favorite whose site has no saved icon | The row's own HTTPS site | Its home page (up to 256 KB) for the icons it names, else `/favicon.ico`; four sites at a time |
| An Arc or bookmarks import adds rows | The same, for the new rows' sites | The same as the launch pass |
| You open a page in a WebKit profile | Safe Browsing (Google and Apple; Tencent in some regions), through WebKit | Information calculated from the page's address, never the address itself |
| You press Return on text that is not an address | The search engine you chose for the window's profile in Settings > General; Google until you choose | What you typed, as a search |
| An extension you added runs | Whatever its granted permissions allow | Whatever the extension's own code sends |

**Site icons.** An icon on the page's own site is fetched by the page itself, under its site's rules and
with no cookies. An icon the page names on another host is fetched by Loon (`SiteIconFetcher`), because a
page usually may not read another site's files. Those requests, and the launch pass's, use an ephemeral
session (`URLSessionConfiguration.ephemeral`) shared with no profile: they send and keep no cookies, use no
saved password or certificate, keep no cache, send no referrer, go only to HTTPS addresses (redirects
included) and stop at 128 KB per icon. A page opened over plain HTTP gets no icon reads at all. In a profile
with an enabled extension allowed to block requests (`declarativeNetRequest` or
`declarativeNetRequestWithHostAccess`), Loon makes none of these requests, so the extension's rules still
apply to every icon read. Loon asks no icon service, such as a favicon proxy, for any site.

**The launch pass** asks each site at most once per launch, only for rows whose site has no icon saved yet.
Other unopened pages and sites you never visited are not contacted. At launch Loon loads only the page each
window shows; other tabs load when you select them.

**Safe Browsing.** Loon turns on WebKit's fraudulent website warning, the same check Safari uses. Apple
describes it in [Safari & Privacy](https://www.apple.com/legal/privacy/data/en/safari/): before a site
opens, information calculated from its address may be sent to Google Safe Browsing and Apple (and, with
the region set to China mainland or Hong Kong, Tencent Safe Browsing); the address itself is never shared,
and Google or Tencent may log your IP address. WebKit and macOS make these requests, not Loon's own code,
and Loon has no setting to turn the warning off.

**Chromium's own requests.** Chromium, the engine a Chromium profile runs on, has services of its own that
reach Google with no page asking: component updates, Safe Browsing, network time, translation, autofill's form
lookups, search features and a connection kept open for the next search. Loon starts Chromium with all of them
off, and with its cast-device search off, so it does not look for devices on your local network. Its address
lookups stay on the DNS servers macOS uses. A Chromium profile therefore has no fraudulent website warning, and
its downloads are not sent to Google for checking. In a hidden check of almost seven minutes, and in the page
tests, a Chromium profile showing a page served on the same Mac contacted no other host. To learn whether IPv6
works, Chromium points a socket at a Google DNS address, which sends nothing.

**Searches.** Text you type in the address field or the launcher goes nowhere until you press Return.
Suggestions and site completion while you type come from your own profile's tabs and visited sites in its
library, and nothing is fetched for them. When what you typed is not an address, Return opens a search for it
with the search engine of the window's profile, and only that engine receives it. Each profile chooses its own
in **Settings > General** (Google, DuckDuckGo, Bing, Brave Search, Ecosia, Kagi, Startpage or Perplexity, or an
https address of your own); one that never chose searches with Google (`https://www.google.com/search?q=…`). A
private window searches with the engine of the profile it was opened from. The `--search-template` launch option
([macos.md](macos.md#build-and-run)) sends every profile's searches to the address it gives instead.

**Extensions** run their own code, including background pages at launch, and can make requests to the
sites the permissions you granted allow. Loon adds extensions only from a folder or ZIP you choose; it has
no extension store and never downloads or updates an extension ([extensions.md](extensions.md)).

**Pages** you open connect wherever they point, as in any browser, with each profile's own cookies and
sign-ins. Ad and tracker blocking, on by default, stops requests named by EasyList and EasyPrivacy in WebKit
profiles; Chromium profiles do not block yet.

## What stays on your Mac

Everything Loon keeps is on your Mac, in the folders [install.md](install.md#remove-loon) lists:

- the library in `~/Library/Application Support/Loon`: profiles, spaces, folders, tabs and their back and
  forward history, archived tabs, History (the pages each profile visited in the last 90 days; History >
  Clear History… removes them), up to 500 visited sites per profile for completion (History > Clear Site
  Suggestions forgets them), site zoom levels, the camera and microphone answers you chose to keep for
  sites (Allow or Block, changed in the site panel that the lock in the address field opens), site icons,
  easels, settings and extension folders. History > Clear Browsing Data… (⇧⌘⌫) clears one profile's History,
  visited sites, archived tabs, cookies, site data and cached files for the last hour, today, today and
  yesterday or all time ([library.md](library.md#clearing-browsing-data));
- up to three copies of the library made before upgrades and three daily ones, in its `Backups` folder. They
  leave out History and site suggestions, so clearing those clears them from the copies too. A deleted
  profile's spaces, tabs, favorites and archived tabs stay in copies made before the deletion until newer
  copies replace them, as do archived tabs deleted in the Library or by Clear Browsing Data;
- each WebKit profile's cookies, sign-ins and site data, kept by WebKit in
  `~/Library/WebKit/io.github.picturesuo.loon`, and each Chromium profile's, kept by Chromium in the library
  folder's `Chromium` folder, one folder for each profile beside what Chromium keeps for all of them. In a
  WebKit profile, the site panel's Clear removes one site's cookies and data, and Clear Browsing Data clears
  the profile's with its cached files; a Chromium profile's go when the profile is deleted;
- your downloads and saved page captures, where you saved them. The File Library's list of downloads,
  captures and screenshots is not kept after Loon quits.

Loon reads another browser's files only when you ask: File > Import from Arc reads Arc's own folder on this
Mac, `~/Library/Application Support/Arc`, File > Import Arc Export File… reads the export file you
choose, and File > Import Bookmarks… reads the bookmarks file you choose ([import.md](import.md)). To offer
the Arc import once, Loon looks only at whether Arc's sidebar file is there. An import sends nothing
anywhere; the rows it adds get their icons as the table above says. It watches the screenshots folder, once macOS has asked you, only to list the
screenshots taken while it runs, and lists no other folder. Other files it reads are ones you choose, such
as an extension or a picture for an easel.

## Checking it yourself

`scripts/background-check.sh --allow-host HOST` runs a hidden copy of the app from a throwaway home and
sends the checked profile's pages and Loon's own icon reads through a proxy that records every connection
and refuses hosts not named ([macos.md](macos.md#hidden-background-check)). For example, with a page served
on this Mac:

```sh
scripts/background-check.sh --allow-host loon-fixture.test --resolve loon-fixture.test=127.0.0.1 \
  macOS/.build/app/Loon.app /tmp/receipt.json -- http://loon-fixture.test:8000/
```

It prints each tunnel it opened and each host it refused; opening that page records one tunnel, to the
page's own host. Connections that macOS and WebKit's helper processes make for themselves, such as Safe
Browsing, do not pass through the proxy, and a hidden check does not run the launch icon pass; the browser
tests cover that pass (`FavoriteIconTests`). The proxy covers WebKit profiles only: a Chromium profile's pages
do not go through it.
