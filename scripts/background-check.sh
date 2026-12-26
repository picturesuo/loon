#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Runs Loon's hidden background check from a throwaway copy that shares nothing with the everyday app.
#
#   scripts/background-check.sh [--library DIR] [--expect-store] [--allow-host HOST ...] APP RECEIPT [-- CHECK ARGUMENTS ...]
#
# It needs python3 on PATH. RECEIPT must be a new path; the receipt is written there only after the run, and only as a new
# entry: anything that appeared there meanwhile, a FIFO included, is left alone and fails the run.
#
# --data-dir alone moves only the library: WebKit keeps website data under ~/Library/WebKit/<bundle id>
# and the app's defaults are keyed by the bundle identifier, so a check of the shipped bundle works
# inside the everyday app's folders. This copies APP into a new run folder, gives the copy a new
# identifier for this run, removes its claim on web links, HTML documents and Boost files so macOS never offers it as
# a browser, signs it ad hoc, and runs it with its home, temporary folder, library and downloads in that
# folder. It stops before launching if the identifier or signature is not the one it set, or if the copy
# still claims web links. Afterwards it reports whether the checked profile's website data store is in
# the run's home and whether anything for this run's identifier is under the real home, deletes the run
# folder and this run's identifier's state, and exits with the check's status, or 70 when website data
# was written under the real home. --expect-store also fails with 70 when this run's receipt names no
# profile whose store is in the run's home; a run that opens no page may never make one.
#
# --library DIR keeps the library in DIR, for a second pass over the same library. DIR must not exist
# yet, so the script creates it as a scratch library, or must be one this script created, still at the
# place it was made, with no links or hard-linked files inside; anything else is refused.
#
# --allow-host HOST (repeatable) audits where the check connects: the checked profile's pages and
# icon reads are handed to scripts/check-proxy.py, which opens tunnels only to those exact hosts and
# refuses the rest. It records what reaches the proxy and contains nothing: loopback addresses and
# helper processes' own connections go around it, and a missing tunnel is found only after launch.
# The script prints every tunnel, failed connection and refusal, and fails with 70 unless each
# start URL's host and port was reached through an opened tunnel, so it needs start URLs, and it
# refuses one with name@ or a host it cannot name exactly. Values of options such as --find are not
# start URLs. --resolve HOST=ADDRESS[:PORT] passes through to the proxy, for checks that stay on this Mac (macOS
# sends loopback addresses around the proxy, so name local servers this way),
# and --stop-proxy-first, which needs --allow-host, stops the proxy before launch, to check that its
# loss fails requests.
#
# CHECK ARGUMENTS are the check's own (--screenshot, URLs ...); the script supplies --background-check,
# --data-dir, --downloads-dir and --check-proxy itself and refuses --discard-profile, since the run
# folder is deleted anyway and the store must still be there to be verified.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
# Every run publishes its receipt with Python, and --allow-host runs the proxy in it; found missing
# only after the launch, it would look like a receipt conflict.
if ! python3 -I -c '' 2>/dev/null; then
  echo "background-check.sh: needs python3 on PATH; not launching" >&2; exit 64
fi
marker_name=".loon-background-check-library"
library=""
expect_store=false
stop_proxy_first=false
allow=()
resolve=()
while [ $# -gt 0 ]; do
  case "$1" in
    --library) library="$2"; shift 2 ;;
    --expect-store) expect_store=true; shift ;;
    --allow-host) allow+=(--allow "$2"); shift 2 ;;
    --resolve) resolve+=(--resolve "$2"); shift 2 ;;
    --stop-proxy-first) stop_proxy_first=true; shift ;;
    *) break ;;
  esac
