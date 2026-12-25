#!/usr/bin/env python3
"""The belfry's tower, yard and props. Python is a developer tool, never a build input.

Run to regenerate the committed assets, or --check to compare without writing.
Metres, +Y up, -Z ahead, CCW triangles (ADR-0048). The places here are those `tower.fdt` names:
its ladders, ledges, lift and hoist are records, and this is what they stand on.
"""
import argparse
import json
import math
from pathlib import Path
import struct
import zlib

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "samples/belfry/content/models"

# The buttress: a quarter circle from the yard to vertical, a straight, and a quarter circle on to
# the balcony. Each arc is tangent to what it meets, so nothing but the facets turns a walker.
BUTTRESS_HALF = 1.5
FOOT_X, FOOT_RADIUS, FOOT_SEGMENTS = 12.5, 5.0, 30
FACE_X = FOOT_X - FOOT_RADIUS
TOP_RADIUS, TOP_SEGMENTS = 1.5, 18
BALCONY_Y = 12.0

FLOORS = (6.0, 12.0, 18.0)


def cross(a, b):
    return (a[1]*b[2] - a[2]*b[1], a[2]*b[0] - a[0]*b[2], a[0]*b[1] - a[1]*b[0])


def sub(a, b):
    return tuple(x - y for x, y in zip(a, b))


def dot(a, b):
    return sum(x*y for x, y in zip(a, b))


def unit(a):
    n = math.sqrt(dot(a, a))
    return tuple(x / n for x in a)


def planar_uv(p, n):
    """Two metres a tile, on the plane the face mostly lies in."""
    ax = max(range(3), key=lambda k: abs(n[k]))
    u, v = ((p[2], -p[1]), (p[0], p[2]), (p[0], -p[1]))[ax]
    return (u / 2, v / 2)


class Node:
    """One glTF node: triangles by material, each vertex its own normal."""

    def __init__(self, name):
        self.name, self.parts = name, {}

    def face(self, material, points, normal, normals=None, uvs=None):
        """A convex polygon facing `normal`, whichever way round its points came."""
        for i in range(1, len(points) - 1):
            c = cross(sub(points[i], points[0]), sub(points[i+1], points[0]))
            if dot(c, c) > 1e-12:
                if dot(c, normal) < 0:
                    points = points[::-1]
                    normals = normals and normals[::-1]
                    uvs = uvs and uvs[::-1]
                break
        verts, indices = self.parts.setdefault(material, ([], []))
        base = len(verts)
        for i, p in enumerate(points):
            verts.append((p, normals[i] if normals else normal, uvs[i] if uvs else planar_uv(p, normal)))
        for i in range(1, len(points) - 1):
            indices.extend((base, base + i, base + i + 1))

    def box(self, material, lo, hi):
        for k in range(3):
            i, j = [a for a in range(3) if a != k]
            for side, at in ((-1, lo[k]), (1, hi[k])):
                pts = []
                for a, b in ((lo[i], lo[j]), (hi[i], lo[j]), (hi[i], hi[j]), (lo[i], hi[j])):
                    p = [0, 0, 0]
                    p[k], p[i], p[j] = at, a, b
                    pts.append(tuple(p))
                self.face(material, pts, tuple(side if a == k else 0 for a in range(3)))

    def tube(self, material, profile, segments, centre=(0, 0, 0)):
        """A solid turned about +Y: (radius, y) from the bottom up, closed by its first and last."""
        def at(r, y, i):
            a = 2 * math.pi * (i % segments) / segments
            return (centre[0] + r * math.cos(a), centre[1] + y, centre[2] + r * math.sin(a))
        for (r0, y0), (r1, y1) in zip(profile, profile[1:]):
            slope = unit((y1 - y0, r0 - r1, 0))
            for i in range(segments):
                pts, nrm, uvs = [], [], []
                for r, y, k in ((r0, y0, i), (r0, y0, i+1), (r1, y1, i+1), (r1, y1, i)):
                    a = 2 * math.pi * (k % segments) / segments
                    pts.append(at(r, y, k))
                    nrm.append((slope[0]*math.cos(a), slope[1], slope[0]*math.sin(a)))
                    uvs.append((k / segments * 2, -y / 2))
                a = 2 * math.pi * (i + .5) / segments
                facing = (slope[0]*math.cos(a), slope[1], slope[0]*math.sin(a))
                if r0 == 0:
                    pts, nrm, uvs = pts[1:], nrm[1:], uvs[1:]
                elif r1 == 0:
                    pts, nrm, uvs = pts[:3], nrm[:3], uvs[:3]
                self.face(material, pts, facing, nrm, uvs)
        for (r, y), n in ((profile[0], (0, -1, 0)), (profile[-1], (0, 1, 0))):
            if r > 0:
                self.face(material, [at(r, y, i) for i in range(segments)], n)


