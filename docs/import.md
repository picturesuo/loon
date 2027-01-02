# Importing from Arc and other browsers

Loon brings Arc over in two ways:

- **File > Import from Arc** reads Arc's own folder on this Mac and brings everything over in one
  click: profiles, spaces, favorites, pinned tabs and folders, Today tabs, split views, archived tabs,
  visited sites and, after one macOS Keychain prompt, website sign-ins (Google's stay in Arc; see
  [Sign-ins](#sign-ins)) and saved passwords ([Passwords](#passwords)).
- **File > Import Arc Export File…** reads the links in the file Arc saves with Export Data, for a
  Mac without Arc's folder.

Bookmarks from Chrome, Brave, Edge, Vivaldi, Safari and Firefox come in with **File > Import
Bookmarks…**, from the bookmarks file each of those browsers exports
([below](#importing-another-browsers-bookmarks)).

Arc for macOS and Windows stopped working on December 22, 2026. The Browser Company says the data Arc
stored on your computer stays there
([Arc Sunset: Key Dates](https://resources.arc.net/hc/en-us/articles/44412972248471)), and the one-click
import reads only that folder, so it does not need Arc to open. Keep the folder until you have imported.

Loon 0.1.1's import code was run on a real Arc folder last saved after the shutdown, and it still works: the
spaces, favorites, tabs, archived web pages and most visited sites came over. That run did not cover sign-ins
or the app's own import button. Opening Arc after the shutdown and then importing is untested.

## One click from Arc's folder

Loon offers it once per library: when Arc's sidebar file is on this Mac (or macOS refuses to say) and the
library has never brought Arc over, the sidebar shows a card, "Moving from Arc? Bring your spaces, tabs and favorites over in one click.",
with **Bring Over** and **Not Now**. Either answer is kept, and the offer never comes back. On a library's
first launch the offer waits for the [welcome window](macos.md#welcome), whose first step makes the same
import or answers the offer with Start fresh. The same import is in **File > Import from Arc** and in the
launcher (type "Import from Arc"), with no file to pick.

The click imports at once, with no preview, as Arc's own import from Chrome does. The window stays on the
space it was showing, and a card under the address field says "Arc is here" with a chip for each count that
came over (profiles, spaces, favorites, tabs, folders and archived tabs) and how many sites' sign-ins came
over, and how many sites' passwords, with **Undo** for 30 seconds. **Details** unfolds the full summary, what
was already there and what was skipped, with the summary's other buttons. Undo removes every sign-in and
password that import added, and every site it put on Never Saved, then, in one change,
every profile, space, folder, tab, favorite and archived tab it added, wherever they now are. Visited sites
stay; History > Clear Browsing Data… clears them with Site suggestions ticked.

### How Did It Go?

When the import brought something over, the summary also offers **How Did It Go?**, under Details and
for as long as Undo is offered. It opens a window with a message Loon fills in, for you to read and
send yourself to Loon's maker: the summary's counts (what came over, what was already there and what
was skipped, never a name or an address), which reason brought you (A, keeping a project intact; B,
picking up where you left off; C, being able to export again; or something else), and whether you
want one reminder. The reminder box starts unticked. **Copy Message** puts the message on the
clipboard to paste in a reply or message; **Open in Mail** opens it in your mail app addressed to
support@loonbrowser.com, where you press Send. Cancel keeps nothing.

Ticking the reminder keeps one date, 7 days on, in the library. The first window opened after that
date shows one notice asking whether you still use Loon, with **Yes** and **No**, and the date is
forgotten, so it never asks again. Yes and No open a one-line answer in your mail app, addressed the
same way, which you send yourself. Loon sends nothing for any of it ([privacy.md](privacy.md#how-did-it-go-after-an-arc-import)).

### What Loon reads

Only these files in `~/Library/Application Support/Arc`, and only when you click, but for
[one read of the first](#spaces-an-earlier-loon-brought-over):

| File | What Loon takes from it |
| --- | --- |
| `StorableSidebar.json` | Spaces, their pinned trees, Today tabs, favorites and splits |
| `StorableArchiveItems.json` | The 2,000 newest archived tabs |
| `User Data/Local State` | Each Arc profile's name |
| `User Data/<profile>/History` | Each profile's 500 busiest sites, for site completion |
| `User Data/<profile>/Cookies` | Each profile's sign-ins, after you allow it in macOS's prompt (see [Sign-ins](#sign-ins)) |
| `User Data/<profile>/Login Data` | Each profile's saved passwords, with the same Allow (see [Passwords](#passwords)) |

Loon copies each `History`, `Cookies` and `Login Data` file (and its journal or write-ahead log) to a
temporary folder, reads the copy and deletes it, because Arc may hold the original open; Arc's own files are
left as they are. It opens no page: imported rows load when you click them.

Arc publishes none of these formats. Loon reads the keys that public readers of Arc's sidebar file
describe; anything else is skipped and counted, never a reason to fail:

- The sidebar's `containers` list holds one object with a `spaces` and an `items` list, each an id
  followed by its object. Space order is the synced order Arc saves, else the list's order.
- A space's pinned and Today lists are the items after its `pinned` and `unpinned` markers, in
  either of the two forms Arc has saved (`containerIDs` or `newContainerIDs`).
- Favorites come from `topAppsContainerIDs`: each profile's tag followed by its favorites' list.
- A tab is `data.tab` (`savedURL`, `savedTitle`); a folder is `data.list`; a split is
  `data.splitView`, its tabs its children; an easel is `data.easel`.
- A space's emoji is `customInfo.iconType.emoji_v2`, or the older `emoji` code point. One of Arc's
  symbols is `customInfo.iconType.icon`, by Arc's own name for it (`sunny`), which
  `ArcSidebarImport.symbolIcons` matches to a system symbol (`sun.max.fill`), or to 🪐, 🍕 or 💀 for the three
  macOS has no symbol for. Its theme's first color (`customInfo.windowTheme`) becomes the space's accent.

If Arc is saving its sidebar at that moment, Loon waits a second and reads it again, then says
"Arc is saving its sidebar; try again in a moment." A sidebar file over 32 MB, or with more than
50,000 items, is refused, and nothing is written. If macOS refuses to let Loon read the folder, Loon
shows an Open panel on it; choosing it there lets Loon read it.

### Sign-ins

Arc keeps each profile's website sign-ins as cookies in `User Data/<profile>/Cookies`, Chromium's
cookie database, and encrypts each value with a key it keeps in your login Keychain under **Arc Safe
Storage** (Chromium names this item "<browser> Safe Storage" in
[keychain_password_mac.mm](https://chromium.googlesource.com/chromium/src/+/refs/tags/120.0.6099.109/components/os_crypt/sync/keychain_password_mac.mm);
the [kooky](https://pkg.go.dev/github.com/browserutils/kooky@v0.2.8/internal/chrome) cookie reader lists
Arc's as "Arc Safe Storage").

1. Once Arc's sidebar is read, and only when an imported Arc profile has a `Cookies` or `Login Data`
   file, Loon asks macOS for that item once, for sign-ins and passwords both. macOS shows its own prompt, naming Loon and the item; only your **Allow**
   there gives Loon the key. Loon never asks for or sees your Mac's password.
2. **Deny**, or no such item, imports everything else, and the summary says sign-ins and passwords stayed
   in Arc.
3. With the key, Loon reads a copy of each profile's `Cookies` file and decrypts each value the way
   Chromium encrypts it on macOS
   ([os_crypt_mac.mm](https://chromium.googlesource.com/chromium/src/+/refs/tags/120.0.6099.109/components/os_crypt/sync/os_crypt_mac.mm)):
   the value starts with `v10`, then AES-128-CBC with an IV of 16 spaces, under a key made with
   PBKDF2-HMAC-SHA1 from the Keychain password, salt `saltysalt`, 1003 rounds. From database version 24
   ([sqlite_persistent_cookie_store.cc](https://chromium.googlesource.com/chromium/src/+/HEAD/net/extras/sqlite/sqlite_persistent_cookie_store.cc),
   2024-08-15) the decrypted value starts with the SHA-256 of the cookie's host, which Loon checks and
   removes.
4. Each sign-in goes into the Loon profile that Arc profile's sidebar went to, with its domain, path,
   expiry, Secure, HttpOnly and SameSite. A cookie that lasts only until Arc quits lasts 30 days from Loon's
   next quit, as one set in Loon does ([privacy.md](privacy.md#what-stays-on-your-mac)).
   An Arc profile whose Loon profile browses with Chromium is not read and its sign-ins stay in Arc,
   because Loon sets sign-ins only into WebKit's store; the summary says how many profiles that left.
   When every Arc profile with sign-ins goes into a Chromium profile and none has a `Login Data` file,
   macOS is not asked.
5. Loon deletes the copies, drops the password once the key is made, wipes the key when reading ends,
   and keeps, logs or prints nothing of either; the cookies themselves are all it keeps.

Google's sign-ins stay in Arc: cookies for Google and YouTube on any of their country domains
(`google.com`, `mail.google.com`, `google.co.uk`, `youtube.com`) are skipped before they are decrypted.
Google ends a sign-in it sees used by two browsers at once
([Google Workspace help](https://support.google.com/a/answer/14211409)), so a copy used in Loon while Arc
stays open signs you out of Google in Arc. A run on real Arc data did exactly that. The summary says
Google's sign-ins stayed in Arc; sign in to Google once in Loon.

Left out, and counted: cookies that have expired, values that do not decrypt or fail the host check,
cookies only one top-level site may use (partitioned, which a WebKit cookie cannot hold), and more than
20,000 in one profile. A sign-in Loon already has for the same name, domain and path is kept as it is,
so importing again adds only new ones and never signs you out of a site you signed in to in Loon.

The summary counts sign-ins by site (registrable domain, such as `github.com`); a later import that
finds them all already in Loon says only that. A cookie Arc saved with no SameSite comes over as
SameSite=Lax, which is how Chromium treats it; WebKit would otherwise treat it as None. Some sites
will still ask you to sign in again, for example a site that ties its sign-in to the browser it was
made in.

### Passwords

Arc keeps each profile's saved passwords in `User Data/<profile>/Login Data`, Chromium's password
database, table `logins`, each password encrypted exactly as a cookie value is (`v10`, AES-128-CBC with an IV
of 16 spaces, the key made from **Arc Safe Storage** as [above](#sign-ins), with no host hash). The Arc
import reads them with the key it reads sign-ins with, so macOS asks once for both. **Settings > Passwords >
Bring from Arc…** brings only the passwords, with the same one request: it reads Arc's sidebar to find
which Loon profile each Arc profile's sidebar went to, and an Arc profile whose sidebar never came over
keeps its passwords in Arc, which the result says. Arc's Default profile goes to the profile Settings
shows when Arc's sidebar never came over at all.

1. Loon reads a copy of each profile's `Login Data`: each row's page address (`origin_url`), user name,
   password and whether it is a never-save row (`blacklisted_by_user`).
2. Each password goes into the Loon profile that Arc profile's sidebar went to, Chromium profiles
   included, saved for the address's origin in [Loon's password file](macos.md#passwords). Only `https`
   addresses, and `http` on `localhost`, come over, as everywhere Loon keeps a password; an IP address or an
   app's `android://` address is left out. A name with letters of other alphabets comes over in its `xn--`
   form, which is a site of its own, so it is never filled on the site it looks like.
3. A password Loon already has for the same site (registrable domain) and user name is kept as it is.
   Every other one comes over; of several Arc rows for one address and user name, the one whose password
   changed last. Importing again adds only new ones.
4. Each never-save row's site joins that profile's **Never Saved** list.
5. Left out: rows that do not decrypt and HTTP authentication rows, which no form fills. A row with no
   password (a sign-in through another site) has nothing to bring.

The summary counts passwords by site, says how many stayed in Arc and why, and how many Arc profiles' files
Loon could not read. Undo removes exactly the passwords and Never Saved sites that import
added, and keeps everything Loon had. In Settings, the result shows in place of the Bring from Arc… line, with Undo for
30 seconds; when Undo cannot write a profile's passwords, it says so and, in Settings, stays offered. Copies of
Arc's files that a quit or crash left mid-read are deleted the next time Loon opens. The key is wiped when reading ends; Loon keeps, logs or prints nothing of it, and the passwords
are kept only in Loon's sealed password file.

### Where things go

| In Arc | In Loon |
| --- | --- |
| The Default profile | The window's profile |
| Another profile | A new Loon profile with Arc's name for it |
| A space | A space with Arc's title, icon and color, after the profile's own spaces, in Arc's order. Arc's symbols become the matching ones here; a space with no icon in Arc, or a GitHub, Linear or Figma logo, gets one of ten symbols (briefcase, star, leaf and so on), never a letter |
| Favorites | That profile's favorites, in order |
| Pinned tabs and folders | The profile's kept items, which every space shows, after what is already there: Arc's spaces in order, folders nested to any depth. Folders of the same name in the same place join, except one kept to a single space, and a tab already kept there at the same address is not added again: Arc's copy goes to the archive, and is counted there. A tab's home page is its pinned address, and a name you gave it in Arc is its custom title |
| Today tabs | The space's Tabs, in Arc's order |
| A split view | Its tabs, where the split was. The split last used in each space becomes that space's split, at Arc's widths, when it holds two to four tabs |
| An archived tab | The archive of its space's profile, with its date; one from a space not imported goes to that profile's first imported space |
| History | Site completion: typing `you` completes `youtube.com` at once |
| Sign-ins (cookies) | That profile's website data, after your Allow in macOS's prompt |
| Saved passwords | That profile's passwords, and never-save sites its Never Saved list, with the same Allow |
| Easels, notes and other kinds | Skipped and counted. Save easels in Arc with Library > Easels > Export All Easels |

Only `http` and `https` addresses come over, and a `user:password@` part is removed, as everywhere in
Loon.

### Importing again

Every profile, space, folder, tab and archived tab gets an ID made from Arc's own ID and the Loon
profile. So importing again adds only what is new since the last import, under its Arc folder's Loon
counterpart wherever that now is (renamed or moved), or at the top level when that folder is
now in another profile. An import never removes, moves or renames anything already in Loon, except the
untouched [starter set](#the-starter-set), which it takes away. An item
you deleted in Loon comes back if its folder or space is still there (or comes back with it). A
profile you just removed is left out until Loon has finished removing its data. A library holding an
earlier export-file import keeps its "Arc" space; the summary names it so you can delete it.

### Spaces an earlier Loon brought over

Earlier builds left out Arc's symbol icons, so those spaces show a letter. The first launch of this build
reads Arc's sidebar file once more and gives each such space its Arc icon. It does this only in a library that
brought Arc over and still has a space without an icon, changes nothing else, and never replaces an icon. The
`meta` row `arc_space_icons` then records it, so it happens once; when the file is missing or Arc is saving it,
the next launch tries again.

### Speed

Decoding and planning happen away from the main thread; only the one commit blocks Loon: under 3
seconds for a 10,000-item sidebar, which takes under half a second to read and plan (measured
on an M1 MacBook Air with other tests running; see Tests).

### Extensions

The same click looks for the extensions installed in each Arc profile it brings over. Arc keeps them
as Chrome does, unpacked under `User Data/<profile>/Extensions/<id>/<version>_0/`. When it finds any
Loon can bring over, the summary ends "3 extensions found." with **Review…**, which the
[welcome](macos.md#welcome) shows beside its result too. Review opens a list
under each Arc profile, every extension ticked, with its name (a `__MSG_` name is looked up in its
`_locales`), its version, what Loon's extension review says won't work in Loon, and the Chrome-only
parts left behind:

- `_metadata`, the Chrome Web Store's signing data, is not copied.
- `nativeMessaging`, talking to an app on the Mac, is named; Loon has no native messaging.
- `update_url`, updates from the Chrome Web Store, is named; Loon never downloads an extension.

**Bring Over** copies each ticked one, its newest version only, through the same importer as Settings >
Extensions > Add…, into the Loon profile its Arc profile went to. Each arrives turned off
with nothing allowed, exactly as one added by hand: click **Review** beside it in Settings > Extensions, switch on what it
may have and click **Allow and Turn On**. Nothing runs before that. The import's Undo stays offered
for its 30 seconds through Review… and Bring Over. Undo removes the profiles the import made, with
the extensions brought into them, but leaves extensions brought into a profile that was already
there; uninstall those in Settings > Extensions.

An Arc profile whose extensions go into a Chromium profile (Arc's default one, when you import from
a Chromium profile's window) gets them copied as Arc ran them, without converting anything, and
the list reads what each asks for as Chromium will run it
([extensions.md](extensions.md#chromium-profiles)). Chromium runs Manifest V3 only, so a Manifest V2
extension is listed unticked with "Can’t bring this over: Chromium no longer runs Manifest V2
extensions."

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
4. Loon adds everything in one change and stays on the space it shows, with a short summary
   under the address field: how many links and folders were added to your kept tabs, how many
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
  address, `<address>`, or `[title](address)`. Links before the first heading go at the top
  level.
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

## The starter set

A new library that left the welcome's first step without an import has a starter set (see
[macos.md](macos.md#welcome)). Any import takes away the starter items that are still as Loon added them,
in the same change: a favorite never opened, renamed, moved out of order or pointed elsewhere, a folder never
renamed, filled or collapsed, and the Work space while it is unchanged, empty and no folder kept to it remains.
What you touched stays, and the import adds after it. When the import would add nothing, nothing is taken away.
Arc's one-click import puts the starter items back with its Undo. The export file and bookmarks imports have no
Undo, so their question says what will go for good, such as "The starter items you haven’t used go for good: 5
favorites, 2 folders and the Work space.", and you can cancel.

## Where the links go

- The whole outline goes at the end of the profile's kept items, which every space shows. No space is made,
  nothing already kept joins or moves, and nothing else in the library changes. (Earlier builds made a
  space named "Arc" or "Bookmarks" for it; one you have stays.) The one exception is the untouched
  [starter set](#the-starter-set), which goes.
- There is no automatic undo. To remove an import, delete the imported folders and tabs where they
  now are.
- Folder and tab order follow the file. Titles are kept exactly as written (Markdown backslash
  escapes such as `\]` removed); a bare address has no title, so the sidebar shows its host until the
  page is opened.
- Loon does not try to tell Arc's Spaces, Favorites, pinned tabs or other sidebar tabs apart:
  every section is a folder named as in the file and every link a kept tab. So Arc's Favorites
  arrive as a folder, not as Loon favorites, and Arc's Spaces are not made into Loon spaces or
  profiles. Afterwards, tabs can be dragged into Favorites or a space's Tabs.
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
  that folder now is in the profile, even renamed.
- An imported tab or folder you deleted comes back if you import the file again. A tab you unkept
  and closed (in the archive) does not.
- Titles do not identify a link: a link Arc has retitled is already in Loon and keeps the title it
  has there, as does one you renamed.
- Items whose folder you moved to another profile are left out, and the preview says how many.
- Each profile gets its own import, so importing into another profile adds a separate copy.
- Renaming a heading in Arc makes everything under it new to Loon, and so does the same heading
  saved with its accents encoded differently (Unicode normalization). An import never removes
  anything but the untouched [starter set](#the-starter-set): links removed in Arc stay in Loon.
- Headings with the same name under the same parent are told apart only by their order. If Arc
  drops or reorders one of them, a later import can add its links to the other folder of that name,
  or add a link again.
- A file cut short is read as far as it goes: a link cut inside `[title](address` is skipped and
  listed, but a cut heading or bare address is imported as the shorter text, because the file has no
  end marker to show it was cut. A cut inside a character is not UTF-8, and the file is refused.

## Never imported

Arc's export holds only links. Passwords, history, cookies and sign-ins, open-tab state, split
views, Easels and Boosts are not in it, so this import cannot bring them; File > Import from Arc
brings history, sign-ins, saved passwords, open tabs and split views from Arc's own folder. Arc saves Easels separately (Library > Easels > Export All Easels, a ZIP of
web pages); Loon does not import that file. To recreate a Boost manually in a WebKit profile,
open its site, choose New Boost in the launcher, then choose Code and enter the CSS.

On a Mac, write down your Boosts while Arc still opens. Then quit Arc and back up
`~/Library/Application Support/Arc` and, if present, the separate cache at
`~/Library/Application Support/firestore/Arc/bcny-arc-server/main`. Keep both copies private.
Tools that understand Arc's cache can read the Boosts in the copy, but it may not contain every
Boost. Loon does not import that cache.

## Importing another browser's bookmarks

File > Import Bookmarks… adds the bookmarks in another browser's exported bookmarks file to the
current Loon profile, with the same preview, limits and repeat-import rules as Arc's export file. It
reads only the file you pick, and imports nothing until you have seen what it will add and chosen
Import. It is a one-time copy: Loon does not sync bookmarks.

### Exporting from each browser

Every one of these browsers saves bookmarks in the same HTML format (the Netscape bookmark file,
which starts with `<!DOCTYPE NETSCAPE-Bookmark-file-1>`):

- **Chrome, Brave, Edge and Vivaldi** use Chromium's exporter: open the bookmark manager (Edge calls
  bookmarks favorites) and choose Export Bookmarks (Edge: Export Favorites). Loon was checked
  against the strings in Chrome's and Brave's exporter; Edge and Vivaldi share it, but no file from
  their own builds was checked.
- **Firefox**: Bookmarks > Manage Bookmarks, then Import and Backup > Export Bookmarks to HTML….
- **Safari**: File > Export > Bookmarks… saves one HTML file. File > Export Browsing Data saves a ZIP
  archive instead: open it in the Finder and choose the `Bookmarks.html` inside.

Then, in a Loon window showing the profile you want the bookmarks in, choose **File > Import
Bookmarks…**, pick the file, read the preview and choose **Import** or **Cancel**. Loon adds
everything in one change to the profile's kept items and says under the address field how many
bookmarks and folders it added, how many were already in Loon and how many it skipped. No page opens
until you click it. A file at the 10,000-bookmark limit with an icon on every bookmark (19 MB) took
about a second to read and 2.5 seconds to add in a test build on an M1 MacBook Air, and from 5,000
new folders and tabs the preview says Loon will not respond for a few seconds.

### What Loon reads

- Each folder (`<H3>` and the `<DL>` list after it) becomes a kept folder, nested as in the file. A
  folder without a name becomes a folder named "Untitled".
- Each bookmark (`<A HREF>`) becomes a kept tab with its title, in the folder it is in. Folders and
  bookmarks keep the file's order, mixed as they are written.
- A browser's own top folders are ordinary folders: Chrome's Bookmarks bar and Other bookmarks,
  Edge's Favorites bar, Firefox's Bookmarks Toolbar and Other Bookmarks (its Bookmarks Menu entries
  sit at the top level), Safari's Favorites, Bookmarks Menu and Reading List. None of them
  become Loon favorites.
- Character references in titles and addresses (`&amp;`, `&quot;`, `&#39;` and the like) are decoded.
  Chromium leaves a bare `&` in an address, which stays as written.
- Only `http` and `https` addresses are imported. Icons, dates, keywords, tags, descriptions and
  separators are left out.

Everything else is reported, never imported silently:

| In the file | What Loon does |
| --- | --- |
| A bookmark to anything but a web page (`javascript:` bookmarklets, Firefox's `place:` queries, `chrome:`, `file:`, `data:` and so on) | skipped, listed by title and line with its scheme |
| A bookmark without an address, or without a complete web address | skipped, listed by title and line |
| A file that is not UTF-8 text, contains a NUL byte, is larger than 64 MB, or does not start with `<!DOCTYPE NETSCAPE-Bookmark-file-1>` | refused whole |
| More than 10,000 bookmarks (Arc import's limit) or 10,000 folders, or a folder more than 64 folders deep | refused whole |
| A folder list that never closes, as in a file cut short | refused whole, with the line the list starts on |

The size limit is larger than Arc's 4 MB because Chromium and Firefox write each bookmark's icon into
the file. A file cut short is refused, since every folder's list has an end marker; only Safari's
older file, which has no list around its top folders, can be cut between two of them without Loon
noticing.

### Where the bookmarks go

The whole file goes at the end of the profile's kept items, and the rules for Arc's
export file apply ([Where the links go](#where-the-links-go)): nothing else in the library changes
but the untouched [starter set](#the-starter-set), which goes for good, there is no automatic undo,
a user name or password in an address is left out, and addresses are read by Foundation's
`URL(string:)`. A bookmarks import and an Arc import
stay separate: neither counts the other's rows as already there.

### Importing again

Bookmarks get IDs the same way as Arc's links, from the profile and their place in the file (folder
path, address and how many times that address came before in the same folder), under a seed of their
own (`loon.bookmarks-import.v1`), so they never meet an Arc import's IDs. The same file imported again
adds nothing, a newer export adds only what is new, at the end of the folder an earlier import made,
and the rest of Importing again for Arc's export file holds too. Files from two browsers share a folder
only where the folder path is the same: Chrome's and Brave's "Bookmarks bar" are one folder, while
Firefox's "Bookmarks Toolbar" is another.

## Tests

`ArcSidebarImportTests` (LoonCore) read an invented Arc folder through a file access that fails the
test if it reaches outside that folder, Arc's real folder above all: two profiles, three spaces in
both container forms, favorites in each profile, folders five deep, custom titles, emoji and symbol
icons, two splits in one space, Today tabs, an easel, an unknown kind, a sidebar cut off mid-write,
an archive and a small History database. They check the decoding, the result item by item, that a
repeat import adds nothing, that a newer folder adds only new items under moved and renamed
folders, that spaces an earlier build left without an icon get Arc's once and an icon set since stays,
that Undo restores the library exactly, that a failed write leaves the file as it was, and
that a 10,000-item sidebar comes over whole; that test prints each step's time (`ARC-SIDEBAR-TIMING`)
for the figure above. `ArcFolderImportTests` (the hidden browser) check the offer showing once and staying
dismissed across a relaunch, File > Import from Arc and the launcher, the window staying on Home, the summary
card's chips and Details, and Undo, Arc's symbol icons on a new import and at the next launch of a library
imported before, that Loon can draw every symbol Arc offers, the new
profile in File > Profiles, a sidebar Arc is saving, and that a library a test or check opens never
has an Arc folder unless `--arc-dir` names one. They also check How Did It Go?: the message word for
word before and after picking a reason and ticking the reminder, that nothing is copied or opened
until Copy Message or Open in Mail, that Cancel and an unticked box keep no reminder, the mail link
carrying the message unchanged to the support address, that Loon makes no request for any of it, and the reminder showing once at 7 days, not at 6, and never again.

`ArcExtensionsImportTests` (LoonCore) read invented extension folders through a file access that
fails the test outside the fixture: a manifest v3 extension with a service worker and `_metadata`, a
manifest v2 one with a background page in two versions (1.9 and 1.10, which sort the other way as
text), a `__MSG_` name, a broken manifest, Chromium's `Temp` folder, native messaging, a link
inside an extension, which refuses its copy without being followed, and a linked manifest and
`messages.json`, which are never opened. `ArcExtensionsImportTests` (the
hidden browser) check the summary, the list, that Bring Over copies only ticked extensions, newest
version only and without `_metadata`, into the mapped profiles, each turned off with nothing
granted, Undo staying through Review… and Bring Over, a repeat import, an update replacing a copy
that was turned on under the same id, which comes back off with nothing granted, the review in
Settings > Extensions, and a Chromium profile getting the Manifest V3 ones byte for byte, off with nothing
granted, with the Manifest V2 one left unticked.

`ArcSignInsTests` (LoonCore) read invented `Cookies` databases encrypted with a made-up password: both
value forms (before and from version 24), a database without the partition column, expired rows, values
that do not decrypt, a value moved from another host, partitioned rows, plain values, every SameSite value,
a row only in the write-ahead log, the wrong key, and that the copy is deleted. `ArcFolderImportTests`
then import them in the hidden browser through a Keychain stand-in: the sign-ins land in each mapped
profile's WebKit store with their attributes, a page on the test server receives its sign-in, a cookie Loon
already had stays, Deny and a missing item import the rest and say so, a later import brings only the
sign-ins, and Undo removes exactly the imported cookies. A hidden browser never reads the real Keychain:
with no stand-in the import counts the request and asks nothing, and every hidden-browser test fails on
such a count.

`ArcPasswordsTests` (LoonCore) read invented `Login Data` databases (`ArcLoginDataFixture`) encrypted with
the same made-up password: newest first, a never-save row, a row that does not decrypt, a sign-in through
another site, an HTTP authentication row, an empty file, a broken file, the wrong key, that Arc's file is
byte for byte unchanged and the copy deleted, and finding the profile an earlier import went into.
`ArcFolderImportTests` import them in the hidden browser through the Keychain stand-in, with one request
for sign-ins and passwords, into each mapped profile, a Chromium one included, with only https and
`localhost` rows, a password Loon already had kept, the Never Saved list, the summary, and Undo removing
exactly what came, a damaged and an undecryptable file, and Settings > Passwords' Bring from Arc… and its Undo;
`ArcPasswordMergeTests`
check every small case of the merge rule (below).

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

`BookmarksHTMLTests` (LoonCore) read one file per browser, each written the way that browser's
exporter writes it (Chromium's line endings and indents, Safari's two files, Firefox's separators and
`place:` entries), with invented bookmarks, and check the folders, titles, addresses and skipped
entries typed out by hand; refused files with nothing written; a repeat import and a newer export;
an Arc import beside a bookmarks import; the IDs a bookmarks import gives, pinned; and a file at the
10,000-bookmark limit with an icon on every bookmark, printing how long each step took
(`BOOKMARKS-IMPORT-TIMING`). `BookmarksImportJourneyTests` (the hidden browser) follow File > Import
Bookmarks… through the preview, the sidebar and a relaunch, a repeat import and a newer export, Arc's
export beside it, cancelling, refused files after a good import, a file with nothing to import, the
window's profile and the open panel's file types.
