// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Marks the page so the host test can observe injection and the service-worker reply.
(() => {
  const root = document.documentElement;
  root.dataset.loonMessengerInjected = "yes";
  const nonce = `n-${Math.random().toString(36).slice(2)}`;
  chrome.runtime.sendMessage({ type: "ping", nonce }).then(
    (reply) => { root.dataset.loonMessenger = JSON.stringify({ nonce, reply }); },
    (error) => { root.dataset.loonMessenger = JSON.stringify({ nonce, error: String(error) }); },
  );
})();
