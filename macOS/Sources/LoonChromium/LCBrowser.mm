// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "LoonChromium.h"
#import "LCPrivate.h"
#import "LoonChromiumIPC.h"
#import "LoonPasskeyScript.h"
#import "LoonPasswordScript.h"

#include <cmath>
#include <map>
#include <vector>

#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_devtools_message_observer.h"
#include "include/cef_parser.h"
#include "include/cef_request_context_handler.h"
#include "include/cef_ssl_status.h"
#include "include/views/cef_browser_view.h"
#include "include/views/cef_window.h"
#include "include/views/cef_window_delegate.h"

NSString *const LCPasskeyPageScript = @LOON_PASSKEY_PAGE_SCRIPT;
NSString *const LCPasskeyGestureScript = @LOON_PASSKEY_GESTURE_SCRIPT;
NSString *const LCPasswordPageScript = @LOON_PASSWORD_PAGE_SCRIPT;

@interface LCDownloadUpdate ()
- (instancetype)initWithItem:(CefRefPtr<CefDownloadItem>)item;
@end

@interface LCDownloads ()
+ (void)deliver:(CefRefPtr<CefDownloadItem>)item callback:(CefRefPtr<CefDownloadItemCallback>)callback;
@end

@interface LCBrowser ()
- (void)clientDidCreate:(CefRefPtr<CefBrowser>)browser;
- (BOOL)clientWillClose;
- (void)clientDownloadRequested:(NSString *)url;
- (void)clientDownloadRequestEnded:(NSArray<NSString *> *)urls;
- (void)clientDidClose;
- (void)clientDownload:(uint32_t)identifier inProgress:(BOOL)inProgress;
- (void)closeNow;
- (void)clientLoadStarted;
- (void)clientCommitted:(NSString *)url;
- (void)clientLoadingChanged:(BOOL)loading back:(BOOL)back forward:(BOOL)forward;
- (void)clientAddress:(NSString *)url;
- (void)clientTitle:(NSString *)title;
- (void)clientFailed:(NSString *)url code:(int)code text:(NSString *)text;
- (void)clientFindResult:(int)count;
- (void)clientEvaluateResult:(int)identifier ok:(BOOL)ok json:(NSString *)json;
- (void)clientDevToolsResult:(int)identifier success:(BOOL)success json:(NSData *)json;
- (void)clientWebAudioEvent:(NSString *)method params:(NSData *)params;
- (void)clientRenderProcessEnded;
- (void)clientCapturesMedia:(BOOL)captures;
@property (nonatomic, readonly) CefRefPtr<CefClient> cefClient;
@property (nonatomic, readonly, nullable) NSView *pageView;
@property (nonatomic, readonly) BOOL closeRequestedByShell;
@property (nonatomic, readonly) BOOL committedCurrentLoad;
@end

