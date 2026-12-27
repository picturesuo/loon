#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Builds the living web app (docs/living.md) and signs it ad hoc for local use. It is no part of a Loon release:
# scripts/release-macos.sh and scripts/build-macos.sh never read the Living folder.
#
#   scripts/build-living.sh [--output DIR]
#
# The app lands in Living/.build/app unless --output is given, named by CFBundleName in Living/App/Info.plist, the
# one place its name is written. With LOON_BUILD_JOBS set, swift build runs at most that many jobs at once.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
package="$root/Living"
output="$package/.build/app"
while [ $# -gt 0 ]; do
  case "$1" in
    --output) shift; output="$1" ;;
    -h|--help) sed -n '7,13p' "$0"; exit 0 ;;
    *) echo "build-living.sh: unknown argument $1" >&2; exit 64 ;;
  esac
  shift
done
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

build_args=(--package-path "$package" -c release)
if [ -n "${LOON_BUILD_JOBS:-}" ]; then build_args+=(-j "$LOON_BUILD_JOBS"); fi
swift build "${build_args[@]}" --product LoonLiving
binary="$(swift build "${build_args[@]}" --show-bin-path)/LoonLiving"

app="$output/$(plutil -extract CFBundleName raw "$package/App/Info.plist").app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/LoonLiving"
cp "$package/App/Info.plist" "$app/Contents/Info.plist"
cp "$root/LICENSE" "$app/Contents/Resources/"
codesign --force --sign - --options runtime --timestamp=none "$app"
codesign --verify --strict "$app"
echo "$app"
