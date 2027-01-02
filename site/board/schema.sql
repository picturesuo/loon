-- SPDX-License-Identifier: MPL-2.0
-- This Source Code Form is subject to the terms of the Mozilla Public
-- License, v. 2.0. If a copy of the MPL was not distributed with this
-- file, You can obtain one at https://mozilla.org/MPL/2.0/.

-- What the AI made of an email, never the email. held: waits for the owner's answer, and has no words when the checks
-- threw them away. passed: joins the board at the next daily step. public: on the board. The ids are random and there
-- are no row numbers, so neither tells the order emails came in.
CREATE TABLE IF NOT EXISTS items (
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
CREATE TABLE IF NOT EXISTS votes (
  item TEXT NOT NULL,
  voter TEXT NOT NULL,
  vote INTEGER NOT NULL CHECK (vote IN (1, -1)),
  PRIMARY KEY (item, voter)
) WITHOUT ROWID;

-- The day's votes from each network, which the daily limits count. net is a code of the network address.
CREATE TABLE IF NOT EXISTS limits (
  net TEXT NOT NULL,
  item TEXT NOT NULL,
  voter TEXT NOT NULL,
  PRIMARY KEY (net, item, voter)
) WITHOUT ROWID;

-- One row: the day the limits are for, and that day's key for the network codes. Running this file again adds only
-- tables it does not have yet.
CREATE TABLE IF NOT EXISTS today (day TEXT NOT NULL, key TEXT NOT NULL);
INSERT INTO today SELECT '', '' WHERE NOT EXISTS (SELECT 1 FROM today);

-- Loon's feedback accounts: an address proven with an emailed code, and a one-way code of the random key the app keeps.
-- day is the day it was proven. Nothing of a report is kept.
CREATE TABLE IF NOT EXISTS accounts (
  email TEXT PRIMARY KEY,
  key_hash TEXT NOT NULL,
  day TEXT NOT NULL
) WITHOUT ROWID;

-- The one code waiting for each address, as a one-way code. expires is in milliseconds since 1970; tries counts every
-- try, the right one too. A row goes once its code is used, a new one is asked for, its tries are used up, it runs out
-- (within a minute, by the step that runs every minute) or its account is deleted.
CREATE TABLE IF NOT EXISTS codes (
  email TEXT PRIMARY KEY,
  code_hash TEXT NOT NULL,
  expires INTEGER NOT NULL,
  tries INTEGER NOT NULL DEFAULT 0
) WITHOUT ROWID;

-- The day's asks, which the daily limits count: kind 'code' with codes of the network and the address, or 'report' with
-- a code of the address. Both codes use the day's key in today, and newDay deletes them with the day's votes.
CREATE TABLE IF NOT EXISTS asks (
  kind TEXT NOT NULL CHECK (kind IN ('code', 'report')),
  net TEXT NOT NULL,
  who TEXT NOT NULL
);
