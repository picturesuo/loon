# Architecture

How the shell's state is owned and where the code is heading. The machines, their tables and their
defects are in [state-machines.md](state-machines.md).

## Modules

- `LoonCore` (`Packages/LoonCore`): durable state: `LoonStore`, `Command`, the reducer, SQLite persistence; and `AddressInput`, what typed text opens and how an address is shown. It depends on system libraries only.
- `LoonRuntime` (`Packages/LoonRuntime`, new): pure session-state cores, one file per machine, and the pure layout functions the shell's views apply (`LauncherLayout`: where the launcher's card goes; `SidebarWidth`: how wide a stored sidebar width is shown). It depends on `LoonCore` only; no AppKit, no WebKit.
- `LoonWebKit` (a second product of `Packages/LoonRuntime`): the WebKit page rules Loon and Loon Living share: a page's configuration, its user agent and what WebKit's errors mean to `PageLifecycle`. It depends on `LoonRuntime` and WebKit, and names no storage.
- `LoonExtensions` (`Packages/LoonExtensions`): `ExtensionHost` on WebKit's extension controller. It depends on no other Loon module.
- `LoonChromium` (`macOS/Sources/LoonChromium`): an Objective-C++ bridge to the Chromium Embedded Framework (CEF): the engine's start and message pump, one request context per Chromium profile, `LCBrowser`, one page, and `LCSpotlight`, the time limit on Loon's calls and Chromium's own to macOS's Spotlight service. It exposes no CEF type to Swift.
- `LoonHelper` (`macOS/Sources/LoonHelper`): the executable Chromium starts its other processes from. It runs Loon's scripts in the page and reports typing and passkey requests back to the browser process.
- `LoonBrowser` (`macOS/Sources/LoonBrowser`): the shell. Its adapters run the cores' effects, and its views draw. It may depend on all the modules above.
- `Loon` (`macOS/Sources/Loon`): the executable. It depends on `LoonBrowser` only.

`Living` is a second app in a package of its own, on `LoonCore`, `LoonRuntime` and `LoonWebKit`; see [living.md](living.md).

## One owner per state

| State | Owner | Who may read it |
|---|---|---|
| The durable tree and settings | `LoonStore` | everyone, through `BrowserState` and `CommandEffects` |
| The app icon: the app-wide choice and the icon shown | `AppIconController` (the choice is in the app's defaults; the rule is the pure `AppIcon` in LoonRuntime) | the application menu's App Icon submenu, `StartView`, the About panel |
| A page's lifecycle | `PageLifecycle` core, hosted by `BrowserTab` | panes, sidebar, address field, through `addressURL` and `surface` |
| Page requests | `BrowserTab` (`prompts`, a queue of `PagePrompt`s; denial memory: `BrowserContext`). The planned `PromptQueue` core does not exist yet | the pane's `PromptBar` |
| Whether Touch ID may be offered after a sign-in: the sign-in under way in a tab, and the sites already offered | `PasskeyOffer`, one for each `BrowserTab`; the sites are in the profile's `PasskeyStore` | only `PasskeyOffer`; the offer itself is one of the tab's `prompts` |
| Which window shows which live tab, and archiving | `BrowserApplication` (`liveTabs`, `nodesOnScreen`, which `Command.archiveIdleTabs(keeping:)` spares) and each `BrowserWindowController` (`lastShown`). The planned `TabPresentation` core does not exist yet | `BrowserWindowController`, `WebAppWindowController`, `ContentViewController` |
| When a background page sleeps: when each live page was last on screen, and whether memory pressure lasts | `PageSleep`, hosted by `BrowserApplication` | only `PageSleep`, which calls `BrowserApplication.sleep(_:)` |
| Which page's video is in the small video window, and when one goes there or comes back | `SmallVideo` core in LoonRuntime, hosted by `SmallVideoController` with its `SmallVideoPanel`, which `BrowserApplication` owns and its private windows share | `PageSleep` and `BrowserApplication.nodesInUse`, through `holds(_:)` |
| Whether ad and tracker blocking is on, and the sites allowed per profile | `LoonStore` (`blocksAdsAndTrackers`, `adsAllowedSites`) | `ContentBlocking`, hosted by `BrowserApplication`, which adds or leaves out the compiled list on each page's own user content controller as the page's site changes |
| Profile runtimes | `ProfileRuntime` core, hosted by `BrowserApplication` | windows and `ExtensionsSettingsController`, through `context(for:)` |
| Sidebar editing | `SidebarEditing` core, hosted by `SidebarViewController` | the outline and its `NoticeView` |
| Extension action and popup | `ExtensionAction` core, hosted by `ExtensionCoordinator` | `ExtensionActionBar` |
| Downloads | `Downloads` core, hosted by `DownloadCenter` | `ShelfController`, `RecentFilesController`, `TrayButton` |
| Screenshots macOS saved, and which ones were already listed | `ScreenshotWatcher` (on its own queue), hosted by `BrowserApplication` as `screenshots` | `ShelfController`, `RecentFilesController` |
| Where the launcher's card sits, and the pane it opens into | `LauncherLayout` (a pure function of the window's measurements), asked by `CommandBarController` | `CommandBarView`, which applies the frame |
| How wide a stored sidebar width is shown | `SidebarWidth` (a pure function of the stored width and the window's width), asked by `BrowserWindowController` | the window's divider, `SidebarPeek`, `SpaceCustomizationController` |
| Window-local view state: scroll position, first responder, whether an empty window offered its launcher | the view controllers | the view controllers themselves |

## Page engines

Each profile names its engine (`Profile.engine`), chosen when it is made and never changed: WebKit, the
default, or Chromium. Everything above the page is shared by both: the sidebar, windows, split view,
launcher, `PageLifecycle`, `BrowserTab`'s page-request queue (`prompts`), `Downloads` and `PageSleep`, with the WebKit-only parts listed at the
end of this section.

- `BrowserTab` drives navigation through one switch (`issue(_:typedURL:)`) and feeds each engine's callbacks
  to `PageLifecycle` as the same events: a policy decision, a provisional start, a commit, a finish or a failure.
- `PageView` (`macOS/Sources/LoonBrowser/PageView.swift`) is what the page area, find bar, pictures, sleep and
  site icons ask of a page's view: find, a picture, a script, media state and the keyboard view. `PageWebView`
  and `ChromiumPageView` both conform, and a Peek hosts either.
- Chromium starts the first time a Chromium profile shows a page, never in a session with only WebKit pages.
  It runs on the main run loop through CEF's external message pump, and `LoonApplication` (the application
  object) adopts the protocol CEF needs for its event handling.
