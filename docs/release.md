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
   release says what is new (the app shows notes whose id changed; see
   [What's New in a build](macos.md#whats-new-in-a-build)).
2. **Builds** with `scripts/build-macos.sh --output macOS/.build/release`, SwiftPM's release products
   folder, so the everyday build in `macOS/.build/app` stays as it is. `--app` skips the build.
3. **Numbers the release copy.** The copy of Loon.app in the release folder gets `CFBundleVersion` set to the
   build number and a `LoonSourceCommit` key naming the commit. The committed `macOS/App/Info.plist` keeps
   `0.1.1` build `1`, so two builds of the same source stay identical (`BuildHygieneTests`). The version,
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

1. Make the release with `LOON_SIGN_IDENTITY="Loon Release Signing" scripts/release-macos.sh` on the Mac that
   holds both keys. Check `shasum -a 256 -c SHA256SUMS` in the release folder.
2. On GitHub, make a release of `picturesuo/loon` tagged `vVERSION` (such as `v0.1.1`) from the commit
   `release.json` names, with `release-notes.md` as its text, and attach the disk image, the ZIP, `appcast.xml`, `SHA256SUMS`
   and `release.json` before marking it latest. Verify the feed at the fixed address
   `https://github.com/picturesuo/loon/releases/latest/download/appcast.xml` matches the signed file
   and the ZIP it names matches the checksum. Publishing as latest makes the update available to installed copies. Each published release needs a new version, since the tag is the version.
3. Copy `loon.rb` to `Casks/loon.rb` in [picturesuo/homebrew-tap](https://github.com/picturesuo/homebrew-tap)
   and commit it. The cask declares `auto_updates true`; use `brew upgrade --cask --greedy loon` to force a manual check.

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
and why the release script refuses another signer unless `--new-signer` is passed.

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

The launch page lives in `site/`: the home page and the Arc backup guide, their stylesheet, one script and the demo
clips (MP4 with a JPEG poster each), with no build tools. The home page is drawn as Loon's own window in its one light
look: the sidebar with six favorites, two spaces and their tabs, and the open tab's page beside it. Each page is a
section of `index.html` with its own `#address`. The script shows one at a time, or two in a split, and without
JavaScript the same sections make one scrolling page. The page's earlier addresses (`#tour`, `#more`, `#cost`,
`#install`, `#support` and others) open the page their part moved into. On a phone the favorites and tabs become two
strips above the page. [The window](#the-window) says what works in it.
`.github/workflows/pages.yml` publishes it with GitHub Pages from the public repository on each push to
`main` that changes `site/` or `.github/FUNDING.yml` and each time a release is published or deleted. Pages
deploys only from `main`, so a release's run starts a fresh run on `main`, which deploys. Its Download button
reads Coming soon until the repository has a published release, its Homebrew line stays hidden until
`picturesuo/homebrew-tap` has a `loon` cask, and its Sponsor on GitHub button stays hidden, with an email link in its
place, until the repository has `.github/FUNDING.yml`, which is added once the GitHub Sponsors profile exists; the
workflow checks all three when it builds.

What the Download page says of a release comes from the release: `build.sh` reads the latest one with `gh`, points the
button at its disk image and fills in the version, the size and `release.json`'s `minimumSystemVersion`. The steps for
an app macOS stops once show until `release.json` says `notarized`, and the warning about the optional Chromium engine
until a release's notes no longer say that its engine "predates" Chrome's security updates. What `gh` cannot read keeps the
warnings, and the button links to the latest release's page.

The page's address is `loonbrowser.com`. It is served by the `loonbrowser/loonbrowser.github.io` repository's
GitHub Pages site with `loonbrowser.com` as its custom domain, so GitHub sends `loonbrowser.github.io` there
with a permanent redirect and serves it over HTTPS. That repository's own workflow checks out this repository's
`main` and builds `site/` the same way, each hour and on demand, so the page is edited only here. The domain's
DNS answers from Cloudflare: the apex holds GitHub Pages' four A and four AAAA addresses and `www` is a CNAME to
`loonbrowser.github.io`, all unproxied so GitHub can issue the certificate. This repository's own Pages site
builds with `--forward-to https://loonbrowser.com`: each page then only sends visitors to the same page there. A daily run notices the switch. The page's icon files are the winter loon in a hat for the season;
`site/plain/` keeps the plain loon's, unpublished, to copy back. To see the page locally, build it and serve
the folder:

```sh
site/build.sh --release --cask --sponsors --sign-up
python3 -m http.server --directory site/_site
```

### The window

`site/site.js` runs the page as a window of Loon: its spaces, the launcher (⌘T, or T where a browser keeps ⌘T for
itself), dragging a tab to the page's left or right third to split, resizing and swapping a split, Peek from a link in
Trip notes, each space's color and icon, a sample Arc space that comes over and goes back with Undo, and a web search.
Five steps on the Welcome page do each thing for the visitor and tick once it is done.

- Nothing is fetched until a visitor searches. The search goes to Wikipedia's search API and a chosen result to its
  page summary, since a web page cannot read a search engine's results. A link under the results opens the same search
  on DuckDuckGo in a new tab.
- Email support only fills in a letter to support@loonbrowser.com for the visitor's own email app; the page sends nothing.
- It is drawn by hand after the app, so a change to the look of the sidebar, launcher, split header or Peek bar is made
  here too.

`SitePageTests` use it in WebKit, with stand-ins for Wikipedia and for `gh`.

### The Sign up tab

The Sign up page, `#join`, takes an email address for a message when a new Loon is out. It makes no account. The page, its
row in the sidebar and the link to it on the Welcome page carry `data-when="sign-up"`; `build.sh --sign-up` shows them,
and both workflows that build the site pass it. Without it `#join` opens the Welcome page.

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

To set the service up in a new account, sign in with `npx wrangler@4.177.0 login`, then from `site/join/`:

```sh
npx wrangler@4.177.0 deploy                                            # makes the database, the Worker and its address
npx wrangler@4.177.0 d1 execute loon-join --remote --file schema.sql   # once: makes the tables
```

The first deploy writes the new database's `database_id` into `wrangler.jsonc`. Undo that edit and do not commit it:
Wrangler finds the database by its name, and the id belongs to one account. After a change to `worker.js`, only
`deploy` is needed, once the [Buttondown secrets](#sending-a-release-email) are set.
[privacy.md](privacy.md#the-website) says what the service keeps: a change that keeps or logs more changes that page first.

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

`build.sh --christmas` dresses the page for Christmas: the icon is a loon in a Santa hat, the lake has snow, a lit tree
and loons in hats, the headline is "Arc left us a Christmas present: it shut down.", and a line promises a month of
building what people request. Without it the page is as usual. Its parts carry `data-when="christmas"` and the ones they
replace carry `data-when="no-christmas"`.

Both workflows that build the page pass it only before January 25, 2027 (UTC), one month after Christmas Day 2026,
because that line promises only the next month. From that day the page is as usual with no further change. To show the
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
repeated notes id and a signer other than the previous release's are each refused. The tests that name a
stand-in identity sign ad hoc through a `codesign` stand-in, which reports a certificate's designated
requirement.

`SigningCertificateScriptTests` run `scripts/make-signing-certificate.sh` with the real `openssl` and a
`security` stand-in, so no keychain is read or changed. They check the certificate, the backup and its
passphrase, that the passphrase is on no command line, and that an existing certificate or backup is refused.
Both are in the macOS suite, but `ReleaseScriptTests` are skipped without `LOON_ALL_SEEDS=1`. Run this after a
change to `scripts/release-macos.sh`, `macOS/App/Info.plist` or `macOS/App/Loon.entitlements`:

```sh
LOON_ALL_SEEDS=1 scripts/test.sh --package-path macOS --filter 'ReleaseScriptTests|SigningCertificateScriptTests'
```
