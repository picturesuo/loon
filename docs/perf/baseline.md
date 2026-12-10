# Loom baseline

Commit `bd56c881c56699d31ef8bc51bb89979e3257d885`; packaged binary sha256 `1c5046d2c3fc44c372927c4a8ca1ffea64c8ac4257572b08dbfbdf6b33393e38`.

## Machine and context

|  | In-process flows | Packaged app |
|---|---|---|
| git_head | bd56c881c56699d31ef8bc51bb89979e3257d885 | bd56c881c56699d31ef8bc51bb89979e3257d885 |
| git_dirty | False | True |
| date | 2026-11-10T03:15:47Z | 2026-11-10T04:21:39+00:00 |
| os_version | Version 26.6.2 (Build 25G83) | macOS 26.6.2 (25G83) |
| hw_model | MacBookAir10,1 | MacBookAir10,1 |
| cpu_count | 8 | 8 |
| build_configuration | release | release |
| iterations | 20 | 12 |
| load_average_start | 18.75 | 55.65 |
| memory_runs | - | 16 |
| scenarios kept by --resume | - | launch_restore_single, launch_restore_split4 |

load_average_start is the one-minute load average when each half began; the tables below give it for each flow and scenario too.

## Flows

| Metric | n | median | p95 | min | max | unit |
|---|---|---|---|---|---|---|
| downloads_panel.download_tick | 20 | 2.0 | 2.9 | 1.6 | 5.7 | ms |
| downloads_panel.panel_reload | 20 | 81.1 | 98.5 | 64.1 | 106.1 | ms |
| downloads_panel.panel_show | 20 | 98.5 | 140.5 | 87.0 | 171.3 | ms |
| sidebar_many_favorites_narrow.favorite_select | 20 | 20.2 | 27.4 | 15.6 | 29.7 | ms |
| sidebar_many_favorites_narrow.sidebar_reload | 20 | 7.9 | 8.6 | 7.1 | 9.0 | ms |
| sidebar_many_favorites_narrow.sidebar_resize | 40 | 26.8 | 36.4 | 18.7 | 39.3 | ms |
| sidebar_many_favorites_narrow.window_sync | 20 | 11.0 | 12.1 | 8.2 | 13.2 | ms |
| split_open_4.open | 20 | 234.9 | 329.4 | 204.9 | 374.0 | ms |
| tab_open_unloaded.sync | 20 | 233.4 | 298.4 | 184.3 | 314.4 | ms |
| tab_open_unloaded.total | 20 | 495.9 | 612.3 | 383.4 | 1116.1 | ms |
| tab_switch_warm.select | 20 | 87.4 | 104.9 | 66.4 | 119.4 | ms |
| launch_restore_single.hitch_proxy_ms_per_s | 12 | 586.5 | 694.3 | 497.6 | 694.3 | ms/s |
| launch_restore_single.library_open_ms | 12 | 3.6 | 23.7 | 2.9 | 23.7 | ms |
| launch_restore_single.max_stall_ms | 12 | 668.9 | 1093.4 | 527.8 | 1093.4 | ms |
| launch_restore_single.spawn_to_main_ms | 12 | 32.2 | 116.0 | 20.7 | 116.0 | ms |
| launch_restore_single.spawn_to_pages_loaded_ms | 12 | 1478.4 | 2068.3 | 1319.7 | 2068.3 | ms |
| launch_restore_single.spawn_to_window_ready_ms | 12 | 720.9 | 1213.9 | 637.4 | 1213.9 | ms |
| launch_restore_single.window_open_ms | 12 | 561.8 | 904.7 | 480.7 | 904.7 | ms |
| launch_restore_split4.hitch_proxy_ms_per_s | 12 | 713.1 | 903.8 | 662.4 | 903.8 | ms/s |
| launch_restore_split4.library_open_ms | 12 | 3.6 | 4.2 | 3.0 | 4.2 | ms |
| launch_restore_split4.max_stall_ms | 12 | 1306.6 | 3693.6 | 1103.3 | 3693.6 | ms |
| launch_restore_split4.spawn_to_main_ms | 12 | 31.8 | 66.7 | 23.5 | 66.7 | ms |
| launch_restore_split4.spawn_to_pages_loaded_ms | 12 | 2266.4 | 5033.3 | 1962.6 | 5033.3 | ms |
| launch_restore_split4.spawn_to_window_ready_ms | 12 | 1268.9 | 3129.5 | 1115.9 | 3129.5 | ms |
| launch_restore_split4.window_open_ms | 12 | 1083.4 | 2918.2 | 946.7 | 2918.2 | ms |
| memory_per_tab.total_1_pages_mb | 16 | 92.1 | 93.4 | 91.3 | 93.4 | MB |
| memory_per_tab.total_5_pages_mb | 16 | 198.8 | 225.8 | 184.8 | 225.8 | MB |
| memory_per_tab.total_9_pages_mb | 16 | 298.1 | 317.3 | 275.6 | 317.3 | MB |
| memory_per_tab.per_added_page_mb | 16 | 25.8 | 28.2 | 23.0 | 28.2 | MB |

