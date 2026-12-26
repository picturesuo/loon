// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Adds one item for links and one for tabs each time the worker starts, then says so in storage.local; every click
// is recorded there as `clicked`.
chrome.contextMenus.removeAll(() => {
  chrome.contextMenus.create({ id: "fixture-link", title: "Save Link with Fixture", contexts: ["link"] });
  chrome.contextMenus.create({ id: "fixture-tab", title: "Note Tab with Fixture", contexts: ["tab"] }, () => {
    chrome.storage.local.set({ ready: true });
  });
});

chrome.contextMenus.onClicked.addListener((info, tab) => {
  chrome.storage.local.set({
    clicked: {
      menuItemId: info.menuItemId,
      linkUrl: info.linkUrl || null,
      tabUrl: tab ? tab.url || null : null,
    },
  });
});