namespace {

NSString *ToNS(const CefString &value) {
    std::string utf8 = value.ToString();
    return [[NSString alloc] initWithBytes:utf8.data() length:utf8.size() encoding:NSUTF8StringEncoding] ?: @"";
}

CefString ToCef(NSString *value) {
    return CefString(value.UTF8String ?: "");
}

LCOpenDisposition ToDisposition(cef_window_open_disposition_t disposition) {
    switch (disposition) {
        case CEF_WOD_CURRENT_TAB: return LCOpenDispositionCurrentTab;
        case CEF_WOD_NEW_FOREGROUND_TAB: return LCOpenDispositionForegroundTab;
        case CEF_WOD_NEW_BACKGROUND_TAB: return LCOpenDispositionBackgroundTab;
        case CEF_WOD_NEW_POPUP:
        case CEF_WOD_NEW_WINDOW: return LCOpenDispositionWindow;
        default: return LCOpenDispositionOther;
    }
}

NSEventModifierFlags ToModifierFlags(int flags) {
    NSEventModifierFlags modifiers = 0;
    if (flags & EVENTFLAG_SHIFT_DOWN) modifiers |= NSEventModifierFlagShift;
    if (flags & EVENTFLAG_CONTROL_DOWN) modifiers |= NSEventModifierFlagControl;
    if (flags & EVENTFLAG_ALT_DOWN) modifiers |= NSEventModifierFlagOption;
    if (flags & EVENTFLAG_COMMAND_DOWN) modifiers |= NSEventModifierFlagCommand;
    return modifiers;
}

uint32_t ToEventFlags(NSEventModifierFlags modifiers) {
    uint32_t flags = 0;
    if (modifiers & NSEventModifierFlagShift) flags |= EVENTFLAG_SHIFT_DOWN;
    if (modifiers & NSEventModifierFlagControl) flags |= EVENTFLAG_CONTROL_DOWN;
    if (modifiers & NSEventModifierFlagOption) flags |= EVENTFLAG_ALT_DOWN;
    if (modifiers & NSEventModifierFlagCommand) flags |= EVENTFLAG_COMMAND_DOWN;
    return flags;
}

NSHashTable<LCBrowser *> *LiveBrowsers() {
    static NSHashTable *table = [NSHashTable hashTableWithOptions:NSPointerFunctionsStrongMemory];
    return table;
}

class LoonClient : public CefClient,
                   public CefDisplayHandler,
                   public CefLoadHandler,
                   public CefLifeSpanHandler,
                   public CefRequestHandler,
                   public CefJSDialogHandler,
                   public CefDialogHandler,
                   public CefDownloadHandler,
                   public CefFindHandler,
                   public CefPermissionHandler,
                   public CefKeyboardHandler,
                   public CefFocusHandler,
                   public CefFrameHandler,
                   public CefAudioHandler,
                   public CefDevToolsMessageObserver {
   public:
    explicit LoonClient(LCBrowser *owner) : owner_(owner) {}

    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
    CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }
    CefRefPtr<CefDialogHandler> GetDialogHandler() override { return this; }
    CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
    CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
    CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; }
    CefRefPtr<CefKeyboardHandler> GetKeyboardHandler() override { return this; }
    CefRefPtr<CefFocusHandler> GetFocusHandler() override { return this; }
    CefRefPtr<CefFrameHandler> GetFrameHandler() override { return this; }
    CefRefPtr<CefAudioHandler> GetAudioHandler() override { return this; }

    // MARK: Process messages

    bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefProcessId source,
                                  CefRefPtr<CefProcessMessage> message) override {
        const std::string name = message->GetName();
        CefRefPtr<CefListValue> args = message->GetArgumentList();
        LCBrowser *owner = owner_;
        if (name == LOON_IPC_EVALUATE_RESULT && args->GetSize() >= 3) {
            [owner clientEvaluateResult:args->GetInt(0) ok:args->GetBool(1) json:ToNS(args->GetString(2))];
            return true;
        }
        if (name == LOON_IPC_TEXT_INPUT) {
            if (args->GetBool(0)) {
                [owner.delegate browser:owner passwordInputInFrameAt:ToNS(frame->GetURL())];
            } else {
                [owner.delegate browserDidReceiveTextInput:owner];
            }
            return true;
        }
        if (name == LOON_IPC_LINK_CLICK && args->GetSize() >= 2) {
            [owner.delegate browser:owner linkClicked:ToNS(args->GetString(0)) modifiers:ToModifierFlags(args->GetInt(1))];
            return true;
        }
        if (name == LOON_IPC_PASSKEY && args->GetSize() >= 4 && frame->IsMain()) {
            NSString *json = args->GetType(1) == VTYPE_STRING ? ToNS(args->GetString(1)) : nil;
            [owner.delegate browser:owner passkeyRequest:args->GetInt(0) json:json gesture:args->GetBool(2)
                             origin:ToNS(args->GetString(3))];
            return true;
        }
        if (name == LOON_IPC_PASSWORD && args->GetSize() >= 3) {
            [owner.delegate browser:owner passwordFields:ToNS(args->GetString(0)) json:ToNS(args->GetString(1))
                            inFrame:ToNS(frame->GetIdentifier()) address:ToNS(frame->GetURL())
                             origin:ToNS(args->GetString(2)) isMain:frame->IsMain()];
            return true;
        }
        if (name == LOON_IPC_MEDIA) {
            NSString *identifier = ToNS(frame->GetIdentifier());
            if (args->GetSize() >= 3) {
                [owner.delegate browser:owner mediaInFrame:identifier audible:args->GetBool(0) playing:args->GetBool(1)
                              resumable:args->GetBool(2)];
            } else {
                [owner.delegate browser:owner mediaFrameGone:identifier];
            }
            return true;
        }
        return false;
    }

    // MARK: Frames

    void OnFrameDetached(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame) override {
        // A frame leaving for the back-forward cache counts as gone too; its script reports again when it is back.
        LCBrowser *owner = owner_;
        [owner.delegate browser:owner mediaFrameGone:ToNS(frame->GetIdentifier())];
    }

    // MARK: Display

    void OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, const CefString &url) override {
        if (frame->IsMain()) [owner_ clientAddress:ToNS(url)];
    }

    void OnTitleChange(CefRefPtr<CefBrowser>, const CefString &title) override { [owner_ clientTitle:ToNS(title)]; }

    void OnFaviconURLChange(CefRefPtr<CefBrowser>, const std::vector<CefString> &urls) override {
        NSMutableArray<NSString *> *list = [NSMutableArray array];
        for (const auto &url : urls) [list addObject:ToNS(url)];
        LCBrowser *owner = owner_;
        [owner.delegate browser:owner iconURLsChanged:list];
    }

    void OnFullscreenModeChange(CefRefPtr<CefBrowser>, bool fullscreen) override {
        LCBrowser *owner = owner_;
        [owner.delegate browser:owner fullscreenChanged:fullscreen];
    }

    void OnLoadingProgressChange(CefRefPtr<CefBrowser>, double progress) override {
        LCBrowser *owner = owner_;
        [owner.delegate browser:owner progressChanged:progress];
    }

    void OnMediaAccessChange(CefRefPtr<CefBrowser>, bool video, bool audio) override {
        LCBrowser *owner = owner_;
        [owner.delegate browser:owner mediaCaptureChangedVideo:video audio:audio];
        [owner clientCapturesMedia:video || audio];
    }

    // MARK: Sound

    // Chromium offers a page's sound for capture each time the page goes from silent to heard, muted or not. Taking the
    // offer would silence the page.
    bool GetAudioParameters(CefRefPtr<CefBrowser>, CefAudioParameters &) override {
        LCBrowser *owner = owner_;
        [owner.delegate browserWasHeard:owner];
        return false;
    }
    void OnAudioStreamStarted(CefRefPtr<CefBrowser>, const CefAudioParameters &, int) override {}
    void OnAudioStreamPacket(CefRefPtr<CefBrowser>, const float **, int, int64_t) override {}
    void OnAudioStreamStopped(CefRefPtr<CefBrowser>) override {}
    void OnAudioStreamError(CefRefPtr<CefBrowser>, const CefString &) override {}

    // MARK: Load

    void OnLoadingStateChange(CefRefPtr<CefBrowser>, bool isLoading, bool canGoBack, bool canGoForward) override {
        [owner_ clientLoadingChanged:isLoading back:canGoBack forward:canGoForward];
    }

    void OnLoadStart(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, TransitionType) override {
        // Called once the main frame's new document committed, before it loads.
        if (frame->IsMain()) [owner_ clientCommitted:ToNS(frame->GetURL())];
    }

    void OnLoadEnd(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, int status) override {
        if (!frame->IsMain()) return;
        LCBrowser *owner = owner_;
        [owner.delegate browser:owner didFinishMainFrameWithStatus:status];
    }

    void OnLoadError(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, ErrorCode code, const CefString &text,
                     const CefString &url) override {
        if (frame->IsMain()) [owner_ clientFailed:ToNS(url) code:code text:ToNS(text)];
    }

    // MARK: Life span

    bool OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int, const CefString &url, const CefString &,
                       WindowOpenDisposition, bool userGesture, const CefPopupFeatures &, CefWindowInfo &windowInfo,
                       CefRefPtr<CefClient> &client, CefBrowserSettings &, CefRefPtr<CefDictionaryValue> &,
                       bool *) override {
        LCBrowser *owner = owner_;
        LCBrowser *popup = [owner.delegate browser:owner popupForURL:ToNS(url) userGesture:userGesture];
        if (!popup) return true;
        NSView *parent = popup.parentView;
        windowInfo.SetAsChild((__bridge void *)parent, CefRect(0, 0, NSWidth(parent.bounds), NSHeight(parent.bounds)));
        windowInfo.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
        client = popup.cefClient;
        return false;
    }

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        // The observer stays registered only while its registration is held; it holds this client, so it is
        // let go when the page closes.
        devToolsRegistration_ = browser->GetHost()->AddDevToolsMessageObserver(this);
        // Chromium tells a page's embedder nothing of its sound; DevTools' Web Audio events say when an audio
        // context runs, which the elements the helper's script watches do not show.
        browser->GetHost()->ExecuteDevToolsMethod(0, "WebAudio.enable", nullptr);
        [owner_ clientDidCreate:browser];
    }

    bool DoClose(CefRefPtr<CefBrowser>) override {
        // The page's view sits in Loon's window, which CEF must never close: the close finishes by taking the view
        // out of the window instead. A hidden page has a window of its own, which CEF closes.
        return [owner_ clientWillClose];
    }

    void OnBeforeClose(CefRefPtr<CefBrowser>) override {
        devToolsRegistration_ = nullptr;
        [owner_ clientDidClose];
    }

    // MARK: Requests

    bool OnBeforeBrowse(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, CefRefPtr<CefRequest> request,
                        bool userGesture, bool isRedirect) override {
        if (!frame->IsMain()) return false;
        [owner_ clientLoadStarted];
        LCBrowser *owner = owner_;
        if (!owner.delegate) return false;
        // Chromium marks a page's own navigations as links unless a form, Back, Forward or reload started them, and
        // a script's navigation without the person's click as a client redirect.
        const int transition = request->GetTransitionType();
        const BOOL linkClick = userGesture && (transition & TT_SOURCE_MASK) == TT_LINK &&
                               !(transition & (TT_FORWARD_BACK_FLAG | TT_CLIENT_REDIRECT_FLAG));
        LCNavigationDecision decision = [owner.delegate browser:owner willNavigateMainFrameTo:ToNS(request->GetURL())
                                                    userGesture:userGesture
                                                     isRedirect:isRedirect
                                                      linkClick:linkClick
                                                      sendsForm:request->GetMethod().ToString() == "POST"];
        return decision == LCNavigationDecisionCancel;
    }

    bool OnOpenURLFromTab(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, const CefString &url,
                          WindowOpenDisposition disposition, bool userGesture) override {
        LCBrowser *owner = owner_;
        return [owner.delegate browser:owner openURL:ToNS(url) disposition:ToDisposition(disposition)
                           userGesture:userGesture];
    }

    void OnRenderProcessTerminated(CefRefPtr<CefBrowser>, TerminationStatus, int, const CefString &) override {
        LCBrowser *owner = owner_;
        [owner clientRenderProcessEnded];
        [owner.delegate browserRenderProcessDidTerminate:owner];
    }

    // MARK: Dialogs

    bool OnJSDialog(CefRefPtr<CefBrowser>, const CefString &origin, JSDialogType type, const CefString &message,
                    const CefString &defaultText, CefRefPtr<CefJSDialogCallback> callback, bool &) override {
        LCBrowser *owner = owner_;
        if (!owner.delegate) return false;
        LCDialogKind kind = type == JSDIALOGTYPE_ALERT     ? LCDialogKindAlert
                            : type == JSDIALOGTYPE_CONFIRM ? LCDialogKindConfirm
                                                           : LCDialogKindPrompt;
        [owner.delegate browser:owner runDialog:kind message:ToNS(message) defaultText:ToNS(defaultText)
                         origin:ToNS(origin)
                     completion:^(BOOL accepted, NSString *text) {
                         callback->Continue(accepted, ToCef(text ?: @""));
                     }];
        return true;
    }

    bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser>, const CefString &, bool,
                              CefRefPtr<CefJSDialogCallback> callback) override {
        // Loon closes and leaves pages without asking, as its WebKit pages do.
        callback->Continue(true, CefString());
        return true;
    }

    bool OnFileDialog(CefRefPtr<CefBrowser>, FileDialogMode mode, const CefString &, const CefString &,
                      const std::vector<CefString> &, const std::vector<CefString> &, const std::vector<CefString> &,
                      CefRefPtr<CefFileDialogCallback> callback) override {
        LCBrowser *owner = owner_;
        if (mode == FILE_DIALOG_SAVE || !owner.delegate) return false;
        [owner.delegate browser:owner runOpenPanelAllowingMultiple:mode == FILE_DIALOG_OPEN_MULTIPLE
                    directories:mode == FILE_DIALOG_OPEN_FOLDER
                     completion:^(NSArray<NSString *> *paths) {
                         if (!paths) {
                             callback->Cancel();
                             return;
                         }
                         std::vector<CefString> chosen;
                         for (NSString *path in paths) chosen.push_back(ToCef(path));
                         callback->Continue(chosen);
                     }];
        return true;
    }

    // MARK: Downloads

    bool CanDownload(CefRefPtr<CefBrowser>, const CefString &url, const CefString &) override {
        [owner_ clientDownloadRequested:ToNS(url)];
        return true;
    }

    bool OnBeforeDownload(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item, const CefString &suggestedName,
                          CefRefPtr<CefBeforeDownloadCallback> callback) override {
        LCBrowser *owner = owner_;
        // Counted before Loon hears of it: Loon may close the page before Chromium's first progress report.
        [owner clientDownload:item->GetId() inProgress:YES];
        NSString *path = [owner.delegate browser:owner downloadWillBegin:item->GetId() url:ToNS(item->GetURL())
                                   suggestedName:ToNS(suggestedName)];
        // After the delegate's answer: until then it keeps what it needs to take the download.
        [owner clientDownloadRequestEnded:@[ ToNS(item->GetOriginalUrl()), ToNS(item->GetURL()) ]];
        // Returning false cancels the download.
        if (!path) {
            [owner clientDownload:item->GetId() inProgress:NO];
            return false;
        }
        callback->Continue(ToCef(path), false);
        return true;
    }

    void OnDownloadUpdated(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item,
                           CefRefPtr<CefDownloadItemCallback> callback) override {
        [LCDownloads deliver:item callback:callback];
        [owner_ clientDownload:item->GetId() inProgress:item->IsInProgress()];
    }

    // MARK: Find

    void OnFindResult(CefRefPtr<CefBrowser>, int, int count, const CefRect &, int, bool finalUpdate) override {
        if (finalUpdate) [owner_ clientFindResult:count];
    }

    // MARK: Permissions

    bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, const CefString &origin,
                                        uint32_t requested, CefRefPtr<CefMediaAccessCallback> callback) override {
        const uint32_t supported = CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE | CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE;
        LCBrowser *owner = owner_;
        // Screen capture is refused, as on Loon's WebKit pages.
        if ((requested & ~supported) || !owner.delegate) {
            callback->Continue(CEF_MEDIA_PERMISSION_NONE);
            return true;
        }
        LCMediaAccess access = 0;
        if (requested & CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE) access |= LCMediaAccessMicrophone;
        if (requested & CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE) access |= LCMediaAccessCamera;
        [owner.delegate browser:owner requestMediaAccess:access origin:ToNS(origin)
                     completion:^(BOOL allowed) {
                         callback->Continue(allowed ? requested : CEF_MEDIA_PERMISSION_NONE);
                     }];
        return true;
    }

    bool OnShowPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t, const CefString &, uint32_t,
                                CefRefPtr<CefPermissionPromptCallback> callback) override {
        // Notifications, location and the rest are refused; Loon's WebKit pages offer none of them either.
        callback->Continue(CEF_PERMISSION_RESULT_DENY);
        return true;
    }

    // MARK: Keyboard and focus

    bool OnPreKeyEvent(CefRefPtr<CefBrowser>, const CefKeyEvent &, CefEventHandle osEvent, bool *) override {
        NSEvent *event = (__bridge NSEvent *)osEvent;
        LCBrowser *owner = owner_;
        if (!event || !owner.delegate) return false;
        return [owner.delegate browser:owner willSendKeyEvent:event];
    }

    bool OnKeyEvent(CefRefPtr<CefBrowser>, const CefKeyEvent &, CefEventHandle osEvent) override {
        NSEvent *event = (__bridge NSEvent *)osEvent;
        LCBrowser *owner = owner_;
        if (!event || !owner.delegate) return false;
        [owner.delegate browser:owner unhandledKeyEvent:event];
        return true;
    }

    void OnGotFocus(CefRefPtr<CefBrowser>) override {
        LCBrowser *owner = owner_;
        [owner.delegate browserDidTakeFocus:owner];
    }

    // MARK: DevTools

    void OnDevToolsMethodResult(CefRefPtr<CefBrowser>, int identifier, bool success, const void *result,
                                size_t size) override {
        [owner_ clientDevToolsResult:identifier success:success json:[NSData dataWithBytes:result length:size]];
    }

    void OnDevToolsEvent(CefRefPtr<CefBrowser>, const CefString &method, const void *params, size_t size) override {
        const std::string name = method.ToString();
        if (name.rfind("WebAudio.", 0) != 0) return;
        [owner_ clientWebAudioEvent:ToNS(method) params:[NSData dataWithBytes:params length:size]];
    }

   private:
    __weak LCBrowser *owner_;
    CefRefPtr<CefRegistration> devToolsRegistration_;
    IMPLEMENT_REFCOUNTING(LoonClient);
};

