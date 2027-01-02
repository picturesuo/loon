// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Loon's bridge to the Chromium Embedded Framework (CEF). Only plain Objective-C crosses this header, so Swift
// never sees CEF's C++ types and the shell compiles without knowing them. Every call and every delegate message
// happens on the main thread, which is CEF's UI thread here: CEF runs on Loon's own run loop through an external
// message pump.

#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Loon's application object. CEF needs the application to say whether it is inside `sendEvent:`, which it
/// reads to keep nested run loops (menus, drags) from running page tasks at the wrong time.
NS_SWIFT_UI_ACTOR
@interface LoonApplication : NSApplication
/// Makes the process's application a LoonApplication: creates it as one, or changes a plain NSApplication
/// already made (a test runner's) into one. Returns NO when another subclass already holds the place.
+ (BOOL)adoptSharedApplication;
@end

/// Where the engine's files are and where its data goes. Every path is a folder or file on this Mac.
NS_SWIFT_UI_ACTOR
@interface LCEngineConfiguration : NSObject
/// `Chromium Embedded Framework.framework`.
@property (nonatomic, copy) NSString *frameworkPath;
/// The base helper's executable: `…/Loon Helper.app/Contents/MacOS/Loon Helper`. The Renderer, GPU, Plugin and
/// Alerts helpers sit beside it under the same name with their kind in parentheses.
@property (nonatomic, copy) NSString *helperPath;
/// The app bundle the framework sits in, or nil outside one.
@property (nonatomic, copy, nullable) NSString *mainBundlePath;
/// Whether Chromium's processes run in its sandbox, which lets them read only inside the running app's own
/// bundle: false for tests, which run the framework from a stand-in app.
@property (nonatomic) BOOL sandboxed;
/// The parent of every profile's data folder.
@property (nonatomic, copy) NSString *rootCachePath;
/// Where Chromium writes its log, or nil for none.
@property (nonatomic, copy, nullable) NSString *logPath;
/// Where Chromium records the network requests of every one of its processes (its NetLog, as JSON), or nil for
/// none. The file is complete once the engine shuts down.
@property (nonatomic, copy, nullable) NSString *netLogPath;
/// Chromium's stand-in camera and microphone instead of the Mac's, for tests, which then pass on a Mac whose
/// camera is off or taken. Pages still ask for them.
@property (nonatomic) BOOL usesFakeMediaDevices;
/// Chromium's `host-resolver-rules`, for tests that send a named site, such as an ad server, to a local one.
@property (nonatomic, copy, nullable) NSString *hostResolverRules;
@end

/// The one Chromium engine of this process. It starts at most once, on first use, and cannot start again after
/// it shut down: Chromium allows one initialization per process.
NS_SWIFT_UI_ACTOR
@interface LCEngine : NSObject
/// Whether `start` already succeeded and `shutdown` has not run.
@property (class, nonatomic, readonly) BOOL isRunning;
/// Loads the framework and initializes CEF. Returns NO with `error` set when the framework or a helper is
/// missing, or CEF refused to start.
+ (BOOL)startWithConfiguration:(LCEngineConfiguration *)configuration error:(NSError *_Nullable *_Nullable)error;
/// Closes every browser still open, lets CEF finish closing them, and shuts CEF down. Call once, at quit.
+ (void)shutdown;
/// Runs pending engine work now. For tests that wait on the main run loop.
+ (void)pumpOnce;
/// The major version of the Chromium Loon was built with, known without starting the engine.
@property (class, nonatomic, readonly) NSInteger chromiumMajorVersion;
@end

/// One profile's storage: its cookies, caches and site data, in a folder of its own under the root cache path.
NS_SWIFT_UI_ACTOR
@interface LCRequestContext : NSObject
- (instancetype)init NS_UNAVAILABLE;
/// Nil when the engine is not running.
- (nullable instancetype)initWithCachePath:(NSString *)cachePath;
@property (nonatomic, readonly, copy) NSString *cachePath;
@end

typedef NS_ENUM(NSInteger, LCDialogKind) {
    LCDialogKindAlert,
    LCDialogKindConfirm,
    LCDialogKindPrompt,
};

typedef NS_OPTIONS(NSUInteger, LCMediaAccess) {
    LCMediaAccessMicrophone = 1 << 0,
    LCMediaAccessCamera = 1 << 1,
};

