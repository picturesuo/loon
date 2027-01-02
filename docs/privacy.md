# Privacy: what Loon connects to on its own

Loon loads the pages you open, as any browser does. This page lists every connection it makes besides
those, and what it keeps on your Mac. It describes the code in this repository; where WebKit, Chromium or
macOS connect on their own behalf, it says so.

## No telemetry or crash upload

Loon has no analytics, usage statistics or sync. Browsing needs no account; the only one is for sending feedback and bug reports, and only if you send one ([below](#feedback-and-bug-reports)). It uploads no crash reports. The one message about Loon it can fill in for you, after an Arc
import, is one you read and send yourself ([below](#how-did-it-go-after-an-arc-import)). If Loon crashes,
macOS writes a report on your Mac and shares it only as your **Analytics & Improvements** settings say. The ad and tracker lists and the What's New notes
are built into the app. The update feed also includes the next release’s notes.

## Connections Loon makes

| When | Where it connects | What it sends |
|---|---|---|
| Daily in a signed release, or when you choose **Loon > Check for Updates…** | GitHub Releases and its download hosts | Requests for the signed feed and, for a new version, the ZIP. GitHub sees your IP address and a user agent identifying Loon and Sparkle. |
| An HTTPS page you open has no saved icon | The page's own site, from inside the page | Up to two icons the page names there, then `/favicon.ico` |
| An HTTPS page you open names its icon on another HTTPS host | That host | One request for each such icon, at most two per page |
| Once per launch, for each kept tab, web app and favorite whose site has no saved icon | The row's own HTTPS site | Its home page (up to 256 KB) for the icons it names, else `/favicon.ico`; for calendar.google.com, whose home page and `/favicon.ico` give no icon without cookies, also an icon address Loon names on that site; four sites at a time |
| You leave the welcome's first step without an import on a new library (Start fresh, Continue or closing it) | mail.google.com, calendar.google.com, drive.google.com, www.youtube.com, open.spotify.com and www.wikipedia.org, the starter favorites' sites | The same as the launch pass, once, at once |
| An Arc or bookmarks import adds rows | The same, for the new rows' sites | The same as the launch pass |
| You open a page in a WebKit profile | Safe Browsing (Google and Apple; Tencent in some regions), through WebKit | Information calculated from the page's address, never the address itself |
| You press Return on text that is not an address | The search engine you chose for the window's profile in Settings > General; Google until you choose | What you typed, as a search |
| You type text that is not an address in the launcher, with Settings > Privacy > Show search suggestions on (the default) | That same engine's suggestion address, over https | What you have typed so far, once for each change, to get searches to suggest |
| You finish signing in to a site with your password, with Settings > Privacy > Offer Touch ID after sign-in on (the default) and no Loon passkey for that site | The site you signed in to, over https: the address that took the password, then its main domain | A request for the public file `/.well-known/passkey-endpoints`, which names the site's passkey page |
| An extension you added runs | Whatever its granted permissions allow | Whatever the extension's own code sends |
| You press Send in **Help > Send Feedback…** or **Report a Bug…** | `board.loonbrowser.com` | Your email address; the first time, a request for a code and then the code; then your account's key with your words, whether it is a bug, an idea or other, and the lines you left ticked ([below](#feedback-and-bug-reports)) |
| You press Delete in the window's **Delete My Account…** | `board.loonbrowser.com` | Your email address and your account's key, to delete the account |

**Updates.** Turn off **Update Loon automatically** in **Settings > General** to stop scheduled checks and
downloads. You can still check manually. Sparkle verifies the feed and ZIP using the update key built into
Loon. System profiling is off. Loon sends no browsing history, profile or tab contents with these requests.
Source builds, tests and hidden background checks do not start the updater.

**Site icons.** An icon on the page's own site is fetched by the page itself, under its site's rules and
with no cookies. An icon the page names on another host is fetched by Loon (`SiteIconFetcher`), because a
page usually may not read another site's files. Those requests, and the launch pass's, use an ephemeral
session (`URLSessionConfiguration.ephemeral`) shared with no profile: they send and keep no cookies, use no
saved password or certificate, keep no cache, send no referrer, go only to HTTPS addresses (redirects
included) and stop at 128 KB per icon. A page opened over plain HTTP gets no icon reads at all. In a profile
with an enabled extension allowed to block requests (`declarativeNetRequest` or
`declarativeNetRequestWithHostAccess`), Loon makes none of these requests, so the extension's rules still
apply to every icon read. Loon asks no icon service, such as a favicon proxy, for any site.

**The Touch ID offer.** After you sign in to a site, Loon can offer Touch ID there
([macos.md](macos.md#passkeys)). For the offer, the page tells Loon that a password field was typed in, never what
was typed; a sign-in you then save is [below](#what-stays-on-your-mac). Loon
then asks that site for one public file, unless it already knows the site's passkey page, as it does for Google, GitHub
and Microsoft accounts. The request is made the way icon requests are: no cookies, no saved password, nothing kept.
Loon follows the site's own redirects, so another host the site names can see the request, as PayPal's does for its own
file host. It is asked in profiles with a blocking extension too. Nothing is asked in private windows, for a site that
was offered before, on a Mac without Touch ID ready to use, or with the switch off. Loon opens the page the file names
only when you press **Set Up**, and only if it is an https page of the same site.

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

**Searches.** Text you type in the address field goes nowhere until you press Return. Its suggestions, and
site completion in it and in the launcher, come from your own profile's tabs, visited sites and the pages in its
History you visited at least three times, and nothing is fetched for them. Search result pages, sign-in pages,
addresses carrying a code, token or session, and private windows are never suggested. In the launcher, while what you type is a search and not an
address, Loon asks the profile's search engine for searches to suggest, as Arc does, sending what you have
typed so far each time it changes ([command-bar.md](command-bar.md#search-suggestions)). The request goes
over https to the engine's suggestion address (for Google, `https://www.google.com/complete/search?…`) from
an ephemeral session shared with no profile: no cookies sent or kept, no saved password or certificate, no
cache, no redirect followed. An address you type, and anything typed with **Settings > Privacy > Show search
suggestions** off, is never sent; Perplexity, a custom search address and `--search-template` name no
suggestion address, so nothing is sent for them. When what you typed is not an address, Return opens a search for it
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

## How Did It Go? after an Arc import

The summary after File > Import from Arc offers one optional button, **How Did It Go?**. Pressing it opens
a window showing a message Loon fills in. The message holds exactly three things:

- the summary's counts: how many profiles, spaces, favorites, tabs, folders and archived tabs came over,
  how many items were already in Loon and how many were skipped, with no space, tab, profile or site
  name and no address;
- which reason brought you, as you pick it: A, keeping a project intact; B, picking up where you left
  off; C, being able to export again; something else; or not picked;
- whether you asked for one reminder in 7 days asking whether you still use Loon (the box starts
  unticked).

A last line says Loon filled the message in and sent nothing.

It holds no identifier: no name, email or account, no Loon version, Mac model or system version, and no
device, install or tracking ID. Loon sends nothing. **Copy Message** puts the message on your clipboard,
for you to paste and send where you choose; **Open in Mail** opens it in your own mail app, addressed to
support@loonbrowser.com, where you can change it and must press Send yourself. Whoever receives it sees
what you sent and the address you sent it from. Cancel, or closing the window, hands nothing over and
keeps nothing.

If you tick the reminder and then copy or open the message, Loon keeps one date, 7 days on, in its library
on your Mac (and so in the library's backup copies), and nothing else about the move. The first window
opened after that date, if its sidebar shows no other notice, asks once whether you still use Loon, with
**Yes** and **No**; Loon forgets the date as it asks, so it never asks again. Yes or No opens a one-line
message ("Still using Loon a week after moving from Arc: yes", or no) in your mail app, addressed the
same way, which you send yourself. The reminder is a notice inside Loon: no macOS notification, nothing
running while Loon is closed, and nothing sent when it shows.

## Feedback and bug reports

**Help > Send Feedback…** and **Help > Report a Bug…** open one window. The first time, you type your email address and
Loon's service at `board.loonbrowser.com` emails you a 6-digit code, through
[Resend](https://resend.com/legal/privacy-policy), which keeps each email it sends, your address and the code included,
for 30 days, also after you delete your account. Typing the code proves the address is yours. That makes your Loon account: your address, kept by the service with a one-way code of a random key, and the key
itself in Loon's library on your Mac, so next time needs no code. There is no password. Proving the same address on
another Mac gives that Mac a new key, and the first one asks for a code again.

A report holds your words, its kind, and only the lines you leave ticked, each shown in full before you send: Loon's
version, your macOS version, your Mac's model, the window's engine, and, unticked until you tick them, the
address of the page you are on and a picture of the window. The picture shows the window as it is, so it shows the
names of the tabs in its sidebar and every page in a split; you can open it larger before you send. Apart from what the
picture shows, Loon never sends your History, other pages or passwords. Loon sends these requests with no cookies and with fixed `User-Agent` and `Accept-Language` headers, so they
say nothing about Loon or your Mac beyond the lines you leave ticked.

The service emails the report to the Loon maker's Gmail with your address to reply to, and keeps no copy. Answers come
from support@loonbrowser.com.

What is kept: in a database in the Loon maker's Cloudflare account, your address, the key's one-way code and the day you
joined. No name, IP address or browser. From the moment you press Send the first time, your address is kept beside its
code, and the code only as a one-way code. A code is deleted once used or after 15 minutes, within a minute after; with
it goes the address, unless you made an account. To limit abuse, codes made from your network address and from your
email address are kept until the day ends (UTC), then deleted within a minute, as for board votes. Cloudflare sees your
IP address as the request passes. The service logs no requests.

Delete My Account in the window deletes your address and key at once, at the service and in Loon's library. Loon's
backup copies of the library never hold them. For 7 days after that Cloudflare can still
restore the database to an earlier moment. Reports you sent stay in the maker's Gmail until you ask
support@loonbrowser.com to delete them.

## What stays on your Mac

Everything Loon keeps is on your Mac, apart from the feedback account its service keeps if you
[made one](#feedback-and-bug-reports). It is in the folders [install.md](install.md#remove-loon) lists, and the keys to its
passwords are in your login Keychain:

- the library in `~/Library/Application Support/Loon`: profiles, spaces, folders, tabs and their back and
  forward history, archived tabs, History (the pages each profile visited in the last 90 days; History >
  Clear Browsing Data… and the History window's Clear History… remove them; the address field and launcher suggest
  the pages among them you visited often; clearing Site suggestions stops suggesting the pages visited before it,
  without deleting them), up to 500 visited sites per
  profile for completion, with their icons (History > Clear Browsing Data… with Site suggestions ticked forgets
  them and deletes the icons of sites no tab, favorite or app names), site zoom levels, the camera and microphone answers you chose to keep for
  sites (Allow or Block, changed in the site panel that the lock in the address field opens), site icons,
  easels made in earlier builds, settings, extension folders, the email address and key of your feedback account if you
  [made one](#feedback-and-bug-reports) and, only if you asked for it, the date of the one reminder
  after an Arc import. History > Clear Browsing Data… (⇧⌘⌫) clears one profile's History,
  visited sites, archived tabs, cookies, site data and cached files for the last hour, today, today and
  yesterday or all time ([library.md](library.md#clearing-browsing-data));
- the passkeys Loon made for sites, in each profile's folder in the library: the site, the site's own ID and name for
  the account, the date and the key, sealed by this Mac's Secure Enclave so that no other Mac can use it. Loon never
  sends them anywhere; a site gets its passkey's public half and a signature each time you confirm with Touch ID or
  your Mac's password. The file is closed to other user accounts, not to other programs running as you: one could copy
  it and ask for your finger itself, and macOS's box would then name that program instead of Loon. Clear Browsing Data
  keeps passkeys; Settings > Privacy deletes one, and deleting a profile deletes its own. The same file lists the
  sites where Loon offered Touch ID, so it asks once; Clear Browsing Data keeps that list too;
- the passwords you chose to save, or brought from Arc ([macos.md](macos.md#passwords)), in one file in each profile's folder in the
  library, `Passwords.sealed`: each login's address, user name, password and dates, and the sites you answered
  **Never**, all sealed with AES-256-GCM. Its key is one item for each profile in your login Keychain,
  named Loon Passwords, which Loon makes the first time it saves a password there; the passwords themselves never
  go in the Keychain. Loon reads the key without asking you, as Arc did, so a password fills as its page loads.
  Each Loon update is a new build to macOS, so the first time an update reads the key macOS asks once for your
  Mac's password; **Always Allow** keeps it from asking again until the next update. Any other program running as
  you could copy the file, but only reads the key once you give your Mac's password in macOS's box that names it. Loon never sends a password anywhere but to the page it fills, and fills only an https page
  (or `localhost`) on the site it was saved for. Private windows fill from the profile they were opened from and
  save nothing. Clear Browsing Data keeps passwords; Settings > Passwords deletes one, and deleting a profile
  deletes its file and its Keychain item. They are not in `Backups`;
- up to three copies of each library made before upgrades and three daily ones, in its `Backups` folder. They
  leave out History, site suggestions, the tabs' back and forward history and your feedback account, so clearing the
  first two, or Delete My Account, clears them from the copies too. A deleted
  profile's spaces, tabs, favorites and archived tabs stay in copies made before the deletion until newer
  copies replace them, as do archived tabs deleted in the Library or by Clear Browsing Data. A library you
  replaced, and its copies, stay until you delete them;
- each WebKit profile's cookies, sign-ins and site data, kept by WebKit in
  `~/Library/WebKit/io.github.picturesuo.loon`, and each Chromium profile's, kept by Chromium in the library
  folder's `Chromium` folder, one folder for each profile beside what Chromium keeps for all of them. In a
  WebKit profile, the site panel's Clear removes one site's cookies and data, and Clear Browsing Data clears
  the profile's with its cached files; a Chromium profile's go when the profile is deleted. Quitting Loon does not
  sign you out: in a WebKit profile, a cookie its site meant to last until the browser quits is kept for 30 days from
  the quit, so on a Mac others use, sign out of the site itself or clear its data. A site can still end a sign-in
  sooner. Such cookies are still lost in a crash or a force quit, in a Chromium profile, and when a site limits one
  to the page it is embedded in (`Partitioned`);
- the update switch and last check time in Loon’s preferences, and downloaded updates in
  `~/Library/Caches/io.github.picturesuo.loon` while Sparkle prepares them;
- your downloads and page captures. macOS keeps a mark on each downloaded file and a record of its own, with the
  file's address and its page's. For a file downloaded in a private window both only say that Loon got it from
  the web, with neither address. Capture Page writes to the screenshot folder, normally the Desktop. The File Library's list of downloads,
  captures and screenshots is not kept after Loon quits.

**What you type into a page's form is not saved in the library or its copies**, a password included, whether or
not you sent the form. A password you press **Save** for goes only to the sealed file above. A tab's saved back and forward history holds each page's address, title, scroll position
and zoom. So after a restart a page that answered a sent form is opened again by its address, and nothing is sent
twice. Three things to know:

- A form that puts its fields in the page's address, as most searches do, leaves them there, in the tab's
  history, in History and in anything else that keeps the address.
- Earlier builds did save such text, passwords included, and copied it into `Backups`. The first start of this
  version takes it out of the library and empties the space it took in the file, and shortly after that start
  Loon writes the old copies again without their tabs' back and forward history. Profiles, spaces, folders, tabs
  and archived tabs stay as they were. A saved history Loon cannot read is dropped, and its tab keeps its address.
- That does not reach a file Loon set aside because it could not open it (`loon-damaged-…`, `loon-newer-…` or
  `loon-older-…` beside the library), a library Loon may only read, or copies made by Time Machine or by you.
  Delete those yourself if they matter. A solid-state drive can also keep old bytes for a while where no app can reach them.

Loon reads another browser's files only when you ask: File > Import from Arc reads Arc's own folder on this
Mac, `~/Library/Application Support/Arc`, as does Settings > Passwords > Bring from Arc… (Arc's sidebar and
saved passwords only), File > Import Arc Export File… reads the export file you
choose, and File > Import Bookmarks… reads the bookmarks file you choose ([import.md](import.md)). To offer
the Arc import once, Loon looks only at whether Arc's sidebar file is there. If you brought Arc over with an
earlier Loon that left out Arc's space icons, Loon reads that one file once more at launch to fill them in
([import.md](import.md#spaces-an-earlier-loon-brought-over)). An import sends nothing
anywhere; the rows it adds get their icons as the table above says. It watches the screenshots folder, once macOS has asked you, only to list the
screenshots taken while it runs, and lists no other folder. Other files it reads are ones you choose, such
as an extension, a bookmarks file or a shared Boost. A shared Boost's link carries the Boost itself after its
`#`, so opening one fetches nothing. Loon takes only shared Boosts that use the looks on its own list, none of
which names an address, uses a web font the page had not loaded or depends on what a field holds. Like a resized
window, a Boost that changes a page's layout can still make the page itself load what it loads for that layout.

## The website

[loonbrowser.com](https://loonbrowser.com) is a set of plain files served by GitHub Pages, which sees your IP
address as any web host does. It sets no cookies. Each time one of its pages opens, it sends one count to
`join.loonbrowser.com` with two things: the page's path, such as `/`, and the name of the site whose link brought you
there, such as `news.ycombinator.com`, or nothing if none did. That service adds 1 to the count for that day (in UTC),
page and site, and keeps nothing else: no IP address, cookie, browser, time of day or full address of the page you came
from, and it logs no requests. Cloudflare, which runs `join.loonbrowser.com`, sees your IP address as the count passes,
as any web host does. Only the Loon maker reads the counts, beside how many times each release's files were downloaded
from GitHub. Apart from that count, the site loads nothing from another site until you search in it or open
picturesuo.com there. A search sends the words you typed to Wikipedia, and opening a result asks
Wikipedia for that page's summary and picture, so Wikipedia then sees your IP address too. Pressing the picturesuo.com
favorite loads that site, the Loon maker's own, inside the page: it sees your IP address and counts the visit with
Cloudflare Web Analytics. The Mail, Videos and Music favorites are boxes of color and ask no other site for anything.
What you do in the small Loon on the page is gone when you close it.

The sign-up form takes an email address for a message when a new Loon is out. It is not an account, and Loon itself
never uses it. Pressing Sign up sends the address you typed to `join.loonbrowser.com`, and Undo or Leave any time sends
it once more to have it deleted.

- **What is kept:** your email address, in a database in the Loon maker's Cloudflare account. No name, date, IP address,
  cookie or browser is kept with it. Beside the list is one count of the sign-ups on the last day there were any,
  which limits how many a day can bring.
- **What Cloudflare sees:** your IP address as the request passes, as any web host does. The service logs no requests.
- **What leaving does:** it deletes the address from that database at once. For 7 days after that, Cloudflare can still
  restore the database to an earlier moment, as it can for every database it holds; then the address is gone from there too.
- **Release emails:** [Buttondown](https://buttondown.com/legal/privacy) sends them, each to one person. Just before
  each one goes out it gets a copy of the list, and it keeps an address until that person leaves. Leaving on the site or
  through the link in an email deletes the address from both, and leaving on the site asks Buttondown to delete it even
  if Buttondown never had it. Buttondown's backups can hold it for 2 more days, and its log of requests keeps it,
  [by its own account](https://buttondown.com/blog/the-great-pruning) for around 90 days. Buttondown's open and click
  tracking are off.
- **No email confirms a sign-up,** so someone else could type your address. Leave any time removes it, whoever added it.

The Requests page is made of plain files, so reading it contacts nobody but GitHub Pages and the count above. When you first vote, your
browser loads Cloudflare's robot check, which sees your IP address and browser details, and your vote goes to
`board.loonbrowser.com`. Your browser keeps a random number so that you can change your vote. We keep a one-way code of
that number, the item and the vote. To limit cheating we keep a code made from your network address for up to one day,
then delete it. There are no cookies and no logs of requests.

Cloudflare forwards mail you send to support@loonbrowser.com to the Loon maker's Gmail, and nothing from it goes on the
board. Answers go out from Gmail through [Resend](https://resend.com/legal/privacy-policy)'s mail server, so Resend handles them too.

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
