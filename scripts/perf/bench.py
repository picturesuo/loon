#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Times the packaged Loon app from outside, always hidden (--background-check).

    scripts/perf/bench.py [--app macOS/.build/app/Loon.app] --out DIR [--runs 12] [--memory-runs 10] [--xctrace]
                          [--only SCENARIO ...] [--resume]

Serves deterministic synthetic pages from 127.0.0.1, and runs each launch on its own disposable library
(--data-dir) with LOON_FLOW_LOG set, so the app writes its FlowTrace events (interval names, opaque ids
and numbers only). Scenarios:

  launch_restore_single   seed a library with one page, then time launches that restore it
  launch_restore_split4   seed a four-page split view, then time launches that restore it
  memory_per_tab          physical footprint of the app and its WebKit helpers with 1, 5 and 9 pages

Every library starts with the ad and tracker blocker's list compiled, as a normal launch finds it: one held
launch compiles it first, and a measured launch that compiles it fails. Each library's WebKit website data
store is deleted afterwards (--discard-profile), and the script checks that none is left under
~/Library/WebKit. Writes DIR/app.json (meta and every raw sample, no addresses or titles) after every scenario
and every memory page count, so a crash keeps what was measured; --resume keeps the scenarios an earlier
app.json of the same commit and binary completed. A run that times out or whose receipt is not ok is recorded
under the scenario's "failed_runs" with what DIR/diagnostics holds for it (the flow log, and for a timeout a
`sample` of the app and its processes) and the benchmark goes on; it exits non-zero when more than 20 percent
of a scenario's runs failed. Uses only the Python standard library.
"""

import argparse
import ctypes
import ctypes.util
import datetime
import glob
import hashlib
import http.server
import json
import os
import platform
import plistlib
import shutil
import signal
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import xml.etree.ElementTree as ElementTree

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
FRAME_MS = 16.7
HANG_MS = 250.0
LAUNCH_TIMEOUT_S = 120
MAX_FAILED_FRACTION = 0.2
RULES_STORE = "ContentRuleLists"
RULES_TIMEOUT_S = 120
SCENARIOS = ("launch_restore_single", "launch_restore_split4", "memory_per_tab")


class BenchError(Exception):
    pass


class RunFailed(BenchError):
    """One measured run went wrong; the scenario records it and goes on."""

    def __init__(self, reason, diagnostics=None):
        super().__init__(reason)
        self.diagnostics = diagnostics


# MARK: Synthetic pages

WORDS = ("loom thread weave warp weft shuttle bobbin spindle heddle reed treadle selvage pattern twill "
         "satin plain basket herringbone damask jacquard fiber cotton linen wool silk dye indigo madder").split()


def page_html(number):
    """About 150 KB: inline CSS, a few hundred elements, three inline SVG images and a script that builds a
    table of 500 rows. The same number always gives the same bytes."""
    state = (number * 2654435761 + 12345) & 0xFFFFFFFF

    def word():
        nonlocal state
        state = (state * 1103515245 + 12345) & 0x7FFFFFFF
        return WORDS[state % len(WORDS)]

    css = "\n".join(
        f".c{i} {{ color: #{(i * 37) % 256:02x}{(i * 91) % 256:02x}{(i * 53) % 256:02x}; "
        f"margin: {i % 7}px {i % 5}px; padding: {i % 3}px; font-size: {12 + i % 6}px; }}"
        for i in range(120))
    svgs = "".join(
        f'<svg xmlns="http://www.w3.org/2000/svg" width="160" height="90" viewBox="0 0 160 90">'
        f'<rect width="160" height="90" fill="#{(number * 17 + k * 40) % 256:02x}88cc"/>'
        f'<circle cx="{40 + k * 30}" cy="45" r="30" fill="#ffcc{(k * 60) % 256:02x}"/>'
        f'<path d="M0 90 L80 {10 + k * 10} L160 90 Z" fill="#336699" opacity="0.6"/></svg>'
        for k in range(3))
    sections = []
    for s in range(30):
        paragraphs = "".join(
            f'<p class="c{(s * 7 + p) % 120}">' + " ".join(word() for _ in range(95)) + "</p>"
            for p in range(7))
        sections.append(f'<section id="s{s}"><h2 class="c{s}">Section {s + 1}</h2>{paragraphs}</section>')
    script = """
