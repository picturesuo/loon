#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Prints the sign-up list in groups to paste into Bcc, one line each.
#   site/join/list.sh [wrangler d1 execute options, --remote by default]
# Gmail sends to 500 people a day at most, so a group is a day's email. It needs `npx wrangler@4.177.0 login` first.
set -eu
cd "$(dirname "$0")"
[ $# -gt 0 ] || set -- --remote
# A variable, not a pipe, so a read that fails stops here instead of passing for an empty list.
people="$(npx --yes wrangler@4.177.0 d1 execute loon-join "$@" --json --command 'SELECT email FROM people ORDER BY email')"
printf '%s' "$people" | node -e '
  const emails = JSON.parse(require("fs").readFileSync(0, "utf8"))[0].results.map((row) => row.email);
  const groups = Math.ceil(emails.length / 500);
  console.log(`${emails.length} on the list`);
  for (let n = 0; n < groups; n++) {
    const group = emails.slice(n * 500, (n + 1) * 500);
    console.log(`\nGroup ${n + 1} of ${groups}: ${group.length}\n${group.join(", ")}`);
  }
'
