// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#import "LoonChromium.h"
#import "LCPrivate.h"

#import <objc/runtime.h>

#include <algorithm>
#include <climits>

#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_request_context.h"
#include "include/wrapper/cef_library_loader.h"

// MARK: - The application object

@interface LoonApplication () <CefAppProtocol>
@end

// One application per process, so its flag is a global: the class adds no storage of its own, which lets
// `adoptSharedApplication` turn an existing plain NSApplication into one.
static BOOL gHandlingSendEvent = NO;

@implementation LoonApplication

+ (BOOL)adoptSharedApplication {
    NSApplication *app = NSApplication.sharedApplication;
    if ([app isKindOfClass:LoonApplication.class]) return YES;
    if (app.class != NSApplication.class) return NO;
    object_setClass(app, LoonApplication.class);
    return YES;
}

- (BOOL)isHandlingSendEvent {
    return gHandlingSendEvent;
}

- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
    gHandlingSendEvent = handlingSendEvent;
}

- (void)sendEvent:(NSEvent *)event {
    CefScopedSendingEvent sendingEventScoper;
    [super sendEvent:event];
}

@end

@implementation LCEngineConfiguration
@end

// MARK: - The message pump

// CEF's work runs on the main run loop, in every mode, so menus, drags and modal panels do not stall pages. CEF
// asks for work through `OnScheduleMessagePumpWork` from any thread; the pump also runs at least 30 times a
// second while the engine is up, as CEF's own external pump does, because some work is never announced. The
// shape follows CEF's sample `MainMessageLoopExternalPump`.
namespace {

constexpr int64_t kTimerDelayPlaceholder = INT_MAX;
constexpr int64_t kMaxTimerDelay = 1000 / 30;

CFRunLoopTimerRef gTimer = nullptr;
bool gActive = false;
bool gReentrancyDetected = false;
bool gRunning = false;
bool gShutDown = false;

void ScheduleWork(int64_t delayMs);

void KillTimer() {
    if (!gTimer) return;
    CFRunLoopTimerInvalidate(gTimer);
    CFRelease(gTimer);
    gTimer = nullptr;
}

/// Returns whether CEF asked for more work while it was working.
bool PerformWork() {
    if (gActive) {
        // A callback inside CefDoMessageLoopWork asked again; that request is repeated once this one ends.
        gReentrancyDetected = true;
        return false;
    }
    gReentrancyDetected = false;
    gActive = true;
    CefDoMessageLoopWork();
    gActive = false;
    return gReentrancyDetected;
}

void DoWork() {
    if (!gRunning) return;
    const bool reentrant = PerformWork();
    if (reentrant) {
        ScheduleWork(0);
    } else if (!gTimer) {
        ScheduleWork(kTimerDelayPlaceholder);
    }
}

void SetTimer(int64_t delayMs) {
    CFAbsoluteTime fire = CFAbsoluteTimeGetCurrent() + double(delayMs) / 1000.0;
    gTimer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, fire, 0, 0, 0, ^(CFRunLoopTimerRef) {
        KillTimer();
        DoWork();
    });
    CFRunLoopAddTimer(CFRunLoopGetMain(), gTimer, kCFRunLoopCommonModes);
}

/// On the main thread.
void ScheduleWork(int64_t delayMs) {
    if (!gRunning) return;
    if (delayMs == kTimerDelayPlaceholder && gTimer) return;
    KillTimer();
    if (delayMs <= 0) {
        DoWork();
    } else {
        SetTimer(std::min(delayMs, kMaxTimerDelay));
    }
}

class LoonBrowserApp : public CefApp, public CefBrowserProcessHandler {
   public:
    explicit LoonBrowserApp(bool fakeMediaDevices) : fakeMediaDevices_(fakeMediaDevices) {}

    CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }

    void OnBeforeCommandLineProcessing(const CefString &processType, CefRefPtr<CefCommandLine> commandLine) override {
        if (!processType.empty()) return;
        // Chromium would otherwise keep its cookie encryption key in the login keychain and ask for access to it;
        // WebKit keeps its cookies in the profile's folder without one, and so does this.
        commandLine->AppendSwitch("use-mock-keychain");
        // The media router looks for cast devices on the local network, which makes macOS ask for local network
        // access the moment a page loads.
        commandLine->AppendSwitchWithValue("disable-features", "MediaRouter,DialMediaRouteProvider");
        // Only the camera and microphone: pages still ask, and the person still answers.
        if (fakeMediaDevices_) commandLine->AppendSwitch("use-fake-device-for-media-stream");
    }

    void OnScheduleMessagePumpWork(int64_t delayMs) override {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
            ScheduleWork(delayMs);
        });
        CFRunLoopWakeUp(CFRunLoopGetMain());
    }

   private:
    bool fakeMediaDevices_;
    IMPLEMENT_REFCOUNTING(LoonBrowserApp);
};