class Blocks:
    """Solid boxes added and cut in turn, whose outside alone is emitted: no wall inside a wall, and
    no seam where two boxes meet."""

    def __init__(self):
        self.ops = []

    def add(self, material, x, y, z):
        self.ops.append((material, x, y, z))

    def cut(self, x, y, z):
        self.ops.append((None, x, y, z))

    def emit(self, node):
        lines = [sorted({v for op in self.ops for v in op[1 + k]}) for k in range(3)]
        index = [{v: i for i, v in enumerate(line)} for line in lines]
        size = [len(line) - 1 for line in lines]
        cells = [[[None] * size[2] for _ in range(size[1])] for _ in range(size[0])]
        for op in self.ops:
            spans = [range(index[k][op[1+k][0]], index[k][op[1+k][1]]) for k in range(3)]
            for i in spans[0]:
                for j in spans[1]:
                    for k in spans[2]:
                        cells[i][j][k] = op[0]

        def cell(c):
            if any(not 0 <= c[k] < size[k] for k in range(3)):
                return None
            return cells[c[0]][c[1]][c[2]]

        for k in range(3):
            i, j = [a for a in range(3) if a != k]
            for side in (-1, 1):
                for layer in range(size[k]):
                    mask = {}
                    for a in range(size[i]):
                        for b in range(size[j]):
                            c = [0, 0, 0]
                            c[k], c[i], c[j] = layer, a, b
                            here = cell(c)
                            c[k] += side
                            if here and not cell(c):
                                mask[(a, b)] = here
                    at = lines[k][layer + (side > 0)]
                    for a in range(size[i]):
                        for b in range(size[j]):
                            material = mask.get((a, b))
                            if not material:
                                continue
                            b1 = b
                            while mask.get((a, b1)) == material:
                                b1 += 1
                            a1 = a + 1
                            while all(mask.get((a1, n)) == material for n in range(b, b1)):
                                a1 += 1
                            for m in range(a, a1):
                                for n in range(b, b1):
                                    del mask[(m, n)]
                            pts = []
                            for u, v in ((a, b), (a1, b), (a1, b1), (a, b1)):
                                p = [0, 0, 0]
                                p[k], p[i], p[j] = at, lines[i][u], lines[j][v]
                                pts.append(tuple(p))
                            node.face(material, pts, tuple(side if n == k else 0 for n in range(3)))


# --- the tower -----------------------------------------------------------------------------------

