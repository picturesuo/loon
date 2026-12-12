#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Builds the launch site into OUT (default site/_site) from site/.
#   site/build.sh [OUT] [--release] [--cask] [--sponsors] [--forward-to URL]
# --release shows the Download button in place of Coming soon; pass it once the repository has a
# published release, since the button links to releases/latest. --cask shows the Homebrew line;
# pass it once picturesuo/homebrew-tap has Casks/loon.rb. --sponsors shows the Sponsor on GitHub button;
# pass it once the repository has .github/FUNDING.yml, which is added only when the GitHub Sponsors profile
# exists. Without them the page promises nothing that would fail. --forward-to URL builds only a forwarding
# page for each page, sending visitors to the same page under URL, for an address the site has moved from.
#
# icon.png, favicon.png and apple-touch-icon.png are the winter loon in a hat (the app's Beanie icon) for
# the season; plain/ keeps the plain loon's files, which are not published. To switch back, copy them
# over the three files here.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/_site"
release=0 cask=0 sponsors=0 forward=""
for arg in "$@"; do
  case "$arg" in
    --release) release=1 ;;
    --cask) cask=1 ;;
    --sponsors) sponsors=1 ;;
    --forward-to) forward=next ;;
    -*) echo "unknown option: $arg" >&2; exit 2 ;;
    *) if [ "$forward" = next ]; then forward="${arg%/}"; else out="$arg"; fi ;;
  esac
done
if [ "$forward" = next ]; then echo "--forward-to needs a URL" >&2; exit 2; fi
rm -rf "$out"
mkdir -p "$out"
if [ -n "$forward" ]; then
  # GitHub Pages cannot send a redirect status, so each page refreshes to its new address; the script
  # keeps the #section a link aimed at.
  for path in "$here"/*.html; do
    name="$(basename "$path")"
    target="$forward/$name"
    [ "$name" = index.html ] && target="$forward/"
    cat > "$out/$name" <<PAGE
<!doctype html>
<html lang="en">
<meta charset="utf-8">
<title>Loon has moved</title>
<link rel="canonical" href="$target">
<meta http-equiv="refresh" content="0; url=$target">
<script>location.replace("$target" + location.hash)</script>
<p>Loon's page has moved to <a href="$target">$target</a>.</p>
</html>
PAGE
  done
  echo "built $out (forwarding to $forward)"
  exit 0
fi
cp "$here"/*.html "$here"/style.css "$here"/site.js "$here"/*.png "$here"/*.jpg "$here"/*.mp4 "$out"/
page="$out/index.html"
if [ "$release" = 1 ]; then
  sed -i.bak -e 's/data-when="release" hidden/data-when="release"/' \
             -e 's/data-when="no-release"/data-when="no-release" hidden/' "$page"
fi
if [ "$cask" = 1 ]; then
  sed -i.bak -e 's/data-when="cask" hidden/data-when="cask"/' "$page"
fi
if [ "$sponsors" = 1 ]; then
  sed -i.bak -e 's/data-when="sponsors" hidden/data-when="sponsors"/' \
             -e 's/data-when="no-sponsors"/data-when="no-sponsors" hidden/' "$page"
fi
rm -f "$page.bak"
echo "built $out (release=$release cask=$cask sponsors=$sponsors)"
