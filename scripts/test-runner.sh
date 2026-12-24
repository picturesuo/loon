#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Runs the macOS package's tests in a program macOS treats as it treats Loon.
#
#   scripts/test-runner.sh BUNDLE [test program arguments]
#
# macOS picks a program's window design from the SDK recorded in it. SwiftPM records the package's deployment
# target in Loon (15.4), so people see a sidebar that fills its side of the window, while Xcode's own test
# program records Xcode's SDK, so in it the same sidebar is a glass panel floating inside the window. This runs
# the tests in a copy of Xcode's test program that records what the Loon built beside BUNDLE records.
#
# scripts/test.sh names this script to `swift test` as its toolset's test runner. SwiftPM calls it once for
# XCTest and once for Swift Testing, with BUNDLE first and then the options it gives Xcode's programs.
set -euo pipefail

tests="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; shift
developer="$(xcode-select -p)"
case " $* " in
  *" --testing-library swift-testing "*)
    # Here BUNDLE is the executable inside the bundle.
    products="$(cd "$(dirname "$tests")/../../.." && pwd)"
    program="$developer/Toolchains/XcodeDefault.xctoolchain/usr/libexec/swift/pm/swiftpm-testing-helper"
    set -- --test-bundle-path "$tests" "$@" "$tests" ;;
  *)
    products="$(dirname "$tests")"
    program="$developer/usr/bin/xctest"
    set -- "$@" "$tests" ;;
esac

# Kept in .build, not the run's temporary folder, whose leftovers scripts/test.sh lists as the tests' own.
folder="$products/test-runner"
runner="$folder/$(basename "$program")"
rm -rf "$folder"
mkdir "$folder"
read -r minimum sdk < <(vtool -show-build "$products/Loon" | awk '$1 == "minos" { m = $2 } $1 == "sdk" { print m, $2 }')
# Both tools warn on every run that the copy's old signature no longer fits; what they say is shown if they fail.
said="$({ vtool -set-build-version macos "$minimum" "$sdk" -replace -output "$runner" "$program" &&
  codesign --force --sign - --preserve-metadata=entitlements "$runner"; } 2>&1)" || { echo "$said" >&2; exit 1; }

# SwiftPM sets these for Xcode's programs, and macOS removes them from the environment of any script.
platform="$developer/Platforms/MacOSX.platform/Developer"
export DYLD_FRAMEWORK_PATH="$platform/Library/Frameworks:$platform/Library/PrivateFrameworks"
export DYLD_LIBRARY_PATH="$products:$platform/usr/lib"
exec "$runner" "$@"