typedef NS_ENUM(NSInteger, LCOpenDisposition) {
    LCOpenDispositionCurrentTab,
    LCOpenDispositionForegroundTab,
    LCOpenDispositionBackgroundTab,
    LCOpenDispositionWindow,
    LCOpenDispositionOther,
};

typedef NS_ENUM(NSInteger, LCNavigationDecision) {
    LCNavigationDecisionAllow,
    LCNavigationDecisionCancel,
};

/// A download as Chromium reports it.
NS_SWIFT_UI_ACTOR
@interface LCDownloadUpdate : NSObject
@property (nonatomic, readonly) uint32_t identifier;
@property (nonatomic, readonly) int64_t receivedBytes;
@property (nonatomic, readonly) int64_t totalBytes;
@property (nonatomic, readonly) BOOL isComplete;
@property (nonatomic, readonly) BOOL isCanceled;
@property (nonatomic, readonly) BOOL isInterrupted;
@property (nonatomic, readonly, copy) NSString *fullPath;
@property (nonatomic, readonly, copy) NSString *url;
@end

@class LCBrowser;
@class LCHistoryEntry;

/// What a Chromium page tells its tab. Messages arrive on the main thread.
NS_SWIFT_UI_ACTOR
@protocol LCBrowserDelegate <NSObject>
/// The page view exists: its browser was created and placed in the parent view.
- (void)browserDidCreate:(LCBrowser *)browser;
/// A main-frame navigation is about to start (or follow a server redirect). `linkClick` is whether the person
/// started it in the page, with a link or a script answering their click, rather than by a form, Back, Forward or
/// reload. `sendsForm` is whether the request is a POST. Return Cancel to stop it.
- (LCNavigationDecision)browser:(LCBrowser *)browser willNavigateMainFrameTo:(NSString *)url
                    userGesture:(BOOL)userGesture isRedirect:(BOOL)isRedirect linkClick:(BOOL)linkClick
                      sendsForm:(BOOL)sendsForm;
/// A link the page asked to open elsewhere (Command-click, middle-click, Shift-click). Return YES when the shell
/// opened it, NO to load it in this page instead. (A `target=_blank` link asks for a popup instead.)
- (BOOL)browser:(LCBrowser *)browser openURL:(NSString *)url disposition:(LCOpenDisposition)disposition
    userGesture:(BOOL)userGesture;
/// The person clicked a link to a web page with ⌥, or ⌥ and ⌘, held (`modifiers`); the page did not follow it, and
/// Chromium's own action for those keys (a download or a background tab) did not happen.
- (void)browser:(LCBrowser *)browser linkClicked:(NSString *)url modifiers:(NSEventModifierFlags)modifiers;
/// What the `<audio>` and `<video>` elements of one frame of the page do now. `frame` names the frame for
/// `sendMediaCommand:toFrame:`. An element counts as audible while it plays with its own volume up, whether or not
/// the page is muted.
- (void)browser:(LCBrowser *)browser mediaInFrame:(NSString *)frame audible:(BOOL)audible playing:(BOOL)playing
      resumable:(BOOL)resumable;
/// The frame's document went away, and its media with it.
- (void)browser:(LCBrowser *)browser mediaFrameGone:(NSString *)frame;
/// Whether the page has an audio context running (Web Audio) changed.
- (void)browser:(LCBrowser *)browser webAudioRunningChanged:(BOOL)running;
/// The page went from silent to making sound that can be heard, or could be if it were not muted. Chromium does not
/// say when it falls silent.
- (void)browserWasHeard:(LCBrowser *)browser;
/// The main frame committed a new document.
- (void)browser:(LCBrowser *)browser didCommitMainFrameURL:(NSString *)url;
/// The main frame's document finished loading.
- (void)browser:(LCBrowser *)browser didFinishMainFrameWithStatus:(int)httpStatusCode;
/// A main-frame load failed. `committed` is whether it failed after its document committed.
- (void)browser:(LCBrowser *)browser didFailMainFrameURL:(NSString *)url code:(int)code text:(NSString *)text
      committed:(BOOL)committed;
- (void)browser:(LCBrowser *)browser loadingChanged:(BOOL)isLoading canGoBack:(BOOL)canGoBack
   canGoForward:(BOOL)canGoForward;
