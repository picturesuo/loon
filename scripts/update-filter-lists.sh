#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Replaces the copies of EasyList and EasyPrivacy in macOS/App/FilterLists with the current ones, then
# converts them once to check they still fit in one WebKit content rule list. The next
# scripts/build-macos.sh builds them into the app; Loon itself never fetches a list.
#
#   scripts/update-filter-lists.sh
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
lists="$root/macOS/App/FilterLists"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

for name in easylist easyprivacy; do
  curl --fail --silent --show-error --location --proto '=https' -o "$work/$name.txt" "https://easylist.to/easylist/$name.txt"
  grep -q '^! Licence: https://easylist.to/pages/licence.html' "$work/$name.txt" \
    || { echo "update-filter-lists.sh: $name.txt no longer names the licence page; check its terms" >&2; exit 1; }
done
python3 -I "$root/scripts/filter-lists-to-content-rules.py" "$work/ContentRules.json" "$work/easylist.txt" "$work/easyprivacy.txt"
cp "$work/easylist.txt" "$work/easyprivacy.txt" "$lists/"
