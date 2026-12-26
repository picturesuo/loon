#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Builds the launch site into OUT (default site/_site) from site/.
#   site/build.sh [OUT] [--release [--version X]] [--cask] [--sponsors] [--sign-up] [--christmas] [--forward-to URL]
# --release shows the Download button in place of Coming soon; pass it once the repository has a
# published release, since the button links to releases/latest. It also names that release's version
# under the button: X from --version, or else the latest release's tag as gh reads it (the Pages
# workflows give gh a token); when neither answers, the line names no version rather than a wrong one. --cask shows the Homebrew line;
# pass it once picturesuo/homebrew-tap has Casks/loon.rb. --sponsors shows the Sponsor on GitHub button;
# pass it once the repository has .github/FUNDING.yml, which is added only when the GitHub Sponsors profile
# exists. --sign-up shows the Sign up tab and the links and words that go with it; pass it once the service at
# join.loonbrowser.com answers. Without them the page promises nothing that would fail. --christmas shows the
# Christmas ad on the start tab; stop passing it one month after it went on (docs/release.md). --forward-to URL builds only a forwarding
# page for each page, sending visitors to the same page under URL, for an address the site has moved from.
#
# icon.png, favicon.png and apple-touch-icon.png are the winter loon in a hat (the app's Beanie icon) for
# the season; plain/ keeps the plain loon's files, which are not published. To switch back, copy them
# over the three files here.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/_site"
release=0 cask=0 sponsors=0 signup=0 christmas=0 forward="" version=""
for arg in "$@"; do
  if [ "$version" = next ]; then version="$arg"; continue; fi
  case "$arg" in
    --release) release=1 ;;
    --version) version=next ;;
    --cask) cask=1 ;;
    --sponsors) sponsors=1 ;;
    --sign-up) signup=1 ;;
    --christmas) christmas=1 ;;
    --forward-to) forward=next ;;
    -*) echo "unknown option: $arg" >&2; exit 2 ;;
    *) if [ "$forward" = next ]; then forward="${arg%/}"; else out="$arg"; fi ;;
  esac
done
if [ "$forward" = next ]; then echo "--forward-to needs a URL" >&2; exit 2; fi
if [ "$version" = next ]; then echo "--version needs a version" >&2; exit 2; fi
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
cp -R "$here"/fonts "$here"/demo "$out"/
page="$out/index.html"
if [ "$release" = 1 ]; then
  sed -i.bak -e 's/data-when="release" hidden/data-when="release"/' \
             -e 's/data-when="no-release"/data-when="no-release" hidden/' "$page"
  if [ -z "$version" ] && command -v gh >/dev/null 2>&1; then
    version="$(gh api repos/picturesuo/loon/releases/latest --jq .tag_name 2>/dev/null || true)"
  fi
  version="${version#v}"
  # A tag is only shown when it looks like a version, which also keeps it safe inside the sed pattern below.
  if printf '%s' "$version" | grep -Eq '^[0-9][0-9A-Za-z.+-]*$'; then
    sed -i.bak -e "s/data-when=\"version\" hidden>Version <span class=\"version\"><\/span>/data-when=\"version\">Version <span class=\"version\">$version<\/span>/" "$page"
  else
    version=""
  fi
fi
if [ "$cask" = 1 ]; then
  sed -i.bak -e 's/data-when="cask" hidden/data-when="cask"/' "$page"
fi
if [ "$sponsors" = 1 ]; then
  sed -i.bak -e 's/data-when="sponsors" hidden/data-when="sponsors"/' \
             -e 's/data-when="no-sponsors"/data-when="no-sponsors" hidden/' "$page"
fi
if [ "$signup" = 1 ]; then
  sed -i.bak -e 's/data-when="sign-up" hidden/data-when="sign-up"/g' \
             -e 's/data-when="no-sign-up"/data-when="no-sign-up" hidden/g' "$page"
fi
if [ "$christmas" = 1 ]; then
  sed -i.bak -e 's/data-when="christmas" hidden/data-when="christmas"/' \
             -e 's/data-when="no-christmas"/data-when="no-christmas" hidden/' "$page"
fi
rm -f "$page.bak"
[ "$release" = 1 ] || version=""
echo "built $out (release=$release version=${version:-none} cask=$cask sponsors=$sponsors sign-up=$signup christmas=$christmas)"
