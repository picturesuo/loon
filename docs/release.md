# Releasing Loon

`scripts/release-macos.sh` makes everything a release needs in one command: a signed copy of Loon.app, a
disk image, a ZIP, the symbols, a checksum file and release notes. It uploads and publishes nothing.

```sh
scripts/release-macos.sh                                  # build, sign ad hoc, package; not notarized
scripts/release-macos.sh --app /path/to/Loon.app          # package an app built already
LOON_SIGN_IDENTITY="Developer ID Application: Example (TEAMID)" LOON_NOTARY_PROFILE=loon-notary \
  scripts/release-macos.sh                                # Developer ID signed and notarized
```

The release lands in `macOS/.build/releases/Loon-VERSION-BUILD` (or `--out DIR`, which must not exist yet)
and the script prints that path last. It is written to a hidden folder beside it first and renamed only when
every step passed, so a failed run leaves nothing behind.

## Options and environment

| Option or variable | Meaning |
|---|---|
| `--app PATH/Loon.app` | Release an app built already, with its `Loon.app.dSYM` beside it, instead of building one. The work tree may then hold changes; the release names its source `COMMIT-dirty`. |
| `--out DIR` | Write the release to DIR instead of `macOS/.build/releases/Loon-VERSION-BUILD`. |
| `--previous FILE` | The previous release's `release.json`. Without it, the script reads the one with the highest build in the folders beside the release folder, if any. |
| `--same-notes` | Allow the previous release's notes id again. |
| `LOON_BUILD_NUMBER` | The build number (`CFBundleVersion`). Unset, it is `git rev-list --count HEAD`, and a shallow clone is refused because it counts only the commits it fetched. |
| `LOON_SIGN_IDENTITY` | A code signing identity in your keychain, such as a Developer ID Application certificate. Unset, the release is signed ad hoc. |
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
   timestamp; with `LOON_SIGN_IDENTITY`, every signature gets a secure timestamp from Apple.
6. **Checks the signatures.** `codesign --verify --strict --deep` must pass, and every Mach-O file anywhere
   in Loon.app must carry this release's signature: one that is unsigned, carries only the linker's ad hoc
   signature, or (with `LOON_SIGN_IDENTITY`) is signed ad hoc fails the release. That catches code left in
   `Contents/Resources`, which `codesign` seals as data and Apple's notary service refuses.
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
10. **Writes the notes and records**: `release-notes.md` from `ReleaseNotes.json`, `release.json`, and
    `SHA256SUMS` over every file in the release folder, which it then checks with `shasum -a 256 -c`.

## The release folder

| File | What it is | Publish it |
|---|---|---|
| `Loon-VERSION-BUILD.dmg` | The disk image people download. | Yes |
| `Loon-VERSION-BUILD.zip` | Loon.app zipped, for an updater or a direct download. | Yes |
| `SHA256SUMS` | SHA-256 of every file in the folder. | Yes |
| `release-notes.md` | The notes' title and body under the version and build, and the macOS and Mac it needs, for a download page or feed. | Yes |
| `release.json` | Version, build, commit, notes id, minimum macOS, architectures, whether it was signed ad hoc and notarized, and the SHA-256 of the image, ZIP, symbols and notes. The next release reads it. | Yes |
| `Loon-VERSION-BUILD.dSYM.zip` | The symbols of this build, to symbolicate its crash reports with `atos -o Loon.app.dSYM`. | No: it holds build machine paths. Keep it with the release. |
| `Loon.app` | The signed (and stapled) app the image and ZIP hold. | Through the image or ZIP |

## What needs a Developer ID

Everything works without an Apple Developer account: the release is then signed ad hoc and not notarized,
and the script says so. That release is for testers. macOS blocks it when opened from a download, as from an
unidentified developer; a tester can allow it once with Open Anyway in System Settings > Privacy & Security.

For a release macOS opens without that block:

1. A **Developer ID Application** certificate from an Apple Developer Program membership, in the keychain of
   the Mac that releases. Name it in `LOON_SIGN_IDENTITY` (`security find-identity -v -p codesigning` lists
   the names). Signing then contacts Apple's timestamp service.
2. A **notary profile**: `xcrun notarytool store-credentials loon-notary --apple-id ... --team-id ...` saves
   an app-specific password in the keychain under that name. Name it in `LOON_NOTARY_PROFILE`. Notarizing
   uploads the disk image to Apple and waits for its answer, usually a few minutes.

## Verifying a download

In the folder holding the download and `SHA256SUMS`:

```sh
shasum -a 256 -c --ignore-missing SHA256SUMS    # prints "Loon-VERSION-BUILD.dmg: OK"
spctl -a -vv -t open --context context:primary-signature Loon-VERSION-BUILD.dmg
```

A notarized image is "accepted" with "source=Notarized Developer ID".

`--ignore-missing` skips the files you did not download; with every file there, `shasum -a 256 -c SHA256SUMS`
checks them all. After copying Loon to Applications, `spctl -a -vv /Applications/Loon.app` says the same of the
app. An ad hoc release is "rejected" by `spctl`; its checksum still verifies.

## Tests

`ReleaseScriptTests` run the script from a scratch git checkout on a small Loon.app compiled for the test: a
framework holding a dylib and two helper apps with different entitlements, laid out as the Chromium Embedded
Framework ships them. Signing is real and ad hoc, with no keychain identity. `codesign` and `hdiutil` run behind
recorders, and stand-ins for `xcrun` and `spctl` answer for Apple's notary service, so nothing is uploaded. They
check the signing order, each helper's entitlements, the image, ZIP, symbols, notes, records and sums, the
notarization steps and their order, and that an unsigned dylib, a dirty work tree, a shallow clone without
`LOON_BUILD_NUMBER`, a notary profile without a signing identity, a build number that does not go up and a
repeated notes id are each refused. The notarization test names a stand-in identity, which its `codesign`
stand-in signs ad hoc. They run in the macOS suite:

```sh
scripts/test.sh --package-path macOS --filter ReleaseScriptTests
```
