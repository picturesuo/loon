-- SPDX-License-Identifier: MPL-2.0
-- This Source Code Form is subject to the terms of the Mozilla Public
-- License, v. 2.0. If a copy of the MPL was not distributed with this
-- file, You can obtain one at https://mozilla.org/MPL/2.0/.

-- Running this again adds only what is missing, so an account set up before a table existed gets it the same way.

-- WITHOUT ROWID, because row numbers would keep the order people joined in.
CREATE TABLE IF NOT EXISTS people (email TEXT PRIMARY KEY COLLATE NOCASE) WITHOUT ROWID;

-- One row for the daily cap: the last day anyone signed up, and how many sign-ups came that day.
CREATE TABLE IF NOT EXISTS today (day TEXT NOT NULL, joins INTEGER NOT NULL);
INSERT INTO today SELECT '', 0 WHERE NOT EXISTS (SELECT 1 FROM today);

-- Views of the site's pages: one count per UTC day, page and host of the site that linked there ('' for none).
CREATE TABLE IF NOT EXISTS visits (
  day TEXT NOT NULL, page TEXT NOT NULL, referrer TEXT NOT NULL, views INTEGER NOT NULL,
  PRIMARY KEY (day, page, referrer)
) WITHOUT ROWID;

-- One row for the caps on visits: the last day with a view, its views and how many counts it made.
CREATE TABLE IF NOT EXISTS tally (day TEXT NOT NULL, views INTEGER NOT NULL, counts INTEGER NOT NULL);
INSERT INTO tally SELECT '', 0, 0 WHERE NOT EXISTS (SELECT 1 FROM tally);

-- GitHub's running download total of each release's dmg, zip and appcast file, as read on each UTC day.
CREATE TABLE IF NOT EXISTS downloads (
  day TEXT NOT NULL, tag TEXT NOT NULL, file TEXT NOT NULL, count INTEGER NOT NULL,
  PRIMARY KEY (day, tag, file)
) WITHOUT ROWID;
