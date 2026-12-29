-- SPDX-License-Identifier: MPL-2.0
-- This Source Code Form is subject to the terms of the Mozilla Public
-- License, v. 2.0. If a copy of the MPL was not distributed with this
-- file, You can obtain one at https://mozilla.org/MPL/2.0/.

-- What the AI made of an email, never the email. held: waits for the owner's answer, and has no words when the checks
-- threw them away. passed: joins the board at the next daily step. public: on the board. The ids are random and there
-- are no row numbers, so neither tells the order emails came in.
CREATE TABLE items (
  id TEXT PRIMARY KEY,
  state TEXT NOT NULL CHECK (state IN ('held', 'passed', 'public')),
  day TEXT NOT NULL,
  kind TEXT CHECK (kind IN ('bug', 'feature')),
  title TEXT,
  line TEXT,
  why TEXT,          -- why it is held, for the owner's email
  token TEXT UNIQUE, -- opens the owner's Show and Leave out pages
  told INTEGER NOT NULL DEFAULT 0,
  CHECK (state = 'held' OR (kind IS NOT NULL AND title IS NOT NULL AND line IS NOT NULL AND token IS NULL))
) WITHOUT ROWID;

-- One row for each item and browser. voter is a one-way code of the browser's random number and the item.
CREATE TABLE votes (
  item TEXT NOT NULL,
  voter TEXT NOT NULL,
  vote INTEGER NOT NULL CHECK (vote IN (1, -1)),
  PRIMARY KEY (item, voter)
) WITHOUT ROWID;

-- The day's votes from each network, which the daily limits count. net is a code of the network address.
CREATE TABLE limits (
  net TEXT NOT NULL,
  item TEXT NOT NULL,
  voter TEXT NOT NULL,
  PRIMARY KEY (net, item, voter)
) WITHOUT ROWID;

-- One row: the day the limits are for, and that day's key for the network codes.
CREATE TABLE today (day TEXT NOT NULL, key TEXT NOT NULL);
INSERT INTO today VALUES ('', '');
