# The shell's state machines

The macOS shell keeps session state in fields spread over its controllers. This page names each machine
those fields form: its states, events, transitions today and in the target, invariants, illegal
combinations, and late or stale input. Each claim is tied to code and to the known-defect test that proves
where today's code breaks it. The target cores live in `Packages/LoonRuntime`, one file per machine; the
module rules and the migration order are in [architecture.md](architecture.md).

Every line reference is to commit `a2ecca3`.

## Conventions

- References are `File.swift:line`. File names are unique. Directories:
  - `macOS/Sources/LoonBrowser/`: every shell file (`BrowserTab.swift`, `ContentViewController.swift`, `BrowserApplication.swift`, `BrowserWindowController.swift`, `SplitViewCommands.swift`, `SidebarViewController.swift`, `SidebarViews.swift`, `PagePrompt.swift`, `BrowserContext.swift`, `BrowserProfile.swift`, `ExtensionCoordinator.swift`, `ExtensionsSettings.swift`, `DownloadCenter.swift`, `DownloadsPanel.swift`, `WebAppWindowController.swift`, `WindowCommands.swift`, `PageArea.swift`, `BackgroundCheck.swift`).
  - `Packages/LoonCore/Sources/LoonCore/`: `Reducer.swift`, `Command.swift`, `LoonStore.swift`, `Model.swift`, `PageZoom.swift`.
  - `Packages/LoonExtensions/Sources/LoonExtensions/`: `ExtensionHost.swift`.
  - `macOS/Tests/LoonBrowserTests/`: `MultiPaneSplitTests.swift` and the suite each defect's row names.
- **Proven**: a test asserts the right behavior and is marked as an expected failure until the defect is fixed. **Suspected**: reasoning from the code only; each names the test or trace that would prove it.
- WebKit behavior claims are tagged:
  - **[API]**: follows from a public method signature, or from this code's own comments and tests. Certain.
  - **[WK]**: WebKit behavior known from outside this repo. Each has a probe test in section 0, and stays tagged until that probe runs.
- "Today" is the code at `a2ecca3`. "Target" is what the `LoonRuntime` core and its host do once the machine's migration step lands.

## Defect index

| ID | Test | Machine | Mechanism in one line |
|---|---|---|---|
| D01 | `test_D01_addressFieldKeepsTheCommittedPageWhileAPageInitiatedNavigationIsProvisional` in `PageLifecycleShellTests.swift`, fixed | 1 | `url` mirrors `webView.url`, which already names the provisional target (BrowserTab.swift:209, :158) |
| D02 | `test_D02_storeKeepsTheCommittedPageWhileAPageInitiatedNavigationIsProvisional` in `PageLifecycleShellTests.swift`, fixed | 1 | `recordPage` writes the provisional `url` with the old document's `title` on any KVO tick once one commit happened (BrowserApplication.swift:410-414) |
| D03 | `test_D03_crashViewReloadReloadsTheCrashedPageNotAnEarlierFailedAddress` in `PageLifecycleShellTests.swift`, fixed | 1 | crash leaves `pageError` set (BrowserTab.swift:510-515); `reload` checks `pageError` first and retries the failed URL (:289-291) |
| D04 | `test_D04_blockedPortErrorDoesNotStayOverAPageThatCommitsAfterIt` in `PageLifecycleShellTests.swift`, fixed | 1 | blocked port sets `pageError` with no WebKit call (:262-265, :253-258); the load in flight commits; `didCommit` never clears `pageError` (:459-467) |
| D05 | `test_D05_permissionPromptDismissedByNavigationIsNotRememberedAsADenial` in `PageLifecycleShellTests.swift`, fixed | 2 | commit dismisses prompts with `safeDefault` `.deny` (:465, :364-368); the caller cannot tell it from an answer and remembers it (:549); later asks are refused silently (:541) |
| D06 | `test_D06_extensionsSettingsOfADeletedProfileDoNotResurrectItsRuntime` in `ProfileRuntimeTests.swift`, fixed | 3 | settings' `host` calls `context(for:)` (ExtensionsSettings.swift:77), which recreates any profile's runtime and folders (BrowserApplication.swift:127-146, ExtensionHost.swift:100-102) |
| D07 | fixed; now `SidebarEditingTests.test_D07_unrelatedLibraryReloadKeepsAnInlineRenameInProgress` | 5 | was: `reload()` rebuilt the outline under the editor; `SidebarEditingCore` defers a reload until the rename ends |
| D08 | fixed; now `SidebarEditingTests.test_D08_sidebarWidthDragIsSavedAndKeptWhenTheSpaceChangesQuickly` | 5 | was: the width timer read `spaceID` and `sidebarWidth` when it fired; the core keeps the drag's width, one for every space, and saves it before a space switch |
| D09 | `test_D09_toolbarButtonShowsOnceItsExtensionLoadsWithoutWaitingForASlowerWorker` in `ExtensionActionTests.swift`, fixed | 6 | toolbar redraw only after `host.restore()` returns (BrowserApplication.swift:140-143), which waits every worker's start or 10 s timeout (ExtensionHost.swift:381-393, :274-306) |
| D10a | `test_D10a_idleArchivingKeepsATemporaryTabThatAWindowShows` in `TabPresentationTests.swift`, fixed | 4 | `.archiveIdleTabs` spares only `space.selectedNodeID` (Reducer.swift:268-271); a second window on the same space moved it |
| D10b | `test_D10b_switchingSpaceAndBackAfterOpeningAWindowedWebAppRestoresTheTab` in `TabPresentationTests.swift`, fixed | 4 | `openAppWindow` activates the app (BrowserApplication.swift:537 -> Reducer.swift:212); `restoreSelection` skips window-mode apps and selects nothing (BrowserWindowController.swift:336-343) |
| D11 | fixed; now `SidebarLightSelectTests.testAnotherWindowsRowShowsALivePagesTitle` | 4 | was: only the host window refreshed its row; `tabDidChange` now restates the row in every window of the profile |
| D12 | fixed; now `DownloadsPanelTests.test_D12_downloadRowIconRefreshesWhenTheFileArrives` | 7 | was: `configure` redrew the icon only when the item id changed; the row now keys its icon on `RowKey` (id and phase) |
| D13 | fixed; now `SidebarEditingTests.test_D13_dropRefusalHintInAnotherWindowClearsWhenTheDragEnds` | 5 | was: drag end cleared only the source window's hint; `BrowserApplication.sidebarDragDidEnd` tells every window's core |
| D14 | `test_D14_anotherPopoversCloseLeavesThePresentedPopupOpen` in `ExtensionActionTests.swift`, fixed | 6 | `popoverDidClose` ignores `notification.object` and closes every presented popup (ExtensionCoordinator.swift:203-207) |
| D15 | `test_D15_zoomChosenWhileTheFirstNavigationLoadsSurvivesItsCommit` in `PageLifecycleShellTests.swift`, fixed | 1 | zoom with no committed URL is not remembered (BrowserApplication.swift:464); `didCommit` applies the remembered zoom or 1 (BrowserTab.swift:463, :312-316) |

## 0. WebKit callback facts this page relies on

The probes become machine 1's first characterization tests (see its target).

| # | Fact | Tag | Probe test (for [WK] only) |
|---|---|---|---|
| W1 | Only six navigation-delegate methods carry a `WKNavigation!`: didStartProvisional, didReceiveServerRedirect, didCommit, didFinish, didFailProvisional, didFail (BrowserTab.swift:450-483) | API | - |
| W2 | `decidePolicyFor navigationAction` and `navigationResponse` (:379, :418), `didBecome download` (:431, :435), `webViewWebContentProcessDidTerminate` (:510), every WKUIDelegate prompt (:530-587) and every KVO (:192-202) carry no navigation | API | - |
| W3 | `webView.url` names a navigation's destination before it commits (comment BrowserTab.swift:76-78; D01 waits for `webView.url.path == "/slow-page"` while the title is still Page one) | API | - |
| W4 | `load`, `reload`, `goBack`, `goForward` return `WKNavigation?`; the `interactionState` setter (BrowserTab.swift:185) returns nothing, so a restored navigation is first seen at didStartProvisional | API | - |
| W5 | Swipe back and forward start navigations the shell never issued (`allowsBackForwardNavigationGestures = true`, BrowserTab.swift:170) | API | - |
| W6 | A replaced provisional navigation ends with didFailProvisional once the replacing `load()` has returned, before the new navigation's action policy and didStartProvisional; `isLoading` stays true across the switch. The code is `NSURLErrorCancelled` once its response policy was answered, but WebKitErrorDomain 102 while that policy is still unanswered (BrowserTab.swift:496-498 ignores both) | corrected: `testAReplacedProvisionalNavigationEndsCancelled` | Load A (held), load B, log every delegate callback with `ObjectIdentifier(navigation)` |
| W7 | A response turned into a download ends the navigation with didFailProvisional WebKitErrorDomain 102 (relied on at :497-498), after KVO `url` went back (nil with nothing committed) and `isLoading` turned false; the download callbacks are not ordered against those three | verified: `testAResponseThatBecomesADownloadEndsItsNavigation` | Same log on a `Content-Disposition: attachment` URL |
| W8 | `webView.url` changes inside `load()` itself (pending request URL), before it returns and before any delegate callback; KVO `url` and `isLoading` fire re-entrantly. `goBack` and the `interactionState` setter do the same; `reload` moves only `isLoading`. No delegate callback runs inside any of these calls | verified: `testURLChangesInsideLoad` | Observe `url` and record whether a KVO callback runs before `load()` returns |
| W9 | Same-document navigations produce no navigation-delegate callback and no `isLoading` change, only KVO `url` (with the view not loading). pushState and replaceState report nothing else; a fragment change also asks `decidePolicyFor navigationAction` first | corrected: `testSameDocumentNavigationsReportOnlyByKVO` | `history.pushState` on a committed page, log delegate callbacks and KVO |
| W10 | No probed callback had a nil `WKNavigation!`: a load, goBack (served from the back-forward cache, no response policy), reload and a restore from saved `interactionState`. Load, goBack and reload callbacks carry the object the call returned; a restore's navigation is one no call returned, first seen at didStartProvisional. Nil stays possible by the signature, but none was seen | corrected: `testWhichCallbacksCarryANavigation` | Restore a tab from saved `interactionState`, log whether `navigation` is nil at each callback |
| W11 | A navigation cancelled at the action policy (`.cancel`, BrowserTab.swift:391, :397, :404, :415) never gets didStartProvisional and gets no terminal callback, though `load()` returned a navigation; KVO `url` goes back (to the committed URL, or nil) and `isLoading` turns false | verified: `testANavigationCancelledByPolicyReportsNothingElse` | Shell-load a URL the policy cancels; log callbacks and `isLoading` KVO |
| W12 | When the content process dies with a provisional load in flight (its response received, with nothing committed or a page committed before), only `webViewWebContentProcessDidTerminate` arrives; the in-flight navigation gets no didFailProvisional or didFail. KVO then reports `url` nil, `isLoading` false and, when a page had committed, `title` "" | corrected: `testAProcessDeathDuringALoad` | Hold a slow load, SIGKILL the content process (as D03 does at :74-76), log the order |
| W13 | KVO `title` turns "" just before didCommit, while the navigation is still provisional (no "" step on a first load from no page); the new title arrives by KVO after didCommit, before or after didFinish | corrected: `testTitleAcrossACommit` | Log `title` KVO across a commit |
| W14 | Messages from one web content process arrive in order; across a process swap they do not order with the old process: a script message the leaving page posts in `pagehide` arrives before the next page's didCommit on the same site, but after it (before or after didFinish) across sites. `alert()` in `pagehide` never reaches the UI delegate | verified: `testAPromptFromTheLeavingPage` | Cross-site navigation while the old page calls `alert()` in `pagehide`; log arrival order |
| W15 | A page-initiated navigation (script `location.href`) asks the action policy, moves KVO `url` to its target (the view already loading at that change) and `isLoading`, and only then gets didStartProvisional with a `WKNavigation` no shell call returned; `url` names the target for the whole provisional phase | verified: `testPageInitiatedNavigationStartsWithAnUnknownNavigation` | A committed page sets `location.href` to a held page |
| W16 | A response that commits and then loses its connection mid-body ends with didFail (not provisional) `NSURLErrorNetworkConnectionLost` (-1005), after `isLoading` turned false; no didFinish follows | verified: `testAFailureAfterCommit` | Commit a page whose body ends short of its Content-Length |
| W17 | A navigation the page starts while it still loads (committed, a subresource held) keeps W15's order: the main-frame action policy (type other) first, then KVO `url` to the target with the view loading, then didStartProvisional with an unknown navigation. A pushState while the page still loads moves only KVO `url`, also with the view loading, and asks no policy | verified: `testAPageNavigatesWhileItIsStillLoading` | Inline script sets `location.href`, or calls `pushState`, while an image is held |
| W18 | `goBack` to a same-document entry returns a navigation that no callback ever names and asks no policy: KVO `url` (to the entry, loading) and `isLoading` true fire inside the call, `isLoading` is still true when it returns, and later turns false with no delegate callback; `url` stays on the entry | verified: `testGoBackToASameDocumentEntry` | Commit, `pushState`, then `goBack()` |
| W19 | A `load(B)` issued inside A's response policy (after allow) always cancels A (-999). Issued in the same turn as A's response body is released, A sometimes still commits (1 of 10 in the first measurement); at that didCommit `webView.url` already names B while `backForwardList.currentItem` names A. At every probed commit `currentItem` names the page that committed | verified: `testTheURLAtCommitWhenAShellLoadWasJustIssued` | `load(B)` inside A's response policy, and right after releasing A, 10 times each |

