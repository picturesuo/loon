// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Records which extension instances injected into this page, keyed by runtime id.
document.documentElement.dataset["marker_" + chrome.runtime.id.replace(/[^a-z0-9]/gi, "")] = "1";