def tower():
    b = Blocks()
    b.add("Stone", (-4.5, 4.5), (-.7, 25), (-4.5, 4.5))
    b.cut((-4, 4), (0, 25), (-4, 4))
    # The ground floor is flags, the three above it boards, a quarter of a metre thick.
    for y in FLOORS:
        b.add("Boards", (-4, 4), (y - .25, y), (-4, 4))
    # The door, the sill window the block leads to, and the way out to the balcony.
    b.cut((-.8, .8), (0, 2.4), (4, 4.5))
    b.cut((-4.5, -4), (3.1, 5.1), (2, 3))
    b.cut((4, 4.5), (BALCONY_Y, BALCONY_Y + 2.2), (-.7, .7))
    # Slits, and the lamp room's window, which `glass` fills.
    b.cut((-4.5, -4), (7.4, 9.2), (2.4, 2.7))
    b.cut((4, 4.5), (7.4, 9.2), (1, 1.3))
    b.cut((-2.15, -1.85), (7.4, 9.2), (4, 4.5))
    b.cut((1.85, 2.15), (7.4, 9.2), (4, 4.5))
    b.cut((-4.5, -4), (13.4, 15.2), (-2.2, -1.9))
    b.cut((-1.35, 1.35), (12.9, 15.3), (4, 4.5))
    # The chamber's four arches; `arches` rounds their heads.
    for side in ((-4.5, -4), (4, 4.5)):
        b.cut(side, (19, 23), (-1.5, 1.5))
        b.cut((-1.5, 1.5), (19, 23), side)
    # The ladders' hatches: against the west wall, climbed facing the floor they come up through.
    for y in (6.0, 18.0):
        b.cut((-4, -2.8), (y - .25, y), (0, 1.4))
    # What is left of a stair on the north wall: three blocks, each 1.9 above the last, and the well
    # over them. The last is a step below the lamp room.
    for top, front in ((7.9, -1.3), (9.8, -2.2), (11.7, -3.1)):
        b.add("Stone", (-2.6, .6), (6, top), (-4, front))
    b.cut((-2.6, .6), (11.75, 12), (-4, -1.8))
    # The lift's shaft, open to the south at every floor. The gap to the platform there is wider
    # than a keeper's radius, so somebody at its edge rises clear of the floors.
    b.add("Stone", (2.1, 2.25), (0, 19), (-4, -1.98))
    b.cut((2.25, 4), (-.3, 18), (-4, -1.98))
    # The counterweight's slot, too narrow to fall through.
    b.cut((1.65, 2.1), (5.75, 18), (-4, -2.9))
    # Beams over the chamber, and nothing over them.
    b.add("Boards", (-4, 4), (22.6, 22.9), (-.65, -.15))
    b.add("Boards", (-4, 4), (22.6, 22.9), (-3.35, -2.85))
    # Crates to keep out of a lamp's light behind.
    b.add("Boards", (-.6, .6), (0, 1.1), (-.6, .6))
    b.add("Boards", (-.2, .6), (1.1, 1.9), (-.5, .3))
    b.add("Boards", (.3, 1.3), (6, 7.1), (.5, 1.5))
    # The balcony, the wall under it that the buttress leans on, and its parapet.
    b.add("Stone", (4.5, 6), (-.7, 12), (-BUTTRESS_HALF, BUTTRESS_HALF))
    b.add("Stone", (4.5, 6), (11.7, 12), (-3.5, 3.5))
    for lo, hi in ((-3.5, -BUTTRESS_HALF), (BUTTRESS_HALF, 3.5)):
        b.add("Stone", (5.8, 6), (12, 12.9), (lo, hi))
    for lo, hi in ((-3.5, -3.3), (3.3, 3.5)):
        b.add("Stone", (4.5, 6), (12, 12.9), (lo, hi))
    # The ledge under the sill window: 1.9 above the block once it is pushed there.
    b.add("Stone", (-5.3, -4.5), (-.7, 3.1), (1.6, 3.4))
    node = Node("Tower")
    b.emit(node)
    return node


def arches():
    """What fills the corners between each chamber opening and its half circle."""
    node, spring, r, n = Node("Arches"), 21.5, 1.5, 12
    for axis in (0, 2):
        for a, b in ((-4.5, -4), (4, 4.5)):
            def at(u, y, d):
                return (d, y, u) if axis == 0 else (u, y, d)
            for side in (-1, 1):
                pts = [(side * r * math.cos(t), spring + r * math.sin(t))
                       for t in (math.pi / 2 * i / n for i in range(n + 1))]
                for (u0, y0), (u1, y1) in zip(pts, pts[1:]):
                    for d, s in ((a, -1), (b, 1)):
                        node.face("Stone", [at(side*r, spring + r, d), at(u0, y0, d), at(u1, y1, d)],
                                  (s, 0, 0) if axis == 0 else (0, 0, s))
                    mid = (-(u0 + u1) / 2, spring - (y0 + y1) / 2)
                    inward = (0, mid[1], mid[0]) if axis == 0 else (mid[0], mid[1], 0)
                    node.face("Stone", [at(u0, y0, a), at(u0, y0, b), at(u1, y1, b), at(u1, y1, a)],
                              unit(inward))
    return node


