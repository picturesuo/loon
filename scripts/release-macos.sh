#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Makes a Loon release: a signed app, a disk image, a ZIP, checksums, symbols and notes.
#
#   scripts/release-macos.sh [--app PATH/Loon.app] [--out DIR] [--previous RELEASE.json] [--same-notes] [--new-signer]
#
# Without --app it refuses a work tree with uncommitted or untracked changes, then builds with
# scripts/build-macos.sh into macOS/.build/release. --app releases a Loon.app built already, with its
# Loon.app.dSYM beside it, from a work tree in any state. The release goes to DIR, which must not exist
# yet (default macOS/.build/releases/Loon-VERSION-BUILD): Loon.app, Loon-VERSION-BUILD.dmg (Loon.app and
# an Applications link), Loon-VERSION-BUILD.zip, Loon-VERSION-BUILD.dSYM.zip, release-notes.md (from
# ReleaseNotes.json), release.json (version, build, commit, notes id, signer and SHA-256 sums), loon.rb (the
# Homebrew cask for this release) and SHA256SUMS.
#
# The released copy's CFBundleVersion is LOON_BUILD_NUMBER, or `git rev-list --count HEAD` when that is
# unset (a shallow clone then is refused), and must be above the previous release's; LoonSourceCommit
# names the commit (-dirty when the work tree was not clean). The previous release is --previous, or else
# the release.json with the highest build in the folders beside DIR. Its notes id must differ from
# ReleaseNotes.json's unless --same-notes is given.
#
# Code is signed inside out, never with --deep: ad hoc, or with LOON_SIGN_IDENTITY (a Developer ID or the
# self-made "Loon Release Signing" certificate) and a secure timestamp. A signed release records Loon.app's
# designated requirement, which macOS keys camera, microphone and folder permissions to; one that differs
# from the previous release's is refused unless --new-signer is given. LOON_NOTARY_PROFILE (a
# `notarytool store-credentials` profile) notarizes and staples the disk image and the app, and needs
# LOON_SIGN_IDENTITY; without it the release is not notarized. loon.rb downloads the disk image from
# LOON_RELEASE_REPOSITORY's (default picturesuo/loon) GitHub release tagged vVERSION. Needs Xcode and python3.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
package="$root/macOS"
app_in=""
out=""
previous=""
same_notes=false
new_signer=false

say() { echo "release-macos.sh: $*" >&2; }
die() { local status="$1"; shift; say "$*"; exit "$status"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --app|--out|--previous)
      [ $# -ge 2 ] || die 64 "$1 needs a path"
      case "$1" in --app) app_in="$2" ;; --out) out="$2" ;; --previous) previous="$2" ;; esac
      shift ;;
    --same-notes) same_notes=true ;;
    --new-signer) new_signer=true ;;
    -h|--help) sed -n '7,31p' "$0"; exit 0 ;;
    *) die 64 "unknown argument $1" ;;
  esac
  shift
