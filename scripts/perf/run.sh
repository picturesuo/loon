#!/bin/bash
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Runs both halves of the performance flows on a release build and writes a markdown report.
#
#   scripts/perf/run.sh REPORT.md [TITLE]
#
# Builds Loon.app (scripts/build-macos.sh), times the in-process flows in hidden windows
# (FlowBenchmarkTests, release, LOON_FLOW_BENCH_ITERATIONS samples each, 20 by default), times hidden
# launches and memory of the packaged app (scripts/perf/bench.py; BENCH_ARGS adds arguments such as
# "--runs 12 --memory-runs 10 --xctrace"), then writes REPORT.md (scripts/perf/report.py). The raw
# flows.json and app.json stay in LOON_PERF_OUT (a new temporary folder unless set), printed at the end.
# LOON_BUILD_JOBS caps the jobs of both builds.
set -euo pipefail

if [ $# -lt 1 ]; then
  sed -n '8,17p' "$0"
  exit 64
fi
report="$1"
title="${2:-Loon performance flows}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
out="${LOON_PERF_OUT:-$(mktemp -d "${TMPDIR:-/tmp}/loon-perf.XXXXXX")}"
mkdir -p "$out"

cd "$root"
scripts/build-macos.sh
jobs=()
if [ -n "${LOON_BUILD_JOBS:-}" ]; then jobs=(-j "$LOON_BUILD_JOBS"); fi
LOON_FLOW_BENCH_OUT="$out" scripts/test.sh --package-path macOS -c release -Xswiftc -enable-testing \
  ${jobs[@]+"${jobs[@]}"} --filter FlowBenchmarkTests
# shellcheck disable=SC2086
python3 scripts/perf/bench.py --app macOS/.build/app/Loon.app --out "$out" ${BENCH_ARGS:-}
python3 scripts/perf/report.py --flows "$out/flows.json" --app "$out/app.json" --title "$title" --out "$report"
echo "perf: report $report, raw samples in $out"