def buttress():
    node, z = Node("Buttress"), BUTTRESS_HALF
    # Each point of the profile and its normal, from the yard up. The ends are written, not
    # computed, so they meet the yard and the balcony exactly.
    curve = [((FOOT_X, 0.0), (0.0, 1.0))]
    for i in range(1, FOOT_SEGMENTS):
        a = math.pi / 2 * i / FOOT_SEGMENTS
        curve.append(((FOOT_X - FOOT_RADIUS*math.sin(a), FOOT_RADIUS - FOOT_RADIUS*math.cos(a)),
                      (math.sin(a), math.cos(a))))
    curve.append(((FACE_X, FOOT_RADIUS), (1.0, 0.0)))
    base = BALCONY_Y - TOP_RADIUS
    for i in range(1, 4):
        curve.append(((FACE_X, FOOT_RADIUS + (base - FOOT_RADIUS) * i / 3), (1.0, 0.0)))
    for i in range(1, TOP_SEGMENTS):
        a = math.pi / 2 * i / TOP_SEGMENTS
        curve.append(((FACE_X - TOP_RADIUS + TOP_RADIUS*math.cos(a), base + TOP_RADIUS*math.sin(a)),
                      (math.cos(a), math.sin(a))))
    curve.append(((FACE_X - TOP_RADIUS, BALCONY_Y), (0.0, 1.0)))
    along = 0.0
    for ((x0, y0), n0), ((x1, y1), n1) in zip(curve, curve[1:]):
        step = math.hypot(x1 - x0, y1 - y0)
        mid = unit((n0[0] + n1[0], n0[1] + n1[1], 0))
        node.face("Mussels", [(x0, y0, -z), (x0, y0, z), (x1, y1, z), (x1, y1, -z)], mid,
                  [(*n0, 0), (*n0, 0), (*n1, 0), (*n1, 0)],
                  [(-z / 2, along / 2), (z / 2, along / 2), (z / 2, (along + step) / 2), (-z / 2, (along + step) / 2)])
        for s in (-1, 1):
            node.face("Stone", [(FACE_X - TOP_RADIUS, 0.0, s*z), (x0, y0, s*z), (x1, y1, s*z)], (0, 0, s))
        along += step
    return node


# --- the yard ------------------------------------------------------------------------------------

def clamp(v):
    return max(0.0, min(1.0, v))


def ground(x, z):
    """The yard's height: level round the tower and out to the buttress, and low to the south."""
    south = clamp((z - 6.5) / 5)
    west = .8 * clamp((-x - 10) / 3)
    north = .8 * clamp((-z - 7) / 6)
    east = .8 * clamp((x - 8) / 5) * clamp((abs(z) - 2.5) / 2)
    return -max(south, west, north, east) + 0.0