const table = document.createElement('table');
for (let i = 0; i < 500; i++) {
  const row = table.insertRow();
  for (let j = 0; j < 4; j++) row.insertCell().textContent = 'r' + i + 'c' + j + ' ' + ((i * 31 + j * 7) % 997);
}
document.getElementById('table').appendChild(table);
"""
    return (f"<!doctype html><html><head><meta charset=\"utf-8\"><title>Bench page {number}</title>"
            f"<style>body {{ font: 15px -apple-system, sans-serif; margin: 24px; }} table {{ border-collapse: collapse; }}"
            f" td {{ border: 1px solid #ddd; padding: 2px 6px; }}\n{css}</style></head>"
            f"<body><h1>Bench page {number}</h1><div class=\"images\">{svgs}</div>{''.join(sections)}"
            f"<div id=\"table\"></div><script>{script}</script></body></html>").encode()


class PageHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split("?")[0]
        if path.startswith("/page/") and path[len("/page/"):].isdigit():
            body = page_html(int(path[len("/page/"):]))
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
        else:
            body = b"<!doctype html><title>Not found</title>"
            self.send_response(404)
            self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


class PageServer:
    def __init__(self):
        self.httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), PageHandler)
        self.httpd.daemon_threads = True
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    def url(self, number):
        return f"http://127.0.0.1:{self.httpd.server_address[1]}/page/{number}"

    def stop(self):
        self.httpd.shutdown()
        self.httpd.server_close()


# MARK: Launching the app hidden

class Spawned:
    """A process started with posix_spawn and its responsibility disclaimed, as a launch from the Finder
    is: macOS then makes the app, not this script's terminal, responsible for the WebKit helpers it starts,
    which is how memory_per_tab finds them. Standard input and output go to /dev/null."""

    _lib = None

    @classmethod
    def lib(cls):
        if cls._lib is None:
            lib = ctypes.CDLL(ctypes.util.find_library("System"), use_errno=True)
            lib.posix_spawn.argtypes = [ctypes.POINTER(ctypes.c_int), ctypes.c_char_p, ctypes.c_void_p, ctypes.c_void_p,
                                        ctypes.POINTER(ctypes.c_char_p), ctypes.POINTER(ctypes.c_char_p)]
            lib.posix_spawn_file_actions_addopen.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_char_p,
                                                             ctypes.c_int, ctypes.c_uint16]
            lib.responsibility_spawnattrs_setdisclaim.argtypes = [ctypes.c_void_p, ctypes.c_int]
            cls._lib = lib
        return cls._lib

    def __init__(self, args, env):
        lib = self.lib()
        attributes = ctypes.c_void_p()
        actions = ctypes.c_void_p()
        if lib.posix_spawnattr_init(ctypes.byref(attributes)) != 0 or \
                lib.posix_spawn_file_actions_init(ctypes.byref(actions)) != 0:
            raise BenchError("posix_spawn setup failed")
        try:
            if lib.responsibility_spawnattrs_setdisclaim(ctypes.byref(attributes), 1) != 0:
                raise BenchError("could not disclaim responsibility for the app")
            for fd, flags in ((0, os.O_RDONLY), (1, os.O_WRONLY), (2, os.O_WRONLY)):
                lib.posix_spawn_file_actions_addopen(ctypes.byref(actions), fd, b"/dev/null", flags, 0)
            argv = (ctypes.c_char_p * (len(args) + 1))(*[a.encode() for a in args], None)
            pairs = [f"{k}={v}".encode() for k, v in env.items()]
            envp = (ctypes.c_char_p * (len(pairs) + 1))(*pairs, None)
            pid = ctypes.c_int()
            error = lib.posix_spawn(ctypes.byref(pid), args[0].encode(), ctypes.byref(actions),
                                    ctypes.byref(attributes), argv, envp)
            if error != 0:
                raise BenchError(f"could not start the app: {os.strerror(error)}")
        finally:
            lib.posix_spawn_file_actions_destroy(ctypes.byref(actions))
            lib.posix_spawnattr_destroy(ctypes.byref(attributes))
        self.pid = pid.value
        self.returncode = None

    def poll(self):
        if self.returncode is None:
            pid, status = os.waitpid(self.pid, os.WNOHANG)
            if pid == self.pid:
                self.returncode = os.waitstatus_to_exitcode(status)
        return self.returncode

    def wait(self, timeout=None):
        deadline = None if timeout is None else time.time() + timeout
        while self.poll() is None:
            if deadline is not None and time.time() > deadline:
                raise subprocess.TimeoutExpired(str(self.pid), timeout)
            time.sleep(0.02)
        return self.returncode

    def send_signal(self, number):
        if self.poll() is None:
            os.kill(self.pid, number)

    def kill(self):
        self.send_signal(signal.SIGKILL)

class App:
    def __init__(self, path, work):
        self.path = os.path.abspath(path)
        self.binary = os.path.join(self.path, "Contents", "MacOS", "Loon")
        if not os.access(self.binary, os.X_OK):
            raise BenchError(f"no app binary at {self.binary}; build it with scripts/build-macos.sh")
        with open(os.path.join(self.path, "Contents", "Info.plist"), "rb") as handle:
            self.bundle_id = plistlib.load(handle)["CFBundleIdentifier"]
        self.work = work
        self.counter = 0

    def next_paths(self, label):
        self.counter += 1
        base = os.path.join(self.work, f"{self.counter:03d}-{label}")
        return base + "-receipt.json", base + "-flow.jsonl"

    def arguments(self, receipt, data_dir, urls=(), split=False, hold=False, discard=False):
        args = [self.binary, "--background-check", receipt, "--data-dir", data_dir]
        if split:
            args.append("--split")
        if hold:
            args.append("--hold")
        if discard:
            args.append("--discard-profile")
        return args + list(urls)

    def start(self, label, data_dir, urls=(), split=False, hold=False, discard=False):
        """One hidden launch. Returns (process, t0_ns, receipt path, flow log path)."""
        receipt, flow = self.next_paths(label)
        env = dict(os.environ, LOON_FLOW_LOG=flow)
        args = self.arguments(receipt, data_dir, urls, split=split, hold=hold, discard=discard)
        t0 = time.time_ns()
        return Spawned(args, env), t0, receipt, flow

    def run(self, label, data_dir, urls=(), split=False, discard=False, timeout=LAUNCH_TIMEOUT_S, diagnostics=None,
            diagnostics_label=None):
        """One hidden launch to its exit. Returns (t0_ns, receipt, flow events, exit code, (flow log, receipt
        paths)). With a Diagnostics, a launch that does not exit in time is captured before it is stopped and
        raises RunFailed."""
        process, t0, receipt, flow = self.start(label, data_dir, urls, split=split, discard=discard)
        try:
            code = process.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            reason = f"{label}: the app did not exit within {timeout:g} s"
            if diagnostics is None:
                process.kill()
                process.wait()
                raise BenchError(reason)
            path, helpers = diagnostics.capture_hang(diagnostics_label or label, process, flow, receipt)
            stop_family(process, helpers)
            raise RunFailed(reason, path)
        return t0, read_json(receipt), read_flow(flow), code, (flow, receipt)


def alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def stop_family(process, helpers, grace_s=10):
    """Stops a launch and the helpers it was responsible for (listed while it was alive, since the
    responsibility goes with it): SIGTERM, then SIGKILL whatever is still there after the grace period."""
    process.send_signal(signal.SIGTERM)
    try:
        process.wait(timeout=grace_s)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
    deadline = time.time() + 5
    while any(alive(pid) for pid in helpers) and time.time() < deadline:
        time.sleep(0.1)
    for pid in helpers:
        if alive(pid):
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass


class Diagnostics:
    """What DIR/diagnostics keeps of a failed run: its flow log and receipt, and for a hang, before the app
    is stopped, a 5 s `sample` of it and a `ps` of it and of the helpers responsible to it."""

    def __init__(self, out):
        self.dir = os.path.join(out, "diagnostics")
        self.memory = None

    def _base(self, label):
        os.makedirs(self.dir, exist_ok=True)
        return os.path.join(self.dir, label)

    def keep_logs(self, label, flow, receipt):
        base = self._base(label)
        for source, suffix in ((flow, ".flow.jsonl"), (receipt, ".receipt.json")):
            if source and os.path.exists(source):
                shutil.copyfile(source, base + suffix)
        return base + ".flow.jsonl"

    def capture_hang(self, label, process, flow, receipt):
        """Returns (path of the sample, helper pids)."""
        base = self._base(label)
        self.keep_logs(label, flow, receipt)
        if self.memory is None:
            self.memory = Memory()
        helpers = [pid for pid in self.memory.family(process.pid) if pid != process.pid]
        names = ", ".join(f"{pid} {self.memory.name(pid)}" for pid in helpers) or "none"
        pids = ",".join(str(pid) for pid in [process.pid] + helpers)

        def listing():
            return subprocess.run(["ps", "-o", "pid,stat,etime,command", "-p", pids], capture_output=True,
                                  text=True).stdout

        before = listing()
        sample_path = base + ".sample.txt"
        try:
            subprocess.run(["sample", str(process.pid), "5", "-file", sample_path], stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
        except (OSError, subprocess.SubprocessError) as error:
            with open(sample_path, "w") as handle:
                handle.write(f"sample failed: {error}\n")
        with open(base + ".ps.txt", "w") as handle:
            handle.write(f"app pid {process.pid}; helpers responsible to it: {names}\n\n")
            handle.write("at the timeout:\n" + before + "\nafter the sample:\n" + listing())
        print(f"bench: {label}: hang diagnostics in {base}.*", file=sys.stderr)
        return sample_path, helpers


def read_json(path):
    try:
        with open(path) as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return None


def read_flow(path):
    events = []
    try:
        with open(path) as handle:
            for line in handle:
                line = line.strip()
                if line:
                    events.append(json.loads(line))
    except OSError:
        pass
    return events


def check_receipt(label, receipt, code, tabs):
    if receipt is None:
        raise BenchError(f"{label}: the app wrote no receipt (exit {code})")
    if receipt.get("ok") is not True:
        raise BenchError(f"{label}: the receipt is not ok (exit {code}, failure: {receipt.get('failure', 'none')})")
    shown = len(receipt.get("tabs") or [])
    if shown != tabs:
        raise BenchError(f"{label}: expected {tabs} shown pages, the receipt lists {shown}")


# MARK: Launch metrics

def launch_metrics(t0, events, pages):
    def ms(ns):
        return (ns - t0) / 1e6

    main = next((e for e in events if e["name"] == "Launch.main"), None)
    library = next((e for e in events if e["name"] == "LibraryOpen" and e["kind"] == "end"), None)
    window = next((e for e in events if e["name"] == "WindowOpen" and e["kind"] == "end"), None)
    loads = [e for e in events if e["name"] == "PageLoad" and e["kind"] == "end" and e.get("value") == 1]
    if main is None or library is None or window is None:
        raise BenchError("the flow log lacks Launch.main, LibraryOpen or WindowOpen")
    if any(e["name"] == "ContentRulesCompile" for e in events):
        raise BenchError("the launch compiled the ad blocker list, which a normal launch finds compiled")
    if len(loads) < pages:
        raise BenchError(f"the flow log has {len(loads)} finished page loads, expected {pages}")
    loaded_wall = max(e["wall_ns"] for e in loads)
    stalls = [e["duration_ns"] / 1e6 for e in events
              if e["name"] == "MainThreadStall" and "duration_ns" in e and main["wall_ns"] <= e["wall_ns"] <= loaded_wall]
    span_s = max((loaded_wall - main["wall_ns"]) / 1e9, 1e-9)
    return {
        "spawn_to_main_ms": ms(main["wall_ns"]),
        "library_open_ms": library.get("duration_ns", 0) / 1e6,
        "window_open_ms": window.get("duration_ns", 0) / 1e6,
        "spawn_to_window_ready_ms": ms(window["wall_ns"]),
        "spawn_to_pages_loaded_ms": ms(loaded_wall),
        "stalls_ms": stalls,
        "hangs_over_250ms": sum(1 for s in stalls if s > HANG_MS),
        "max_stall_ms": max(stalls, default=0.0),
        "hitch_proxy_ms_per_s": sum(max(0.0, s - FRAME_MS) for s in stalls) / span_s,
        "page_loads_finished": len(loads),
    }


LAUNCH_METRICS = ["spawn_to_main_ms", "library_open_ms", "window_open_ms", "spawn_to_window_ready_ms",
                  "spawn_to_pages_loaded_ms", "max_stall_ms", "hitch_proxy_ms_per_s"]


# MARK: Memory

class Memory:
    RUSAGE_INFO_V4 = 4
    PHYS_FOOTPRINT_OFFSET = 72  # rusage_info_v4: 16-byte uuid, then ri_user_time ... ri_phys_footprint, 8 bytes each
    PROC_PIDTBSDINFO = 3
    BSDINFO_SIZE = 136
    BSDINFO_UID_OFFSET = 20

    def __init__(self):
        self.lib = ctypes.CDLL(ctypes.util.find_library("System"), use_errno=True)
        self.lib.proc_pid_rusage.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_void_p]
        self.lib.proc_listallpids.argtypes = [ctypes.c_void_p, ctypes.c_int]
        self.lib.proc_name.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
        self.lib.proc_pidinfo.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_uint64, ctypes.c_void_p, ctypes.c_int]
        self.responsible = self.lib.responsibility_get_pid_responsible_for_pid
        self.responsible.argtypes = [ctypes.c_int]
        self.responsible.restype = ctypes.c_int
        self.uid = os.getuid()

    def footprint(self, pid):
        buffer = ctypes.create_string_buffer(4096)
        if self.lib.proc_pid_rusage(pid, self.RUSAGE_INFO_V4, buffer) != 0:
            return None
        return int.from_bytes(buffer.raw[self.PHYS_FOOTPRINT_OFFSET:self.PHYS_FOOTPRINT_OFFSET + 8], "little")

    def name(self, pid):
        buffer = ctypes.create_string_buffer(256)
        self.lib.proc_name(pid, buffer, 256)
        return buffer.value.decode(errors="replace") or f"pid-{pid}"

    def uid_of(self, pid):
        buffer = ctypes.create_string_buffer(self.BSDINFO_SIZE)
        if self.lib.proc_pidinfo(pid, self.PROC_PIDTBSDINFO, 0, buffer, self.BSDINFO_SIZE) != self.BSDINFO_SIZE:
            return None
        return int.from_bytes(buffer.raw[self.BSDINFO_UID_OFFSET:self.BSDINFO_UID_OFFSET + 4], "little")

    def pids(self):
        count = self.lib.proc_listallpids(None, 0)
        array = (ctypes.c_int * (count + 64))()
        count = self.lib.proc_listallpids(array, ctypes.sizeof(array))
        return [pid for pid in array[:count] if pid > 0]

    def family(self, app_pid):
        """The app and every process of this user it is responsible for (WebKit's helpers)."""
        members = {app_pid}
        for pid in self.pids():
            if pid != app_pid and self.uid_of(pid) == self.uid and self.responsible(pid) == app_pid:
                members.add(pid)
        return sorted(members)

    def sample(self, app_pid):
        total = 0
        by_name = {}
        for pid in self.family(app_pid):
            footprint = self.footprint(pid)
            if footprint is None:
                continue
            total += footprint
            name = "Loon" if pid == app_pid else self.name(pid)
            by_name[name] = by_name.get(name, 0) + footprint
        return total, by_name


# MARK: Libraries and their cleanup

class Libraries:
    """Every data dir the run made. Each is discarded with one more hidden launch (--discard-profile), then
    removed; afterwards no website data store of its profiles may remain under ~/Library/WebKit."""

    def __init__(self, app, work):
        self.app = app
        self.work = work
        self.pending = []
        self.profiles = set()
        self.count = 0
        self.compiled_rules = None

    def make(self, label):
        self.count += 1
        path = os.path.join(self.work, f"library-{self.count:02d}-{label}")
        os.makedirs(path)
        self.pending.append(path)
        if self.compiled_rules:
            # A link, not a copy: WebKit only maps the file, and the list is about 40 MB.
            store = os.path.join(path, RULES_STORE)
            os.makedirs(store)
            os.link(self.compiled_rules, os.path.join(store, os.path.basename(self.compiled_rules)))
        return path

    def compile_rules(self, server):
        """Compiles the app's ad and tracker blocker list once, in a held launch of a library of its own, for
        make() to put in every later library. A normal launch finds the list compiled; only the first launch
        after the bundled list changes compiles it, which takes seconds, and a measured launch exits before
        that ends, so without this every launch would compile it again. Nothing to do for a build without
        the list."""
        if not glob.glob(os.path.join(self.app.path, "Contents", "Resources", "ContentRules", "*.json.xz")):
            return
        library = self.make("rules")
        process, _, _, _ = self.app.start("rules", library, [server.url(1)], hold=True)
        store = os.path.join(library, RULES_STORE)
        found, size, deadline = None, -1, time.time() + RULES_TIMEOUT_S
        try:
            # WebKit writes the compiled file whole once the compile ends; its size holding for a second shows
            # that it is done.
            while time.time() < deadline:
                if process.poll() is not None:
                    raise BenchError(f"the launch compiling the ad blocker list exited ({process.returncode})")
                names = [n for n in os.listdir(store) if n.startswith("ContentRuleList-")] if os.path.isdir(store) else []
                current = os.path.getsize(os.path.join(store, names[0])) if names else -1
                if names and current > 0 and current == size:
                    found = os.path.join(store, names[0])
                    break
                size = current
                time.sleep(1)
        finally:
            stop_family(process, [pid for pid in Memory().family(process.pid) if pid != process.pid])
        if found is None:
            raise BenchError(f"the ad blocker list was not compiled within {RULES_TIMEOUT_S} s")
        kept = os.path.join(self.work, os.path.basename(found))
        os.link(found, kept)
        self.compiled_rules = kept
        problem = self.discard(library)
        if problem:
            raise BenchError(f"rules library: {problem}")

    def note(self, receipt):
        if receipt and receipt.get("profileIdentifier"):
            self.profiles.add(receipt["profileIdentifier"])

    def discard(self, path):
        _, receipt, _, _, _ = self.app.run("discard", path, discard=True)
        self.note(receipt)
        problem = None
        if receipt is None:
            problem = "the discarding launch wrote no receipt"
        elif receipt.get("profileDiscarded") is not True:
            problem = f"WebKit kept a store: {receipt.get('profileDiscarded')}"
        shutil.rmtree(path, ignore_errors=True)
        if path in self.pending:
            self.pending.remove(path)
        return problem

    def discard_all(self):
        problems = []
        for path in list(self.pending):
            try:
                problem = self.discard(path)
            except BenchError as error:
                problem = str(error)
                shutil.rmtree(path, ignore_errors=True)
                self.pending.remove(path)
            if problem:
                problems.append(problem)
        return problems

    def leftover_stores(self):
        pattern = os.path.expanduser("~/Library/WebKit/*/WebsiteDataStore/*")
        wanted = {p.lower() for p in self.profiles}
        return [path for path in glob.glob(pattern) if os.path.basename(path).lower() in wanted]


# MARK: Scenarios

class Context:
    """What every scenario shares: the app, the page server, the libraries, where failed runs leave their
    diagnostics, the measured runs' timeout, and save(scenario) to write app.json with the results so far."""

    def __init__(self, app, server, libraries, diagnostics, timeout_s, save):
        self.app = app
        self.server = server
        self.libraries = libraries
        self.diagnostics = diagnostics
        self.timeout_s = timeout_s
        self.save = save


def failed_run(entry, error, label, diagnostics, paths):
    """Records one failed run; a failure without its own diagnostics keeps the run's flow log and receipt."""
    path = getattr(error, "diagnostics", None)
    if path is None and paths:
        path = diagnostics.keep_logs(label, *paths)
    entry.update({"reason": str(error), "diagnostics": path})
    print(f"bench: run failed, going on: {error}", file=sys.stderr)
    return entry


def launch_scenario(context, name, runs, pages, xctrace_out=None):
    app, libraries = context.app, context.libraries
    urls = [context.server.url(n) for n in range(1, pages + 1)]
    library = libraries.make(name)
    _, receipt, _, code, _ = app.run(f"{name}-seed", library, urls=urls, split=pages > 1)
    libraries.note(receipt)
    check_receipt(f"{name} seed", receipt, code, pages)
    scenario = {"pages": pages, "runs": [], "failed_runs": [], "attempted_runs": 0, "complete": False,
                "date": now(), "load_average_start": os.getloadavg()[0]}

    def update():
        results = scenario["runs"]
        scenario["metrics"] = {key: {"unit": "ms" if key.endswith("_ms") else "ms/s",
                                     "samples": [r[key] for r in results]} for key in LAUNCH_METRICS}

    for index in range(runs):
        label = f"{name}-{index + 1}"
        scenario["attempted_runs"] += 1
        paths = None
        try:
            t0, receipt, events, code, paths = app.run(label, library, timeout=context.timeout_s,
                                                       diagnostics=context.diagnostics)
            libraries.note(receipt)
            check_receipt(f"{name} launch {index + 1}", receipt, code, pages)
            metrics = launch_metrics(t0, events, pages)
        except BenchError as error:
            scenario["failed_runs"].append(failed_run({"run": index + 1}, error, label, context.diagnostics, paths))
            continue
        metrics["run"] = index + 1
        metrics["coldest_file_cache"] = index == 0
        scenario["runs"].append(metrics)
        print(f"bench {name} {index + 1}/{runs}: window ready {metrics['spawn_to_window_ready_ms']:.0f} ms, "
              f"pages loaded {metrics['spawn_to_pages_loaded_ms']:.0f} ms, max stall {metrics['max_stall_ms']:.0f} ms",
              file=sys.stderr)
    update()
    if xctrace_out:
        scenario["xctrace"] = traced_launch(app, library, name, pages, xctrace_out)
    problem = libraries.discard(library)
    if problem:
        raise BenchError(f"{name}: {problem}")
    scenario["complete"] = True
    context.save(scenario)
    return scenario


def memory_scenario(context, memory_runs, counts=(1, 5, 9)):
    app, libraries, diagnostics = context.app, context.libraries, context.diagnostics
    memory = Memory()
    totals = {str(k): [] for k in counts}
    breakdowns = {str(k): [] for k in counts}
    scenario = {"counts": list(counts), "memory_runs": memory_runs, "runs": [], "failed_runs": [],
                "attempted_runs": 0, "complete": False, "date": now(), "load_average_start": os.getloadavg()[0]}

    def update():
        scenario["totals_mb"] = {key: {"unit": "MB", "samples": values} for key, values in totals.items()}
        scenario["breakdown_mb"] = breakdowns
        low, high = str(counts[0]), str(counts[-1])
        scenario["memory_per_tab_mb"] = (
            (statistics.median(totals[high]) - statistics.median(totals[low])) / (counts[-1] - counts[0])
            if totals[low] and totals[high] else None)

    for run in range(memory_runs):
        for count in counts:
            label = f"memory-{count}"
            diagnostics_label = f"memory_per_tab-{count}pages-{run + 1}"
            library = libraries.make(label)
            urls = [context.server.url(100 + run * 10 + n) for n in range(count)]
            process, t0, receipt_path, flow = app.start(f"{label}-{run + 1}", library, urls, hold=True)
            scenario["attempted_runs"] += 1
            stopped = False
            try:
                deadline = time.time() + context.timeout_s
                while not os.path.exists(receipt_path):
                    if process.poll() is not None:
                        raise BenchError(f"{label}: the app exited ({process.returncode}) before its receipt")
                    if time.time() > deadline:
                        reason = f"{label}: no receipt within {context.timeout_s:g} s"
                        path, helpers = diagnostics.capture_hang(diagnostics_label, process, flow, receipt_path)
                        stop_family(process, helpers)
                        stopped = True
                        raise RunFailed(reason, path)
                    time.sleep(0.1)
                time.sleep(0.2)
                receipt = read_json(receipt_path)
                libraries.note(receipt)
                check_receipt(f"{label} run {run + 1}", receipt, None, count)
                time.sleep(3)
                total, by_name = memory.sample(process.pid)
                if not any("WebContent" in name for name in by_name):
                    raise BenchError(f"{label}: no WebKit content process was found responsible to the app")
            except BenchError as error:
                total = None
                entry = failed_run({"run": run + 1, "pages": count}, error, diagnostics_label, diagnostics,
                                   (flow, receipt_path))
                scenario["failed_runs"].append(entry)
            finally:
                if not stopped and process.poll() is None:
                    process.send_signal(signal.SIGTERM)
                    try:
                        process.wait(timeout=30)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()
            if total is not None:
                totals[str(count)].append(total / 2**20)
                breakdowns[str(count)].append({name: value / 2**20 for name, value in by_name.items()})
                record = {"run": run + 1, "pages": count, "total_mb": total / 2**20}
                try:
                    record.update(launch_metrics(t0, read_flow(flow), count))
                except BenchError:
                    pass
                scenario["runs"].append(record)
                print(f"bench memory {count} pages run {run + 1}/{memory_runs}: {total / 2**20:.0f} MB",
                      file=sys.stderr)
            # The helpers let go of the store shortly after the app goes.
            time.sleep(1)
            problem = libraries.discard(library)
            if problem:
                raise BenchError(f"{label}: {problem}")
            update()
            context.save(scenario)
    scenario["complete"] = True
    context.save(scenario)
    return scenario


def traced_launch(app, library, name, pages, out):
    """One launch under Instruments' Time Profiler and Hangs; returns the potential hangs it found."""
    trace = os.path.join(out, f"{name}.trace")
    shutil.rmtree(trace, ignore_errors=True)
    receipt, _ = app.next_paths(f"{name}-xctrace")
    command = ["xcrun", "xctrace", "record", "--template", "Time Profiler", "--instrument", "Hangs",
               "--output", trace, "--time-limit", "90s", "--no-prompt", "--launch", "--"]
    command += app.arguments(receipt, library)
    subprocess.run(command, check=True, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                   timeout=300)
    check_receipt(f"{name} traced launch", read_json(receipt), None, pages)
    xpath = '/trace-toc/run[@number="1"]/data/table[@schema="potential-hangs"]'
    exported = subprocess.run(["xcrun", "xctrace", "export", "--input", trace, "--xpath", xpath],
                              check=True, capture_output=True, timeout=300).stdout
    return {"trace": os.path.basename(trace), "potential_hangs": parse_hangs(exported)}


def parse_hangs(xml_bytes):
    """Rows of the potential-hangs table as {start_ms, duration_ms, type}; xctrace writes a repeated value
    once with an id and later as a ref to it."""
    root = ElementTree.fromstring(xml_bytes)
    by_id = {}
    for element in root.iter():
        if "id" in element.attrib:
            by_id[element.attrib["id"]] = element
    columns = [col.findtext("mnemonic") for col in root.iter("col")]
    hangs = []
    for row in root.iter("row"):
        values = {}
        for column, element in zip(columns, list(row)):
            if "ref" in element.attrib:
                element = by_id.get(element.attrib["ref"], element)
            values[column] = element
        start = values.get("start")
        duration = values.get("duration")
        kind = values.get("hang-type")

        def number(element):
            try:
                return int((element.text or "0").strip()) / 1e6
            except (AttributeError, ValueError):
                return None

        hangs.append({"start_ms": number(start), "duration_ms": number(duration),
                      "type": kind.attrib.get("fmt", kind.text) if kind is not None else None})
    return hangs


# MARK: Meta

def meta(app, runs, memory_runs, configuration, built_from="HEAD"):
    def output(*command):
        try:
            return subprocess.run(command, capture_output=True, text=True, check=True).stdout.strip()
        except (OSError, subprocess.CalledProcessError):
            return "unknown"

    with open(app.binary, "rb") as handle:
        digest = hashlib.sha256(handle.read()).hexdigest()
    return {
        "git_head": output("git", "-C", ROOT, "rev-parse", "--verify", f"{built_from}^{{commit}}"),
        "git_dirty": output("git", "-C", ROOT, "status", "--porcelain") not in ("", "unknown"),
        "date": now(),
        "os_version": f"macOS {platform.mac_ver()[0]} ({output('sw_vers', '-buildVersion')})",
        "hw_model": output("sysctl", "-n", "hw.model"),
        "cpu_count": os.cpu_count(),
        "build_configuration": configuration,
        "iterations": runs,
        "memory_runs": memory_runs,
        "load_average_start": os.getloadavg()[0],
        "app_path": app.path,
        "binary_sha256": digest,
        "bundle_id": app.bundle_id,
    }


def now():
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")


def write_atomically(path, report):
    temporary = f"{path}.{os.getpid()}.tmp"
    with open(temporary, "w") as handle:
        json.dump(report, handle, indent=2, sort_keys=True)
    os.replace(temporary, path)


def resumable(previous, current, options):
    """The scenarios of an earlier app.json that --resume keeps: same commit and binary, completed, and with
    as many runs as this invocation asks for. (An app.json from before scenarios carried "complete" only
    ever held completed scenarios.)"""
    if not previous or not isinstance(previous.get("scenarios"), dict):
        return {}
    old = previous.get("meta", {})
    if old.get("git_head") != current["git_head"] or old.get("binary_sha256") != current["binary_sha256"]:
        print("bench: --resume: the earlier app.json is from another commit or binary; measuring everything",
              file=sys.stderr)
        return {}
    kept = {}
    for name, scenario in previous["scenarios"].items():
        if not scenario.get("complete", True):
            continue
        if name == "memory_per_tab":
            if scenario.get("memory_runs", old.get("memory_runs")) != options.memory_runs:
                continue
        elif len(scenario.get("runs", [])) + len(scenario.get("failed_runs", [])) != options.runs:
            continue
        scenario = dict(scenario, complete=True)
        scenario.setdefault("failed_runs", [])
        scenario.setdefault("attempted_runs", len(scenario.get("runs", [])) + len(scenario["failed_runs"]))
        scenario.setdefault("date", old.get("date"))
        scenario.setdefault("load_average_start", old.get("load_average_start"))
        kept[name] = scenario
    return kept


def failed_fraction(scenario):
    attempted = scenario.get("attempted_runs") or 0
    return len(scenario.get("failed_runs", [])) / attempted if attempted else 0.0


def main():
    parser = argparse.ArgumentParser(description="Times the packaged Loon app, hidden.")
    parser.add_argument("--app", default=os.path.join(ROOT, "macOS", ".build", "app", "Loon.app"))
    parser.add_argument("--out", required=True)
    parser.add_argument("--runs", type=int, default=12)
    parser.add_argument("--memory-runs", type=int, default=10)
    parser.add_argument("--configuration", default="release", help="how the app was built, for the record")
    parser.add_argument("--built-from", default="HEAD", metavar="REV",
                        help="the commit the app was built from, for the record and for --resume (default HEAD)")
    parser.add_argument("--xctrace", action="store_true", help="also record one traced launch per launch scenario")
    parser.add_argument("--only", action="append", choices=SCENARIOS, metavar="SCENARIO",
                        help=f"run only this scenario (repeatable): {', '.join(SCENARIOS)}")
    parser.add_argument("--resume", action="store_true",
                        help="keep the scenarios an existing OUT/app.json of the same commit and binary completed")
    # A test hook: how long a measured run may take to write its receipt (or, for a launch, to exit).
    parser.add_argument("--receipt-timeout", type=float, default=LAUNCH_TIMEOUT_S, help=argparse.SUPPRESS)
    options = parser.parse_args()
    os.makedirs(options.out, exist_ok=True)
    out = os.path.abspath(options.out)
    app_json = os.path.join(out, "app.json")

    work = tempfile.mkdtemp(prefix="loon-bench.")
    app = App(options.app, work)
    report = {"meta": meta(app, options.runs, options.memory_runs, options.configuration,
                          options.built_from), "scenarios": {}}
    previous = read_json(app_json) if options.resume else None
    kept = resumable(previous, report["meta"], options) if options.resume else {}
    wanted = [name for name in SCENARIOS if not options.only or name in options.only]
    for name in SCENARIOS:
        if name in kept:
            report["scenarios"][name] = kept[name]
            print(f"bench: --resume keeps {name} from {kept[name].get('date')}", file=sys.stderr)
    if kept:
        report["meta"]["kept_scenarios"] = sorted(report["scenarios"])
        report["previous_cleanup"] = previous.get("cleanup")
    to_run = [name for name in wanted if name not in report["scenarios"]]

    server = PageServer()
    libraries = Libraries(app, work)
    diagnostics = Diagnostics(out)
    failures = []
    try:
        write_atomically(app_json, report)
        try:
            if to_run:
                libraries.compile_rules(server)
        except (BenchError, subprocess.SubprocessError, OSError) as error:
            failures.append(f"compiling the ad blocker list: {error}")
            to_run = []
        for name in to_run:
            def save(scenario, name=name):
                report["scenarios"][name] = scenario
                write_atomically(app_json, report)
            context = Context(app, server, libraries, diagnostics, options.receipt_timeout, save)
            try:
                if name == "memory_per_tab":
                    memory_scenario(context, options.memory_runs)
                else:
                    launch_scenario(context, name, options.runs, 1 if name == "launch_restore_single" else 4,
                                    out if options.xctrace else None)
            except (BenchError, subprocess.SubprocessError, OSError) as error:
                failures.append(f"{name}: {error}")
                print(f"bench: {name} stopped: {error}", file=sys.stderr)
    finally:
        problems = libraries.discard_all()
        server.stop()
        leftovers = libraries.leftover_stores()
        shutil.rmtree(work, ignore_errors=True)
    report["cleanup"] = {"profiles": len(libraries.profiles), "problems": problems, "leftover_stores": len(leftovers)}
    write_atomically(app_json, report)

    for name, scenario in report["scenarios"].items():
        fraction = failed_fraction(scenario)
        print(f"bench: {name}: {len(scenario.get('runs', []))} runs ok, {len(scenario.get('failed_runs', []))} failed"
              f" of {scenario.get('attempted_runs', 0)}" + ("" if scenario.get("complete") else " (incomplete)"),
              file=sys.stderr)
        if fraction > MAX_FAILED_FRACTION:
            failures.append(f"{name}: {fraction:.0%} of its runs failed")
    for failure in failures:
        print(f"bench: failed: {failure}", file=sys.stderr)
    if problems:
        print(f"bench: cleanup problems: {problems}", file=sys.stderr)
    if leftovers:
        print(f"bench: {len(leftovers)} synthetic website data stores were left under ~/Library/WebKit", file=sys.stderr)
    if failures or problems or leftovers:
        return 1
    if to_run and not libraries.profiles:
        print("bench: no profile identifiers were seen, so the cleanup could not be checked", file=sys.stderr)
        return 1
    print(f"bench: wrote {app_json}; {len(libraries.profiles)} synthetic profiles removed, "
          f"{len(leftovers)} website data stores left", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
