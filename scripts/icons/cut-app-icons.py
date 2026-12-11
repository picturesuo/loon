# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Cut the eight tiles from the icon sheet into 1024 x 1024 macOS app icons.

    python3 scripts/icons/cut-app-icons.py SHEET.png macOS/App/Icons

Made the PNGs in macOS/App/Icons from the design sheet, which is not in the repository: two rows of
four rounded tiles on white, each with its name under it (Spring, Summer, Autumn, Winter; Classic,
Beanie, Sailor, Stargazer). No build step runs it; scripts/build-macos.sh packs the PNGs as they are.
Needs Pillow and NumPy. A larger sheet laid out the same way gives sharper icons.

Each tile is found by its non-white bounds. The sheet draws a thin dark ring along each tile's edge, so
the white outside the tile's rounded corners and a 5 px band inside its edge are replaced by the tile's
own background color, and 5 px are trimmed from each side. The tile is then padded to a square by
repeating its edge, smoothed, scaled to the 824 px body of Apple's 1024 px icon grid, and masked
to the icon's rounded-square shape. Transparent outside.
"""
import sys, os, numpy as np
from PIL import Image, ImageFilter
from collections import deque

SHEET, OUT = sys.argv[1], sys.argv[2]
CANVAS, BODY, N = 1024, 824, 5.0
NAMES = [["spring", "summer", "autumn", "winter"], ["classic", "beanie", "sailor", "stargazer"]]

im = np.asarray(Image.open(SHEET).convert("RGB")).astype(np.int32)
H, W, _ = im.shape
nonwhite = im.min(axis=2) < 235

def runs(v, thresh):
    out, start = [], None
    for i, x in enumerate(v):
        if x > thresh and start is None: start = i
        if x <= thresh and start is not None: out.append((start, i - 1)); start = None
    if start is not None: out.append((start, len(v) - 1))
    return out

rows = runs(nonwhite.sum(axis=1), 40)
tile_rows = [r for r in rows if r[1] - r[0] > 200]  # the label rows are about 30 px tall
assert len(tile_rows) == 2, rows

def squircle(size):
    y, x = np.mgrid[0:size, 0:size]
    a = (size - 1) / 2
    return ((np.abs((x - a) / a) ** N + np.abs((y - a) / a) ** N) <= 1.0)

report = []
for r, (y0, y1) in enumerate(tile_rows):
    band = nonwhite[y0:y1 + 1]
    cols = [c for c in runs(band.sum(axis=0), 40) if c[1] - c[0] > 200]
    assert len(cols) == 4, cols
    for c, (x0, x1) in enumerate(cols):
        # Exact bounds of this tile inside its cell.
        cell = nonwhite[y0:y1 + 1, x0:x1 + 1]
        ys, xs = np.nonzero(cell)
        ty0, ty1, tx0, tx1 = y0 + ys.min(), y0 + ys.max(), x0 + xs.min(), x0 + xs.max()
        m = 3
        crop = im[ty0 - m:ty1 + 1 + m, tx0 - m:tx1 + 1 + m].copy()
        h, w, _ = crop.shape
        # Background: the median of a strip just inside the tile's left and right edges at mid height.
        mid = slice(h // 2 - 40, h // 2 + 40)
        strip = np.concatenate([crop[mid, m + 6:m + 14].reshape(-1, 3), crop[mid, w - m - 14:w - m - 6].reshape(-1, 3)])
        bg = np.median(strip, axis=0)
        # Outside: near-white pixels connected to the crop's border, plus a 2 px fringe of anti-aliasing.
        dwhite = np.abs(crop - 255).sum(axis=2)
        dbg = np.abs(crop - bg).sum(axis=2)
        closer_white = dwhite < dbg
        outside = np.zeros((h, w), bool)
        q = deque()
        for yy in range(h):
            for xx in (0, w - 1):
                if closer_white[yy, xx] and not outside[yy, xx]: outside[yy, xx] = True; q.append((yy, xx))
        for xx in range(w):
            for yy in (0, h - 1):
                if closer_white[yy, xx] and not outside[yy, xx]: outside[yy, xx] = True; q.append((yy, xx))
        while q:
            yy, xx = q.popleft()
            for ny, nx in ((yy + 1, xx), (yy - 1, xx), (yy, xx + 1), (yy, xx - 1)):
                if 0 <= ny < h and 0 <= nx < w and not outside[ny, nx] and closer_white[ny, nx]:
                    outside[ny, nx] = True; q.append((ny, nx))
        fringe = np.asarray(Image.fromarray((outside * 255).astype(np.uint8)).filter(ImageFilter.MaxFilter(11))) > 0
        tile = crop.copy()
        tile[fringe] = bg
        trim = m + 5
        tile = tile[trim:h - trim, trim:w - trim]
        th, tw, _ = tile.shape
        side = max(th, tw)
        oy, ox = (side - th) // 2, (side - tw) // 2
        square = np.empty((side, side, 3), np.float64)
        square[oy:oy + th, ox:ox + tw] = tile
        # The padding repeats the mean of the 8 rows (or columns) at that edge, smoothed along the edge,
        # so it carries the tile's own shading without repeating its noise as streaks.
        def smooth(line):
            k = np.exp(-0.5 * (np.arange(-24, 25) / 8.0) ** 2); k /= k.sum()
            padded = np.pad(line, ((24, 24), (0, 0)), mode="edge")
            return np.stack([np.convolve(padded[:, ch], k, mode="valid") for ch in range(3)], axis=1)
        if oy:
            square[:oy, ox:ox + tw] = smooth(tile[:8].mean(axis=0))
            square[oy + th:, ox:ox + tw] = smooth(tile[-8:].mean(axis=0))
        if ox:
            square[oy:oy + th, :ox] = smooth(tile[:, :8].mean(axis=1))[:, None, :]
            square[oy:oy + th, ox + tw:] = smooth(tile[:, -8:].mean(axis=1))[:, None, :]
        body = Image.fromarray(square.round().clip(0, 255).astype(np.uint8), "RGB").resize((BODY, BODY), Image.LANCZOS)
        body = body.filter(ImageFilter.UnsharpMask(radius=2, percent=60, threshold=2))
        # Shape: supersampled mask for a smooth edge.
        ss = 4
        mask = Image.fromarray((squircle(BODY * ss) * 255).astype(np.uint8), "L").resize((BODY, BODY), Image.LANCZOS)
        body = body.convert("RGBA"); body.putalpha(mask)
        canvas = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
        off = (CANVAS - BODY) // 2
        canvas.paste(body, (off, off), body)
        name = NAMES[r][c]
        canvas.save(os.path.join(OUT, f"{name}.png"), optimize=True)
        report.append(f"{name}: tile {tx1 - tx0 + 1}x{ty1 - ty0 + 1} at ({tx0},{ty0}), bg {tuple(int(v) for v in bg)}, scale {BODY / side:.2f}")
print("\n".join(report))
