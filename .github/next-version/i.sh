#!/bin/bash
# Two tests that failed once each in the joined suite: many fresh processes, joined and on main alone.
kit="$(cd "$(dirname "$0")" && pwd)/i"; . "$kit/../lib.sh"
case "$1" in
joined|main)
  [ "$1" = joined ] || git apply "$kit/to-main.patch" || { say "main's code did not apply"; exit 0; }
  t build macOS --filter 'ChromiumPageFitTests/'
  rounds page-fit 40 ChromiumPageFitTests/testAPageGoesBackToActualSizeOnceWhatMadeItWideIsGone
  rounds page-fit-class 6 'ChromiumPageFitTests/' ;;
extensions)
  t build Packages/LoonExtensions --filter testDisableAndReenableKeepStorageAndUninstallRemovesIt
  for ((n = 1; n <= 40; n++)); do t "storage-$n" Packages/LoonExtensions --skip-build --filter testDisableAndReenableKeepStorageAndUninstallRemovesIt; done ;;
esac
say "job $1 ended"; exit 0