def yard():
    xs = [-14, -13, -12, -11, -10, -9, -8, -6.75, -5.5, -4.5, -3, -1.75, -.9, .9, 1.75, 3, 4.5, 6, 7, 8, 9.25, 10.5, 11.5, 12.5, 13.25, 14]
    zs = [-14, -13, -12, -11, -10, -9, -8, -7, -5.75, -4.5, -3.5, -2.5, -1.5, 0, 1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.5, 8.5, 9.5, 10.5, 11.5, 12.75, 14]
    node = Node("Yard")

    def material(x, z):
        if abs(x) < .9 and z < 11.5 and z > 4.5:
            return "Boards"
        if (x < -3 and z > 8.5) or (x < -8 and z < -4.5):
            return "Weed"
        if (x > 1.75 and 5.5 < z < 10.5) or (x > 6 and z < -5.75):
            return "Wet"
        return "Flags"

    def point(x, z):
        return (float(x), ground(x, z), float(z))

    def normal(x, z):
        e = .25
        return unit((ground(x - e, z) - ground(x + e, z), 2 * e, ground(x, z - e) - ground(x, z + e)))

    for x0, x1 in zip(xs, xs[1:]):
        for z0, z1 in zip(zs, zs[1:]):
            mx, mz = (x0 + x1) / 2, (z0 + z1) / 2
            if abs(mx) < 4.5 and abs(mz) < 4.5:
                continue
            if 4.5 < mx < FOOT_X and abs(mz) < BUTTRESS_HALF:
                continue
            corners = [(x0, z0), (x0, z1), (x1, z1), (x1, z0)]
            for tri in ((0, 1, 2), (0, 2, 3)):
                at = [corners[i] for i in tri]
                node.face(material(mx, mz), [point(*c) for c in at], (0, 1, 0), [normal(*c) for c in at],
                          [(c[0] / 2, c[1] / 2) for c in at])
    return node


def sea_wall():
    """Higher than a keeper can reach, so the yard is left by the tower or not at all."""
    b = Blocks()
    b.add("Stone", (-14.7, 14.7), (-3, 2.8), (-14.7, 14.7))
    b.cut((-14, 14), (-3, 2.8), (-14, 14))
    node = Node("SeaWall")
    b.emit(node)
    return node


def rails():
    """Iron that is solid: the counterweight's cage and the hoist's frame."""
    node = Node("Rails")
    for z in (-3.7, -3.4, -3.1, -2.88):
        node.box("Iron", (1.58, 0, z - .02), (1.62, 19.2, z + .02))
    for x in (1.75, 1.95):
        node.box("Iron", (x - .02, 0, -2.88), (x + .02, 19.2, -2.84))
    for y in FLOORS:
        node.box("Iron", (1.58, y + 1.15, -4), (1.62, y + 1.2, -2.84))
        node.box("Iron", (1.58, y + 1.15, -2.88), (2.1, y + 1.2, -2.84))
    for x in (-1.4, 1.4):
        node.box("Iron", (x - .06, 18, 2.54), (x + .06, 20.4, 2.66))
    node.box("Iron", (-1.5, 20.3, 2.54), (1.5, 20.42, 2.66))
    return node


def fittings():
    """What nothing collides with: ladders, the lift's guides, lamp brackets and the bell's straps."""
    node = Node("Fittings")
    for foot in (0.0, 12.0):
        for x in (-3.67, -3.17):
            node.box("Iron", (x - .025, foot, .01), (x + .025, foot + 6, .07))
        for i in range(1, 20):
            y = foot + .3 * i
            node.box("Iron", (-3.67, y - .015, .025), (-3.17, y + .015, .055))
    for x, z in ((3.95, -3.95), (3.95, -2.25), (2.3, -3.95)):
        node.box("Iron", (x - .03, -.3, z - .03), (x + .03, 22.6, z + .03))
    for x, y, z in LAMPS:
        node.box("Iron", (x - .09, y - .17, z - .09), (x + .09, y - .13, z + .09))
        node.box("Iron", (x - .09, y + .13, z - .09), (x + .09, y + .19, z + .09))
        node.box("Lamp", (x - .06, y - .13, z - .06), (x + .06, y + .13, z + .06))
    return node


# Where each lamp hangs; `look.fdt` lights the same places.
LAMPS = ((3.7, 2.7, 2.0), (3.7, 8.8, 2.6), (0.0, 14.8, 0.6), (0.0, 3.1, 4.8))


