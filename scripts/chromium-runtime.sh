#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Puts what Chromium profiles run on into one folder: Chromium Embedded Framework.framework and the five
# Loon Helper apps Chromium starts its processes from, signed ad hoc with the hardened runtime.
#
#   scripts/chromium-runtime.sh HELPER_BINARY DESTINATION
#
# HELPER_BINARY is the LoonHelper product of the macOS package; DESTINATION is Loon.app's Contents/Frameworks,
# or any folder for tests (LOON_CHROMIUM_RUNTIME). Runs scripts/fetch-cef.sh for the framework. The
# distribution's framework is flat; it is copied in the versioned layout codesign needs for a framework
# inside an app. Each helper carries the entitlements Chromium documents for its kind of process.
set -euo pipefail

if [ $# -ne 2 ]; then sed -n '7,15p' "$0" >&2; exit 64; fi
helper_binary="$1"
destination="$2"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
dist="$("$root/scripts/fetch-cef.sh" --print-path)"
source_framework="$dist/Release/Chromium Embedded Framework.framework"
name="Chromium Embedded Framework"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

mkdir -p "$destination"
framework="$destination/$name.framework"
rm -rf "$framework"
mkdir -p "$framework/Versions/A"
# -c clones the files on APFS instead of copying their bytes.
cp -cR "$source_framework/$name" "$source_framework/Libraries" "$framework/Versions/A/"
# Of the locales only English: Loon sets no CefSettings.locale, so Chromium runs in en-US whatever the
# system language and reads its strings from en.lproj; the other locales, about 52 MB, are never opened.
mkdir "$framework/Versions/A/Resources"
for item in "$source_framework/Resources/"*; do
  case "${item##*/}" in
    en.lproj|en_*.lproj) ;;
    *.lproj) continue ;;
  esac
  cp -cR "$item" "$framework/Versions/A/Resources/"
done
ln -s A "$framework/Versions/Current"
for item in "$name" Libraries Resources; do ln -s "Versions/Current/$item" "$framework/$item"; done
for library in "$framework/Versions/A/Libraries/"*.dylib; do
  codesign --force --sign - --timestamp=none "$library"
done
codesign --force --sign - --timestamp=none "$framework"

# Entitlements by process kind, as Chromium's own Mac build gives them: script engines need JIT memory, and
# the plugin process loads code that is not Loon's. Every helper also loads the framework, which the
# hardened runtime's library validation refuses between ad hoc signatures: they carry no Team ID to match.
entitlements() {
  local file="$work/$1.entitlements"
  shift
  {
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
    echo '<plist version="1.0"><dict>'
    for key in "$@"; do echo "<key>$key</key><true/>"; done
    echo '</dict></plist>'
  } > "$file"
  echo "$file"
}
jit=com.apple.security.cs.allow-jit
unsigned=com.apple.security.cs.allow-unsigned-executable-memory
foreign=com.apple.security.cs.disable-library-validation

# Chromium finds the other helpers by the base helper's name plus " (Kind)", next to it.
for kind in "" GPU Renderer Plugin Alerts; do
  case "$kind" in
    "") app_name="Loon Helper"; suffix="" ;;
    *) app_name="Loon Helper ($kind)"; suffix=".$(echo "$kind" | tr '[:upper:]' '[:lower:]')" ;;
  esac
  case "$kind" in
    ""|GPU|Renderer) keys=("$jit" "$foreign") ;;
    Plugin) keys=("$jit" "$unsigned" "$foreign") ;;
    Alerts) keys=("$foreign") ;;
  esac
  app="$destination/$app_name.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS"
  cp "$helper_binary" "$app/Contents/MacOS/$app_name"
  cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleDisplayName</key><string>$app_name</string>
	<key>CFBundleExecutable</key><string>$app_name</string>
	<key>CFBundleIdentifier</key><string>io.github.picturesuo.loon.helper$suffix</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleName</key><string>$app_name</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>0.1.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>LSEnvironment</key><dict><key>MallocNanoZone</key><string>0</string></dict>
	<key>LSFileQuarantineEnabled</key><true/>
	<key>LSMinimumSystemVersion</key><string>15.4</string>
	<key>LSUIElement</key><string>1</string>
	<key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict>
</plist>
EOF
  printf 'APPL????' > "$app/Contents/PkgInfo"
  codesign --force --sign - --options runtime --timestamp=none \
    --entitlements "$(entitlements "helper$suffix" ${keys[@]+"${keys[@]}"})" "$app"
done