---

## Machine 1. Page lifecycle

### Owner today

`BrowserTab` (BrowserTab.swift):

| Field | Line | Notes |
|---|---|---|
| `webView` | :57 | created by `ensureWebView` :162-190, released by `close` :329-344 |
| `title` | :58 | KVO copy (:208); set from node title at init (:97), host for a blocked port (:256) |
| `url` | :59 | KVO copy of `webView.url` (:209), kept while crashed and nil (:207) |
| `isLoading`, `estimatedProgress` | :60, :61 | KVO copies (:211-212) |
| `hasOnlySecureContent` | :62 | KVO copy (:213) |
| `webCanGoBack`, `webCanGoForward` | :63, :64 | KVO copies; `canGoBack` adds "error shown" (:144-145) |
| `pageError` | :66 | set by `explainBadPort` :255, `recordFailure` :504; cleared by `load` :266, `goBack` :279, didStartProvisional :454 |
| `isCrashed` | :68 | set :512; cleared by `reload` :296, didStartProvisional :455 |
| `prompts` | :70 | machine 2 |
| `pendingURL` | :72 | set at init :96 or `load` with no view :268; consumed :180-181 |
| `isClosed` | :73 | set :333 |
| `committedNavigationCount` | :75 | +1 at didCommit :460 |
| `committedURL` | :79 | `webView.url` read at didCommit :461 |
| `pendingSessionState` | :84 | set at init :98, consumed :183-185 |
| `hasNoPage` | :150 | set by BrowserApplication.swift:400, cleared at didStartProvisional :453 |
| derived `isBlank` | :147 | `webView == nil && pendingURL == nil` |
| derived `hasShownPage` | :131-133 | `committedNavigationCount > 0` or restored back/forward item |
| derived `addressDisplay` | :152-159 | failed URL if `pageError`, else `url ?? pendingURL` |

Zoom has no field. It lives in `webView.pageZoom`, set by `applyInitialZoom` (:323-326, called :179, :182), `applyRememberedZoom` (:312-316, called at commit :463 and for same-site tabs BrowserApplication.swift:471-473) and `BrowserApplication.zoom` (:461-474). The remembered per-site zoom is `LoonStore.pageZoom(forSite:in:)` (LoonStore.swift:111) through `BrowserContext.rememberedZoom` (BrowserContext.swift:24, wired at BrowserApplication.swift:134).

Presentation (`ContentViewController`): `shownTab` (ContentViewController.swift:28), `hostedWebView` (:39). `show(_:)` creates the web view of any non-blank tab it shows (:182). `refresh(_:)` picks the surface (:227-245):

- start view visible iff no tab, or `isBlank`, or `hasNoPage` (:230);
- crash view iff `isCrashed` (:232-236), else error view iff `pageError` (:237-241), else none (:243);
- web view hidden iff a problem view shows (:245);
- a blank tab with a `pageError` shows the start view and the error view on top of it.

Address field: `SidebarViewController.refreshNavigation` shows `selectedTab.addressDisplay` (SidebarViewController.swift:478); `AddressField.show` leaves the text alone while the person edits (SidebarViews.swift:595).

Store: `BrowserApplication.recordPage` (BrowserApplication.swift:407-418) runs on every `tabDidChange` (BrowserWindowController.swift:596, WebAppWindowController.swift:180). It writes `.updatePage(url: tab.url, title: tab.title)` once `committedNavigationCount > 0`, unless the tab is crashed or the URL is blank.

### States today (closed list)

| State | Field combination |
|---|---|
| `Blank` | `webView == nil`, `pendingURL == nil`, `pageError == nil`, `!isClosed` |
| `BlankFailed` | `webView == nil`, `pendingURL == nil`, `pageError != nil` (blocked port at init :95 or `load` :262) |
| `Unloaded` | `webView == nil`, `pendingURL != nil` (maybe `pendingSessionState`) |
| `FirstLoad` | `webView != nil`, `committedNavigationCount == 0`, `pageError == nil`, `!isCrashed` |
| `Showing` | count > 0, `!isLoading`, `pageError == nil`, `!isCrashed` |
| `Navigating` | count > 0, `isLoading`, `pageError == nil`, `!isCrashed` (provisional and after-commit loading look the same) |
| `Failed` | `pageError != nil`, `!isCrashed` (with or without a load in flight) |
| `Crashed` | `isCrashed` (with or without `pageError`) |
| `NoPage` | `hasNoPage` (web app whose first navigation became a download) |
| `Closed` | `isClosed` |

### Illegal combinations today

| # | Combination | Reachable? | Prevented by |
|---|---|---|---|
| 1 | `pageError != nil` and `isCrashed` | yes (D03) | nothing |
| 2 | `pageError != nil` while a load that will commit is in flight | yes (D04) | nothing |
| 3 | address shows a page-initiated provisional URL | yes (D01) | nothing |
| 4 | store holds (provisional URL B, title of document A) | yes (D02) | nothing |
| 5 | zoom chosen while `committedURL == nil`, then lost at commit | yes (D15) | nothing |
| 6 | `BlankFailed`: start view and error view both drawn | yes, by design (:95, :256; ContentViewController.swift:230, :241) | nothing; error view is on top |
| 7 | `url != committedURL` with `!isLoading` | yes, after a same-document navigation | meaningful; `committedURL` (zoom site) goes stale; harmless while same-site |
| 8 | `pageError` set after commit over a rendered page | suspected (didFail :480-483) | nothing |
| 9 | `isCrashed && isLoading` | no | KVO reports not loading after a crash; `reload` clears `isCrashed` first (:296) |
| 10 | `pendingURL != nil && webView != nil` | no | `ensureWebView` clears it (:180-181) |
| 11 | `pendingSessionState` without `pendingURL` | no | set and consumed together (:96-98, :183-185) |
| 12 | `isClosed && webView != nil` | no | `close` (:341) |
| 13 | count 0 with `committedURL` set | no | set together (:460-461) |
| 14 | prompts left on a closed tab | no | `close` dismisses (:332) |

### Events today (receivers)

| Event | Receiver |
|---|---|
| show | `ContentViewController.show` :172 -> `BrowserTab.ensureWebView` :162 |
| load (typed, home, extension, new tab) | `BrowserTab.load` :260 (from `BrowserWindowController.navigate` :532-544) |
| load of a blocked port | `load` :262 -> `explainBadPort` :253 |
| reload (button, menu, problem view, app window) | `BrowserTab.reload` :288 (SidebarViewController.swift:503-506, WindowCommands.swift:528, ContentViewController.swift:355, WebAppWindowController.swift:160) |
| back, forward, stop | `goBack` :276, `goForward` :286, `stopLoading` :307 |
| navigation action policy | `webView(_:decidePolicyFor:preferences:)` :379 |
| navigation response policy | `webView(_:decidePolicyFor:)` :418 |
| became download | :431, :435 -> `adopt` :441 -> Task -> `tabDidBecomeDownloadOnly` -> `settleDownloadOnlyTab` BrowserApplication.swift:392 |
| didStartProvisional | :450 |
| server redirect | not implemented (KVO `url` covers it) |
| didCommit | :459 |
| didFinish | :469 |
| didFailProvisional | :474 -> `recordFailure` :494 |
| didFail | :480 -> `recordFailure` :494 |
| content process ended | :510 |
| KVO title, url, isLoading, progress, secure, canGoBack/Forward | `observe` :192-202 -> `syncFromWebView` :204 |
| zoom | `BrowserApplication.zoom` :461 |
| close | `close` :329 (from `BrowserApplication.unload` :286) |
| script `window.close()` | `webViewDidClose` :526 |

### Transition table, today

| # | From | Event | Next, effects today | Target differs |
|---|---|---|---|---|
| 1 | Blank | show | Blank; start view; no web view | no |
| 2 | Unloaded | show | FirstLoad; web view created at once (:167), predicted zoom (:182), `interactionState` (:185) or `load` (:187) | launch only (machine 8) |
| 3 | Blank, Unloaded | load(u) | FirstLoad; `pendingURL = u`; `ensureWebView` (:267-269) | no |
| 4 | Showing, Navigating, Failed | load(u) | `pageError = nil`; `webView.load` (:266, :271) | no |
| 5 | Crashed | load(u) | `webView.load`; `isCrashed` stays until didStartProvisional (:455) | minor: target clears at once |
| 6 | Navigating, FirstLoad | load(blocked) | Failed, the load still in flight; no WebKit call (:262-265) | **D04** |
| 7 | Showing | load(blocked) | Failed | no |
| 8 | Failed | reload | load(failed URL) (:289-291) | no |
| 9 | Crashed with `pageError` | reload | load(failed URL): retries the earlier failure (:289-291) | **D03** |
| 10 | Crashed, no `pageError` | reload | `isCrashed = false`; `webView.reload` or `load(url)` (:294-298) | target: retry the lost target when nothing committed |
| 11 | Showing, Navigating | reload | `webView.reload` (:302) | no |
| 12 | Failed | back | `pageError = nil`; no WebKit call (:277-281) | no |
| 13 | any live | KVO `url` (inside `load`, at provisional start, at pushState) | `url = webView.url`; address shows it; `recordPage` writes (url, old title) once count > 0 | **D01**, **D02** for page-initiated navigations |
| 14 | any live | KVO `title` | `title = webView.title`; `recordPage` may pair it with a provisional URL | **D02** |
| 15 | any | didStartProvisional | clears `pageError`, `isCrashed`, `hasNoPage`; sync (:450-457) | target keeps a failed overlay for a start the shell did not issue |
| 16 | FirstLoad, Navigating | didCommit | count +1; `committedURL`; remembered zoom or 1; prompts dismissed; sync (:459-467) | **D15** (zoom), **D05** (prompt memory) |
| 17 | Failed with a load in flight | didCommit | as 16, `pageError` stays over the committed page | **D04** |
| 18 | Navigating | didFinish | sync; session save scheduled by `recordPage` (:417) | no |
| 19 | Navigating | didFailProvisional (cancelled or 102) | ignored; sync (:496-498) | no |
| 20 | Navigating | didFailProvisional (other) | Failed | no for the current navigation; suspected for a replaced one (row 24) |
| 21 | Navigating after commit | didFail (other) | Failed: error view over a rendered page (:480-483) | suspected (truncated page) |
| 22 | any live | content process ended | Crashed; `pageError` kept; prompts dismissed; `url` kept (:510-515, :207) | **D03** (combination 1) |
| 23 | FirstLoad (no history) | became download | temporary tab closes, kept row forgets its URL, web app gets `hasNoPage` (BrowserApplication.swift:392-403) | no |
| 24 | Navigating with a replaced navigation | late didFailProvisional (non-cancel) of the replaced one | Failed over the newer load; no identity check (:494-508) | suspected |
| 25 | restored, not yet committed | became download | nothing: `hasShownPage` is true from restored history (:132); node keeps its URL | suspected (replay) |
| 26 | FirstLoad (count 0) | zoom | `pageZoom` set, nothing remembered (BrowserApplication.swift:463-464); row 16 undoes it | **D15** |
| 27 | Showing | zoom | `pageZoom`; remembered for the site; same-site tabs follow (:463-473) | no |
| 28 | any | close | Closed; stop; prompts dismissed; delegates cleared; view released (:329-344) | no |

### Invariants (target, each checkable on state or state plus effects)

