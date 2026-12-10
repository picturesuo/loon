#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Writes a markdown report from one run of the performance flows.

    scripts/perf/report.py --flows OUT/flows.json --app OUT/app.json --title "Baseline" --out report.md

flows.json comes from FlowBenchmarkTests (LOON_FLOW_BENCH_OUT), app.json from scripts/perf/bench.py.
`load_run` reads one pair into plain dictionaries, so two runs can be compared metric by metric.
"""

import argparse
import json
import math
import statistics

FRAME_MS = 16.7
HANG_MS = 250.0


def load_run(flows_path, app_path):
    """One run as {"meta": {...}, "metrics": {key: {"unit", "samples"}}, "hitches": {flow: {...}},
    "intervals": {flow: {...}}, "scenarios": {...}, "memory": {...} or None}. Metric keys are "<flow>.<metric>"."""
    with open(flows_path) as handle:
        flows = json.load(handle)
    with open(app_path) as handle:
        app = json.load(handle)
    metrics, hitches, intervals = {}, {}, {}
    for flow, entry in sorted(flows.get("flows", {}).items()):
        for metric, value in sorted(entry.items()):
            if isinstance(value, dict) and "samples" in value and "unit" in value:
                metrics[f"{flow}.{metric}"] = {"unit": value["unit"], "samples": value["samples"]}
        hitches[flow] = hitch_summary(entry.get("stalls_ms", []), entry.get("iterations", 0),
                                      entry.get("measured_wall_s", 0))
        intervals[flow] = {"iterations": entry.get("iterations", 0), "load_average_start":
                           entry.get("load_average_start"), "intervals": entry.get("intervals", {})}
    scenarios = app.get("scenarios", {})
    for name, scenario in sorted(scenarios.items()):
        for metric, value in sorted(scenario.get("metrics", {}).items()):
            metrics[f"{name}.{metric}"] = value
        runs = [run for run in scenario.get("runs", []) if "stalls_ms" in run]
        if runs:
            stalls = [s for run in runs for s in run["stalls_ms"]]
            seconds = sum(max(run["spawn_to_pages_loaded_ms"] - run["spawn_to_main_ms"], 0) / 1000 for run in runs)
            hitches[name] = hitch_summary(stalls, len(runs), seconds)
    memory = scenarios.get("memory_per_tab")
    if memory:
        for count in memory.get("counts", []):
            metrics[f"memory_per_tab.total_{count}_pages_mb"] = memory["totals_mb"][str(count)]
        per_tab = memory_per_tab_samples(memory)
        if per_tab:
            metrics["memory_per_tab.per_added_page_mb"] = {"unit": "MB", "samples": per_tab}
    return {"meta": {"flows": flows.get("meta", {}), "app": app.get("meta", {})}, "metrics": metrics,
            "hitches": hitches, "intervals": intervals, "scenarios": scenarios, "memory": memory,
            "cleanup": app.get("cleanup"), "previous_cleanup": app.get("previous_cleanup")}


def memory_per_tab_samples(memory):
    """(total at the most pages - total at the fewest) / added pages, for every run that measured both."""
    counts = memory.get("counts", [])
    if len(counts) < 2:
        return []
    by_run = {}
    for record in memory.get("runs", []):
        by_run.setdefault(record["run"], {})[record["pages"]] = record["total_mb"]
    low, high = counts[0], counts[-1]
    return [(totals[high] - totals[low]) / (high - low) for _, totals in sorted(by_run.items())
            if low in totals and high in totals]


def hitch_summary(stalls, iterations, seconds):
    hangs = sum(1 for s in stalls if s > HANG_MS)
    return {
        "stalls": len(stalls),
        "hangs": hangs,
        "hang_rate": hangs / iterations if iterations else None,
        "max_stall_ms": max(stalls, default=0.0),
        "hitch_proxy_ms_per_s": sum(max(0.0, s - FRAME_MS) for s in stalls) / seconds if seconds else None,
        "iterations": iterations,
        "seconds": seconds,
    }


def percentile(samples, fraction):
    """Nearest rank."""
    ordered = sorted(samples)
    if not ordered:
        return None
    return ordered[min(len(ordered) - 1, max(0, math.ceil(fraction * len(ordered)) - 1))]


def fmt(value, digits=1):
    if value is None:
        return "-"
    if isinstance(value, float):
        return f"{value:.{digits}f}"
    return str(value)


def table(headers, rows):
    lines = ["| " + " | ".join(headers) + " |", "|" + "|".join("---" for _ in headers) + "|"]
    lines += ["| " + " | ".join(str(cell) for cell in row) + " |" for row in rows]
    return "\n".join(lines)


def median(samples):
    return statistics.median(samples) if samples else None


def render(run, title):
    flows_meta, app_meta = run["meta"]["flows"], run["meta"]["app"]
    out = [f"# {title}", ""]
    out += [f"Commit `{app_meta.get('git_head') or flows_meta.get('git_head') or '-'}`; packaged binary "
            f"sha256 `{app_meta.get('binary_sha256') or '-'}`.", ""]
    context = []
    for key in ["git_head", "git_dirty", "date", "os_version", "hw_model", "cpu_count", "build_configuration",
                "iterations", "load_average_start"]:
        context.append([key, fmt(flows_meta.get(key), 2), fmt(app_meta.get(key), 2)])
    context.append(["memory_runs", "-", fmt(app_meta.get("memory_runs"))])
    if app_meta.get("kept_scenarios"):
        context.append(["scenarios kept by --resume", "-", ", ".join(app_meta["kept_scenarios"])])
    out += ["## Machine and context", "", table(["", "In-process flows", "Packaged app"], context), "",
            "load_average_start is the one-minute load average when each half began; the tables below give it "
            "for each flow and scenario too.", ""]

    rows = []
    for key, value in run["metrics"].items():
        samples = value["samples"]
        rows.append([key, len(samples), fmt(median(samples)), fmt(percentile(samples, 0.95)),
                     fmt(min(samples, default=None)), fmt(max(samples, default=None)), value["unit"]])
    out += ["## Flows", "", table(["Metric", "n", "median", "p95", "min", "max", "unit"], rows), ""]

    rows = []
    for flow, summary in run["hitches"].items():
        rows.append([flow, summary["iterations"], summary["stalls"], summary["hangs"], fmt(summary["hang_rate"], 2),
                     fmt(summary["max_stall_ms"]), fmt(summary["hitch_proxy_ms_per_s"])])
    out += ["## Hangs and hitches", "",
            table(["Flow", "iterations", "stalls > 16.7 ms", "stalls > 250 ms", "per iteration", "max stall (ms)",
                   "hitch proxy (ms/s)"], rows), ""]

    scenarios = run["scenarios"]
    launches = [(name, s) for name, s in scenarios.items() if name.startswith("launch_")]
    if launches:
        rows = []
        for name, scenario in launches:
            runs = scenario.get("runs", [])
            ready = [r["spawn_to_window_ready_ms"] for r in runs]
            loaded = [r["spawn_to_pages_loaded_ms"] for r in runs]
            longest = [r["max_stall_ms"] for r in runs]
            rows.append([name, scenario.get("pages"), len(runs), fmt(median(ready)), fmt(percentile(ready, 0.95)),
                         fmt(median(loaded)), fmt(percentile(loaded, 0.95)),
                         sum(1 for r in runs if r.get("hangs_over_250ms", 0) > 0), fmt(median(longest))])
        out += ["## Cold launch", "",
                "Each launch is a new process restoring a seeded library; times are from spawn.", "",
                table(["Scenario", "pages", "n", "window ready median (ms)", "p95", "pages loaded median (ms)", "p95",
                       "runs with a stall > 250 ms", "median longest stall (ms)"], rows), ""]

    memory = run["memory"]
    if memory:
        rows = []
        for count in memory["counts"]:
            samples = memory["totals_mb"][str(count)]["samples"]
            breakdown = memory["breakdown_mb"][str(count)]
            names = sorted({name for sample in breakdown for name in sample})
            parts = ", ".join(f"{name} {statistics.median([s.get(name, 0) for s in breakdown]):.0f}" for name in names)
            rows.append([count, len(samples), fmt(median(samples)), fmt(percentile(samples, 0.95)), parts])
        per_tab = memory_per_tab_samples(memory)
        out += ["## Memory", "",
                table(["Pages", "n", "median total (MB)", "p95 (MB)", "median by process (MB)"], rows), ""]
        if memory.get("memory_per_tab_mb") is not None:
            out += [f"Memory per added page: {memory['memory_per_tab_mb']:.1f} MB "
                    f"((median at {memory['counts'][-1]} - median at {memory['counts'][0]}) / "
                    f"{memory['counts'][-1] - memory['counts'][0]})"
                    + (f"; per run (n {len(per_tab)}): median {fmt(median(per_tab))} MB, "
                       f"p95 {fmt(percentile(per_tab, 0.95))} MB." if per_tab else "."), ""]

    if scenarios:
        rows = []
        for name, scenario in scenarios.items():
            failed = scenario.get("failed_runs", [])
            rows.append([name, scenario.get("attempted_runs", len(scenario.get("runs", [])) + len(failed)),
                         len(scenario.get("runs", [])), len(failed), "yes" if scenario.get("complete", True) else "no",
                         scenario.get("date") or "-", fmt(scenario.get("load_average_start"), 2)])
        out += ["## Packaged-app runs", "",
                table(["Scenario", "attempted", "ok", "failed", "complete", "started (UTC)", "load average at start"],
                      rows), ""]
        reasons = [(name, f) for name, scenario in scenarios.items() for f in scenario.get("failed_runs", [])]
        if reasons:
            out += ["Failed runs:", ""]
            out += [f"- {name} run {f['run']}" + (f" ({f['pages']} pages)" if "pages" in f else "")
                    + f": {f['reason']}" for name, f in reasons]
            out += [""]
    for key, label in (("previous_cleanup", "Cleanup of the earlier bench run this one resumed from"), ("cleanup", "Cleanup")):
        cleanup = run.get(key)
        if cleanup:
            out += [f"{label}: {cleanup['profiles']} synthetic profiles, {cleanup['leftover_stores']} website data "
                    f"stores left, {len(cleanup['problems'])} problems.", ""]

    out += ["## Intervals inside the in-process flows", "",
            "Every FlowTrace interval each flow's measured iterations produced: how many, how many per iteration, "
            "and their duration.", ""]
    for flow, entry in run["intervals"].items():
        iterations = entry["iterations"]
        rows = []
        for name, interval in sorted(entry["intervals"].items()):
            samples = interval.get("samples_ms", [])
            count = interval.get("count", len(samples))
            rows.append([name, count, fmt(count / iterations, 2) if iterations else "-", fmt(median(samples), 2),
                         fmt(percentile(samples, 0.95), 2)])
        out += [f"### {flow}", "",
                f"{iterations} iterations; load average at start {fmt(entry['load_average_start'], 2)}.", "",
                table(["Interval", "count", "per iteration", "median (ms)", "p95 (ms)"], rows), ""]

    out += ["## What these numbers are", "",
            "- Windows are hidden (never ordered on screen), so the numbers cover the shell's main-thread work and "
            "layout plus WebKit's page loads, not compositing or drawing on screen.",
            "- The hitch figure is a main-thread proxy: milliseconds by which main-thread stalls exceeded one "
            "16.7 ms frame, per second of measured flow time. It is not the render server's hitch ratio.",
            "- Stalls come from a watchdog that pings the main queue every 4 ms; a stall over 250 ms counts as a hang.",
            "- Launches are process-cold with a warm file cache (the first measured launch of each scenario is the "
            "coldest and is kept). Medians and p95 are nearest-rank over every sample.",
            "- memory_per_tab's hangs and hitches cover each memory launch from main() to its last page load.", ""]
    out += ["## How to reproduce", "",
            "```sh",
            "LOON_PERF_OUT=/tmp/loon-perf BENCH_ARGS=\"--runs 12 --memory-runs 10\" scripts/perf/run.sh report.md \"Loon baseline\"",
            "```", "",
            "`scripts/perf/run.sh` builds the app, runs FlowBenchmarkTests (flows.json) and `scripts/perf/bench.py` "
            "(app.json), then this report (`scripts/perf/report.py`). If the packaged half stops part way, "
            "`python3 scripts/perf/bench.py --out \"$LOON_PERF_OUT\" --resume` measures only the scenarios it lacks "
            "(add `--built-from REV` when HEAD has moved past the commit the app was built from); "
            "`--only SCENARIO` picks scenarios.", ""]
    return "\n".join(out)


def main():
    parser = argparse.ArgumentParser(description="Writes a markdown report of one performance run.")
    parser.add_argument("--flows", required=True)
    parser.add_argument("--app", required=True)
    parser.add_argument("--title", required=True)
    parser.add_argument("--out", required=True)
    options = parser.parse_args()
    run = load_run(options.flows, options.app)
    with open(options.out, "w") as handle:
        handle.write(render(run, options.title))


if __name__ == "__main__":
    main()