def glass():
    """The lamp room's window: three coloured panes, whose colours the low sun lays on the floor."""
    node = Node("Glass")
    for i, material in enumerate(("GlassAmber", "GlassSea", "GlassRose")):
        x = -1.35 + .9 * i
        node.box(material, (x + .03, 12.95, 4.23), (x + .87, 15.25, 4.27))
    for x in (-1.35, -.45, .45, 1.35):
        node.box("Iron", (max(x - .03, -1.35), 12.9, 4.21), (min(x + .03, 1.35), 15.3, 4.29))
    return node


def seabed():
    node = Node("Seabed")
    e = 90.0
    node.face("Seabed", [(-e, -3.0, -e), (-e, -3.0, e), (e, -3.0, e), (e, -3.0, -e)], (0, 1, 0))
    return node


# --- textures ------------------------------------------------------------------------------------

def noise(seed):
    """A fixed LCG, so nothing here depends on Python's random module."""
    state = seed & 0xFFFFFFFF
    while True:
        state = (state * 1664525 + 1013904223) & 0xFFFFFFFF
        yield (state >> 8) / float(1 << 24)


SIDE = 64


def png(pixels):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    rows = b"".join(b"\0" + b"".join(bytes((*pixels[y*SIDE + x], 255)) for x in range(SIDE)) for y in range(SIDE))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", SIDE, SIDE, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b""))


def paint(seed, shade):
    """`shade(x, y, n)` gives a colour; `n` is this pixel's noise in [0, 1). Quantised, so it packs."""
    source, out = noise(seed), []
    for y in range(SIDE):
        for x in range(SIDE):
            n = int(next(source) * 8) / 8
            out.append(tuple(max(0, min(255, int(c))) for c in shade(x, y, n)))
    return png(out)


def scaled(colour, k):
    return tuple(c * k for c in colour)