1. The address URL is the failed URL while the error shows; else the target of a shell-issued navigation that has not committed; else the committed URL; else the pending URL; else empty. The failed URL shows whoever started the navigation, because the error view is the shell's own content and names the URL that failed. A popup or other `.other` navigation with nothing committed shows an empty address until it commits. Broken today: **D01**.
2. The node's URL and title change only from a commit, a same-document URL change of the committed document, or a title change of the committed document. Broken: **D02**.
3. At most one of "failed", "crashed", "no page" holds. Broken: **D03** shows `pageError` and `isCrashed` together.
4. After a commit, nothing covers the page. Broken: **D04**.
5. Reload from the crash view reloads the committed document (or the target lost to the crash when nothing committed), never the URL of an earlier failure. Broken: **D03**.
6. Reload from the error view loads exactly the failed URL. Holds.
7. A zoom chosen while nothing is committed is the zoom after the first commit. Broken: **D15**.
8. That zoom is remembered for the site that commits, replacing any zoom remembered there: the person's latest explicit choice wins (actual size forgets, as `LoonStore.setPageZoom` does, LoonStore.swift:123). Broken: **D15** (nothing is remembered, BrowserApplication.swift:464).
9. A shell navigation to a blocked address stops the navigation in flight. Broken: **D04**.
10. A callback for a replaced navigation never raises the error view. Suspected broken (row 24).
11. A failure after commit never puts the error view over a rendered page. Suspected broken (row 21).
12. A commit dismisses the page's prompts as "dismissed", never as the person's answer. Broken: **D05** (machine 2).
13. When nothing committed this session, a navigation that becomes a download settles the tab as download-only, restored history or not. Suspected broken (row 25).
14. A closed page accepts no event and emits no effect. Holds (`isClosed` guards :205, :231, :261; delegates cleared :337-338).
15. Live and documentLost implies current != nil or overlay != none: a crashed page's empty view never shows as the page (T53).

### Out-of-order and stale input

| Input | Can be late or superseded | Told apart today |
|---|---|---|
| didFailProvisional of a replaced navigation | yes | only by error code -999 (:496); any other code is applied (suspected, row 24) |
| didFinish or didFail of a replaced navigation | yes | no; `endPageLoad` ends whatever interval is open (:488-492, measurement only) |
| didCommit after a blocked-port "navigation" | yes, the shell never stopped the real load | no (**D04**) |
| KVO `url` before the delegate | always: inside `load()` and at provisional start | no; read as the page's URL (**D01**, **D02**) |
| KVO after a crash | yes | `url` nil ignored only while crashed (:207) |
| download conversion Task | hops a turn | yes: re-checks `isClosed` and `hasShownPage` (:444-447) |
| permission continuation after a navigation or close | yes | re-checks `isClosed`, view identity and `topOrigin` (:548); `topOrigin` reads `webView.url`, the provisional target (suspected silent deny, machine 2) |
| prompt from the previous document after commit (another process) | yes (W14) | no (suspected) |

### Target shape for machine 1

**First step:** write the probes of section 0 as characterization tests, correct the table from what they show, then write the reducer. Every [WK] cell below depends on them.

Core: `Packages/LoonRuntime/Sources/LoonRuntime/PageLifecycle.swift`. It uses Foundation and LoonCore only (`PageZoom.site(of:)` is pure, PageZoom.swift:19-26). `BrowserTab` becomes its host. The host maps `ObjectIdentifier(WKNavigation)` to a token, reads remembered zooms from the store into event payloads, runs effects in order, and reports each navigation it issued as `.issued`. Callbacks WebKit raises re-entrantly inside an effect (W8) are queued and delivered after `.issued`.

```swift
import Foundation
import LoonCore

public struct NavigationToken: Hashable, Sendable {
    public let raw: UInt64
    public init(_ raw: UInt64) { self.raw = raw }
}

public enum Initiator: Hashable, Sendable {
    /// The shell called load, reload, goBack, goForward, or restored saved session state.
    case shell
    /// WebKit started it: page script, link, form, client redirect, popup, swipe gesture.
    case other
}

public struct PageFailure: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case cancelled          // NSURLErrorCancelled
        case interrupted        // WebKitErrorDomain 102: became a download, or a policy stopped it
        case processTerminated  // WKError.webContentProcessTerminated
        case blocked            // refused by the shell before WebKit (bad port)
        case other
    }
    public var kind: Kind
    public var url: URL?
    public var code: Int
    public var domain: String
    public var description: String
}

public struct Document: Hashable, Sendable {
    public var url: URL
    public var title: String
    public var hasOnlySecureContent: Bool
}

public struct Navigation: Hashable, Sendable {
    public enum Phase: Hashable, Sendable {
        case requested    // asked; no start reported yet
        case provisional  // didStartProvisional seen
        case committed    // didCommit seen; still loading until didFinish or didFail
    }
    public var token: NavigationToken?   // nil until known (restore, or before .issued)
    public var target: URL?
    public var initiator: Initiator
    public var phase: Phase
}

public enum Overlay: Hashable, Sendable {
    case none
    case failed(url: URL?, failure: PageFailure)
    case crashed(retry: URL?)   // the committed URL, or the target lost to the crash
    case noPage                 // web app whose first navigation became a download
}

public enum Lifecycle: Hashable, Sendable {
    case noView(pending: URL?, restoresSession: Bool)
    case live
    case closed
}

public struct PageState: Hashable, Sendable {
    public var lifecycle: Lifecycle
    public var committed: Document?
    public var commitCount: Int
    public var current: Navigation?
    /// Navigations replaced while WebKit may still report on them. Newest last, at most 8.
    public var superseded: [NavigationToken]
    public var overlay: Overlay
    public var zoom: Double                   // the person's own; 1 leaves the page to `fit`
    public var fit: Double                    // what keeps the document whole in its room (`PageFit`); never remembered
    public var zoomChosenBeforeCommit: Double?
    public var progress: Double
    public var announced: URL?   // a cross-document target the action policy allowed, until it starts (W17)
    public var documentLost: Bool   // set by T38, cleared by T30 and close: the view holds no document
    public var lostTarget: URL?     // what T38 lost (committed URL or loading target), cleared with documentLost
}

public enum PageEvent: Hashable, Sendable {
    // The person and the shell
    case show(rememberedZoom: Double?)
    case attachView(rememberedZoom: Double?)   // a popup, or an extension's blank page: live with no navigation
    case navigate(URL, rememberedZoom: Double?)
    case navigateBlocked(URL, PageFailure)
    case reload
    case goBack(to: URL)        // the back item, or a page further back chosen from the Back list
    case goForward(to: URL)
    case stop
    case zoom(Double)
    case siteZoomChanged(Double?)   // another page of the committed site chose this zoom; nil is actual size
    case fit(Double)            // the host measured the document (`PageFitter`), or its room changed
    case close
    // The host, after it ran a navigation effect
    case issued(NavigationToken?)
    // WKNavigationDelegate; token nil when WebKit passes nil
    case didStartProvisional(NavigationToken?, url: URL?)
    case didRedirect(NavigationToken?, url: URL?)
    case didCommit(NavigationToken?, document: Document, rememberedZoom: Double?)
    case didFinish(NavigationToken?)
    case didFailProvisional(NavigationToken?, PageFailure)
    case didFail(NavigationToken?, PageFailure)
    case processTerminated
    case becameDownload(NavigationToken, isWebApp: Bool)    // current's token when the response policy began
    // The host, when the main-frame action policy allows a navigation that is not a same-document change
    case willStartNavigation(URL)
    // KVO; never a token
    case titleChanged(String, loading: Bool)   // loading: webView.isLoading read at the change
    case urlChanged(URL?, loading: Bool)   // loading: webView.isLoading read at the change
    case secureContentChanged(Bool)
    case loadingChanged(Bool)
    case progressChanged(Double)
}

public enum PromptDismissal: Hashable, Sendable { case navigation, crash, close }

public enum PageEffect: Hashable, Sendable {
    case createWebView(initialZoom: Double?)
    case load(URL)              // then the host sends .issued
    case restoreSession         // set interactionState, then .issued(nil)
    case reload                 // then .issued
    case goBack, goForward      // then .issued
    case stopLoading
    case setZoom(Double)
    case rememberZoom(site: String, zoom: Double?)   // nil forgets (actual size)
    case record(url: URL, title: String)             // Command.updatePage
    case scheduleSessionSave
    case dismissPrompts(PromptDismissal)
    case settleDownloadOnly
    case releaseWebView
    case redraw
    case redrawProgress         // only the load progress changed: less than a redraw, which shows it too
}

public enum Surface: Hashable, Sendable { case start, page, failed, crashed, noPage, closed }

public enum PageLifecycle {
    public static let initial = PageState(lifecycle: .noView(pending: nil, restoresSession: false),
                                          committed: nil, commitCount: 0, current: nil, superseded: [],
                                          overlay: .none, zoom: 1, zoomChosenBeforeCommit: nil, progress: 0)
    public static func reduce(_ state: PageState, _ event: PageEvent) -> (PageState, [PageEffect])
    public static func addressURL(_ state: PageState) -> URL?
    public static func surface(_ state: PageState) -> Surface
    public static func isLoading(_ state: PageState) -> Bool   // current != nil
}
```

Derived functions:

- `addressURL`: `.failed(u, _)` -> u. Else `current` with initiator `.shell`, phase `.requested` or `.provisional` and a target -> that target. Else `committed.url`. Else `noView(pending: u)` -> u. Else nil. A popup (initiator `.other`, nothing committed) shows nothing until it commits (anti-spoof).
- `surface`: closed -> `.closed`; `.crashed` -> `.crashed`; `.failed` -> `.failed`; `.noPage` -> `.noPage`; `noView(pending: nil)` -> `.start`; otherwise `.page`. `ContentViewController.refresh` maps `.failed` and `.crashed` to the problem view with the web view hidden, `.start` and `.noPage` to the start view, `.page` to the web view.

Common rule "replace current": when `current` has a token and a new navigation takes its place, that token is appended to `superseded`. A terminal callback (commit, finish, failure) removes its token from `superseded`.

### Transition table, target (complete)

States are written as lifecycle, committed (`D` or `-`), current (`shell/other`, phase), overlay. "Any" means any value of that part.

Every row that rests on a WebKit callback fact is now backed by a named test in section 0 (`WebKitNavigationOrderTests`): T23 and T25 (W8, W10), T26, T32 and T36 (W6), T27 (W15), T30's title, T41 and T42 (W13), T35, T38 and T42 (W12), T37 (W16), T44 to T46 (W8, W9, W15), T47 (W11).

