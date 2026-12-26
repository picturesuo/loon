#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Measures Loon, and with --browser also Arc, Chrome, Brave or Safari, on twenty public pages that need no sign-in.

    scripts/perf/realsites.py --out FILE.json [--browser loon|arc|chrome|brave|safari] [--app macOS/.build/app/Loon.app]
                              [--runs 3] [--speedometer-runs 3] [--idle-seconds 300] [--only SCENARIO ...]
    scripts/perf/realsites.py --summarize FILE.json [FILE.json ...]   # markdown tables of earlier results

Every run starts from a clean launch. Scenarios:

  memory        physical footprint of the browser and every process it is responsible for (its WebKit or
                Chromium helpers) with the first 1, 10 and 20 pages of SITES open, and, in the 20-page launch,
                again after closing back to the first page. The 1-page launch also gives launch to first page.
  idle          the same launch with 10 pages, settled, then CPU time and wakeups over --idle-seconds read
                with proc_pid_rusage (no sudo); afterwards each page is shown once in turn (tab switch).
  speedometer   Speedometer 3.1 from browserbench.org, started automatically, its score read from the page.

Loon runs hidden through its background check (--hold, with SIGUSR1 to show each tab once and SIGUSR2 to close
all but the first), each launch on its own disposable library whose WebKit data is deleted afterwards. A hidden
check turns WebKit's inactive scheduling off, so its web content processes are never suspended, but every page is
still hidden to itself: document.hidden is true, requestAnimationFrame never fires and timers are throttled. Loon's
idle figures are therefore those of ten background tabs that are throttled but never suspended, a ceiling for a shown
window, whose background tabs WebKit may also suspend. Speedometer needs animation frames, so it gives no score in a
hidden window and is not run for Loon. Loon's tab switch is the shell's TabSwitch interval, not time to pixels.

Arc, Chrome, Brave and Safari run in the person's own installs and are driven through AppleScript (JavaScript for Automation):
the script quits the browser, launches it, opens the pages in a new window (an incognito one in Arc) and closes
that window afterwards. Their tab switch is the round trip of a scripted "select tab", which is not comparable
with Loon's interval. Arc, Chrome and Brave report whether a tab is loading; Safari's tab counts as loaded once its source
has arrived. Reading Speedometer's score runs JavaScript in the page, which Chrome, Brave and Safari allow only with
"Allow JavaScript from Apple Events" turned on; without it the score is recorded as refused and the rest still runs.

