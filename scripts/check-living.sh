#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Checks that the living web app and Loon share nothing on disk and run side by side.
#
#   scripts/check-living.sh LIVING_APP LOON_APP
#
# Both run hidden, as throwaway copies with identifiers of their own, in one made-up home that also holds stand-ins
# for Loon's data under its current and earlier names. The living app runs in a sandbox that kills it the moment it
# opens any of those, or the real Loon's folders. The check then compares every file and preference that is not the
# living app's with what was there before. It needs python3 and touches no real library.
set -euo pipefail

if [ $# -ne 2 ]; then sed -n '7,15p' "$0" >&2; exit 64; fi
# Two steps, so a failed mktemp ends the script instead of naming the current folder, which cleanup would delete.
made="$(mktemp -d "${TMPDIR:-/tmp}/living-check.XXXXXX")"
run="$(cd "$made" && pwd -P)"
uuid="$(uuidgen | tr 'A-Z' 'a-z')"
living="io.github.picturesuo.loon-living.check-$uuid"
loon="io.github.picturesuo.loon.check-$uuid"
home="$run/home"; library="$home/Library"
pids=()
cleanup() {
  for pid in ${pids[@]+"${pids[@]}"}; do kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; done
  for id in "$living" "$loon"; do
    defaults delete "$id" >/dev/null 2>&1 || true
    rm -rf "$HOME/Library/WebKit/$id" "$HOME/Library/HTTPStorages/$id" "$HOME/Library/Caches/$id"
  done
  rm -rf "$made"
}
trap cleanup EXIT
fail() { echo "check-living.sh: FAILED: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

# A copy of an app under another identifier that claims no links, files or updates.
copy() {
  ditto "$1" "$2"
  plutil -replace CFBundleIdentifier -string "$3" "$2/Contents/Info.plist"
  for key in CFBundleURLTypes CFBundleDocumentTypes UTExportedTypeDeclarations SUFeedURL; do
    plutil -remove "$key" "$2/Contents/Info.plist" >/dev/null 2>&1 || true
  done
  codesign --force --sign - "$2" 2>/dev/null
}
for key in CFBundleURLTypes CFBundleDocumentTypes; do
  if plutil -extract "$key" xml1 -o - "$1/Contents/Info.plist" >/dev/null 2>&1; then fail "the living app claims $key"; fi
done
pass "the living app claims no web links or documents, so macOS cannot offer it as the default browser"
mkdir -p "$home" "$run/tmp" "$run/downloads"
copy "$1" "$run/Living.app" "$living"
copy "$2" "$run/Loon.app" "$loon"

cat > "$run/server.py" <<'PY'
import http.server, sys
class Pages(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        if self.path == "/signin": self.send_header("Set-Cookie", "user=ana; Max-Age=86400; Path=/")
        self.end_headers()
        self.wfile.write(b"<title>Page</title>Hello")
        print(self.path, self.headers.get("Cookie", "none"), flush=True)
    def log_message(self, *_): pass
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Pages)
open(sys.argv[1], "w").write(str(server.server_port))
server.serve_forever()
PY
python3 -I "$run/server.py" "$run/port" > "$run/requests" & pids+=($!)
for _ in $(seq 100); do [ -s "$run/port" ] && break; sleep 0.1; done
site="http://127.0.0.1:$(cat "$run/port")"

start_loon() {
  CFFIXED_USER_HOME="$home" TMPDIR="$run/tmp/" "$run/Loon.app/Contents/MacOS/Loon" --background-check "$1" \
    --data-dir "$library/Application Support/Loon" --downloads-dir "$run/downloads" "$site/$2" > "$1.log" 2>&1 \
    || fail "Loon did not open /$2: $(tail -3 "$1.log") $(cat "$1" 2>/dev/null)"
}
start_loon "$run/loon-1.json" loon-first

# Stand-ins under the names Loon moves data from, and in its own identifier's folders.
for name in Loom Crest CRS; do
  mkdir -p "$library/Application Support/$name"
  echo "$name" > "$library/Application Support/$name/$(tr 'A-Z' 'a-z' <<<"$name").sqlite"
done
for name in io.github.picturesuo.loon io.github.picturesuo.crs; do
  for kind in WebKit HTTPStorages Caches; do mkdir -p "$library/$kind/$name"; echo "$name" > "$library/$kind/$name/kept"; done
done

rules='(version 1)(allow default)'
guard() { rules+="(deny file* (with send-signal SIGKILL) (subpath \"$1\"))"; }
for base in "$library" "$(cd "$HOME" && pwd -P)/Library"; do
  for name in Loon Loom Crest CRS; do guard "$base/Application Support/$name"; done
  for kind in WebKit HTTPStorages Caches; do
    for name in io.github.picturesuo.loon io.github.picturesuo.crs "$loon"; do guard "$base/$kind/$name"; done
  done
done
if sandbox-exec -p "$rules" /bin/ls "$library/Application Support/Loon" >/dev/null 2>&1; then fail "the sandbox lets Loon's folder be read"; fi

# Every file in the home but the living app's own (name, size, time of change, inode, contents), and Loon's preferences.
snapshot() {
  (cd "$home" && find . -path "*/$living*" -prune -o -type f -exec stat -f '%N %z %m %i' {} + | sort
   cd "$home" && find . -path "*/$living*" -prune -o -type f -exec shasum -a 256 {} + | sort -k 2) > "$1"
  defaults export "$loon" - > "$1.defaults" 2>/dev/null || true
}
start_living() {
  CFFIXED_USER_HOME="$home" TMPDIR="$run/tmp/" sandbox-exec -p "$rules" "$run/Living.app/Contents/MacOS/LoonLiving" "$site/$1" \
    >> "$run/living.log" 2>&1 &
  living_pid=$!; pids+=("$living_pid")
  for _ in $(seq 150); do
    if grep -q "^/$1 " "$run/requests"; then return; fi
    kill -0 "$living_pid" 2>/dev/null || fail "the living app ended before it opened /$1: $(tail -3 "$run/living.log")"
    sleep 0.2
  done
  fail "the living app never opened /$1"
}

snapshot "$run/before"
start_living signin
# WebKit writes a cookie to disk a little after the page sets it.
sleep 6
kill "$living_pid" 2>/dev/null || fail "the living app was stopped: $(tail -3 "$run/living.log")"
wait "$living_pid" 2>/dev/null || true
snapshot "$run/after"
for part in "" .defaults; do diff "$run/before$part" "$run/after$part" || fail "something of Loon's changed"; done
pass "$(($(wc -l < "$run/before") / 2)) files and Loon's preferences are the same after the living app ran"
[ -f "$library/Application Support/$living/library.sqlite" ] || fail "the living app has no library of its own"
[ -d "$library/WebKit/$living/WebsiteDataStore" ] || fail "the living app has no WebKit data of its own"
pass "the living app keeps its library and WebKit data under its own identifier"

start_living whoami
grep -q "^/whoami user=ana" "$run/requests" || fail "the sign-in was not kept: $(grep whoami "$run/requests")"
pass "the living app is still signed in after a restart"
# Loon refuses to choose between libraries under several of its names.
rm -rf "$library/Application Support/Loom" "$library/Application Support/Crest" "$library/Application Support/CRS"
start_loon "$run/loon-2.json" loon-second
kill -0 "$living_pid" 2>/dev/null || fail "the living app was stopped while Loon ran"
grep -q "^/loon-second none" "$run/requests" || fail "Loon was sent the living app's sign-in"
pass "Loon opened a page beside the running living app, without its sign-in"
for id in "$living" "$loon"; do
  for kind in WebKit HTTPStorages Caches; do [ ! -e "$HOME/Library/$kind/$id" ] || fail "data in the real home"; done
done
pass "nothing was written to the real home"
