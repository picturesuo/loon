#!/bin/sh
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Builds the launch site into OUT (default site/_site) from site/.
#   site/build.sh [OUT] [--release [--version X]] [--cask] [--sponsors] [--sign-up] [--board KEY] [--christmas] [--forward-to URL]
# --release shows the Download button in place of Coming soon; pass it once the repository has a published release.
# What the page says of that release - its version, the disk image's address and size, the oldest macOS it runs on, and
# whether macOS stops its first opening - is read from the release itself through gh, which the Pages workflows give a
# token. What cannot be read is left out, the button then goes to releases/latest, and the page keeps its warnings.
# --version X is for a copy to look at: it names X and reads nothing. --cask shows the Homebrew line; pass it once
# picturesuo/homebrew-tap has Casks/loon.rb. --sponsors sends Sponsor Loon to GitHub Sponsors; pass it once the
# repository has .github/FUNDING.yml, which is added only when the GitHub Sponsors profile exists. --sign-up shows the
# email form; pass it once the service at join.loonbrowser.com answers. --board KEY publishes the request board,
# requests.html, its button on the home page and board.json, with KEY the site key of the Turnstile widget its votes use;
# pass it once the service at board.loonbrowser.com answers. Each build reads that service's list and votes again, and
# without an answer the board shows Loon's own items without votes. Without these switches the page promises nothing
# that would fail. --christmas dresses the page for Christmas: the loons in Santa hats and the
# headline; stop passing it one month after it went on (docs/release.md). --forward-to URL builds
# only a forwarding page for each page, sending visitors to the same page under URL, for an address the site has moved
# from.
#
# icon.png, favicon.png and apple-touch-icon.png are the winter loon in a hat (the app's Beanie icon) for
# the season; plain/ keeps the plain loon's files, which are not published. To switch back, copy them
# over the three files here. scripts/icons/draw-app-icons.py draws all six.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
out="$here/_site"
release=0 cask=0 sponsors=0 signup=0 christmas=0 forward="" version="" board=""
for arg in "$@"; do
  if [ "$version" = next ]; then version="$arg"; continue; fi
  if [ "$board" = next ]; then board="$arg"; continue; fi
  case "$arg" in
    --release) release=1 ;;
    --version) version=next ;;
    --cask) cask=1 ;;
    --sponsors) sponsors=1 ;;
    --sign-up) signup=1 ;;
    --board) board=next ;;
    --christmas) christmas=1 ;;
    --forward-to) forward=next ;;
    -*) echo "unknown option: $arg" >&2; exit 2 ;;
    *) if [ "$forward" = next ]; then forward="${arg%/}"; else out="$arg"; fi ;;
  esac
done
if [ "$forward" = next ]; then echo "--forward-to needs a URL" >&2; exit 2; fi
if [ "$version" = next ]; then echo "--version needs a version" >&2; exit 2; fi
# A Turnstile site key, such as 0x4AAAAAAA..., is public; it is matched whole because it goes into the page, and its
# shape keeps a following switch from being taken for it.
if [ -n "$board" ] && ! printf '%s' "$board" | grep -Eqx '[0-9]x[0-9A-Za-z_-]{1,64}'; then echo "--board needs a Turnstile site key" >&2; exit 2; fi
rm -rf "$out"
mkdir -p "$out"
if [ -n "$forward" ]; then
  # GitHub Pages cannot send a redirect status, so each page refreshes to its new address; the script
  # keeps the #section a link aimed at.
  for path in "$here"/*.html; do
    name="$(basename "$path")"
    [ "$name" != requests.html ] || continue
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
for path in "$here"/*.html; do [ "$path" = "$here/requests.html" ] || cp "$path" "$out"/; done
# The .txt files are robots.txt and the IndexNow key, a public key whose file name is the key itself.
cp "$here"/style.css "$here"/site.js "$here"/*.txt "$here"/*.png "$here"/*.jpg "$here"/*.mp4 "$out"/
cp -R "$here/demo" "$here/art" "$out"/
page="$out/index.html"
edit() { sed -i.bak "$@" "$page"; }
# Shows the parts named first and hides the ones named second.
turn() { edit -e "s/data-when=\"$1\" hidden/data-when=\"$1\"/g" -e "s/data-when=\"$2\"/data-when=\"$2\" hidden/g"; }
# A recording of the real app is on the page only when its file is here (clip-folders.mp4 and its picture .jpg, and so on);
# without any, the whole section goes.
clips=""
for name in folders favorites spaces split; do
  if [ -f "$here/clip-$name.mp4" ] && [ -f "$here/clip-$name.jpg" ]; then
    clips="$clips $name"
    edit -e "s/data-when=\"clip-$name\" hidden/data-when=\"clip-$name\"/"
  else
    edit -e "/data-when=\"clip-$name\"/d"
  fi
done
[ -n "$clips" ] || edit -e '/^<!-- clips:/,/^<!-- \/clips -->/d'
size=""
if [ "$release" = 1 ]; then
  turn release no-release
  if [ -z "$version" ] && command -v gh >/dev/null 2>&1; then
    read_release() { gh api repos/picturesuo/loon/releases/latest --jq "$1" 2>/dev/null || true; }
    version="$(read_release .tag_name)"
    dmg="$(read_release '[.assets[] | select(.name | endswith(".dmg"))][0] | "\(.browser_download_url) \(.size)"')"
    # Only an address inside this project's own releases becomes the button's, and every value is matched whole before
    # it reaches the page, which also keeps it safe inside the sed patterns below.
    if printf '%s' "$dmg" | grep -Eqx 'https://github\.com/picturesuo/loon/releases/download/[0-9A-Za-z._/+-]+\.dmg [0-9]+'; then
      size="$(( (${dmg##* } + 500000) / 1000000 )) MB"
      edit -E -e "s#id=\"(get|get-top|get-end)\" href=\"[^\"]*\"#id=\"\\1\" href=\"${dmg% *}\"#" -e "s|<small class=\"size\"></small>|<small class=\"size\">$size</small>|"
    fi
    about="$(read_release '[.assets[] | select(.name == "release.json")][0].url')"
    if printf '%s' "$about" | grep -Eqx 'https://api\.github\.com/repos/picturesuo/loon/releases/assets/[0-9]+'; then
      about="$(gh api -H 'Accept: application/octet-stream' "$about" --jq '"\(.minimumSystemVersion) \(.notarized)"' 2>/dev/null || true)"
      if printf '%s' "${about% *}" | grep -Eqx '[0-9]+(\.[0-9]+)*'; then
        edit -e "s|<span class=\"macos\">[^<]*</span>|<span class=\"macos\">${about% *}</span>|g"
      fi
      [ "${about##* }" != true ] || turn notarized first-open
    fi
    # The release's own notes say when its Chromium engine is behind (scripts/release-notes.sh writes the line).
    notes="$(read_release '"read " + .body')"
    case "$notes" in
      *"Chromium engine in this release predates"*) ;;
      read*) edit -e 's/data-when="old-chromium"/data-when="old-chromium" hidden/' ;;
    esac
  fi
  version="${version#v}"
  if printf '%s' "$version" | grep -Eqx '[0-9][0-9A-Za-z.+-]*'; then
    edit -e "s/data-when=\"version\" hidden>Version <span class=\"version\"><\/span>/data-when=\"version\">Version <span class=\"version\">$version<\/span>/"
    # A label for what the release cannot do yet goes once the release is the version it names, or a later one.
    for from in $(sed -n 's/.*data-from="\([0-9.]*\)".*/\1/p' "$page" | sort -u); do
      if [ "$(printf '%s\n%s\n' "$from" "$version" | sort -t. -k1,1n -k2,2n -k3,3n | head -1)" = "$from" ]; then
        edit -e "s|<p class=\"soon\" data-from=\"$from\">[^<]*</p>||"
      fi
    done
  else
    version=""
  fi
