// SPDX-License-Identifier: MPL-2.0
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The names of the process messages Loon's browser process and its renderer helper exchange. Both sides compile
// against this one header.

#ifndef LOON_CHROMIUM_IPC_H
#define LOON_CHROMIUM_IPC_H

/// Browser to renderer: run a function body in the main frame. Arguments: id (int), body, arguments JSON.
#define LOON_IPC_EVALUATE "loon.evaluate"
/// Renderer to browser: its answer. Arguments: id (int), ok (bool), result JSON.
#define LOON_IPC_EVALUATE_RESULT "loon.evaluate.result"
/// Renderer to browser: a document of the page received text input for the first time.
#define LOON_IPC_TEXT_INPUT "loon.textInput"
/// Renderer to browser: the person clicked a link with ⌥ or ⌥⌘ held, which Loon opens itself (in a split or a little
/// window) instead of Chromium's download or background tab. Arguments: url, modifiers (int, cef_event_flags_t).
#define LOON_IPC_LINK_CLICK "loon.linkClick"
/// Renderer to browser: what a frame's audio and video elements do now. Arguments: audible, playing, resumable
/// (bools); or none when the frame's document went away.
#define LOON_IPC_MEDIA "loon.media"
/// Browser to renderer: "pause" pauses the frame's playing elements, "play" plays again the ones it paused.
/// Arguments: command.
#define LOON_IPC_MEDIA_COMMAND "loon.media.command"

#endif
