#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Builds Loon.app and opens it the normal way (Dock icon, window, focus).
#
#   scripts/run-macos.sh [--debug] [-- URL ...]
#
# Uses your real Loon library in ~/Library/Application Support/Loom and saves downloads to
# ~/Downloads. For hidden, isolated runs use scripts/background-check.sh instead, which runs the
# app's --background-check mode from a copy with its own identifier and home (see docs/macos.md).
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
build_args=()
urls=()
while [ $# -gt 0 ]; do
  case "$1" in
    --debug) build_args+=(--debug) ;;
    --) shift; urls=("$@"); break ;;
    -h|--help) sed -n '7,13p' "$0"; exit 0 ;;
    *) echo "run-macos.sh: unknown argument $1" >&2; exit 64 ;;
  esac
  shift
done

app="$("$root/scripts/build-macos.sh" "${build_args[@]+"${build_args[@]}"}" | tail -n 1)"
if [ ${#urls[@]} -gt 0 ]; then
  open -n "$app" --args "${urls[@]}"
else
  open -n "$app"
fi
