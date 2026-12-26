# Before and after the speed work

Before: commit `5f89c5f` (the complete measuring harness, before any speed fix). After: commit `8a7ce24`. Both were built and measured back to back in one session by the same command, `scripts/perf/run.sh`, each from a clean checkout of its commit.

## Flows

Times are milliseconds unless the metric names another unit. Ratio is the before median over the after median, so 2.0x means half the time. Stalls are main-thread stalls over 250 ms counted over all of a flow's measured iterations, so a flow's metrics share one count.

| Flow and metric | n | before median | before p95 | after median | after p95 | ratio | stalls > 250 ms before | after |
|---|---|---|---|---|---|---|---|---|
| command_large_library.activate_library_closed | 10 | 659.6 | 693.2 | 48.9 | 49.6 | 13.5x | 20 | 0 |
| command_large_library.activate_library_never_opened | 10 | 47.0 | 51.5 | 48.0 | 48.8 | 1.0x | 20 | 0 |
| downloads_panel.download_tick | 20 | 1.9 | 2.8 | 1.7 | 1.9 | 1.1x | 0 | 0 |
| downloads_panel.panel_reload | 20 | 31.0 | 33.9 | 2.0 | 3.1 | 15.5x | 0 | 0 |
| downloads_panel.panel_show | 20 | 34.8 | 37.1 | 6.8 | 9.0 | 5.1x | 0 | 0 |
| sidebar_many_favorites_narrow.favorite_select | 20 | 7.8 | 7.9 | 6.8 | 7.6 | 1.1x | 0 | 0 |
| sidebar_many_favorites_narrow.sidebar_reload | 20 | 4.2 | 4.5 | 4.3 | 4.5 | 1.0x | 0 | 0 |
| sidebar_many_favorites_narrow.sidebar_resize | 40 | 9.9 | 10.3 | 10.1 | 10.4 | 1.0x | 0 | 0 |
| sidebar_many_favorites_narrow.window_sync | 20 | 5.0 | 5.4 | 5.3 | 5.7 | 0.9x | 0 | 0 |
| split_open_4.open | 20 | 79.8 | 88.0 | 49.6 | 50.7 | 1.6x | 0 | 0 |
| tab_open_unloaded.sync | 20 | 57.1 | 58.0 | 23.7 | 24.4 | 2.4x | 0 | 0 |
| tab_open_unloaded.total | 20 | 121.1 | 123.3 | 80.5 | 81.9 | 1.5x | 0 | 0 |
| tab_switch_warm.select | 20 | 27.5 | 28.0 | 7.5 | 7.9 | 3.7x | 0 | 0 |

## Cold launch

Each launch is a new process of the packaged app restoring a seeded library, hidden; times are from spawn.

| Scenario and metric | n | before median | before p95 | after median | after p95 | ratio | stalls > 250 ms before | after |
|---|---|---|---|---|---|---|---|---|
| launch_restore_single.hitch_proxy_ms_per_s | 12 | 447.5 | 451.6 | 395.9 | 404.2 | 1.1x | 0 | 0 |
| launch_restore_single.library_open_ms | 12 | 1.4 | 2.0 | 1.5 | 2.9 | 0.9x | 0 | 0 |
| launch_restore_single.max_stall_ms | 12 | 186.3 | 188.4 | 96.8 | 99.9 | 1.9x | 0 | 0 |
| launch_restore_single.spawn_to_main_ms | 12 | 8.0 | 10.1 | 7.9 | 8.8 | 1.0x | 0 | 0 |
| launch_restore_single.spawn_to_pages_loaded_ms | 12 | 435.5 | 437.8 | 435.0 | 439.4 | 1.0x | 0 | 0 |
| launch_restore_single.spawn_to_window_ready_ms | 12 | 211.8 | 213.4 | 129.3 | 131.1 | 1.6x | 0 | 0 |
| launch_restore_single.window_open_ms | 12 | 161.6 | 164.7 | 79.1 | 80.3 | 2.0x | 0 | 0 |
| launch_restore_split4.hitch_proxy_ms_per_s | 12 | 559.6 | 594.0 | 414.4 | 431.9 | 1.4x | 12 | 0 |
| launch_restore_split4.library_open_ms | 12 | 1.5 | 2.1 | 1.5 | 4.1 | 1.0x | 12 | 0 |
| launch_restore_split4.max_stall_ms | 12 | 321.3 | 326.3 | 134.1 | 144.9 | 2.4x | 12 | 0 |
| launch_restore_split4.spawn_to_main_ms | 12 | 8.2 | 9.0 | 8.9 | 10.9 | 0.9x | 12 | 0 |
| launch_restore_split4.spawn_to_pages_loaded_ms | 12 | 594.3 | 630.1 | 510.3 | 522.0 | 1.2x | 12 | 0 |
| launch_restore_split4.spawn_to_window_ready_ms | 12 | 330.8 | 368.9 | 155.6 | 162.2 | 2.1x | 12 | 0 |
| launch_restore_split4.window_open_ms | 12 | 280.1 | 283.2 | 104.3 | 110.4 | 2.7x | 12 | 0 |

