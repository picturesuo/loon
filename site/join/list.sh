#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Prints the sign-up list as a CSV file to import at Buttondown: a heading, then one email a line.
#   site/join/list.sh [wrangler d1 execute options, --remote by default]
# It needs `npx wrangler@4.177.0 login` first.
set -eu
cd "$(dirname "$0")"
[ $# -gt 0 ] || set -- --remote
# A variable, not a pipe, so a read that fails stops here instead of passing for an empty list.
people="$(npx --yes wrangler@4.177.0 d1 execute loon-join "$@" --json --command 'SELECT email FROM people ORDER BY email')"
printf '%s' "$people" | node -e '
  const emails = JSON.parse(require("fs").readFileSync(0, "utf8"))[0].results.map((row) => row.email);
  console.log(["email", ...emails].join("\n"));
  console.error(`${emails.length} on the list`);
'
