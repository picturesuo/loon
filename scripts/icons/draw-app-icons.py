# SPDX-License-Identifier: MPL-2.0
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Draw Loon's eight app icons, at every size the app and the website use.

    python3 scripts/icons/draw-app-icons.py [REPOSITORY]

Writes macOS/App/Icons (docs/macos.md, "App icon") and the icon pictures in site/. No build step runs it;
scripts/build-macos.sh packs the files as they are. Needs Pillow and NumPy, and macOS for
iconutil.

All coordinates are on Apple's 1024-unit icon grid, whose tile spans 100 to 924. Every size is drawn from the
outlines on its own pixels, never scaled from another size: the tile's edges fall between pixels, and the thin
parts (collar, glint, edges) keep a least width in pixels.
"""
import math
import subprocess
import sys
import tempfile
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

CANVAS, BODY = 1024, 824
NAMES = ["spring", "summer", "autumn", "winter", "classic", "beanie", "sailor", "stargazer"]
# `AppIconController.drawnPixels`. What the app shows on a Retina display: the App Icon menu (32), the default browser
# card (68), an empty page (128) and the welcome (152 and 224); then the empty page's on other displays (64), and
# 256 for the largest the Dock draws.
SIZES = [32, 64, 68, 128, 152, 224, 256]

NAVY, WHITE, INK = (21, 41, 66), (255, 255, 255), (4, 12, 26)
CREAM, GOLD = (255, 246, 232), (255, 208, 112)


# ---- Shapes: lists of points ----

def curve(points, n=20):
    """An open centripetal Catmull-Rom curve through the points."""
    a = np.array(points, float)
    q = np.vstack([2 * a[0] - a[1], a, 2 * a[-1] - a[-2]])
    out = []
    for p0, p1, p2, p3 in zip(q, q[1:], q[2:], q[3:]):
        t0 = 0.0
        t1 = t0 + math.dist(p0, p1) ** 0.5
        t2 = t1 + math.dist(p1, p2) ** 0.5
        t3 = t2 + math.dist(p2, p3) ** 0.5
        for t in np.linspace(t1, t2, n, endpoint=False):
            a1 = ((t1 - t) * p0 + (t - t0) * p1) / (t1 - t0)
            a2 = ((t2 - t) * p1 + (t - t1) * p2) / (t2 - t1)
            a3 = ((t3 - t) * p2 + (t - t2) * p3) / (t3 - t2)
            b1 = ((t2 - t) * a1 + (t - t0) * a2) / (t2 - t0)
            b2 = ((t3 - t) * a2 + (t - t1) * a3) / (t3 - t1)
            out.append(tuple(((t2 - t) * b1 + (t - t1) * b2) / (t2 - t1)))
    return out + [tuple(a[-1])]


def smooth(line, sigma):
    """An open line resampled every 2 units and smoothed along its length; its ends stay where they are."""
    a = np.array(line)
    at = np.concatenate([[0], np.cumsum(np.hypot(*np.diff(a, axis=0).T))])
    steps = np.linspace(0, at[-1], max(int(at[-1] / 2), 2))
    a = np.stack([np.interp(steps, at, a[:, i]) for i in (0, 1)], axis=1)
    r = min(int(sigma * 1.5), len(a) - 1)
    # Continued through each end by its own reflection, so the ends do not pull inwards.
    b = np.vstack([2 * a[0] - a[r:0:-1], a, 2 * a[-1] - a[-2:-r - 2:-1]])
    k = np.exp(-0.5 * (np.arange(-r, r + 1) * 2 / sigma) ** 2)
    k /= k.sum()
    return [tuple(p) for p in np.stack([np.convolve(b[:, i], k, mode="valid") for i in (0, 1)], axis=1)]


def outline(points, sigma=7):
    """A closed smooth outline through the points; a point (x, y, "c") is a sharp corner."""
    corners = [i for i, p in enumerate(points) if len(p) > 2]
    p = [q[:2] for q in points]
    n = len(p)
    if not corners:
        wrapped = curve(p[-3:] + p + p[:4])
        return wrapped[60:60 + n * 20]
    out = []
    for a, b in zip(corners, corners[1:] + [corners[0] + n]):
        out += smooth(curve([p[i % n] for i in range(a, b + 1)]), sigma)[:-1]
    return out


def ellipse(cx, cy, rx, ry=None, turn=0, n=96):
    ry = rx if ry is None else ry
    c, s = math.cos(math.radians(turn)), math.sin(math.radians(turn))
    at = [2 * math.pi * i / n for i in range(n)]
    return [(cx + rx * math.cos(t) * c - ry * math.sin(t) * s, cy + rx * math.cos(t) * s + ry * math.sin(t) * c) for t in at]


def star(cx, cy, outer, inner, points, turn=-90):
    return [(cx + r * math.cos(t), cy + r * math.sin(t))
            for i in range(2 * points)
            for r, t in [(inner if i % 2 else outer, math.radians(turn + 180 * i / points))]]


def moved(points, scale, about, by):
    return [((x - about[0]) * scale + about[0] + by[0], (y - about[1]) * scale + about[1] + by[1]) for x, y in points]


def tile_outline():
    """The outline macOS 26 clips app icons to, on a square of side 1: Apple's continuous corner, its radius measured
    from the icons macOS draws. An icon whose corners reach past it can be shrunk into a gray frame."""
    radius = 217 / BODY

    def bezier(a, b, c, d):
        t = np.linspace(0, 1, 60)[:, None]
        a, b, c, d = np.array(a), np.array(b), np.array(c), np.array(d)
        return (1 - t) ** 3 * a + 3 * (1 - t) ** 2 * t * b + 3 * (1 - t) * t * t * c + t ** 3 * d
    corner = radius * np.vstack([bezier((0, 1.52866), (0, 1.08849), (0, 0.86841), (0.07491, 0.63149)),
                                 bezier((0.07491, 0.63149), (0.16906, 0.37282), (0.37282, 0.16906), (0.63149, 0.07491)),
                                 bezier((0.63149, 0.07491), (0.86841, 0), (1.08849, 0), (1.52866, 0))])
    back = corner[::-1]
    return np.vstack([corner, np.stack([1 - back[:, 0], back[:, 1]], 1), 1 - corner, np.stack([back[:, 0], 1 - back[:, 1]], 1)])


class Art:
    """The layers of one icon at one size, back to front. A width is in units, and never under `least` pixels."""

    def __init__(self, px):
        self.px, self.pixel, self.layers = px, CANVAS / px, []

    def width(self, units, least):
        return max(units, least * self.pixel)

    def fill(self, points, color, edge=None, edge_width=7, least=0.6):
        """A filled shape, with an outline of its own around it when `edge` gives a color."""
        if edge:
            self.line(points + points[:1], 2 * self.width(edge_width, least), edge)
        self.layers.append((points, 0, color))

    def line(self, points, width, color, least=0.0):
        """A band with round ends and joints along the points."""
        self.layers.append((points, self.width(width, least), color))

    def place(self, scale, about, by):
        self.layers = [(moved(p, scale, about, by), w * scale, c) for p, w, c in self.layers]


# ---- The loon: the outlines of loon G, traced ----

BIRD = [(777, 514), (770, 498), (759, 486), (745, 477), (720, 473), (693, 475), (665, 481), (637, 488), (611, 492),
        (587, 494), (564, 469), (539, 445), (511, 426), (479, 413), (446, 405), (416, 401), (382, 400), (348, 400),
        (314, 400), (280, 398), (246, 392), (214, 381), (194, 371), (183, 370), (180, 399), (197, 429), (219, 456),
        (243, 479), (271, 499), (299, 518, "c"), (318, 545), (335, 574), (356, 601), (381, 625), (409, 644), (440, 659),
        (472, 669), (506, 674), (540, 672), (573, 662), (603, 648), (632, 629), (660, 609), (690, 594), (723, 585),
        (757, 582), (791, 585), (825, 585), (841, 584), (851, 576), (851, 563), (822, 545), (791, 534)]
BIRD_WING = [(229, 422, "c"), (251, 448), (276, 471), (303, 492), (332, 510), (363, 525), (395, 537), (428, 547),
             (461, 553), (495, 556), (530, 556), (564, 552), (582, 548, "c"), (570, 521), (549, 494), (523, 471),
             (495, 452), (463, 439), (430, 432), (396, 429), (362, 428), (328, 429), (294, 430), (260, 427)]
COLLAR = [(617, 510), (619, 540), (623, 568), (630, 590), (641, 606)]
EYE = (737, 528)


def bird(art, wing, body=NAVY, collar=WHITE, between=None):
    art.fill(outline(BIRD), body)
    art.fill(outline(BIRD_WING), wing)
    if between:
        between()
    art.line(curve(COLLAR), 16, collar, least=1.1)
    x, y = EYE
    # A white eyeball with a dark pupil looking ahead. Under about 40 pixels a pupil cannot sit inside the white, and
    # the white alone is the eye.
    art.fill(ellipse(x, y, max(21, 0.62 * art.pixel)), WHITE)
    if art.px > 40:
        art.fill(ellipse(x + 7, y + 1, 12), INK)
    if art.px > 64:
        art.fill(ellipse(x + 11, y - 4, 4), WHITE)


# ---- The eight icons. Those worn move with the bird (`place`); the sky stays. ----

def grow(art):
    art.place(1.07, (514, 513), (-2, 0))


def spring(art):
    leaf, vein = (74, 118, 78), (52, 90, 60)
    for points, rib in [([(688, 422, "c"), (691, 376), (716, 350), (755, 333, "c"), (759, 373), (740, 408)], [(697, 408), (743, 351)]),
                        ([(708, 451, "c"), (731, 413), (768, 400), (809, 410, "c"), (787, 448), (747, 465)], [(722, 446), (790, 416)])]:
        art.fill(outline(points), leaf)
        if art.px > 64:
            art.line(rib, 5, vein)
    petals = [ellipse(667 + 56 * math.cos(t), 459 + 56 * math.sin(t), 40, 35, math.degrees(t))
              for t in [math.radians(-90 + 72 * i) for i in range(5)]]
    # Every edge first, so the petals read as one flower.
    for petal in petals:
        art.line(petal + petal[:1], 2 * art.width(6, 0.6), (222, 120, 130))
    for petal in petals:
        art.fill(petal, (255, 212, 212))
    if art.px > 64:
        for i in range(5):
            t = math.radians(-54 + 72 * i)
            art.line([(667, 459), (667 + 36 * math.cos(t), 459 + 36 * math.sin(t))], 7, (240, 160, 60))
    art.fill(ellipse(667, 459, 19), (240, 160, 60))
    bird(art, (117, 161, 191))
    grow(art)


def summer(art):
    edge, light = (226, 150, 40), (255, 250, 236)
    rays = [[(700 + r * math.cos(t), 292 + r * math.sin(t)) for r in (94, 130)] for t in [math.pi * i / 4 for i in range(8)]]
    if art.px <= 32:
        # Too thin here to hold both an edge and a light middle.
        for ray in rays:
            art.line(ray, 20, edge, least=1.0)
    else:
        width = art.width(20, 1.0)
        for ray in rays:
            art.line(ray, width + 2 * art.width(6, 0.5), edge)
        for ray in rays:
            art.line(ray, width, light)
    art.fill(ellipse(700, 292, 62), light, edge, 6, 0.5)
    sky = art.layers
    art.layers = []
    bird(art, (92, 186, 188))
    grow(art)
    art.layers = sky + art.layers


def autumn(art):
    rust, dark, gold = (201, 90, 44), (110, 48, 26), (240, 164, 98)
    half = [(0, 122), (10, 98), (24, 100), (14, 52), (44, 82), (48, 66), (72, 72), (62, 52), (78, 42), (32, 20), (42, -4), (7, 8)]
    c, n = math.cos(math.radians(47)), math.sin(math.radians(47))
    leaf = [(766 + 1.2 * (x * c - y * n), 292 + 1.2 * (x * n + y * c)) for x, y in half + [(-x, y) for x, y in half[:0:-1]]]
    art.fill(leaf, rust, rust, 5, 0)
    art.line(curve([(700, 354), (766, 292), (793, 262), (808, 224)]), 11, dark, least=0.8)
    sky = art.layers
    art.layers = []

    def veins():
        if art.px <= 32:
            return
        art.line(curve([(283, 449), (420, 499), (578, 551)]), 9, gold, least=0.7)
        if art.px > 64:
            for vein in ([(425, 500), (398, 513), (374, 515)], [(425, 500), (413, 473), (392, 454)],
                         [(507, 527), (482, 538), (458, 542)], [(507, 527), (499, 497), (479, 474)]):
                art.line(curve(vein), 8, gold)
    bird(art, rust, between=veins)
    grow(art)
    art.layers = sky + art.layers


def winter(art):
    for x, y, r in [(340, 192, 18), (558, 187, 13), (772, 216, 17), (248, 260, 13), (458, 284, 23), (658, 262, 15), (842, 336, 18),
                    (594, 372, 14), (734, 420, 22), (850, 512, 14), (178, 584, 15), (249, 712, 22), (362, 778, 14), (780, 800, 18)]:
        art.fill(ellipse(x, y, max(r, 0.55 * art.pixel)), WHITE, (126, 150, 206), 4, 0)
    sky = art.layers
    art.layers = []
    bird(art, (205, 220, 246))
    grow(art)
    art.layers = sky + art.layers


def classic(art):
    bird(art, (152, 177, 200))
    grow(art)


def beanie(art):
    red, brim, rib, tan = (199, 72, 66), (158, 48, 47), (208, 88, 80), (205, 161, 137)
    bird(art, (152, 177, 200))
    art.fill(ellipse(634, 393, 49), WHITE, tan, 4, 0.8)
    art.fill(outline([(774, 494), (779, 460), (768, 435), (749, 424), (738, 423), (711, 403), (678, 393), (645, 401), (621, 425),
                      (611, 457), (611, 484), (611, 518), (619, 537), (633, 540), (663, 524), (692, 507), (724, 495), (753, 492)]), red)
    art.fill(outline([(727, 420), (695, 430), (663, 442), (634, 459), (614, 482), (610, 515), (619, 536), (633, 540), (663, 524),
                      (692, 507), (724, 495), (752, 492), (771, 493, "c"), (779, 468), (769, 437), (750, 424), (738, 423)]), brim)
    if art.px > 64:
        for top, bottom in [((632, 489), (648, 524)), ((653, 473), (667, 509)), ((675, 461), (687, 497)), ((698, 452), (708, 489)),
                            ((721, 446), (730, 483)), ((745, 443), (752, 480))]:
            art.line([top, bottom], 11, rib)
    grow(art)


def sailor(art):
    band, visor, edge = (27, 58, 116), (22, 44, 88), (112, 138, 172)
    bird(art, (147, 176, 203))
    art.fill([(596, 484), (670, 435), (748, 415), (758, 464), (679, 483), (618, 518)], CREAM, edge, 6, 0.6)
    art.fill(outline([(555, 464), (564, 440), (595, 412), (626, 383), (661, 364), (699, 354), (735, 356), (761, 370), (768, 392),
                      (756, 417), (718, 429), (672, 444), (629, 466), (598, 488), (573, 485)]), CREAM, edge, 6, 0.6)
    art.fill(curve([(602, 494), (648, 461), (698, 438), (750, 426)]) + curve([(754, 444), (701, 456), (651, 479), (612, 510)]), band)
    art.fill(outline([(614, 519, "c"), (655, 488), (703, 466), (749, 459), (770, 472), (775, 492), (761, 502), (729, 497), (688, 503),
                      (651, 518)]), visor)
    if art.px > 32:
        art.line([(684, 385), (691, 421)], 8, band, least=0.8)
        art.line(curve([(667, 408), (675, 420), (691, 423), (705, 413), (708, 399)]), 8, band, least=0.8)
    if art.px > 64:
        art.line([(674, 394), (697, 388)], 7, band)
        art.line(ellipse(714, 449, 7) + [(689, 377)], 5, band)
    grow(art)


def stargazer(art):
    cap, edge = (92, 78, 190), (190, 184, 246)
    for x, y, r in [(254, 254, 9), (418, 202, 9), (596, 247, 10), (426, 318, 10), (850, 382, 9), (178, 582, 9), (366, 784, 9), (730, 768, 11)]:
        art.fill(ellipse(x, y, max(r, 0.45 * art.pixel)), (222, 220, 255))
    art.fill(star(262, 722, 22, 7, 4), WHITE)
    art.fill(star(772, 262, 66, 21, 4), GOLD)
    sky = art.layers
    art.layers = []
    bird(art, (206, 204, 250), body=(136, 142, 214))
    art.fill(outline([(622, 479), (606, 437), (582, 408), (561, 400), (545, 411), (527, 399), (528, 374), (545, 351), (575, 337), (617, 336),
                      (664, 350), (706, 379), (738, 412), (755, 448), (690, 485)]), cap, edge, 5, 0.5)
    if art.px > 64:
        for x, y, r in [(559, 374, 10), (604, 365, 14), (655, 377, 11), (645, 418, 14), (698, 407, 12)]:
            art.fill(star(x, y, r, r * 0.42, 5), WHITE)
    art.fill(outline([(612, 493), (615, 473), (640, 454), (680, 437), (723, 432), (760, 437), (775, 455), (776, 478), (767, 498), (740, 489),
                      (696, 490), (662, 504), (642, 523), (623, 517)]), CREAM, (150, 128, 150), 5, 0.4)
    art.fill(star(534, 427, 36, 17, 5), GOLD, (110, 74, 40), 4, 0)
    grow(art)
    art.layers = sky + art.layers


TILES = {"spring": (189, 205, 175), "summer": (254, 221, 144), "autumn": (249, 226, 217), "winter": (164, 185, 225),
         "classic": (253, 241, 227), "beanie": (253, 241, 227), "sailor": (171, 192, 215), "stargazer": (25, 40, 83)}
DRAWINGS = {"spring": spring, "summer": summer, "autumn": autumn, "winter": winter,
            "classic": classic, "beanie": beanie, "sailor": sailor, "stargazer": stargazer}


def margin(px):
    """The clear pixels on each side of the tile."""
    return round((CANVAS - BODY) / 2 * px / CANVAS)


def render(name, px=CANVAS, edge=None):
    """The icon drawn on a square of `px` pixels, clear outside its tile, `edge` pixels in from each side."""
    edge = margin(px) if edge is None else edge
    art = Art(px)
    DRAWINGS[name](art)
    # The tile a whole number of pixels wide, with the same whole margin on each side.
    tile = px - 2 * edge
    fit = tile / (BODY * px / CANVAS)
    # Drawn this many times larger, then averaged square by square: each pixel is the share of the shape it covers.
    over = max(6, math.ceil(4096 / px))
    unit = px * over / CANVAS
    big = px * over
    image = Image.new("RGB", (big, big), TILES[name])
    draw = ImageDraw.Draw(image)

    def scaled(points):
        mid = (big - 1) / 2
        return [((x - CANVAS / 2) * fit * unit + mid, (y - CANVAS / 2) * fit * unit + mid) for x, y in points]

    for points, width, color in art.layers:
        at = scaled(points)
        if width == 0:
            draw.polygon(at, fill=color)
            continue
        w = width * fit * unit
        draw.line(at, fill=color, width=round(w))
        for x, y in at:
            draw.ellipse((x - w / 2, y - w / 2, x + w / 2, y + w / 2), fill=color)
    mask = Image.new("L", (big, big), 0)
    # Half a sample in: Pillow also fills the samples a polygon's edge runs through.
    ImageDraw.Draw(mask).polygon([(x * (tile * over - 1) + edge * over, y * (tile * over - 1) + edge * over)
                                  for x, y in tile_outline()], fill=255)
    out = image.reduce(over)
    out.putalpha(mask.reduce(over))
    clear = Image.new("RGBA", (px, px), (0, 0, 0, 0))
    clear.paste(out, (0, 0), out.getchannel("A").point(lambda a: 255 if a else 0))
    return clear


def bundle_icon(name, path):
    """An .icns for an app bundle. macOS 26 redraws every size it shows. It draws the small ones sharper from 128
    pixels than from elements of 32 and 64, and frames what it takes from 1x elements of 16 and 32 in gray."""
    with tempfile.TemporaryDirectory(suffix=".iconset") as iconset:
        for points in (128, 256, 512):
            for scale in (1, 2):
                px = points * scale
                # Unseen grain. macOS 26 takes a perfectly flat drawing apart and lays its glass on the bird.
                art = np.asarray(render(name, px)).astype(float)
                art[:, :, :3] += np.random.default_rng(1).normal(0, 2.5, (px, px, 1))
                image = Image.fromarray(art.round().clip(0, 255).astype(np.uint8), "RGBA")
                image.save(f"{iconset}/icon_{points}x{points}{'@2x' if scale == 2 else ''}.png")
        subprocess.run(["iconutil", "-c", "icns", iconset, "-o", path], check=True)


def dock_picture(name):
    """The icon with the rim of light and the shadow macOS 26 draws on the icon of an app that is not running, so
    Loon's Dock tile keeps its look as Loon opens. The amounts are measured from what macOS draws at 256 pixels."""
    px, edge = 256, 24
    flat = np.asarray(render(name, px, edge)).astype(float)
    tile = flat[:, :, 3:] / 255
    # The Dock blurs the picture whatever its size; one drawn for the Dock's exact icon size came out softest. In a Dock
    # of 46 points this sharpening came closest to the icon drawn at that size; twice as much overshot it.
    solid = Image.new("RGBA", (px, px), TILES[name] + (255,))
    solid.alpha_composite(Image.fromarray(flat.astype(np.uint8), "RGBA"))
    flat[:, :, :3] = np.asarray(solid.convert("RGB").filter(ImageFilter.UnsharpMask(1.5, 40, 0)))
    # The distance of each pixel's middle from the outline, and which way the outline faces there.
    outline = tile_outline() * (px - 2 * edge) + edge
    start, side = outline, np.roll(outline, -1, 0) - outline
    keep = np.hypot(*side.T) > 0
    start, side = start[keep], side[keep]
    middles = np.stack(np.meshgrid(np.arange(px) + 0.5, np.arange(px) + 0.5), -1)[:, :, None]
    along = (((middles - start) * side).sum(-1) / (side ** 2).sum(-1)).clip(0, 1)
    away = np.hypot(*np.moveaxis(middles - start - along[..., None] * side, -1, 0))
    nearest = away.argmin(-1)
    depth = np.take_along_axis(away, nearest[..., None], -1)
    facing = (side[:, 0] - side[:, 1]) / np.hypot(*side.T) / math.sqrt(2)
    # Light from the top left, and less of it from the bottom right, fading over the outermost four pixels.
    light = np.where(facing > 0, 0.1 + 0.45 * facing ** 2, 0.1 + 0.32 * abs(facing) ** 3.4)[nearest][..., None]
    # macOS lights a light tile more than a dark one.
    bright = flat[:, :, :3].mean(-1, keepdims=True) / 255
    light *= np.interp(bright, [0.15, 0.5, 0.75, 0.93], [1, 1.16, 1.55, 2.6])
    rim = (light * ((4.5 - depth) / 3).clip(0, 1)).clip(0, 1)
    shade = Image.fromarray(flat[:, :, 3].astype(np.uint8)).filter(ImageFilter.GaussianBlur(5))
    shadow = np.roll(np.asarray(shade).astype(float), 3, 0)[..., None] / 255 * 0.32
    alpha = tile + shadow * (1 - tile)
    colour = (flat[:, :, :3] + (255 - flat[:, :, :3]) * rim) * tile / alpha.clip(1 / 255)
    return Image.fromarray(np.dstack([colour, alpha * 255]).round().clip(0, 255).astype(np.uint8), "RGBA")


def write_icon(name, folder):
    render(name).save(folder / f"{name}.png", optimize=True)
    for px in SIZES:
        render(name, px).save(folder / f"{name}-{px}.png", optimize=True)
    dock_picture(name).save(folder / f"{name}-dock.png", optimize=True)


def main():
    root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[2]
    icons, site = root / "macOS/App/Icons", root / "site"
    with ProcessPoolExecutor(4) as pool:
        list(pool.map(write_icon, NAMES, [icons] * len(NAMES)))
    bundle_icon("beanie", icons / "AppIcon.icns")
    # The site shows Beanie; site/plain keeps the plain loon's files (site/build.sh).
    for name, folder in (("beanie", site), ("classic", site / "plain")):
        for file, px in (("favicon.png", 64), ("apple-touch-icon.png", 180), ("icon.png", 256)):
            render(name, px).save(folder / file, optimize=True)


if __name__ == "__main__":
    main()
