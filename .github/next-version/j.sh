#!/bin/bash
# Both full screen classes, five rounds in fresh processes on each of two Macs.
kit="$(cd "$(dirname "$0")" && pwd)"; . "$kit/lib.sh"
t build macOS --filter 'ChromiumFullScreenTests/testAVideoThatEndsOnTheWayInStillPutsTheWindowBack'
rounds full-screen 5 'LoonBrowserTests\.(ChromiumFullScreenTests|FullScreenVideoTests)/'
say "job $1 ended"; exit 0