done
if [ $# -lt 2 ]; then sed -n '7,44p' "$0" >&2; exit 64; fi
app="$1"; receipt="$2"; shift 2
if [ "${1:-}" = "--" ]; then shift; fi
pages=()
skip=false
for argument in "$@"; do
  # The value after an option that takes one is not a page, even when it looks like a URL.
  if $skip; then skip=false; continue; fi
  case "$argument" in
    --background-check|--data-dir|--downloads-dir|--check-proxy|--discard-profile)
      echo "background-check.sh: $argument is set or refused by this script" >&2; exit 64 ;;
    --search-template|--screenshot|--library-screenshot|--check-extension|--command-bar|--find|-NSDocumentRevisionsDebugMode|-ApplePersistenceIgnoreState)
      skip=true; continue ;;
    -*) continue ;;
  esac
  # Everything else is a start URL. Only forms whose endpoint this script can name exactly are
  # accepted, matched without case as Loon accepts them; a URL with name@ or an encoded or
  # non-ASCII host is refused rather than audited against a guess.
  if [[ "$(tr 'A-Z' 'a-z' <<<"$argument")" =~ ^(https?)://([a-z0-9.-]+|\[[0-9a-f:.]+\])(:([0-9]+))?(/|\?|#|$) ]]; then
    scheme="${BASH_REMATCH[1]}"; host="${BASH_REMATCH[2]}"; port="${BASH_REMATCH[4]}"
    if [ -z "$port" ]; then if [ "$scheme" = https ]; then port=443; else port=80; fi; fi
    host="${host#[}"; pages+=("${host%]}:$((10#$port))")
  elif [ ${#allow[@]} -gt 0 ]; then
    echo "background-check.sh: cannot name the endpoint of start URL $argument; not launching" >&2; exit 64
  fi
done
if $stop_proxy_first && [ ${#allow[@]} -eq 0 ]; then
  echo "background-check.sh: --stop-proxy-first needs --allow-host, or the check would run with no proxy at all" >&2; exit 64
fi
if [ ${#allow[@]} -gt 0 ] && [ ${#pages[@]} -eq 0 ]; then
  echo "background-check.sh: --allow-host needs start URLs, whose tunnels show the proxy carried the check" >&2; exit 64
fi
if [ -e "$receipt" ] || [ -L "$receipt" ]; then
  echo "background-check.sh: $receipt already exists; choose a new receipt path" >&2; exit 64
fi

if [ -n "$library" ]; then
  marker="$library/$marker_name"
  if [ -L "$library" ]; then
    echo "background-check.sh: $library is a link; not launching" >&2; exit 64
  elif mkdir "$library" 2>/dev/null; then
    # mkdir without -p fails on anything already there, a link included, so only a new folder is marked.
    # The marker holds the folder's physical path, so a moved or linked copy no longer matches it.
    (cd -P "$library" && pwd) > "$marker"
  elif [ ! -f "$marker" ] || [ -L "$marker" ] || [ "$(cat "$marker")" != "$(cd -P "$library" && pwd)" ]; then
    echo "background-check.sh: $library is not a scratch library this script made there; not launching" >&2; exit 64
  fi
  # Run apart from the test so a scan that fails part way is refused, not read as finding nothing.
  if ! odd="$(find "$library" \( -type l -o \( -type f -links +1 \) \) -print)"; then
    echo "background-check.sh: could not scan all of $library; not launching" >&2; exit 64
  fi
  if [ -n "$odd" ]; then
    echo "background-check.sh: $library holds a link or a hard-linked file; not launching" >&2; exit 64
  fi
  # The verified physical path, so the app cannot read a different spelling of it.
  library="$(cd -P "$library" && pwd)"
fi

run="$(mktemp -d "${TMPDIR:-/tmp}/loon-check.XXXXXX")"
# A UUID, not the run folder's name: identifiers compare without case, and the mktemp suffix does not.
id="io.github.picturesuo.loon.check-$(uuidgen | tr 'A-Z' 'a-z')"
real=("$HOME/Library/WebKit/$id" "$HOME/Library/HTTPStorages/$id" "$HOME/Library/Caches/$id")
launched=false
proxy_pid=""
audit=false
cleanup() {
  if [ -n "$proxy_pid" ]; then kill "$proxy_pid" 2>/dev/null || true; wait "$proxy_pid" 2>/dev/null || true; fi
  # State under the real home is this run's only after it checked none existed and launched.
  if $launched; then
    defaults delete "$id" >/dev/null 2>&1 || true
    rm -rf "${real[@]}"
  fi
  rm -rf "$run"
}
trap cleanup EXIT

ditto "$app" "$run/Loon.app"
plist="$run/Loon.app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $id" "$plist"
if [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist")" != "$id" ]; then
  echo "background-check.sh: the copy's identifier is not $id; not launching" >&2; exit 70
fi
for key in CFBundleURLTypes CFBundleDocumentTypes UTExportedTypeDeclarations LoonUpdatesEnabled SUFeedURL; do
  /usr/libexec/PlistBuddy -c "Delete :$key" "$plist" 2>/dev/null || true
  if /usr/libexec/PlistBuddy -c "Print :$key" "$plist" >/dev/null 2>&1; then
    echo "background-check.sh: the copy still claims $key; not launching" >&2; exit 70
  fi
done
codesign --force --sign - "$run/Loon.app" 2>/dev/null
codesign --verify --strict "$run/Loon.app"
# Read whole before matching: under pipefail, grep -q quitting early can fail codesign with SIGPIPE.
signature="$(codesign --display --verbose=2 "$run/Loon.app" 2>&1)"
if ! grep -qxF "Identifier=$id" <<<"$signature"; then
  echo "background-check.sh: the copy is not signed as $id; not launching" >&2; exit 70
fi
for path in "${real[@]}"; do
  if [ -e "$path" ]; then echo "background-check.sh: $path already exists; not launching" >&2; exit 70; fi
done
if defaults read "$id" >/dev/null 2>&1; then
  echo "background-check.sh: defaults for $id already exist; not launching" >&2; exit 70
fi

mkdir -p "$run/home" "$run/tmp" "$run/downloads" "$(dirname "$receipt")"
proxy_arguments=()
if [ ${#allow[@]} -gt 0 ]; then
  python3 -I "$here/check-proxy.py" "${allow[@]}" ${resolve[@]+"${resolve[@]}"} \
    --log "$run/requests.log" --port-file "$run/proxy.port" &
  proxy_pid=$!
  audit=true
  for _ in $(seq 50); do [ -f "$run/proxy.port" ] && break; sleep 0.1; done
  if [ ! -f "$run/proxy.port" ]; then echo "background-check.sh: the proxy did not start; not launching" >&2; exit 70; fi
  proxy_arguments=(--check-proxy "$(cat "$run/proxy.port")")
  if $stop_proxy_first; then
    # For checking that with the proxy gone the check's requests fail and none reaches its servers.
    kill "$proxy_pid"; wait "$proxy_pid" 2>/dev/null || true
    # Reaped: cleanup must not signal a number the system may since have given another process.
    proxy_pid=""
    echo "background-check.sh: proxy stopped before launch, as --stop-proxy-first asked" >&2
  fi
fi

data="${library:-$run/library}"
launched=true
set +e
# Written inside the run folder, so the receipt read afterwards is this run's own.
CFFIXED_USER_HOME="$run/home" TMPDIR="$run/tmp/" "$run/Loon.app/Contents/MacOS/Loon" \
  --background-check "$run/receipt.json" --data-dir "$data" --downloads-dir "$run/downloads" \
  ${proxy_arguments[@]+"${proxy_arguments[@]}"} "$@"
status=$?
set -e

failed=""
echo "background-check.sh: identifier $id" >&2
# The checked profile's own store, by the identifier the receipt names, sampled before cleanup.
profile=""
if [ -f "$run/receipt.json" ]; then
  profile="$(plutil -extract profileIdentifier raw -o - "$run/receipt.json" 2>/dev/null || true)"
  # O_EXCL creates only a new entry and never opens one that appeared during the run, a FIFO included.
  if ! python3 -I -c 'import os, sys
fd = os.open(sys.argv[2], os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644)
with os.fdopen(fd, "wb") as out, open(sys.argv[1], "rb") as source: out.write(source.read())' \
      "$run/receipt.json" "$receipt" 2>/dev/null; then
    echo "background-check.sh: could not write $receipt without replacing something there" >&2
    failed="the receipt could not be published"
  fi
fi
stores="$run/home/Library/WebKit/$id/WebsiteDataStore"
lower="$(tr 'A-Z' 'a-z' <<<"$profile")"; upper="$(tr 'a-z' 'A-Z' <<<"$profile")"
if [[ "$profile" =~ ^[0-9A-Fa-f-]{36}$ ]] && { [ -d "$stores/$upper" ] || [ -d "$stores/$lower" ]; }; then
  echo "background-check.sh: checked profile $profile: its website data store is in the run's home" >&2
else
  # A run that opens no page may never create the store; only --expect-store makes that a failure.
  echo "background-check.sh: checked profile ${profile:-(no receipt from this run)}: no website data store in the run's home" >&2
  if $expect_store; then failed="the checked profile's store is not in the run's home"; fi
fi
leaked=()
for path in "${real[@]}"; do if [ -e "$path" ]; then leaked+=("$path"); fi; done
if [ ${#leaked[@]} -gt 0 ]; then
  echo "background-check.sh: website data under the real home: ${leaked[*]}" >&2
  failed="the copy wrote under the real home"
else
  echo "background-check.sh: website data under the real home: none" >&2
fi
if $audit; then
  tally() { grep "^$1 " "$run/requests.log" | sort | uniq -c | sed 's/^ *//' | tr '\n' ';' || true; }
  echo "background-check.sh: requests through the proxy: tunnels: $(tally tunnel) failed: $(tally failed) refused: $(tally refused)" >&2
  # Each page the check opened must have reached its own endpoint through an opened tunnel; otherwise
  # nothing shows the app's traffic went through the proxy at all.
  for endpoint in "${pages[@]}"; do
    if ! grep -qxF "tunnel $endpoint" "$run/requests.log"; then failed="no tunnel reached $endpoint"; fi
  done
fi
if [ -n "$failed" ]; then
  echo "background-check.sh: check exit $status; failing with 70 because $failed" >&2
  exit 70
fi
echo "background-check.sh: check exit $status" >&2
exit "$status"