class EntryCollector : public CefNavigationEntryVisitor {
   public:
    bool Visit(CefRefPtr<CefNavigationEntry> entry, bool current, int index, int) override {
        urls.push_back(entry->GetURL().ToString());
        titles.push_back(entry->GetTitle().ToString());
        if (current) currentIndex = index;
        return true;
    }
    std::vector<std::string> urls;
    std::vector<std::string> titles;
    int currentIndex = -1;

   private:
    IMPLEMENT_REFCOUNTING(EntryCollector);
};

/// Holds a page in a window that is never shown.
class HiddenWindow : public CefWindowDelegate {
   public:
    explicit HiddenWindow(CefRefPtr<CefBrowserView> page) : page_(page) {}

    // The window takes the page over, which creates it.
    void OnWindowCreated(CefRefPtr<CefWindow> window) override {
        window->AddChildView(page_);
        page_ = nullptr;
    }

    CefRect GetInitialBounds(CefRefPtr<CefWindow>) override { return CefRect(-30000, -30000, 800, 600); }
    cef_show_state_t GetInitialShowState(CefRefPtr<CefWindow>) override { return CEF_SHOW_STATE_HIDDEN; }

   private:
    CefRefPtr<CefBrowserView> page_;
    IMPLEMENT_REFCOUNTING(HiddenWindow);
};

