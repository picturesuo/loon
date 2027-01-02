# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Trace the Home space's loon from the app icon's bird, as two SVG paths on a 16-unit square.

    python3 scripts/icons/trace-home-loon.py

Prints the body (BIRD) and the wing (BIRD_WING) of draw-app-icons.py, smoothed as the app icons smooth them and
fitted with cubic curves, in SVG's downward y. Theme.loonIcon (macOS/Sources/LoonBrowser/Theme.swift) carries the
printed paths; the website demo's `loon` (site/demo/demo.js) keeps an earlier loon's. The collar and eye are left
out: under 1 pt at 16 pt, they read as noise. Needs NumPy.
"""
import importlib.util
from pathlib import Path

import numpy as np

spec = importlib.util.spec_from_file_location("icons", Path(__file__).with_name("draw-app-icons.py"))
icons = importlib.util.module_from_spec(spec)
spec.loader.exec_module(icons)

SIDE, INSET = 16, 0.5
# Largest distance, in units of the 16-unit square, a fitted curve may stray from the smoothed outline.
TOLERANCE = 0.03


def pieces(points):
    """The outline as the open runs between its sharp corners, as `icons.outline` smooths them."""
    corners = [i for i, p in enumerate(points) if len(p) > 2]
    p = [q[:2] for q in points]
    n = len(p)
    return [np.array(icons.smooth(icons.curve([p[i % n] for i in range(a, b + 1)]), 7))
            for a, b in zip(corners, corners[1:] + [corners[0] + n])]


def bezier(c, t):
    t = t[:, None]
    return (1 - t) ** 3 * c[0] + 3 * (1 - t) ** 2 * t * c[1] + 3 * (1 - t) * t * t * c[2] + t ** 3 * c[3]


def fit(run, start_tangent, end_tangent):
    """Cubic curves through `run` (Schneider's least squares fit, split where it strays past TOLERANCE)."""
    lengths = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(run, axis=0).T))])
    t = lengths / lengths[-1]
    for _ in range(8):
        a1, a2 = (3 * (1 - t) ** 2 * t)[:, None] * start_tangent, (3 * (1 - t) * t * t)[:, None] * end_tangent
        rest = run - bezier([run[0], run[0], run[-1], run[-1]], t)
        m = np.array([[np.sum(a1 * a1), np.sum(a1 * a2)], [np.sum(a1 * a2), np.sum(a2 * a2)]])
        r = np.array([np.sum(a1 * rest), np.sum(a2 * rest)])
        try:
            k1, k2 = np.linalg.solve(m, r)
        except np.linalg.LinAlgError:
            k1 = k2 = lengths[-1] / 3
        if k1 <= 0 or k2 <= 0:
            k1 = k2 = lengths[-1] / 3
        c = [run[0], run[0] + k1 * start_tangent, run[-1] + k2 * end_tangent, run[-1]]
        # One Newton step per point moves its parameter to the curve's nearest point.
        d = bezier(c, t) - run
        d1 = 3 * ((1 - t) ** 2)[:, None] * (c[1] - c[0]) + 6 * ((1 - t) * t)[:, None] * (c[2] - c[1]) + 3 * (t * t)[:, None] * (c[3] - c[2])
        d2 = 6 * (1 - t)[:, None] * (c[2] - 2 * c[1] + c[0]) + 6 * t[:, None] * (c[3] - 2 * c[2] + c[1])
        step = np.sum(d * d1, 1) / np.maximum(np.sum(d1 * d1, 1) + np.sum(d * d2, 1), 1e-9)
        t = np.clip(t - step, 0, 1)
        t[0], t[-1] = 0, 1
    errors = np.hypot(*(bezier(c, t) - run).T)
    if errors.max() <= TOLERANCE or len(run) < 8:
        return [c]
    split = int(np.clip(np.argmax(errors), 3, len(run) - 4))
    middle = run[split + 1] - run[split - 1]
    middle /= np.linalg.norm(middle)
    return fit(run[:split + 1], start_tangent, -middle) + fit(run[split:], middle, end_tangent)


def unit(v):
    return v / np.linalg.norm(v)


def path(points, place):
    curves = []
    for run in pieces(points):
        run = place(run)
        curves += fit(run, unit(run[1] - run[0]), unit(run[-2] - run[-1]))
    f = lambda p: " ".join(f"{v:.2f}".rstrip("0").rstrip(".") for v in p)
    return f"M{f(curves[0][0])}" + "".join(f"C{f(c[1])} {f(c[2])} {f(c[3])}" for c in curves) + "Z"


def main():
    body = np.vstack(pieces(icons.BIRD))
    low, high = body.min(0), body.max(0)
    scale = (SIDE - 2 * INSET) / (high - low).max()
    middle = (low + high) / 2

    def place(run):
        return (run - middle) * scale + SIDE / 2

    print("body", path(icons.BIRD, place))
    print("wing", path(icons.BIRD_WING, place))


if __name__ == "__main__":
    main()
