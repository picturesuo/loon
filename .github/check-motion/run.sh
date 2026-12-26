#!/bin/bash
kit="$PWD/.github/check-motion"; . "$kit/lib.sh"
own='ListMotionTests|PanelMotionTests|SpaceSwipeDrawingTests|SpaceSwipeTests|SpaceStripTests|IconMotionTests|DownloadsPanelRowTests|DownloadsPanelTests|SidebarPresentationTests|ClearTabsTests|SitePanelTests|PromptKeyboardTests|ArchivedTabsTests|SidebarWidthCapTests'
edited='ListMotionTests|PanelMotionTests|testARowDrawnFromItsNote|testTheListRisesIntoPlace|testAFolderTipsOpen|testOpeningASpaceHops|testThePlusPanelKeyboard|testAModifierOrVerticalScroll|testASidewaysWheelSwitchesOneSpaceForEachPushAnywhereOverTheSidebar'
# Some tests walk every control with Tab, which a Mac does only with this on.
defaults write NSGlobalDomain AppleKeyboardUIMode -int 2
case "$1" in
tests)
  t own macOS --filter "LoonBrowserTests\.($own)/"
  [ -n "$2" ] || rounds edited 10 "$edited" ;;
breaks)
  for m in M1 M2 M3 M4; do
    git checkout -q -- macOS; python3 "$kit/break.py" $m || { say "$m does not apply"; continue; }
    t "break-$m" macOS --filter "LoonBrowserTests\.(ListMotionTests|PanelMotionTests|SpaceSwipeDrawingTests|IconMotionTests|SpaceStripTests|DownloadsPanelRowTests|SpaceSwipeTests)/"
  done ;;
profile)
  cp "$kit/MotionClock.swift" macOS/Sources/LoonBrowser/; cp "$kit/MotionProfileTests.swift" macOS/Tests/LoonBrowserTests/; python3 "$kit/clock.py" || { say "the clock does not apply"; exit 0; }
  export MOTION_OUT="$out"
  for n in 0 1 2; do
    skip=(--skip-build); [ $n = 0 ] && skip=()
    MOTION_TAG="run$n" t "profile-$n" macOS "${skip[@]}" --filter MotionProfileTests
  done
  sed 's/^/RESULT     /' "$out/profile.csv" ;;
times)
  mkdir ../old; cp -R . ../old/new; (cd ../old/new && git apply -R "$kit/change.patch") || { say "no old code"; exit 0; }
  export MOTION_OUT="$out"
  for n in 0 1 2 3 4 5 6; do
    skip=(--skip-build); [ $n = 0 ] && skip=()
    for side in old new; do
      [ $side = old ] && cd "$root/../old/new" || cd "$root"
      # The first run of each only builds and warms up.
      MOTION_TAG="$side-$n" t "times-$side-$n" macOS "${skip[@]}" --filter MotionTimesTests
    done
  done
  cd "$root"; sed 's/^/RESULT     /' "$out/clicks.csv" ;;
esac
say "job $1 ended"; exit 0
