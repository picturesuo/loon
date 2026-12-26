// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The title proves the page runs as the extension's own page, with its runtime.
document.title = "Options of " + chrome.runtime.getManifest().name;
