// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Busy for a second and a half while starting, like a heavy extension, then starts normally.
const until = Date.now() + 1500;
while (Date.now() < until) {}