- (void)browser:(LCBrowser *)browser addressChanged:(NSString *)url;
- (void)browser:(LCBrowser *)browser titleChanged:(NSString *)title;
- (void)browser:(LCBrowser *)browser progressChanged:(double)progress;
- (void)browser:(LCBrowser *)browser iconURLsChanged:(NSArray<NSString *> *)urls;
/// The page's render process ended.
- (void)browserRenderProcessDidTerminate:(LCBrowser *)browser;
/// A page called `window.open` or followed a link to a new window. Return a browser prepared with
/// `initPopupInParentView:delegate:` to show it, or nil to refuse it.
- (nullable LCBrowser *)browser:(LCBrowser *)browser popupForURL:(NSString *)url userGesture:(BOOL)userGesture;
/// The page closed itself (`window.close`). Return YES when the shell will close the tab itself.
- (BOOL)browserPageRequestsClose:(LCBrowser *)browser;
/// The browser is gone: closed by the shell or the page. Nothing else arrives after this.
- (void)browserDidClose:(LCBrowser *)browser;
/// An alert, confirm or prompt. Call `completion` once, on the main thread.
- (void)browser:(LCBrowser *)browser runDialog:(LCDialogKind)kind message:(NSString *)message
    defaultText:(NSString *)defaultText origin:(NSString *)origin
     completion:(void (^)(BOOL accepted, NSString *_Nullable text))completion;
/// A request for the camera or microphone from `origin`, a frame of the page. Call `completion` once.
- (void)browser:(LCBrowser *)browser requestMediaAccess:(LCMediaAccess)access origin:(NSString *)origin
     completion:(void (^)(BOOL allowed))completion;
/// An `<input type=file>` choice. Call `completion` once, with nil when cancelled.
- (void)browser:(LCBrowser *)browser runOpenPanelAllowingMultiple:(BOOL)multiple directories:(BOOL)directories
     completion:(void (^)(NSArray<NSString *> *_Nullable paths))completion;
/// A download is about to start. Return the path to write it to, or nil to refuse it; its progress then goes to
/// the handler given to `LCDownloads`, whether or not this page is still open.
- (nullable NSString *)browser:(LCBrowser *)browser downloadWillBegin:(uint32_t)identifier url:(NSString *)url
                 suggestedName:(NSString *)suggestedName;
/// A key press is about to reach the page. Return YES to take it from the page.
/// YES once the page asks for a download, NO once Chromium reported or dropped every download it asked for. A page
/// can close, and its tab go, before Chromium reports one, which `browser:downloadWillBegin:` must still take.
- (void)browser:(LCBrowser *)browser awaitsDownloads:(BOOL)awaits;
- (BOOL)browser:(LCBrowser *)browser willSendKeyEvent:(NSEvent *)event;
/// The page did not handle a key press.
- (void)browser:(LCBrowser *)browser unhandledKeyEvent:(NSEvent *)event;
/// The page took the keyboard, or was clicked.
- (void)browserDidTakeFocus:(LCBrowser *)browser;
/// A document of the page received text input for the first time.
- (void)browserDidReceiveTextInput:(LCBrowser *)browser;
/// A password field in the frame that shows `address` was typed in for the first time.
- (void)browser:(LCBrowser *)browser passwordInputInFrameAt:(NSString *)address;
/// The page's document, whose origin its renderer gives as `origin`, asks for a passkey, or with no `json` no longer
/// wants the one it asked for under `identifier`. `gesture` is whether the person had just clicked or pressed a key
/// in it. Answer with `answerPasskeyRequest:json:`. Embedded frames never ask.
- (void)browser:(LCBrowser *)browser passkeyRequest:(int)identifier json:(nullable NSString *)json gesture:(BOOL)gesture
         origin:(NSString *)origin;
/// A document of the page reported its sign-in fields, as `LoonPasswordScript.h` describes `kind` and `json`.
/// `frame` is Chromium's identifier for its frame, `address` the frame's address as the browser process committed it
/// and `origin` the document's origin as its renderer had it. Answer with `fillPasswordInFrame:json:`.
- (void)browser:(LCBrowser *)browser passwordFields:(NSString *)kind json:(NSString *)json inFrame:(NSString *)frame
        address:(NSString *)address origin:(NSString *)origin isMain:(BOOL)isMain;