/// Opens a page in a hidden window once its profile's storage is ready: CefBrowserView refuses storage that is still
/// opening, as it is when a profile starts, where CefBrowserHost::CreateBrowser waits for it.
class HiddenPageOpener : public CefRequestContextHandler {
   public:
    HiddenPageOpener(CefRefPtr<CefClient> client, const CefString &url) : client_(client), url_(url) {}

    void OnRequestContextInitialized(CefRefPtr<CefRequestContext> context) override {
        CefRefPtr<CefBrowserView> page =
            CefBrowserView::CreateBrowserView(client_, url_, CefBrowserSettings(), nullptr, context, nullptr);
        client_ = nullptr;
        if (page) CefWindow::CreateTopLevelWindow(new HiddenWindow(page));
    }

   private:
    CefRefPtr<CefClient> client_;
    CefString url_;
    IMPLEMENT_REFCOUNTING(HiddenPageOpener);
};

}  // namespace

// MARK: - LCBrowser

@implementation LCHistoryEntry
@end

/// How long a closing page waits for a download Chromium allowed to start but has not reported.
static const NSTimeInterval LCDownloadRequestWait = 60;

@implementation LCBrowser {
    CefRefPtr<LoonClient> _client;
    CefRefPtr<CefBrowser> _browser;
    NSString *_url;
    NSString *_pendingLoad;
    NSString *_title;
    BOOL _isLoading;
    BOOL _closing;
    BOOL _closed;
    /// Downloads this page started that are still running. Chromium reports a download only to a page that is
    /// still open, so a page closed meanwhile stays open, out of sight, until they end.
    NSMutableSet<NSNumber *> *_downloads;
    /// Downloads Chromium let this page start that it has not reported yet, by address. Chromium drops such a request
    /// when its page closes, so a closing page waits for them too.
    NSCountedSet<NSString *> *_requestedDownloads;
    BOOL _closesAfterDownloads;
    /// The page uses the camera or microphone.
    BOOL _capturesMedia;
    /// The closing page went blank before its requested downloads were reported, so the blank page asks for them again.
    BOOL _asksForDownloadsAgain;
    /// Chromium asked to close the page (DoClose): it finishes closing once the page's view leaves its parent.
    BOOL _closeStarted;
    BOOL _committed;
    double _zoomFactor;
    BOOL _audioMuted;
    /// The page's realtime audio contexts that run now, by DevTools' identifier.
    NSMutableSet<NSString *> *_runningAudioContexts;
    BOOL _hidden;
    int _nextEvaluation;
    NSMutableDictionary<NSNumber *, void (^)(NSString *)> *_evaluations;
    /// Each gets the answer's JSON, or nil when the page went away, and whether Chromium reported success.
    NSMutableDictionary<NSNumber *, void (^)(NSData *, BOOL)> *_devToolsCalls;
    void (^_findCompletion)(int);
    /// A hidden page in a window of its own rather than in `parentView`.
    BOOL _ownsWindow;
}

- (instancetype)initWithParentView:(NSView *)parentView delegate:(id<LCBrowserDelegate>)delegate {
    if ((self = [super init])) {
        _parentView = parentView;
        _delegate = delegate;
        _client = new LoonClient(self);
        _title = @"";
        _zoomFactor = 1;
        _evaluations = [NSMutableDictionary dictionary];
        _devToolsCalls = [NSMutableDictionary dictionary];
        _runningAudioContexts = [NSMutableSet set];
        // Kept alive while Chromium owns the page, from now until it closes.
        [LiveBrowsers() addObject:self];
    }
    return self;
}

- (instancetype)initWithContext:(LCRequestContext *)context parentView:(NSView *)parentView url:(NSString *)url
                       delegate:(id<LCBrowserDelegate>)delegate {
    if (!LCEngine.isRunning || !context.cefContext) return nil;
    if ((self = [self initWithParentView:parentView delegate:delegate])) {
        _url = [url copy];
        CefWindowInfo windowInfo;
        windowInfo.SetAsChild((__bridge void *)parentView,
                              CefRect(0, 0, NSWidth(parentView.bounds), NSHeight(parentView.bounds)));
        windowInfo.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
        CefBrowserSettings settings;
        if (!CefBrowserHost::CreateBrowser(windowInfo, _client, ToCef(url), settings,
                                           nullptr, context.cefContext)) {
            [LiveBrowsers() removeObject:self];
            return nil;
        }
    }
    return self;
}

