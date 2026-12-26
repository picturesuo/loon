// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Appends every tab and window event to storage.local.events, in arrival order.
let queue = Promise.resolve();
function record(type, detail) {
  queue = queue.then(async () => {
    const { events = [] } = await chrome.storage.local.get("events");
    events.push({ type, ...detail });
    await chrome.storage.local.set({ events });
  });
}
chrome.tabs.onCreated.addListener((tab) => record("created", { tabId: tab.id, windowId: tab.windowId, index: tab.index }));
chrome.tabs.onActivated.addListener((info) => record("activated", { tabId: info.tabId, windowId: info.windowId }));
chrome.tabs.onMoved.addListener((tabId, info) => record("moved", { tabId, windowId: info.windowId, fromIndex: info.fromIndex, toIndex: info.toIndex }));
chrome.tabs.onDetached.addListener((tabId, info) => record("detached", { tabId, windowId: info.oldWindowId, index: info.oldPosition }));
chrome.tabs.onAttached.addListener((tabId, info) => record("attached", { tabId, windowId: info.newWindowId, index: info.newPosition }));
chrome.tabs.onRemoved.addListener((tabId, info) => record("removed", { tabId, windowId: info.windowId, windowClosing: info.isWindowClosing }));
chrome.windows.onCreated.addListener((win) => record("windowCreated", { windowId: win.id }));
chrome.windows.onRemoved.addListener((windowId) => record("windowRemoved", { windowId }));
