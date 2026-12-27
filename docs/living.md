# Loon Living

A second, separate Mac app for the living web: one window where you type an address and browse in WebKit.
It is not part of Loon. Loon looks, behaves and stores data as before, and nothing you do in one shows in the
other, so you sign in to sites again here. Loon Living is a working name.

```sh
scripts/build-living.sh                                      # Living/.build/app/Loon Living.app, for this Mac only
scripts/test.sh --package-path Living                        # its tests
scripts/check-living.sh "Living/.build/app/Loon Living.app" macOS/.build/app/Loon.app   # it shares nothing with Loon
```

`scripts/release-macos.sh` never builds it, and no release or download includes it.

## What it keeps, and where

Everything is filed under its bundle identifier, `io.github.picturesuo.loon-living`, in your `Library` folder:

| What | Where |
|---|---|
| The library: the page to open next time | `Application Support/io.github.picturesuo.loon-living/library.sqlite` |
| Cookies, sign-ins and site data | `WebKit/io.github.picturesuo.loon-living` |
| The window's place on the screen | the app's own preferences |

It keeps no history. It never opens Loon's library, preferences or website data, and it leaves out the code that
moves data from Loon's earlier names. The program refuses to start under any other identifier. On its own it
connects to nothing: only the pages you open and the searches you type (Google) go out.

## The name

`CFBundleName` in `Living/App/Info.plist` is the only place the name is set for the app: menus, messages and the
`.app` file take it from there. The identifier and the folders above do not follow it, so a new name moves no data.

## Shared with Loon

| Code | What it gives |
|---|---|
| `LoonCore` | the library format (`LoonStore`), and what typed text opens and how an address is shown (`AddressInput`, `AddressDisplay`) |
| `LoonRuntime` | `PageLifecycle`, which decides what a page shows while it loads, fails or crashes |
| `LoonWebKit` (in `Packages/LoonRuntime`) | how a WebKit page is configured, its user agent, and what WebKit's errors mean |

Loon's own page class, `BrowserTab`, stays in the macOS package: it is tied to Chromium, extensions and downloads.

## Where parts attach

- **A page**: `LivingPage` is one page and its web view. `LivingLibrary.makePage()` makes another with the same
  sign-ins. `LivingWindowController.refresh()` puts the page's view into the window and is the one place to put
  something over or beside it.
- **The top row**: the window's toolbar. Add an identifier to `toolbarDefaultItemIdentifiers` and its item to
  `toolbar(_:itemForItemIdentifier:willBeInsertedIntoToolbar:)`.
- **The launcher**: there is none. `LivingWindowController.open(_:)` takes what a person typed, or a launcher's
  choice, and opens it; `openLocation(_:)` is the command to show it from.
- **History**: `LivingPage.onRecord` reports each page's address and title. `LoonStore.recordHistoryVisit` and
  `recordSiteVisit` already store visits in this app's library; nothing calls them until there is a way to see
  and clear them.

## Not there yet

Tabs, downloads (a link to a file says so), camera and microphone (always refused), find, zoom, and links to
other apps such as `mailto:`. A link meant for a new tab opens in the same page. A window a site opens, such as a
sign-in, gets a window of its own. A page can take over the app's keyboard shortcuts while it has the keyboard.