- (instancetype)initHiddenWithContext:(LCRequestContext *)context url:(NSString *)url
                             delegate:(id<LCBrowserDelegate>)delegate {
    if (!LCEngine.isRunning || !context.cefContext) return nil;
    if ((self = [self initWithParentView:[[NSView alloc] initWithFrame:NSZeroRect] delegate:delegate])) {
        _url = [url copy];
        _ownsWindow = YES;
        // Chrome style, the default for a page in a CEF window: chrome://extensions and its developerPrivate API
        // exist only there. CefBrowserHost::CreateBrowser cannot hide such a page: CEF 158 ignores the hidden and
        // bounds settings for it, shows its window in front of Loon and gives it the keyboard.
        // A context that shares the profile's storage tells its handler when that storage is ready.
        if (!CefRequestContext::CreateContext(context.cefContext, new HiddenPageOpener(_client, ToCef(url)))) {
            [LiveBrowsers() removeObject:self];
            return nil;
        }
    }
    return self;
}

- (instancetype)initPopupInParentView:(NSView *)parentView delegate:(id<LCBrowserDelegate>)delegate {
    return [self initWithParentView:parentView delegate:delegate];
}

- (CefRefPtr<CefClient>)cefClient {
    return _client.get();
}

- (BOOL)isLive {
    return _browser && !_closed;
}

- (NSString *)url {
    return _url;
}

- (NSString *)title {
    return _title;
}

- (BOOL)isLoading {
    return _isLoading;
}

// Read from the history itself: CefBrowser's CanGoBack and CanGoForward answer from a copy CEF refreshes only when a
// load starts or stops, so while a page loads, and for a moment after OnLoadEnd, they still speak of the page before.
- (BOOL)canGoBack {
    return self.backURL != nil;
}

- (BOOL)canGoForward {
    return self.forwardURL != nil;
}

- (BOOL)committedCurrentLoad {
    return _committed;
}

- (BOOL)closeRequestedByShell {
    return _closing;
}

- (NSView *)pageView {
    if (!self.isLive) return nil;
    return (__bridge NSView *)_browser->GetHost()->GetWindowHandle();
}

// MARK: History

- (CefRefPtr<EntryCollector>)entries {
    CefRefPtr<EntryCollector> collector = new EntryCollector();
    if (self.isLive) _browser->GetHost()->GetNavigationEntries(collector, false);
    return collector;
}

- (NSString *)entryAtOffset:(int)offset {
    CefRefPtr<EntryCollector> entries = [self entries];
    const int index = entries->currentIndex + offset;
    if (entries->currentIndex < 0 || index < 0 || index >= int(entries->urls.size())) return nil;
    return @(entries->urls[index].c_str());
}

- (NSArray<LCHistoryEntry *> *)historyEntries {
    CefRefPtr<EntryCollector> entries = [self entries];
    NSMutableArray<LCHistoryEntry *> *list = [NSMutableArray array];
    for (size_t index = 0; index < entries->urls.size(); index++) {
        LCHistoryEntry *entry = [[LCHistoryEntry alloc] init];
        entry.url = @(entries->urls[index].c_str());
        entry.title = @(entries->titles[index].c_str());
        [list addObject:entry];
    }
    return list;
}

- (NSString *)backURL {
    return [self entryAtOffset:-1];
}

- (NSString *)forwardURL {
    return [self entryAtOffset:1];
}

- (BOOL)historyHoldsUserInfo {
    CefRefPtr<EntryCollector> entries = [self entries];
    for (const auto &url : entries->urls) {
        NSURLComponents *components = [NSURLComponents componentsWithString:@(url.c_str())];
        if (components.user.length || components.password.length) return YES;
    }
    return NO;
}

- (BOOL)hasOnlySecureContent {
    if (!self.isLive) return NO;
    CefRefPtr<CefNavigationEntry> entry = _browser->GetHost()->GetVisibleNavigationEntry();
    if (!entry) return NO;
    CefRefPtr<CefSSLStatus> status = entry->GetSSLStatus();
    return status && status->IsSecureConnection() && status->GetContentStatus() == SSL_CONTENT_NORMAL_CONTENT;
}

// MARK: Zoom

- (double)zoomFactor {
    return _zoomFactor;
}

- (void)setZoomFactor:(double)zoomFactor {
    _zoomFactor = zoomFactor > 0 ? zoomFactor : 1;
    [LCBrowser settleZooms];
}

- (BOOL)isOnScreen {
    return self.isLive && !_ownsWindow && _parentView.window && !_parentView.isHiddenOrHasHiddenAncestor;
}

/// What Chromium keeps this page's zoom under: its host in its profile.
- (NSString *)zoomSite {
    NSString *url = @(_browser->GetMainFrame()->GetURL().ToString().c_str());
    return [NSURLComponents componentsWithString:url].host ?: url;
}

+ (void)settleZooms {
    NSArray<LCBrowser *> *browsers = LiveBrowsers().allObjects;
    for (LCBrowser *browser in browsers) {
        if (!browser.isOnScreen) continue;
        CefRefPtr<CefRequestContext> context = browser->_browser->GetHost()->GetRequestContext();
        NSString *site = browser.zoomSite;
        double factor = 1;
        for (LCBrowser *other in browsers) {
            if (!other.isOnScreen || ![other.zoomSite isEqualToString:site] ||
                !other->_browser->GetHost()->GetRequestContext()->IsSharingWith(context)) continue;
            if (other->_zoomFactor != 1) factor = factor == 1 ? other->_zoomFactor : MIN(factor, other->_zoomFactor);
        }
        // Chromium's zoom level is the power of 1.2 that gives the factor.
        const double level = std::log(factor) / std::log(1.2);
        CefRefPtr<CefBrowserHost> host = browser->_browser->GetHost();
        if (std::abs(host->GetZoomLevel() - level) > 1e-6) host->SetZoomLevel(level);
    }
}

// MARK: Sound

- (BOOL)audioMuted {
    return self.isLive ? _browser->GetHost()->IsAudioMuted() : _audioMuted;
}

- (void)setAudioMuted:(BOOL)audioMuted {
    _audioMuted = audioMuted;
    if (self.isLive && !_closesAfterDownloads) _browser->GetHost()->SetAudioMuted(audioMuted);
}

- (BOOL)webAudioRunning {
    return _runningAudioContexts.count > 0;
}

- (void)sendMediaCommand:(NSString *)command toFrame:(NSString *)identifier {
    if (!self.isLive) return;
    CefRefPtr<CefFrame> frame = _browser->GetFrameByIdentifier(ToCef(identifier));
    if (!frame || !frame->IsValid()) return;
    CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(LOON_IPC_MEDIA_COMMAND);
    message->GetArgumentList()->SetString(0, ToCef(command));
    frame->SendProcessMessage(PID_RENDERER, message);
}