fi
[ "$cask" = 0 ] || turn cask no-cask
[ "$sponsors" = 0 ] || turn sponsors no-sponsors
[ "$signup" = 0 ] || turn sign-up no-sign-up
if [ -n "$board" ]; then
  turn board no-board
  # The service's words come from strangers' emails: board.jq escapes every text and drops what has another shape. An
  # answer that is not JSON is no answer.
  answer="$out/.service.json"
  curl -fsS --max-time 20 https://board.loonbrowser.com/board.json > "$answer" 2>/dev/null && jq -e . "$answer" >/dev/null 2>&1 || : > "$answer"
  jq -n --slurpfile own "$here/board.json" --slurpfile service "$answer" --argjson now "$(date -u +%s)" -f "$here/board.jq" > "$answer.made"
  jq -r .speed "$answer.made" > "$answer.speed"
  jq -r .lists "$answer.made" > "$answer.lists"
  sed -e "/<!-- board:speed -->/{r $answer.speed" -e 'd;}' -e "/<!-- board:lists -->/{r $answer.lists" -e 'd;}' \
    -e "s/id=\"board\">/id=\"board\" data-key=\"$board\">/" "$here/requests.html" > "$out/requests.html"
  rm -f "$answer" "$answer".*
  cp "$here/board.json" "$here/board.js" "$out"/
fi
if [ "$christmas" = 1 ]; then
  turn christmas no-christmas
  for each in "$out"/*.html; do
    sed -i.bak -E 's/(rel="(icon|apple-touch-icon)"[^>]*href=")[a-z-]+\.png/\1christmas.png/' "$each"
    rm -f "$each.bak"
  done
fi
# What search engines read: the SoftwareApplication entry in software.jsonld goes where a page marks <!-- software -->,
# and sitemap.xml lists each page by its canonical address, so the two cannot disagree.
ld="$out/.software"
{ echo '<script type="application/ld+json">'; cat "$here/software.jsonld"; echo '</script>'; } > "$ld"
{
  echo '<?xml version="1.0" encoding="UTF-8"?>'
  echo '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">'
  for each in "$out"/*.html; do
    sed -i.bak -e "/<!-- software -->/{r $ld" -e 'd;}' "$each"
    rm -f "$each.bak"
    sed -n 's|.*<link rel="canonical" href="\([^"]*\)".*|  <url><loc>\1</loc></url>|p' "$each"
  done
  echo '</urlset>'
} > "$out/sitemap.xml"
rm -f "$ld" "$page.bak"
[ "$release" = 1 ] || version=""
echo "built $out (release=$release version=${version:-none} size=${size:-none} cask=$cask sponsors=$sponsors sign-up=$signup board=${board:+on} christmas=$christmas clips=${clips:- none})"