## Memory per tab

Physical footprint of the app and its WebKit helpers, in MB.

| Metric | n | before median | before p95 | after median | after p95 | ratio |
|---|---|---|---|---|---|---|
| memory_per_tab.per_added_page_mb | 10 | 22.6 | 23.4 | 22.6 | 25.5 | 1.0x |
| memory_per_tab.total_1_pages_mb | 10 | 104.0 | 104.6 | 103.6 | 104.4 | 1.0x |
| memory_per_tab.total_5_pages_mb | 10 | 194.7 | 210.0 | 195.6 | 211.5 | 1.0x |
| memory_per_tab.total_9_pages_mb | 10 | 284.4 | 286.1 | 284.1 | 300.3 | 1.0x |

## Hitch proxy

Main-thread time lost to stalls over 16.7 ms, in ms per second of each flow's measured time, and the longest single stall.

| Flow | before | after | longest stall before (ms) | after (ms) |
|---|---|---|---|---|
| command_large_library | 925.8 | 490.7 | 711.6 | 67.8 |
| downloads_panel | 243.6 | 16.3 | 55.3 | 51.0 |
| sidebar_many_favorites_narrow | 8.5 | 5.9 | 27.6 | 21.3 |
| split_open_4 | 689.5 | 343.2 | 162.9 | 95.1 |
| tab_open_unloaded | 433.8 | 246.3 | 78.6 | 43.6 |
| tab_switch_warm | 368.0 | 0.0 | 43.2 | 0.0 |
| launch_restore_single | 446.9 | 395.6 | 188.4 | 99.9 |
| launch_restore_split4 | 561.0 | 413.8 | 326.3 | 144.9 |
| memory_per_tab | 380.2 | 249.6 | 294.4 | 285.8 |

## Method

- Machine: MacBookAir10,1 (M1, 8 cores), macOS 26.6.2 (25G83), release builds, `LOOM_BUILD_JOBS=3`.
- Each side ran `scripts/perf/run.sh` with `BENCH_ARGS="--runs 12 --memory-runs 10"`: 20 measured iterations per in-process flow (10 for `command_large_library`, the harness's own count), 12 launches per launch scenario, 10 memory runs per page count (1, 5 and 9 pages).
- Every window is hidden: the in-process flows run in hidden test windows and the packaged app runs with `--background-check`. Nothing is drawn to a display.
- Pages are the harness's own synthetic fixture pages served from 127.0.0.1.
- The hitch proxy and the stall counts come from a main-thread watchdog. They are a proxy for hitches, not a display measurement.
- One-minute load average when each flow or scenario started:

| Flow or scenario | before | after |
|---|---|---|
| command_large_library | 4.51 | 3.27 |
| downloads_panel | 3.80 | 2.99 |
| sidebar_many_favorites_narrow | 3.66 | 2.99 |
| split_open_4 | 3.44 | 2.83 |
| tab_open_unloaded | 3.25 | 2.69 |
| tab_switch_warm | 3.15 | 2.63 |
| launch_restore_single | 3.15 | 2.63 |
| launch_restore_split4 | 4.31 | 3.27 |
| memory_per_tab | 4.03 | 3.00 |

## What the numbers do not show

- Frames on a display: no window was visible, so compositing, animation and scrolling smoothness are not measured.
- Real sites: only local fixture pages were loaded, with no network latency, heavy scripts or media.
- Other machines or a busy one: one M1 Air at a low load average; the baseline in [baseline.md](baseline.md) was taken under a much higher load and is not comparable with these columns.
- Run-to-run variance across sessions: each side was measured once, back to back; small ratios (within about 10 percent, such as the sidebar rows and memory) are not a difference.
- Long sessions: memory is measured shortly after launch with up to 9 pages, not after hours of use.