- (void)answerPasskeyRequest:(int)identifier json:(NSString *)json {
    if (!self.isLive) return;
    CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(LOON_IPC_PASSKEY_ANSWER);
    message->GetArgumentList()->SetInt(0, identifier);
    message->GetArgumentList()->SetString(1, ToCef(json));
    _browser->GetMainFrame()->SendProcessMessage(PID_RENDERER, message);
}

- (void)fillPasswordInFrame:(NSString *)identifier json:(NSString *)json {
    if (!self.isLive) return;
    CefRefPtr<CefFrame> frame = _browser->GetFrameByIdentifier(ToCef(identifier));
    if (!frame || !frame->IsValid()) return;
    CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(LOON_IPC_PASSWORD_FILL);
    message->GetArgumentList()->SetString(0, ToCef(json));
    frame->SendProcessMessage(PID_RENDERER, message);
}

/// Follows DevTools' Web Audio events: a realtime context that runs makes the page's sound.
- (void)clientWebAudioEvent:(NSString *)method params:(NSData *)params {
    NSDictionary *body = [NSJSONSerialization JSONObjectWithData:params options:0 error:nil];
    if (![body isKindOfClass:NSDictionary.class]) return;
    const BOOL wasRunning = self.webAudioRunning;
    if ([method isEqualToString:@"WebAudio.contextWillBeDestroyed"]) {
        NSString *identifier = body[@"contextId"];
        if ([identifier isKindOfClass:NSString.class]) [_runningAudioContexts removeObject:identifier];
    } else if ([method isEqualToString:@"WebAudio.contextCreated"] || [method isEqualToString:@"WebAudio.contextChanged"]) {
        NSDictionary *context = body[@"context"];
        if (![context isKindOfClass:NSDictionary.class]) return;
        NSString *identifier = context[@"contextId"];
        if (![identifier isKindOfClass:NSString.class]) return;
        if ([context[@"contextType"] isEqual:@"realtime"] && [context[@"contextState"] isEqual:@"running"]) {
            [_runningAudioContexts addObject:identifier];
        } else {
            [_runningAudioContexts removeObject:identifier];
        }
    }
    [self webAudioChangedFrom:wasRunning];
}

- (void)webAudioChangedFrom:(BOOL)wasRunning {
    if (self.webAudioRunning != wasRunning) [_delegate browser:self webAudioRunningChanged:self.webAudioRunning];
}

/// Forgets the audio contexts of documents that are gone: DevTools may not report their end when they ended with
/// their renderer.
- (void)forgetAudioContexts {
    const BOOL wasRunning = self.webAudioRunning;
    [_runningAudioContexts removeAllObjects];
    [self webAudioChangedFrom:wasRunning];
}

- (void)clientRenderProcessEnded {
    [self forgetAudioContexts];
}

// MARK: Navigation

- (void)loadURL:(NSString *)url {
    _url = [url copy];
    if (self.isLive) {
        _browser->GetMainFrame()->LoadURL(ToCef(url));
    } else {
        // Chromium creates the page on a later turn; the load starts then.
        _pendingLoad = [url copy];
    }
}

- (void)reload {
    if (self.isLive) _browser->Reload();
}

- (void)goBack {
    if (self.isLive) _browser->GoBack();
}

- (void)goForward {
    if (self.isLive) _browser->GoForward();
}

- (void)stopLoading {
    if (self.isLive) _browser->StopLoad();
}

// MARK: Find

- (void)find:(NSString *)text forward:(BOOL)forward findNext:(BOOL)findNext completion:(void (^)(int))completion {
    if (!self.isLive || text.length == 0) {
        completion(0);
        return;
    }
    if (_findCompletion) _findCompletion(-1);
    _findCompletion = [completion copy];
    _browser->GetHost()->Find(ToCef(text), forward, false, findNext);
}

- (void)stopFinding {
    if (_findCompletion) {
        _findCompletion(-1);
        _findCompletion = nil;
    }
    // The current match stays selected, as WebKit leaves it; only the highlights of every match go.
    if (self.isLive) _browser->GetHost()->StopFinding(false);
}

- (void)clientFindResult:(int)count {
    void (^completion)(int) = _findCompletion;
    _findCompletion = nil;
    if (completion) completion(count);
}

// MARK: Snapshot

- (void)exitFullscreen {
    if (!self.isLive || !_browser->GetHost()->IsFullscreen()) return;
    // NO: with YES the page waits for a resize to learn of the end, and Loon may already have resized it.
    _browser->GetHost()->ExitFullscreen(false);
}

- (void)print {
    if (self.isLive) _browser->GetHost()->Print();
}

- (void)clickAtPoint:(CGPoint)point {
    [self clickAtPoint:point modifiers:0];
}

- (void)clickAtPoint:(CGPoint)point modifiers:(NSEventModifierFlags)modifiers {
    if (!self.isLive) return;
    CefMouseEvent event;
    event.x = static_cast<int>(point.x);
    event.y = static_cast<int>(point.y);
    event.modifiers = ToEventFlags(modifiers);
    CefRefPtr<CefBrowserHost> host = _browser->GetHost();
    host->SendMouseMoveEvent(event, false);
    host->SendMouseClickEvent(event, MBT_LEFT, false, 1);
    host->SendMouseClickEvent(event, MBT_LEFT, true, 1);
}

- (void)captureSnapshotWithCompletion:(void (^)(NSData *))completion {
    if (!self.isLive) {
        completion(nil);
        return;
    }
    CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
    params->SetString("format", "png");
    // Drawn by the page rather than copied from what the window last showed, so a page in a window that is not
    // on screen, which shows nothing, is still pictured.
    params->SetBool("fromSurface", false);
    const int identifier = _browser->GetHost()->ExecuteDevToolsMethod(0, "Page.captureScreenshot", params);
    if (identifier == 0) {
        completion(nil);
        return;
    }
    _devToolsCalls[@(identifier)] = [^(NSData *json, BOOL succeeded) {
        if (!json || !succeeded) {
            completion(nil);
            return;
        }
        NSDictionary *result = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
        NSString *data = [result isKindOfClass:NSDictionary.class] ? result[@"data"] : nil;
        completion([data isKindOfClass:NSString.class] ? [[NSData alloc] initWithBase64EncodedString:data options:0]
                                                       : nil);
    } copy];
}