NSError *EngineError(NSString *description) {
    return [NSError errorWithDomain:@"LoonChromium" code:1 userInfo:@{NSLocalizedDescriptionKey: description}];
}

}  // namespace

// MARK: - The engine

@implementation LCEngine

+ (BOOL)isRunning {
    return gRunning;
}

+ (BOOL)startWithConfiguration:(LCEngineConfiguration *)configuration error:(NSError **)error {
    if (gRunning) return YES;
    if (gShutDown) {
        if (error) *error = EngineError(@"Chromium already shut down in this process.");
        return NO;
    }
    if (![LoonApplication adoptSharedApplication]) {
        if (error) *error = EngineError(@"The application object is not a LoonApplication.");
        return NO;
    }
    NSFileManager *files = NSFileManager.defaultManager;
    NSString *library = [configuration.frameworkPath stringByAppendingPathComponent:@"Chromium Embedded Framework"];
    if (![files fileExistsAtPath:library]) {
        if (error) *error = EngineError(@"Chromium is not part of this copy of Loon.");
        return NO;
    }
    if (![files isExecutableFileAtPath:configuration.helperPath]) {
        if (error) *error = EngineError(@"Loon's Chromium helper is missing.");
        return NO;
    }
    static BOOL loaded = NO;
    if (!loaded) {
        if (!cef_load_library(library.fileSystemRepresentation)) {
            if (error) *error = EngineError(@"Chromium's framework could not be loaded.");
            return NO;
        }
        loaded = YES;
    }

    NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
    const char *program = arguments.firstObject.fileSystemRepresentation ?: "Loon";
    char *argv[] = {const_cast<char *>(program), nullptr};
    CefMainArgs mainArgs(1, argv);

    CefSettings settings;
    settings.external_message_pump = true;
    settings.no_sandbox = !configuration.sandboxed;
    settings.persist_session_cookies = false;
    CefString(&settings.browser_subprocess_path) = configuration.helperPath.UTF8String;
    CefString(&settings.framework_dir_path) = configuration.frameworkPath.UTF8String;
    if (configuration.mainBundlePath) CefString(&settings.main_bundle_path) = configuration.mainBundlePath.UTF8String;
    CefString(&settings.root_cache_path) = configuration.rootCachePath.UTF8String;
    if (configuration.logPath) {
        CefString(&settings.log_file) = configuration.logPath.UTF8String;
        settings.log_severity = LOGSEVERITY_WARNING;
    } else {
        settings.log_severity = LOGSEVERITY_DISABLE;
    }
    [files createDirectoryAtPath:configuration.rootCachePath withIntermediateDirectories:YES attributes:nil error:nil];

    // Work CEF schedules while it initializes is run once the engine counts as running.
    gRunning = true;
    if (!CefInitialize(mainArgs, settings, new LoonBrowserApp(configuration.usesFakeMediaDevices), nullptr)) {
        gRunning = false;
        gShutDown = true;
        if (error) *error = EngineError([NSString stringWithFormat:@"Chromium did not start (code %d).", CefGetExitCode()]);
        return NO;
    }
    ScheduleWork(0);
    return YES;
}

+ (void)pumpOnce {
    if (gRunning && !gActive) DoWork();
}

+ (void)shutdown {
    if (!gRunning) return;
    LCCloseAllBrowsers();
    // Chromium finishes closing pages only while its work runs; it may not shut down with one still open.
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:3];
    while (LCLiveBrowserCount() > 0 && limit.timeIntervalSinceNow > 0) {
        PerformWork();
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    KillTimer();
    gRunning = false;
    gShutDown = true;
    LCReleaseRequestContexts();
    CefShutdown();
}

@end

// MARK: - Request contexts

@implementation LCRequestContext {
    CefRefPtr<CefRequestContext> _context;
}

static NSHashTable<LCRequestContext *> *LiveContexts() {
    static NSHashTable *table = [NSHashTable weakObjectsHashTable];
    return table;
}

- (instancetype)initWithCachePath:(NSString *)cachePath {
    if (!gRunning) return nil;
    if ((self = [super init])) {
        _cachePath = [cachePath copy];
        [NSFileManager.defaultManager createDirectoryAtPath:cachePath withIntermediateDirectories:YES attributes:nil error:nil];
        CefRequestContextSettings settings;
        CefString(&settings.cache_path) = cachePath.UTF8String;
        settings.persist_session_cookies = false;
        _context = CefRequestContext::CreateContext(settings, nullptr);
        if (!_context) return nil;
        [LiveContexts() addObject:self];
    }
    return self;
}

- (CefRefPtr<CefRequestContext>)cefContext {
    return _context;
}

- (void)releaseContext {
    _context = nullptr;
}

@end

void LCReleaseRequestContexts() {
    for (LCRequestContext *context in LiveContexts().allObjects) [context releaseContext];
}
