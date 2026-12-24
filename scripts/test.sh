#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Runs `swift test` with a disposable home and temporary folder, and keeps receipts of the run.
#
#   scripts/test.sh [swift test arguments]
#   scripts/test.sh --package-path macOS --skip PackagedAppTests
#   scripts/test.sh --package-path Packages/LoonExtensions
#
# Before swift test starts, CFFIXED_USER_HOME and TMPDIR point at new folders inside one run folder
# (loon-test.XXXXXX in your TMPDIR), so the tests' WebKit stores and temporary files land there.
# They do not redirect everything: LaunchServices quarantine records ignore them, which is why the
# browser tests quarantine downloads through a recorder; PackagedAppTests' downloads run the real
# app, which adds real quarantine records, so run those only on a disposable Mac or virtual machine.
#
# The run folder keeps command.txt, env-names.txt (names only, never values), source.txt, test.log,
# tests.txt (one line per test case), pid.txt, exit.txt and leftovers.txt (what the run left in the
# disposable home and temporary folder, which are then removed). Exits with swift test's status.
#
# Preferences ignore CFFIXED_USER_HOME: cfprefsd keeps every domain under the account's own home, and writes a
# removed domain back there as an empty file, on its own schedule and even after the process that removed it
# has ended. So once swift test ends, the run deletes the throwaway domains the identifier tests make
# (io.github.picturesuo.crs.test-<uuid>, io.github.picturesuo.loon.check-<uuid> and the like) that changed during
# the run, and any left empty by an earlier run, since the last test's can come back seconds after its run ends,
# and lists them in leftovers.txt. The app's own io.github.picturesuo.crs and io.github.picturesuo.loon domains
# are never touched.
#
# For the macOS package, scripts/fetch-cef.sh runs first, and the Chromium runtime (the framework and the Loon
# Helper apps) is assembled in a stand-in app, macOS/.build/chromium-runtime/Loon.app, whose Frameworks folder
# LOON_CHROMIUM_RUNTIME names to the tests. Its tests run through scripts/test-runner.sh, so their windows and the
# pictures they save have the design people see in Loon.
#
# A watchdog ends a run that stops printing: after LOON_TEST_IDLE_LIMIT seconds (600 by default)
# without new output it prints the last test the output saw start, saves a 5 second `sample` of the
# test process in the run folder's hang.noindex, ends swift test and everything it started, and exits
# with 124. The run folder then also keeps watchdog.txt.
set -euo pipefail

# The helper build resolves the same public dependencies as the test process, before its disposable home exists.
public_dependencies=(--disable-keychain --disable-netrc)
set -- "${public_dependencies[@]}" "$@"

run="$(mktemp -d "${TMPDIR:-/tmp}/loon-test.XXXXXX")"
home="$run/home"
tmp="$run/tmp"
mkdir "$home" "$tmp"
touch "$run/started"

{
  printf '%q ' swift test "$@"
  echo
  echo "cwd=$PWD"
  echo "CFFIXED_USER_HOME=$home"
  echo "TMPDIR=$tmp/"
  echo "started=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$run/command.txt"
{ compgen -e; echo CFFIXED_USER_HOME; echo TMPDIR; } | sort -u > "$run/env-names.txt"
if git rev-parse --git-dir > /dev/null 2>&1; then
  {
    echo "head=$(git rev-parse HEAD)"
    echo "tree=$(git rev-parse 'HEAD^{tree}')"
    echo "uncommitted-diff-sha256=$(git diff HEAD --binary | shasum -a 256 | cut -d' ' -f1)"
    echo "status:"
    git status --porcelain=v1 --untracked-files=all
  } > "$run/source.txt"
else
  echo "not a git checkout" > "$run/source.txt"
fi

package_path=.
previous=""
for argument in "$@"; do
  if [ "$previous" = --package-path ]; then package_path="$argument"; fi
  previous="$argument"
done
if [ -f "$package_path/Sources/LoonHelper/main.mm" ]; then
  scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  "$scripts/fetch-cef.sh"
  swift build "${public_dependencies[@]}" --package-path "$package_path" --product LoonHelper ${LOON_BUILD_JOBS:+-j "$LOON_BUILD_JOBS"}
  helper="$(swift build "${public_dependencies[@]}" --package-path "$package_path" --show-bin-path)/LoonHelper"
  # Chromium's processes find each other, and its sandbox lets them read, by the app bundle the framework sits
  # in, so the runtime goes into a stand-in Loon.app that is never launched.
  bundle="$(cd "$package_path" && pwd)/.build/chromium-runtime/Loon.app"
  runtime="$bundle/Contents/Frameworks"
  "$scripts/chromium-runtime.sh" "$helper" "$runtime"
  plutil -create xml1 "$bundle/Contents/Info.plist"
  plutil -insert CFBundleIdentifier -string io.github.picturesuo.loon "$bundle/Contents/Info.plist"
  plutil -insert CFBundlePackageType -string APPL "$bundle/Contents/Info.plist"
  plutil -insert CFBundleName -string Loon "$bundle/Contents/Info.plist"
  export LOON_CHROMIUM_RUNTIME="$runtime"

  # In /tmp because SwiftPM splits a toolset's path at spaces, which TMPDIR and the checkout's path may have.
  toolset="$(mktemp /tmp/loon-test-toolset.XXXXXX)"
  trap 'rm -f "$toolset"' EXIT
  printf '{"schemaVersion": "1.0", "testRunner": {"path": "%s"}}\n' "$scripts/test-runner.sh" > "$toolset"
  echo "testRunner=$scripts/test-runner.sh" >> "$run/command.txt"
  set -- --toolset "$toolset" "$@"
fi

idle_limit="${LOON_TEST_IDLE_LIMIT:-600}"
case "$idle_limit" in
  ''|*[!0-9]*|0) echo "test.sh: LOON_TEST_IDLE_LIMIT must be a whole number of seconds above 0" >&2; exit 2 ;;