def textures():
    tones = [.86 + .28 * v for v, _ in zip(noise(5), range(64))]

    def stone(x, y, n):
        row = y // 16
        column = ((x + 16 * (row % 2)) % 64) // 32
        if y % 16 == 0 or (x + 16 * (row % 2)) % 32 == 0:
            return scaled((92, 88, 82), .8 + .2 * n)
        return scaled((158, 150, 136), tones[row*2 + column] * (.93 + .1 * n))

    def flags(x, y, n):
        if x % 32 == 0 or y % 32 == 0:
            return scaled((84, 84, 82), .8 + .2 * n)
        return scaled((138, 136, 130), tones[20 + x // 32 + 2 * (y // 32)] * (.92 + .12 * n))

    def boards(x, y, n):
        plank = y // 8
        if y % 8 == 0:
            return (62, 46, 32)
        return scaled((142, 106, 70), tones[30 + plank] * (.9 + .06 * ((x // 9 + plank * 3) % 3) + .06 * n))

    def weed(x, y, n):
        return scaled((112, 146, 72) if (x * 7 + y * 3) % 11 > 3 else (78, 108, 60), .75 + .5 * n)

    def wet(x, y, n):
        return scaled((104, 114, 118) if x % 32 and y % 32 else (66, 74, 78), .92 + .12 * n)

    def mussels(x, y, n):
        cx, cy = (x + 4 * ((y // 8) % 2)) % 8 - 3.5, y % 8 - 3.5
        d = (cx * cx * 1.6 + cy * cy) / 20
        return scaled((98, 108, 156), 1.35 - d + .2 * n) if d < 1 else scaled((150, 150, 132), .8 + .3 * n)

    return {name + ".png": paint(seed, f) for seed, (name, f) in enumerate(
        (("stone", stone), ("flags", flags), ("boards", boards), ("weed", weed), ("wet", wet), ("mussels", mussels)), 101)}


# name: (colour or texture, metallic, roughness, extra)
MATERIALS = {
    "Stone": ("stone", 0, .9), "Flags": ("flags", 0, .85), "Boards": ("boards", 0, .75),
    "Weed": ("weed", 0, .95), "Wet": ("wet", 0, .25), "Mussels": ("mussels", 0, .5),
    "Iron": ((.13, .13, .14, 1), .8, .5), "Seabed": ((.05, .07, .08, 1), 0, .9),
    "Bronze": ((.55, .36, .16, 1), .9, .38), "Lead": ((.27, .28, .3, 1), .7, .55),
    "Rope": ((.5, .4, .26, 1), 0, .95), "Brass": ((.75, .55, .22, 1), .9, .35),
    "Lamp": ((.9, .6, .3, 1), 0, .6), "Timber": ((.36, .25, .16, 1), 0, .8),
    "GlassAmber": ((1, .55, .12, .45), 0, .1), "GlassSea": ((.12, .6, .75, .45), 0, .1),
    "GlassRose": ((.85, .16, .3, .45), 0, .1),
}


def gltf(stem, nodes):
    binary, views, accessors, meshes, names = bytearray(), [], [], [], []

    def accessor(values, width, fmt, component, kind, bounds=False):
        while len(binary) % 4:
            binary.append(0)
        start = len(binary)
        for value in values:
            binary.extend(struct.pack("<" + fmt * width, *value))
        views.append({"buffer": 0, "byteOffset": start, "byteLength": len(binary) - start})
        a = {"bufferView": len(views) - 1, "componentType": component, "count": len(values), "type": kind}
        if bounds:
            # As stored: the bounds of the f32 values, not of the f64 ones that made them.
            stored = [struct.unpack("<" + fmt * width, struct.pack("<" + fmt * width, *v)) for v in values]
            a.update(min=[min(v[k] for v in stored) for k in range(width)],
                     max=[max(v[k] for v in stored) for k in range(width)])
        accessors.append(a)
        return len(accessors) - 1

    for node in nodes:
        primitives = []
        for material, (verts, indices) in node.parts.items():
            if material not in names:
                names.append(material)
            # One vertex a corner that is the same in every way, in first-use order.
            seen, packed, remapped = {}, [], []
            for v in verts:
                if v not in seen:
                    seen[v] = len(packed)
                    packed.append(v)
                remapped.append(seen[v])
            assert len(packed) < 65536
            primitives.append({"attributes": {
                "POSITION": accessor([v[0] for v in packed], 3, "f", 5126, "VEC3", True),
                "NORMAL": accessor([v[1] for v in packed], 3, "f", 5126, "VEC3"),
                "TEXCOORD_0": accessor([v[2] for v in packed], 2, "f", 5126, "VEC2")},
                "indices": accessor([(remapped[i],) for i in indices], 1, "H", 5123, "SCALAR"),
                "material": names.index(material)})
        meshes.append({"primitives": primitives})
    materials, images = [], []
    for name in names:
        look, metallic, roughness = MATERIALS[name]
        pbr = {"metallicFactor": metallic, "roughnessFactor": roughness}
        entry = {"name": name, "pbrMetallicRoughness": pbr}
        if isinstance(look, str):
            if look not in images:
                images.append(look)
            pbr["baseColorTexture"] = {"index": images.index(look)}
        else:
            pbr["baseColorFactor"] = list(look)
            if look[3] < 1:
                entry["alphaMode"] = "BLEND"
        if name == "Lamp":
            entry["emissiveFactor"] = [1, .6, .25]
            entry["extensions"] = {"KHR_materials_emissive_strength": {"emissiveStrength": 1500}}
        materials.append(entry)
    document = {
        "asset": {"version": "2.0", "generator": "Foundry M50"}, "scene": 0,
        "scenes": [{"nodes": list(range(len(nodes)))}],
        "nodes": [{"name": n.name, "mesh": i} for i, n in enumerate(nodes)], "meshes": meshes, "materials": materials,
        "buffers": [{"uri": stem + ".bin", "byteLength": len(binary)}], "bufferViews": views, "accessors": accessors,
    }
    if images:
        document["textures"] = [{"source": i} for i in range(len(images))]
        document["images"] = [{"uri": f"../textures/{name}.png"} for name in images]
    if "Lamp" in names:
        document["extensionsUsed"] = ["KHR_materials_emissive_strength"]
    return {stem + ".gltf": (json.dumps(document, indent=1) + "\n").encode(), stem + ".bin": bytes(binary)}


# --- the props -----------------------------------------------------------------------------------

def props():
    def one(name, build):
        node = Node(name)
        build(node)
        return gltf(name.lower(), [node])

    def weight(n):  # Stands on its record's position.
        n.tube("Lead", [(.22, 0), (.25, .04), (.25, .38), (.12, .44), (.12, .46)], 16)
        n.box("Iron", (-.09, .46, -.02), (-.05, .58, .02))
        n.box("Iron", (.05, .46, -.02), (.09, .58, .02))
        n.box("Iron", (-.09, .56, -.02), (.09, .6, .02))

    def block(n):
        n.box("Timber", (-.57, -.57, -.57), (.57, .57, .57))
        for y in (-.6, .48):
            n.box("Iron", (-.6, y, -.6), (.6, y + .12, .6))

    def lift(n):
        n.box("Timber", (-.8, .02, -.8), (.8, .1, .8))
        n.box("Iron", (-.8, -.1, -.8), (.8, .02, .8))

    def counterweight(n):
        n.box("Iron", (-.15, -.5, -.25), (.15, .5, .25))
        n.box("Brass", (-.03, .5, -.03), (.03, .6, .03))

    def hoist(n):  # Its places' chains; the frame it hangs in is the tower's.
        n.box("Timber", (-1.1, 1.75, -.08), (1.1, 1.9, .08))
        for x in (-.75, 0, .75):
            n.box("Iron", (x - .015, 1.35, -.015), (x + .015, 1.75, .015))
            n.box("Iron", (x - .05, 1.3, -.02), (x + .05, 1.35, .02))
        for x in (-.95, .95):
            n.box("Rope", (x - .02, 1.9, -.02), (x + .02, 2.32, .02))

    def bell(n):  # Hangs from its record's position, which is what it swings about.
        n.box("Iron", (-.12, -.45, -.12), (.12, 0, .12))
        n.tube("Bronze", [(.95, -1.85), (.98, -1.78), (.8, -1.5), (.64, -1.1), (.58, -.8), (.45, -.55), (.2, -.45)], 24)
        n.tube("Iron", [(.1, -1.98), (.14, -1.9), (.1, -1.8), (.04, -1.7)], 10)

    def rope(n):  # The hands take it at its record's position.
        n.tube("Rope", [(.02, -.75), (.02, 3.4)], 8)
        n.tube("Weed", [(.035, -.35), (.045, -.3), (.045, .35), (.035, .4)], 8)

    def lever(n):  # Its record's position is the handle.
        n.box("Iron", (-.09, -1, -.09), (.09, -.96, .09))
        n.box("Iron", (-.03, -.96, -.03), (.03, -.05, .03))
        n.tube("Brass", [(.03, -.06), (.055, -.02), (.055, .02), (.03, .06)], 10)

    out = {}
    for name, build in (("Weight", weight), ("Block", block), ("Lift", lift), ("Counterweight", counterweight),
                        ("Hoist", hoist), ("Bell", bell), ("Rope", rope), ("Lever", lever)):
        out.update(one(name, build))
    return out


def generate():
    out = gltf("tower", [tower(), arches(), buttress(), yard(), sea_wall(), rails(), fittings(), glass(), seabed()])
    out.update(props())
    out.update({"../textures/" + name: contents for name, contents in textures().items()})
    return out


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    products = generate()
    if args.check:
        for name, expected in products.items():
            path = OUT / name
            if not path.exists() or path.read_bytes() != expected:
                raise SystemExit(f"generated asset differs or missing: {name}")
        print(f"belfry tower: {len(products)} generated assets match byte for byte")
    else:
        for name, contents in products.items():
            (OUT / name).parent.mkdir(parents=True, exist_ok=True)
            (OUT / name).write_bytes(contents)
        print(f"belfry tower: wrote {len(products)} assets")


if __name__ == "__main__":
    main()
