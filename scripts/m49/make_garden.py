#!/usr/bin/env python3
"""Generate gardener's models and sounds (M49, `docs/design/lua-3d.md` §1).

The mod's own content, under the repository's licence, written with the glTF writer of
`scripts/m20/make_scene.py`. The output is committed; this exists so that those files are
reproducible. A developer tool, never part of the build (CLAUDE.md §4.4).

What it writes into samples/sandbox3d/testdata/mods/gardener/:

  models/garden.gltf, .bin   the garden in the world's own coordinates, its floor meeting the south
                             edge of M37's corner at z = 4: a water butt, a planting bed, a bench and
                             a fence round the other three sides
  models/barrow.gltf, .bin   the wheelbarrow, about the middle of the box that carries people
  sounds/water.wav           water falling on soil, a loop
  sounds/fill.wav            the can going into the butt
  sounds/done.wav            three notes, for the music's button

The places here are repeated in the mod's `scripts/places.lua`. Nothing here reads a clock or
`random`. Run from the repository root.
"""

import math
import os
import struct
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "m20"))
import make_scene  # noqa: E402
from make_scene import Gltf, Mesh, box, hashed  # noqa: E402

MOD = os.path.join("samples", "sandbox3d", "testdata", "mods", "gardener")
WHITE = [(255, 255, 255, 255)] * 4
UV = [(0, 1), (1, 1), (1, 0), (0, 0)]

X, Z = -20.0, 8.0
HALF = 4.0


def prism(name, radius, half, sides):
    m = Mesh(name)

    def rim(k, y):
        a = 2 * math.pi * k / sides
        return (radius * math.cos(a), y, -radius * math.sin(a))

    def fan(points, normal):
        base = len(m.positions)
        m.positions.extend(points)
        m.normals.extend([normal] * 3)
        m.uvs.extend([(0.5, 0.5), (1, 0), (1, 1)])
        m.colours.extend(WHITE[:3])
        m.indices.extend([base, base + 1, base + 2])

    for k in range(sides):
        fan([(0, half, 0), rim(k, half), rim(k + 1, half)], (0, 1, 0))
        fan([(0, -half, 0), rim(k + 1, -half), rim(k, -half)], (0, -1, 0))
        a = 2 * math.pi * (k + 0.5) / sides
        m.quad([rim(k, -half), rim(k + 1, -half), rim(k + 1, half), rim(k, half)],
               (math.cos(a), 0, -math.sin(a)), UV, WHITE)
    return m


def garden():
    g = Gltf("garden.bin")
    grass = g.material("Grass", colour=(0.13, 0.26, 0.09, 1))
    wood = g.material("Wood", colour=(0.36, 0.22, 0.11, 1))
    soil = g.material("Soil", colour=(0.09, 0.055, 0.035, 1))
    water = g.material("Water", colour=(0.05, 0.14, 0.18, 1))
    clay = g.material("Clay", colour=(0.55, 0.22, 0.10, 1))

    floor = Mesh("floor")
    x0, x1, z0, z1 = X - HALF, X + HALF, Z - HALF, Z + HALF
    floor.quad([(x0, 0, z1), (x1, 0, z1), (x1, 0, z0), (x0, 0, z0)], (0, 1, 0), UV, WHITE)
    g.node("Floor", g.mesh(floor, grass))

    rail = 0.04
    for name, hx, hz, at in [("FenceSouth", HALF, rail, (X, 0.25, z1 - rail)),
                             ("FenceWest", rail, HALF, (x0 + rail, 0.25, Z)),
                             ("FenceEast", rail, HALF, (x1 - rail, 0.25, Z))]:
        g.node(name, g.mesh(box(name, hx, 0.25, hz), wood), t=at)

    g.node("Butt", g.mesh(prism("butt", 0.38, 0.45, 12), wood), t=(-22.7, 0.45, 6.2))
    g.node("ButtWater", g.mesh(prism("buttwater", 0.33, 0.01, 12), water), t=(-22.7, 0.901, 6.2))

    g.node("Bed", g.mesh(box("bed", 0.8, 0.12, 0.45), wood), t=(-20.0, 0.12, 8.2))
    g.node("BedSoil", g.mesh(box("bedsoil", 0.74, 0.02, 0.39), soil), t=(-20.0, 0.24, 8.2))

    g.node("BenchTop", g.mesh(box("benchtop", 0.35, 0.03, 0.8), wood), t=(-17.1, 0.82, 6.6))
    side = g.mesh(box("benchside", 0.33, 0.395, 0.03), wood)
    g.node("BenchNorth", side, t=(-17.1, 0.395, 5.9))
    g.node("BenchSouth", side, t=(-17.1, 0.395, 7.3))
    pot = g.mesh(prism("pot", 0.1, 0.09, 10), clay)
    for i, z in enumerate((6.1, 6.35, 7.05)):
        g.node("Pot%d" % i, pot, t=(-17.0, 0.94, z))
    g.write("garden")


