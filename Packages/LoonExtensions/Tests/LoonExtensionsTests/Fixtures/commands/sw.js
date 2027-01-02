// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Keeps each command run, with the tab it ran for, where the host test reads it. One write at a time, in the order
// the commands came, so a second command does not overwrite the first.
let writing = Promise.resolve();
chrome.commands.onCommand.addListener((name, tab) => {
  writing = writing.then(async () => {
    const { commands = [] } = await chrome.storage.local.get("commands");
    commands.push({ name, url: tab ? tab.url : null });
    await chrome.storage.local.set({ commands });
  });
});