- A Chromium profile keeps its cookies and site data in its own CEF cache folder, `Chromium/<profile>`
  in the data folder, removed with the profile, and swept at launch if Chromium wrote to it after the removal.
- Loon's scripts (site name, site icons, media state) run in WebKit's own content world, which pages cannot
  see; Chromium runs them in the page's main world, so a page could observe or change their answers.
- The passkey script (`LoonPasskeyScript.h`) stands in for `navigator.credentials` in both engines, so it runs in the
  page's main world in WebKit too. Nothing it says is trusted: `PasskeyCenter` takes the page's address and frame from
  the engine, a separate script counts only clicks and key presses the engine marks as real, and `PasskeyPage` decides
  which sites that page may use.
- Both engines' clicked links go through one policy (`BrowserTab.opensLinkElsewhere`): a split for ⌥, a little
  window for ⌥⌘, a tab for ⌘, a Peek where Settings > General says so. Chromium would download a ⌥-clicked link and
  open a ⌥⌘-clicked one in a background tab, so the Loon Helper's script in each frame (`LoonHelper/main.mm`)
  hands those clicks to the shell first. The same helper reports each frame's media elements; Chromium's own
  mute silences a page, its DevTools Web Audio events say when a page's audio context runs, and it says when a page is
  first heard.
  `ChromiumPageView` takes over the drag types of Chromium's views, so a page or link over a drop place of the
  page area makes a split, and hands every other drag on to Chromium.
- Chromium profiles do not yet keep a tab's back and forward history when it sleeps or after a relaunch, run
  extensions, block ads and trackers, or play H.264, AAC or DRM media; the ready-made CEF build has no
  proprietary codecs. A private window's profile is always WebKit's.

## Pure cores

Each core is `reduce(state, event) -> (state, [effect])`. State, events and effects are `Hashable & Sendable`
values. A core holds no clocks, IO, randomness or framework types. Time, ids and remembered values (a
site's zoom, a denial) arrive in event payloads. Derived read functions, such as `addressURL` and
`surface`, are the only way views learn a core's state.

## Effect runners

Each host is a main-actor adapter. It feeds framework callbacks to its core as events, runs the returned
effects in order, and reports their results back as events. It queues callbacks raised re-entrantly inside
an effect, and delivers them after the effect's result. It never mutates core state directly.

## Views only render state

Views read derived functions and redraw when told. A view keeps no copy of machine state. A view sends
events, never effects.

## Deliberately not changing

- No restructuring of LoonCore (`LoonStore`, `Command`, the reducer, SQLite persistence); additive
  commands are allowed, as `archiveIdleTabs(keeping:)` for D10a was.
- AppKit, with WKWebView and CEF's views drawing pages. There is no SwiftUI rewrite.
- The window and controller structure.
- `ExtensionHost`'s API.
- `FlowTrace` and the benchmark harness.
- The hidden test style (`ShellTestCase`, `FixtureServer`).

## Migration order (every step ships on its own)

0. Flow signposts, benchmark harness, known-defect ledger (done).
1. Measured latency fixes that need no new architecture: one WebKit configuration per profile, no Library
   work while it is closed, selection changes restate only changed rows, one commit per split change,
   downloads rows reused, restored pages created after the window shows.
2. `PageLifecycle` (D01, D02, D03, D04, D15).
3. `PromptQueue` (D05). D05 is fixed in the shell; the core is not built.
4. `TabPresentation` (D10a, D10b). Both are fixed without the core (`archiveIdleTabs(keeping:)` and each
   window's `lastShown`); the core is not built.
5. `ProfileRuntime` (D06).
6. `SidebarEditing` (D07, D08, D13).
7. `ExtensionAction` (D09, D14).
8. `Downloads` (D12).

## Rule for each step

- Characterization tests come first.
- The step's defect tests stop being expected failures and pass.
- A seeded property test drives random event sequences through the core and checks its invariants.
- Thread Sanitizer and Swift 6 strict concurrency stay clean.
- The flow benchmark shows no regression.
- Details and tables live in [state-machines.md](state-machines.md).