done

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
python3 -I -c '' 2>/dev/null || die 69 "needs python3 on PATH"
repository="${LOON_RELEASE_REPOSITORY:-picturesuo/loon}"
case "$repository" in
  */*/*|/*|*/|*[!A-Za-z0-9._/-]*) die 64 "LOON_RELEASE_REPOSITORY must be a GitHub OWNER/NAME, not '$repository'" ;;
  */*) ;;
  *) die 64 "LOON_RELEASE_REPOSITORY must be a GitHub OWNER/NAME, not '$repository'" ;;
esac

# Reads ReleaseNotes.json as the app does (id, title and body must not be blank), refuses a body too long for
# What's New, finds the newest earlier release record, and writes release-notes.md and release.json.
IFS= read -r -d '' release_py <<'PY' || true
import hashlib, json, os, re, sys

def fail(message):
    sys.stderr.write("release-macos.sh: " + message + "\n")
    sys.exit(65)

def load_notes(path):
    try:
        with open(path, encoding="utf-8") as f:
            notes = json.load(f)
    except (OSError, ValueError) as error:
        fail(f"cannot read the release notes {path}: {error}")
    if not isinstance(notes, dict) or not all(isinstance(notes.get(key), str) and notes[key].strip() for key in ("id", "title", "body")):
        fail(f"{path} needs an id, a title and a body that are not blank")
    # What's New shows the whole body at once, and a longer one does not fit on a small screen.
    if len(notes["body"]) > 1000:
        fail(f"{path} has a body of {len(notes['body'])} characters; What's New has room for 1000, so cut it")
    return notes

def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()

# The Homebrew cask for a third-party tap. Homebrew marks every cask download as quarantined, so an app
# that is not notarized has the mark removed after it is moved to Applications; must_succeed is false so a
# failed removal leaves only macOS's Open Anyway question, not a failed install.
def write_cask(folder, version, build, minimum, architectures, repository, image, image_sha256, notarized, bundle):
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", minimum):
        fail(f"invalid LSMinimumSystemVersion {minimum}")
    major = int(minimum.split(".")[0])
    codenames = {15: ":sequoia", 26: ":tahoe"}
    if major not in codenames:
        fail(f"no Homebrew macOS name for LSMinimumSystemVersion {minimum}")
    if image != f"Loon-{version}-{build}.dmg":
        fail(f"the cask expects the disk image Loon-{version}-{build}.dmg, not {image}")
    lines = [
        'cask "loon" do',
        f'  version "{version},{build}"',
        f'  sha256 "{image_sha256}"',
        "",
        f'  url "https://github.com/{repository}/releases/download/v#{{version.csv.first}}/Loon-#{{version.csv.first}}-#{{version.csv.second}}.dmg"',
        '  name "Loon"',
        '  desc "Browser with spaces, a sidebar and Arc import"',
        f'  homepage "https://github.com/{repository}"',
        "",
        "  auto_updates true",
        "",
        "  livecheck do",
        "    skip \"Updated by Loon's release script\"",
        "  end",
        "",
    ]
    if architectures == ["arm64"]:
        lines.append("  depends_on arch: :arm64")
    # Homebrew checks only the major release in depends_on. Check the full version before copying the app.
    lines += [
        f"  depends_on macos: {codenames[major]}",
        "",
        "  preflight_steps do",
        f'    if ::MacOS.full_version < "{minimum}"',
        f'      run "/bin/sh", args: ["-c", "echo Loon requires macOS {minimum} or later. >&2; exit 1"]',
        "    end",
        "  end",
        "",
        '  app "Loon.app"',
        "",
    ]
    if not notarized:
        lines += [
            "  postflight_steps do",
            '    run "/usr/bin/xattr", args: ["-d", "com.apple.quarantine", "{{appdir}}/Loon.app"], must_succeed: false',
            "  end",
            "",
        ]
    lines += [
        f'  uninstall quit: "{bundle}"',
        "",
        "  zap trash: [",
        '    "~/Library/Application Support/Loon",',
        f'    "~/Library/Caches/{bundle}",',
        f'    "~/Library/HTTPStorages/{bundle}",',
        f'    "~/Library/Preferences/{bundle}.plist",',
        f'    "~/Library/Saved Application State/{bundle}.savedState",',
        f'    "~/Library/WebKit/{bundle}",',
        "  ]",
        "",
        f'  caveats "Loon requires macOS {minimum} or later."',
        "end",
    ]
    with open(os.path.join(folder, "loon.rb"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")

command, arguments = sys.argv[1], sys.argv[2:]
if command == "notes-id":
    print(load_notes(arguments[0])["id"])
elif command == "previous":
    newest = None
    for path in arguments:
        try:
            with open(path, encoding="utf-8") as f:
                record = json.load(f)
            build, notes_id = int(record["build"]), str(record["notesId"])
            signer = record.get("designatedRequirement") or ""
        except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
            fail(f"cannot read the earlier release record {path}: {error}")
        if newest is None or build > newest[0]:
            newest = (build, notes_id, path, signer)
    if newest:
        print("\n".join(str(value) for value in newest))
elif command == "appcast":
    import email.utils
    import xml.etree.ElementTree as xml

    notes_path, folder, version, build, minimum, repository, archive, signature = arguments
    notes = load_notes(notes_path)
    rss = xml.Element("rss", {"version": "2.0", "xmlns:sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"})
    channel = xml.SubElement(rss, "channel")
    xml.SubElement(channel, "title").text = "Loon"
    item = xml.SubElement(channel, "item")
    xml.SubElement(item, "title").text = f"Loon {version} ({build})"
    xml.SubElement(item, "pubDate").text = email.utils.formatdate(usegmt=True)
    xml.SubElement(item, "sparkle:version").text = build
    xml.SubElement(item, "sparkle:shortVersionString").text = version
    xml.SubElement(item, "sparkle:minimumSystemVersion").text = minimum
    xml.SubElement(item, "description", {"sparkle:format": "plain-text"}).text = notes["title"] + "\n\n" + notes["body"]
    xml.SubElement(item, "enclosure", {
        "url": f"https://github.com/{repository}/releases/download/v{version}/{archive}",
        "type": "application/octet-stream", "length": str(os.path.getsize(os.path.join(folder, archive))),
        "sparkle:edSignature": signature,
    })
    xml.ElementTree(rss).write(os.path.join(folder, "appcast.xml"), encoding="utf-8", xml_declaration=True)
elif command == "write":
    notes_path, folder, version, build, commit, minimum, archs, ad_hoc, notarized, signer, repository, bundle, image, *files = arguments
    notes = load_notes(notes_path)
    architectures = sorted(set(archs.split()))
    requirement = f"Requires macOS {minimum} or later"
    if architectures == ["arm64"]:
        requirement += " on a Mac with Apple silicon"
    elif architectures == ["x86_64"]:
        requirement += " on a Mac with an Intel processor"
    with open(os.path.join(folder, "release-notes.md"), "w", encoding="utf-8") as f:
        f.write(f"# Loon {version} ({build})\n\n## {notes['title'].strip()}\n\n{notes['body'].strip()}\n\n{requirement}.\n")
    record = {
        "version": version,
        "build": int(build),
        "commit": commit,
        "notesId": notes["id"],
        "minimumSystemVersion": minimum,
        "architectures": architectures,
        "adHocSigned": ad_hoc == "1",
        "notarized": notarized == "1",
        "designatedRequirement": signer or None,
        "sha256": {name: sha256(os.path.join(folder, name)) for name in files + ["release-notes.md"]},
    }
    with open(os.path.join(folder, "release.json"), "w", encoding="utf-8") as f:
        json.dump(record, f, indent=2, ensure_ascii=False)
        f.write("\n")
    write_cask(folder, version, build, minimum, architectures, repository, image, record["sha256"][image], notarized == "1", bundle)
else:
    fail(f"unknown helper command {command}")
PY
release_helper() { python3 -I -c "$release_py" "$@"; }

# The commit, and whether the work tree matches it.
git -C "$root" rev-parse --verify -q HEAD >/dev/null || die 65 "needs a git checkout with a commit to name the release's source"
changes="$(git -C "$root" status --porcelain=v1 --untracked-files=normal)"
if [ -n "$changes" ] && [ -z "$app_in" ]; then
  die 65 "the work tree has changes a build would include; commit or remove them, or name a built app with --app:
$changes"
fi
commit="$(git -C "$root" rev-parse HEAD)"
if [ -n "$changes" ]; then
  commit="$commit-dirty"
  say "the work tree has changes; the release names its source $commit"
fi

# A shallow clone counts only the commits it fetched, so its count would number the release too low.
if [ -z "${LOON_BUILD_NUMBER:-}" ] && [ "$(git -C "$root" rev-parse --is-shallow-repository)" = true ]; then
  die 65 "this clone is shallow, so its commit count is not the build number; fetch the whole history with git fetch --unshallow, or set LOON_BUILD_NUMBER"
fi
build="${LOON_BUILD_NUMBER:-$(git -C "$root" rev-list --count HEAD)}"
case "$build" in
  ''|0*|*[!0-9]*) die 64 "the build number must be a whole number above 0, not '$build' (LOON_BUILD_NUMBER)" ;;
esac

if [ -n "$app_in" ]; then
  [ "$(basename "$app_in")" = Loon.app ] && [ -f "$app_in/Contents/Info.plist" ] || die 66 "--app must name a built Loon.app"
  app_in="$(cd "$app_in" && pwd)"
  info="$app_in/Contents/Info.plist"
  notes="$app_in/Contents/Resources/ReleaseNotes.json"
else
  info="$package/App/Info.plist"
  notes="$package/App/ReleaseNotes.json"
fi
[ -f "$notes" ] || die 66 "no release notes at $notes"
notes_id="$(release_helper notes-id "$notes")"
version="$(plutil -extract CFBundleShortVersionString raw -o - "$info")"
name="Loon-$version-$build"

if [ -z "$out" ]; then out="$package/.build/releases/$name"; fi
[ ! -e "$out" ] && [ ! -L "$out" ] || die 73 "$out already exists; remove it or choose another --out"
mkdir -p "$(dirname "$out")"
out="$(cd "$(dirname "$out")" && pwd)/$(basename "$out")"

# The previous release: its build must be lower and, unless --same-notes, its notes another set.
if [ -n "$previous" ]; then
  [ -f "$previous" ] || die 66 "--previous names no file: $previous"
  records=("$previous")
else
  records=()
  for record in "$(dirname "$out")"/*/release.json; do
    if [ -f "$record" ]; then records+=("$record"); fi
  done