- (void)executeDevToolsMethod:(NSString *)method paramsJSON:(NSString *)paramsJSON
                   completion:(void (^)(NSString *resultJSON, BOOL succeeded))completion {
    CefRefPtr<CefValue> value = CefParseJSON(ToCef(paramsJSON), JSON_PARSER_RFC);
    if (!self.isLive || !value || value->GetType() != VTYPE_DICTIONARY) {
        completion(nil, NO);
        return;
    }
    // Chromium may answer before ExecuteDevToolsMethod returns, so the completion waits under an identifier
    // chosen here rather than the one Chromium would pick.
    static int nextIdentifier = 1 << 24;
    const int identifier = ++nextIdentifier;
    __block BOOL answered = NO;
    _devToolsCalls[@(identifier)] = [^(NSData *json, BOOL succeeded) {
        answered = YES;
        completion(json ? [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] : nil, succeeded);
    } copy];
    if (_browser->GetHost()->ExecuteDevToolsMethod(identifier, ToCef(method), value->GetDictionary()) == 0 && !answered) {
        [_devToolsCalls removeObjectForKey:@(identifier)];
        completion(nil, NO);
    }
}

- (void)clientDevToolsResult:(int)identifier success:(BOOL)success json:(NSData *)json {
    void (^completion)(NSData *, BOOL) = _devToolsCalls[@(identifier)];
    if (!completion) return;
    [_devToolsCalls removeObjectForKey:@(identifier)];
    completion(json, success);
}

// MARK: Scripts

- (void)evaluateFunctionBody:(NSString *)functionBody argumentsJSON:(NSString *)argumentsJSON
                  completion:(void (^)(NSString *))completion {
    if (!self.isLive) {
        completion(nil);
        return;
    }
    const int identifier = ++_nextEvaluation;
    _evaluations[@(identifier)] = [completion copy];
    CefRefPtr<CefProcessMessage> message = CefProcessMessage::Create(LOON_IPC_EVALUATE);
    CefRefPtr<CefListValue> args = message->GetArgumentList();
    args->SetInt(0, identifier);
    args->SetString(1, ToCef(functionBody));
    args->SetString(2, ToCef(argumentsJSON.length ? argumentsJSON : @"{}"));
    _browser->GetMainFrame()->SendProcessMessage(PID_RENDERER, message);
}

- (void)clientEvaluateResult:(int)identifier ok:(BOOL)ok json:(NSString *)json {
    void (^completion)(NSString *) = _evaluations[@(identifier)];
    if (!completion) return;
    [_evaluations removeObjectForKey:@(identifier)];
    completion(ok ? json : nil);
}

- (void)failPendingCalls {
    NSArray *evaluations = _evaluations.allValues;
    NSArray *devTools = _devToolsCalls.allValues;
    [_evaluations removeAllObjects];
    [_devToolsCalls removeAllObjects];
    for (void (^completion)(NSString *) in evaluations) completion(nil);
    for (void (^completion)(NSData *, BOOL) in devTools) completion(nil, NO);
    [self clientFindResult:-1];
}

// MARK: Visibility and focus

- (void)setHidden:(BOOL)hidden {
    _hidden = hidden;
    if (_ownsWindow) return;
    // A windowed page counts as hidden to Chromium when its view is hidden or out of a window.
    self.pageView.hidden = hidden;
}

- (void)setFocused:(BOOL)focused {
    if (!self.isLive) return;
    NSView *view = self.pageView;
    if (focused && view.window) [view.window makeFirstResponder:view];
    _browser->GetHost()->SetFocus(focused);
}

// MARK: Closing

- (void)close {
    if (_closed || _closing) return;
    _closing = YES;
    if ([self holdsForDownloads]) {
        // Closes once they end.
    } else if (_browser) {
        _browser->GetHost()->CloseBrowser(true);
    } else {
        // Not created yet: it is closed as soon as Chromium hands it over.
    }
}

/// Keeps a closing page open while its downloads run, out of sight and showing a blank page, so only the
/// downloads go on; NO when it has none.
- (BOOL)holdsForDownloads {
    if (!_browser || (!_downloads.count && !_requestedDownloads.count)) return NO;
    _closesAfterDownloads = YES;
    if (_requestedDownloads.count) {
        // A request Chromium refuses after allowing it never becomes a download, so it is not waited for forever.
        __weak LCBrowser *weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(LCDownloadRequestWait * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [weakSelf stopWaitingForDownloadRequests]; });
    }
    // Hidden, not taken out of its parent: Chromium cancels a popup's download when its view leaves.
    self.pageView.hidden = YES;
    _browser->GetHost()->SetAudioMuted(true);
    [self blankHeldPage];
    return YES;
}

/// Downloads outlive the navigation; the page's scripts, camera and microphone do not. A download Chromium has not
/// reported yet still belongs to the page's document, which the navigation would cancel, so it waits for them, unless
/// the page uses the camera or microphone: those end now, and the blank page asks for the downloads again.
- (void)blankHeldPage {
    if (!_closesAfterDownloads || _asksForDownloadsAgain) return;
    if (_requestedDownloads.count) {
        if (!_capturesMedia) return;
        _asksForDownloadsAgain = YES;
    }
    _browser->GetMainFrame()->LoadURL(ToCef(@"about:blank"));
    [self failPendingCalls];
}

- (void)askForDownloadsAgain {
    for (NSString *url in _requestedDownloads.allObjects) {
        for (NSUInteger left = [_requestedDownloads countForObject:url]; left > 0; left--) {
            _browser->GetHost()->StartDownload(ToCef(url));
        }
    }
}

- (void)stopWaitingForDownloadRequests {
    [self forgetDownloadRequests];
    [self finishClosingIfDownloadsEnded];
    [self blankHeldPage];
}

- (void)finishClosingIfDownloadsEnded {
    if (_closesAfterDownloads && !_downloads.count && !_requestedDownloads.count) [self finishClosing];
}

/// Finishes closing a page: through Chromium, or by letting its view go once Chromium already asked.
- (void)finishClosing {
    _closesAfterDownloads = NO;
    if (_closeStarted) {
        [self.pageView removeFromSuperview];
    } else if (_browser) {
        _browser->GetHost()->CloseBrowser(true);
    }
}

/// Closes the page even while its downloads run, which then stop: when the engine shuts down.
- (void)closeNow {
    if (_closed) return;
    [_downloads removeAllObjects];
    [self forgetDownloadRequests];
    if (_closing && _browser) {
        [self finishClosing];
        return;
    }
    [self close];
}

// MARK: Client callbacks

- (void)clientDidCreate:(CefRefPtr<CefBrowser>)browser {
    _browser = browser;
    if (_ownsWindow) {
        if (_closing) {
            _browser->GetHost()->CloseBrowser(true);
            return;
        }
        [_delegate browserDidCreate:self];
        return;
    }
    NSView *view = self.pageView;
    view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    view.frame = _parentView.bounds;
    view.hidden = _hidden;
    if (_zoomFactor != 1) self.zoomFactor = _zoomFactor;
    if (_audioMuted) self.audioMuted = YES;
    if (_closing) {
        _browser->GetHost()->CloseBrowser(true);
        return;
    }
    if (!view.window) [self startOutOfView:view];
    [_delegate browserDidCreate:self];
    if (_pendingLoad) {
        NSString *url = _pendingLoad;
        _pendingLoad = nil;
        _browser->GetMainFrame()->LoadURL(ToCef(url));
    }
}