esac

# The process IDs below a process, children before their own children.
descendants() {
  local child
  for child in $(pgrep -P "$1" 2>/dev/null); do
    echo "$child"
    descendants "$child"
  done
}

# Ends a run that printed nothing for the idle limit; the receipts say why.
end_hung_run() {
  local swift_pid pids pid target="" name started sample
  swift_pid="$(cat "$run/pid.txt" 2>/dev/null || true)"
  pids="$swift_pid $([ -n "$swift_pid" ] && descendants "$swift_pid" | tr '\n' ' ')"
  for name in xctest swiftpm-testing-helper swift-test; do
    for pid in $pids; do
      if [ -z "$target" ] && [ "$(basename "$(ps -o comm= -p "$pid" 2>/dev/null)")" = "$name" ]; then target="$pid"; fi
    done
  done
  started="$(grep -E "^Test Case '.*' started|^[^ ]+ Test .* started" "$run/test.log" | tail -n 1 || true)"
  {
    echo "test.sh: no output for $idle_limit seconds (LOON_TEST_IDLE_LIMIT); ending the run"
    echo "test.sh: last test the output saw start: ${started:-none}"
  } | tee "$run/watchdog.txt" >&2
  if [ -n "$target" ]; then
    mkdir -p "$run/hang.noindex"
    sample="$run/hang.noindex/sample-$target.txt"
    if sample "$target" 5 -file "$sample" > /dev/null 2>&1; then
      echo "test.sh: sample of the hung process: $sample" | tee -a "$run/watchdog.txt" >&2
    else
      echo "test.sh: could not sample process $target" | tee -a "$run/watchdog.txt" >&2
    fi
  fi
  # swift test starts its test processes in process groups of their own, so every process is named.
  pids="$swift_pid $([ -n "$swift_pid" ] && descendants "$swift_pid" | tr '\n' ' ')"
  for pid in $pids; do kill -TERM "$pid" 2>/dev/null || true; done
  sleep 1
  for pid in $pids; do kill -KILL "$pid" 2>/dev/null || true; done
  # A process this did not find may still hold the log's pipe open; the log does not wait for it.
  sleep 1
  kill -TERM "$job" 2>/dev/null || true
}

echo "loon test run: $run"
: > "$run/test.log"
set +e
{
  # NSUnbufferedIO has the test processes print each line as they write it, so the log names the running test.
  CFFIXED_USER_HOME="$home" TMPDIR="$tmp/" NSUnbufferedIO=YES sh -c 'echo $$ > "$0"; exec swift test "$@"' "$run/pid.txt" "$@"
  echo $? > "$run/swift-status.txt"
} 2>&1 | tee "$run/test.log" &
job=$!
hung=0
seen="$(wc -c < "$run/test.log")"
# Idle time is counted in one second pauses, which a sleeping Mac does not pass, so sleep is not idleness.
idle=0
while kill -0 "$job" 2>/dev/null; do
  sleep 1
  size="$(wc -c < "$run/test.log")"
  if [ "$size" != "$seen" ]; then
    seen="$size"
    idle=0
  elif idle=$((idle + 1)); [ "$idle" -ge "$idle_limit" ] && [ ! -e "$run/swift-status.txt" ]; then
    hung=1
    end_hung_run
    break
  fi
done
wait "$job" 2> /dev/null
status="$(cat "$run/swift-status.txt" 2>/dev/null || echo 1)"
rm -f "$run/swift-status.txt"
if [ "$hung" = 1 ]; then status=124; fi
set -e

echo "$status" > "$run/exit.txt"
echo "finished=$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$run/command.txt"
# XCTest cases, then Swift Testing tests (a symbol, "Test name()", the result; not the run summary).
grep -E "^Test Case '.*' (passed|failed|skipped)|^[^ ]+ Test .* (passed|failed|skipped)" "$run/test.log" \
  | grep -v -E '^[^ ]+ Test run with ' > "$run/tests.txt" || true
(cd "$run" && find home tmp -mindepth 1 -maxdepth 5 | sort) > "$run/leftovers.txt"
preferences="$(eval echo "~$(id -un)")/Library/Preferences"
find -E "$preferences" -maxdepth 1 -type f -regex '.*/io\.github\.picturesuo\.(crs|loon)\.(test|check)-[0-9a-f-]+\.plist' \
  \( -newer "$run/started" -o -size -100c \) -print -delete >> "$run/leftovers.txt" 2>/dev/null || true
rm -rf "$home" "$tmp" || echo "test.sh: could not remove all of $home and $tmp" >&2
echo "loon test receipts: $run (exit $status, $(wc -l < "$run/tests.txt" | tr -d ' ') test cases)"
exit "$status"