fi
if [ ${#records[@]} -gt 0 ]; then
  newest="$(release_helper previous "${records[@]}")"
  previous_build="$(sed -n 1p <<< "$newest")"
  previous_notes="$(sed -n 2p <<< "$newest")"
  previous_path="$(sed -n 3p <<< "$newest")"
  previous_signer="$(sed -n 4p <<< "$newest")"
  if [ "$build" -le "$previous_build" ]; then
    die 65 "build $build is not above build $previous_build of the previous release ($previous_path); set LOON_BUILD_NUMBER"
  fi
  if [ "$notes_id" = "$previous_notes" ] && [ "$same_notes" = false ]; then
    die 65 "ReleaseNotes.json's id '$notes_id' is the previous release's ($previous_path): change its id and notes for this release, or pass --same-notes to ship the same notes again"
  fi
else
  say "no earlier release.json beside $out; not comparing build or notes with a previous release"
fi

previous_signer="${previous_signer:-}"
identity="${LOON_SIGN_IDENTITY:-}"
if [ -n "${LOON_NOTARY_PROFILE:-}" ] && [ -z "$identity" ]; then
  die 64 "LOON_NOTARY_PROFILE is set without LOON_SIGN_IDENTITY; Apple's notary service rejects ad hoc signatures, so set both or neither"
fi
if [ -n "$identity" ]; then
  sign=(--force --sign "$identity" --timestamp)
else
  sign=(--force --sign - --timestamp=none)
  say "signing ad hoc: LOON_SIGN_IDENTITY is unset, so this release is not Developer ID signed"
  if [ -n "$previous_signer" ] && [ "$new_signer" = false ]; then
    die 65 "the previous release ($previous_path) was signed with a certificate and this one would be ad hoc, so macOS would ask everyone to grant camera, microphone and folder access again; set LOON_SIGN_IDENTITY to the previous release's certificate, or pass --new-signer if the change is meant"
  fi
fi

if [ -z "$app_in" ]; then
  "$root/scripts/build-macos.sh" --output "$package/.build/release" >&2
  app_in="$package/.build/release/Loon.app"
fi
[ -d "$app_in.dSYM" ] || die 66 "no Loon.app.dSYM beside $app_in; the release keeps the symbols of the build it ships"

stage="$(mktemp -d "$(dirname "$out")/.$(basename "$out").partial.XXXXXX")"
chmod 755 "$stage"
work="$(mktemp -d "${TMPDIR:-/tmp}/loon-release.XXXXXX")"
mount="$work/mount"
attached=false
finished=false
cleanup() {
  if [ "$attached" = true ]; then hdiutil detach -quiet "$mount" || hdiutil detach -quiet -force "$mount" || true; fi
  rm -rf "$work"
  if [ "$finished" = false ]; then rm -rf "$stage"; fi
}
trap cleanup EXIT

app="$stage/Loon.app"
dmg="$stage/$name.dmg"
ditto "$app_in" "$app"
plutil -replace CFBundleVersion -string "$build" "$app/Contents/Info.plist"
plutil -replace LoonSourceCommit -string "$commit" "$app/Contents/Info.plist"
updates=false
if [ -n "$identity" ] && [ -d "$app/Contents/Frameworks/Sparkle.framework" ]; then
  updates=true
  tools="$package/.build/artifacts/sparkle/Sparkle/bin"
  [ -x "$tools/generate_keys" ] && [ -x "$tools/sign_update" ] ||
    die 66 "missing Sparkle signing tools; build Loon in this checkout to fetch the pinned SwiftPM artifact"
  public_key="$("$tools/generate_keys" --account loon-release -p)"
  [ -n "$public_key" ] && [ "$public_key" = "$(plutil -extract SUPublicEDKey raw -o - "$app/Contents/Info.plist")" ] ||
    die 65 "the Sparkle signing key does not match Loon's update key"
  plutil -replace SUFeedURL -string "https://github.com/$repository/releases/latest/download/appcast.xml" "$app/Contents/Info.plist"
elif [ "$identity" = "Loon Release Signing" ]; then
  die 65 "Loon releases require Sparkle.framework; rebuild the app"
fi
plutil -replace LoonUpdatesEnabled -bool "$updates" "$app/Contents/Info.plist"
# The symbols are copied out now: the next scripts/build-macos.sh run deletes the dSYM beside the app.
ditto -c -k --keepParent "$app_in.dSYM" "$stage/$name.dSYM.zip"

# codesign, without its line for each signature it replaces.
sign_code() {
  local output
  if ! output="$(codesign "$@" 2>&1)"; then printf '%s\n' "$output" >&2; return 1; fi
  printf '%s\n' "$output" | grep -v ': replacing existing signature$' >&2 || true
}

# Mach-O by its first bytes. Java class files share the universal binary's magic; there the next word
# is the architecture count, which stays below the lowest class file version (45).
is_macho() {
  local head
  head="$(LC_ALL=C od -An -N8 -tx1 "$1" 2>/dev/null | tr -d ' \n')"
  [ ${#head} -eq 16 ] || return 1
  case "$head" in
    cffaedfe*|cefaedfe*|feedfacf*|feedface*) return 0 ;;
    cafebabe*|cafebabf*) [ $((16#${head:8:8})) -lt 45 ] ;;
    *) return 1 ;;
  esac
}

# Nested code, found wherever it sits in the folders macOS keeps code in, so a framework or helper app
# added later is signed without naming it here. A bundle's main executable is signed with its bundle.
# Code anywhere else (Contents/Resources) is left unsigned, and the check after signing refuses it.
executable="$app/Contents/MacOS/$(plutil -extract CFBundleExecutable raw -o - "$app/Contents/Info.plist")"
mains="$executable"
bundles=""
files=""
for folder in MacOS Frameworks SharedFrameworks PlugIns XPCServices Helpers Library; do
  [ -d "$app/Contents/$folder" ] || continue
  while IFS= read -r bundle; do
    bundles="$bundles$bundle"$'\n'
    case "$bundle" in
      *.framework)
        base="$(basename "$bundle" .framework)"
        mains="$mains"$'\n'"$bundle/$base"
        for version_dir in "$bundle"/Versions/*; do
          if [ -d "$version_dir" ] && [ ! -L "$version_dir" ]; then mains="$mains"$'\n'"$version_dir/$base"; fi
        done ;;
      *)
        if bundle_executable="$(plutil -extract CFBundleExecutable raw -o - "$bundle/Contents/Info.plist" 2>/dev/null)"; then
          mains="$mains"$'\n'"$bundle/Contents/MacOS/$bundle_executable"
        fi ;;
    esac
  done < <(find "$app/Contents/$folder" -type d \( -name '*.app' -o -name '*.framework' -o -name '*.appex' \
             -o -name '*.xpc' -o -name '*.bundle' -o -name '*.plugin' -o -name '*.systemextension' \) -print)
  while IFS= read -r file; do
    if ! grep -Fxq -- "$file" <<< "$mains" && is_macho "$file"; then files="$files$file"$'\n'; fi
  done < <(find "$app/Contents/$folder" -type f -print)
done

# Inside out: the deepest path first, so each seal covers signatures that are already final.
nested="$(printf '%s' "$bundles$files" | awk 'NF { print gsub("/", "/") "\t" $0 }' | sort -s -t $'\t' -k1,1nr | cut -f2-)"
while IFS= read -r item; do
  [ -n "$item" ] || continue
  say "signing ${item#"$stage/"}"
  # Each helper keeps the entitlements its build gave it (a renderer's JIT, say); Loon.app's are its own.
  sign_code "${sign[@]}" --options runtime --preserve-metadata=entitlements "$item"
  codesign --verify --strict "$item"
done <<< "$nested"
say "signing Loon.app"
sign_code "${sign[@]}" --options runtime --entitlements "$package/App/Loon.entitlements" "$app"
codesign --verify --strict --deep "$app"

# macOS keys camera, microphone and folder permissions to the designated requirement, which for a
# certificate names it (a self-made one by its hash, a Developer ID by its team). An ad hoc one names this
# build's code hash, so it changes with every build and is not compared.
signer=""
if [ -n "$identity" ]; then
  signer="$(codesign --display -r- "$app" 2>&1 | sed -n 's/^designated => //p')"
  [ -n "$signer" ] || die 65 "codesign named no designated requirement for Loon.app"
  if [ -n "$previous_signer" ] && [ "$signer" != "$previous_signer" ] && [ "$new_signer" = false ]; then
    die 65 "Loon.app's signer is not the previous release's ($previous_path), so macOS would ask everyone to grant camera, microphone and folder access again; sign with the previous release's certificate, or pass --new-signer if the change is meant (as when moving to a Developer ID):
  previous: $previous_signer
  this one: $signer"
  fi
fi

# codesign --verify --deep seals a Mach-O outside the code folders as data and passes it unsigned, and
# a linker's ad hoc signature passes too; neither is this release's signature, so each refuses the release.
unsigned=""
while IFS= read -r file; do
  is_macho "$file" || continue
  if ! details="$(codesign --display --verbose=2 "$file" 2>&1)"; then
    unsigned="$unsigned  ${file#"$app/"}: not signed"$'\n'
  elif grep -q 'linker-signed' <<< "$details"; then
    unsigned="$unsigned  ${file#"$app/"}: only the linker's ad hoc signature"$'\n'
  elif [ -n "$identity" ] && grep -q 'Signature=adhoc' <<< "$details"; then
    unsigned="$unsigned  ${file#"$app/"}: signed ad hoc, not with LOON_SIGN_IDENTITY"$'\n'
  fi
done < <(find "$app" -type f -print)
if [ -n "$unsigned" ]; then
  die 65 "code in Loon.app that this release did not sign (code belongs in Contents/MacOS, Frameworks, SharedFrameworks, PlugIns, XPCServices, Helpers or Library):
$unsigned"
fi

# The symbols must be the shipped executable's: the dSYM's UUIDs, read from the ZIP, match its LC_UUIDs.
mkdir "$work/symbols"
ditto -x -k "$stage/$name.dSYM.zip" "$work/symbols"
shipped_uuids="$(dwarfdump --uuid "$executable" | awk '{ print $2, $3 }' | sort)"
symbol_uuids="$(dwarfdump --uuid "$work/symbols/Loon.app.dSYM" | awk '{ print $2, $3 }' | sort)"
if [ -z "$shipped_uuids" ] || [ "$shipped_uuids" != "$symbol_uuids" ]; then
  die 65 "the dSYM beside $app_in is not the shipped executable's (executable: ${shipped_uuids:-none}; dSYM: ${symbol_uuids:-none})"
fi

# hdiutil create attaches its scratch image with nobrowse itself; the check below attaches the
# finished image read-only and hidden too, so nothing appears in Finder or on the desktop.
mkdir "$work/image"
ditto "$app" "$work/image/Loon.app"
ln -s /Applications "$work/image/Applications"
hdiutil create -quiet -volname Loon -srcfolder "$work/image" -fs HFS+ -format ULFO -o "$dmg"
if [ -n "$identity" ]; then sign_code --sign "$identity" --timestamp "$dmg"; fi
hdiutil verify -quiet "$dmg"
mkdir "$mount"
hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "$mount" "$dmg" >/dev/null
attached=true
[ "$(readlink "$mount/Applications")" = /Applications ] || die 65 "the disk image has no Applications link"
codesign --verify --strict --deep "$mount/Loon.app"
[ "$(plutil -extract CFBundleVersion raw -o - "$mount/Loon.app/Contents/Info.plist")" = "$build" ] \
  || die 65 "the disk image's Loon.app is not build $build"
hdiutil detach -quiet "$mount"
attached=false

notarized=0
if [ -n "${LOON_NOTARY_PROFILE:-}" ]; then
  say "notarizing $name.dmg with the notary profile LOON_NOTARY_PROFILE names; this waits for Apple"
  submission="$(xcrun notarytool submit "$dmg" --keychain-profile "$LOON_NOTARY_PROFILE" --wait --output-format json)" || true
  status="$(python3 -I -c 'import json, sys; print(json.loads(sys.stdin.read() or "{}").get("status", ""))' <<< "$submission" || true)"
  submission_id="$(python3 -I -c 'import json, sys; print(json.loads(sys.stdin.read() or "{}").get("id", ""))' <<< "$submission" || true)"
  [ "$status" = Accepted ] || die 69 "notarization ended '${status:-without an answer}'; see why with: xcrun notarytool log ${submission_id:-ID} --keychain-profile \"\$LOON_NOTARY_PROFILE\""
  xcrun stapler staple "$dmg" >&2
  xcrun stapler staple "$app" >&2
  # A disk image is assessed by its own signature; -t install is for installer packages.
  spctl -a -vv -t open --context context:primary-signature "$dmg"
  spctl -a -vv -t exec "$app"
  notarized=1
else
  say "not notarized: LOON_NOTARY_PROFILE is unset, so macOS blocks a downloaded copy until it is allowed with Open Anyway; loon.rb removes the quarantine mark for Homebrew installs"
fi

# Made after stapling, so the ZIP's app carries its ticket.
ditto -c -k --keepParent "$app" "$stage/$name.zip"

minimum="$(plutil -extract LSMinimumSystemVersion raw -o - "$app/Contents/Info.plist")"
archs="$(lipo -archs "$executable")"
ad_hoc=1
if [ -n "$identity" ]; then ad_hoc=0; fi
release_helper write "$notes" "$stage" "$version" "$build" "$commit" "$minimum" "$archs" "$ad_hoc" "$notarized" \
  "$signer" "$repository" "$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist")" "$name.dmg" "$name.dmg" "$name.zip" "$name.dSYM.zip"

if [ "$updates" = true ]; then
  sign_update=("$tools/sign_update" --account loon-release)
  signature="$("${sign_update[@]}" -p "$stage/$name.zip")"
  "${sign_update[@]}" --verify "$stage/$name.zip" "$signature" >&2
  release_helper appcast "$notes" "$stage" "$version" "$build" "$minimum" "$repository" "$name.zip" "$signature"
  "${sign_update[@]}" "$stage/appcast.xml" >&2
  "${sign_update[@]}" --verify "$stage/appcast.xml" >&2
fi

sums=()
for file in "$stage"/*; do
  if [ -f "$file" ] && [ "$(basename "$file")" != SHA256SUMS ]; then sums+=("$(basename "$file")"); fi
done
(cd "$stage" && shasum -a 256 "${sums[@]}" > SHA256SUMS && shasum -a 256 -c SHA256SUMS >&2)

mv "$stage" "$out"
finished=true
say "Loon $version ($build) from $commit"
echo "$out"
