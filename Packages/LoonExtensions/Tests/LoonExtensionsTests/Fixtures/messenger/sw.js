// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Replies to content-script pings after a storage.local write/read round trip.
chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (message && message.type === "agent") {
    sendResponse(navigator.userAgent);
    return false;
  }
  if (!message || message.type !== "ping") return false;
  (async () => {
    const stamp = `${message.nonce}`;
    await chrome.storage.local.set({ lastNonce: stamp });
    const stored = await chrome.storage.local.get("lastNonce");
    const { visits = 0 } = await chrome.storage.local.get("visits");
    await chrome.storage.local.set({ visits: visits + 1 });
    if (sender.tab) await chrome.action.setBadgeText({ text: String(visits + 1), tabId: sender.tab.id });
    return {
      from: "service-worker",
      extensionId: chrome.runtime.id,
      storedNonce: stored.lastNonce,
      visits: visits + 1,
      senderTabId: sender.tab ? sender.tab.id : null,
      senderUrl: sender.url || null,
    };
  })().then(sendResponse, (error) => sendResponse({ from: "service-worker", error: String(error) }));
  return true;
});
