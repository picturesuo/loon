#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Fails when any commit in BASE..HEAD, merge commits included, has no Signed-off-by trailer naming a
# person and an email address, as CONTRIBUTING.md asks. It lists each such commit.
#
#   scripts/check-signoff.sh BASE HEAD
#
# Only a trailer counts, the way `git commit -s` writes it in the message's last paragraph: a
# Signed-off-by line further up the message is text, not a sign-off.

set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: scripts/check-signoff.sh BASE HEAD" >&2
  exit 2
fi

base="$1"
head="$2"
missing=0
checked=0

for sha in $(git rev-list "$base..$head"); do
  checked=$((checked + 1))
  if ! git log -1 --format='%(trailers:key=Signed-off-by,valueonly,unfold)' "$sha" |
    grep -Eq '^[^<>]*[^<>[:space:]][^<>]* <[^<>[:space:]@]+@[^<>[:space:]]+>[[:space:]]*$'; then
    echo "not signed off: $(git log -1 --format='%h %s' "$sha")"
    missing=$((missing + 1))
  fi
done

if [[ $missing -gt 0 ]]; then
  echo "$missing of $checked commits lack a Signed-off-by line. Sign them off with: git rebase --signoff $base" >&2
  exit 1
fi
echo "all $checked commits are signed off"
