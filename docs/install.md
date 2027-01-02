# Installing, updating and removing Loon

Loon's releases are published on the Releases page of
[github.com/picturesuo/loon](https://github.com/picturesuo/loon/releases). Releases are signed with Loon's own
certificate, not an Apple Developer ID, and are not notarized by Apple, so macOS needs one extra step the first time unless you install with Homebrew. Signed releases with Sparkle [update automatically](#update). What Loon connects to on its own is in [privacy.md](privacy.md).

| Way to install | First install | Each update |
|---|---|---|
| [Homebrew](#install-with-homebrew) (easiest) | one command | automatic on restart |
| [Disk image](#install-from-the-disk-image) | download, then allow it once in System Settings | automatic on restart |
| [From source](#build-from-source) | build with Xcode | pull and build again |

## Requirements

- A Mac with Apple silicon (M1 or later). The app is built for `arm64` only, so it does not run on Intel Macs.
- macOS 15.4 or later. WebKit's extension API starts at 15.4, so `macOS/Package.swift` and the app's
  `LSMinimumSystemVersion` both require it.
- To build: Xcode with the macOS 15.4 SDK or later, not only the Command Line Tools, `git` and CMake. The first
  build downloads the Chromium Embedded Framework, which Chromium profiles run on (about 115 MB), checks it
  against the SHA-1 pinned in `scripts/fetch-cef.sh`, and keeps it in `~/Library/Caches/loon-build/cef` for
  later builds ([macos.md](macos.md#requirements)). It downloads nothing else.

## Install with Homebrew

With [Homebrew](https://brew.sh) installed, run in Terminal:

```sh
brew install --cask picturesuo/tap/loon
```

Then open Loon from the Applications folder. It opens without a warning: Homebrew downloads the release's disk
image from GitHub, checks it against the SHA-256 in the cask, copies Loon to Applications and removes the
quarantine mark macOS puts on downloads. The cask lives in
[github.com/picturesuo/homebrew-tap](https://github.com/picturesuo/homebrew-tap). Installing it by its full name,
`picturesuo/tap/loon`, also tells Homebrew to trust that one cask from the tap, which Homebrew 6 and later
require for casks outside its official catalog.

For a manual update, run `brew upgrade --cask --greedy loon`. To remove the app, run `brew uninstall --cask loon`;
`brew uninstall --zap --cask loon` also deletes your Loon data (see [Remove Loon](#remove-loon)).

## Install from the disk image

1. Download `Loon-VERSION-BUILD.dmg` from the
   [Releases page](https://github.com/picturesuo/loon/releases/latest), open it and drag Loon to Applications.
2. Open Loon. macOS says it could not verify that Loon is free of malware; click **Done**.
3. Follow [Open a build macOS blocks](#open-a-build-macos-blocks) once.

To check the download first, see [Verifying a download](release.md#verifying-a-download).

## Build from source

```sh
git clone <this repository's URL> loon
cd loon
scripts/build-macos.sh
```

The script prints where the app is: `macOS/.build/app/Loon.app`. Beside it, `Loon.app.dSYM` holds the debug
symbols for reading crash reports from this build; keep it on your Mac and do not copy it with the app.
Without `--install` the script does not install or open the app. Nothing makes Loon your default browser
unless you ask: **Loon > Make Loon the Default Browser…** (or the sidebar's one-time offer) asks macOS, which
confirms first ([macos.md](macos.md#default-browser)). [macos.md](macos.md#build-and-run) has the build
options; `scripts/run-macos.sh` builds and opens Loon from the checkout without installing it.

## Install

1. Quit Loon if it is open (⌘Q).
2. Build and copy the app into Applications in one step:

   ```sh
   scripts/build-macos.sh --install
   ```

   It replaces only an earlier Loon at `/Applications/Loon.app` that is not running, refuses anything else at
   that path, and registers the copy with macOS. You can also drag `Loon.app` into Applications in Finder.
3. Open Loon from the Applications folder.

A build you made on the same Mac opens straight away.

## Open a build macOS blocks

A copy of `Loon.app` that came from another Mac, whether downloaded, sent or unzipped, carries a quarantine
mark. Because the build is not notarized, macOS refuses to open it the first time and says it could not verify
that Loon is free of malware. Control-clicking the app and choosing **Open** no longer gets past this on macOS
Sequoia and later. Only open a copy whose source you trust. To open it:

1. Open Loon once, and close the message with **Done**.
2. Choose Apple menu > **System Settings**, then **Privacy & Security** in the sidebar.
3. Scroll down to **Security**, where macOS says Loon was blocked, and click **Open Anyway** (**Open** on some
   macOS versions). The button shows for about an hour after you tried to open the app.
4. Click **Open Anyway** in the question that follows, enter your login password, then click **OK**.

macOS saves that copy of the app as an exception, so later it opens with a double-click like any other app.

## Update

With **Update Loon automatically** on in **Settings > General** (the default for releases with Sparkle),
Loon checks GitHub daily while running. It verifies the signed feed, downloads the full ZIP in the background
and verifies its signature. Then **Update available** shows at the foot of the sidebar: click **Restart** to install
the new version and reopen Loon with its windows and tabs. Or leave it, and the new version installs the next time
you quit; Loon never restarts or asks by itself. To check immediately,
choose **Loon > Check for Updates…**, even if automatic checks are off. While a downloaded version waits, that
command is off and **Restart** under **Update available** installs it.

If the command is missing, including in 0.1.0, update manually once to get the updater. With Homebrew,
run `brew upgrade --cask --greedy loon`. From the
disk image, download the new one, quit Loon (⌘Q), drag the new Loon to Applications, choose **Replace**, and allow
it once more as in [Open a build macOS blocks](#open-a-build-macos-blocks).

Every release is signed with the same certificate, so macOS keeps your answers about the camera, the microphone
and your folders from one release to the next.

To update a build from source:

1. Get the newer source (`git pull`).
2. Quit Loon (⌘Q).
3. Build and replace the app with `scripts/build-macos.sh --install`, or build with `scripts/build-macos.sh`,
   drag the new `Loon.app` into Applications and choose **Replace**.
4. Open Loon. If Loon is your default browser, it stays so, because the new app is at the same path.

Your profiles, spaces, tabs, sign-ins, site data and extensions stay: they are kept in your Library folder, not
inside the app (see [Remove Loon](#remove-loon)). When the new build's notes changed, the sidebar shows a
What's New notice once, and **Help > What’s New in Loon** shows the notes at any time. A build from source is
signed ad hoc, so macOS may ask again whether it may use the camera, the microphone or your screenshots folder.

Going back to an older build is not always possible: once a newer build has upgraded the library, an older
build refuses to open it as made by a newer Loon ([core.md](core.md) lists each library version). Before
that upgrade, Loon copies the library as it was into the `Backups` folder beside it, and the older build opens
that copy; [macos.md](macos.md#using-loon) (Copies of the library) says how to go back to one.

## Remove Loon

Deleting the app leaves your browsing data behind. If you installed with Homebrew,
`brew uninstall --zap --cask loon` quits Loon and does steps 3 and 4 except the last two lines (`tccutil` and
`security`), moving the folders to the Trash. To remove Loon completely by hand:

1. If Loon is your default browser, choose another one first: Apple menu > **System Settings** >
   **Desktop & Dock** > **Default web browser**.
2. Quit Loon (⌘Q).
3. Delete `/Applications/Loon.app`, and the folder you built it in if you no longer need it. The build keeps
   the Chromium Embedded Framework it downloaded in `~/Library/Caches/loon-build`; delete that folder too
   unless you will build Loon again.
4. This deletes the [passkeys](macos.md#passkeys) Loon made and the [passwords](macos.md#passwords) it saved, for
   good, so first set up another way to sign in on those sites and keep the passwords you need somewhere else. Then,
   in Terminal, delete what Loon and macOS keep for it:

   ```sh
   rm -rf ~/Library/Application\ Support/Loon
   rm -rf ~/Library/WebKit/io.github.picturesuo.loon
   rm -rf ~/Library/Caches/io.github.picturesuo.loon
   rm -rf ~/Library/HTTPStorages/io.github.picturesuo.loon
   defaults delete io.github.picturesuo.loon
   rm -rf ~/Library/Saved\ Application\ State/io.github.picturesuo.loon.savedState
   tccutil reset All io.github.picturesuo.loon
   while security delete-generic-password -s "Loon Passwords" >/dev/null 2>&1; do :; done
   ```

| What | Holds |
|---|---|
| `~/Library/Application Support/Loon` | The library: profiles, spaces, folders, tabs and their saved history, archived tabs, History, visited sites for completion, settings, site zoom levels, site icons, passkeys, each profile's sealed passwords (`Passwords.sealed`), easels made in earlier builds, each profile's extension folder, the compiled ad and tracker list, Loon's copies of the library in `Backups`, and, in `Chromium`, each Chromium profile's cookies, sign-ins and site data and what Chromium keeps for all of them. |
| `~/Library/WebKit/io.github.picturesuo.loon` | Each WebKit profile's cookies, sign-ins and site storage, and extensions' saved data. |
| `~/Library/Caches/io.github.picturesuo.loon`, `~/Library/HTTPStorages/io.github.picturesuo.loon` | Caches and HTTP storage that macOS and WebKit may keep for the app. Sparkle also stages downloaded updates in the cache. |
| `defaults delete io.github.picturesuo.loon` | Loon's preferences file, `~/Library/Preferences/io.github.picturesuo.loon.plist`, which holds window positions, the **Loon > App Icon** choice, the automatic update setting and the last update check time. Deleting it through `defaults` also clears the copy macOS holds in memory. |
| `~/Library/Saved Application State/io.github.picturesuo.loon.savedState` | macOS's record of Loon's open windows. |
| `tccutil reset All io.github.picturesuo.loon` | Your answers to macOS's questions about the camera, the microphone and the Desktop, Documents or Downloads folder. |
| `security delete-generic-password -s "Loon Passwords"` | The key to each profile's passwords, one item for each profile in your login Keychain; the loop deletes them one by one until none is left. |

A copy of Loon built before it took these names kept the same things under `Loom` (or `Crest` or `CRS`) and
`io.github.picturesuo.crs`. The first launch of a newer Loon moves them to the names above
([macos.md](macos.md#compatibility-identifiers)); if you never opened a newer one, run the same commands with
the earlier names. Some of these paths exist only after Loon has used them, and deleting one that is not there
does nothing.

Loon leaves these alone, because they are your files: downloads in `~/Downloads` or the folder you chose, page
captures you saved, and screenshots. If you ran Loon with `--data-dir`, delete that folder too.