/// Chromium counts a new page as visible, and ignores being told otherwise, until its view has been in a window once. So
/// a page opened behind another would play its video, aloud on a site Chromium lets autoplay, before anyone picked it.
/// A moment in a window that never opens settles that: Chromium then counts the page as hidden, and holds its media
/// back, until a window shows it.
- (void)startOutOfView:(NSView *)view {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:view.frame styleMask:NSWindowStyleMaskBorderless
                                                     backing:NSBackingStoreBuffered defer:YES];
    window.releasedWhenClosed = NO;
    [window.contentView addSubview:view];
    [_parentView addSubview:view];
}

- (BOOL)clientWillClose {
    if (!_closing) {
        // The page closed itself.
        _closing = YES;
        [_delegate browserPageRequestsClose:self];
    }
    _closeStarted = YES;
    if (_ownsWindow) return NO;
    if (_closesAfterDownloads || [self holdsForDownloads]) return YES;
    [self.pageView removeFromSuperview];
    return YES;
}

- (void)clientDidClose {
    _closed = YES;
    [self forgetDownloadRequests];
    [self failPendingCalls];
    _browser = nullptr;
    id<LCBrowserDelegate> delegate = _delegate;
    [delegate browserDidClose:self];
    [LiveBrowsers() removeObject:self];
    [LCBrowser settleZooms];
}

- (void)clientDownload:(uint32_t)identifier inProgress:(BOOL)inProgress {
    if (!_downloads) _downloads = [NSMutableSet set];
    if (inProgress) {
        [_downloads addObject:@(identifier)];
    } else {
        [_downloads removeObject:@(identifier)];
    }
    [self finishClosingIfDownloadsEnded];
}

- (void)clientCapturesMedia:(BOOL)captures {
    _capturesMedia = captures;
    // Chromium can start the devices after the page closed, when the person allowed them just before.
    if (captures) [self blankHeldPage];
}

- (void)clientDownloadRequested:(NSString *)url {
    // Already counted when the page first asked.
    if (_asksForDownloadsAgain) return;
    if (!_requestedDownloads) _requestedDownloads = [NSCountedSet set];
    BOOL first = _requestedDownloads.count == 0;
    [_requestedDownloads addObject:url];
    if (first) [_delegate browser:self awaitsDownloads:YES];
}

- (void)forgetDownloadRequests {
    if (!_requestedDownloads.count) return;
    [_requestedDownloads removeAllObjects];
    [_delegate browser:self awaitsDownloads:NO];
}

/// The request's address before and after redirects: Chromium asks with the first for a link's download, and with the
/// last for a page that turned out to be one.
- (void)clientDownloadRequestEnded:(NSArray<NSString *> *)urls {
    for (NSString *url in urls) {
        if (![_requestedDownloads containsObject:url]) continue;
        [_requestedDownloads removeObject:url];
        if (!_requestedDownloads.count) [_delegate browser:self awaitsDownloads:NO];
        [self finishClosingIfDownloadsEnded];
        [self blankHeldPage];
        return;
    }
}

- (void)clientLoadStarted {
    _committed = NO;
}

- (void)clientCommitted:(NSString *)url {
    _committed = YES;
    _url = [url copy];
    [self forgetAudioContexts];
    // Every script sent so far went to the document this commit replaced, which will never answer.
    NSArray *evaluations = _evaluations.allValues;
    [_evaluations removeAllObjects];
    for (void (^completion)(NSString *) in evaluations) completion(nil);
    [_delegate browser:self didCommitMainFrameURL:url];
    if (_asksForDownloadsAgain && _closesAfterDownloads && [url isEqualToString:@"about:blank"]) [self askForDownloadsAgain];
    [LCBrowser settleZooms];
}

- (void)clientLoadingChanged:(BOOL)loading back:(BOOL)back forward:(BOOL)forward {
    _isLoading = loading;
    [_delegate browser:self loadingChanged:loading canGoBack:back canGoForward:forward];
}

- (void)clientAddress:(NSString *)url {
    _url = [url copy];
    [_delegate browser:self addressChanged:url];
}

- (void)clientTitle:(NSString *)title {
    _title = [title copy];
    [_delegate browser:self titleChanged:title];
}

- (void)clientFailed:(NSString *)url code:(int)code text:(NSString *)text {
    [_delegate browser:self didFailMainFrameURL:url code:code text:text committed:_committed];
}

@end

void LCCloseAllBrowsers() {
    for (LCBrowser *browser in LiveBrowsers().allObjects) [browser closeNow];
}

NSUInteger LCLiveBrowserCount() {
    return LiveBrowsers().count;
}

// MARK: - Downloads

@implementation LCDownloadUpdate

- (instancetype)initWithItem:(CefRefPtr<CefDownloadItem>)item {
    if ((self = [super init])) {
        _identifier = item->GetId();
        _receivedBytes = item->GetReceivedBytes();
        _totalBytes = item->GetTotalBytes();
        _isComplete = item->IsComplete();
        _isCanceled = item->IsCanceled();
        _isInterrupted = item->IsInterrupted();
        _fullPath = ToNS(item->GetFullPath());
        _url = ToNS(item->GetURL());
    }
    return self;
}

@end

@implementation LCDownloads

static NSMutableDictionary<NSNumber *, void (^)(LCDownloadUpdate *)> *DownloadHandlers() {
    static NSMutableDictionary *handlers = [NSMutableDictionary dictionary];
    return handlers;
}

static std::map<uint32_t, CefRefPtr<CefDownloadItemCallback>> &DownloadCallbacks() {
    static std::map<uint32_t, CefRefPtr<CefDownloadItemCallback>> callbacks;
    return callbacks;
}

+ (void)observe:(uint32_t)identifier handler:(void (^)(LCDownloadUpdate *))handler {
    DownloadHandlers()[@(identifier)] = [handler copy];
}

+ (void)cancel:(uint32_t)identifier {
    auto found = DownloadCallbacks().find(identifier);
    if (found != DownloadCallbacks().end()) found->second->Cancel();
}

+ (void)deliver:(CefRefPtr<CefDownloadItem>)item callback:(CefRefPtr<CefDownloadItemCallback>)callback {
    if (!item->IsValid()) return;
    LCDownloadUpdate *update = [[LCDownloadUpdate alloc] initWithItem:item];
    const BOOL finished = update.isComplete || update.isCanceled || update.isInterrupted;
    if (finished) {
        DownloadCallbacks().erase(update.identifier);
    } else {
        DownloadCallbacks()[update.identifier] = callback;
    }
    void (^handler)(LCDownloadUpdate *) = DownloadHandlers()[@(update.identifier)];
    if (finished) [DownloadHandlers() removeObjectForKey:@(update.identifier)];
    if (handler) handler(update);
}

@end