/// The page entered or left full screen.
- (void)browser:(LCBrowser *)browser fullscreenChanged:(BOOL)fullscreen;
/// The page started or stopped capturing the camera or microphone.
- (void)browser:(LCBrowser *)browser mediaCaptureChangedVideo:(BOOL)video audio:(BOOL)audio;
@end

/// One Chromium page, drawn by Chromium's own view inside `parentView`.
NS_SWIFT_UI_ACTOR
@interface LCBrowser : NSObject
- (instancetype)init NS_UNAVAILABLE;
/// Creates the page in `parentView` and starts loading `url`, or nothing when it is empty. Nil when the engine
/// is not running.
- (nullable instancetype)initWithContext:(LCRequestContext *)context parentView:(NSView *)parentView
                                     url:(NSString *)url delegate:(id<LCBrowserDelegate>)delegate;
/// A page in a Chrome-style window of its own that is never shown, for Chromium's own pages such as
/// chrome://extensions, whose APIs exist only in Chrome-style windows. Nil when the engine is not running.
- (nullable instancetype)initHiddenWithContext:(LCRequestContext *)context url:(NSString *)url
                                      delegate:(id<LCBrowserDelegate>)delegate
    NS_SWIFT_NAME(init(hiddenWith:url:delegate:));
/// A page that Chromium will create for a popup the opener asked for; returned from `popupForURL:`.
- (instancetype)initPopupInParentView:(NSView *)parentView delegate:(id<LCBrowserDelegate>)delegate;

@property (nonatomic, weak, nullable) id<LCBrowserDelegate> delegate;
@property (nonatomic, readonly) NSView *parentView;
/// Whether the page view exists and has not closed.
@property (nonatomic, readonly) BOOL isLive;
@property (nonatomic, readonly, copy, nullable) NSString *url;
@property (nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly) BOOL isLoading;
@property (nonatomic, readonly) BOOL canGoBack;
@property (nonatomic, readonly) BOOL canGoForward;
/// The address of the entry Back or Forward would show.
@property (nonatomic, readonly, copy, nullable) NSString *backURL;
@property (nonatomic, readonly, copy, nullable) NSString *forwardURL;
/// Whether the page's history holds an entry with a `user:password@` address.
@property (nonatomic, readonly) BOOL historyHoldsUserInfo;
/// The whole back and forward history, oldest first, the current page included.
@property (nonatomic, readonly, copy) NSArray<LCHistoryEntry *> *historyEntries;
/// Whether the shown entry was loaded over HTTPS with no insecure content.
@property (nonatomic, readonly) BOOL hasOnlySecureContent;
/// Page zoom as a factor; 1 is actual size.
@property (nonatomic) double zoomFactor;
/// Gives every page its zoom again, for when a page comes on screen or leaves it. Chromium keeps one zoom for all
/// of a profile's pages on a host, so the pages on screen set it, and those of one host share their smallest.
+ (void)settleZooms;
/// Whether every sound of the page is silenced, Web Audio included: Chromium's own answer once the page exists, and
/// kept until then for the page Chromium creates.
@property (nonatomic) BOOL audioMuted;
/// Whether an audio context of the page runs now.
@property (nonatomic, readonly) BOOL webAudioRunning;

- (void)loadURL:(NSString *)url;
- (void)reload;
- (void)goBack;
- (void)goForward;
- (void)stopLoading;
/// Searches the page, selecting the match. `completion` gets the number of matches.
- (void)find:(NSString *)text forward:(BOOL)forward findNext:(BOOL)findNext completion:(void (^)(int matches))completion;
/// Ends the search: the highlights of every match go, and the current match stays selected.
- (void)stopFinding;
/// A PNG of the visible page, or nil.
- (void)captureSnapshotWithCompletion:(void (^)(NSData *_Nullable png))completion;
/// Runs `functionBody` as the body of an async function in the main frame, with `args` (a JSON object) bound
/// to its names, and returns its result as JSON, or nil when it threw or the page went away.
- (void)evaluateFunctionBody:(NSString *)functionBody argumentsJSON:(NSString *)argumentsJSON
                  completion:(void (^)(NSString *_Nullable resultJSON))completion;
/// Sends a DevTools protocol command to the page, such as `Runtime.evaluate`, with `paramsJSON` (a JSON
/// object), and returns its answer: the result object when `succeeded`, otherwise the error object, or nil when
/// the page went away.
- (void)executeDevToolsMethod:(NSString *)method paramsJSON:(NSString *)paramsJSON
                   completion:(void (^)(NSString *_Nullable resultJSON, BOOL succeeded))completion;