def barrow():
    g = Gltf("barrow.bin")
    paint = g.material("Paint", colour=(0.10, 0.28, 0.16, 1))
    wood = g.material("Handles", colour=(0.36, 0.22, 0.11, 1))
    tyre = g.material("Tyre", colour=(0.03, 0.03, 0.03, 1))
    # The tray's top is the top of the box that carries people: 0.24 above the grass.
    g.node("Tray", g.mesh(box("tray", 0.6, 0.05, 0.42), paint), t=(0, 0.07, 0))
    wheel = prism("wheel", 0.12, 0.04, 14)
    turn = (math.sin(math.pi / 4), 0.0, 0.0, math.cos(math.pi / 4))
    g.node("Wheel", g.mesh(wheel, tyre), t=(0.62, 0.0, 0), r=turn)
    handle = g.mesh(box("handle", 0.3, 0.02, 0.02), wood)
    g.node("HandleNorth", handle, t=(-0.85, 0.09, -0.3))
    g.node("HandleSouth", handle, t=(-0.85, 0.09, 0.3))
    g.node("Leg", g.mesh(box("leg", 0.03, 0.06, 0.36), wood), t=(-0.45, -0.05, 0))
    g.write("barrow")


def write_wav(name, rate, frames):
    data = b"".join(struct.pack("<h", max(-32767, min(32767, round(f * 32767)))) for f in frames)
    with open(os.path.join(MOD, "sounds", name), "wb") as f:
        f.write(b"RIFF" + struct.pack("<I", 36 + len(data)) + b"WAVEfmt "
                + struct.pack("<IHHIIHH", 16, 1, 1, rate, rate * 2, 2, 16) + b"data" + struct.pack("<I", len(data)) + data)


def noise(count, salt, keep):
    """Smoothed noise in [-1, 1]; `keep` nearer 1 is duller."""
    out, last = [], 0.0
    for i in range(count):
        last = keep * last + (1 - keep) * (hashed(i, salt, 17) / 32767.5 - 1)
        out.append(last)
    return out


def water(rate=24000):
    """One second, its last quarter faded into its first so that it loops without a click."""
    fade = rate // 4
    raw = [a * 0.9 + b * 0.8 for a, b in zip(noise(rate + fade, 1, 0.6), noise(rate + fade, 2, 0.93))]
    out = []
    for i in range(rate):
        v = raw[i + fade]
        if i >= rate - fade:
            t = (i - (rate - fade)) / fade
            v = v * (1 - t) + raw[i - (rate - fade)] * t
        out.append(v * 0.6)
    return out


def fill(rate=24000):
    out = []
    dull = noise(rate // 2, 3, 0.9)
    for i, n in enumerate(dull):
        t = i / rate
        bubble = math.sin(2 * math.pi * (220 + 260 * t) * t) * 0.25
        out.append((n * 1.4 + bubble) * math.exp(-5 * t) * min(1, i / 120))
    return out


def done(rate=24000):
    out = [0.0] * rate
    for k, hz in enumerate((523.25, 659.25, 783.99)):
        start = k * rate // 6
        for i in range(rate - start):
            t = i / rate
            out[start + i] += math.sin(2 * math.pi * hz * t) * math.exp(-4 * t) * min(1, i / 200) * 0.25
    tail = rate // 20
    for i in range(tail):
        out[-1 - i] *= i / tail
    return out


if __name__ == "__main__":
    make_scene.OUT = os.path.join(MOD, "models")
    garden()
    barrow()
    write_wav("water.wav", 24000, water())
    write_wav("fill.wav", 24000, fill())
    write_wav("done.wav", 24000, done())
