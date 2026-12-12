# Releasing Loon

`scripts/release-macos.sh` makes everything a release needs in one command: a signed copy of Loon.app, a
disk image, a ZIP, the symbols, a checksum file, release notes and the Homebrew cask. It uploads and publishes
nothing.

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

Run the macOS tests with every seed of the random-journey tests, which routine runs cut to a fifth, and the
download tests that need a disposable Mac or virtual machine ([Tests](macos.md#tests)):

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
   `0.1.0` build `1`, so two builds of the same source stay identical (`BuildHygieneTests`). The version,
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
10. **Writes the notes and records**: `release-notes.md` from `ReleaseNotes.json`, `release.json`, `loon.rb`,
    and `SHA256SUMS` over every file in the release folder, which it then checks with `shasum -a 256 -c`.

## The release folder

| File | What it is | Publish it |
|---|---|---|
| `Loon-VERSION-BUILD.dmg` | The disk image people download. | Yes |
| `Loon-VERSION-BUILD.zip` | Loon.app zipped, for an updater or a direct download. | Yes |
| `SHA256SUMS` | SHA-256 of every file in the folder. | Yes |
| `release-notes.md` | The notes' title and body under the version and build, and the macOS and Mac it needs, for a download page or feed. | Yes |
| `release.json` | Version, build, commit, notes id, minimum macOS, architectures, whether it was signed ad hoc and notarized, Loon.app's designated requirement (`null` when ad hoc), and the SHA-256 of the image, ZIP, symbols and notes. The next release reads it. | Yes |
| `loon.rb` | The Homebrew cask for this release: the disk image's URL on the GitHub release tagged `vVERSION`, its SHA-256, the Mac and macOS it needs, and, when the release is not notarized, a step that removes the quarantine mark from the installed app. | As `Casks/loon.rb` in the tap |
| `Loon-VERSION-BUILD.dSYM.zip` | The symbols of this build, to symbolicate its crash reports with `atos -o Loon.app.dSYM`. | No: it holds build machine paths. Keep it with the release. |
| `Loon.app` | The signed (and stapled) app the image and ZIP hold. | Through the image or ZIP |

## Publishing a release

1. Make the release with `LOON_SIGN_IDENTITY="Loon Release Signing" scripts/release-macos.sh` on the Mac that
   holds the certificate.
2. On GitHub, make a release of `picturesuo/loon` tagged `vVERSION` (such as `v0.1.0`) from the commit
   `release.json` names, with `release-notes.md` as its text, and attach the disk image, the ZIP, `SHA256SUMS`
   and `release.json`. Each published release needs a new version, since the tag is the version.
3. Copy `loon.rb` to `Casks/loon.rb` in [picturesuo/homebrew-tap](https://github.com/picturesuo/homebrew-tap)
   and commit it. `brew upgrade --cask loon` then finds the new release.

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

The launch page lives in `site/`: the home page and the Arc backup guide, their stylesheet, a small script
and the demo clips (MP4 with a JPEG poster each), with no build tools. The pages share picturesuo.com's book
face and paper, red on black at night. The home page is drawn as Loon's own window: a sidebar with Back and
Forward, an address pill, four favourites (Download, the source, the Arc guide and the support address), the
Loon start tab and numbered tabs 1 to 6, one per section, which open in a raised card beside it (keys 1 to 6,
Esc for the start tab). The start tab shows what Loon does, the Download button with the release's version and a
clip of Loon's window. On a phone the tabs become a strip of numbered keys above the card; without JavaScript
it is one scrolling page. Each tab keeps its `#address`, and the page's earlier addresses (`#tour`, `#more`,
`#cost`, `#install`, `#support`) still open the tab their part moved into. The script switches the tabs, plays
each clip only while its tab is open and remembers the Dark mode choice.
`.github/workflows/pages.yml` publishes it with GitHub Pages from the public repository on each push to
`main` that changes `site/` or `.github/FUNDING.yml` and each time a release is published or deleted. Pages
deploys only from `main`, so a release's run starts a fresh run on `main`, which deploys. Its Download button
reads Coming soon until the repository has a published release (`build.sh` then reads the release's version
with `gh`, or takes `--version`), its Homebrew line stays hidden until
`picturesuo/homebrew-tap` has a `loon` cask, and its Sponsor on GitHub button stays hidden until the
repository has `.github/FUNDING.yml`, which is added once the GitHub Sponsors profile exists; the workflow
checks all three when it builds.

The page's address is `loonbrowser.github.io`. That site is the `loonbrowser/loonbrowser.github.io` repository,
whose own workflow checks out this repository's `main` and builds `site/` the same way, each hour and on demand,
so the page is edited only here. Once `loonbrowser.github.io` answers, this repository's own Pages site at
`picturesuo.github.io/loon` builds with `--forward-to https://loonbrowser.github.io`: each page then only sends
visitors to the same page there. A daily run notices the switch. The page's icon files are the winter loon in a hat for the season;
`site/plain/` keeps the plain loon's, unpublished, to copy back. To see the page locally, build it and serve
the folder:

```sh
site/build.sh --release --cask --sponsors
python3 -m http.server --directory site/_site
```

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
Both run in the macOS suite:

```sh
scripts/test.sh --package-path macOS --filter 'ReleaseScriptTests|SigningCertificateScriptTests'
```
