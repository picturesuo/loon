// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What the bridge's own files share. Objective-C++ only; never part of the public header.

#import "LoonChromium.h"

#include "include/cef_request_context.h"

@interface LCRequestContext ()
@property (nonatomic, readonly) CefRefPtr<CefRequestContext> cefContext;
- (void)releaseContext;
@end

/// Asks every open page to close now, skipping unload handlers.
void LCCloseAllBrowsers(void);
/// Pages created and not yet closed, popups being created included.
NSUInteger LCLiveBrowserCount(void);
/// Drops the engine's hold on every profile's storage, before CEF shuts down.
void LCReleaseRequestContexts(void);
/// Sends the loaded framework's own Spotlight call through `LCSpotlight.shared`. `framework` is the path it was
/// loaded from. NO when the framework no longer makes that call the way this knows how to redirect.
BOOL LCLimitChromiumSpotlightCalls(const char *framework);
