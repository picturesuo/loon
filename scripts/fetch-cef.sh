#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Fetches the pinned Chromium Embedded Framework (CEF) for Apple silicon, checks its SHA-1, builds its C++
# wrapper library once, and links macOS/.cef to it for the Swift package to compile and link against.
#
#   scripts/fetch-cef.sh [--print-path]
#
# The download, the unpacked distribution and the wrapper build are cached in LOON_CEF_CACHE
# (~/Library/Caches/loon-build/cef by default) and shared by every checkout; a second run only checks the
# link. --print-path prints the distribution folder and nothing else. Needs curl, shasum, cmake and Xcode.
# The ready-made distribution leaves out H.264, AAC and Widevine, which only a source build can add.
set -euo pipefail

CEF_VERSION="160.1.0+g2ac1e63+chromium-160.0.8195.19"
# A build from CEF's beta channel carries _beta before _minimal; its stable builds carry nothing there.
CEF_FILE="cef_binary_${CEF_VERSION}_macosarm64_beta_minimal"
CEF_SHA1="410dbb172645042c4a77c17f007bdc3f30983fae"

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cache="${LOON_CEF_CACHE:-$HOME/Library/Caches/loon-build/cef}"
dist="$cache/$CEF_FILE"
wrapper="$dist/build/libcef_dll_wrapper/libcef_dll_wrapper.a"
link="$root/macOS/.cef"

print_path=0
case "${1:-}" in
  --print-path) print_path=1 ;;
  "") ;;
  -h|--help) sed -n '7,15p' "$0"; exit 0 ;;
  *) echo "fetch-cef.sh: unknown argument $1" >&2; exit 64 ;;
esac

say() { if [ "$print_path" = 0 ]; then echo "fetch-cef.sh: $*" >&2; fi; }

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

mkdir -p "$cache"
# One run at a time per cache: a second waits for the first's lock folder to go.
lock="$cache/.lock"
until mkdir "$lock" 2>/dev/null; do
  if [ -n "$(find "$lock" -maxdepth 0 -mmin +60 2>/dev/null)" ]; then rmdir "$lock" 2>/dev/null || true; fi
  sleep 2
done
trap 'rmdir "$lock" 2>/dev/null || true' EXIT

if [ ! -f "$dist/.unpacked" ]; then
  archive="$cache/$CEF_FILE.tar.xz"
  if [ ! -f "$archive" ] || [ "$(shasum -a 1 "$archive" | cut -d' ' -f1)" != "$CEF_SHA1" ]; then
    say "downloading CEF $CEF_VERSION (about 115 MB)"
    # '+' in the file name must be percent-encoded in the address.
    curl --fail --location --silent --show-error --retry 3 -o "$archive.part" \
      "https://cef-builds.spotifycdn.com/${CEF_FILE//+/%2B}.tar.xz"
    actual="$(shasum -a 1 "$archive.part" | cut -d' ' -f1)"
    if [ "$actual" != "$CEF_SHA1" ]; then
      rm -f "$archive.part"
      echo "fetch-cef.sh: SHA-1 $actual does not match the pinned $CEF_SHA1" >&2
      exit 1
    fi
    mv "$archive.part" "$archive"
  fi
  say "unpacking"
  rm -rf "$dist" "$dist.part"
  mkdir -p "$dist.part"
  tar -xJf "$archive" -C "$dist.part"
  mv "$dist.part/$CEF_FILE" "$dist"
  rmdir "$dist.part"
  touch "$dist/.unpacked"
  # The unpacked copy was checked through its archive; the archive is not needed again.
  rm -f "$archive"
fi

if [ ! -f "$wrapper" ]; then
  say "building the CEF C++ wrapper library"
  jobs="${LOON_BUILD_JOBS:-$(sysctl -n hw.ncpu)}"
  cmake -S "$dist" -B "$dist/build" -DPROJECT_ARCH=arm64 -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=15.4 > "$dist/build-configure.log" 2>&1 \
    || { cat "$dist/build-configure.log" >&2; exit 1; }
  cmake --build "$dist/build" --target libcef_dll_wrapper -j "$jobs" > "$dist/build-wrapper.log" 2>&1 \
    || { tail -50 "$dist/build-wrapper.log" >&2; exit 1; }
fi

if [ "$(readlink "$link" 2>/dev/null || true)" != "$dist" ]; then
  rm -f "$link"
  ln -s "$dist" "$link"
fi
if [ "$print_path" = 1 ]; then echo "$dist"; else say "ready: macOS/.cef -> $dist"; fi
