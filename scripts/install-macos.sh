#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Installs a built Loon.app as /Applications/Loon.app, so that choosing Loon as the default browser keeps naming
# an app that later builds into macOS/.build do not delete. scripts/build-macos.sh --install runs it.
#
#   scripts/install-macos.sh APP
#
# It replaces only an earlier Loon there, an app with APP's bundle identifier or the one Loon had before
# (io.github.picturesuo.crs) that is not running, and refuses anything else at that path, a link included. The
# installed copy is registered with LaunchServices, so System Settings lists it as a web browser at once; nothing
# changes which browser is the default.
# LOON_INSTALL_DIR installs into that folder instead and registers nothing, for tests.
set -euo pipefail

if [ $# -ne 1 ]; then sed -n '7,17p' "$0" >&2; exit 64; fi
app="${1%/}"
folder="${LOON_INSTALL_DIR:-/Applications}"
folder="${folder%/}"
target="$folder/Loon.app"

identifier() { /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || true; }

id="$(identifier "$app")"
if [ -L "$app" ] || [ -z "$id" ]; then
  echo "install-macos.sh: $app is not an app bundle with an identifier; not installing" >&2; exit 64
fi
if [ -L "$target" ]; then
  echo "install-macos.sh: $target is a link; not replacing it" >&2; exit 64
fi
if [ -e "$target" ]; then
  existing="$(identifier "$target")"
  # Loon's identifier before its rename; the renamed app moves that app's data on its first launch.
  earlier=""
  if [ "$id" = io.github.picturesuo.loon ]; then earlier=io.github.picturesuo.crs; fi
  if [ "$existing" != "$id" ] && { [ -z "$earlier" ] || [ "$existing" != "$earlier" ]; }; then
    echo "install-macos.sh: $target is not Loon (${existing:-no identifier}); not replacing it" >&2; exit 64
  fi
  # Replacing the files of a running app can crash it when it next reads one. A running Loon has its program
  # file open, however it was launched.
  if /usr/sbin/lsof -t -- "$target/Contents/MacOS/Loon" >/dev/null 2>&1; then
    echo "install-macos.sh: Loon is running from $target; quit it first" >&2; exit 64
  fi
fi

# Copied beside the target first, so the target is swapped by renames on one volume and a failed copy leaves the
# earlier Loon in place.
staging="$(mktemp -d "$folder/.Loon-install.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
ditto "$app" "$staging/Loon.app"
if [ -e "$target" ]; then mv "$target" "$staging/earlier.app"; fi
if ! mv "$staging/Loon.app" "$target"; then
  if [ -e "$staging/earlier.app" ]; then mv "$staging/earlier.app" "$target"; fi
  echo "install-macos.sh: could not move the new Loon into $target; the earlier one is still there" >&2; exit 70
fi
if [ -z "${LOON_INSTALL_DIR:-}" ]; then
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$target"
fi
echo "$target"
