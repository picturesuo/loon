# Extensions in Loon

`Packages/LoonExtensions` hosts web extensions for the Loon browser on macOS's system WebKit,
using the public `WKWebExtension`, `WKWebExtensionContext`, `WKWebExtensionController`,
`WKWebExtensionTab` and `WKWebExtensionWindow` APIs (macOS 15.4+ SDK). It is a library: the
browser shell owns every dialog, popover and tab strip, and the host never shows UI.

The package builds and tests on its own:

```sh
cd Packages/LoonExtensions
swift build
../../scripts/test.sh   # swift test with a disposable home, keeping receipts
```

The Loon app ([macos.md](macos.md)) is the shell: it keeps one host per profile, gives every
browser and web app window an `ExtensionWindow` and every page an `ExtensionTab`, and provides
the Extensions page of Settings (a list with switches, and a page for each extension with its review, permissions and
sites, [macos.md](macos.md)), toolbar actions, popups and extension-opened tabs and windows.

## What it does

| Area | Behavior |
|---|---|
| Install | Accepts an unpacked folder or a `.zip`. The package is validated and copied into host-owned storage. Nothing in it runs during import. |
| Brought over | `install(from:origin:replacing:)` records where a copy came from (`ExtensionOrigin`: the browser, its id there and its version), as Import from Arc does ([import.md](import.md#extensions)). With `replacing`, a newer package takes an installed extension's place under the same id, so its extension storage stays; it ends disabled with every decision and private-window access cleared, as a fresh install. `capabilityReport(forPackageAt:)` reads the report for a folder before it is installed. |
| Permissions | Nothing is granted on install. Each API permission and host match pattern needs an explicit user decision (grant, deny, or reset, optionally expiring). Runtime prompts (`permissions.request()`, host access) go to the shell's delegate and are denied by default. A prompt can never grant more than was asked. |
| Capability report | Lists what the manifest requested (required and optional), whether WebKit recognized each request, what the user decided, the engine's manifest warnings, and declarative rule state. |
| Lifecycle | Enable, disable (keeps files, storage and decisions), uninstall (removes files, extension storage and decisions), restore on launch, and unload-all on profile close or quit. |
| Profiles | One `ExtensionHost` per profile. Each has its own controller, its own extension storage (persistent by default, keyed by profile id), and is attached to that profile's persistent website data store. A web view from another profile is refused. `ExtensionHost.removePersistentStorage(profileID:)` removes a deleted profile's extension storage through a controller of its own and throws unless WebKit then reports none stored. |
| Private windows | Private windows use a non-persistent data store. Extensions see nothing in them unless the user opts that one extension in. |
| Tabs and windows | The shell creates one `ExtensionTab` per tab and one `ExtensionWindow` per window and reports opens, activations, moves, closes and replacements through the host. The host keeps window membership, order and active tab consistent with the events it sends. URL, title and loading changes are observed automatically. |
| Actions | Toolbar action state (label, badge, enabled, popup) is reported per extension and tab. Running an action delivers a loaded popup web view to the shell, attributed to its extension and tab. |
| Menus | WebKit itself adds enabled extensions' page, link, selection and media items (`menus.create` or `contextMenus.create`) to a web view's right-click menu, below a separator; choosing one fires the extension's `onClicked`. `menuItems(for:)` gives the shell the items for a tab's own menu (the `tab` context), in install order; in a private window only extensions opted into private windows add theirs. |
| Shell requests | `tabs.create`, `windows.create`, `tabs.update`, `tabs.remove` and options pages are routed to the shell, attributed to the requesting extension. Anything the shell does not implement fails as unsupported. |
| Options page | `optionsPageURL(for:)` gives a loaded extension's `options_ui` or `options_page`, and `pageConfiguration(for:)` the configuration of a web view that may show it (`WKWebExtensionContext.webViewConfiguration`). WebKit refuses an extension's pages to a web view made with any other configuration, a browser tab's included (`NSURLErrorDomain` -1008), so the shell shows the page in a window of its own. |
| Native messaging | Refused. `nativeMessaging` is reported as withheld by the host. |
| Keyboard shortcuts | `command(for:inPrivateWindow:)` finds the enabled extension whose `commands` shortcut a key press is (WebKit's `WKWebExtensionContext.command(for:)`), first in install order, and the shell runs it with `performCommand`. A browser window offers each press to extensions before the page sees it. A press that is Loon's or the Mac's never runs one: any menu bar item's key equivalent, enabled now or not; the keys Loon's windows and macOS take for themselves (switching windows, Spotlight, the screenshot keys and the like, listed in `ExtensionShortcut`); and any press with only Control, perhaps with Shift, which text fields read as editing keys. Loon has no way yet to give an extension's command another shortcut, so a command whose shortcut is taken does not run from the keyboard. |
| Browser name | An extension's pages and service worker give the same browser name as a Chromium tab, `Chrome/<major>.0.0.0 Safari/537.36` (the Chromium Loon ships), through `Configuration.applicationNameForUserAgent`. Extensions read it to tell which browser they run in: with no browser name, Bitwarden's background stopped at start, and with Chrome's name it got further than with Safari's. |

## Import checks

Every entry in a folder or archive is checked before anything is copied:

- Paths must be relative, UTF-8, free of `..`, `.`, empty components, backslashes and control
  characters, and at most 24 levels deep. Paths that differ only by case or Unicode
  normalization are refused, because they would collide on the default macOS file system.
- Only regular files and folders are accepted. Symbolic links and special files are refused.
- Native executables (Mach-O and universal binaries) are refused.
- Size limits apply to the archive, each file, the unpacked total and the entry count
  (`ExtensionImportLimits`; defaults 128 MB archive, 64 MB file, 256 MB total, 20,000 entries).
- ZIP reading is a small built-in reader: stored and DEFLATE only; no encryption, ZIP64 or
  multi-disk archives. Each entry's local header must match the central directory, and
  decompression stops at the declared size and checks the CRC-32, so a lying header cannot
  expand past the limits.
- CRX files are refused, because this host does not verify CRX signatures.
- `manifest.json` must be a JSON object with `manifest_version` 2 or 3 and non-empty `name` and
  `version`. WebKit itself loads manifests without these and only warns.
- `__MACOSX/` folders and `.DS_Store` files are dropped. A single wrapping folder is unwrapped.

Copies are written fresh with mode 0644 (folders 0755), so nothing is executable, and extended
attributes from the source are not carried over. The user's original is never modified. A
refused install leaves nothing behind.

## WebKit behavior this host accounts for

These were observed in the engine tests on macOS 26.6 with the Xcode 27.1 SDK:

- **Unknown permissions are dropped silently.** `offscreen`, `userScripts`, `sidePanel`,
  `downloads` and made-up names disappear from `requestedPermissions` without an error. The
  capability report compares the raw manifest with what WebKit parsed so these show up as
  `unrecognizedByEngine`.
- **A clean load is not compatibility.** Missing `name` or `version` are warnings, not errors.
- **Declarative rule lists follow decisions only at load.** Granting `declarativeNetRequest` to a
  running extension does not start blocking, and revoking it does not stop blocking, until the
  extension is reloaded. The host reloads an extension with rules whenever a rule-relevant
  permission or any host access changes. A block rule needs only the `declarativeNetRequest`
  permission, not host access.
- **Unloading an extension while WebKit still reads its saved rules ends the app.** WebKit queues reads
  of an extension's session and dynamic rules whenever one allowed `declarativeNetRequest` or
  `declarativeNetRequestWithHostAccess` loads. An unload that overtakes them crashes WebKit in the
  app's process ([WebKit bug 305585](https://bugs.webkit.org/show_bug.cgi?id=305585), present in macOS
  26.6.2). The host therefore unloads such an extension only once a blank page of its own has read both
  sets through the same queues, usually well under a second and at most five. The extension counts as
  off at once, its next load and the removal of its data or files wait for WebKit, and
  `waitForUnloads()` says when WebKit is done.
- **Unloading the last extension can end a page that is loading.** Pages report their loads to the
  extension controller while an extension is loaded, and WebKit ends the process of a page whose report
  arrives after the last one is gone ([WebKit bug 328608](https://bugs.webkit.org/show_bug.cgi?id=328608),
  fixed in WebKit in October 2026, present in macOS 26.6.2). The host therefore loads an empty extension
  of its own beside the first one and never unloads it. It asks for nothing, stores nothing and is not
  among `installedExtensions`.
- **Blocking rules apply only to WebKit's own requests.** Site icons on another host are read by
  Loon outside WebKit, so a profile with an enabled extension allowed `declarativeNetRequest` or
  `declarativeNetRequestWithHostAccess` reads no such icon and makes no launch-time icon fetch; its
  pages' own-origin icons are still read inside the page, under the rules, and artwork already kept
  still shows.
- **Filtering readiness is not observable.** WebKit compiles rule lists asynchronously and
  reports no completion. The report therefore says `permittedUnconfirmed` once rules are
  allowed, never "active". The small synthetic rule took effect within about a second; large
  real rule sets (tens of thousands of rules) have been seen to take tens of seconds.
- **Non-persistent data stores are private.** A profile must use a persistent store; private
  windows get extensions only through the per-extension opt-in, which WebKit applies at load,
  so changing it reloads the extension.
- **Grants apply to open pages.** Granting host access or enabling an extension injects its
  content scripts into already-open matching pages without a reload.
- **Tab URLs need host access.** With only the `tabs` permission, `tabs.create` returns an empty
  `url`.
- **Background content is started on enable**, the way a browser starts an extension at install
  or launch, so its listeners are registered before tab and message events arrive.
- **A failing service worker never reports back.** When a worker throws or has a syntax error
  while starting, `loadBackgroundContent` never calls its completion. Enabling therefore waits at
  most `Configuration.backgroundStartupTimeout` (default 10 seconds), then returns with the
  extension loaded and a `loadError` saying its background did not start. If WebKit answers later, that answer replaces the error, unless the
  extension was disabled or reloaded in the meantime.
- **Restore does not queue behind other extensions' backgrounds.** `restore()` begins every enabled
  extension's load synchronously, in install order; each load draws a ticket at that moment, so the
  order is defined by the calls and not by how tasks happen to start. At most
  `Configuration.registrationConcurrency` (default 4) packages are read at once, always the
  lowest unfinished tickets. Registration with the engine (`controller.load`) happens in ticket order, that is
  install order, as reads complete; a slow read therefore delays the registrations after it, not
  vice versa. A ticket finishes when its registration returns or the load is abandoned, before the
  background readiness wait. Each wait is timed on its own and holds no ticket, so any number of
  slow or failing workers delays only themselves, and a content-script extension installed after
  them is registered without waiting for their timeouts. `restore()` itself still returns only after
  the last readiness wait ended. A disable, uninstall or unload during restore supersedes the
  extension's queued or in-flight load, and a late background answer for it is dropped. Completion
  order, not install order, decides when each extension's background hooks and load error are set.
  Registration order is the contract. The order in which different extensions' content scripts run
  on one page is not: the engine tests record the injection order for a repeated registration order, and
  it has been seen to differ between runs, so no extension may rely on it. This bounds Loon's own waiting, not the
  engine's: `controller.load` may start background content itself, a registration still costs
  WebKit time, a content script runs with its page, and a page that loads before its extension is
  registered misses its `document_start` scripts.
- **Uninstall clears data, not the record.** WebKit may keep an empty data record for an
  unloaded extension; its stored data is removed.

## Proof

`swift test` runs real WebKit in a hidden harness: the test process uses the `.prohibited`
activation policy, web views live in a borderless window parked off screen that is never
ordered front, every profile gets a fresh uniquely identified data store that is deleted
afterwards, and pages come from a loopback server owned by the test. The fixtures under
`Tests/LoonExtensionsTests/Fixtures` are small self-authored MV3 extensions.

| Test | What is shown in the engine |
|---|---|
| `testContentScriptMessagesServiceWorkerWithStorageRoundTrip` | A content script messages the service worker, which writes and reads `storage.local` and replies with the sender's tab and URL. |
| `testNothingIsGrantedByDefault` | An enabled extension with no decisions does not inject and raises no prompt; explicit grants make it work on the open page. |
| `testExplicitDenialOverridesRequest` | A denied host pattern keeps the content script out. |
| `testDeclarativeNetRequestBlocksOnlyOnceGranted` | Without the permission the script loads; after the grant the request never reaches the server; revoking and disabling both bring it back. |
| `testUnloadingARequestBlockerAsItLoadsWaitsForItsSavedRules` | A blocker whose permission is revoked, or which is turned off, right after it loads counts as off at once while WebKit keeps it until its saved rules are read, then lets it go; the process survives. Unloading it at once ended the process with signal 11. |
| `testAPageLoadingWhileTheLastExtensionIsTurnedOffStaysOpen` | A page whose frames load without pause stays open and goes on loading as the profile's only blocker is turned off, five times over. Without the host's own empty extension WebKit ended its process. |
| `testRemovingADeletedProfilesPersistentStorageLeavesOtherProfilesAlone` | A deleted profile's `storage.local` file and data records go; another profile's storage of the same extension stays; a profile that stored nothing has nothing to remove. |
| `testExtensionPagesAndWorkersGiveTheConfiguredBrowserName` | An extension page and its service worker give the browser name the host was configured with. |
| `testDisableAndReenableKeepStorageAndUninstallRemovesIt` | Disable stops injection; re-enable keeps `runtime.id` and storage; uninstall removes data and files; a reinstall starts empty. |
| `testUnknownAndUnsupportedPermissionsAreReported` | Made-up, engine-unsupported and host-withheld requests are reported; nothing is granted, least of all `<all_urls>`. |
| `testPrivateWindowsNeedPerExtensionOptIn` | Two installs of the same extension: in a private window only the opted-in one runs. Private tabs cannot be put on the profile store or moved to a normal window. |
| `testProfilesKeepExtensionsAndStorageSeparate` | Two profiles have separate ids and storage; an extension in one does not run in the other; cross-profile web views are refused. |
| `testActionPopupAndBadgeAreAttributedToExtensionAndTab` | A badge set by the worker arrives attributed to the extension and tab; running the action delivers the loaded popup for that tab, which reads the same storage. |
| `testTabAndWindowEventsAreCoherent` | Creation, activation, a move to another window (detach and attach with the same tab id), and closing fire in order; `tabs.query` matches the host model. |
| `testExtensionTabRequestsGoThroughTheShell` | `tabs.create`, `tabs.update` and `tabs.remove` reach the shell attributed to the extension; a private `windows.create` without opt-in is refused before the shell is asked. |
| `testConcurrentEnableLoadsOnceAndDisableWins` | Concurrent enables share one load; a disable during a load wins. |
| `testEnableAfterDisableDuringLoadStartsFreshLoad` | Disable, then enable again, while the first load is in flight: the first enable fails as superseded, the second loads the extension once and it runs. |
| `testPrivateAccessChangeDuringBackgroundLoadEndsLoaded` | A private-access change while background content is still starting reloads the extension, which ends loaded and enabled with no stale error, and its worker answers. |
| `testDecisionsAndEnabledStateSurviveRelaunch` | A new host over the same storage restores enabled extensions with their decisions. |
| `testBrokenServiceWorkerDoesNotBlockRestoreOfTheNextExtension` | Enabling an extension whose worker throws finishes within the startup limit and reports the error; on relaunch, restore still loads the extension after it, whose worker answers. |
| `ExtensionStartupTests` | On relaunch with 1, 3 or 5 failing workers (real WebKit), 1, 3 or 5 slow workers, 5 failing plus 5 slow, or silent backgrounds (test seam) installed before a content-script extension, that extension is registered and injects into a page opened right then while the workers' waits are still running; timings are recorded as receipts, apart from that causal assertion. Registrations follow install order even when reads finish in reverse, reads are bounded by the limit, a disable or unload during restore wins and late answers change nothing; the engine's content-script order across extensions is recorded and found to vary. |
| `testLateBackgroundResultsUpdateOnlyTheCurrentLoad` | Through a test seam in place of `loadBackgroundContent`: a late answer updates the current load's error, and a late answer for a reloaded or disabled load is dropped. The engine itself never delivers a late answer for a broken worker, so this path is not shown on real WebKit. |
| `ExtensionImportTests` | Traversal, mismatched local headers, links, oversize files and totals, entry counts, decompression bombs, bad checksums, truncation, native executables, case-only duplicates, CRX, bad manifests; a wrapped archive and a `/usr/bin/zip` archive install and run; copies drop executable bits and quarantine attributes. |

Set `LOON_EXTENSIONS_RECEIPTS_DIR` to a folder to save JSON receipts and PNG snapshots from these
runs; nothing removes them afterwards. Unset, nothing is saved.

To smoke-test an extension you have locally, set `LOON_EXTENSION_SMOKE_PATH` to its unpacked
folder or `.zip` and run `swift test --filter UserSuppliedExtensionSmokeTests`. It grants what the
package requests and the engine recognizes, loads a local page, and fails on load or runtime
errors. It does not check the extension's features, and no third-party package is part of
this repository.

## Chromium profiles

A Chromium profile ([macos.md](macos.md)) takes Chrome Manifest V3 extensions through the same
Settings > Extensions window, review and toolbar. `ChromiumExtensionHost` keeps the profile's list in
the same `extensions.json`, `packages/` and `staging/` folders as `ExtensionHost`, through the same
importer and checks; the shell talks to both through `ProfileExtensions`. Chromium runs the
extensions itself, in the profile's own request context, so each Chromium profile's extensions and
their storage stay in that profile.

| Area | Behavior |
|---|---|
| Install | As above, then Manifest V2 is refused: Chromium no longer runs it. Nothing is loaded into Chromium until the extension is turned on. An update or replacement keeps the extension's folders, so Chromium keeps its id and its storage: the old copy is turned off in Chromium, and the next turn-on loads the new files in its place. |
| Permissions | Chromium cannot withhold an API permission an extension's manifest requires, so the extension cannot be turned on until each one is allowed, and denying one later turns it off. Permissions Loon withholds (`nativeMessaging`) are left out of the copy Chromium loads instead. Chromium grants an optional API permission only through its own `permissions.request` prompt, which needs a Chrome window Loon's pages are not in, so the copy Chromium loads lists no optional API permission, and the shim sends `chrome.permissions.request` to Loon. Loon asks only for one of the extension's own pages the person has in front of them, its popup shown now or a page in a tab, and refuses others (a hidden page, the worker, a content script) as Chrome refuses a call outside a click. The question is Loon's own modal alert, the same one a WebKit profile's extension raises: it names the extension and each thing asked for, one question at a time, and only Allow grants; closing it or Don't Allow grants nothing and is not kept. A permission allowed there or in Settings is written into the copy as a required one and the extension is loaded again. That ends its pages before the page that asked hears the answer, so a popup that asked opens again, at its first page, and the extension goes on from its own start; asking again then finds the permission granted and answers at once. Asking for a permission or site the manifest does not list fails, as in Chrome. Site access follows the decisions: Chromium's "on click" access plus each allowed pattern, or all sites when `<all_urls>` is allowed. Chromium loads an unpacked extension with the manifest's whole site access, so when Loon first loads an extension, or loads one again that Chromium lost, the extension has that access for the moment before Loon narrows it to the allowed patterns. Clicking an extension in Loon's toolbar or opening its popup never grants `activeTab`: Chromium grants it only from its own toolbar, menus and commands, which Loon's pages do not use, so an extension that relies on it can do nothing in a page until its site is allowed. |
| Keyboard shortcuts | Chromium runs an extension's `commands` only in its own windows, so Loon reads each running extension's `suggested_key` (the `mac` one, else `default`, with Ctrl and Command as ⌘, MacCtrl as ⌃ and Alt as ⌥) and runs it for the selected tab: `_execute_action` opens its popup or clicks its button, and any other goes to `commands.onCommand` with the tab, through the bridge. The rule below on Loon's and the Mac's own shortcuts applies. |
| Loading | CEF has no extension API and its Alloy-style pages have no extensions page, so Loon opens Chromium's own `chrome://extensions` in a hidden Chrome-style window (a CEF Views window that is never shown, since CEF shows any other Chrome-style window whatever it is asked) in the profile's request context and uses the `developerPrivate` and `management` APIs that page has: developer mode, `loadUnpacked` (its folder dialog answered by Loon), enable, disable and site access. Chromium asks the person to confirm an uninstall that page requests, in a dialog a hidden window never shows, so Loon instead opens a page it writes into the loaded copy (`loon-bridge-shim/remove.html`), where the extension calls `management.uninstallSelf`, which needs no confirmation. That page opens as a plain page in a window off every screen, not a Chrome-style one: when the extension goes, Chromium would turn a Chrome-style window's only tab into the New Tab Page, which asks `www.google.com` for its doodle and suggestions; an extension that is off is first turned on with every site withheld, since its pages open only while it is on. The window closes 20 seconds after the last change. If the page takes more than 30 seconds to load, that turn-on fails with a message, the extension stays off with its choices kept, and the window closes; turning it on again opens a new one. Chromium remembers unpacked extensions in the profile and loads them at start; `restore()` corrects any difference. |
| Ids | Chromium names an unpacked extension after its folder's real path (or the manifest's `key`), so Loon computes the id before loading and keeps it in the record (`chromiumID`). |
| Tabs, windows and actions | Loon's pages are Alloy-style, so Chromium's own `chrome.tabs.query`, `chrome.windows` and `chrome.action` see no browser window. Each extension runs from a copy (`loaded/`) whose service worker and pages load a small shim first (`loon-bridge-shim/shim.js`, `ChromiumBridgePackage`); the worker is started by a small `loon-bridge-worker.js` beside the extension's own, so its relative addresses resolve as before, and the extension's own files are unchanged. The shim sends these calls to Loon's bridge extension, a fixed-id extension with only the `debugger` permission (used to read Chromium's tab ids), whose hidden page Loon answers from its own tabs and windows, however long that page takes to load, and opens again if it closes; until it is open, the shim tries a call again for up to ten seconds. The bridge opens only web addresses, `about:blank` and the asking extension's own pages, and refuses others such as `javascript:`, `file:` and `chrome:`. Without the `tabs` permission or access to its site, an extension sees no tab's address or title. A tab's id is Chromium's own once its page exists; a tab with no page, such as a blank or sleeping one, carries an id Loon makes until then, and Loon waits up to two seconds for a new tab's page before telling extensions it opened or was selected. Tab events (`onCreated`, `onActivated`, `onUpdated`, `onRemoved`), `windows.onFocusChanged` and `action.onClicked` go back the same way, each only to the extensions that listen for it, since each delivery wakes the extension's worker; an event before a newly started worker adds its listener is not sent, and a closed tab is named by the last id extensions heard for it. Content scripts, `runtime` messaging, `storage`, `tabs.get`, `tabs.sendMessage` and `declarativeNetRequest` are Chromium's own. |
| Toolbar | `ChromiumExtensionCoordinator` keeps each extension's title, badge, icon and popup per tab; the extension bar shows them and a click opens the popup in a popover. |
| Options page | `optionsPageURL(for:)` reads the manifest's `options_ui.page`, else `options_page`, as a `chrome-extension://` address of a running extension, which Loon shows in the same options window as a WebKit profile's, in the profile's request context. |
| Private windows | Not offered: private windows run on WebKit. |

`ChromiumExtensionTests` (the hidden browser) prove each in a Chromium profile with the fixtures
above: a content script answered by its service worker with storage, the badge it sets for the
tab, the toolbar popup with `tabs.query`, `windows.getAll` and `tabs.create`, a
`declarativeNetRequest` block, tab events reaching a worker, profile isolation, turning off and
uninstalling, a keyboard shortcut running its command while Loon's own ⇧⌘L does not, and an
optional permission asked for from the popup that only a yes on Loon's question grants. With `LOON_UBLOCK_LITE_PATH` set to an unpacked uBlock Origin Lite release, it also
shows that blocker stopping an ad request, which the test's Chromium sends to the fixture server
(`ChromiumEngine.hostResolverRules`). `ChromiumExtensionHostTests` cover the host with a stand-in
engine, and `ChromiumBridgePackageTests` the shim and ids.

## Limitations

- **Not Chrome parity.** WebKit on this macOS lacks `downloads`, `history`, `tabGroups`,
  `userScripts`, `offscreen`, `sidePanel`, `bookmarks`, `notifications`, `identity` and
  `management`, among others. Representative real extensions have run on this engine in an
  earlier scout; the tests here use synthetic fixtures only.
- **An extension shortcut that Loon or macOS already uses does not run**, and there is no way yet to
  give it another. Bitwarden's fill shortcut, Ctrl+Shift+L, is ⇧⌘L on a Mac, which is Loon's Show
  Library, so it does not run; its ⇧⌘Y opens its popup, and its ⇧⌘9 (generate a password) is free.
- **Bitwarden's "make default password manager" step in a Chromium profile ends early.** Loon asks,
  and Allow grants `privacy`, but Chromium must run the extension again to give it, so Bitwarden
  starts again from its welcome screen without changing the setting. With `privacy` switched on in
  the extension's review before it first runs, the step finishes.
- **Chromium profiles run Manifest V3 only**, and only the `tabs`, `windows` and `action` calls the
  bridge answers stand in for Chrome's browser windows; others that need one, such as `tabGroups`
  or `sidePanel`, find none.
- **No store and no CRX.** There is no Chrome Web Store download, update checking, or CRX
  signature verification.
- **No native messaging**, so password-manager extensions that need a desktop app bridge will
  not fully work.
- **Filtering readiness is unconfirmed by design** (see above). A shell that wants
  "protection warming up" UI has no engine signal to end it.
- **Hidden tests are not a daily-driver or security audit.** They prove engine behavior for the
  scenarios listed, not production signing, sandboxing, update channels or long-tail
  compatibility.
