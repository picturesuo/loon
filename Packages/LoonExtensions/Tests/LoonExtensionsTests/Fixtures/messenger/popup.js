// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

chrome.storage.local.get(["lastNonce", "visits"]).then((values) => {
  document.getElementById("state").textContent = JSON.stringify({ popup: true, extensionId: chrome.runtime.id, ...values });
  document.title = "ready";
});
