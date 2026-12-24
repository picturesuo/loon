# Loon versus Arc on real sites

Loon's earlier figures ([baseline.md](baseline.md), [before-after.md](before-after.md)) come from its own test pages. This
page measures Loon on twenty public pages that need no sign-in, with the method meant to run the same steps in Arc,
Chrome, Brave and Safari. So far only Loon has been measured this way. Arc stopped working before it was, so its column
holds its published figures, which were taken on a different Mac with local test pages, and **no row below is a
like-for-like comparison**.

## Method

`scripts/perf/realsites.py` runs each scenario from a clean launch, three times, and reports the median. Its
docstring is the full method. In short:

- **Pages.** The same fixed list of 20 public pages in the same order for every browser: Wikipedia, Apple, MDN,
  GitHub, Hacker News, BBC News, The Verge, Stack Overflow, YouTube, Python docs, The New York Times, Ars Technica,
  weather.gov, ESPN, Figma, CNN, the WebKit blog, a Reddit forum, Amazon and Google Maps. One tab is the first page,
  ten tabs the first ten. A page counts once it reports loaded, then the run waits 15 s for late scripts and ads.
- **Memory.** Physical footprint (`ri_phys_footprint`, what Activity Monitor calls Memory) summed over the app and
  every process it is responsible for: its WebKit content, network and GPU helpers. Taken with 1, 10 and 20 pages
  open, and again 15 s after closing the 20-page window back to its first page.
- **Launch to first page.** From starting the binary to the first page reporting loaded, in the 1-page launch.
- **Idle.** Ten pages, 30 s to settle, then CPU time and wakeups over 5 minutes from `proc_pid_rusage`, which needs no
  administrator rights. CPU is a percentage of one core.
- **Tab switch.** After the idle window, each of the ten pages is shown once in turn.
- **Speedometer 3.1** from browserbench.org, started automatically, its score read from the page.

Loon runs through its hidden background check, each launch on its own throwaway library that is deleted afterwards,
so nothing appears on screen. That has three consequences:

1. **Speedometer cannot run in Loon this way.** A hidden check shows no page, so every page sees `document.hidden`
   and gets no animation frames. A probe page counted 0 animation frames in 10 seconds, and Speedometer showed no score
   within 15 minutes. The script now records Speedometer as not run for Loon; it needs a visible window.
2. **Idle is a ceiling.** The hidden check stops WebKit from suspending background pages, though WebKit still
   throttles their timers. In a shown window WebKit may also suspend them.
3. **Tab switch is Loon's own interval** from selecting a tab to the shell reporting it shown, not time to pixels.
   Arc's published figure is a key press to the page's second animation frame.

Loon's automatic page sleep, which unloads background pages under memory pressure or after a while unseen, does not
run in hidden checks, so the memory figures are with every page loaded.

Arc, Chrome, Brave and Safari are driven through AppleScript in their own installs: the script quits the browser,
relaunches it, opens the pages in a new window and closes that window afterwards. Their runs need the browser's
owner present, since they take over the browser for about an hour each.

Real sites change from day to day, so this is a probe to run when its coverage changes, not part of every change's
checks. It runs locally with reserved capacity, never in a hosted workflow.

## Machine

MacBook Air (M1, `MacBookAir10,1`), 8 cores, 16 GB, macOS 26.6.2, on December 11, 2026. The Mac was busy with other
work: the one-minute load average was 23.3 at the start, peaked at 64.5 during the first 10-page load and ended at
10.8. Loon was built in release configuration; the raw results record the binary's SHA-256.

## Results

| Measure | Loon, real sites | Arc, published (local test pages, M2 Max) |
|---|---|---|
| Memory, 1 tab (MB) | 188 | 264 |
| Memory, 10 tabs (MB) | 1,362 | 586 |
| Memory, 20 tabs (MB) | 3,703 | 828 |
| Memory, back to 1 tab from 20 (MB) | 234 | 318 |
| Launch to window ready (ms) | 448 | 2,481 (to window on screen, cold) |
| Launch to first page loaded (ms) | 4,270 | - |
| Idle CPU, 10 tabs (% of one core) | 3.95 | 0.43 (20 tabs) |
| Idle wakeups, 10 tabs (per s) | 166.3 | 10.9 (20 tabs) |
| Tab switch, 10 tabs (ms, median) | 9.1 | 36 |
| Speedometer 3.1 (score) | not measured (hidden window) | 34.8 |

Loon's figures are medians of three runs; every run loaded all of its pages. Raw results, with each run's per-process
breakdown and load average, are in [versus-arc-loon.json](versus-arc-loon.json).

What the runs show about Loon itself:

- **Memory grows by about 180 MB per real page.** Web content processes hold almost all of it: 3.3 GB of the
  3.7 GB at 20 tabs. The app process itself stays at 50 to 90 MB, the network helper under 100 MB and the GPU helper
  under 160 MB. The three 10-tab runs spread from 1,310 to 1,854 MB; the highest was the first, under a load average
  of 64.
- **Closing back to one tab returns the memory.** 20 tabs fell to 231 to 277 MB, within 90 MB of a fresh one-tab
  launch.
- **Launch.** The first launch after the build took 2.9 s to a ready window; the next two took 340 and 448 ms.
- **Tab switches** had a median of 9.1 ms; the slowest of the 30 took 332 ms, under a load average above 20.

## Where the published Arc figures come from

Arc's column is from the Cra browser project's cross-browser benchmark, [crabrowser.app/benchmarks](https://crabrowser.app/benchmarks),
whose method is in the [xbench README](https://github.com/VictorKildahl/cra/tree/main/scripts/perf/xbench). It used
Arc 1.173.1 on a MacBook Pro (M2 Max, 32 GB, macOS 26.7.2), measured on November 15 and 16, 2026, each figure the
median of five runs from a fresh profile copy in a 1440 × 900 window, with local test pages rather than real sites.
Memory there is the same physical footprint summed over the process tree. Idle is the difference of two readings
20 s apart, about 100 s after the first tab. The README notes Arc's memory read 40 to 80 MB lower at night than in the
evening.

Because the pages, the Mac and the definitions differ, the gaps in the memory and idle rows may come from the method
rather than the browsers.

## Not yet measured

- Chrome, Brave and Safari on these pages, on this Mac. Arc stopped working on December 22, 2026, before a run here
  finished, so it can no longer be measured.
- Speedometer 3.1 in Loon, which needs a visible window.
- An earlier attempt to drive Arc could not get hold of its incognito window, so no Arc run finished. Chrome finished
  one 1-page reading, 684 MB, in a profile with its owner's extensions, which is not comparable either.