## Hangs and hitches

| Flow | iterations | stalls > 16.7 ms | stalls > 250 ms | per iteration | max stall (ms) | hitch proxy (ms/s) |
|---|---|---|---|---|---|---|
| downloads_panel | 20 | 46 | 0 | 0.00 | 184.8 | 673.7 |
| sidebar_many_favorites_narrow | 20 | 100 | 0 | 0.00 | 122.9 | 533.7 |
| split_open_4 | 20 | 40 | 20 | 1.00 | 601.7 | 927.1 |
| tab_open_unloaded | 20 | 68 | 19 | 0.95 | 513.7 | 761.3 |
| tab_switch_warm | 20 | 20 | 0 | 0.00 | 187.9 | 866.9 |
| launch_restore_single | 12 | 46 | 12 | 1.00 | 1093.4 | 593.7 |
| launch_restore_split4 | 12 | 83 | 13 | 1.08 | 3693.6 | 749.6 |
| memory_per_tab | 48 | 1284 | 324 | 6.75 | 11785.9 | 840.3 |

## Cold launch

Each launch is a new process restoring a seeded library; times are from spawn.

| Scenario | pages | n | window ready median (ms) | p95 | pages loaded median (ms) | p95 | runs with a stall > 250 ms | median longest stall (ms) |
|---|---|---|---|---|---|---|---|---|
| launch_restore_single | 1 | 12 | 720.9 | 1213.9 | 1478.4 | 2068.3 | 12 | 668.9 |
| launch_restore_split4 | 4 | 12 | 1268.9 | 3129.5 | 2266.4 | 5033.3 | 12 | 1306.6 |

## Memory

| Pages | n | median total (MB) | p95 (MB) | median by process (MB) |
|---|---|---|---|---|
| 1 | 16 | 92.1 | 93.4 | Loom 30, com.apple.WebKit.GPU 13, com.apple.WebKit.Networking 8, com.apple.WebKit.WebContent 39, com.apple.audio.SandboxHelper 3 |
| 5 | 16 | 198.8 | 225.8 | Loom 32, com.apple.WebKit.GPU 15, com.apple.WebKit.Networking 8, com.apple.WebKit.WebContent 141, com.apple.audio.SandboxHelper 3 |
| 9 | 16 | 298.1 | 317.3 | Loom 34, com.apple.WebKit.GPU 16, com.apple.WebKit.Networking 9, com.apple.WebKit.WebContent 236, com.apple.audio.SandboxHelper 3 |

Memory per added page: 25.8 MB ((median at 9 - median at 1) / 8); per run (n 16): median 25.8 MB, p95 28.2 MB.

## Packaged-app runs

| Scenario | attempted | ok | failed | complete | started (UTC) | load average at start |
|---|---|---|---|---|---|---|
| launch_restore_single | 12 | 12 | 0 | yes | 2026-11-10T03:16:33+00:00 | 12.44 |
| launch_restore_split4 | 12 | 12 | 0 | yes | 2026-11-10T03:16:33+00:00 | 12.44 |
| memory_per_tab | 48 | 48 | 0 | yes | 2026-11-10T04:21:39+00:00 | 55.65 |

Cleanup of the earlier bench run this one resumed from: 30 synthetic profiles, 0 website data stores left, 0 problems.

Cleanup: 48 synthetic profiles, 0 website data stores left, 0 problems.

## Intervals inside the in-process flows

Every FlowTrace interval each flow's measured iterations produced: how many, how many per iteration, and their duration.

### downloads_panel

20 iterations; load average at start 18.75.