Real sites change from day to day, so this is a probe run when its coverage changes, never part of every
change's checks. Uses only the Python standard library and scripts/perf/bench.py.
"""

import argparse
import ctypes
import hashlib
import json
import os
import platform
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bench  # noqa: E402

# Fixed so that every browser and every run opens the same pages, in this order: 1 tab is the first, 10 the first ten.
SITES = [
    "https://en.wikipedia.org/wiki/Common_loon",
    "https://www.apple.com/macbook-air/",
    "https://developer.mozilla.org/en-US/docs/Web/JavaScript",
    "https://github.com/WebKit/WebKit",
    "https://news.ycombinator.com/",
    "https://www.bbc.com/news",
    "https://www.theverge.com/",
    "https://stackoverflow.com/questions",
    "https://www.youtube.com/",
    "https://docs.python.org/3/library/index.html",
    "https://www.nytimes.com/",
    "https://arstechnica.com/",
    "https://www.weather.gov/",
    "https://www.espn.com/",
    "https://www.figma.com/",
    "https://www.cnn.com/",
    "https://webkit.org/blog/",
    "https://www.reddit.com/r/macapps/",
    "https://www.amazon.com/",
    "https://www.google.com/maps",
]
SPEEDOMETER = "https://browserbench.org/Speedometer3.1/?startAutomatically=true"
# An invalid run shows "Error" in the same element.
SCORE_SELECTOR = "#summary.valid #result-number, #summary.invalid #result-number"
COUNTS = (1, 10, 20)
SETTLE_S = 15          # after the last page reports loaded: late scripts, ads and images
IDLE_SETTLE_S = 30     # before the idle window opens
CLOSE_SETTLE_S = 15    # after closing back to one page, for helpers to exit and memory to be returned
LOAD_TIMEOUT_S = 900
SPEEDOMETER_TIMEOUT_S = 20 * 60
SCENARIOS = ("memory", "idle", "speedometer")


class Usage:
    """CPU time and wakeups of a process family from proc_pid_rusage (rusage_info_v4), and its physical footprint."""

    USER, SYSTEM, IDLE_WAKEUPS, INTERRUPT_WAKEUPS = 16, 24, 32, 40  # byte offsets after the 16-byte uuid

    def __init__(self):
        self.memory = bench.Memory()

        class Timebase(ctypes.Structure):
            _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]

        timebase = Timebase()
        self.memory.lib.mach_timebase_info(ctypes.byref(timebase))
        # ri_user_time and ri_system_time are in Mach absolute time units, which on Apple silicon are not nanoseconds.
        self.ns_per_tick = timebase.numer / timebase.denom

    def read(self, pid):
        buffer = ctypes.create_string_buffer(4096)
        if self.memory.lib.proc_pid_rusage(pid, bench.Memory.RUSAGE_INFO_V4, buffer) != 0:
            return None

        def field(offset):
            return int.from_bytes(buffer.raw[offset:offset + 8], "little")

        return {"cpu_ns": (field(self.USER) + field(self.SYSTEM)) * self.ns_per_tick,
                "wakeups": field(self.IDLE_WAKEUPS) + field(self.INTERRUPT_WAKEUPS),
                "footprint": field(bench.Memory.PHYS_FOOTPRINT_OFFSET)}

    def snapshot(self, app_pid):
        return {pid: reading for pid in self.memory.family(app_pid) if (reading := self.read(pid)) is not None}

    def footprint(self, app_pid, app_name):
        total, by_name = 0, {}
        for pid, reading in self.snapshot(app_pid).items():
            total += reading["footprint"]
            name = app_name if pid == app_pid else self.memory.name(pid)
            by_name[name] = by_name.get(name, 0) + reading["footprint"] / 2**20
        return total / 2**20, by_name, len(by_name)

    @staticmethod
    def idle(before, after, seconds):
        """CPU percent of one core and wakeups per second over the window, from processes alive at both ends."""
        common = set(before) & set(after)
        cpu = sum(after[p]["cpu_ns"] - before[p]["cpu_ns"] for p in common)
        wakeups = sum(after[p]["wakeups"] - before[p]["wakeups"] for p in common)
        return {"cpu_percent": cpu / (seconds * 1e9) * 100, "wakeups_per_s": wakeups / seconds,
                "processes": len(common), "processes_started": len(set(after) - set(before)),
                "processes_ended": len(set(before) - set(after))}


# MARK: Loon

class LoonSession:
    def __init__(self, driver, label, urls, hold=True, await_selector=None, timeout=LOAD_TIMEOUT_S):
        self.driver = driver
        app = driver.app
        self.library = driver.libraries.make(label)
        self.receipt_path, self.flow = app.next_paths(label)
        args = [app.binary, "--background-check", self.receipt_path, "--data-dir", self.library]
        if hold:
            args.append("--hold")
        if await_selector:
            args += ["--await-element", await_selector]
        env = dict(os.environ, LOON_FLOW_LOG=self.flow)
        self.t0 = time.time_ns()
        self.process = bench.Spawned(args + list(urls), env)
        self.pid = self.process.pid
        self.urls = list(urls)
        deadline = time.time() + timeout
        while not os.path.exists(self.receipt_path):
            if self.process.poll() is not None:
                raise bench.BenchError(f"{label}: Loon exited ({self.process.returncode}) before its receipt")
            if time.time() > deadline:
                self.stop()
                raise bench.BenchError(f"{label}: no receipt within {timeout} s")
            time.sleep(0.2)
        time.sleep(0.2)
        self.receipt = bench.read_json(self.receipt_path) or {}
        driver.libraries.note(self.receipt)

    def pages(self):
        """How many of the opened pages committed without an error or crash, and the hosts that did not."""
        tabs = self.receipt.get("tabs") or []
        failed = [url for url, tab in zip(self.urls, tabs)
                  if tab.get("error") or tab.get("crashed") or not tab.get("committedNavigations")]
        failed += self.urls[len(tabs):]
        return {"opened": len(self.urls), "loaded": len(self.urls) - len(failed),
                "not_loaded": [url.split("/")[2] for url in failed]}

    def launch_metrics(self):
        try:
            metrics = bench.launch_metrics(self.t0, bench.read_flow(self.flow), 1)
        except bench.BenchError:
            return None
        return {key: metrics[key] for key in ("spawn_to_main_ms", "spawn_to_window_ready_ms", "spawn_to_pages_loaded_ms")}

    def _command(self, number, done_event, timeout=120):
        since = time.time_ns()
        os.kill(self.pid, number)
        deadline = time.time() + timeout
        while time.time() < deadline:
            if any(e["name"] == done_event and e["wall_ns"] >= since for e in bench.read_flow(self.flow)):
                return since
            time.sleep(0.2)
        raise bench.BenchError(f"Loon did not report {done_event} within {timeout} s")

    def switch_all(self):
        since = self._command(signal.SIGUSR1, "CheckSwitchedAll")
        return [e["duration_ns"] / 1e6 for e in bench.read_flow(self.flow)
                if e["name"] == "TabSwitch" and e["kind"] == "end" and e["wall_ns"] >= since and "duration_ns" in e]

    def close_to_one(self):
        self._command(signal.SIGUSR2, "CheckClosedToOne")

    def score(self):
        awaited = self.receipt.get("awaited") or [None]
        return awaited[0]

    def stop(self):
        helpers = [pid for pid in self.driver.usage.memory.family(self.pid) if pid != self.pid]
        bench.stop_family(self.process, helpers)
        # The helpers let go of the store shortly after the app goes.
        time.sleep(1)
        problem = self.driver.libraries.discard(self.library)
        if problem:
            raise bench.BenchError(problem)


class LoonDriver:
    name = "Loon"

    def __init__(self, app_path, work, usage):
        self.app = bench.App(app_path, work)
        self.libraries = bench.Libraries(self.app, work)
        self.usage = usage

    def open(self, label, urls, **options):
        return LoonSession(self, label, urls, **options)

    def describe(self):
        with open(self.app.binary, "rb") as handle:
            digest = hashlib.sha256(handle.read()).hexdigest()
        return {"app": "Loon", "bundle_id": self.app.bundle_id, "binary_sha256": digest,
                "git_head": git("rev-parse", "HEAD"), "git_dirty": git("status", "--porcelain") != "",
                "mode": "hidden background check (--hold), pages kept running"}

    def finish(self):
        problems = self.libraries.discard_all()
        leftovers = self.libraries.leftover_stores()
        return {"profiles": len(self.libraries.profiles), "problems": problems, "leftover_stores": len(leftovers)}


# MARK: Arc, Chrome, Brave and Safari through JavaScript for Automation

def jxa(script, timeout=120):
    result = subprocess.run(["osascript", "-l", "JavaScript", "-e", script], capture_output=True, text=True,
                            timeout=timeout)
    if result.returncode != 0:
        raise bench.BenchError(f"osascript: {result.stderr.strip()}")
    return json.loads(result.stdout) if result.stdout.strip() else None


class ScriptedSession:
    def __init__(self, driver, label, urls, timeout=LOAD_TIMEOUT_S, **_):
        self.driver = driver
        self.urls = list(urls)
        driver.quit()
        self.t0 = time.time_ns()
        subprocess.run(["open", "-g", "-a", driver.app_path], check=True)
        self.pid = driver.wait_for_pid()
        # A browser just started may not answer scripts yet.
        for attempt in range(60):
            try:
                driver.open_window(self.urls[:1])
                break
            except bench.BenchError:
                if attempt == 59:
                    raise
                time.sleep(0.5)
        self.first_loaded_ms = None
        deadline = time.time() + timeout
        while time.time() < deadline:
            if driver.loaded_count() >= 1:
                self.first_loaded_ms = (time.time_ns() - self.t0) / 1e6
                break
            time.sleep(0.05)
        for url in self.urls[1:]:
            driver.add_tab(url)
            while time.time() < deadline and driver.loaded_count() < driver.tab_count():
                time.sleep(0.2)
        self.loaded = driver.loaded_count()

    def pages(self):
        return {"opened": len(self.urls), "loaded": self.loaded, "not_loaded": []}

    def launch_metrics(self):
        return {"spawn_to_pages_loaded_ms": self.first_loaded_ms} if self.first_loaded_ms else None

    def switch_all(self):
        return self.driver.switch_all()

    def close_to_one(self):
        self.driver.close_all_but_first()

    def score(self):
        deadline = time.time() + SPEEDOMETER_TIMEOUT_S
        while time.time() < deadline:
            text = self.driver.evaluate(
                f"(function () {{ const e = document.querySelector({json.dumps(SCORE_SELECTOR)});"
                " return e ? e.textContent.trim() : '' }})()")
            if text:
                return text
            time.sleep(5)
        return None

    def stop(self):
        self.driver.close_window()
        self.driver.quit()


class ScriptedDriver:
    """What the scripted browsers share; the subclasses name the AppleScript each one understands."""

    name = app_path = process_name = None

    def __init__(self, usage):
        self.usage = usage

    def open(self, label, urls, **options):
        return ScriptedSession(self, label, urls, **options)

    def running_pids(self):
        result = subprocess.run(["pgrep", "-x", self.process_name], capture_output=True, text=True)
        return [int(pid) for pid in result.stdout.split()]

    def wait_for_pid(self, timeout=60):
        deadline = time.time() + timeout
        while time.time() < deadline:
            pids = self.running_pids()
            if pids:
                return pids[0]
            time.sleep(0.01)
        raise bench.BenchError(f"{self.name} did not start")

    def quit(self, timeout=60):
        if not self.running_pids():
            return
        jxa(f'Application("{self.name}").quit()')
        deadline = time.time() + timeout
        while self.running_pids() and time.time() < deadline:
            time.sleep(0.2)
        if self.running_pids():
            raise bench.BenchError(f"{self.name} did not quit")

    def window(self):
        return f'Application("{self.name}").windows.byId({json.dumps(self.window_id)})'

    def describe(self):
        version = subprocess.run(["defaults", "read", os.path.join(self.app_path, "Contents", "Info"),
                                  "CFBundleShortVersionString"], capture_output=True, text=True).stdout.strip()
        return {"app": self.name, "version": version, "mode": "the person's own install, scripted with AppleScript"}

    def finish(self):
        return {}

    def switch_all(self):
        return jxa(f"""
            const w = {self.window()}; const n = w.tabs.length; const times = [];
            for (let i = 0; i <= n; i++) {{ const t = Date.now(); {self.select_tab('w', 'i % n')}; times.push(Date.now() - t); delay(0.3); }}
            JSON.stringify(times)""", timeout=300)


class ArcDriver(ScriptedDriver):
    name, app_path, process_name = "Arc", "/Applications/Arc.app", "Arc"

    def open_window(self, urls):
        self.window_id = jxa(f"""
            const arc = Application("Arc"); const before = arc.windows.id();
            arc.windows.push(arc.Window({{incognito: true}})); delay(0.5);
            const id = arc.windows.id().find(i => !before.includes(i));
            arc.windows.byId(id).tabs.push(arc.Tab({{url: {json.dumps(urls[0])}}}));
            JSON.stringify(id)""")

    def add_tab(self, url):
        jxa(f"""const arc = Application("Arc"); const w = {self.window()};
            const t = arc.Tab({{url: {json.dumps(url)}}}); w.tabs.push(t); null""")

    def tab_count(self):
        return jxa(f"JSON.stringify({self.window()}.tabs.length)")

    def loaded_count(self):
        return jxa(f"JSON.stringify({self.window()}.tabs().filter(t => !t.loading() && t.url().startsWith('http')).length)")

    def select_tab(self, window, index):
        return f"{window}.tabs[{index}].select()"

    def evaluate(self, script):
        # Arc hands back the script's value already encoded as JSON.
        encoded = jxa(f"JSON.stringify({self.window()}.activeTab.execute({{javascript: {json.dumps(script)}}}))")
        return json.loads(encoded) if encoded else encoded

    def close_all_but_first(self):
        jxa(f"const w = {self.window()}; while (w.tabs.length > 1) w.tabs[w.tabs.length - 1].close(); null")

    def close_window(self):
        jxa(f"{self.window()}.close(); null")


class ChromeDriver(ArcDriver):
    name, app_path, process_name = "Google Chrome", "/Applications/Google Chrome.app", "Google Chrome"

    def open_window(self, urls):
        self.window_id = jxa(f"""
            const chrome = Application("Google Chrome"); const before = chrome.windows.id();
            chrome.windows.push(chrome.Window()); delay(0.5);
            const id = chrome.windows.id().find(i => !before.includes(i));
            chrome.windows.byId(id).activeTab.url = {json.dumps(urls[0])};
            JSON.stringify(id)""")

    def window(self):
        return f'Application("Google Chrome").windows.byId({json.dumps(self.window_id)})'

    def add_tab(self, url):
        jxa(f"""const chrome = Application("Google Chrome"); const w = {self.window()};
            w.tabs.push(chrome.Tab({{url: {json.dumps(url)}}})); null""")

    def select_tab(self, window, index):
        return f"{window}.activeTabIndex = ({index}) + 1"

    def evaluate(self, script):
        return jxa(f"JSON.stringify({self.window()}.activeTab.execute({{javascript: {json.dumps(script)}}}))")


class BraveDriver(ChromeDriver):
    name, app_path, process_name = "Brave Browser", "/Applications/Brave Browser.app", "Brave Browser"

    def open_window(self, urls):
        self.window_id = jxa(f"""
            const brave = Application("Brave Browser"); const before = brave.windows.id();
            brave.windows.push(brave.Window()); delay(0.5);
            const id = brave.windows.id().find(i => !before.includes(i));
            brave.windows.byId(id).activeTab.url = {json.dumps(urls[0])};
            JSON.stringify(id)""")

    def window(self):
        return f'Application("Brave Browser").windows.byId({json.dumps(self.window_id)})'

    def add_tab(self, url):
        jxa(f"""const brave = Application("Brave Browser"); const w = {self.window()};
            w.tabs.push(brave.Tab({{url: {json.dumps(url)}}})); null""")


class SafariDriver(ScriptedDriver):
    name, app_path, process_name = "Safari", "/Applications/Safari.app", "Safari"

    def open_window(self, urls):
        self.window_id = jxa(f"""
            const safari = Application("Safari"); const before = safari.windows.id();
            safari.Document().make(); delay(0.5);
            const id = safari.windows.id().find(i => !before.includes(i));
            safari.windows.byId(id).currentTab.url = {json.dumps(urls[0])};
            JSON.stringify(id)""")

    def add_tab(self, url):
        jxa(f"""const safari = Application("Safari"); const w = {self.window()};
            w.tabs.push(safari.Tab({{url: {json.dumps(url)}}})); null""")

    def tab_count(self):
        return jxa(f"JSON.stringify({self.window()}.tabs.length)")

    def loaded_count(self):
        # Safari's scripting has no loading flag; a tab's source is empty until its document has arrived.
        return jxa(f"""JSON.stringify({self.window()}.tabs().filter(t => {{
                try {{ return (t.source() || "").length > 0; }} catch (e) {{ return false; }}
            }}).length)""")

    def select_tab(self, window, index):
        return f"{window}.currentTab = {window}.tabs[{index}]"

    def evaluate(self, script):
        return jxa(f"""const safari = Application("Safari");
            JSON.stringify(safari.doJavaScript({json.dumps(script)}, {{in: {self.window()}.currentTab}}))""")

    def close_all_but_first(self):
        jxa(f"const w = {self.window()}; while (w.tabs.length > 1) w.tabs[w.tabs.length - 1].close(); null")

    def close_window(self):
        jxa(f"{self.window()}.close(); null")


# MARK: Scenarios

def memory_scenario(driver, usage, runs, save):
    scenario = {"counts": list(COUNTS), "runs": [], "failed_runs": [], "load_average_start": os.getloadavg()[0],
                "date": bench.now()}
    for run in range(runs):
        for count in COUNTS:
            label = f"memory-{count}-{run + 1}"
            try:
                session = driver.open(label, SITES[:count])
            except (bench.BenchError, subprocess.SubprocessError) as error:
                scenario["failed_runs"].append({"run": run + 1, "pages": count, "reason": str(error)})
                print(f"realsites: {label} failed: {error}", file=sys.stderr)
                continue
            try:
                time.sleep(SETTLE_S)
                total, by_name, processes = usage.footprint(session.pid, driver.name)
                record = {"run": run + 1, "pages": count, "total_mb": total, "by_name_mb": by_name,
                          "processes": processes, "page_state": session.pages(),
                          "load_average": os.getloadavg()[0]}
                if count == 1:
                    record["launch"] = session.launch_metrics()
                if count == COUNTS[-1]:
                    session.close_to_one()
                    time.sleep(CLOSE_SETTLE_S)
                    after, after_by_name, after_processes = usage.footprint(session.pid, driver.name)
                    record.update({"after_close_mb": after, "after_close_by_name_mb": after_by_name,
                                   "after_close_processes": after_processes})
                scenario["runs"].append(record)
                print(f"realsites: {driver.name} {count} pages run {run + 1}: {total:.0f} MB"
                      + (f", {record['after_close_mb']:.0f} MB after closing to 1" if "after_close_mb" in record else ""),
                      file=sys.stderr)
            except (bench.BenchError, subprocess.SubprocessError) as error:
                scenario["failed_runs"].append({"run": run + 1, "pages": count, "reason": str(error)})
                print(f"realsites: {label} failed: {error}", file=sys.stderr)
            finally:
                session.stop()
            save(scenario)
    scenario["complete"] = True
    save(scenario)


def idle_scenario(driver, usage, runs, seconds, save):
    scenario = {"pages": 10, "seconds": seconds, "runs": [], "failed_runs": [], "load_average_start": os.getloadavg()[0],
                "date": bench.now()}
    for run in range(runs):
        label = f"idle-{run + 1}"
        try:
            session = driver.open(label, SITES[:10])
        except (bench.BenchError, subprocess.SubprocessError) as error:
            scenario["failed_runs"].append({"run": run + 1, "reason": str(error)})
            continue
        try:
            time.sleep(IDLE_SETTLE_S)
            load = os.getloadavg()[0]
            before = usage.snapshot(session.pid)
            time.sleep(seconds)
            after = usage.snapshot(session.pid)
            record = dict(Usage.idle(before, after, seconds), run=run + 1, load_average=load,
                          page_state=session.pages())
            record["tab_switch_ms"] = session.switch_all()
            scenario["runs"].append(record)
            print(f"realsites: {driver.name} idle run {run + 1}: {record['cpu_percent']:.1f}% CPU, "
                  f"{record['wakeups_per_s']:.0f} wakeups/s, tab switch median "
                  f"{statistics.median(record['tab_switch_ms']) if record['tab_switch_ms'] else float('nan'):.1f} ms",
                  file=sys.stderr)
        except (bench.BenchError, subprocess.SubprocessError) as error:
            scenario["failed_runs"].append({"run": run + 1, "reason": str(error)})
        finally:
            session.stop()
        save(scenario)
    scenario["complete"] = True
    save(scenario)


def speedometer_scenario(driver, runs, save):
    scenario = {"url": SPEEDOMETER, "runs": [], "failed_runs": [], "load_average_start": os.getloadavg()[0],
                "date": bench.now()}
    if isinstance(driver, LoonDriver):
        # Measured: a hidden check's page saw 0 animation frames in 10 s, and Speedometer gave no score in 15 minutes.
        scenario["not_run"] = "Loon's hidden check shows no page, so pages get no animation frames"
        scenario["complete"] = True
        save(scenario)
        return
    for run in range(runs):
        load = os.getloadavg()[0]
        try:
            session = driver.open(f"speedometer-{run + 1}", [SPEEDOMETER], hold=False, await_selector=SCORE_SELECTOR,
                                  timeout=SPEEDOMETER_TIMEOUT_S)
        except (bench.BenchError, subprocess.SubprocessError) as error:
            scenario["failed_runs"].append({"run": run + 1, "reason": str(error)})
            continue
        try:
            try:
                text = session.score()
            except bench.BenchError as error:
                scenario["failed_runs"].append({"run": run + 1, "reason": str(error)})
                print(f"realsites: {driver.name} Speedometer 3.1 run {run + 1}: {error}", file=sys.stderr)
                break
            try:
                score = float(text)
            except (TypeError, ValueError):
                score = None
            entry = {"run": run + 1, "score": score, "shown": text, "load_average": load}
            (scenario["runs"] if score is not None else scenario["failed_runs"]).append(entry)
            print(f"realsites: {driver.name} Speedometer 3.1 run {run + 1}: {text}", file=sys.stderr)
            if score is None:
                # A run that gave no score would give none again; each costs up to 20 minutes.
                break
        finally:
            if isinstance(session, LoonSession):
                session.process.wait(timeout=60)
                problem = driver.libraries.discard(session.library)
                if problem:
                    scenario["failed_runs"].append({"run": run + 1, "reason": problem})
            else:
                session.stop()
        save(scenario)
    scenario["complete"] = True
    save(scenario)


# MARK: Summary

def median(values):
    values = [v for v in values if v is not None]
    return statistics.median(values) if values else None


def summarize(results):
    def cell(value, digits=0, unit=""):
        return "-" if value is None else f"{value:,.{digits}f}{unit}"

    names = [r["meta"]["browser"]["app"] for r in results]
    lines = ["| Measure | " + " | ".join(names) + " |", "|---|" + "---|" * len(names)]

    def row(label, values):
        lines.append(f"| {label} | " + " | ".join(values) + " |")

    def memory_runs(r):
        return r["scenarios"].get("memory", {}).get("runs", [])

    for count in COUNTS:
        row(f"Memory, {count} tab{'s' if count > 1 else ''} (MB)",
            [cell(median(x["total_mb"] for x in memory_runs(r) if x["pages"] == count)) for r in results])
    row("Memory, back to 1 tab from 20 (MB)",
        [cell(median(x.get("after_close_mb") for x in memory_runs(r) if x["pages"] == COUNTS[-1])) for r in results])
    row("Launch to first page loaded (ms)",
        [cell(median((x.get("launch") or {}).get("spawn_to_pages_loaded_ms") for x in memory_runs(r) if x["pages"] == 1))
         for r in results])

    def idle_runs(r):
        return r["scenarios"].get("idle", {}).get("runs", [])

    row("Idle CPU, 10 tabs (% of one core)", [cell(median(x["cpu_percent"] for x in idle_runs(r)), 2) for r in results])
    row("Idle wakeups, 10 tabs (per s)", [cell(median(x["wakeups_per_s"] for x in idle_runs(r)), 1) for r in results])
    row("Tab switch, 10 tabs (ms, median)",
        [cell(median(t for x in idle_runs(r) for t in x.get("tab_switch_ms", [])), 1) for r in results])
    row("Speedometer 3.1 (score, median)",
        [cell(median(x["score"] for x in r["scenarios"].get("speedometer", {}).get("runs", [])), 2) for r in results])
    out = ["\n".join(lines), ""]
    for r in results:
        meta = r["meta"]
        runs = {name: (len(s.get("runs", [])), len(s.get("failed_runs", []))) for name, s in r["scenarios"].items()}
        out.append(f"- {meta['browser']['app']}: {meta['date']}, {meta['hw_model']}, {meta['os_version']}, load average "
                   f"{meta['load_average_start']:.1f} at start; runs ok/failed: "
                   + ", ".join(f"{name} {ok}/{bad}" for name, (ok, bad) in runs.items()))
    return "\n".join(out)


def git(*args):
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    try:
        return subprocess.run(["git", "-C", root, *args], capture_output=True, text=True, check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        return "unknown"


def main():
    parser = argparse.ArgumentParser(description="Measures browsers on real public pages.")
    parser.add_argument("--out")
    parser.add_argument("--browser", choices=("loon", "arc", "chrome", "brave", "safari"), default="loon")
    parser.add_argument("--app", default=os.path.join(bench.ROOT, "macOS", ".build", "app", "Loon.app"))
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("--speedometer-runs", type=int, default=3)
    parser.add_argument("--idle-seconds", type=int, default=300)
    parser.add_argument("--only", action="append", choices=SCENARIOS)
    parser.add_argument("--summarize", nargs="+", metavar="FILE")
    options = parser.parse_args()
    if options.summarize:
        print(summarize([bench.read_json(path) for path in options.summarize]))
        return 0
    if not options.out:
        parser.error("--out is required")

    usage = Usage()
    work = tempfile.mkdtemp(prefix="loon-realsites.")
    driver = {"loon": lambda: LoonDriver(options.app, work, usage), "arc": lambda: ArcDriver(usage), "chrome": lambda: ChromeDriver(usage),
              "brave": lambda: BraveDriver(usage),
              "safari": lambda: SafariDriver(usage)}[options.browser]()
    report = {"meta": {"browser": driver.describe(), "date": bench.now(),
                       "os_version": f"macOS {platform.mac_ver()[0]}",
                       "hw_model": subprocess.run(["sysctl", "-n", "hw.model"], capture_output=True, text=True).stdout.strip(),
                       "memory_gb": int(subprocess.run(["sysctl", "-n", "hw.memsize"], capture_output=True,
                                                       text=True).stdout.strip() or 0) / 2**30,
                       "cpu_count": os.cpu_count(), "load_average_start": os.getloadavg()[0], "sites": SITES,
                       "settle_s": SETTLE_S, "idle_settle_s": IDLE_SETTLE_S, "close_settle_s": CLOSE_SETTLE_S},
              "scenarios": {}}

    def saver(name):
        def save(scenario):
            report["scenarios"][name] = scenario
            bench.write_atomically(options.out, report)
        return save

    wanted = [name for name in SCENARIOS if not options.only or name in options.only]
    try:
        if "memory" in wanted:
            memory_scenario(driver, usage, options.runs, saver("memory"))
        if "idle" in wanted:
            idle_scenario(driver, usage, options.runs, options.idle_seconds, saver("idle"))
        if "speedometer" in wanted:
            speedometer_scenario(driver, options.speedometer_runs, saver("speedometer"))
    finally:
        report["cleanup"] = driver.finish()
        report["meta"]["load_average_end"] = os.getloadavg()[0]
        bench.write_atomically(options.out, report)
        shutil.rmtree(work, ignore_errors=True)
    print(summarize([report]))
    cleanup = report["cleanup"]
    return 1 if cleanup.get("problems") or cleanup.get("leftover_stores") else 0


if __name__ == "__main__":
    sys.exit(main())
