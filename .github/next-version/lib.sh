#!/bin/bash
# Shared steps of this temporary test branch. Each result is one RESULT line in the log and the job's summary; jobs always end as passed.
root="$PWD"; out="${RUNNER_TEMP:?}/results"; mkdir -p "$out"; tests=macOS/Tests/LoonBrowserTests
say() { echo "RESULT $(date -u +%T) $*" | tee -a "$out/summary.txt" "$GITHUB_STEP_SUMMARY"; echo >> "$GITHUB_STEP_SUMMARY"; }
t() { # <name> <package> <arguments>
  local name=$1 package=$2 code log="$out/$1.log" began=$SECONDS; shift 2; mkdir -p "$out/pictures-$name"
  LOON_TEST_ARTIFACTS="$out/pictures-$name" scripts/test.sh --package-path "$package" "$@" > "$log" 2>&1; code=$?
  say "$name: exit $code after $((SECONDS - began)) s, $(grep -c "^Test Case '.*' passed" "$log") passed, $(grep -c "^Test Case '.*' failed" "$log") failed, $(grep -c "^Test Case '.*' skipped" "$log") skipped; $(grep -E 'Executed [0-9]+ tests?|Test run with' "$log" | tail -1 | sed 's/^[^ET]*//')"
  grep -E "^Test Case '.*' failed" "$log" | sed 's/^/RESULT     /' | tee -a "$out/summary.txt"
  [ $code = 0 ] || grep -E "error:|Fatal|watchdog" "$log" | cut -c1-300 | head -30
  return $code
}
cases() { grep -hE "^Test Case '.*' (passed|failed|skipped)" "$@" | sed -E "s/.*'-\[LoonBrowserTests\.//; s/\]' / /; s/ \(.*//" | sort | uniq -c | sed 's/^/RESULT     /' | tee -a "$out/summary.txt"; }
rounds() { # <name> <count> <filter>: fresh processes, no retries
  local name=$1 count=$2 n; for ((n = 1; n <= count; n++)); do t "$name-$n" macOS --skip-build --filter "$3"; done
  say "$name, all $count rounds by test:"; cases "$out/$name"-[0-9]*.log
}
display='PaneControlsTests/testImpossibleFitIsRefusedAndCancellationRestoresTheWindow
SplitFirstPaneTests/testTheEmptyPanesCloseButtonRestoresTheWindowItGrewAndTheSplitsShares
SplitFirstPaneTests/testANarrowThirdPaneKeepsItsLauncherInside
SplitFirstPaneTests/testGrowthForTheEmptyPaneIsTakenBackAfterARefitAndWhenTheWindowCloses
SplitFirstPaneTests/testAWindowOpenedWhileThePaneWaitsDoesNotTakeTheWaitingWindowsFrameName
SplitFirstPaneTests/testLostRoomTakesBackTheWindowsGrowthAndGivesThePageTheLaunchersKeyboard
SplitFirstPaneTests/testLostRoomLeavesTheKeyboardWithAControlFocusedWhileThePaneWaited
SplitFirstPaneTests/testGrowthAPaneMadeBeforeAZoomIsTakenBackWithGrowthTheZoomsReturnGaveIt
SplitViewTests/testANarrowWindowShowsTheFocusedPageAloneAndSaysWhy
MultiWindowRestoreTests/testGrowthForAWaitingPaneIsNotRecorded
SidebarLightSelectTests/testATabAtTheListsEndDrawsWhatAFullReloadDrawsWithTheFirstRowJustOutOfSight
PageLifecycleShellTests/testTheShellFollowsTheCoreThroughRandomSteps
ProfileDeletionTests/testQuitRightAfterDeletingAProfileFinishesOnTheNextLaunch'
full() { # the whole browser suite, then alone the tests this Mac's small display cannot fit, for information
  local skips=() d names; while read -r d; do skips+=(--skip "$d"); done <<< "$display"
  t full macOS --skip PackagedAppTests "${skips[@]}"
  names="$(grep -E "^Test Case '.*' failed" "$out/full.log" | sed -E "s/^Test Case '-\[LoonBrowserTests\.([^ ]+) ([^]]+)\].*/\1\/\2/" | sort -u | paste -sd '|' -)"
  [ -z "$names" ] || { t full-failed-alone macOS --skip-build --filter "$names"; }
  t display-only macOS --skip-build --filter "$(paste -sd '|' - <<< "$display")"
}
undo() { git apply -R "$kit/$1" || { say "$1 does not come out; the old-code step did not run"; exit 0; }; }
say "tree $(git rev-parse 'HEAD^{tree}') on $(sw_vers -productVersion), $(xcrun swift --version 2>/dev/null | head -1)"
