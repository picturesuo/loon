#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Builds Loon.app from the macOS/ Swift package and signs it ad hoc for local use. Chromium profiles run on the
# Chromium Embedded Framework, which scripts/fetch-cef.sh fetches and caches; the app carries it and the Loon
# Helper apps in Contents/Frameworks (scripts/chromium-runtime.sh).
#
#   scripts/build-macos.sh [--debug] [--output DIR] [--install]
#
# With LOON_BUILD_JOBS set, swift build runs at most that many jobs at once.
# The app lands in macOS/.build/app/Loon.app unless --output is given. It is not Developer ID signed or
# notarized. --install then copies it to /Applications/Loon.app (scripts/install-macos.sh), replacing only an
# earlier Loon there, so a choice of Loon as the default browser survives rebuilds; without it nothing is installed.
# Release builds carry no checkout path or debug symbols; the same source builds the same unsigned
# executable from checkouts whose paths have the same length. Their debug symbols go to a local
# Loon.app.dSYM beside the app, never inside it; --debug keeps paths and symbols in the binary.
# The ad and tracker blocker's rules are converted from macOS/App/FilterLists with python3, which
# Xcode provides. Needs Xcode with the macOS 15.4+ SDK; DEVELOPER_DIR is set for this process only.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
package="$root/macOS"
configuration=release
output="$package/.build/app"
install=false

while [ $# -gt 0 ]; do
  case "$1" in
    --debug) configuration=debug ;;
    --output) shift; output="$1" ;;
    --install) install=true ;;
    -h|--help) sed -n '7,19p' "$0"; exit 0 ;;
    *) echo "build-macos.sh: unknown argument $1" >&2; exit 64 ;;
  esac
  shift
done

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

# Release: rewrite the source folders' paths (as typed and as resolved) in the debug info the
# compiler writes; the debug map is stripped below. The checkout itself and macOS/.build keep their
# real paths: they locate the Clang modules the objects reference, which dsymutil (SwiftPM's own
# and the one below) must open to put their types in the dSYM.
build_args=(--package-path "$package" -c "$configuration")
if [ -n "${LOON_BUILD_JOBS:-}" ]; then build_args+=(-j "$LOON_BUILD_JOBS"); fi
if [ "$configuration" = release ]; then
  physical="$(cd "$root" && pwd -P)"
  for prefix in "$root" "$physical"; do
    build_args+=(-Xswiftc -file-prefix-map -Xswiftc "$prefix/macOS/Sources=/loon/macOS/Sources")
    build_args+=(-Xswiftc -file-prefix-map -Xswiftc "$prefix/Packages=/loon/Packages")
    [ "$physical" = "$root" ] && break
  done
fi

# The package compiles against the CEF headers and wrapper library that macOS/.cef points to.
"$root/scripts/fetch-cef.sh"
swift build "${build_args[@]}" --product Loon
swift build "${build_args[@]}" --product LoonHelper
bin_path="$(swift build "${build_args[@]}" --show-bin-path)"
binary="$bin_path/Loon"

app="$output/Loon.app"
rm -rf "$app" "$app.dSYM"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/Loon"
# The dSYM is taken from the unstripped binary (finding the modules it references under the
# checkout) and keeps build machine paths, so it stays local. -S drops the debug map (it names
# every object file by absolute path) and -x the local symbols; the signature below seals the
# stripped file.
if [ "$configuration" = release ]; then
  dsymutil "$binary" -o "$app.dSYM"
  strip -S -x "$app/Contents/MacOS/Loon"
fi
cp "$package/App/Info.plist" "$app/Contents/Info.plist"
cp "$package/App/Lucide-NOTICE.txt" "$app/Contents/Resources/"
if [ -f "$package/App/ReleaseNotes.json" ]; then cp "$package/App/ReleaseNotes.json" "$app/Contents/Resources/"; fi
# The ad and tracker blocker's rules, converted from the filter lists kept in App/FilterLists
# (scripts/update-filter-lists.sh replaces them). A source copy without the lists builds an app
# without the blocker.
lists="$package/App/FilterLists"
if [ -f "$lists/easylist.txt" ] && [ -f "$lists/easyprivacy.txt" ]; then
  python3 -I "$root/scripts/filter-lists-to-content-rules.py" "$app/Contents/Resources/ContentRules.json" \
    "$lists/easylist.txt" "$lists/easyprivacy.txt" >&2
  cp "$lists/NOTICE.txt" "$app/Contents/Resources/FilterLists-NOTICE.txt"
else
  echo "build-macos.sh: no App/FilterLists; the app has no ad and tracker blocker" >&2
fi
printf 'APPL????' > "$app/Contents/PkgInfo"

# The icon artwork is App/AppIcon.png (square), scaled to every iconset size and packed into
# the AppIcon.icns that Info.plist names. The app shows the same icon from its bundle at runtime.
# A source copy without the artwork builds an app that names no icon, so macOS shows its generic
# app icon and the sidebar shows no mark.
artwork="$package/App/AppIcon.png"
if [ -f "$artwork" ]; then
  iconwork="$(mktemp -d)"
  trap 'rm -rf "$iconwork"' EXIT
  iconset="$iconwork/AppIcon.iconset"
  mkdir -p "$iconset"
  for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$artwork" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$artwork" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
else
  echo "build-macos.sh: no App/AppIcon.png; the app uses the generic icon" >&2
  plutil -remove CFBundleIconFile "$app/Contents/Info.plist"
fi

helper="$bin_path/LoonHelper"
if [ "$configuration" = release ]; then
  helper="$bin_path/LoonHelper-stripped"
  cp "$bin_path/LoonHelper" "$helper"
  strip -S -x "$helper"
fi
"$root/scripts/chromium-runtime.sh" "$helper" "$app/Contents/Frameworks"

# The hardened runtime blocks capture devices unless entitled; sites still need a per-origin grant.
codesign --force --sign - --options runtime --entitlements "$package/App/Loon.entitlements" --timestamp=none "$app"
codesign --verify --strict "$app"
echo "$app"
if $install; then "$root/scripts/install-macos.sh" "$app"; fi