/// Lets the page's renderer save work while it is not on screen.
- (void)setHidden:(BOOL)hidden;
- (void)setFocused:(BOOL)focused;
/// Ends the page's full screen; `browser:fullscreenChanged:` tells of it. Nothing happens when it is not in full screen.
- (void)exitFullscreen;
/// Shows macOS's print panel for the page.
- (void)print NS_SWIFT_NAME(showPrintPanel());
/// A left click at `point`, in points from the page's top left, as Chromium gets one from the mouse: the page
/// treats it as the person's gesture. For tests, whose windows are never on screen to take real events.
- (void)clickAtPoint:(CGPoint)point;
/// The same click with `modifiers` (Shift, Control, Option and Command) held.
- (void)clickAtPoint:(CGPoint)point modifiers:(NSEventModifierFlags)modifiers;
/// Sends `command` to the media of `frame`, as `browser:mediaInFrame:…` named it: "pause" pauses what plays,
/// "play" plays again what "pause" paused.
- (void)sendMediaCommand:(NSString *)command toFrame:(NSString *)frame;
/// Answers the shown document's passkey request `identifier`.
- (void)answerPasskeyRequest:(int)identifier json:(NSString *)json;
/// Hands `json` to the password script of the document in `frame`, as `browser:passwordFields:…` named it.
- (void)fillPasswordInFrame:(NSString *)frame json:(NSString *)json;
/// Closes the page; `browserDidClose:` follows.
- (void)close;
@end

/// The scripts of `LoonPasskeyScript.h`, which Chromium pages get from their helper and WebKit pages from Loon.
FOUNDATION_EXPORT NSString *const LCPasskeyPageScript;
FOUNDATION_EXPORT NSString *const LCPasskeyGestureScript;
/// The script of `LoonPasswordScript.h`, which Chromium documents get from their helper and WebKit ones from Loon.
FOUNDATION_EXPORT NSString *const LCPasswordPageScript;

/// One page in a browser's back and forward history.
@interface LCHistoryEntry : NSObject
@property (nonatomic, copy) NSString *url;
@property (nonatomic, copy) NSString *title;
@end

/// Every download of the engine, by Chromium's identifier. A download outlives the page that started it.
NS_SWIFT_UI_ACTOR
@interface LCDownloads : NSObject
/// Sends each later update of the download to `handler`, until it completes, is cancelled or is interrupted.
+ (void)observe:(uint32_t)identifier handler:(void (^)(LCDownloadUpdate *update))handler;
+ (void)cancel:(uint32_t)identifier;
@end

/// The way to macOS's Spotlight service for Loon and for Chromium, with a time limit. Spotlight can stop
/// answering, and a call to it then never returns; nothing may wait on one without a limit. The engine sends
/// through `shared` the call Chromium makes as a download ends, to record where the file came from, which
/// Chromium itself makes with no limit and waits on before it reports the download complete.
///
/// One call is out at a time. A caller whose answer has not come within the limit gets nil, and while that call
/// is still out every caller gets nil at once, so a silent Spotlight costs one wait rather than one for each
/// file. Any thread may ask.
NS_SWIFT_SENDABLE
@interface LCSpotlight : NSObject
/// The one Loon's calls and Chromium's own go through: 2 seconds.
@property (class, nonatomic, readonly) LCSpotlight *shared;
- (instancetype)init NS_UNAVAILABLE;
/// `limit` is how long a caller waits for its answer, in seconds.
- (instancetype)initWithLimit:(NSTimeInterval)limit NS_DESIGNATED_INITIALIZER;
/// Runs `ask`, which calls Spotlight, on another thread and returns its answer, or nil when it gave none in time.
/// An answer that comes late is dropped.
- (nullable id)ask:(NS_SWIFT_SENDABLE id _Nullable (^)(void))ask;
/// How many times `ask:` was called, answered or not (for tests).
@property (readonly) NSUInteger asked;
/// For tests: while YES every call is held before it reaches Spotlight, as a Spotlight that has stopped answering
/// holds it; NO lets the held calls go on.
@property BOOL givesNoAnswer;
@end

NS_ASSUME_NONNULL_END
