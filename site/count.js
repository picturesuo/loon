// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Every page of the site loads this once. It counts the view at join.loonbrowser.com: the page's path and the host of
// the site that linked here, and nothing else (docs/privacy.md). Only on loonbrowser.com itself, so local copies and
// tests count nothing.
(function () {
  if (location.hostname !== 'loonbrowser.com') return;
  var from = document.referrer ? new URL(document.referrer).hostname : '';
  fetch('https://join.loonbrowser.com/seen', {
    method: 'POST', body: new URLSearchParams({ page: location.pathname, from: from }), credentials: 'omit', keepalive: true
  }).catch(function () {});
})();
