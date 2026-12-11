#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Builds the launch site into OUT (default site/_site) from site/.
#   site/build.sh [OUT] [--release] [--cask]
# --release shows the Download button in place of Coming soon; pass it once the repository has a
# published release, since the button links to releases/latest. --cask shows the Homebrew line;
# pass it once picturesuo/homebrew-tap has Casks/loon.rb. Without them the page promises nothing
# that would fail.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/_site"
release=0 cask=0
for arg in "$@"; do
  case "$arg" in
    --release) release=1 ;;
    --cask) cask=1 ;;
    -*) echo "unknown option: $arg" >&2; exit 2 ;;
    *) out="$arg" ;;
  esac
done
rm -rf "$out"
mkdir -p "$out"
cp "$here"/index.html "$here"/style.css "$here"/*.png "$out"/
page="$out/index.html"
if [ "$release" = 1 ]; then
  sed -i.bak -e 's/data-when="release" hidden/data-when="release"/' \
             -e 's/data-when="no-release"/data-when="no-release" hidden/' "$page"
fi
if [ "$cask" = 1 ]; then
  sed -i.bak -e 's/data-when="cask" hidden/data-when="cask"/' "$page"
fi
rm -f "$page.bak"
echo "built $out (release=$release cask=$cask)"
