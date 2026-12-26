-- SPDX-License-Identifier: MPL-2.0
-- This Source Code Form is subject to the terms of the Mozilla Public
-- License, v. 2.0. If a copy of the MPL was not distributed with this
-- file, You can obtain one at https://mozilla.org/MPL/2.0/.

-- WITHOUT ROWID, because row numbers would keep the order people joined in.
CREATE TABLE people (email TEXT PRIMARY KEY COLLATE NOCASE) WITHOUT ROWID;

-- One row for the daily cap: the last day anyone signed up, and how many sign-ups came that day.
CREATE TABLE today (day TEXT NOT NULL, joins INTEGER NOT NULL);
INSERT INTO today VALUES ('', 0);
