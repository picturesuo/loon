# Releasing Loon

`scripts/release-macos.sh` makes everything a release needs in one command: a signed copy of Loon.app, a
disk image, a ZIP, a signed update feed, the symbols, a checksum file, release notes and the Homebrew cask. It uploads and publishes
nothing.

SwiftPM verifies the pinned Sparkle download by checksum. The release script uses `generate_keys` and
`sign_update` from that same download, so build in this checkout first when using `--app`.
Keep the dedicated `loon-release` Ed25519 key in the release Keychain and its
encrypted backup off the release Mac. This is separate from the code signing certificate. To move to a new
Mac, restore the same key with `generate_keys --account loon-release -f` and the decrypted key file, then
remove the plaintext. Never generate a replacement for an existing release line. The script compares the
public key with `SUPublicEDKey` before signing. Ad hoc packages do not start Sparkle or generate a feed.

```sh
LOON_SIGN_IDENTITY="Loon Release Signing" scripts/release-macos.sh
                                                          # how Loon's releases are made: Loon's own certificate, not notarized
scripts/release-macos.sh                                  # build, sign ad hoc, package; for testing only
scripts/release-macos.sh --app /path/to/Loon.app          # package an app built already
LOON_SIGN_IDENTITY="Developer ID Application: Example (TEAMID)" LOON_NOTARY_PROFILE=loon-notary \
  scripts/release-macos.sh --new-signer                   # Developer ID signed and notarized
```