| Interval | count | per iteration | median (ms) | p95 (ms) |
|---|---|---|---|---|
| DownloadsPanelReload | 41 | 2.05 | 83.42 | 117.31 |
| DownloadsPanelShow | 21 | 1.05 | 97.95 | 140.50 |

### sidebar_many_favorites_narrow

20 iterations; load average at start 17.63.

| Interval | count | per iteration | median (ms) | p95 (ms) |
|---|---|---|---|---|
| SessionSave | 3 | 0.15 | 0.39 | 0.87 |
| ShowPages | 81 | 4.05 | 0.09 | 5.19 |
| SidebarReload | 101 | 5.05 | 6.10 | 8.77 |
| StoreCommit | 61 | 3.05 | 5.05 | 8.43 |
| TabSwitch | 20 | 1.00 | 17.87 | 25.34 |
| WindowSync | 61 | 3.05 | 15.72 | 25.08 |

### split_open_4

20 iterations; load average at start 16.58.

| Interval | count | per iteration | median (ms) | p95 (ms) |
|---|---|---|---|---|
| SessionSave | 1 | 0.05 | 0.66 | 0.66 |
| ShowPages | 240 | 12.00 | 1.05 | 22.36 |
| SidebarReload | 240 | 12.00 | 4.75 | 12.92 |
| SplitOpen | 60 | 3.00 | 40.28 | 57.49 |
| StoreCommit | 240 | 12.00 | 4.33 | 6.83 |
| TabSwitch | 160 | 8.00 | 12.04 | 20.78 |
| WindowSync | 80 | 4.00 | 24.64 | 42.25 |

### tab_open_unloaded

20 iterations; load average at start 14.21.

| Interval | count | per iteration | median (ms) | p95 (ms) |
|---|---|---|---|---|
| PageLoad | 20 | 1.00 | 22.71 | 48.02 |
| SessionSave | 41 | 2.05 | 0.56 | 0.84 |
| ShowPages | 60 | 3.00 | 2.63 | 134.21 |
| SidebarReload | 60 | 3.00 | 13.16 | 24.62 |
| StoreCommit | 80 | 4.00 | 5.23 | 8.64 |
| TabDidChange | 200 | 10.00 | 1.42 | 8.87 |
| TabSwitch | 40 | 2.00 | 76.38 | 176.62 |
| WebViewCreate | 20 | 1.00 | 111.77 | 154.96 |
| WindowSync | 20 | 1.00 | 8.03 | 11.65 |

### tab_switch_warm

20 iterations; load average at start 12.92.

| Interval | count | per iteration | median (ms) | p95 (ms) |
|---|---|---|---|---|
| SessionSave | 3 | 0.15 | 0.38 | 0.76 |
| ShowPages | 20 | 1.00 | 1.86 | 6.33 |
| SidebarReload | 20 | 1.00 | 12.74 | 20.87 |
| StoreCommit | 20 | 1.00 | 5.44 | 6.71 |
| TabSwitch | 20 | 1.00 | 22.67 | 33.45 |

## What these numbers are

- Windows are hidden (never ordered on screen), so the numbers cover the shell's main-thread work and layout plus WebKit's page loads, not compositing or drawing on screen.
- The hitch figure is a main-thread proxy: milliseconds by which main-thread stalls exceeded one 16.7 ms frame, per second of measured flow time. It is not the render server's hitch ratio.
- Stalls come from a watchdog that pings the main queue every 4 ms; a stall over 250 ms counts as a hang.
- Launches are process-cold with a warm file cache (the first measured launch of each scenario is the coldest and is kept). Medians and p95 are nearest-rank over every sample.
- memory_per_tab's hangs and hitches cover each memory launch from main() to its last page load.

## How to reproduce

```sh
LOOM_PERF_OUT=/tmp/loom-perf BENCH_ARGS="--runs 12 --memory-runs 10" scripts/perf/run.sh report.md "Loom baseline"
```

`scripts/perf/run.sh` builds the app, runs FlowBenchmarkTests (flows.json) and `scripts/perf/bench.py` (app.json), then this report (`scripts/perf/report.py`). If the packaged half stops part way, `python3 scripts/perf/bench.py --out "$LOOM_PERF_OUT" --resume` measures only the scenarios it lacks (add `--built-from REV` when HEAD has moved past the commit the app was built from); `--only SCENARIO` picks scenarios.