| # | From | Event | Next | Effects | vs today |
|---|---|---|---|---|---|
| T1 | noView(nil) | show | same | none | same |
| T2 | noView(u, restores) | show(z) | live, current (shell, nil token, u, requested), zoom zoomChosenBeforeCommit ?? z ?? 1 | createWebView(zoomChosenBeforeCommit ?? z), restoreSession if restores else load(u), redraw | same, plus redraw: every window's row shows the page going live, which the first progress redraw used to show; launch defers it (machine 8) |
| T3 | live or noView | show | same | none | same |
| T4 | closed | any event | closed | none | same |
| T5 | noView(any) | navigate(u, z) | live, current (shell, nil, u, requested), overlay none, zoom as T2 | createWebView(zoomChosenBeforeCommit ?? z), load(u), redraw | same |
| T6 | live, any | navigate(u, _) | current replaced by (shell, nil, u, requested), overlay none | load(u), redraw | clears crashed at once (today waits for start) |
| T7 | noView | navigateBlocked(u, f) | overlay failed(u, f) | redraw | surface `.failed` only, not start plus error |
| T8 | live, current set | navigateBlocked(u, f) | current replaced by nil, overlay failed(u, f) | stopLoading, redraw | **D04** |
| T9 | live, current nil | navigateBlocked(u, f) | overlay failed(u, f) | stopLoading, redraw | a page-initiated load may run before its start is reported (W15) |
| T10 | live, overlay failed(u) | reload | overlay none, current (shell, nil, u, requested) | load(u), redraw | same |
| T11 | live, D, overlay crashed | reload | overlay none, current (shell, nil, D.url, requested) | reload, redraw | **D03** |
| T12 | live, -, overlay crashed(r), r set | reload | overlay none, current (shell, nil, r, requested) | load(r), redraw | today loads the KVO-kept URL |
| T13 | live, -, overlay crashed(nil) | reload | same | none | same |
| T14 | live, D, overlay none or noPage | reload | current (shell, nil, D.url, requested) | reload, redraw | same |
| T15 | live, -, current with target t, overlay none | reload | current (shell, nil, t, requested) | load(t), redraw | same |
| T16 | noView | reload | overlay failed(u): live, overlay none, current (shell, nil, u, requested), zoom as T2; otherwise same | failed: createWebView(zoomChosenBeforeCommit), load(u), redraw; otherwise none | the blank tab's error view retries the failed URL (invariant 6) |
| T17 | live or noView, overlay failed | goBack | overlay none | redraw | same |
| T18 | live, overlay none or crashed | goBack(to u) or goForward(to u) | overlay none, current (shell, nil, u, requested) | goBack or goForward, redraw | same |
| T19 | live | stop | same (WebKit reports the end) | stopLoading | also before a page-initiated start is reported (W15) |
| T20 | live, D | zoom(z) | zoom z | setZoom(z), rememberZoom(site(D.url), z == 1 ? nil : z) | same |
| T21 | live, - | zoom(z) | zoom z, zoomChosenBeforeCommit z | setZoom(z) | **D15** (today nothing is kept) |
| T22 | noView | zoom(z) | zoom z, zoomChosenBeforeCommit z | none | **D15** (invariant 7: the first commit applies and remembers it) |
| T23 | live, current (shell, nil token, requested) | issued(t) | current.token = t (stays nil for a restore); t leaves superseded | none | new |
| T24 | live, current token == t | didStartProvisional(t, _) | phase provisional | redraw | today also clears the overlay |
| T25 | live, current (shell, nil token) | didStartProvisional(t, _) | adopt t, phase provisional | redraw | new (restore keeps its address) |
| T26 | live, t in superseded | didStartProvisional(t, _) | same | none | new |
| T27 | live, t unknown | didStartProvisional(t, u) | current replaced by (other, t, u, provisional); overlay crashed or noPage -> none; failed stays | redraw | **D01**, **D02** (today the address and store take u) |
| T28 | live, current token == t | didRedirect(t, u) | current.target = u (kept when u is nil) | redraw | new |
| T29 | live, t not current | didRedirect | same | none | new |
| T30 | live, any | didCommit(t, doc, z) | committed doc, commitCount +1 (saturating), overlay none, documentLost false; if t == current.token phase committed; if current nil then current (other, t, doc.url, committed); else keep current; zoom = zoomChosenBeforeCommit ?? z ?? 1; zoomChosenBeforeCommit nil | setZoom if changed, rememberZoom(site, chosen) if one was chosen, dismissPrompts(.navigation), record(doc.url, doc.title), redraw | **D04** (overlay), **D15** (zoom), **D05** (dismissal kind) |
| T31 | live, current token == t | didFinish(t) | current nil | scheduleSessionSave, redraw | same |
| T32 | live, t not current | didFinish(t) | drop t from superseded | none | today ends the trace interval of whichever load is open |
| T33 | live, current token == t | didFailProvisional(t, cancelled or interrupted) | current nil | redraw | same |
| T34 | live, current token == t | didFailProvisional(t, other or blocked) | current nil, overlay failed(f.url ?? target, f) | redraw | same |
| T35 | live, current token == t | didFailProvisional(t, processTerminated) | current nil | none (T38 sets the overlay) | not sent on a process death in the probes (W12); kept so a late one sets no overlay |
| T36 | live, t not current | didFailProvisional(t, _) | drop t from superseded | none | suspected (row 24) |
| T37 | live, current token == t, phase committed | didFail(t, _) | current nil, overlay unchanged | redraw | suspected (truncated page) |
| T38 | live, any | processTerminated | overlay crashed(retry: committed?.url ?? current?.target), documentLost, lostTarget the same URL, current replaced by nil | dismissPrompts(.crash), redraw | **D03** (overlay is single) |
| T39 | live, -, t == current?.token | becameDownload(t, isWebApp) | current nil, overlay noPage if isWebApp | settleDownloadOnly | suspected replay fix (restored history counts as nothing committed) |
| T40 | live, D, or t != current?.token | becameDownload(t, _) | same | none | a late conversion never ends a newer navigation (W7's order varies) |
| T41 | live, D, overlay not crashed, current phase committed, or current nil and not loading | titleChanged(s, loading) | committed.title = s | record(D.url, s) if changed, redraw | **D02** (title only with its own URL) |
| T42 | live, any other | titleChanged | same | redraw | the "" before a commit (W13, also one the model no longer tracks, D04's race) and after a crash (W12) are not the document's title |
| T43 | live, D | secureContentChanged(b) | committed.hasOnlySecureContent = b | redraw | same |
| T44 | live, D, current nil or phase committed | urlChanged(u, loading), u set, != D.url and != announced, loading false if current is nil (W15, W17) | committed.url = u (same document) | record(u, D.title), redraw | **D01**, **D02** (only here may KVO url move the record) |
| T45 | live, current requested or provisional, or current nil, or u == announced | urlChanged(u, loading), loading true if current is nil | same | none | **D01**, **D02** (a page-initiated start moves `url` before didStartProvisional, W15, W17) |
| T46 | live, overlay crashed | urlChanged(nil, _) | same | none | same |
| T47 | live, current phase requested | loadingChanged(false) | current nil | redraw | new (policy cancel with no callback, W11) |
| T48 | live, any | progressChanged(p) | progress p | redrawProgress | same, except only the progress line redraws |
| T49 | live or noView | close | closed, current nil | dismissPrompts(.close), stopLoading, releaseWebView | same |
| T50 | live | willStartNavigation(u) | announced = u | none | new (W17) |
| T51 | live | didStartProvisional, processTerminated, loadingChanged(false), close | as their rows, and announced nil | as their rows | new |
| T52 | noView(nil); noView(u) as T2 | attachView(z) | live, current nil, zoom zoomChosenBeforeCommit ?? z ?? 1 | createWebView(zoomChosenBeforeCommit ?? z) | new: a popup or an extension's blank page goes live with no navigation |
| T53 | live, documentLost, after any row: current nil and overlay none | any | overlay crashed(retry: committed?.url ?? the previous current's target ?? lostTarget) | that row's, plus redraw | new: Stop, a cancelled or failed start, or Back from an error over a lost document never shows an empty view as the page |
| T54 | live, D | siteZoomChanged(z) | zoom z ?? 1 | setZoom only | new: a page following another page's choice never remembers it again |
| T55 | live, -, or noView | siteZoomChanged | same | none | new |
| T56 | live, D, zoom 1 | fit(f), f != fit | fit f | setZoom(f) | new: a page wider than its room shrinks to stay whole; with a zoom the person chose, or with no document, it is ignored |

The person's zoom and the fit are two numbers, and the view shows the zoom, or the fit while the zoom is 1. T20, T21, T30 and T54 set fit back to 1, so T30 emits setZoom when what the view showed differs from the new zoom. Only the person's zoom is ever remembered.

### Why the target has this shape

Each rule answers what the code or WebKit's callback order does.

1. Tokens are not on every callback. Only the six navigation-delegate methods carry one, as `WKNavigation!` (BrowserTab.swift:450-483). Policy decisions (:379, :418), download conversions (:431, :435), process termination (:510), every UI-delegate prompt (:530-587) and every KVO (:192-202) carry none (W1, W2, W10). The core orders those by arrival and reads them against its state.
2. Only redirects, finishes and failures of superseded tokens are dropped. An unknown token at didStartProvisional is how every navigation the shell did not issue begins: script (D01 uses `location.href`), links, forms, swipes (:170), client redirects, restore (:185). It replaces `current` (T27). A commit is a fact about what WebKit shows and is never dropped (T30).
3. `current` is the one navigation in flight; `superseded` keeps replaced ones. A replaced navigation stays alive until its cancellation arrives (the code relies on that -999 at :496), and the shell's own token is known only after `load()` returns (W4). Late callbacks then read as stale, not as new navigations.
4. The navigation has a phase. After didCommit it still loads until didFinish or didFail; `isLoading`, progress and the after-commit failure (:480) belong to it.
5. Same-document navigations change the committed URL with no navigation-delegate callback (W9). The code already relies on KVO for this (:209). T44 records them, or single-page sites are never recorded and the address goes stale.
6. KVO `url` is not the committed URL. It names the destination before commit (W3; comment at :76-78) and likely changes inside `load()` (W8). The committed URL is read inside didCommit (as :461 does); KVO `url` moves it only when nothing is requested or provisional.
7. Callbacks raised re-entrantly inside an effect (W8) arrive before `.issued`. The host queues them and delivers them after `.issued`.
8. The initiator is `.shell` or `.other`. Restore through `interactionState` (:185) has no token (W4) and swipes (:170) come from the person, so "page-initiated" would be wrong for both. Restore is `.shell` with a nil token that adopts the first didStartProvisional token (T25).
9. The overlay has `noPage` for a web app whose first navigation became a download (`hasNoPage` :150; ContentViewController.swift:179-180, :230; set at BrowserApplication.swift:400; cleared at :453).
10. A crash during the first load has no committed document to reload; today it falls back to the KVO-kept URL (:298). `crashed(retry:)` keeps the lost target (T12).
11. A blocked address stops the load in flight (T8). The blocked-port path never touches WebKit (:262-265); clearing the overlay at commit alone would let the abandoned page replace the error for the address the person typed. A commit that still races through wins.
12. didFail after commit (:480-483) ends the navigation and leaves the overlay alone (T37), so no error covers a rendered page.
13. A shell navigation cancelled at policy (:391, :397, :404, :415) may end with no token callback (W11). `loadingChanged(false)` while `requested` ends it (T47), or the address would keep the target.
14. Back and forward events carry the item URL from the back-forward list. Otherwise KVO `url`, which moves inside `goBack` (W8), would look like a same-document change.
15. A zoom chosen before the first commit becomes the page's zoom and is remembered for the site that commits, replacing any zoom remembered there (invariant 8, T30).
16. The address shows a failed URL whoever started the navigation (invariant 1).

### Adapter rules (BrowserTab)

The host feeds the core and runs its effects; these rules are the host's, from the probes:

- **Announce.** When the main-frame action policy allows a navigation whose URL differs from the page's other than by fragment, the host sends `willStartNavigation(url)` before answering (W17). A URL change to the announced target is never a same-document change (T44).
- **Re-read when idle.** Once nothing is in flight, no overlay shows and the view is idle, a view URL that differs from the committed one is sent as `urlChanged(url, loading: false)`, at most once per URL per drain. It covers a same-document history step, which no callback names (W18), and a same-document change made while another navigation was provisional (T45 ignored it then). The view's title is read again the same way when the URL matches (T42 ignores a title change while another navigation is provisional).
- **Download hand-over.** The response policy names the current navigation when it begins and sends `becameDownload(token, isWebApp:)` when it answers download (T39). The token is not optional, so a conversion always names its navigation; with no token known when the policy began, the host sends nothing. The host settles the tab only when WebKit hands the download over, and only if the tab still never showed a page.
- **Blocked Try Again.** Reload over a failed blocked address sends `navigateBlocked` again instead of `reload`, so no empty view is created.
- **No answer.** After every drain, and after a server redirect it has reported, the host follows the page with
  `NoAnswerWatch` (`Packages/LoonRuntime`), which waits on a navigation that is neither committed nor answered by a
  main-frame response, and runs one suspending timer per wait. When the watch ends a load that sends no form, the
  host sends `navigateBlocked(target, failure)` with a timed-out failure (T8), so the late cancel is a superseded
  token's callback.
- **Commit URL.** didCommit reads its URL from `backForwardList.currentItem`, which names the committed page even when a later load already moved `webView.url` (W19).

Suspected, kept as is after the adoption:

- **A restored kept tab whose saved URL now answers with an attachment** (row 25, invariant 13, from the cold review of the adoption). `hasShownPage` counts the restored back-forward item as a page shown, so the response policy sends no `becameDownload`, the tab is not settled, and the download repeats at each launch. Fixing it changes what a restored kept tab does; it waits for a failing test.

T53 rebuilds the crash view's retry from the committed URL, else the target of the navigation that just ended, else `lostTarget`.

---

## Machine 2. Page requests (prompt queue)

### Owner today

| Field | Line |
|---|---|
| `BrowserTab.prompts` (queue, head shown) | BrowserTab.swift:70 |
| `PagePrompt.completion` (nil means resolved), `isResolved` | PagePrompt.swift:98, :109 |
| `PagePrompt.draftText` | PagePrompt.swift:97 |
| `PagePrompt.safeDefault`, `blocksPage` | PagePrompt.swift:113-120, :123-128 |
| `BrowserContext.deniedPermissions`, `promptPolicy` | BrowserContext.swift:27, :22 |
| `PromptBar.prompt`, `answeringKeyCode` | ContentViewController.swift:525, :644 |
| awaiting continuations | BrowserTab.swift:543-546 (permission), :573-578 (dialogs) |

### States

Per prompt: `queued` (in `prompts`, not first, completion set), `shown` (first, completion set, `PromptBar.prompt` in the pane that shows the tab), `resolved` (completion nil, removed). Today "answered by the person" and "dismissed by commit, crash or close" are the same field state. That is the root of D05.

Per profile memory: the set of denied `PermissionKey`s.

Illegal combinations:

| Combination | Reachable | Prevented by |
|---|---|---|
| denial remembered that the person never chose | yes (D05) | nothing |
| resolved prompt still in `prompts` | no | `answer` removes (:359-360); `dismissPrompts` clears first (:366) |
| prompts on a closed tab | no | `close` (:332); delegates cleared (:337-338) |
| bar shows a prompt that is not its tab's head | no | `refresh` (ContentViewController.swift:250-253) |

### Events

Ask permission (BrowserTab.swift:530 -> enqueue :544); alert, confirm, text (:555, :560, :565 -> `ask` :573); external-app link (:410-414); answer (PromptBar `primary` :688, `secondary` :698, keys :634, :706 -> `onAnswer` ContentViewController.swift:142-144 -> `BrowserTab.answer` :358); draft (:716-718); commit (:465), crash (:513), close (:332) -> `dismissPrompts` :364; policy `.denyAll` (:349-352).

### Transition table

| From | Event | Today | Target | Diff |
|---|---|---|---|---|
| any | ask, policy denyAll | resolve with safeDefault; a permission gets `.deny` and is remembered (:549) | dismissed(.policy), not remembered | suspected (same root as D05; process-scoped, background checks only) |
| any | ask permission, key denied | refused silently (:541) | the same only if the person chose Don't Allow | **D05** (second half) |
| empty or waiting | ask | append, redraw (:353-354) | same | - |
| shown | answered allow | grant if open, same view, `topOrigin == top` (:548) | same, comparing committed origins | suspected (`topOrigin` reads `webView.url`, :370) |
| shown | answered deny | remember (:549) | same | - |
| waiting | commit | resolve all with safeDefault; permission remembered | dismissed(.navigation), resume `.deny`, not remembered | **D05** |
| waiting | crash | same as commit | dismissed(.crash), not remembered | suspected (same path) |
| waiting | close | same; guard fails, `.deny` remembered | dismissed(.close), not remembered | suspected (same path) |
| shown | draft typed | `draftText` kept (:717) | same | - |

### Invariants

1. A denial is remembered only when the person chose Don't Allow for that key. Broken: **D05**.
2. A request is refused without asking only for a key in that memory. Broken: **D05**.
3. Each prompt resolves exactly once. Holds (`resolve` is idempotent, PagePrompt.swift:130-134).
4. A tab's queue is empty after commit, crash or close. Holds.
5. A prompt names the committed document's origins, never a provisional target. Suspected broken: `topOrigin` (:370) feeds `embeddingOrigin` (:575) and the permission check (:535, :548).

### Out-of-order

- Continuation resuming after a navigation: re-checked at :548. Told apart, but against `webView.url` (suspected).
- Answer from a stale bar after dismissal: `resolve` and `removeAll` are no-ops. Told apart.
- Dismissal vs answer: not told apart (**D05**).
- Prompt from the previous document after commit across a process swap (W14): not told apart (suspected).

### Target shape

Core: `LoonRuntime/PromptQueue.swift`, one queue per page, hosted by `BrowserTab`. The denial memory stays per profile in `BrowserContext` (BrowserContext.swift:27); the host applies `rememberDenial` there and passes `isDenied` into `.asked`. Origins and kinds are plain values here, because `SiteOrigin` and `MediaPermission` live in the shell (PagePrompt.swift:10, :50).

```swift
public struct Origin: Hashable, Sendable { public var scheme: String; public var host: String; public var port: Int? }
public enum Media: Hashable, Sendable { case camera, microphone, cameraAndMicrophone }
public struct PermissionKey: Hashable, Sendable { public var top: Origin?; public var requester: Origin; public var media: Media }

public enum PromptKind: Hashable, Sendable {
    case permission(PermissionKey), alert, confirm, textInput(defaultText: String?), externalApp(scheme: String)
}
public enum PromptResponse: Hashable, Sendable { case allow, deny, ok, cancel, text(String?) }
public enum Dismissal: Hashable, Sendable { case navigation, crash, close, policy }
public enum PromptResolution: Hashable, Sendable { case answered(PromptResponse), dismissed(Dismissal) }

public struct PromptQueue: Hashable, Sendable {
    public struct Entry: Hashable, Sendable { public let id: UUID; public let kind: PromptKind; public var draft: String? }
    public var entries: [Entry]   // the first is shown
    public var asksPerson: Bool   // false for the deny-all policy of background checks
}
public enum PromptEvent: Hashable, Sendable {
    case asked(PromptQueue.Entry, alreadyDenied: Bool)
    case answered(UUID, PromptResponse)
    case draftChanged(UUID, String)
    case dismissAll(Dismissal)
}
public enum PromptEffect: Hashable, Sendable {
    case resume(UUID, PromptResolution)   // the host maps dismissed to the kind's safe answer for WebKit
    case rememberDenial(PermissionKey)
    case showHead(UUID?)
}
public enum PromptQueueCore {
    public static func reduce(_ state: PromptQueue, _ event: PromptEvent) -> (PromptQueue, [PromptEffect])
}
```

Rule: `rememberDenial` comes only from `answered(.deny)` on a permission entry. A dismissal resumes WebKit with the safe answer and is never remembered.

---

## Machine 3. Profile runtime

### Owner today

| Field | Line |
|---|---|
| `BrowserApplication.contexts` | BrowserApplication.swift:33 |
| `extensionCoordinators`, `extensionRestores` | :34, :36 |
| `profileRemovals`, `profileRemovalFailures`, `profileRemovalDelays` | :60, :62, :65-66 |
| `LoonStore.pendingProfileRemovals` | LoonStore.swift:23 |
| `BrowserContext` (profile, promptPolicy, rememberedZoom, deniedPermissions) | BrowserContext.swift:19-27 |
| `BrowserProfile.dataStore`, `extensions`, `extensionError` | BrowserProfile.swift:18-21 (created at :38-47) |
| `ExtensionsSettingsController.profileID`, `refreshTask` | ExtensionsSettings.swift:40, :196 |

### States per ProfileID

`dormant` (in `state.profiles`, no context); `live(restoring)`; `live(restored)`; `pendingRemoval` (not in profiles, in pending, removal Task sleeping or attempting); `removalDeferred` (pending, attempts used up, retried next launch); `removed` (in neither).

Illegal combinations:

| Combination | Reachable | Prevented by |
|---|---|---|
| context for a profile in `removed` | yes (D06) | nothing: `context(for:)` has no check (:127-146) |
| context while `pendingRemoval` | suspected, same path before removal ends | nothing |
| removal attempt while a context holds the store | suspected | nothing; WebKit refuses and attempts repeat for about 2 minutes (:65-66) |
| settings' `profileID` names a deleted profile | yes (D06 precondition) | only `reload()` resets it (ExtensionsSettings.swift:180); deletion does not reload the settings (`refreshWindows` BrowserApplication.swift:502-511 reloads the Library only) |

### Events

`context(for:)` :127, called by `liveTab` :361, `adoptPopup` :375, `BrowserWindowController.context` :160, `extensionWindow` :563, `ExtensionsSettingsController.host` :77, `installPackage` :211, `rebuildDetail` :327, BackgroundCheck.swift:70, :72, :132, :158. Deletion: `.deleteProfile` -> `apply` :266 -> `removeProfileRuntime` :289 -> `resumeProfileRemovals` :302 -> `removeData` :312 -> `completeProfileRemoval` LoonStore.swift:101. Launch: :99. Shutdown: :550-566. Restore end: :140-143. Restore cancel: :292.

### Transition table

| From | Event | Today | Target | Diff |
|---|---|---|---|---|
| dormant | context requested | create data store, extension host and its folders, coordinator, restore Task | same | - |
| live | profile deleted | unload pages, release context, cancel restore, unload extensions, start removal | same, and tell the settings window | D06 precondition |
| pendingRemoval | context requested | new context and folders; the store is in use again | refuse (nil) | suspected |
| removed | context requested | new context; `Profiles/<id>` recreated | refuse | **D06** |
| pendingRemoval | attempt fails | record reason, wait the next delay | same | - |
| pendingRemoval | attempts used up | notice; record stays | same | - |
| pendingRemoval | attempt succeeds | retire record, clear failure | same | - |
| live(restoring) | restore cancelled at deletion | `restore()` ignores cancellation, finishes, calls `extensionsDidChange` | drop the result | suspected, harmless (windows filter by profile) |
| live(restoring) | profile deleted, first removal attempt | the attempt does not wait for the extension restore to stop: cancelling the outer restore Task does not reach the inner one, and `ExtensionHost.restore` ignores cancellation | `restore()` honors cancellation, and a teardown barrier ends before the first attempt | suspected, inherited; a failed attempt is retried |
| any | shutdown | cancel restores and removals; drop contexts | same | - |

### Invariants

1. Contexts exist only for profiles in `state.profiles` and not pending removal. Holds since **D06** and the pending-removal item were fixed.
2. No `Profiles/<id>` folder exists for an id in neither set, apart from the profiles a library set aside by the
   library error window, or one that went missing, names (`SetAsideProfiles`), whose files are kept for it. Holds since **D06** was fixed.
3. At most one removal Task per pending id. Holds (:303).
4. A removal attempt runs only while no context exists for its id. Was broken (proven by `ProfileRuntimeTests.testARuntimeRequestedWhileTheRemovalIsPendingIsRefused`, as was a context while `pendingRemoval`); holds since the core refuses a runtime for a profile being removed.
5. Every settings action runs against a profile that exists. Holds since **D06** was fixed: a deletion emits `settingsLeave`, and the Extensions settings move to the selected profile.

### Out-of-order

Settings actions read `host` again after each await (`setEnabled` :261-270, `installPackage` :209-230). Not told apart (**D06**). The restore Task outlives its cancel (suspected, harmless). A deletion's first removal attempt can therefore run while that restore is still loading extensions (suspected, inherited behavior; failed attempts are retried). The proof would be a trace of a removal attempt that starts before `restore()` returns. Removal sleeps throw on cancel (:316-318). Told apart.

### Target shape

**Done.** `ProfileRuntimeCore` (`LoonRuntime/ProfileRuntime.swift`) keeps each profile's phase in `BrowserApplication.profileRuntime`. `context(for:)` returns nil once the core refuses; windows, nodes and the background check use `requireContext(for:)`. Removal attempts are scheduled one at a time by the core (`startRemoval`, `scheduleAttempt`), retire the record or end in a notice. The restore-cancel item stays suspected and harmless (`restoreFinished` for a profile being removed changes nothing). Pinned by `ProfileRuntimeTests` (macOS) and `ProfileRuntimeTableTests` (LoonRuntime, one test per row plus a 500-sequence property test).

Core: `LoonRuntime/ProfileRuntime.swift`, hosted by `BrowserApplication`. The host keeps the `BrowserContext` objects and removal Tasks; the core keeps only each profile's phase.

```swift
public struct ProfileRuntime: Hashable, Sendable {
    public enum Phase: Hashable, Sendable {
        case dormant
        case live(restored: Bool)
        case removing(attempt: Int)
        case removalDeferred(reason: String)
    }
    public var phases: [ProfileID: Phase]   // absent means gone
}
public enum ProfileEvent: Hashable, Sendable {
    case known(Set<ProfileID>, pendingRemoval: Set<ProfileID>)   // at launch and after each store commit
    case requested(ProfileID)
    case restoreFinished(ProfileID)
    case deleted(ProfileID)
    case attemptFinished(ProfileID, succeeded: Bool, reason: String?, attemptsLeft: Int)
    case shutdown
}
public enum ProfileEffect: Hashable, Sendable {
    case createContext(ProfileID), refuse(ProfileID), releaseContext(ProfileID)
    case startRemoval(ProfileID), scheduleAttempt(ProfileID, afterAttempt: Int), retireRecord(ProfileID)
    case notice(String), settingsLeave(ProfileID)
}
public enum ProfileRuntimeCore {
    public static func reduce(_ state: ProfileRuntime, _ event: ProfileEvent) -> (ProfileRuntime, [ProfileEffect])
}
// Host (BrowserApplication)
func context(for id: ProfileID) -> BrowserContext?        // nil after .refuse
func requireContext(for id: ProfileID) -> BrowserContext  // windows, whose profile exists by construction
```

---

## Machine 4. Tab presentation and archiving

### Owner today

| Field | Line |
|---|---|
| `BrowserApplication.liveTabs` | BrowserApplication.swift:32 |
| `appWindows` | :30 |
| `BrowserTab.host` (weak) | BrowserTab.swift:47 |
| `BrowserWindowController.spaceID`, `selectedNodeID` | BrowserWindowController.swift:18, :20 |
| `shownSplit`, `pendingSplitShare`, `isSplitTooNarrow`, `isShowingPages` | :33, :35, :38, :41 |
| `ContentViewController.shownTab`, `hostedWebView` | ContentViewController.swift:28, :39 |
| `WebAppWindowController.released` | WebAppWindowController.swift:28 |
| store `Space.selectedNodeID`, `Node.lastActiveAt`, `splitViews` | Model.swift:106, :179; Reducer.swift:278 |

### States per node

`unloaded` (no live tab); `hostedHidden(W)` (live, host W, not in a pane); `onScreen(W, pane)` (selected or split member of W); `inAppWindow(A)`; `archived` (node gone, archive entry). Per window: `noSelection` or `selected(X)`, single or split.

Illegal combinations:

| Combination | Reachable | Prevented by |
|---|---|---|
| node on screen in W, not the space's selected node, not in the split, idle | yes (D10a) | nothing |
| `space.selectedNodeID` is a window-mode web app | yes (D10b) | nothing (`activate` at BrowserApplication.swift:537, Reducer.swift:212) |
| W2's row shows a title older than the live tab's | no (was D11) | `tabDidChange` restates the row in every window of the profile |
| `W.selectedNodeID` hosted by another window | briefly | `syncWithState` drops it (:207-209); `selectedTab` returns nil meanwhile (:195) |
| one live tab in two panes | no | `take` moves the host and clears the old panes (:441, :454, :618-620) |
| selection moved after a refused close | suspected | nothing: `closeNode` ignores the failed `perform` (:509-513) |
| two windows on one space with different splits | not representable (one split per space, Reducer.swift:278) | opening one in W2 takes W's pages (SplitViewCommands.swift:112-121); suspected harm |

### Events

`select` :349 (sidebar SidebarViewController.swift:624-630, :542-544; extension ExtensionCoordinator.swift:156; `showFound` :410); `show(space:)` :309; `restoreSelection` :335 (from `openWindow` :488, `show(space:)` :330); `closeNode` :503; `newTab` :478; `take` :438; `takeSplitMembers` SplitViewCommands.swift:112; `syncWithState` :200 (from `refreshWindows` BrowserApplication.swift:502); `windowWillClose` :662; `openAppWindow` BrowserApplication.swift:527; app `showTab` WebAppWindowController.swift:102, `releaseTab` :120, `openInBrowser` :166, `windowWillClose` :255; archive timer BrowserApplication.swift:105-107 -> `apply` :266 -> `unload` :278; `discardUntouchedBlankTabs` :461; title changes through `recordPage` :407.

### Transition table

| From | Event | Today | Target | Diff |
|---|---|---|---|---|
| W shows temporary X; W2 activated Y in the same space | archive tick | X archived and unloaded if idle | X kept: every node on screen in any window is spared | **D10a** |
| W selected T | select window-mode app A | app window opens; space's selected node becomes A | same in the store; W remembers T as its selection in S | **D10b** precondition |
| W in space S whose remembered node is window-mode A | come back to S | nothing selected (:336-343) | W's own last selection in S | **D10b** |
| W2 lists X; W hosts X | X's title arrives | store updated without refresh; every window's row of X redrawn | same | - (was D11) |
| W selected X | closeNode(X) refused by the store | neighbour selected anyway (:513) | selection unchanged, notice shown | suspected |
| W shows split S1 of space P; W2 on P | W2 opens split S2 | S1 replaced; W2 takes S1's pages | decide: one split shown in both windows, or per-window splits | suspected |
| W hosts X | select X in W2 | host W2; W's panes drop X; W drops its selection | same | - |
| W | window closes | save sessions, unload hosted tabs | same | - |
| A hosts app X | app window closes | `.closeTab`; row stays | same | - |

### Invariants

1. `.archiveIdleTabs` never archives a node on screen in any window. Holds since **D10a** was fixed.
2. Restoring a window's selection never resolves to a web app whose display mode is `.window`; it falls back to that window's last selection in the space. Holds since **D10b** was fixed.
3. Leaving a space and coming back shows the node the window showed. Holds since **D10b** was fixed.
4. After a live tab's title changes, every window that lists the node shows `NodeCellView.configure(node, liveTab)` for it. Holds (was D11).
5. A live tab is in at most one pane across all windows. Holds.
6. Selection changes only after the store accepted the command behind it. Suspected broken.

### Out-of-order

The archive timer (every 600 s, BrowserApplication.swift:105) is not tied to what windows show (**D10a**). The download-only Task closes the node in the window that was host when it was created (BrowserTab.swift:444-447). `take` changes the host before the old window syncs (:441-456).

### Target shape

Core: `LoonRuntime/TabPresentation.swift`, hosted by `BrowserApplication`. Windows send events and draw from it; a window keeps only its AppKit views.

**Fixed in this step (D10a, D10b), without the core.** Option (a) below was taken: `Command.archiveIdleTabs(keeping:)`, which the timer fills with `BrowserApplication.nodesOnScreen` (each browser window's selected node and shown split pages, each web app window's node). Each `BrowserWindowController` keeps `lastShown: [SpaceID: NodeID]`, written whenever it shows a node, and `restoreSelection` tries it before the space's selected node. Both are pinned by `TabPresentationTests`, including a seeded property test of invariants 1, 2, 3 and 5. The `TabPresentation` core below is not done in this step.

The ruling it needed, for the record: the store archives idle tabs by itself (Reducer.swift:263-273) and spares only each space's one selected node, so nothing in the shell alone can spare a second window's page with the archive reason kept as `.idle`. Options: (a) an additive LoonCore case `archiveIdleTabs(keeping: Set<NodeID>)` that the host fills with `onScreen`; (b) shell-only: the core computes idle temporary tabs itself and sends `.closeTab` for each, which records them with reason `.closed` (Reducer.swift:222) instead of `.idle`; (c) `.activate` each on-screen tab before the tick, which moves the space's selection and the selected space (Reducer.swift:211-214) and is wrong. (a) is the smallest correct change but touches `Command` and the LoonCore reducer, which [architecture.md](architecture.md) lists as not changing. D10b and D11 need no LoonCore change.

```swift
public struct WindowKey: Hashable, Sendable { public let raw: UUID }
public enum Host: Hashable, Sendable { case window(WindowKey), appWindow(NodeID) }

public struct TabPresentation: Hashable, Sendable {
    public struct Window: Hashable, Sendable {
        public var space: SpaceID
        public var selected: NodeID?
        public var panes: [NodeID?]                 // one, or the split's pages in reading order
        public var lastSelection: [SpaceID: NodeID] // fallback for restore (D10b)
    }
    public var windows: [WindowKey: Window]
    public var live: [NodeID: Host]                 // which window hosts each live page
}
public enum PresentationEvent: Hashable, Sendable {
    case windowOpened(WindowKey, space: SpaceID), windowClosed(WindowKey)
    case select(WindowKey, NodeID, remembered: NodeID?, isWindowModeApp: Bool)
    case showSpace(WindowKey, SpaceID, remembered: NodeID?, rememberedIsWindowModeApp: Bool)
    case close(WindowKey, NodeID, neighbour: NodeID?)
    case storeAccepted, storeRefused
    case archiveTick
    case tabChanged(NodeID)
    case appWindowOpened(NodeID), appWindowClosed(NodeID)
}
public enum PresentationEffect: Hashable, Sendable {
    case perform([Command])                 // the host reports storeAccepted or storeRefused
    case createLiveTab(NodeID, host: Host), move(NodeID, to: Host), unload(NodeID, saveSession: Bool)
    case showPanes(WindowKey)
    case refreshRow(NodeID)                 // in every window that lists it (D11)
    case openAppWindow(NodeID)
    case notice(WindowKey, String)
}
public enum TabPresentationCore {
    public static func reduce(_ state: TabPresentation, _ event: PresentationEvent) -> (TabPresentation, [PresentationEffect])
    public static func onScreen(_ state: TabPresentation) -> Set<NodeID>   // every pane's node and every app window's node
}
```

A selection that depends on a store command (close, then select the neighbour) changes only after `.storeAccepted` (invariant 6).

---

## Machine 5. Sidebar editing and reload

`SidebarKeyboard.swift` keeps focus per window, outside the library. View > Focus Sidebar (⌥⌘S,
reserved in browser windows, or ⌃Space after the page) enters on the shown row or tile. The ring
holds a hidden sidebar open as a peek. Arrows, Home, End and title prefixes move it without changing
selection, reloading the list or activating a page. The grid and outline transfer focus at their
boundary. A reload resolves the ring by item identity; once its item is deleted, the ring goes to the next
row that remains, else the one before. Right opens or enters a folder; Left closes
it or goes to its parent. Shift-arrows choose a range anchored at the ring, separate from the shown
page. Return activates and leaves, toggles a folder or opens the launcher; Space shows a page and
stays. Escape or Focus Sidebar leaves for the shown page, releasing the peek. Rename handles Escape first.
Clicking a row or favorite ends keyboard targeting, so the next command cannot act on the old ring.
⌃Return builds the pointer menu at the focused row or tile. The ring supplies the target for close,
keep, favorite, rename, group, copy link and the four move keys; an explicit context item or a range
for a command on several rows wins. Without the ring these keys keep their usual shown-page target.
Only the list and grid take ⌘⌫ for a single kept item or folder, as the Delete in its menu.

### Owner today

| Field | Line |
|---|---|
| `isSyncing` | SidebarViewController.swift:65 |
| `isReportingExpansion`, `hasDeferredReload` | :69, :70 |
| `renamingNodeID` | :80 |
| `structure` | :348 |
| `heightNoteDepth`, `deepestHeightNote` (test probe) | :820, :819 |
| editor state of a row's title | SidebarViews.swift:171, :229-244 |
| `NoticeView.isHint`, `hideTimer` | SidebarViews.swift:367, :363 |
| `widthSaveTimer` | BrowserWindowController.swift:46 |
| `LoonSplitViewController.isUserResizing` | BrowserWindowController.swift:701 |

### States

- Reload gate: `idle`; `syncing`; `reportingExpansion`; `reportingExpansion + deferred` (an async reload queued, :382-385).
- Rename: `none` or `editing(node)`.
- Width save: `idle` or `pending` (timer set; holds no space and no width).
- Drag hint, per window: `none`, `hint(text)`, `notice(text, timer)`.

Illegal combinations:

| Combination | Reachable | Prevented by |
|---|---|---|
| `editing` while the outline reloads its data | yes (D07) | nothing |
| width `pending` across a space change | yes (D08) | nothing (split shares are flushed at :313; the width is not) |
| hint in W2 after the drag ended | yes (D13) | nothing |
| nested row-height notes | no | tests require depth <= 1 (SidebarPressureTests.swift:156) |

### Events

`reload` :375 (from `syncWithState` BrowserWindowController.swift:221, `select` :379, failed rename WindowCommands.swift:73, cancel :784, deferred :382-385, section collapse :639); expansion :632-650; `beginRename` :490 (WindowCommands.swift:148, :386); `controlTextDidEndEditing` :779; Escape :787; divider drag `subviewsResized` BrowserWindowController.swift:721-726 -> `sidebarWasResized` :289; timer :292-303; `show(space:)` :309; `validateDrop` :719; `acceptDrop` :744; drag began and ended :664-672, :512-517.

### Transition table

| From | Event | Today | Target | Diff |
|---|---|---|---|---|
| editing(N, draft) | reload (any command with refresh) | editor ends inside `reloadData`; draft saved (:784) | reload deferred until editing ends, or rows rebuilt around the editor; draft kept | **D07** |
| editing | Return or click outside | rename saved | same | - |
| editing | Escape | title restored; reload | same | - |
| editing(N) | N removed | editor ends; rename on a missing node fails; reload | rename cancelled | suspected minor |
| idle | divider drag | timer 0.4 s | pending(width) captured | - |
| pending | space switch | divider set to the new space's width; timer then sees no change (:299) | the width, one for every space, is saved before switching | **D08** |
| pending | timer fires | saves for `self.spaceID` at fire time | saves the captured width | **D08** |
| reportingExpansion | reload | deferred once | same | - |
| hint in W2 | drag ends in W | only W cleared | every window cleared | **D13** |
| hint in W2 | drop accepted in W2 | cleared (:745) | same | - |

### Invariants

1. A rename ends only on Return, Escape, a click outside or the node's removal; no draft is saved otherwise. Holds (was D07).
2. A width drag is saved, whatever space shows next. Holds (was D08).
3. When a drag session ends, no window shows a drag hint. Holds (was D13).
4. `reload` never runs inside an expansion report. Holds.
5. Outline callbacks during a reload are not read as the person's actions. Holds (`isSyncing`).

Not defects, though the cold review of the core's adoption listed both against invariant 1: Tab or Shift-Tab ends a rename by committing it, as Return does (each ends the field's editing, and only Escape's end is a cancel); a space switch commits an unfinished rename, as a click outside does (`spaceWillChange` hands the keyboard to the outline before the rows go).

### Out-of-order

Deferred reload runs a turn later, guarded by `hasDeferredReload`. Width timer fires after a space change (**D08**). Hint from a drag another window owns (**D13**). The end-editing callback fires from inside `reloadData`; `rename` -> `perform` -> `refreshWindows` -> `reload` re-enters the reload in progress (suspected; the test probe watches row notes only).

### Now in the core

`Packages/LoonRuntime/Sources/LoonRuntime/SidebarEditing.swift` holds the reload gate, the rename and its draft, the pending width, and the drop hint; `SidebarViewController` keeps a `SidebarEditing` value (`editing`) in place of `isSyncing`, `isReportingExpansion`, `hasDeferredReload` and `renamingNodeID`, runs the width timer, and does the effects. Rows S1 to S20 are cited in the reducer; `SidebarEditingCoreTests` covers each row and 500 seeded sequences, `SidebarEditingTests` the shell. Differences from the shape below: syncing is its own flag (`syncing`, events `syncBegan`/`syncEnded`), since rows are restated while a rebuild waits for a rename; the hint's style stays in the host. A space switch ends a rename in progress as a click elsewhere does, and starting another rename ends the one in progress the same way. AppKit reports layout's own frame changes of the split view as divider moves, so the latest width reported wins, as with the old timer. The width was kept with its own space until every space came to share one.

### Target shape

Core: `LoonRuntime/SidebarEditing.swift`, one per window, hosted by `SidebarViewController`. Two parts of this machine live outside that controller today: the width timer in `BrowserWindowController` (:46, :289-304), which the host takes over, and drag hints, which span windows (D13). The drag-end event therefore reaches every window's core: `BrowserApplication` forwards it to each sidebar.

```swift
public struct SidebarEditing: Hashable, Sendable {
    public enum Rename: Hashable, Sendable { case none, editing(NodeID, draft: String) }
    public enum Reload: Hashable, Sendable { case idle, syncing, reportingExpansion(deferred: Bool), deferredForRename }
    public var rename: Rename
    public var reload: Reload
    public var pendingWidth: Double?
    public var hint: String?
}
public enum SidebarEditingEvent: Hashable, Sendable {
    case reloadRequested
    case renameBegan(NodeID, title: String), draftChanged(String), renameEnded(commit: Bool), nodeRemoved(NodeID)
    case expansionReport(began: Bool)
    case widthDragged(Double), widthTimerFired, spaceWillChange
    case dropValidated(hint: String?), dragEnded
}
public enum SidebarEditingEffect: Hashable, Sendable {
    case rebuildOutline, deferRebuild
    case commitRename(NodeID, String)
    case startWidthTimer, saveWidth(Double)
    case showHint(String), clearHint
}
public enum SidebarEditingCore {
    public static func reduce(_ state: SidebarEditing, _ event: SidebarEditingEvent) -> (SidebarEditing, [SidebarEditingEffect])
}
```

---

## Machine 6. Extension action and popup

### Owner today

| Field | Line |
|---|---|
| `records`, `contexts`, `loadErrors` | ExtensionHost.swift:73, :74, :75 |
| `pendingLoads`, `pendingTickets`, `generations`, `registrationQueue` | :76, :78, :88, :89 |
| `InstalledExtension.isEnabled`, `isLoaded` | snapshot :712-720 |
| `extensionRestores`, `extensionCoordinators` | BrowserApplication.swift:36, :34 |
| `presentedPopups`, `popupWindow`, `popover` | ExtensionCoordinator.swift:20, :22, :23 |
| `ExtensionActionBar.buttons`, `orderedButtons`, `tab` | ExtensionCoordinator.swift:217, :219, :220 |

### States

Per extension: `off`; `loading(generation)`; `registered` (context set, `isLoaded`, worker starting); `running`; `startupProblem` (load error, failed or timed out); `uninstalling` (not represented today: record kept, context removed, awaiting data removal at :325, :328); `removed`.

Button per (extension, page): `absent` or `shown(state)`. Shown iff enabled, loaded and an action state exists at the last rebuild (:249-250).

Popup: `none`, `presented(popup, popover)`, `presentedOffscreen(popup)` (hidden runs, :117-123).

Illegal combinations:

| Combination | Reachable | Prevented by |
|---|---|---|
| registered extension with no button because no rebuild came | yes (D09) | nothing |
| presented popup closed by another popover | yes (D14) | nothing |
| loaded context with no record | suspected (enable during uninstall) | nothing |
| `popover` set with no presented popup | no | both cleared together (:69-75, :203-207) |

### Events

`restore` :381 (started by `context(for:)` BrowserApplication.swift:140-143); `enable` :189 (ExtensionsSettings.swift:264, :248); registration done :264; worker result :298-304 or timeout :289-297; `disable` :309; `uninstall` :319; `unloadAll` :360; WebKit action update -> `actionDidUpdate` :612 -> coordinator :95 -> `extensionsDidChange` BrowserApplication.swift:154; toolbar rebuilds also from ContentViewController.swift:212, :167 and SplitViewCommands.swift:98; click -> `performAction` :465 -> `present` ExtensionCoordinator.swift:99; `popoverDidClose` :203; `dismissPopup` :69.

### Transition table

| From | Event | Today | Target | Diff |
|---|---|---|---|---|
| restoring (A fast, B broken) | A registered | `isLoaded` true; the shell is not told | rebuild the profile's toolbars | **D09** |
| restoring | B times out (10 s) | `restore` returns; buttons appear | B's state updates; A already shown | **D09** |
| presented(P1, popover1) | another popover closes | P1 closed; `popover` nil | ignored unless the object is popover1 | **D14** |
| presented(P1) | present P2 | `dismissPopup` closes popover1; its close notice may land after P2 shows and close it | ownership check makes it a no-op | suspected (D14 shows the mechanism) |
| uninstalling | enable | new load registers; uninstall then deletes record and files: orphan | refuse while uninstalling | suspected |
| loading(g) | disable | generation bump; the load throws superseded | same | - |

### Invariants

1. Within one run-loop turn of an extension's load, its profile's windows show its button. Holds since **D09** was fixed (the toolbars rebuild as each load returns, not when the slowest worker gives up).
2. A popup closes only on its own popover's close, an explicit dismiss, or the next popup. Holds since **D14** was fixed.
3. The controller holds a context only for an extension with a record that is not uninstalling. Was broken (proven by `ExtensionEngineTests.testEnableDuringUninstallLeavesNoOrphan`); holds since `uninstall` marks the extension before its first await and `enable` and `restore` refuse a marked one.
4. A stale-generation load never registers. Holds (:236, :249).

### Out-of-order

Late popover close (**D14**). Worker result after timeout: generation-checked (:292, :300). Restore after profile removal: not checked (harmless). Enable during uninstall's awaits: not checked (suspected).

### Target shape

**Done.** `ExtensionActionCore` (`LoonRuntime/ExtensionAction.swift`) now holds each extension's load state and the presented popup and its popover; `ExtensionCoordinator.action` is its state, `send` its entry point, and `presentedPopups` is derived from it. The restore task joins each load (`followRestore(of:)`) and sends `.loaded` as each returns; settings send `loaded`, `disabled`, `uninstallBegan` and `uninstalled`; `popoverDidClose` sends `popoverClosed` only for the coordinator's own popover. Pinned by `ExtensionActionTests` (macOS) and `ExtensionActionTableTests` (LoonRuntime, one test per row plus a 500-sequence property test).

Core: `LoonRuntime/ExtensionAction.swift`, one per profile, hosted by `ExtensionCoordinator` (ExtensionCoordinator.swift:15), which already owns the popups; `ExtensionActionBar` (:215) stays a view. `ExtensionHost`'s API does not change:

- **D09:** after `restore()` has begun every load, the host joins each extension's load with `host.enable(id)` (which joins a pending load, ExtensionHost.swift:189-197) and sends `.loaded(id)` as each returns. Registration order is still the one `restore()` drew (:383-386). That relies on the restore Task starting before the join Tasks on the main actor: both are created in that order, but nothing else enforces it (suspected).
- **Suspected orphan:** fixed inside `ExtensionHost`, not in its API. `uninstall` marks the record before its first await (:325), and `enable` refuses a marked record.

Extension ids are their `rawValue` strings here, since `ExtensionID` lives in LoonExtensions.

```swift
public struct PopupToken: Hashable, Sendable { public let raw: UUID }

public struct ExtensionAction: Hashable, Sendable {
    public enum Load: Hashable, Sendable { case off, loading, loaded(problem: String?), uninstalling }
    public struct Presented: Hashable, Sendable { public var popup: PopupToken; public var popover: PopupToken? }  // popover nil in hidden runs
    public var loads: [String: Load]
    public var presented: Presented?
}
public enum ExtensionActionEvent: Hashable, Sendable {
    case restoreBegan([String]), loaded(String, problem: String?), failed(String, String)
    case disabled(String), uninstallBegan(String), uninstalled(String)
    case actionChanged(String)
    case present(PopupToken, popover: PopupToken?), popoverClosed(PopupToken), dismiss
}
public enum ExtensionActionEffect: Hashable, Sendable {
    case rebuildToolbars          // every window of the profile
    case closePopup(PopupToken), closePopover(PopupToken)
}
public enum ExtensionActionCore {
    public static func reduce(_ state: ExtensionAction, _ event: ExtensionActionEvent) -> (ExtensionAction, [ExtensionActionEffect])
}
```

`popoverClosed(p)` closes the presented popup only when `p` is its popover (D14).

---

## Machine 7. Downloads

### Owner today

| Field | Line |
|---|---|
| `Item.state`, `destination`, `partial`, `progress`, `endedAt` | DownloadCenter.swift:28, :24, :25, :31, :34 |
| `DownloadCenter.items`, `onChange` | :49, :51 |
| fan-out to windows | BrowserApplication.swift:100-103 |
| `ShelfController.items` | FileLibrary.swift |
| `ShelfRowView.item`, `icon`, `thumbnailRequest` | DownloadsPanel.swift:436, :431, :438 |
| `unseenDownloads` | BrowserWindowController.swift:56 |

### States

`adopted` (in progress, no partial); `writing` (in progress, partial set); `finished` (destination set); `failed`; `cancelled`. Row: `typeIcon`, `fileIcon`, `thumbnail`.

Illegal combinations:

| Combination | Reachable | Prevented by |
|---|---|---|
| finished item, row still shows the type icon | yes (D12) | nothing (:520) |
| cancelled with a partial path set | suspected: `decideDestination` does not check state (:139-155) | nothing |
| finished after cancelled | suspected: `downloadDidFinish` does not check state (:157) | needs the case above |
| partial file left after cancel or failure | suspected | cleanup runs once (:96-100) |
| panel order stale after a finish | suspected minor: `refresh` updates in place (:198-202); order is by end date (:49-54, :175-180) | nothing |

### Events

`adopt` :61 (BrowserTab.swift:441); `decideDestination` :139; progress KVO :66-74 (hop, gated :69); `downloadDidFinish` :157; `didFail` :191 (gated :192); `cancel` :84 (DownloadsPanel.swift:230); window `downloadDidChange` DownloadsPanel.swift:616 -> `refresh` :198 -> `configure` :500; panel `show` :124, `reload` :182; thumbnail completion :536-543 (gated by id :540).

### Transition table

| From | Event | Today | Target | Diff |
|---|---|---|---|---|
| writing | didFinish | move, quarantine, finished | same | - |
| row of a writing item | item finished | status "Just now"; icon kept | file icon, then thumbnail | **D12** |
| adopted or writing | cancel | cancelled; WebKit cancel; partial removed | same | - |
| cancelled | late decideDestination | partial path set and returned | return nil | suspected |
| cancelled | late didFinish | moves the partial, marks finished | ignored | suspected |
| cancelled | late didFail | ignored | same | - |
| terminal | progress | ignored | same | - |

### Invariants

1. A row's icon is a function of (id, state, destination) and changes whenever they do. Holds (was D12).
2. After cancel or failure, no WebKit callback changes the item or creates a file. Holds (was suspected 4, proven).
3. A cancelled or failed item leaves no `.loondownload` file. Holds (a late destination request is refused; WebKit's own cancel leaves nothing once it completes).
4. Only finished items have a destination; a file that cannot be quarantined is removed (:173-176). Holds.

Suspected, inherited from before the core (cold review of the core's adoption; neither has a test):

- A partial file whose removal fails is not retried, so it can outlive its item against invariant 3: `DownloadCenter.send` removes it once and drops the error (effects `cancelWebKit` and `deleteFile`). Test: make the removal fail (a read-only downloads folder), cancel, and assert no `.loondownload` file outlives the item.
- A file whose quarantine and removal both fail stays under its final name unquarantined, against invariant 4: `moveAndQuarantine` gives the file its name first. Test: a quarantine writer that throws and a removal that fails; assert nothing is left at the destination. The reviewer's suggested fix: quarantine the staging file before giving it its final name.

### Now in the core

`Packages/LoonRuntime/Sources/LoonRuntime/Downloads.swift` holds each download's phase, progress and end; `DownloadCenter.Item` keeps a `DownloadItem` (`core`) and derives `state`, `destination`, `partial`, `progress` and `endedAt` from it, and `DownloadCenter.send` does the effects. Rows D1 to D12 are cited in the reducer; `DownloadsCoreTests` covers each row and 500 seeded sequences, `DownloadCenterTests` the shell. The host reduces `finished`, runs `moveAndQuarantine`, and keeps the core's `failed` transition from the earlier state when the save fails, so terminal phases still absorb. `ShelfRowView` keys its icon on `RowKey`; a capture's key is `finished(file)`.

### Target shape

Core: `LoonRuntime/Downloads.swift`, one per item, hosted by `DownloadCenter` (DownloadCenter.swift:14), the app-wide owner of every item; `ShelfController` stays the panel's view controller and keys its rows on `rowKey`. File names and paths arrive in event payloads (the host picks the unique name); the core does no IO.

```swift
public enum DownloadPhase: Hashable, Sendable {
    case adopted, writing(partial: URL), finished(URL), failed(String), cancelled
}
public struct DownloadItem: Hashable, Sendable {
    public let id: UUID
    public var phase: DownloadPhase
    public var progress: Double
    public var endedAt: Date?
}
public enum DownloadEvent: Hashable, Sendable {
    case destinationRequested(partial: URL)          // the host chose the hidden partial path
    case progress(Double)
    case finished(destination: URL, at: Date)        // the host chose the unique final name
    case failed(String, at: Date)
    case cancel(at: Date)
}
public enum DownloadEffect: Hashable, Sendable {
    case answerDestination(URL?)                     // nil refuses: a late request after cancel
    case cancelWebKit, deleteFile(URL), moveAndQuarantine(from: URL, to: URL), changed
}
public struct RowKey: Hashable, Sendable { public let id: UUID; public let phase: DownloadPhase }  // icon rebuilt when it changes
public enum DownloadsCore {
    public static func reduce(_ state: DownloadItem, _ event: DownloadEvent) -> (DownloadItem, [DownloadEffect])
    public static func rowKey(_ state: DownloadItem) -> RowKey
}
```

Every event in `finished`, `failed` or `cancelled` returns the state unchanged, except that a late `destinationRequested` answers nil (invariants 2 and 3).

---

## Machine 8. Launch and window restore

### Sequence today (all synchronous on the main thread until step 12)

1. `LoonMain.run` (BrowserApplication.swift:761): parse, optional FlowTrace sink, regular activation (:785), `app.run` (:788).
2. `applicationWillFinishLaunching`: main menu (:643-645).
3. `applicationDidFinishLaunching` -> `openLibrary` (:647-666).
4. `BrowserApplication.init` (:78-108): "LibraryOpen" (rename, open SQLite), downloads, `resumeProfileRemovals`, `.archiveIdleTabs` straight on the store (:104), archive timer.
5. `openWindow(urls:)` (:479): "WindowOpen" begins.
6. `BrowserWindowController.init` (BrowserWindowController.swift:62-129): window, split controller, sidebar, page area, sidebar KVO with `.initial` (:113-122), `syncWithState` (:124): outline rebuild 1 and `showPages` with nothing selected.
7. `restoreSelection` (:335) -> `select(node:activate: false)` (:349).
8. `liveTab` (BrowserApplication.swift:355): SQLite session read (:360), `context(for:)` on first use: data store, extension host, coordinator, restore Task (:127-146).
9. `take` (:438); `takeSplitMembers` (SplitViewCommands.swift:112): `liveTab` and `take` for each split page.
10. `showPages` (SplitViewCommands.swift:54) -> `showSplit` -> each pane's `show` (:87) -> `ensureWebView` (ContentViewController.swift:182): web view created ("WebViewCreate", BrowserTab.swift:165), extension window and tab opened (BrowserWindowController.swift:607-616), predicted zoom (store read), `interactionState` restore or `load`.
11. Back in `select`: outline rebuild 2 (:379), navigation refresh, title, strip.
12. `setFrameAutosaveName` (BrowserApplication.swift:490-491), then `showWindow` (:492); `NSApp.activate` (:649).

Measured: 0.67 s with one restored page, 1.3 s with a four-page split, before the window shows. Inference: (1.3 - 0.67) / 3 is about 0.21 s per extra restored page, so per-web-view work dominates the increment. The fixed part includes the profile runtime and the first web view. Not measured: the two outline rebuilds (steps 6 and 11), two `showPages` runs, the extension tab per web view, the session read per tab.

### States

`libraryOpening`, `libraryFailed` (error window, :668-686), `windowBuilding`, `selectionRestoring` (web views created here today), `windowShown`, `pagesLoading`, `ready`. Hidden runs never enter `windowShown`.

### Transition table

| From | Event | Today | Target |
|---|---|---|---|
| windowBuilding | init done | `syncWithState` with nothing selected | resolve the selection first; one sync |
| selectionRestoring | select remembered node | live tabs and every pane's web view created | panes hold their tabs with no view yet (page background) |
| selectionRestoring | done | `showWindow` | `showWindow` |
| windowShown | first frame on screen | none | create the focused pane's web view |
| attaching | a web view created | none | next pane's web view on the next run-loop turn |
| attaching | a waiting tab closed or moved | none | skip it (re-check `host === window && !isClosed`) |

### Invariants

1. In a shown launch, no "WebViewCreate" begins before "WindowOpen" ends and the first frame is on screen. Broken: measured stall (no test).
2. The focused pane's web view is created first.
3. Each restored tab applies its saved `interactionState` exactly once.
4. At most one outline rebuild happens before the window shows. Unmeasured candidate.

### Out-of-order

The extension restore Task runs alongside (D09). The frame autosave can resize the window after `showPages` (BrowserApplication.swift:490), re-running split fitting through `windowDidResize` (BrowserWindowController.swift:689-693). Deferred creation adds a new stale case: a deferred attach for a tab closed or moved before its turn.

### Target shape

No `LoonRuntime` core: this is a sequencing fix in migration step 1, and it needs no new architecture. `ContentViewController.show(_:)` stops creating web views while the window has not shown yet (today :182). Instead, `BrowserWindowController` attaches them after the first frame: the focused pane first, then one per run-loop turn, each re-checking that its tab is still hosted here and open. In machine 1's terms, a restored pane stays `noView(pending:)` until its `.show`.

Proof: with `LOON_FLOW_LOG`, a new `WindowShown` event (through the existing `FlowTrace.event`, FlowTrace.swift:89) comes after "WindowOpen" ends and before the first "WebViewCreate" begins. The launch benchmark's stall before the window falls.

---

## Ranking (user harm x evidence)

1. **Page lifecycle (machine 1).** Five proven (D01, D02, D03, D04, D15) plus four suspected: wrong address, a wrong record that survives relaunch, an error over a live page, a Reload that does not bring the page back, lost zoom.
2. **Tab presentation and archiving (machine 4).** Three proven (D10a, D10b, D11): a page vanishes with its input from a window that shows it, the selection is lost, rows go stale.
3. **Launch and window restore (machine 8).** Measured 0.67 s and 1.3 s main-thread stalls before the window shows, on every launch, growing with restored panes; no defect test.
4. **Page requests (machine 2).** One proven (D05), with severe harm: after one navigation, the camera is refused silently for the rest of the session.
5. **Sidebar editing and reload (machine 5).** Three proven (D07, D08, D13): any unrelated command saves a half-typed name, a width drag is lost, a hint stays.
6. **Profile runtime (machine 3).** One proven (D06): a deleted profile's folder and data store come back. Privacy harm, rare trigger.
7. **Extension action and popup (machine 6).** Two proven (D09, D14): toolbar late by the slowest worker's 10 s timeout, popup closes under the person.
8. **Downloads (machine 7).** One proven (D12), cosmetic; partial-file problems only suspected.

**Order of work:** the migration order in [architecture.md](architecture.md). The performance steps go first because they are measured and need no new architecture; then the cores follow this ranking, with the launch fix folded into step 1.

## Proven

D01, D02, D03, D04, D15 (machine 1); D05 (2); D06 (3); D10a, D10b (4; D11 is fixed); D09, D14 (6); download callbacks after the end (7, suspected 4, fixed).

## Suspected, with the test or trace that would prove each

| # | Suspected | Where | Test or trace |
|---|---|---|---|
| 1 | Enabling an extension while it uninstalls leaves an orphan | ExtensionHost.swift:319-336 vs :189-197 | Start `uninstall` in a Task, call `enable` once it passes the unload (:322-324), await both; assert `installedExtension(id) == nil` and no `controller.extensionContexts` entry has `uniqueIdentifier == id.rawValue` |
| 2 | Restored-history download replay | BrowserTab.swift:131-133, :441-448 | Kept tab with saved session whose current URL now answers `Content-Disposition: attachment`; relaunch twice; assert the second launch adopts no download |
| 3 | Truncated-page error over a rendered page | BrowserTab.swift:480-483, ContentViewController.swift:237-245 | Server sends headers and half a body, then resets; after commit and `!isLoading`, assert `pageError == nil` and the problem view hidden |
| 4 | Download callbacks not gated on state: **proven and fixed** | DownloadCenter.swift | `DownloadCenterTests.testALateDestinationRequestAfterACancelIsRefused` and `testALateFinishAfterACancelSavesNothing` failed before `DownloadsCore`; terminal phases now absorb every callback |
| 5 | `capturePage` Task outlives its tab | DownloadsPanel.swift:644-667 (captures the view, no tab check after awaits) | Close the tab inside `captureDestinationOverride`; assert nothing is saved, and a weak reference to the web view is nil once the Task ends |
| 6 | Install racing a profile popup switch | ExtensionsSettings.swift:209-230 | Start `installPackage` in a Task, call `select(profile: other)` at once, await; assert `reviewingID` is nil or names an extension in `installed` |
| 7 | `closeNode` selects a neighbour after the store refused | BrowserWindowController.swift:503-514 | Two tabs; make the store refuse (`store.close()`); `closeNode(first)`; assert `selectedNodeID == first` |
| 8 | One window's split replaced by another window's | SplitViewCommands.swift:112-121, Reducer.swift:275-278 | Two windows on one space; W opens split (p1, p2); W2 opens a split with p3, p4; assert W still shows a page in each pane it shows (or its split) |
| 9 | A cancelled download leaves its partial file: not reproduced with real WebKit (only a late destination request left one, which the core now refuses) | DownloadCenter.swift | `DownloadCenterTests.testNoPartialFileOutlivesACancelOrAFailure` (passes) |
| 10 | Background-check run never writes its receipt | BackgroundCheck.swift:55-213 | `waitUntilSettled` is bounded by a 20 s `Date` deadline (:299-313), so it cannot wait forever while the main thread idles. Unbounded awaits: `callAsyncJavaScript` in `describe` (:279) and `runFind` (:49), `WindowSnapshot.png` (:163), WebKit removals in `waitForProfileRemovals` (:103 -> BrowserApplication.swift:337-344), and `BrowserProfile.removeStorage` in the discard loop (:192) that the benchmark's `--discard-profile` runs. Trace: FlowTrace begin and end around each await in `run()`; a stuck run's last unmatched begin names it |
| 11 | A late failure of a replaced navigation shows an error over the newer load | BrowserTab.swift:474-478, :494-508 | Navigation A to a server that resets after a delay; start B; assert no `pageError` once B commits |
| 12 | Prompt attribution and the camera check use the provisional URL | BrowserTab.swift:370, :535, :548, :575 | Camera prompt up, start a page-initiated slow navigation, press Allow; assert `.grant`. Alert during a slow cross-origin navigation; assert `embeddingOrigin == nil` |
| 13 | A prompt dismissed by crash or close is remembered as a denial | BrowserTab.swift:513, :332, :549 | D05's flow with `kill` or `close` instead of navigation; assert `deniedPermissions` stays empty |
| 14 | A crash during a load sets both `pageError` and `isCrashed` | BrowserTab.swift:494-515 | Hold a slow load, SIGKILL the content process; assert `pageError == nil && isCrashed` |
| 15 | The rename's end re-enters `reload` from inside `reloadData` | SidebarViewController.swift:395, :779-785 | Count nested `reload` calls during D07's flow; assert depth 1 |
| 16 | Profile removal fails while a resurrected context holds the store | BrowserApplication.swift:312-334 | Delete a profile, call `context(for:)` before `waitForProfileRemovals`; assert pending removals end empty |
| 17 | Downloads panel order stale after a finish | DownloadsPanel.swift:198-202 | Two downloads, finish the older; assert it moves to row 0 without reopening the panel |
| 18 | Split layout defect: a runtime "Conflicting constraints detected" warning at `PageArea.swift:224` (`layoutPanes` setting pane frames), seen in `MultiPaneSplitTests.testClosingRemovingPopupsAndANarrowWindow` (MultiPaneSplitTests.swift:170) only in full-suite runs | PageArea.swift:221-231 | A test that fails on any unsatisfiable-constraint log during that scenario |