Loon's releases are signed with a self-made certificate named "Loon Release Signing" and are not notarized,
because notarizing needs a paid Apple Developer Program membership. [Signing without a Developer
ID](#signing-without-a-developer-id) says why that certificate must never change, and [Moving to a Developer
ID](#moving-to-a-developer-id) what changes when Loon gets one.

The release lands in `macOS/.build/releases/Loon-VERSION-BUILD` (or `--out DIR`, which must not exist yet)
and the script prints that path last. It is written to a hidden folder beside it first and renamed only when
every step passed, so a failed run leaves nothing behind.

## Before a release

Run the macOS tests with `LOON_ALL_SEEDS=1`, which adds what routine runs leave out: the release script's tests
and most of the random journeys. Also run the download tests that need a disposable Mac or virtual machine
([Tests](macos.md#tests)):

```sh
LOON_ALL_SEEDS=1 scripts/test.sh --package-path macOS --skip PackagedAppTests
scripts/build-macos.sh --output /tmp/loon-app
LOON_APP_PATH=/tmp/loon-app/Loon.app scripts/test.sh --package-path macOS --filter PackagedAppTests   # disposable Mac only
```

## Options and environment

| Option or variable | Meaning |
|---|---|
| `--app PATH/Loon.app` | Release an app built already, with its `Loon.app.dSYM` beside it, instead of building one. The work tree may then hold changes; the release names its source `COMMIT-dirty`. |
| `--out DIR` | Write the release to DIR instead of `macOS/.build/releases/Loon-VERSION-BUILD`. |
| `--previous FILE` | The previous release's `release.json`. Without it, the script reads the one with the highest build in the folders beside the release folder, if any. |
| `--same-notes` | Allow the previous release's notes id again. |
| `--new-signer` | Allow a signer other than the previous release's. Without it, a release whose designated requirement differs from the previous release's, or one signed ad hoc after a signed one, is refused. |
| `LOON_BUILD_NUMBER` | The build number (`CFBundleVersion`). Unset, it is `git rev-list --count HEAD`, and a shallow clone is refused because it counts only the commits it fetched. |
| `LOON_SIGN_IDENTITY` | A code signing identity in your keychain: `Loon Release Signing`, or later a Developer ID Application certificate. Unset, the release is signed ad hoc. |
| `LOON_RELEASE_REPOSITORY` | The GitHub repository, as `OWNER/NAME`, whose release tagged `vVERSION` holds the disk image `loon.rb` downloads. Unset, `picturesuo/loon`. |
| `LOON_NOTARY_PROFILE` | A notary profile saved with `xcrun notarytool store-credentials`. Unset, the release is not notarized. Set without `LOON_SIGN_IDENTITY`, the release is refused, because Apple's notary service rejects ad hoc signatures. |

## What it does

1. **Refuses what would make a wrong release.** Without `--app`, a work tree with uncommitted or untracked
   changes is refused, so the release is exactly a commit. The build number must be a whole number above the
   previous release's; without `LOON_BUILD_NUMBER`, a shallow clone is refused, since its commit count is too
   low. A notary profile without a signing identity is refused before anything is built. The id in
   `ReleaseNotes.json` must differ from the previous release's unless `--same-notes` is passed, so each
   release says what is new. Their body may hold at most 1,000 characters, which What's New has room for
   (the app shows notes whose id changed; see
   [What's New in a build](macos.md#whats-new-in-a-build)).
2. **Builds** with `scripts/build-macos.sh --output macOS/.build/release`, SwiftPM's release products
   folder, so the everyday build in `macOS/.build/app` stays as it is. `--app` skips the build.
3. **Numbers the release copy.** The copy of Loon.app in the release folder gets `CFBundleVersion` set to the
   build number and a `LoonSourceCommit` key naming the commit. The committed `macOS/App/Info.plist` keeps
   `0.1.3` build `1`, so two builds of the same source stay identical (`BuildHygieneTests`). The version,
   `CFBundleShortVersionString`, comes from that file; change it there for a new version.
4. **Keeps the symbols.** `Loon.app.dSYM` is zipped into the release at once, because the next
   `scripts/build-macos.sh` run deletes it, and the ZIP's UUIDs must match `dwarfdump --uuid` of the shipped
   executable.
5. **Signs inside out**, never with `--deep`. It looks for code in `Contents/MacOS`, `Frameworks`,
   `SharedFrameworks`, `PlugIns`, `XPCServices`, `Helpers` and `Library`, so frameworks and helper apps a build
   adds are found without being named here. Dylibs, executables and bundles are signed deepest path first with
   the hardened runtime; each nested app keeps the entitlements its build signed it with
   (`--preserve-metadata=entitlements`), so a build that adds helper apps signs each one with its entitlements,
   ad hoc being enough. Loon.app is signed last with `macOS/App/Loon.entitlements`. Ad hoc signatures carry no
   timestamp; with `LOON_SIGN_IDENTITY`, every signature gets a secure timestamp from Apple, which Apple's
   timestamp service gives a self-made certificate's signatures too.
6. **Checks the signatures.** `codesign --verify --strict --deep` must pass, and every Mach-O file anywhere
   in Loon.app must carry this release's signature: one that is unsigned, carries only the linker's ad hoc
   signature, or (with `LOON_SIGN_IDENTITY`) is signed ad hoc fails the release. That catches code left in
   `Contents/Resources`, which `codesign` seals as data and Apple's notary service refuses.
   With `LOON_SIGN_IDENTITY`, it reads Loon.app's designated requirement (`codesign -d -r-`), which macOS ties
   people's camera, microphone and folder permissions to, and refuses the release when it differs from the
   previous release's unless `--new-signer` is passed. A release signed ad hoc after a signed one is refused
   before anything is built, for the same reason.
7. **Makes the disk image**, `Loon-VERSION-BUILD.dmg`: a compressed (ULFO) image with Loon.app and a link to
   `/Applications`, signed with `LOON_SIGN_IDENTITY` when it is set. The script verifies its checksum, then
   attaches it read-only and hidden (`-nobrowse -readonly`) to check the link, the app's signature and its
   build number, and detaches it. Nothing appears in Finder or on the desktop.
8. **Notarizes** when `LOON_NOTARY_PROFILE` is set: `xcrun notarytool submit --wait` on the disk image, then
   `xcrun stapler staple` on the disk image and the app, then
   `spctl -a -vv -t open --context context:primary-signature` on the disk image and `spctl -a -vv -t exec` on
   the app. A submission Apple does not accept fails the release and prints the `notarytool log` command that
   says why. Without the profile it says the release is not notarized and skips these steps.
9. **Zips the app** with `ditto -c -k --keepParent` after stapling, as `Loon-VERSION-BUILD.zip`.
10. **Signs and verifies the ZIP and feed** with Sparkle’s `sign_update` for releases with a signing identity.
    The feed names the build, minimum system version, release notes and version-specific ZIP URL.
11. **Writes the notes and records**: `release-notes.md` from `ReleaseNotes.json`, `release.json`, `loon.rb`,
    and `SHA256SUMS` over every file in the release folder, which it then checks with `shasum -a 256 -c`.

## The release folder

| File | What it is | Publish it |
|---|---|---|
| `Loon-VERSION-BUILD.dmg` | The disk image people download. | Yes |
| `Loon-VERSION-BUILD.zip` | Loon.app zipped, for an updater or a direct download. | Yes |
| `appcast.xml` | Signed Sparkle update feed for this build. Do not edit after signing. | Yes |
| `SHA256SUMS` | SHA-256 of every file in the folder. | Yes |
| `release-notes.md` | The notes' title and body under the version and build, and the macOS and Mac it needs, for a download page or feed. | Yes |
| `release.json` | Version, build, commit, notes id, minimum macOS, architectures, whether it was signed ad hoc and notarized, Loon.app's designated requirement (`null` when ad hoc), and the SHA-256 of the image, ZIP, symbols and notes. The next release reads it. | Yes |
| `loon.rb` | The Homebrew cask for this release: the disk image's URL on the GitHub release tagged `vVERSION`, its SHA-256, the Mac and macOS it needs, and, when the release is not notarized, a step that removes the quarantine mark from the installed app. | As `Casks/loon.rb` in the tap |
| `Loon-VERSION-BUILD.dSYM.zip` | The symbols of this build, to symbolicate its crash reports with `atos -o Loon.app.dSYM`. | No: it holds build machine paths. Keep it with the release. |
| `Loon.app` | The signed (and stapled) app the image and ZIP hold. | Through the image or ZIP |

Homebrew’s `depends_on macos:` checks only the major release. The cask also checks the full macOS version
against `LSMinimumSystemVersion` before copying the app, so macOS 15.0 through 15.3 cannot install it.

## Publishing a release

Loon's source is kept in a private repository and published to `picturesuo/loon`, so a change merged only on
`picturesuo/loon`, such as an outside contributor's pull request, would be lost by the next publish. Before publishing
source, copy every such change into the private repository with `git am`, keeping its author and `Signed-off-by` line.

1. Make the release with `LOON_SIGN_IDENTITY="Loon Release Signing" scripts/release-macos.sh` on the Mac that
   holds both keys. Check `shasum -a 256 -c SHA256SUMS` in the release folder.
2. On GitHub, make a release of `picturesuo/loon` tagged `vVERSION` (such as `v0.1.1`) from the commit
   `release.json` names, with `release-notes.md` as its text, and attach the disk image, the ZIP, `appcast.xml`, `SHA256SUMS`
   and `release.json` before marking it latest. Verify the feed at the fixed address
   `https://github.com/picturesuo/loon/releases/latest/download/appcast.xml` matches the signed file
   and the ZIP it names matches the checksum. Publishing as latest makes the update available to installed copies. Each published release needs a new version, since the tag is the version.
3. Copy `loon.rb` to `Casks/loon.rb` in [picturesuo/homebrew-tap](https://github.com/picturesuo/homebrew-tap)
   and commit it. The cask declares `auto_updates true`; use `brew upgrade --cask --greedy loon` to force a manual check.
4. In `site/board.json`, add `"version": "VERSION"` to each done item this release carries, so the
   [request board](#the-request-board) says it is out instead of coming with the next Loon.

## Main's rules

A ruleset on `picturesuo/loon` guards `main`: every change arrives by pull request, and a pull request merges only
after the eight checks in `.github/workflows/ci.yml` pass, the `Sign-off` check included, each reported by GitHub
Actions. It asks for no approving review, and it refuses force pushes and deleting `main`. A pull request from outside
the repository waits for a maintainer to approve each of its workflow runs, every edit made on github.com must be
signed off, and security problems can be reported privately from the Security tab. Publishing source to
`picturesuo/loon` goes through a pull request too, so it passes the same checks. A job renamed in `ci.yml` needs the
ruleset changed in the same step, or every merge waits for a check that never reports.

## Signing without a Developer ID

Without a paid Apple Developer Program membership there is no Developer ID certificate and no notarization,
so macOS blocks a downloaded Loon the first time until it is allowed with Open Anyway
([install.md](install.md#open-a-build-macos-blocks)). The Homebrew cask removes the quarantine mark after
installing, so a Homebrew install opens straight away, as other unnotarized apps' taps do. The official
Homebrew catalog no longer accepts apps that are not notarized, so the cask lives in Loon's own tap.

macOS remembers each person's answers about the camera, the microphone and their folders by the app's
designated requirement. An ad hoc signature names that build's code hash, so every update would be asked
about again. A certificate is named by its hash, so as long as every release is signed with the same
certificate, the answers carry over. That is why Loon's releases use one self-made certificate kept for good,
and why the release script refuses another signer unless `--new-signer` is passed. Login Keychain items are
different: macOS ties them to the build's code hash unless Apple issued the certificate, so each update asks once
for the Mac's password before it reads the key to a profile's passwords ([macos.md](macos.md#passwords)).

`scripts/make-signing-certificate.sh` made that certificate, once: a 3072-bit RSA key and a code signing
certificate named "Loon Release Signing", valid for 30 years, added to the login keychain so that
`/usr/bin/codesign` may use the key without asking, with an encrypted PKCS #12 backup. It changes no trust
settings, and refuses to make a second certificate of the same name. Run it again only if the certificate and
its backup are both lost, knowing that every person is then asked about their permissions again.

```sh
LOON_SIGNING_BACKUP_PASSPHRASE=... scripts/make-signing-certificate.sh --backup "Loon Release Signing.p12"
```

Read the passphrase into the variable rather than typing it on the command line, so it stays out of your
shell's history. Keep the backup and its passphrase somewhere other than the Mac that releases. To release
from another Mac, open the backup in Keychain Access, enter the passphrase, and add it to the login keychain;
the first signing then asks once whether `codesign` may use the key.

`codesign -d -r- /Applications/Loon.app` shows the designated requirement of an installed Loon, and the
release's `release.json` records it.

## Moving to a Developer ID

With an Apple Developer Program membership, releases can be signed with a Developer ID and notarized, so a
download opens without Open Anyway:

1. Add the **Developer ID Application** certificate to the keychain of the Mac that releases, and save a notary
   profile with `xcrun notarytool store-credentials loon-notary --apple-id ... --team-id ...`, which keeps an
   app-specific password in the keychain under that name.
2. Release once with both and `--new-signer`, since the signer changes:
   `LOON_SIGN_IDENTITY="Developer ID Application: ..." LOON_NOTARY_PROFILE=loon-notary scripts/release-macos.sh --new-signer`.
   Notarizing uploads the disk image to Apple and waits for its answer, usually a few minutes. Later releases
   need no `--new-signer`, because a Developer ID's designated requirement names its team, not one certificate.
3. Say in that release's notes that macOS asks once more about the camera, the microphone and folders.
4. Publish as before. The `loon.rb` of a notarized release has no quarantine step. Loon can then also be
   offered to the official Homebrew catalog.

## Verifying a download

In the folder holding the download and `SHA256SUMS`:

```sh
shasum -a 256 -c --ignore-missing SHA256SUMS    # prints "Loon-VERSION-BUILD.dmg: OK"
spctl -a -vv -t open --context context:primary-signature Loon-VERSION-BUILD.dmg
```

A notarized image is "accepted" with "source=Notarized Developer ID". A release signed with Loon's own
certificate is "rejected" by `spctl`, like any app that is not notarized; `codesign -d -r- Loon.app` names the
certificate's hash, which is the same for every release.

`--ignore-missing` skips the files you did not download; with every file there, `shasum -a 256 -c SHA256SUMS`
checks them all. After copying Loon to Applications, `spctl -a -vv /Applications/Loon.app` says the same of the
app. An ad hoc release is "rejected" by `spctl` too; its checksum still verifies.

## The website

The launch page lives in `site/`: the home page, the Arc backup guide and the request board, their stylesheet, a small
script, the paintings in `site/art/`, the type in `site/fonts/` and the small working Loon in `site/demo/`, with no build
tools. The home page is [cream paper and a serif in a short order](#the-page): a headline and Download, then the small Loon
on the lake painting. The rest of the site - Coming from Arc, Get Loon and Contact, in `id="parts"` - opens as pages inside the small Loon. Without JavaScript a still picture of it shows
(`demo/still.jpg`, a screenshot to take again after a change to its look) and those parts follow on the page. The page's
earlier addresses (`#tour`, `#more`, `#cost`, `#install`, `#support` and others) lead to the part that took them in.
[The small Loon](#the-small-loon) says what works in it. The site plays no video.

The links to the board of requests, and the line that every feature request will be solved within a week with its link
there, carry `data-when="board"` and stay hidden until `build.sh --board` [publishes the board](#the-request-board); until
then the line's link opens an email.

What search engines and AI answers read: every page carries Open Graph tags and a `twitter:card` of
`summary_large_image` whose picture is `site/share.jpg`, 1200 by 630, the green painting laid out with the Loon icon and
"A tap-in from Arc." (picked from the site's own art, not redrawn), which `build.sh` copies into the site. The home page
and the Arc backup guide also carry `<!-- software -->`, where `build.sh` puts `site/software.jsonld`, a schema.org `SoftwareApplication` entry that names
Loon, its address, macOS, its price of 0 and its GitHub, X and Bluesky pages, so a machine can tell Loon from other
software of a similar name. `build.sh` writes `sitemap.xml` from each page's canonical link; `site/robots.txt` allows every
crawler and names it. The 32-character `.txt` file in `site/` is the site's [IndexNow](https://www.indexnow.org/) key,
public by design: after a change to the pages goes live, one request asks Bing and the other IndexNow engines to read
them again:

```sh
key="$(basename site/[0-9a-f]*.txt .txt)"
curl -fsS -H 'Content-Type: application/json' https://api.indexnow.org/indexnow -d "{\"host\":\"loonbrowser.com\",\"key\":\"$key\",\"urlList\":[\"https://loonbrowser.com/\",\"https://loonbrowser.com/arc-backup.html\",\"https://loonbrowser.com/requests.html\"]}"
```

`.github/workflows/pages.yml` publishes it with GitHub Pages from the public repository on each push to
`main` that changes `site/` or `.github/FUNDING.yml` and each time a release is published or deleted. Pages
deploys only from `main`, so a release's run starts a fresh run on `main`, which deploys. Its Download button
reads Coming soon until the repository has a published release, its Homebrew line stays hidden until
`picturesuo/homebrew-tap` has a `loon` cask, and its Sponsor Loon link opens an email instead of
GitHub Sponsors until the repository has `.github/FUNDING.yml`, which is added once the GitHub Sponsors profile exists;
the workflow checks all three when it builds.

What the page says of a release comes from the release: `build.sh` reads the latest one with `gh`, points its
Download buttons at its disk image and fills in the version, the size and `release.json`'s `minimumSystemVersion`. The steps for
an app macOS stops once show until `release.json` says `notarized`, and the warning about the optional Chromium engine
until a release's notes no longer say that its engine "predates" Chrome's security updates. What `gh` cannot read keeps the
warnings, and the buttons link to the latest release's page.

The page's address is `loonbrowser.com`. It is served by the `loonbrowser/loonbrowser.github.io` repository's
GitHub Pages site with `loonbrowser.com` as its custom domain, so GitHub sends `loonbrowser.github.io` there
with a permanent redirect and serves it over HTTPS. That repository's own workflow checks out this repository's
`main` and builds `site/` the same way on a push there, by hand and on an hourly schedule, so the page is edited only
here. GitHub starts scheduled runs late when it is busy, by 4 to 11 hours on some days, so a change here or on the board
can wait that long to show. The domain's
DNS answers from Cloudflare: the apex holds GitHub Pages' four A and four AAAA addresses and `www` is a CNAME to
`loonbrowser.github.io`, all unproxied so GitHub can issue the certificate. This repository's own Pages site
builds with `--forward-to https://loonbrowser.com`: each page then only sends visitors to the same page there. A daily run notices the switch. The page's icon files are the winter loon in a hat for the season;
`site/plain/` keeps the plain loon's, unpublished, to copy back. To see the page locally, build it and serve
the folder:

```sh
site/build.sh --release --cask --sponsors --sign-up
python3 -m http.server --directory site/_site
```

### The page

The home page, `site/index.html`, is cream paper with dark navy words, headings in Fraunces, a small red label over each
in DM Mono and the buttons in Bricolage Grotesque. No text is in capitals: headings, labels and buttons are in sentence
case; `site/demo/layout.test.mjs` checks both pages for it. In order:

1. "Loon 0.1.2 · Free for Mac" (the version once there is a release), the headline "The Arc replacement for Mac.", Download for Mac and the lines under it.
2. The lake painting as a rounded wallpaper with the small Loon and its guide on it, `id="try"`, which also holds the marks
   for the page's earlier addresses.
3. A letter of three sentences with marker highlights: Arc stopped, Loon keeps them going, one click, free and open
   source, no account.
4. Words beside a painting, twice, sides swapped: `green`, A tap-in from Arc, with the Arc backup guide; `slope`, no
   account and no tracking, with the privacy page.
5. Two finished ads side by side (one on a phone): `desk`, the loon asleep on a messy desk, and `day`, Loon at dawn,
   noon and night.
6. Free and open source, beside `field`: who builds Loon (Minnesota-based students at Harvard College, named as a group,
   never by name), the promise that every feature request will be solved within a week with a link to the board, Coming
   from Arc, sponsoring, the code, and Download for Mac.
7. The last picture, `foot`, then the links and the line on who builds Loon, which also says Loon is not affiliated with
   Arc, The Browser Company or Harvard University.

- Show nothing that is not built, and no company's name or icon beyond Arc's name and the credits a work's license asks
  for.
- The type is Fraunces, Bricolage Grotesque and DM Mono, under the SIL Open Font License, whose text is beside each file in
  `site/fonts/`. The files are WOFF2, cut down to Latin letters and to the axes and weights the page uses (Fraunces at
  its softest), with fontTools' `varLib.instancer` and `subset`. Add no other typeface.
- Words and paintings rise in as they scroll into view (`site.js`, `.rise`), and the first screen rises once. Under
  Reduce motion nothing moves.
- The paintings are in `site/art/`: `lake`, `green` and `slope`, each a wide `.webp` of 3 to 2 and a `-tall.webp` of 9 to 16
  that a screen taller than 4 to 5 shows. `lake` is cut to the wallpaper's shape with the loon above the small Loon;
  `green` and `slope` show at 3 to 2 on rounded panels. To change one, replace both files under the same names, then put
  their sizes and an `alt` in `site/index.html`. Keep each file under 300 KB. They were drawn by code, so do not call them
  painted by hand.
- `foot` is the page's last picture: a band of 2.35 to 1 on a computer and a square `-tall` on a phone, each cut from one of
  Loon's own paintings with the loon in view.
- Every loon in these pictures has a white eye with a dark pupil looking ahead and a short, thick beak. A small dark eye
  beside a thin, pointed beak looks like an insect from afar, so draw no loon with that eye and beak again.
- `field`, 2160 by 1440 with a 1140 by 1080 `-tall`, is the picture beside the closing list: a slim loon painted in thick strokes inside a
  Loon window open at loonbrowser.com. Astra, an image model, made it; its window's made-up address was changed to
  loonbrowser.com, its loon's eye and beak were repainted by code, and its sidebar was redrawn like the ads' below. It
  shows at 3 to 2 beside its words.
- `desk` and `day` are finished ads with their own words, "Loon, Browser for Mac", so they have no headline. They came
  ready-made. Each Loon window's sidebar was redrawn from the app's own sidebar, with spaces, a folder and sample tab names
  only, and plain color boxes for favorites and tab icons in place of real sites. Each `day` window is 90 px taller and the
  `desk` lake is about 8% wider, so the sidebars have the app's tall, narrow proportions. Everything else is the ad as it
  came. Each is a 1448 by 1086 `.webp` with a 1080 by 1350 `-tall` that shows it whole between bands of its own edge
  color.

### The small Loon

`site/demo/demo.js` draws a small Loon that works: its spaces, the launcher (T, since a browser keeps ⌘T for itself),
dragging a tab to the page's left or right third to split, folders, favorites, Peek, Site Controls and a web search. The
guide under it shows one of eight steps at a time, does it for the visitor on Show me, and ticks it once it is done.

- A favorite or a pinned tab opens its page, and two or three can sit side by side. Mail, Videos and Music open plain
  drawn pages with made-up people, videos and playlists: put in no real mail, thumbnail, song title or cover.
- picturesuo.com loads live, when a visitor opens it and not before.
- Otherwise nothing is fetched until a visitor searches. The search goes to Wikipedia's search API and a chosen result to
  its page summary, since a web page cannot read a search engine's results. A link under the results opens the same search
  on DuckDuckGo in a new tab.
- Every space shares the pinned tabs and folders, as in the app.
- <a id="icons"></a>**Icons.** No company's name or icon is in the small Loon. A sample site is a box of its own color in
  place of an icon, at a made-up `.example` address (`SITE` at the top of `site/demo/demo.js`); only Loon's own sites keep
  their icons. Wikipedia and OpenStreetMap keep their real addresses, since the words and the map shown are theirs.
- Wikipedia's words, the photo and the OpenStreetMap map each carry a link and a credit line; keep them.
- The sidebar shows only what a person can make in the app they download, at the app's own sizes: every length is the
  app's in points times `--ld-u`, and its width is the app's for a window that wide (250 points, at most two fifths of the
  window and never under 180, as `SidebarWidth.shown`), set by `fitSidebar` in `demo.js`. On a phone the small Loon is
  narrower than the app's narrowest window (738 points), so there only the two fifths hold. The sizes and the colors are the first two blocks of `site/demo/demo.css`, the spaces'
  icons and accents are in `S` in `demo.js`, and `SitePageTests` holds the main ones to the app's. Leave a planned look out
  until it has shipped.
- The rest is drawn by hand after the app, so a change to the look of the launcher, split header or Peek bar is made here
  too.

`SitePageTests` use it in WebKit, with stand-ins for Wikipedia and for `gh`. They also measure the page at phone to
desktop widths: nothing scrolls sideways and no heading leaves its last word alone.

### The sign-up form

The form at `#join` takes an email address for a message when a new Loon is out. It makes no account. It carries
`data-when="sign-up"`; `build.sh --sign-up` shows it, and both workflows that build the site pass it. Without it `#join`
opens Contact, the page it belongs to.

`site/join/` is the service behind it, a Cloudflare Worker with one D1 database, on Cloudflare's free plan. The page
needs this of `https://join.loonbrowser.com`:

- `POST /join` adds an address and `POST /leave` deletes it. Undo and Leave any time both use `/leave`. Buttondown posts
  to `/left` ([below](#sending-a-release-email)).
- Each post is an ordinary form with `email` and `website`. `website` is a trap that people never see, so a post
  that fills it is refused.
- Both give the same answer whether or not the address was on the list, so nobody can test who signed up.
- Except at `/left`, only a post whose `Origin` is `https://loonbrowser.com` is answered, and 1,000 sign-ups a day are
  taken (`JOINS_PER_DAY` in `worker.js`). One for an address already listed counts too, or the count would tell who is.
- The page's script reads only whether the status is a success, so the answer needs an `Access-Control-Allow-Origin`
  for the site. Any other status, or none in 15 seconds, shows "Try again."
- Without JavaScript the browser goes to the answer itself, so it should be a page a person can read.

`SitePageTests` also build the page both ways and use it in WebKit against a stand-in for the service.
`node --test site/join/worker.test.mjs` runs the service itself over SQLite.

### Loon's numbers

The same service counts visits and saves download totals, and `GET /numbers` shows them as JSON for the last 7 UTC days
to a request carrying `Authorization: Bearer` and the `NUMBERS_KEY` secret; anything else gets 403. The Loon maker's
daily review reads it.

- **Visits.** `count.js`, which every page loads, posts `page` (the path) and `from` (the linking site's host, or empty)
  to `POST /seen` once each time a page opens on loonbrowser.com, and never on another address, so local copies and
  tests count nothing.
  Only a post whose `Origin` is the site counts. Each `visits` row is one UTC day, page and host with its number of views.
- **Downloads.** At 05:55, 11:55, 17:55 and 23:55 UTC the cron trigger reads GitHub's public releases list for `picturesuo/loon` and saves
  each release's running `download_count` of its `.dmg` (new installs), `.zip` (updates Loon installed) and `appcast.xml`
  (about one read a day per running Loon, and one by step 2 of [publishing](#publishing-a-release)) as that day's
  `downloads` rows, each run overwriting the one before. A day's downloads are its totals minus the day before's. A day
  GitHub refuses all four times has no rows.
- **Sign-ups** are never in it: a total that leaked would tell someone whether an address they typed was new.
- **The free plan.** A view writes 2 rows. 40,000 views a day are counted (`VIEWS_PER_DAY` in `worker.js`), which leaves
  room in the free plan's 100,000 rows written a day for 1,000 sign-ups, and a day makes at most 200 view counts
  (`COUNTS_PER_DAY`); views from further sites go into one count named `*`. The free plan's 100,000 requests a day are the whole account's, and every view
  uses one, counted or not: past them sign-ups, leaving, Buttondown's `/left` messages and the request board fail until
  midnight UTC.

To start the numbers in the account that already runs the sign-up list, run `schema.sql` again, which adds only the
missing tables, set the key with `npx wrangler@4.177.0 secret put NUMBERS_KEY` (a long random value, kept where the
daily review reads it), then deploy. Without the key `/numbers` answers nobody.

To set the service up in a new account, sign in with `npx wrangler@4.177.0 login`, then from `site/join/`:

```sh
npx wrangler@4.177.0 deploy                                            # makes the database, the Worker and its address
npx wrangler@4.177.0 d1 execute loon-join --remote --file schema.sql   # makes the tables; again later adds only new ones
```

The first deploy writes the new database's `database_id` into `wrangler.jsonc`. Undo that edit and do not commit it:
Wrangler finds the database by its name, and the id belongs to one account. After a change to `worker.js`, only
`deploy` is needed, once the [Buttondown secrets](#sending-a-release-email) are set.
[privacy.md](privacy.md#the-website) says what the service keeps: a change that keeps or logs more changes that page first.

### The request board

`requests.html` is the board, on the home page's paper and type: a contact banner with the promise that every feature
request will be solved within a week, the email button for support@loonbrowser.com and the middle time of the bug fixes,
then the Open and Done lists with votes, how long each item has been open, how long a fix took and which Loon has it.
`build.sh --board KEY` publishes it with its links on the home page and `board.json`, where KEY is the site key of the
[Turnstile](#the-request-boards-service) widget its votes use. Without the switch none of them is in the site.

The build reads `https://board.loonbrowser.com/board.json` and writes the lists into the page with `board.jq`, as plain
HTML with every text escaped, so reading the board loads nothing from another site (`count.js` only tells
`join.loonbrowser.com` of the view) and works without JavaScript.
`board.js` adds the tabs, Show all and the votes; Cloudflare's robot check loads at a visitor's first vote. When the
service does not answer, the page shows Loon's own items without votes. The numbers are as of the build.

`site/board.json` holds Loon's own items, one line each:

```json
{"id": "copy-link", "kind": "bug", "title": "The copy link button did not copy", "found": "2026-12-18T20:15:29Z", "done": "2026-12-19T07:23:54Z", "version": "0.1.1"}
```

- `id`: lower-case letters, digits and hyphens. A vote names it, so it never changes.
- `kind`: `bug` or `feature`. `title`: what was wrong or wanted, in a visitor's words.
- `found`: when the fault or the request was first written down, in UTC.
- `done`: when the pull request that fixed or built it merged, in UTC, or when it pushed its last version if it adds the
  line itself. Leave it out while the item is open.
- `version`: the first Loon release with it. Leave it out until that release is published; the page then says it comes
  with the next Loon. When a release is published, add its version to each done item it carries.
- An emailed item from the service can have a line too, under the service's id with `"email": true`, to mark it `done`
  or `"confirmed": true`, which drops "not confirmed yet" from an emailed bug.

A pull request that fixes a bug or builds a request on the board adds or changes its line itself
([CONTRIBUTING.md](../CONTRIBUTING.md#the-request-board)). The service
reads the published file: it counts only open items as what an email might repeat, so an email saying a fixed bug came
back becomes a new item, and it takes votes only on open items.

`node --test site/board/page.test.mjs` builds the page over the real `board.json` with a stand-in for the service.

### The request board's service

`site/board/` is the service behind the request board, a second Cloudflare Worker beside `site/join/`, with one D1
database, Workers AI and Turnstile, all on Cloudflare's free plan. When the day's free AI is used up, requests to it fail
and nothing is billed. `requests.html` uses it once `build.sh --board` turns the board on.

Once the support@ rule in Email Routing points to this Worker, mail to support@loonbrowser.com goes through it. The rule
still forwards, and the board takes no mail, until reading an email takes less than the free plan's 10 ms of processor
time; timed emails took 5 to 46 ms. Until then `privacy.md` says mail is only forwarded and nothing from it goes on the
board, and `requests.html` only asks people to email. Before the rule moves, `privacy.md` must say an AI run by
Cloudflare reads the email and writes a public summary, and that change must be live on the site first, so no real mail
reaches the AI while the public page denies it. Its steps once the rule moves:

1. The email is forwarded to the owner's mailbox, unchanged, before anything reads it. If that fails, the sender's mail
   server tries again. Nothing after it can lose an email.
2. An email that says "keep this private" stops there.
3. Its text, up to 32 KB, goes to the AI without the sender, quoted mail, signature, addresses, links and phone numbers.
   Pictures and other files are skipped. An email over 3 MB, or whose text is longer or cannot all be read, is not
   summarized: the free plan stops long work, and the unread rest could ask for privacy. The AI has no tools and fills in a form: bug,
   feature or neither, a title, one line, which item it repeats, and whether it is sure.
4. `mail.js` then throws the AI's words away if the form is wrong or they hold a link, an address, a phone number, any
   part of the sender's name or address, or six words in a row from the email. "neither", and a sure repeat, keep nothing.
5. At 15:00 UTC each day, summaries that passed join the public list with the day of the email and no time.

What the AI was unsure of, and any email whose summary was thrown away, waits off the board. The daily step tells the
owner once, in one email, with Show and Leave out for each. Those links open a page with a button, so a mail scanner that
opens them changes nothing. Where the summary was thrown away, the Show page asks the owner to write one. Without an answer
the item is deleted 30 days after its email.

A page needs this of `https://board.loonbrowser.com`:

- `GET /board.json` answers `{ "items": [{ "id", "kind", "title", "line", "day" }], "votes": { "<id>": <score> } }`. `kind`
  is `bug` or `feature`. `votes` has only items with a vote, Loon's own among them. Escape every text.
- `POST /vote` is an ordinary form with `item`, `browser` (the browser's own random number, as 32 lower-case hex digits),
  `vote` (`1`, `-1`, or `0` to take it back) and Turnstile's `cf-turnstile-response`, from `https://loonbrowser.com` only.
  Every vote and change needs a new Turnstile token. It answers `{ "score" }`, and 429 when the network has had its 3 votes
  on that item or 40 in all that day. A browser can always change its own vote.
- Loon's own items come from the site, which publishes `site/board.json` at `https://loonbrowser.com/board.json` in the
  [format above](#the-request-board). The service reads its items without `done` to know which can be voted on and
  what the AI should count as a repeat.

Loon's Help > Send Feedback… and Report a Bug… window ([macos.md](macos.md#feedback-and-bug-reports)) uses four calls,
each a POST of JSON, which a page's plain form cannot send and whose answers no page can read:

- `/account/code` with `email` emails a 6-digit code from support@loonbrowser.com through Resend's API. It lasts 15
  minutes and 5 tries, and a new one replaces it. Each mailbox gets 3 a day (an address and its +tag spellings
  together), each network 10 and the service 50 in all, half of Resend's free 100 emails a day. Past a limit it answers 429 with `until`, the next midnight UTC.
- `/account/confirm` with `email` and `code` answers `{ "key" }`, 32 random bytes in hex, which makes or replaces the
  address's account. A wrong code answers 400 with the tries `left`; a used, replaced or run-out one answers 410.
- `/report` with `email`, `key`, `kind` (`bug`, `idea` or `other`), `text` (up to 5,000 characters), `lines` (up to five)
  and an optional `picture` (a JPEG of up to 1 MB in base64) emails the owner through the `send_email` binding, from
  feedback@loonbrowser.com with Reply-To the person, and keeps nothing of it. Each account sends 10 a day.
- `/account/delete` with `email` and `key` deletes the account and any code waiting for the address.

A key the service does not know answers 401. Accounts hold the address, a SHA-256 code of the key and the day it was
proven; codes are kept only as SHA-256 too, beside their address, and the step that runs every minute deletes a code
within a minute of its 15 minutes. The day's limits are counted in `asks` with codes of the network and the address under
the day's key, deleted within a minute of midnight UTC with the vote limits.

The service keeps, for each vote, a one-way code of the browser's number and the item. For the daily limits it keeps a code
of the network address, whose key changes each day; both the key and the codes are deleted within a minute of midnight UTC.

`node --test site/board/worker.test.mjs` runs the service over SQLite with stand-ins for the AI, mail, Resend and Turnstile. To set
it up, do as for the sign-up service above, from `site/board/` with the database `loon-board`, and set three secrets:

```sh
npx wrangler@4.177.0 secret put OWNER              # the mailbox support@ goes to, already confirmed in Email Routing
npx wrangler@4.177.0 secret put TURNSTILE_SECRET   # of a Turnstile widget for loonbrowser.com
npx wrangler@4.177.0 secret put RESEND_KEY         # a Resend API key that may send from loonbrowser.com, for feedback codes
```

To add the feedback accounts to a board already running, run `schema.sql` again with
`npx wrangler@4.177.0 d1 execute loon-board --remote --file schema.sql`, which adds only the tables it does not have, set
`RESEND_KEY`, then deploy. The report email goes to `OWNER` from feedback@loonbrowser.com, which the binding can send
from as the daily step's email does from board@loonbrowser.com.

Set `OWNER` and `TURNSTILE_SECRET` before the support@ rule in Email Routing changes from forwarding to this Worker, or mail cannot be forwarded.
Its steps are Cron Triggers: the daily one and one every minute, which uses 1,440 of the account's 100,000 requests a
day and writes rows only when a code has run out or a day has ended. With the sign-up service's one, the account uses
three of the free plan's five. They need the account's workers.dev subdomain: Cloudflare makes one the first time the
Workers page in the dashboard opens, and refuses the schedules on deploy until it exists. `workers_dev: false` keeps
this Worker off it.
To take an item down, delete it and its votes by its id:

```sh
npx wrangler@4.177.0 d1 execute loon-board --remote --command "DELETE FROM items WHERE id = 'ID'; DELETE FROM votes WHERE item = 'ID'"
```

### Sending a release email

[Buttondown](https://buttondown.com) sends release emails from support@loonbrowser.com. It is free up to 100 people, then
$9 a month. Cloudflare holds the list; Buttondown holds a copy, which each release brings up to date:

1. Put everyone Buttondown shows as unsubscribed through Leave any time, in case their leave message never arrived.
2. Run `site/join/list.sh > ~/loon-list.csv`, outside the repository so that it cannot be committed, and import that file
   at Buttondown. People already there are left as they are.
3. Once the import has finished, which can take hours, run the same command again. Put everyone Buttondown shows who is
   not in the new file through Leave any time: they left meanwhile, or their delete there failed. Buttondown's own Delete
   button would keep a hidden record of them. Then delete the file.
4. Write the email, send Buttondown's test copy to yourself and read it. Then send it to everyone.

Leaving deletes an address from both. The site's Undo and Leave any time post to `/leave`, which deletes it here and then
at Buttondown. The link in an email makes Buttondown post to `/left`, which reads the address from Buttondown by its id and
does the same. If either service cannot be reached the answer is a failure: the page says to try again, and Buttondown
sends its message again up to 5 times. After 5 failed messages in a row Buttondown turns the webhook off and emails you.
Turn it on again and do step 1, because Buttondown does not send the messages that failed.

Set this up once, before the first email and in this order, or nobody can leave:

1. At Buttondown, turn off open and click tracking. Turn off the Portal too: it lets people change their address there,
   and leaving would then miss the old one here.
2. Make an API key that can write subscribers and nothing else, and a webhook that sends `subscriber.unsubscribed` to
   `https://join.loonbrowser.com/left` with a long random signing key.
3. From `site/join/`, set both secrets, then deploy. Each `secret put` asks for its value:

```sh
npx wrangler@4.177.0 secret put BUTTONDOWN_API_KEY
npx wrangler@4.177.0 secret put BUTTONDOWN_SIGNING_KEY
npx wrangler@4.177.0 deploy
```

A release email may count as commercial under the US CAN-SPAM Act, so treat it as one
([the FTC's guide](https://www.ftc.gov/business-guidance/resources/can-spam-act-compliance-guide-business)). Each needs:

- a true sender and subject line;
- a way to leave: the unsubscribe link Buttondown puts in each email, and a deletion for anyone who replies asking to
  leave instead. The law allows 10 business days and wants the link to work for 30 days after sending;
- a valid postal address: a street address, a post office box registered with the US Postal Service, or a private mailbox
  registered with a commercial mail receiving agency. Buttondown
  [lets its users print its own](https://buttondown.com/blog/can-spam-can-do): 304 S. Jones Blvd #3567, Las Vegas NV 89107.

To answer mail at support@loonbrowser.com from that address, add it under Gmail's **Send mail as** with
[Resend](https://resend.com)'s mail server.

### The Christmas look

`build.sh --christmas` dresses the page for Christmas: the icon is a loon in a Santa hat, the loons on the lake
wear one too, and the headline is "Arc left us a Christmas present: it shut down." Without it the page is as usual. Its parts carry `data-when="christmas"` and the ones they
replace carry `data-when="no-christmas"`.

Both workflows that build the page pass it only before January 25, 2027 (UTC), one month after Christmas Day 2026.
From that day the page is as usual with no further change. To show the
look longer or again, change that date in both workflows and check that each of its lines is true on the day it goes on.

`site/christmas.png` is `site/plain/christmas.svg` as a browser draws it at 408 by 408. Render it again after a change
to the drawing.

## Tests

`ReleaseScriptTests` run the script from a scratch git checkout on a small Loon.app compiled for the test: a
framework holding a dylib and two helper apps with different entitlements, laid out as the Chromium Embedded
Framework ships them. Signing is real and ad hoc, with no keychain identity. `codesign` and `hdiutil` run behind
recorders, and stand-ins for `xcrun` and `spctl` answer for Apple's notary service, so nothing is uploaded. They
check the signing order, each helper's entitlements, the image, ZIP, symbols, notes, records and sums, the
notarization steps and their order, the cask, and that an unsigned dylib, a dirty work tree, a shallow clone
without `LOON_BUILD_NUMBER`, a notary profile without a signing identity, a build number that does not go up, a
repeated notes id, notes over 1,000 characters and a signer other than the previous release's are each refused. The
tests that name a stand-in identity sign ad hoc through a `codesign` stand-in, which reports a certificate's designated
requirement.

`SigningCertificateScriptTests` run `scripts/make-signing-certificate.sh` with the real `openssl` and a
`security` stand-in, so no keychain is read or changed. They check the certificate, the backup and its
passphrase, that the passphrase is on no command line, and that an existing certificate or backup is refused.
Both are in the macOS suite, but `ReleaseScriptTests` are skipped without `LOON_ALL_SEEDS=1`. Run this after a
change to `scripts/release-macos.sh`, `macOS/App/Info.plist` or `macOS/App/Loon.entitlements`:

```sh
LOON_ALL_SEEDS=1 scripts/test.sh --package-path macOS --filter 'ReleaseScriptTests|SigningCertificateScriptTests'
```
